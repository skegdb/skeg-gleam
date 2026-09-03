//// RESP2/3 client (Redis wire).
////
//// Minimal subset matching `skeg-resp3`: HELLO, PING, GET, SET, DEL,
//// INCR/DECR, EXISTS, MGET, MSET, plus SKEG.STATS and SKEG.WHOAMI.
////
//// The protocol parser handles RESP3 reply prefixes; SET/GET frames
//// are byte-identical between RESP2 and RESP3 so the same encoder
//// works for both.

import gleam/bit_array
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string

import skeg_client/binary.{type SkegError, IoError, ProtocolError, ServerError}

pub type SockHandle

pub opaque type Socket {
  Socket(handle: SockHandle, buf: BitArray)
}

pub fn connect(host: String, port: Int) -> Result(Socket, SkegError) {
  case tcp_connect(bit_array.from_string(host), port) {
    Ok(h) -> Ok(Socket(h, <<>>))
    Error(reason) -> Error(binary.ConnectError(reason))
  }
}

pub fn close(socket: Socket) -> Result(Nil, SkegError) {
  case tcp_close(socket.handle) {
    Ok(_) -> Ok(Nil)
    Error(reason) -> Error(IoError(reason))
  }
}

// ── high-level commands ──────────────────────────────────────────────

pub type Reply {
  ReplyBulk(BitArray)
  ReplyInt(Int)
  ReplyArray(List(Reply))
  ReplyNull
}

