//// Client for skeg's native binary protocol (native v1 frames).
////
//// Native v1 has no authentication: use it only on a server without tenant
//// auth. On a skeg 0.8 server, `vindex_create` over v1 creates durable disk
//// indexes of kind `KindInt8` only; `BackendFlat`, `KindF32` and
//// `KindBinary` are refused by the server with `ServerError`. Use the RESP3
//// modules (`skeg_client/vector`) for other index kinds, flat indexes,
//// payloads, filters and batches.
////
//// Frames have a 24-byte header, little-endian throughout.

import gleam/bit_array
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result

// ── error type ───────────────────────────────────────────────────────

pub type SkegError {
  ConnectError(reason: String)
  IoError(reason: String)
  ProtocolError(reason: String)
  ServerError(code: Int, message: String)
}

/// Does this native error code mean "send the same request again is
/// worth doing"? Only `err_backpressure` (0x04) is retryable. A code
/// this build does not recognise is NOT retryable: guessing that an
/// unknown refusal clears on its own is how a client loops on a
/// permanent one. Mirrors `ErrCode::is_retryable` in skeg-proto.
pub fn is_retryable(code: Int) -> Bool {
  code == err_backpressure
}

// ── opaque socket handle ─────────────────────────────────────────────
//
// SockHandle is declared as an external type with no Gleam-side
// representation: its value is whatever `gen_tcp:connect` returns
// (an Erlang port reference), passed back to FFI verbatim. The
// `Socket` wrapper carries it on the Gleam side so callers can't
// mix it up with other handle types.

pub type SockHandle

pub opaque type Socket {
  Socket(handle: SockHandle)
}

// ── op codes (mirror skeg-proto::Op) ─────────────────────────────────

const op_get = 0x01

const op_set = 0x02

const op_del = 0x03

const op_mget = 0x04

const op_vindex_create = 0x10

const op_vindex_drop = 0x11

const op_vset = 0x12

const op_vget = 0x13

const op_vdel = 0x14

const op_vsearch = 0x15

const op_vindex_list = 0x16

const op_ping = 0x80

const op_shards = 0x83

const op_ok = 0xC0

const op_err = 0xC1

const magic = 0x564B

const version = 1

const header_len = 24

// ── native error codes (mirror skeg-proto::ErrCode) ────────────────────
//
// skeg-server 0.8.0 adds a fourth code, `Backpressure` (0x04): the only
// one that means "send the same request again". The other three keep
// their bytes unchanged and stay permanent. See
// skeg/docs/observability.md, "What a refusal tells a client".

pub const err_not_found = 0x01

pub const err_invalid_request = 0x02

pub const err_internal = 0x03

pub const err_backpressure = 0x04

// ── public client API ────────────────────────────────────────────────

pub fn connect(host: String, port: Int) -> Result(Socket, SkegError) {
  case tcp_connect(bit_array.from_string(host), port) {
    Ok(h) -> Ok(Socket(h))
    Error(reason) -> Error(ConnectError(reason))
  }
}

pub fn close(socket: Socket) -> Result(Nil, SkegError) {
  case tcp_close(socket.handle) {
    Ok(_) -> Ok(Nil)
    Error(reason) -> Error(IoError(reason))
  }
}

pub fn ping(socket: Socket) -> Result(Nil, SkegError) {
  use _ <- result.try(call(socket, op_ping, <<>>))
  Ok(Nil)
}

pub fn set(
  socket: Socket,
  key: BitArray,
  value: BitArray,
) -> Result(Nil, SkegError) {
  let payload = encode_set_payload(key, value)
  use _ <- result.try(call(socket, op_set, payload))
  Ok(Nil)
}

pub fn get(
  socket: Socket,
  key: BitArray,
) -> Result(Option(BitArray), SkegError) {
  let payload = encode_key_payload(key)
  case call(socket, op_get, payload) {
    Ok(body) -> decode_value_response(body) |> result.map(Some)
    Error(ServerError(code, _)) if code == err_not_found -> Ok(None)
    Error(other) -> Error(other)
  }
}

