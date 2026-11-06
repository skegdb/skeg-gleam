//// Starts and stops the skeg server named by a manifest.
////
//// The binary is identified by path and SHA-256 and verified before every
//// launch. Each server gets a private data directory, binds 127.0.0.1:0 and
//// reports its port through `SKEG_LISTEN_FILE`. It is ready once it answers
//// the protocol, after logging in when credentials are given.

import gleam/bit_array
import gleam/int
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import skeg_client/binary
import skeg_client/connection
import skeg_client/server

pub type Manifest {
  Manifest(binary: String, sha256: String, commit: String, dirty: Bool)
}

pub type Protocol {
  Resp3
  Native
}

pub type Server {
  Server(
    manifest: Manifest,
    root: String,
    protocol: Protocol,
    args: List(String),
    login: Option(#(String, String)),
    handle: Handle,
    port: Int,
  )
}

pub type Handle

const start_deadline_ms = 30_000

/// Reads the manifest named by environment variable `variable` and checks
/// the binary's SHA-256.
pub fn manifest_from_env(variable: String) -> Result(Manifest, String) {
  use path <- result.try(
    getenv(variable)
    |> result.replace_error(variable <> " is not set"),
  )
  use #(binary, sha256, commit, dirty) <- result.try(read_manifest(path))
  let manifest = Manifest(binary:, sha256:, commit:, dirty:)
  use Nil <- result.map(verify(manifest))
  manifest
}

fn verify(manifest: Manifest) -> Result(Nil, String) {
  use actual <- result.try(sha256_file(manifest.binary))
  case actual == manifest.sha256 {
    True -> Ok(Nil)
    False ->
      Error(
        manifest.binary
        <> ": sha256 "
        <> actual
        <> ", manifest says "
        <> manifest.sha256,
      )
  }
}

pub fn start(
  manifest: Manifest,
  root: String,
  protocol: Protocol,
  args: List(String),
  login: Option(#(String, String)),
) -> Result(Server, String) {
  use Nil <- result.try(verify(manifest))
  let listen = root <> "/listen"
  let _ = delete_file(listen)
  let wire = case protocol {
    Resp3 -> "resp3"
    Native -> "native"
  }
  let handle =
    spawn_server(
      manifest.binary,
      [
        "--data-dir",
        root <> "/data",
        "--addr",
        "127.0.0.1:0",
        "--protocol",
        wire,
        ..args
      ],
      #(root <> "/server.log", [
        #("SKEG_LISTEN_FILE", listen),
        #("SKEG_SHARDS", "4"),
      ]),
    )
  let deadline = monotonic_ms() + start_deadline_ms
  let ready = {
    use port <- result.try(wait_listen(listen, deadline))
    use Nil <- result.map(wait_ready(protocol, port, login, deadline))
    port
  }
  case ready {
    Ok(port) ->
      Ok(Server(manifest:, root:, protocol:, args:, login:, handle:, port:))
    Error(reason) -> {
      let _ = stop_handle(handle, 5000)
      Error(reason <> "\n" <> log_tail(root))
    }
  }
}

/// Stops the server. `Ok` only when it exits with status 0 within 5 s of
/// SIGTERM; otherwise it is killed and the error says what happened.
pub fn stop(server: Server) -> Result(Nil, String) {
  stop_handle(server.handle, 5000)
}

/// Stops the server and starts the same binary and flags on the same data
/// directory. The port may change.
pub fn restart(server: Server) -> Result(Server, String) {
  use Nil <- result.try(stop(server))
  start(
    server.manifest,
    server.root,
    server.protocol,
    server.args,
    server.login,
  )
}

pub fn log_tail(root: String) -> String {
  case read_file(root <> "/server.log") {
    Ok(bytes) -> {
      let size = bit_array.byte_size(bytes)
      let from = int.max(size - 4000, 0)
      let assert Ok(tail) = bit_array.slice(bytes, from, size - from)
      bit_array.to_string(tail) |> result.unwrap("<binary output>")
    }
    Error(Nil) -> "<no server output>"
  }
}

fn wait_listen(path: String, deadline: Int) -> Result(Int, String) {
  let text =
    read_file(path)
    |> result.try(bit_array.to_string)
    |> result.unwrap("")
  case string.ends_with(text, "\n"), string.split(string.trim(text), " ") {
    True, [_host, port] ->
      int.parse(port) |> result.replace_error("listen file: " <> text)
    _, _ ->
      case monotonic_ms() >= deadline {
        True -> Error("server not ready: no listen file by the deadline")
        False -> {
          sleep(20)
          wait_listen(path, deadline)
        }
      }
  }
}

fn wait_ready(
  protocol: Protocol,
  port: Int,
  login: Option(#(String, String)),
  deadline: Int,
) -> Result(Nil, String) {
  let left = int.max(deadline - monotonic_ms(), 1)
  case protocol {
    Resp3 -> {
      let config =
        connection.new("127.0.0.1", port)
        |> connection.connect_timeout(left)
        |> connection.request_timeout(left)
      let config = case login {
        Some(#(username, password)) ->
          connection.credentials(config, username:, password:)
        None -> config
      }
      case connection.connect(config) {
        Error(error) -> Error("server not ready: " <> string.inspect(error))
        Ok(conn) -> {
          let pong = server.ping(conn)
          connection.close(conn)
          pong |> result.map_error(fn(e) { "PING: " <> string.inspect(e) })
        }
      }
    }
    Native ->
      case binary.connect("127.0.0.1", port) {
        Error(error) -> Error("server not ready: " <> string.inspect(error))
        Ok(socket) -> {
          let pong = binary.ping(socket)
          let _ = binary.close(socket)
          pong |> result.map_error(fn(e) { "PING: " <> string.inspect(e) })
        }
      }
  }
}

@external(erlang, "integration_ffi", "getenv")
pub fn getenv(name: String) -> Result(String, Nil)

@external(erlang, "integration_ffi", "read_manifest")
fn read_manifest(
  path: String,
) -> Result(#(String, String, String, Bool), String)

@external(erlang, "integration_ffi", "sha256_file")
fn sha256_file(path: String) -> Result(String, String)

@external(erlang, "integration_ffi", "read_file")
pub fn read_file(path: String) -> Result(BitArray, Nil)

@external(erlang, "file", "delete")
fn delete_file(path: String) -> a

@external(erlang, "integration_ffi", "spawn_server")
fn spawn_server(
  binary: String,
  args: List(String),
  output: #(String, List(#(String, String))),
) -> Handle

@external(erlang, "integration_ffi", "stop_server")
fn stop_handle(handle: Handle, grace: Int) -> Result(Nil, String)

@external(erlang, "integration_ffi", "monotonic_ms")
pub fn monotonic_ms() -> Int

@external(erlang, "integration_ffi", "sleep")
pub fn sleep(milliseconds: Int) -> Nil
