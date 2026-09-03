# skeg_client (Gleam)

Gleam client for [skeg](https://github.com/skegdb/skeg). Two
transports: native binary protocol (port 7379) and RESP2/3 (port 6379).

**Status: alpha, pre-release.** Not yet on Hex. The binary client
covers KV + vector. The RESP3 client is the minimal HELLO/GET/SET/DEL
subset plus `SKEG.STATS`/`SKEG.WHOAMI`. AUTH/HELLO AUTH is a follow-up.

## Install (when on Hex)

```toml
# In your gleam.toml
[dependencies]
skeg_client = ">= 0.1 and < 1.0"
```

For now, from this monorepo, depend by path:

```toml
# In your gleam.toml
skeg_client = { path = "../../skeg/adapters/gleam" }
```

## Quick start (binary protocol)

```gleam
import gleam/bit_array
import gleam/option.{Some}
import skeg_client/binary

pub fn main() {
  let assert Ok(socket) = binary.connect("127.0.0.1", 7379)
  let assert Ok(Nil) = binary.set(
    socket,
    bit_array.from_string("hello"),
    bit_array.from_string("world"),
  )
  let assert Ok(Some(value)) =
    binary.get(socket, bit_array.from_string("hello"))
  let _ = binary.close(socket)
}
```

## Vector example

```gleam
import skeg_client/binary.{KindF32, BackendFlat}

pub fn vector_example() {
  let assert Ok(s) = binary.connect("127.0.0.1", 7379)
  let assert Ok(Nil) =
    binary.vindex_create(s, "notes", 8, KindF32, BackendFlat)
  let v = [0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8]
  let assert Ok(Nil) = binary.vset(s, "notes", 1, v)
  let assert Ok(hits) = binary.vsearch(s, "notes", v, 10)
  // hits is `List(Hit(id: Int, score: Float))`, sorted by descending
  // cosine similarity.
  let _ = binary.close(s)
}
```

## Test

The test suite expects a skeg server reachable on `127.0.0.1:$SKEG_TEST_PORT`.
The recipe:

```sh
# 1. Start a skeg-server in one shell (use any free port):
cargo run --release -p skeg-server -- --data-dir /tmp/skeg-gleam --addr 127.0.0.1:7400

# 2. Run gleam tests with that port:
SKEG_TEST_PORT=7400 gleam test
```

Tests skip silently when `SKEG_TEST_PORT` is unset, so `gleam test` is
safe in CI without a live server (it just no-ops every assertion).

### Test-suite safety

When `SKEG_TEST_PORT` does point at a live server, the test suite
creates VINDEX entries with the `gltest-` prefix and writes a handful
of KV keys (`gleam-test-key`, `gleam-overwrite`, ...). The cleanup
loop only drops VINDEX names that match the `gltest-` prefix; other
indexes are left untouched. **KV keys are not cleaned up** - they
accumulate across runs. For repeated runs against the same server,
either restart the server or wipe the data dir between runs. Library
users (your own programs) name VINDEX however they want; the prefix
is a test-only convention.

## Running the demo

A standalone Gleam program in `src/skeg_demo.gleam` exercises the
library exactly as an end-user would (no test framework). Useful for
quick smoke checks:

```sh
# in one shell
cargo run --release -p skeg-server -- --data-dir /tmp/skeg-demo --addr 127.0.0.1:7379

# in another
cd adapters/gleam
SKEG_DEMO_PORT=7379 gleam run -m skeg_demo
```

Expected output: PING, SET/GET roundtrip, VINDEX list, per-shard
stats, DEL cleanup.

## Server compatibility

Tested against skeg-server 0.8.0 / native wire with 0x04. The native
client decodes the 0.8.0 `Backpressure` error code (`binary.err_backpressure`,
byte `0x04`) and exposes `binary.is_retryable(code)` to classify it (only
`0x04` is retryable; an unknown code is not). The RESP3 client exposes
`resp3.is_retryable(error_line)`, a table match on the first word of the
error line (`BACKPRESSURE` or `RATELIMITED`), not a prefix check.
`SKEG.VMSET` is not exposed by this client (only single-item `vset`), so
its 0.8.0 array-reply change does not apply here.

## Status / scope

What works:

- Binary protocol: PING, GET, SET, DEL, MGET, VINDEX CREATE/DROP,
  VSET, VGET, VDEL, VSEARCH
- RESP3: HELLO, PING, GET, SET, DEL, SKEG.STATS, SKEG.WHOAMI

What is not (yet) implemented:

- RESP3 MGET/MSET/INCR (trivial extensions, follow-up)
- Multi-tenant HELLO AUTH (requires HMAC + token handling)
- Async / pipelining (current client is one request per round-trip)
- Connection pooling (each `connect` opens one socket)
- Hex package publication

## License

Apache-2.0.
