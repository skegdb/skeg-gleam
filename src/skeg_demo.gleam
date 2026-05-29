//// Live demo of skeg_client from Gleam.
////
//// Run with:
////     SKEG_DEMO_PORT=7379 gleam run -m skeg_demo
////
//// Exercises the library the way an end-user would (no test framework,
//// no fixtures): connect, KV roundtrip, vector ops. Prints results to
//// stdout. Exits non-zero on the first failure.

import gleam/bit_array
import gleam/erlang/atom
import gleam/int
import gleam/io
import gleam/list
import gleam/option.{None, Some}

import skeg_client/binary

@external(erlang, "skeg_client_ffi", "get_env")
fn ffi_get_env(name: BitArray) -> Result(BitArray, Nil)

@external(erlang, "erlang", "halt")
fn halt(code: Int) -> a

pub fn main() -> Nil {
  let port = case ffi_get_env(bit_array.from_string("SKEG_DEMO_PORT")) {
    Ok(raw) ->
      case bit_array.to_string(raw) {
        Ok(s) ->
          case int.parse(s) {
            Ok(n) -> n
            Error(_) -> die("SKEG_DEMO_PORT not a number")
          }
        Error(_) -> die("SKEG_DEMO_PORT not utf-8")
      }
    Error(_) -> 7379
  }

  let _ = atom.create("skeg-demo")

  io.println("[skeg-demo] connecting to 127.0.0.1:" <> int.to_string(port))
  let socket = case binary.connect("127.0.0.1", port) {
    Ok(s) -> s
    Error(e) -> die("connect failed: " <> error_to_string(e))
  }

  io.println("[skeg-demo] PING")
  case binary.ping(socket) {
    Ok(Nil) -> io.println("  ok")
    Error(e) -> die("ping: " <> error_to_string(e))
  }

  io.println("[skeg-demo] SET / GET roundtrip")
  let key = bit_array.from_string("skeg-demo:from-gleam")
  let value = bit_array.from_string("hello from a Gleam program")
  case binary.set(socket, key, value) {
    Ok(Nil) -> Nil
    Error(e) -> die("set: " <> error_to_string(e))
  }
  case binary.get(socket, key) {
    Ok(Some(got)) -> {
      let same = got == value
      case same {
        True -> io.println("  ok (roundtrip matches)")
        False -> die("get returned different bytes than set")
      }
    }
    Ok(None) -> die("get returned None right after set")
    Error(e) -> die("get: " <> error_to_string(e))
  }

  io.println("[skeg-demo] VINDEX list")
  case binary.vindex_list(socket) {
    Ok(rows) -> {
      io.println("  " <> int.to_string(list.length(rows)) <> " indexes:")
      list.each(rows, fn(v) {
        io.println(
          "    "
          <> v.name
          <> " dim="
          <> int.to_string(v.dim)
          <> " n_vec="
          <> int.to_string(v.n_vectors),
        )
      })
    }
    Error(e) -> die("vindex_list: " <> error_to_string(e))
  }

  io.println("[skeg-demo] shards breakdown")
  case binary.shards(socket) {
    Ok(rows) -> {
      io.println("  " <> int.to_string(list.length(rows)) <> " shards")
      list.each(rows, fn(s) {
        io.println(
          "    shard "
          <> int.to_string(s.shard_id)
          <> " n_keys="
          <> int.to_string(s.n_keys)
          <> " cache_bytes="
          <> int.to_string(s.cache_bytes),
        )
      })
    }
    Error(e) -> die("shards: " <> error_to_string(e))
  }

  io.println("[skeg-demo] cleanup: DEL the demo key")
  case binary.delete(socket, key) {
    Ok(True) -> io.println("  deleted")
    Ok(False) -> die("DEL returned False for a key we just set")
    Error(e) -> die("delete: " <> error_to_string(e))
  }

  let _ = binary.close(socket)
  io.println("[skeg-demo] all ops succeeded")
}

fn die(msg: String) -> a {
  io.println("[skeg-demo] FAIL: " <> msg)
  halt(1)
}

fn error_to_string(e: binary.SkegError) -> String {
  case e {
    binary.ConnectError(r) -> "ConnectError: " <> r
    binary.IoError(r) -> "IoError: " <> r
    binary.ProtocolError(r) -> "ProtocolError: " <> r
    binary.ServerError(code, msg) ->
      "ServerError(" <> int.to_string(code) <> "): " <> msg
  }
}
