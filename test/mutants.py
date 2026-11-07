"""Runs the unit suite once per mutant on a scratch copy of a given revision.

    python3 test/mutants.py <scratch-dir> <log-file> <revision>

Each mutant replaces one exact, unique snippet and names the tests expected
to catch it. Every run is classified:

    killed          a test expected for this mutant failed
    KILLED-OTHER    only tests not expected for this mutant failed
    SURVIVED        the suite passed
    NOT-COMPILED    the mutated sources do not compile
    INVALID         the snippet is not found exactly once
    HARNESS-ERROR   the suite neither passed nor reported failed tests
                    (crash, timeout, unexpected exit status)

Only `killed` counts. Before any mutant, three control mutants must land in
the class they are built for, or the run stops: this checks the
classification itself. The project's working tree is never modified.
"""

import re
import shutil
import subprocess
import sys
from pathlib import Path

from mutant_list import CONTROLS, MUTANTS

SUITE_TIMEOUT_S = 600
ANSI = re.compile(r"\x1b\[[0-9;]*m")
FAILED_TEST = re.compile(r"^\s*test: ([\w@]+)\.(\w+)$")
SUMMARY = re.compile(r"^(\d+) passed, (no failures|(\d+) failures?)$")


def suite(work: Path):
    """(status, failed test names, output tail)."""
    # Gleam reuses compiled modules it considers unchanged; drop this
    # package's build output so every run compiles the mutated sources.
    for profile in (work / "build").glob("*/erlang/skeg_client"):
        shutil.rmtree(profile)
    try:
        built = subprocess.run(["gleam", "build"], cwd=work, capture_output=True,
                               text=True, timeout=SUITE_TIMEOUT_S)
        if built.returncode != 0:
            return "NOT-COMPILED", [], (built.stdout + built.stderr)[-1500:]
        run = subprocess.run(["gleam", "test"], cwd=work, capture_output=True, text=True,
                             timeout=SUITE_TIMEOUT_S)
    except subprocess.TimeoutExpired:
        return "HARNESS-ERROR", [], f"timed out after {SUITE_TIMEOUT_S} s"
    output = ANSI.sub("", run.stdout + run.stderr)
    lines = [line.strip() for line in output.splitlines()]
    failed = [m.group(2) for m in map(FAILED_TEST.match, lines) if m]
    summary = [m for m in map(SUMMARY.match, lines) if m]
    if len(summary) != 1:
        return "HARNESS-ERROR", failed, f"exit {run.returncode}, no summary\n" + output[-1500:]
    reported = 0 if summary[0].group(3) is None else int(summary[0].group(3))
    if run.returncode == 0 and reported == 0 and not failed:
        return "passed", [], ""
    if run.returncode == 1 and reported > 0 and reported == len(failed):
        return "failed", failed, ""
    return "HARNESS-ERROR", failed, f"exit {run.returncode}\n" + output[-1500:]


def classify(status, failed, expected):
    if status == "passed":
        return "SURVIVED"
    if status != "failed":
        return status
    if any(name in expected for name in failed):
        return "killed"
    return "KILLED-OTHER"


def run_one(work, backup, log, name, rel, old, new, expected):
    path = work / rel
    source = path.read_text()
    if source.count(old) != 1:
        log.write(f"INVALID       {name} (snippet found {source.count(old)} times)\n")
        return "INVALID"
    path.write_text(source.replace(old, new))
    status, failed, detail = suite(work)
    shutil.rmtree(work / "src")
    shutil.copytree(backup, work / "src", copy_function=shutil.copy)
    verdict = classify(status, failed, expected)
    log.write(f"{verdict:<13} {name} failed={failed}\n")
    if detail:
        log.write("    " + detail.replace("\n", "\n    ") + "\n")
    log.flush()
    return verdict


def main() -> int:
    scratch, log_path, revision = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3]
    project = Path(__file__).resolve().parent.parent
    work = scratch / "project"
    if work.exists():
        shutil.rmtree(work)
    # The named commit, not HEAD or the working tree: commits made while the
    # run waits for the host must not change what it measures.
    sources = subprocess.run(["git", "rev-parse", "--verify", revision + "^{commit}"],
                             cwd=project, capture_output=True, text=True, check=True).stdout.strip()
    runner = [subprocess.run(["git", "hash-object", f], cwd=project, capture_output=True,
                             text=True, check=True).stdout.strip()
              for f in (__file__, Path(__file__).with_name("mutant_list.py"))]
    work.mkdir(parents=True)
    archive = subprocess.run(["git", "archive", sources], cwd=project, capture_output=True, check=True)
    subprocess.run(["tar", "-x", "-C", str(work)], input=archive.stdout, check=True)
    backup = scratch / "src-backup"
    if backup.exists():
        shutil.rmtree(backup)
    shutil.copytree(work / "src", backup)

    with log_path.open("a") as log:
        log.write(f"sources {sources}\nrunner blobs {runner[0]} {runner[1]}\n")
        status, failed, detail = suite(work)
        log.write(f"baseline {status} failed={failed}\n")
        if status != "passed":
            log.write(detail + "\n")
            return 2
        for name, rel, old, new, want, expected in CONTROLS:
            got = run_one(work, backup, log, name, rel, old, new, expected)
            if got != want:
                log.write(f"control {name}: expected {want}, got {got}; classification untrusted, stopping\n")
                return 2
        verdicts = [run_one(work, backup, log, *m) for m in MUTANTS]
        counts = {v: verdicts.count(v) for v in sorted(set(verdicts))}
        log.write(f"summary {counts} of {len(verdicts)}\n")
    return 0 if all(v == "killed" for v in verdicts) else 1


if __name__ == "__main__":
    sys.exit(main())