pub fn delete(socket: Socket, key: BitArray) -> Result(Bool, SkegError) {
  let payload = encode_key_payload(key)
  case call(socket, op_del, payload) {
    Ok(body) -> Ok(decode_bool_response(body))
    Error(ServerError(code, _)) if code == err_not_found -> Ok(False)
    Error(other) -> Error(other)
  }
}

pub fn mget(
  socket: Socket,
  keys: List(BitArray),
) -> Result(List(Option(BitArray)), SkegError) {
  let payload = encode_mget_payload(keys)
  use body <- result.try(call(socket, op_mget, payload))
  decode_mget_response(body)
}

// ── vector ops ───────────────────────────────────────────────────────

pub type Kind {
  KindF32
  KindInt8
  KindBinary
}

pub type Backend {
  BackendFlat
  BackendDiskVamana
}

pub type Hit {
  Hit(id: Int, score: Float)
}

pub fn vindex_create(
  socket: Socket,
  name: String,
  dim: Int,
  kind: Kind,
  backend: Backend,
) -> Result(Nil, SkegError) {
  let payload = encode_vindex_create_payload(name, dim, kind, backend)
  use _ <- result.try(call(socket, op_vindex_create, payload))
  Ok(Nil)
}

pub fn vindex_drop(socket: Socket, name: String) -> Result(Nil, SkegError) {
  let payload = encode_name(name)
  use _ <- result.try(call(socket, op_vindex_drop, payload))
  Ok(Nil)
}

pub type VindexInfo {
  VindexInfo(name: String, dim: Int, kind: Int, backend: Int, n_vectors: Int)
}

/// List every VINDEX on the server. Returns one entry per name with
/// `dim`, `kind` (0=f32 / 1=int8 / 2=binary), `backend` (0=flat /
/// 1=disk-vamana), and `n_vectors` aggregated across shards.
pub fn vindex_list(socket: Socket) -> Result(List(VindexInfo), SkegError) {
  use body <- result.try(call(socket, op_vindex_list, <<>>))
  decode_vindex_list(body)
}

pub type ShardStats {
  ShardStats(
    shard_id: Int,
    cache_bytes: Int,
    cache_evictions: Int,
    n_keys: Int,
    cache_budget: Int,
  )
}

/// Per-shard stats breakdown. The aggregate is the sum across these
/// rows; observability tooling (skeg-top, dashboards) renders one row
/// per shard.
pub fn shards(socket: Socket) -> Result(List(ShardStats), SkegError) {
  use body <- result.try(call(socket, op_shards, <<>>))
  decode_shards(body)
}

pub fn vset(
  socket: Socket,
  name: String,
  vec_id: Int,
  vector: List(Float),
) -> Result(Nil, SkegError) {
  let payload = encode_vset_payload(name, vec_id, vector)
  use _ <- result.try(call(socket, op_vset, payload))
  Ok(Nil)
}

pub fn vget(
  socket: Socket,
  name: String,
  vec_id: Int,
) -> Result(Option(List(Float)), SkegError) {
  let payload = encode_vget_payload(name, vec_id)
  case call(socket, op_vget, payload) {
    Ok(body) -> decode_vget_response(body) |> result.map(Some)
    Error(ServerError(code, _)) if code == err_not_found -> Ok(None)
    Error(other) -> Error(other)
  }
}

pub fn vdel(
  socket: Socket,
  name: String,
  vec_id: Int,
) -> Result(Bool, SkegError) {
  let payload = encode_vget_payload(name, vec_id)
  case call(socket, op_vdel, payload) {
    Ok(body) -> Ok(decode_bool_response(body))
    Error(ServerError(code, _)) if code == err_not_found -> Ok(False)
    Error(other) -> Error(other)
  }
}

pub fn vsearch(
  socket: Socket,
  name: String,
  query: List(Float),
  k: Int,
) -> Result(List(Hit), SkegError) {
  let payload = encode_vsearch_payload(name, query, k)
  use body <- result.try(call(socket, op_vsearch, payload))
  decode_vsearch_response(body)
}

