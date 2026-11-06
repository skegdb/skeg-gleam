//// RESP2 and RESP3 wire codec.
////
//// The codec is pure: it never touches a socket. `decode` reads one frame
//// from the front of a buffer and returns the bytes that follow it, so a
//// connection keeps one growing buffer and calls `decode` again after every
//// read:
////
//// ```gleam
//// case resp_codec.decode(buffer) {
////   Complete(value, rest) -> // use `value`, keep `rest` for the next reply
////   Incomplete -> // read more bytes, append them to `buffer`, decode again
////   Invalid(reason) -> // the stream is corrupt: close the connection
//// }
//// ```
////
//// Errors sent by the server (`-ERR ...`, `!<len>`) are values, not decode
//// failures: a batch reply can hold an error next to successful results.
////
//// The decoder enforces the same limits as the skeg server's own parser, so
//// a misbehaving peer cannot make the client buffer or recurse without bound.
//// Streamed aggregates (`*?`), streamed strings (`$?`) and attributes (`|`)
//// are not supported; skeg never sends them.

import gleam/bit_array
import gleam/bool
import gleam/bytes_tree.{type BytesTree}
import gleam/float
import gleam/int
import gleam/list
import gleam/result
import gleam/string

/// Largest bulk string, blob error or verbatim string payload, in bytes.
pub const max_bulk_bytes = 67_108_864

/// Largest number of elements in an array, set or push, and of pairs in a map.
pub const max_aggregate_count = 1_048_576

/// Deepest aggregate nesting. A top-level scalar is at depth 0.
pub const max_depth = 128

/// Longest length, count or integer line, without its CRLF. A signed 64-bit
/// integer needs at most 20 characters.
pub const max_header_bytes = 20

/// A RESP3 double. Erlang floats cannot hold infinities or NaN, so those are
/// separate constructors.
pub type Double {
  Finite(Float)
  Infinity
  NegativeInfinity
  NotANumber
}

