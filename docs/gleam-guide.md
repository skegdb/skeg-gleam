# Skeg Gleam client guide

Use [Skeg](https://github.com/skegdb/skeg) from Gleam over RESP3. The
client supports authentication, key-value operations, vector indexes,
batch writes and filtered search. It runs on the Erlang target.

## Install

Use Gleam 1.19 or later, Erlang/OTP and the Skeg 0.8 executable. Create a
Gleam project for the exercise:

```sh
gleam new skeg_example
cd skeg_example
```

Add the client under `[dependencies]` in `gleam.toml` and point `path` to
your checkout of this repository:

```toml
skeg_client = { path = "/path/to/skeg-gleam" }
```

## Start Skeg

Start a local RESP3 listener in another terminal. This exercise uses a
fresh store that allows connections without a login.

```sh
data_dir=$(mktemp -d "${TMPDIR:-/tmp}/skeg-gleam.XXXXXX")
printf 'Exercise store: %s\n' "$data_dir"
SKEG_SHARDS=1 skeg --data-dir "$data_dir" --addr 127.0.0.1:6379 --protocol resp3
```

If the port is in use, choose another port and pass it to `connection.new`.

## Run a filtered search

Replace `src/skeg_example.gleam` with the following program. It writes two
vectors with different payloads and searches only for rows whose `lang`
field is `it`.

```gleam
import gleam/int
import gleam/io
import skeg_client/connection
import skeg_client/vector

pub fn main() {
  let assert Ok(conn) =
    connection.new("127.0.0.1", 6379)
    |> connection.connect

  let assert Ok(Nil) =
    vector.create(conn, vector.index("docs", 4) |> vector.if_not_exists)
  let assert Ok(Nil) =
    vector.set_with_payload(conn, "docs", 1, [1.0, 0.0, 0.0, 0.0], <<"lang=it">>)
  let assert Ok(Nil) =
    vector.set_with_payload(conn, "docs", 2, [0.0, 1.0, 0.0, 0.0], <<"lang=en">>)

  let assert Ok([hit]) =
    vector.search(
      conn,
      "docs",
      vector.query([0.0, 1.0, 0.0, 0.0], 1)
        |> vector.filter("lang = it"),
    )
  io.println(int.to_string(hit.id))

  connection.close(conn)
}
```

Run it with `gleam run`. The program prints `1`: the query matches vector
`2`, and the filter excludes it. Stop Skeg with Ctrl+C after the exercise.
You can then remove its temporary store.

## Connect with an account

For a server with logins, set the credentials before connecting. A
connection holds one login and tenant identity.

```gleam
let assert Ok(conn) =
  connection.new("127.0.0.1", 6379)
  |> connection.credentials(username: "alice", password: password)
  |> connection.connect
```

Read the password from your application's secret store. After connecting,
`server.whoami` reports the active identity.

## Client modules

| Module | Purpose |
|---|---|
| `skeg_client/connection` | Connect, authenticate, deadlines, raw commands |
| `skeg_client/kv` | `get`, `set`, `delete`, `mget`, `incr`, `incr_by` |
| `skeg_client/vector` | `create`, `info`, `list`, `drop`, `set`, `set_with_payload`, `set_many`, `get`, `delete`, `search` |
| `skeg_client/server` | `ping`, `capabilities`, `whoami` |
| `skeg_client/error` | Error type and what each error proves about the request |
| `skeg_client/resp_codec` | RESP2/RESP3 encoder and incremental decoder |
| `skeg_client/binary` | Native protocol, unauthenticated, reduced scope (see below) |

## Connections

`connect` returns only after the server has accepted `HELLO 3`, with
`AUTH` when credentials are set. One process owns the socket; any number of
processes can share a connection, and their commands are sent one at a time.

| Setting | Default |
|---|---|
| `connect_timeout` | 5000 ms |
| `request_timeout` | 5000 ms, for the handshake and each command |
| `max_reply_bytes` | 256 MiB |

A command's deadline covers waiting behind other commands, sending, and
reading the whole reply. `connection.command_within` sets a different
deadline for one command.

## Errors and retries

| Error | What it proves |
|---|---|
| `ConnectFailed`, `InvalidArgument`, `NotSent` | Nothing reached the server. |
| `ServerError(code, message, reply)` | The server answered with an error. It may have applied part of the request. |
| `OutcomeUnknown` | No complete reply arrived. The request may have been applied. The connection is closed. |
| `UnexpectedReply` | The reply had a shape the command does not expect. |

The client never sends a command again on its own. `error.nothing_applied`
tells whether a write can be sent again safely; `error.is_temporary` tells
whether the server called its refusal temporary (`BACKPRESSURE`,
`RATELIMITED`), which says nothing about effects already applied.

## Vectors

- Vectors are lists of floats sent as little-endian float32; each component
  must fit in a float32.
- Ids are unsigned 64-bit integers.
- `vector.index(name, dim)` creates a durable disk index of kind `Tq2`.
  `vector.in_memory` makes it a flat index that does not survive a restart.
  Every option is sent explicitly.
- `set_many` returns one result per item. It accepts at most 4096 items and
  1 MiB per payload; the server refuses batches whose vectors exceed 64 MiB.
  An empty payload cannot be sent in a batch, because the server stores it
  as no payload.
- `server.capabilities` reports the server's limits (`max_dim`, `max_k`,
  `max_l`). The server reduces a larger `k` or search list to its limit.

## Native protocol

`skeg_client/binary` speaks native v1 frames. It has no authentication, so
use it only with a server that runs without tenant auth. On Skeg 0.8 it
creates durable disk indexes of kind `KindInt8` only; use RESP3 for anything
else.

## Tests

`gleam test` runs the unit tests, which need no server. The live checks in
`integration/` start a real server from a manifest (binary path and
SHA-256) and run against the package built from this repository:

```sh
SKEG_SERVER_MANIFEST=/path/server.json SKEG_CLI_MANIFEST=/path/cli.json \
  integration/run.sh
```

They exit non-zero when a manifest is missing, a binary does not match its
hash, or any case does not complete.

## License

Apache-2.0. See [LICENSE](../LICENSE).