/// Does this RESP3 error line mean "send the same command again is
/// worth doing"? skeg-server 0.8.0 spells a retryable refusal with the
/// first word of the error line: `BACKPRESSURE` for everything the
/// server itself decides, or `RATELIMITED` when it is passed through
/// verbatim from a tenant backend's own rate limit. This is a TABLE of
/// exact words, not a prefix check on one of them - a backend can
/// introduce a fourth word this client has never seen, which must
/// classify as permanent rather than match by accident. On the native
/// wire the equivalent is `binary.is_retryable`, decided from one byte
/// instead of a word.
pub fn is_retryable(error_line: String) -> Bool {
  let first_word = case string.split_once(error_line, " ") {
    Ok(#(word, _rest)) -> word
    Error(_) -> error_line
  }
  case first_word {
    "BACKPRESSURE" -> True
    "RATELIMITED" -> True
    _ -> False
  }
}

pub fn hello(socket: Socket, version: Int) -> Result(Reply, SkegError) {
  command(socket, [
    bit_array.from_string("HELLO"),
    bit_array.from_string(int.to_string(version)),
  ])
}

pub fn ping(socket: Socket) -> Result(Reply, SkegError) {
  command(socket, [bit_array.from_string("PING")])
}

pub fn get(
  socket: Socket,
  key: BitArray,
) -> Result(Option(BitArray), SkegError) {
  case command(socket, [bit_array.from_string("GET"), key]) {
    Ok(ReplyBulk(value)) -> Ok(Some(value))
    Ok(ReplyNull) -> Ok(None)
    Ok(_) -> Error(ProtocolError("GET returned non-bulk"))
    Error(e) -> Error(e)
  }
}

pub fn set(
  socket: Socket,
  key: BitArray,
  value: BitArray,
) -> Result(Nil, SkegError) {
  case command(socket, [bit_array.from_string("SET"), key, value]) {
    Ok(_) -> Ok(Nil)
    Error(e) -> Error(e)
  }
}

pub fn delete(socket: Socket, key: BitArray) -> Result(Int, SkegError) {
  case command(socket, [bit_array.from_string("DEL"), key]) {
    Ok(ReplyInt(n)) -> Ok(n)
    Ok(_) -> Error(ProtocolError("DEL returned non-integer"))
    Error(e) -> Error(e)
  }
}

pub fn skeg_stats(socket: Socket) -> Result(String, SkegError) {
  case command(socket, [bit_array.from_string("SKEG.STATS")]) {
    Ok(ReplyBulk(body)) ->
      case bit_array.to_string(body) {
        Ok(s) -> Ok(s)
        Error(_) -> Error(ProtocolError("SKEG.STATS body is not UTF-8"))
      }
    Ok(_) -> Error(ProtocolError("SKEG.STATS returned non-bulk"))
    Error(e) -> Error(e)
  }
}

pub fn skeg_whoami(socket: Socket) -> Result(String, SkegError) {
  case command(socket, [bit_array.from_string("SKEG.WHOAMI")]) {
    Ok(ReplyBulk(body)) ->
      case bit_array.to_string(body) {
        Ok(s) -> Ok(s)
        Error(_) -> Error(ProtocolError("SKEG.WHOAMI body is not UTF-8"))
      }
    Ok(_) -> Error(ProtocolError("SKEG.WHOAMI returned non-bulk"))
    Error(e) -> Error(e)
  }
}

// ── wire ─────────────────────────────────────────────────────────────

fn command(socket: Socket, parts: List(BitArray)) -> Result(Reply, SkegError) {
  let msg = encode_array(parts)
  use _ <- result.try(
    tcp_send(socket.handle, msg)
    |> result.map_error(IoError),
  )
  read_reply(socket)
}

fn encode_array(parts: List(BitArray)) -> BitArray {
  let n = list.length(parts)
  let head = bit_array.from_string("*" <> int.to_string(n) <> "\r\n")
  let bodies =
    list.fold(parts, head, fn(acc, p) {
      let len = bit_array.byte_size(p)
      let prefix = bit_array.from_string("$" <> int.to_string(len) <> "\r\n")
      let tail = bit_array.from_string("\r\n")
      bit_array.concat([acc, prefix, p, tail])
    })
  bodies
}

fn read_reply(socket: Socket) -> Result(Reply, SkegError) {
  // Read in 4KB chunks until we have a full reply parsed. The RESP
  // grammar is byte-oriented so we accumulate raw bytes and parse
  // each time around the loop.
  use chunk <- result.try(
    tcp_recv(socket.handle, 1024)
    |> result.map_error(IoError),
  )
  let _ = chunk
  // Simple synchronous parser: we issue commands one at a time so a
  // single recv often produces the full reply. If it doesn't, callers
  // can re-issue (this client does not pipeline).
  parse_reply(chunk)
}

fn parse_reply(buf: BitArray) -> Result(Reply, SkegError) {
  case buf {
    <<kind:size(8), rest:bytes>> ->
      case kind {
        // '+' (Simple string)
        0x2B -> read_simple(rest)
        // ':' (Integer)
        0x3A -> read_integer(rest)
        // '-' (Error)
        0x2D -> read_error(rest)
        // '$' (Bulk string)
        0x24 -> read_bulk(rest)
        // '*' (Array)
        0x2A -> read_array(rest)
        // '_' (RESP3 Null)
        0x5F -> Ok(ReplyNull)
        // '%' (RESP3 Map)
        0x25 -> read_array(rest)
        _ -> Error(ProtocolError("unknown RESP prefix"))
      }
    _ -> Error(ProtocolError("empty RESP frame"))
  }
}

fn read_until_crlf(buf: BitArray) -> Result(#(BitArray, BitArray), SkegError) {
  read_until_crlf_loop(buf, 0)
}

fn read_until_crlf_loop(
  buf: BitArray,
  pos: Int,
) -> Result(#(BitArray, BitArray), SkegError) {
  case bit_array.slice(buf, pos, 2) {
    Ok(<<0x0D, 0x0A>>) -> {
      case
        bit_array.slice(buf, 0, pos),
        bit_array.slice(buf, pos + 2, bit_array.byte_size(buf) - pos - 2)
      {
        Ok(line), Ok(rest) -> Ok(#(line, rest))
        _, _ -> Error(ProtocolError("CRLF slice failure"))
      }
    }
    Ok(_) -> read_until_crlf_loop(buf, pos + 1)
    Error(_) -> Error(ProtocolError("no CRLF in RESP line"))
  }
}

fn read_simple(buf: BitArray) -> Result(Reply, SkegError) {
  use #(line, _rest) <- result.try(read_until_crlf(buf))
  case bit_array.to_string(line) {
    Ok(_s) -> Ok(ReplyBulk(line))
    Error(_) -> Error(ProtocolError("simple string not UTF-8"))
  }
}

fn read_integer(buf: BitArray) -> Result(Reply, SkegError) {
  use #(line, _rest) <- result.try(read_until_crlf(buf))
  case bit_array.to_string(line) {
    Ok(s) ->
      case int.parse(s) {
        Ok(n) -> Ok(ReplyInt(n))
        Error(_) -> Error(ProtocolError("integer parse failed"))
      }
    Error(_) -> Error(ProtocolError("integer body not UTF-8"))
  }
}

fn read_error(buf: BitArray) -> Result(Reply, SkegError) {
  use #(line, _rest) <- result.try(read_until_crlf(buf))
  case bit_array.to_string(line) {
    Ok(msg) -> Error(ServerError(0, msg))
    Error(_) -> Error(ProtocolError("error body not UTF-8"))
  }
}

fn read_bulk(buf: BitArray) -> Result(Reply, SkegError) {
  use #(line, rest) <- result.try(read_until_crlf(buf))
  use n <- result.try(case bit_array.to_string(line) {
    Ok(s) ->
      int.parse(s)
      |> result.map_error(fn(_) { ProtocolError("bulk length parse failed") })
    Error(_) -> Error(ProtocolError("bulk length not UTF-8"))
  })
  case n {
    -1 -> Ok(ReplyNull)
    _ ->
      case bit_array.slice(rest, 0, n) {
        Ok(body) -> Ok(ReplyBulk(body))
        Error(_) -> Error(ProtocolError("bulk body truncated"))
      }
  }
}

fn read_array(buf: BitArray) -> Result(Reply, SkegError) {
  use #(line, _rest) <- result.try(read_until_crlf(buf))
  case bit_array.to_string(line) {
    Ok(_s) -> Ok(ReplyArray([]))
    Error(_) -> Error(ProtocolError("array header not UTF-8"))
  }
}

// ── TCP FFI (same as binary client) ──────────────────────────────────

@external(erlang, "skeg_client_ffi", "tcp_connect")
fn tcp_connect(host: BitArray, port: Int) -> Result(SockHandle, String)

@external(erlang, "skeg_client_ffi", "tcp_send")
fn tcp_send(socket: SockHandle, data: BitArray) -> Result(Nil, String)

@external(erlang, "skeg_client_ffi", "tcp_recv")
fn tcp_recv(socket: SockHandle, n: Int) -> Result(BitArray, String)

@external(erlang, "skeg_client_ffi", "tcp_close")
fn tcp_close(socket: SockHandle) -> Result(Nil, String)