pub type Value {
  /// `+<text>`
  SimpleString(String)
  /// `-<text>`: the whole line, error code included.
  SimpleError(String)
  /// `:<n>`, a signed 64-bit integer.
  Integer(Int)
  /// `$<len>`: binary-safe bytes.
  BulkString(BitArray)
  /// `_`, `$-1` or `*-1`.
  Null
  /// `*<n>`
  Array(List(Value))
  /// `#t` or `#f`
  Boolean(Bool)
  /// `,<double>`
  Double(Double)
  /// `(<digits>`, held exactly.
  BigNumber(Int)
  /// `!<len>`: the payload split at its first space.
  BlobError(code: String, message: String)
  /// `=<len>`: a three-character format such as `txt` and the data after it.
  Verbatim(format: String, data: BitArray)
  /// `%<n>`: pairs in the order the server sent them.
  Map(List(#(Value, Value)))
  /// `~<n>`
  Set(List(Value))
  /// `><n>`: an out-of-band message pushed by the server.
  Push(List(Value))
}

/// Why a buffer cannot be a valid RESP stream. Every one of these means the
/// connection is out of step with the server and must be closed.
pub type DecodeError {
  /// The first byte of a frame is not a supported type marker.
  UnknownMarker(Int)
  InvalidUtf8
  /// A line that should hold an integer does not, or it is out of range.
  InvalidInteger(String)
  InvalidLength(Int)
  /// A length, count or integer line exceeds `max_header_bytes`.
  HeaderTooLong
  BulkTooLarge(Int)
  AggregateTooLarge(Int)
  NestingTooDeep
  /// A length-prefixed payload is not followed by CRLF.
  MissingTerminator
  InvalidBoolean
  InvalidDouble(String)
  InvalidVerbatim
  /// `_` is followed by bytes before its CRLF.
  UnexpectedPayload
}

pub type Decoded {
  /// One whole frame, and the unread bytes that follow it.
  Complete(value: Value, rest: BitArray)
  /// The buffer is a valid start of a frame; more bytes are needed.
  Incomplete
  Invalid(DecodeError)
}

const min_i64 = -9_223_372_036_854_775_808

const max_i64 = 9_223_372_036_854_775_807

// ── Encoding ─────────────────────────────────────────────────────────

/// Encodes a command as an array of bulk strings, the only request form the
/// server accepts. Arguments are sent byte for byte.
pub fn encode_command(parts: List(BitArray)) -> BitArray {
  parts
  |> list.fold(header("*", list.length(parts)), fn(tree, part) {
    tree
    |> bytes_tree.append_tree(header("$", bit_array.byte_size(part)))
    |> bytes_tree.append(part)
    |> bytes_tree.append(<<"\r\n">>)
  })
  |> bytes_tree.to_bit_array
}

fn header(marker: String, count: Int) -> BytesTree {
  bytes_tree.from_string(marker <> int.to_string(count) <> "\r\n")
}

// ── Decoding ─────────────────────────────────────────────────────────

/// Decodes the first frame in `buffer`.
///
/// `Incomplete` is returned only while the buffer could still become a valid
/// frame: oversized lengths and malformed headers are rejected as soon as
/// they are visible, without waiting for the bytes they announce.
pub fn decode(buffer: BitArray) -> Decoded {
  decode_at(buffer, 0)
}

fn decode_at(buffer: BitArray, depth: Int) -> Decoded {
  case buffer {
    <<>> -> Incomplete
    _ if depth > max_depth -> Invalid(NestingTooDeep)
    <<"+", body:bytes>> -> text_line(body, SimpleString)
    <<"-", body:bytes>> -> text_line(body, SimpleError)
    <<":", body:bytes>> -> integer(body)
    <<"$", body:bytes>> -> bulk(body)
    <<"*", body:bytes>> -> aggregate(body, depth, ArrayKind)
    <<"%", body:bytes>> -> aggregate(body, depth, MapKind)
    <<"~", body:bytes>> -> aggregate(body, depth, SetKind)
    <<">", body:bytes>> -> aggregate(body, depth, PushKind)
    <<"_", body:bytes>> -> null(body)
    <<"#", body:bytes>> -> boolean(body)
    <<",", body:bytes>> -> double(body)
    <<"(", body:bytes>> -> big_number(body)
    <<"!", body:bytes>> -> blob_error(body)
    <<"=", body:bytes>> -> verbatim(body)
    <<marker, _:bits>> -> Invalid(UnknownMarker(marker))
    // Fewer than eight bits: the first byte has not fully arrived.
    _ -> Incomplete
  }
}

// ── Lines ────────────────────────────────────────────────────────────

type Line {
  Line(text: BitArray, rest: BitArray)
  NoLineYet
  LineTooLong
}

/// Splits `buffer` at its first CRLF. A line longer than `limit` bytes is
/// rejected as soon as `limit + 1` bytes without a CRLF have arrived.
fn split_line(buffer: BitArray, limit: Int) -> Line {
  find_crlf(buffer, buffer, 0, limit)
}

fn find_crlf(buffer: BitArray, scan: BitArray, index: Int, limit: Int) -> Line {
  case scan {
    <<"\r\n", _:bytes>> ->
      case buffer {
        <<text:bytes-size(index), "\r\n", rest:bytes>> -> Line(text, rest)
        _ -> NoLineYet
      }
    <<"\r">> | <<>> -> NoLineYet
    <<_, _:bytes>> if index >= limit -> LineTooLong
    <<_, rest:bytes>> -> find_crlf(buffer, rest, index + 1, limit)
    _ -> NoLineYet
  }
}

/// Reads a line and hands its UTF-8 text to `next`.
fn with_text(
  body: BitArray,
  limit: Int,
  next: fn(String, BitArray) -> Decoded,
) -> Decoded {
  case split_line(body, limit) {
    NoLineYet -> Incomplete
    LineTooLong -> Invalid(HeaderTooLong)
    Line(text, rest) ->
      case bit_array.to_string(text) {
        Ok(text) -> next(text, rest)
        Error(Nil) -> Invalid(InvalidUtf8)
      }
  }
}

/// Reads a length or count line and hands the number to `next`.
fn with_number(body: BitArray, next: fn(Int, BitArray) -> Decoded) -> Decoded {
  use text, rest <- with_text(body, max_header_bytes)
  case parse_i64(text) {
    Ok(n) -> next(n, rest)
    Error(Nil) -> Invalid(InvalidInteger(text))
  }
}

fn text_line(body: BitArray, wrap: fn(String) -> Value) -> Decoded {
  use text, rest <- with_text(body, max_bulk_bytes)
  Complete(wrap(text), rest)
}

fn integer(body: BitArray) -> Decoded {
  use n, rest <- with_number(body)
  Complete(Integer(n), rest)
}

fn null(body: BitArray) -> Decoded {
  case body {
    <<"\r\n", rest:bytes>> -> Complete(Null, rest)
    <<>> | <<"\r">> -> Incomplete
    _ -> Invalid(UnexpectedPayload)
  }
}

fn boolean(body: BitArray) -> Decoded {
  case body {
    <<"t\r\n", rest:bytes>> -> Complete(Boolean(True), rest)
    <<"f\r\n", rest:bytes>> -> Complete(Boolean(False), rest)
    <<>> | <<"t">> | <<"f">> | <<"t\r">> | <<"f\r">> -> Incomplete
    _ -> Invalid(InvalidBoolean)
  }
}

fn double(body: BitArray) -> Decoded {
  use text, rest <- with_text(body, max_bulk_bytes)
  case parse_double(text) {
    Ok(value) -> Complete(Double(value), rest)
    Error(Nil) -> Invalid(InvalidDouble(text))
  }
}

fn big_number(body: BitArray) -> Decoded {
  use text, rest <- with_text(body, max_bulk_bytes)
  let digits = case text {
    "-" <> digits | "+" <> digits -> digits
    digits -> digits
  }
  case is_digits(digits), int.parse(text) {
    True, Ok(n) -> Complete(BigNumber(n), rest)
    _, _ -> Invalid(InvalidInteger(text))
  }
}

// ── Length-prefixed payloads ─────────────────────────────────────────

fn bulk(body: BitArray) -> Decoded {
  use length, rest <- with_number(body)
  case length {
    -1 -> Complete(Null, rest)
    _ -> {
      use payload, rest <- with_payload(length, rest)
      Complete(BulkString(payload), rest)
    }
  }
}

fn blob_error(body: BitArray) -> Decoded {
  use length, rest <- with_number(body)
  use payload, rest <- with_payload(length, rest)
  case bit_array.to_string(payload) {
    Error(Nil) -> Invalid(InvalidUtf8)
    Ok(text) ->
      case string.split_once(text, " ") {
        Ok(#(code, message)) -> Complete(BlobError(code, message), rest)
        Error(Nil) -> Complete(BlobError(text, ""), rest)
      }
  }
}

fn verbatim(body: BitArray) -> Decoded {
  use length, rest <- with_number(body)
  case length >= 0 && length < 4 {
    True -> Invalid(InvalidVerbatim)
    False -> {
      use payload, rest <- with_payload(length, rest)
      case payload {
        <<format:bytes-size(3), ":", data:bytes>> ->
          case bit_array.to_string(format) {
            Ok(format) -> Complete(Verbatim(format, data), rest)
            Error(Nil) -> Invalid(InvalidUtf8)
          }
        _ -> Invalid(InvalidVerbatim)
      }
    }
  }
}

/// Takes `length` bytes followed by CRLF. A missing CRLF is reported only
/// once the bytes where it belongs have arrived.
fn with_payload(
  length: Int,
  body: BitArray,
  next: fn(BitArray, BitArray) -> Decoded,
) -> Decoded {
  case length {
    _ if length < 0 -> Invalid(InvalidLength(length))
    _ if length > max_bulk_bytes -> Invalid(BulkTooLarge(length))
    _ ->
      case body {
        <<payload:bytes-size(length), "\r\n", rest:bytes>> ->
          next(payload, rest)
        _ ->
          case bit_array.byte_size(body) >= length + 2 {
            True -> Invalid(MissingTerminator)
            False -> Incomplete
          }
      }
  }
}

// ── Aggregates ───────────────────────────────────────────────────────

type AggregateKind {
  ArrayKind
  MapKind
  SetKind
  PushKind
}

fn aggregate(body: BitArray, depth: Int, kind: AggregateKind) -> Decoded {
  use count, rest <- with_number(body)
  case count, kind {
    -1, ArrayKind -> Complete(Null, rest)
    _, _ if count < 0 -> Invalid(InvalidLength(count))
    _, _ if count > max_aggregate_count -> Invalid(AggregateTooLarge(count))
    _, MapKind -> {
      use items, rest <- elements(rest, depth + 1, 2 * count, [])
      Complete(Map(pairs(items, [])), rest)
    }
    _, ArrayKind -> {
      use items, rest <- elements(rest, depth + 1, count, [])
      Complete(Array(items), rest)
    }
    _, SetKind -> {
      use items, rest <- elements(rest, depth + 1, count, [])
      Complete(Set(items), rest)
    }
    _, PushKind -> {
      use items, rest <- elements(rest, depth + 1, count, [])
      Complete(Push(items), rest)
    }
  }
}

fn elements(
  buffer: BitArray,
  depth: Int,
  remaining: Int,
  acc: List(Value),
  next: fn(List(Value), BitArray) -> Decoded,
) -> Decoded {
  case remaining {
    0 -> next(list.reverse(acc), buffer)
    _ ->
      case decode_at(buffer, depth) {
        Complete(value, rest) ->
          elements(rest, depth, remaining - 1, [value, ..acc], next)
        other -> other
      }
  }
}

fn pairs(
  items: List(Value),
  acc: List(#(Value, Value)),
) -> List(#(Value, Value)) {
  case items {
    [key, value, ..rest] -> pairs(rest, [#(key, value), ..acc])
    _ -> list.reverse(acc)
  }
}

// ── Numbers ──────────────────────────────────────────────────────────

fn parse_i64(text: String) -> Result(Int, Nil) {
  let digits = case text {
    "-" <> digits | "+" <> digits -> digits
    digits -> digits
  }
  use <- bool.guard(!is_digits(digits), Error(Nil))
  use n <- result.try(int.parse(text))
  case n >= min_i64 && n <= max_i64 {
    True -> Ok(n)
    False -> Error(Nil)
  }
}

/// Accepts the double syntax the server can produce and the RESP3 spec
/// allows: an optional sign, digits with an optional fraction (either side of
/// the point may be empty, not both), an optional exponent, or `inf` / `nan`
/// in any case.
fn parse_double(text: String) -> Result(Double, Nil) {
  let #(negative, unsigned) = case text {
    "-" <> rest -> #(True, rest)
    "+" <> rest -> #(False, rest)
    rest -> #(False, rest)
  }
  case string.lowercase(unsigned), negative {
    "inf", False | "infinity", False -> Ok(Infinity)
    "inf", True | "infinity", True -> Ok(NegativeInfinity)
    "nan", _ -> Ok(NotANumber)
    lowered, _ -> {
      let #(mantissa, exponent) = case string.split_once(lowered, "e") {
        Ok(#(mantissa, exponent)) -> #(mantissa, Ok(exponent))
        Error(Nil) -> #(lowered, Error(Nil))
      }
      let #(whole, fraction) = case string.split_once(mantissa, ".") {
        Ok(parts) -> parts
        Error(Nil) -> #(mantissa, "")
      }
      use <- bool.guard(whole == "" && fraction == "", Error(Nil))
      use <- bool.guard(!is_digits_or_empty(whole), Error(Nil))
      use <- bool.guard(!is_digits_or_empty(fraction), Error(Nil))
      use exponent <- result.try(case exponent {
        Error(Nil) -> Ok("0")
        Ok("-" <> digits) -> exponent_digits(digits, "-")
        Ok("+" <> digits) -> exponent_digits(digits, "")
        Ok(digits) -> exponent_digits(digits, "")
      })
      // Erlang only parses the full `D.DeN` form.
      let sign = case negative {
        True -> "-"
        False -> ""
      }
      let canonical =
        sign <> or_zero(whole) <> "." <> or_zero(fraction) <> "e" <> exponent
      float.parse(canonical) |> result.map(Finite)
    }
  }
}

fn exponent_digits(digits: String, sign: String) -> Result(String, Nil) {
  case is_digits(digits) {
    True -> Ok(sign <> digits)
    False -> Error(Nil)
  }
}

fn or_zero(digits: String) -> String {
  case digits {
    "" -> "0"
    _ -> digits
  }
}

fn is_digits(text: String) -> Bool {
  text != "" && is_digits_or_empty(text)
}

fn is_digits_or_empty(text: String) -> Bool {
  text
  |> bit_array.from_string
  |> all_ascii_digits
}

fn all_ascii_digits(bytes: BitArray) -> Bool {
  case bytes {
    <<>> -> True
    <<byte, rest:bytes>> if byte >= 0x30 && byte <= 0x39 ->
      all_ascii_digits(rest)
    _ -> False
  }
}
