//// Runs the live checks and exits non-zero unless every case completed.
////
//// Requires `SKEG_SERVER_MANIFEST` and `SKEG_CLI_MANIFEST` (schema 1: binary
//// path, SHA-256, source commit). A missing or mismatched manifest is a
//// failure, never a skipped run.

import gleam/int
import gleam/io
import gleam/list
import gleam/option.{None, Some}
import gleam/result
import gleam/string
import live_server.{type Manifest, Native, Resp3}
import native_cases
import resp_cases.{Live}
import skeg_client/binary

const alice = #("alice", "alice-live-pw-0")

const bob = #("bob", "bob-live-pw-0")

pub fn main() -> Nil {
  case setup() {
    Error(reason) -> {
      io.println("SETUP FAILED: " <> reason)
      halt(2)
    }
    Ok(#(server_manifest, cli_manifest, root)) -> {
      io.println("server " <> describe(server_manifest))
      io.println("cli    " <> describe(cli_manifest))
      let resp = run_resp(server_manifest, cli_manifest, root <> "/resp")
      let native = run_native(server_manifest, root <> "/native")
      let results = list.append(resp, native)
      // One stop check per server, besides the cases.
      let total =
        list.length(resp_cases.cases()) + list.length(native_cases.cases()) + 2
      let completed = list.count(results, fn(r) { r.1 == Ok(Nil) })
      io.println(
        "completed "
        <> int.to_string(completed)
        <> " of "
        <> int.to_string(total),
      )
      delete_tree(root)
      case completed == total && list.length(results) == total {
        True -> halt(0)
        False -> halt(1)
      }
    }
  }
}

