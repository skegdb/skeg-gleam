# skeg_client

Gleam client for [skeg](https://github.com/skegdb/skeg), a key-value and
vector store. It speaks RESP3 to a skeg 0.8 server: authentication, key-value
commands, vector indexes, batches with a result per item, payload filters and
server capabilities. It runs on the Erlang target.

## Install

The package is not yet published on Hex. Depend on it by path:

```toml
[dependencies]
skeg_client = { path = "../skeg-gleam" }
```

Requires Gleam 1.19 or later on the Erlang target.

## Usage

```gleam
import gleam/option.{Some}
import skeg_client/connection
import skeg_client/kv
import skeg_client/vector

pub fn main() {
  let assert Ok(conn) =
    connection.new("127.0.0.1", 6379)
    |> connection.credentials(username: "alice", password: "secret")
    |> connection.connect

  let assert Ok(Nil) = kv.set(conn, <<"greeting">>, <<"hello">>)
  let assert Ok(Some(<<"hello">>)) = kv.get(conn, <<"greeting">>)

  let assert Ok(Nil) =
    vector.create(conn, vector.index("docs", 4) |> vector.if_not_exists)
  let assert Ok(Nil) =
    vector.set_with_payload(conn, "docs", 1, [0.1, 0.2, 0.3, 0.4], <<"lang=it">>)
  let assert Ok(hits) =
    vector.search(
      conn,
      "docs",
      vector.query([0.1, 0.2, 0.3, 0.4], 10)
        |> vector.with_payload
        |> vector.filter("lang = it"),
    )

  connection.close(conn)
}
```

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
use it only with a server that runs without tenant auth. On skeg 0.8 it
creates durable disk indexes of kind `KindInt8` only; use RESP3 for anything
else.

## Development

```sh
gleam test
```

runs the unit tests, which need no server. The live checks in
`integration/` start a real server from a manifest (binary path and
SHA-256) and run against the package built from this repository:

```sh
SKEG_SERVER_MANIFEST=/path/server.json SKEG_CLI_MANIFEST=/path/cli.json \
  integration/run.sh
```

They exit non-zero when a manifest is missing, a binary does not match its
hash, or any case does not complete.

## License

Apache-2.0.