// ── transport ────────────────────────────────────────────────────────

@external(erlang, "skeg_client_ffi", "tcp_connect")
fn tcp_connect(host: BitArray, port: Int) -> Result(SockHandle, String)

@external(erlang, "skeg_client_ffi", "tcp_send")
fn tcp_send(socket: SockHandle, data: BitArray) -> Result(Nil, String)

@external(erlang, "skeg_client_ffi", "tcp_recv")
fn tcp_recv(socket: SockHandle, n: Int) -> Result(BitArray, String)

@external(erlang, "skeg_client_ffi", "tcp_close")
fn tcp_close(socket: SockHandle) -> Result(Nil, String)

/// Send a request frame, read the response. Caller's req_id correlation
/// is implicit (we send one and immediately read one - no pipelining
/// in this simple client).
fn call(
  socket: Socket,
  op: Int,
  payload: BitArray,
) -> Result(BitArray, SkegError) {
  let payload_len = bit_array.byte_size(payload)
  let header = encode_header(op, 1, payload_len)
  let frame = bit_array.append(header, payload)
  use _ <- result.try(
    tcp_send(socket.handle, frame)
    |> result.map_error(IoError),
  )
  use head <- result.try(
    tcp_recv(socket.handle, header_len)
    |> result.map_error(IoError),
  )
  use #(resp_op, resp_len) <- result.try(decode_header(head))
  use body <- result.try(case resp_len {
    0 -> Ok(<<>>)
    n ->
      tcp_recv(socket.handle, n)
      |> result.map_error(IoError)
  })
  case resp_op {
    code if code == op_ok -> Ok(body)
    code if code == op_err -> Error(decode_err(body))
    _ -> Error(ProtocolError("unexpected response op"))
  }
}

// ── header encode/decode ─────────────────────────────────────────────

fn encode_header(op: Int, req_id: Int, payload_len: Int) -> BitArray {
  <<
    magic:size(16)-little,
    version:size(8),
    op:size(8),
    0:size(32)-little,
    // flags
    req_id:size(64)-little,
    payload_len:size(32)-little,
    0:size(32)-little,
    // reserved
  >>
}