fn setup() -> Result(#(Manifest, Manifest, String), String) {
  use server_manifest <- result.try(live_server.manifest_from_env(
    "SKEG_SERVER_MANIFEST",
  ))
  use cli_manifest <- result.try(live_server.manifest_from_env(
    "SKEG_CLI_MANIFEST",
  ))
  Ok(#(server_manifest, cli_manifest, private_dir("skeg-gleam-live-")))
}

fn describe(manifest: Manifest) -> String {
  manifest.binary
  <> " sha256="
  <> manifest.sha256
  <> " commit="
  <> manifest.commit
  <> " dirty="
  <> string.inspect(manifest.dirty)
}

const stop_check = "server exits with status 0 after SIGTERM"

// ── RESP3, strict multi-tenant ───────────────────────────────────────

fn run_resp(
  server_manifest: Manifest,
  cli_manifest: Manifest,
  root: String,
) -> List(#(String, Result(Nil, String))) {
  make_dir(root)
  make_dir(root <> "/data")
  let store = root <> "/auth.kdb"
  let started = {
    use Nil <- result.try(create_logins(cli_manifest, root, store))
    live_server.start(
      server_manifest,
      root,
      Resp3,
      ["--tenant-auth", store, "--tenant-strict"],
      Some(alice),
    )
  }
  case started {
    Error(reason) -> {
      release(root, "resp3")
      fail_all(resp_cases.cases(), fn(c) { c.name }, reason)
    }
    Ok(server) -> {
      let current = new_cell(server)
      let restart = fn() {
        let assert Ok(next) = live_server.restart(get_cell(current))
        set_cell(current, next)
        next.port
      }
      let live = Live(port: server.port, alice:, bob:, restart:)
      let results =
        list.map(resp_cases.cases(), fn(c) {
          report("resp3", c.name, run_case(fn() { c.run(live) }))
        })
      let stopped =
        report("resp3", stop_check, live_server.stop(get_cell(current)))
      release(root, "resp3")
      list.append(results, [stopped])
    }
  }
}

fn create_logins(
  cli: Manifest,
  root: String,
  store: String,
) -> Result(Nil, String) {
  let password_file = fn(name, password) {
    let path = root <> "/" <> name <> ".pw"
    write_private(path, password)
    path
  }
  let commands = [
    [
      "auth",
      "init",
      "--store",
      store,
      "--admin-user",
      "root",
      "--admin-tenant",
      "ops",
      "--password-file",
      password_file("root", "root-live-pw-0"),
    ],
    [
      "auth",
      "user",
      "create",
      "--store",
      store,
      "--user",
      alice.0,
      "--tenant",
      "acme",
      "--password-file",
      password_file(alice.0, alice.1),
    ],
    [
      "auth",
      "user",
      "create",
      "--store",
      store,
      "--user",
      bob.0,
      "--tenant",
      "beta",
      "--password-file",
      password_file(bob.0, bob.1),
    ],
  ]
  list.try_each(commands, fn(args) {
    case run(cli.binary, args, 120_000) {
      Ok(#(0, _)) -> Ok(Nil)
      Ok(#(status, output)) ->
        Error(
          "skeg-cli "
          <> string.join(list.take(args, 3), " ")
          <> " exited "
          <> int.to_string(status)
          <> ": "
          <> output,
        )
      Error(reason) -> Error("skeg-cli: " <> reason)
    }
  })
}

// ── Native protocol ──────────────────────────────────────────────────

fn run_native(
  server_manifest: Manifest,
  root: String,
) -> List(#(String, Result(Nil, String))) {
  make_dir(root)
  make_dir(root <> "/data")
  // SKEG.SHARDS answers only an admin; without tenant auth that is a
  // loopback peer under --admin-channel loopback.
  case
    live_server.start(
      server_manifest,
      root,
      Native,
      ["--admin-channel", "loopback"],
      None,
    )
  {
    Error(reason) -> {
      release(root, "native")
      fail_all(native_cases.cases(), fn(c) { c.name }, reason)
    }
    Ok(server) -> {
      let results =
        list.map(native_cases.cases(), fn(c) {
          let outcome =
            run_case(fn() {
              let assert Ok(socket) = binary.connect("127.0.0.1", server.port)
              c.run(socket)
              let _ = binary.close(socket)
              Nil
            })
          report("native", c.name, outcome)
        })
      let stopped = report("native", stop_check, live_server.stop(server))
      release(root, "native")
      list.append(results, [stopped])
    }
  }
}

/// Keeps the server's output in `SKEG_TEST_EVIDENCE_DIR`, when set, then
/// removes the server's root and data directory.
fn release(root: String, suite: String) -> Nil {
  case live_server.getenv("SKEG_TEST_EVIDENCE_DIR") {
    Ok(dir) ->
      copy_file(root <> "/server.log", dir <> "/" <> suite <> "-server.log")
    Error(Nil) -> Nil
  }
  delete_tree(root)
}

// ── Reporting ────────────────────────────────────────────────────────

fn report(
  suite: String,
  name: String,
  outcome: Result(Nil, String),
) -> #(String, Result(Nil, String)) {
  case outcome {
    Ok(Nil) -> io.println("ok   " <> suite <> " | " <> name)
    Error(reason) ->
      io.println("FAIL " <> suite <> " | " <> name <> "\n     " <> reason)
  }
  #(suite <> " | " <> name, outcome)
}

fn fail_all(
  cases: List(a),
  name: fn(a) -> String,
  reason: String,
) -> List(#(String, Result(Nil, String))) {
  io.println("SERVER FAILED TO START: " <> reason)
  list.map(cases, fn(c) { #(name(c), Error("server did not start")) })
}

// ── FFI ──────────────────────────────────────────────────────────────

type Cell(a)

@external(erlang, "integration_ffi", "private_dir")
fn private_dir(prefix: String) -> String

@external(erlang, "file", "make_dir")
fn make_dir_raw(path: String) -> a

fn make_dir(path: String) -> Nil {
  let _ = make_dir_raw(path)
  Nil
}

@external(erlang, "integration_ffi", "delete_tree")
fn delete_tree(path: String) -> Nil

@external(erlang, "integration_ffi", "copy_file")
fn copy_file(from: String, to: String) -> Nil

@external(erlang, "integration_ffi", "write_private")
fn write_private(path: String, contents: String) -> Nil

@external(erlang, "integration_ffi", "run")
fn run(
  binary: String,
  args: List(String),
  timeout: Int,
) -> Result(#(Int, String), String)

@external(erlang, "integration_ffi", "run_case")
fn run_case(case_: fn() -> Nil) -> Result(Nil, String)

@external(erlang, "integration_ffi", "halt")
fn halt(code: Int) -> Nil

@external(erlang, "integration_ffi", "new_cell")
fn new_cell(value: a) -> Cell(a)

@external(erlang, "integration_ffi", "get_cell")
fn get_cell(cell: Cell(a)) -> a

@external(erlang, "integration_ffi", "set_cell")
fn set_cell(cell: Cell(a), value: a) -> Nil