fn decode_header(buf: BitArray) -> Result(#(Int, Int), SkegError) {
  case buf {
    <<
      m:size(16)-little,
      v:size(8),
      op:size(8),
      _flags:size(32)-little,
      _req_id:size(64)-little,
      payload_len:size(32)-little,
      _reserved:size(32)-little,
    >>
      if m == magic && v == version
    -> Ok(#(op, payload_len))
    _ -> Error(ProtocolError("bad header"))
  }
}

// ── payload encoders ─────────────────────────────────────────────────

fn encode_key_payload(key: BitArray) -> BitArray {
  let key_len = bit_array.byte_size(key)
  bit_array.append(<<key_len:size(16)-little>>, key)
}

fn encode_set_payload(key: BitArray, value: BitArray) -> BitArray {
  let key_len = bit_array.byte_size(key)
  let val_len = bit_array.byte_size(value)
  let head = <<key_len:size(16)-little, val_len:size(32)-little>>
  bit_array.concat([head, key, value])
}

fn encode_mget_payload(keys: List(BitArray)) -> BitArray {
  let n = list.length(keys)
  let parts =
    list.map(keys, fn(k) {
      let kl = bit_array.byte_size(k)
      bit_array.append(<<kl:size(16)-little>>, k)
    })
  bit_array.concat([<<n:size(32)-little>>, ..parts])
}

fn encode_name(name: String) -> BitArray {
  let bytes = bit_array.from_string(name)
  let n = bit_array.byte_size(bytes)
  bit_array.append(<<n:size(16)-little>>, bytes)
}

fn encode_f32_vec(v: List(Float)) -> BitArray {
  let dim = list.length(v)
  let floats =
    list.fold(v, <<>>, fn(acc, x) {
      bit_array.append(acc, <<x:size(32)-little-float>>)
    })
  bit_array.append(<<dim:size(32)-little>>, floats)
}

fn kind_to_byte(k: Kind) -> Int {
  case k {
    KindF32 -> 0
    KindInt8 -> 1
    KindBinary -> 2
  }
}

fn backend_to_byte(b: Backend) -> Int {
  case b {
    BackendFlat -> 0
    BackendDiskVamana -> 1
  }
}

fn encode_vindex_create_payload(
  name: String,
  dim: Int,
  kind: Kind,
  backend: Backend,
) -> BitArray {
  let name_part = encode_name(name)
  let tail = <<
    dim:size(32)-little,
    { kind_to_byte(kind) }:size(8),
    { backend_to_byte(backend) }:size(8),
  >>
  bit_array.append(name_part, tail)
}

fn encode_vset_payload(
  name: String,
  vec_id: Int,
  vector: List(Float),
) -> BitArray {
  bit_array.concat([
    encode_name(name),
    <<vec_id:size(64)-little>>,
    encode_f32_vec(vector),
  ])
}

fn encode_vget_payload(name: String, vec_id: Int) -> BitArray {
  bit_array.append(encode_name(name), <<vec_id:size(64)-little>>)
}

fn encode_vsearch_payload(
  name: String,
  query: List(Float),
  k: Int,
) -> BitArray {
  bit_array.concat([
    encode_name(name),
    <<k:size(32)-little>>,
    encode_f32_vec(query),
    <<0:size(32)-little>>,
    // l_search = 0 (use index default)
  ])
}

// ── response decoders ────────────────────────────────────────────────

fn decode_value_response(body: BitArray) -> Result(BitArray, SkegError) {
  case body {
    <<vlen:size(32)-little, rest:bytes>> ->
      case bit_array.slice(rest, 0, vlen) {
        Ok(value) -> Ok(value)
        Error(_) -> Error(ProtocolError("value response truncated"))
      }
    _ -> Error(ProtocolError("value response too short"))
  }
}

fn decode_bool_response(body: BitArray) -> Bool {
  case body {
    <<b:size(8), _rest:bytes>> -> b != 0
    _ -> False
  }
}

fn decode_mget_response(
  body: BitArray,
) -> Result(List(Option(BitArray)), SkegError) {
  case body {
    <<n:size(32)-little, rest:bytes>> -> read_mget_items(rest, n, [])
    _ -> Error(ProtocolError("mget response too short"))
  }
}

fn read_mget_items(
  buf: BitArray,
  remaining: Int,
  acc: List(Option(BitArray)),
) -> Result(List(Option(BitArray)), SkegError) {
  case remaining {
    0 -> Ok(list.reverse(acc))
    _ ->
      case buf {
        <<status:size(8), rest:bytes>> ->
          case status {
            0 ->
              case rest {
                <<vlen:size(32)-little, rest2:bytes>> ->
                  case bit_array.slice(rest2, 0, vlen) {
                    Ok(value) -> {
                      let tail = drop_bytes(rest2, vlen)
                      read_mget_items(tail, remaining - 1, [Some(value), ..acc])
                    }
                    Error(_) -> Error(ProtocolError("mget value truncated"))
                  }
                _ -> Error(ProtocolError("mget length truncated"))
              }
            _ -> read_mget_items(rest, remaining - 1, [None, ..acc])
          }
        _ -> Error(ProtocolError("mget status byte truncated"))
      }
  }
}

fn drop_bytes(buf: BitArray, n: Int) -> BitArray {
  case bit_array.slice(buf, n, bit_array.byte_size(buf) - n) {
    Ok(b) -> b
    Error(_) -> <<>>
  }
}

fn decode_vget_response(body: BitArray) -> Result(List(Float), SkegError) {
  use raw <- result.try(decode_value_response(body))
  decode_f32_list(raw, [])
}

fn decode_f32_list(
  buf: BitArray,
  acc: List(Float),
) -> Result(List(Float), SkegError) {
  case buf {
    <<>> -> Ok(list.reverse(acc))
    <<x:size(32)-little-float, rest:bytes>> -> decode_f32_list(rest, [x, ..acc])
    _ -> Error(ProtocolError("vector body not aligned to f32"))
  }
}

fn decode_vsearch_response(body: BitArray) -> Result(List(Hit), SkegError) {
  case body {
    <<n:size(32)-little, rest:bytes>> -> read_hits(rest, n, [])
    _ -> Error(ProtocolError("vsearch response too short"))
  }
}

fn read_hits(
  buf: BitArray,
  remaining: Int,
  acc: List(Hit),
) -> Result(List(Hit), SkegError) {
  case remaining {
    0 -> Ok(list.reverse(acc))
    _ ->
      case buf {
        <<id:size(64)-little, score:size(32)-little-float, rest:bytes>> ->
          read_hits(rest, remaining - 1, [Hit(id, score), ..acc])
        _ -> Error(ProtocolError("vsearch hit truncated"))
      }
  }
}

fn decode_vindex_list(body: BitArray) -> Result(List(VindexInfo), SkegError) {
  case body {
    <<n:size(32)-little, rest:bytes>> -> read_vindex_rows(rest, n, [])
    _ -> Error(ProtocolError("vindex_list response too short"))
  }
}

fn read_vindex_rows(
  buf: BitArray,
  remaining: Int,
  acc: List(VindexInfo),
) -> Result(List(VindexInfo), SkegError) {
  case remaining {
    0 -> Ok(list.reverse(acc))
    _ ->
      case buf {
        <<nlen:size(16)-little, rest1:bytes>> ->
          case bit_array.slice(rest1, 0, nlen) {
            Ok(name_bytes) ->
              case bit_array.to_string(name_bytes) {
                Ok(name) -> {
                  let after_name = drop_bytes(rest1, nlen)
                  case after_name {
                    <<
                      dim:size(32)-little,
                      kind:size(8),
                      backend:size(8),
                      n_vec:size(64)-little,
                      tail:bytes,
                    >> -> {
                      let info = VindexInfo(name, dim, kind, backend, n_vec)
                      read_vindex_rows(tail, remaining - 1, [info, ..acc])
                    }
                    _ -> Error(ProtocolError("vindex_list row truncated"))
                  }
                }
                Error(_) -> Error(ProtocolError("vindex name not UTF-8"))
              }
            Error(_) -> Error(ProtocolError("vindex_list name truncated"))
          }
        _ -> Error(ProtocolError("vindex_list nlen truncated"))
      }
  }
}

fn decode_shards(body: BitArray) -> Result(List(ShardStats), SkegError) {
  case body {
    <<n:size(32)-little, rest:bytes>> -> read_shard_rows(rest, n, [])
    _ -> Error(ProtocolError("shards response too short"))
  }
}

fn read_shard_rows(
  buf: BitArray,
  remaining: Int,
  acc: List(ShardStats),
) -> Result(List(ShardStats), SkegError) {
  case remaining {
    0 -> Ok(list.reverse(acc))
    _ ->
      case buf {
        <<
          sid:size(32)-little,
          cb:size(64)-little,
          evict:size(64)-little,
          nk:size(64)-little,
          bud:size(64)-little,
          tail:bytes,
        >> -> {
          let stats = ShardStats(sid, cb, evict, nk, bud)
          read_shard_rows(tail, remaining - 1, [stats, ..acc])
        }
        _ -> Error(ProtocolError("shards row truncated"))
      }
  }
}

/// Decode an `op_err` response body into a `ServerError`. Public so the
/// wire-level decoding of the error-code byte (including codes this
/// build does not recognise, such as a future addition past
/// `err_backpressure`) can be exercised directly in tests without a
/// live server.
pub fn decode_err(body: BitArray) -> SkegError {
  case body {
    <<code:size(8), msg_len:size(8), rest:bytes>> ->
      case bit_array.slice(rest, 0, msg_len) {
        Ok(msg_bytes) ->
          case bit_array.to_string(msg_bytes) {
            Ok(msg) -> ServerError(code, msg)
            Error(_) -> ServerError(code, "")
          }
        Error(_) -> ServerError(code, "")
      }
    _ -> ServerError(0, "")
  }
}
