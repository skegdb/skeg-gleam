//// RESP2 and RESP3 wire codec.
////
//// The codec is pure: it never touches a socket. `decode` reads one frame
//// from the front of a buffer. When the frame is not complete it returns a
//// `Decoder` holding its progress; `feed` that decoder the next bytes from
//// the socket and it resumes where it stopped, so a reply arriving in many
//// fragments is examined once, not once per fragment:
////
//// ```gleam
//// case resp_codec.feed(decoder, bytes) {
////   Complete(value, rest) -> // use `value`; `rest` starts the next frame
////   Incomplete(decoder) -> // read more bytes and feed them to `decoder`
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
  /// The bytes so far are a valid start of a frame. Pass the decoder more
  /// bytes with `feed`.
  Incomplete(Decoder)
  Invalid(DecodeError)
}

/// Progress through one frame: the bytes not yet consumed, the element being
/// read, and the aggregates still open around it.
pub opaque type Decoder {
  Decoder(
    buffer: BitArray,
    element: Element,
    open: List(Open),
    depth: Int,
    examined: Int,
  )
}

type Element {
  /// The next byte is a type marker.
  AtMarker
  /// Reading the line after `marker`; the first `scanned` bytes of the
  /// buffer hold no CRLF.
  InLine(marker: Int, scanned: Int)
  /// Waiting for `length` payload bytes and their CRLF.
  InPayload(marker: Int, length: Int)
}

type Open {
  Open(kind: AggregateKind, remaining: Int, items: List(Value))
}

type AggregateKind {
  ArrayKind
  MapKind
  SetKind
  PushKind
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
  feed(new_decoder(), buffer)
}

/// A decoder that has not read anything yet.
pub fn new_decoder() -> Decoder {
  Decoder(buffer: <<>>, element: AtMarker, open: [], depth: 0, examined: 0)
}

/// Appends `bytes` to what the decoder has buffered and continues decoding.
pub fn feed(decoder: Decoder, bytes: BitArray) -> Decoded {
  run(Decoder(..decoder, buffer: <<decoder.buffer:bits, bytes:bits>>))
}

/// How many bytes the decoder has examined since it was created. Every byte
/// is examined at most once, however the input is fragmented, so this never
/// exceeds the number of bytes fed.
pub fn examined_bytes(decoder: Decoder) -> Int {
  decoder.examined
}

fn run(decoder: Decoder) -> Decoded {
  case decoder.element {
    AtMarker -> at_marker(decoder)
    InLine(marker:, scanned:) -> in_line(decoder, marker, scanned)
    InPayload(marker:, length:) -> in_payload(decoder, marker, length)
  }
}

fn at_marker(decoder: Decoder) -> Decoded {
  case decoder.buffer {
    <<>> -> Incomplete(decoder)
    _ if decoder.depth > max_depth -> Invalid(NestingTooDeep)
    <<marker, rest:bytes>> ->
      case line_limit(marker) {
        Ok(_) ->
          run(
            Decoder(
              ..decoder,
              buffer: rest,
              element: InLine(marker:, scanned: 0),
              examined: decoder.examined + 1,
            ),
          )
        Error(Nil) -> Invalid(UnknownMarker(marker))
      }
    // Fewer than eight bits: the marker has not fully arrived.
    _ -> Incomplete(decoder)
  }
}

/// The longest line each marker allows before its CRLF, and the error for a
/// longer one. `_` takes no payload and `#` a single character, so extra
/// bytes there are rejected before any CRLF arrives.
fn line_limit(marker: Int) -> Result(#(Int, DecodeError), Nil) {
  case marker {
    0x2B | 0x2D | 0x2C | 0x28 -> Ok(#(max_bulk_bytes, HeaderTooLong))
    0x3A | 0x24 | 0x2A | 0x25 | 0x7E | 0x3E | 0x21 | 0x3D ->
      Ok(#(max_header_bytes, HeaderTooLong))
    0x5F -> Ok(#(0, UnexpectedPayload))
    0x23 -> Ok(#(1, InvalidBoolean))
    _ -> Error(Nil)
  }
}

// ── Lines ────────────────────────────────────────────────────────────

/// The outcome of looking for a CRLF. `steps` counts the bytes the scan
/// examined, CRLF included.
type Scan {
  Found(line: BitArray, rest: BitArray, steps: Int)
  /// No CRLF yet; resume scanning at `resume`.
  NotYet(resume: Int, steps: Int)
  TooLong
}

fn in_line(decoder: Decoder, marker: Int, scanned: Int) -> Decoded {
  case line_limit(marker) {
    Error(Nil) -> Invalid(UnknownMarker(marker))
    Ok(#(limit, too_long)) ->
      case scan(decoder.buffer, scanned, limit) {
        TooLong -> Invalid(too_long)
        NotYet(resume:, steps:) ->
          Incomplete(
            Decoder(
              ..decoder,
              element: InLine(marker:, scanned: resume),
              examined: decoder.examined + steps,
            ),
          )
        Found(line:, rest:, steps:) ->
          Decoder(
            ..decoder,
            buffer: rest,
            element: AtMarker,
            examined: decoder.examined + steps,
          )
          |> line_value(marker, line)
      }
  }
}

/// Looks for CRLF in `buffer` from byte `from`, the bytes before it being
/// known to hold none. A CR at the very end is left for the next scan, since
/// its LF may be in the next fragment.
fn scan(buffer: BitArray, from: Int, limit: Int) -> Scan {
  case buffer {
    <<_:bytes-size(from), unscanned:bytes>> ->
      scan_loop(buffer, unscanned, from, limit, 0)
    _ -> NotYet(resume: from, steps: 0)
  }
}

fn scan_loop(
  buffer: BitArray,
  unscanned: BitArray,
  index: Int,
  limit: Int,
  steps: Int,
) -> Scan {
  case unscanned {
    <<"\r\n", _:bytes>> ->
      case buffer {
        <<line:bytes-size(index), "\r\n", rest:bytes>> ->
          Found(line:, rest:, steps: steps + 2)
        _ -> NotYet(resume: index, steps:)
      }
    <<"\r">> | <<>> -> NotYet(resume: index, steps:)
    <<_, _:bytes>> if index >= limit -> TooLong
    <<_, tail:bytes>> -> scan_loop(buffer, tail, index + 1, limit, steps + 1)
    _ -> NotYet(resume: index, steps:)
  }
}

fn line_value(decoder: Decoder, marker: Int, line: BitArray) -> Decoded {
  use text <- with_utf8(line)
  case marker {
    // +
    0x2B -> emit(decoder, SimpleString(text))
    // -
    0x2D -> emit(decoder, SimpleError(text))
    // :
    0x3A -> {
      use n <- with_i64(text)
      emit(decoder, Integer(n))
    }
    // ,
    0x2C ->
      case parse_double(text) {
        Ok(value) -> emit(decoder, Double(value))
        Error(Nil) -> Invalid(InvalidDouble(text))
      }
    // (
    0x28 ->
      case is_signed_digits(text), int.parse(text) {
        True, Ok(n) -> emit(decoder, BigNumber(n))
        _, _ -> Invalid(InvalidInteger(text))
      }
    // _
    0x5F -> emit(decoder, Null)
    // #
    0x23 ->
      case text {
        "t" -> emit(decoder, Boolean(True))
        "f" -> emit(decoder, Boolean(False))
        _ -> Invalid(InvalidBoolean)
      }
    // $
    0x24 -> {
      use length <- with_i64(text)
      case length {
        -1 -> emit(decoder, Null)
        _ -> start_payload(decoder, marker, length)
      }
    }
    // !
    0x21 -> {
      use length <- with_i64(text)
      start_payload(decoder, marker, length)
    }
    // =
    0x3D -> {
      use length <- with_i64(text)
      case length >= 0 && length < 4 {
        True -> Invalid(InvalidVerbatim)
        False -> start_payload(decoder, marker, length)
      }
    }
    // * % ~ >
    _ -> {
      use count <- with_i64(text)
      start_aggregate(decoder, aggregate_kind(marker), count)
    }
  }
}

fn with_utf8(bytes: BitArray, next: fn(String) -> Decoded) -> Decoded {
  case bit_array.to_string(bytes) {
    Ok(text) -> next(text)
    Error(Nil) -> Invalid(InvalidUtf8)
  }
}

fn with_i64(text: String, next: fn(Int) -> Decoded) -> Decoded {
  case parse_i64(text) {
    Ok(n) -> next(n)
    Error(Nil) -> Invalid(InvalidInteger(text))
  }
}

// ── Length-prefixed payloads ─────────────────────────────────────────

fn start_payload(decoder: Decoder, marker: Int, length: Int) -> Decoded {
  case length {
    _ if length < 0 -> Invalid(InvalidLength(length))
    _ if length > max_bulk_bytes -> Invalid(BulkTooLarge(length))
    _ -> run(Decoder(..decoder, element: InPayload(marker:, length:)))
  }
}

/// Waits for `length` bytes and their CRLF. A missing CRLF is reported only
/// once the bytes where it belongs have arrived.
fn in_payload(decoder: Decoder, marker: Int, length: Int) -> Decoded {
  case decoder.buffer {
    <<payload:bytes-size(length), "\r\n", rest:bytes>> ->
      Decoder(
        ..decoder,
        buffer: rest,
        element: AtMarker,
        examined: decoder.examined + length + 2,
      )
      |> payload_value(marker, payload)
    _ ->
      case bit_array.byte_size(decoder.buffer) >= length + 2 {
        True -> Invalid(MissingTerminator)
        False -> Incomplete(decoder)
      }
  }
}

fn payload_value(decoder: Decoder, marker: Int, payload: BitArray) -> Decoded {
  case marker {
    // !
    0x21 -> {
      use text <- with_utf8(payload)
      case string.split_once(text, " ") {
        Ok(#(code, message)) -> emit(decoder, BlobError(code:, message:))
        Error(Nil) -> emit(decoder, BlobError(code: text, message: ""))
      }
    }
    // =
    0x3D ->
      case payload {
        <<format:bytes-size(3), ":", data:bytes>> -> {
          use format <- with_utf8(format)
          emit(decoder, Verbatim(format:, data:))
        }
        _ -> Invalid(InvalidVerbatim)
      }
    // $
    _ -> emit(decoder, BulkString(payload))
  }
}

// ── Aggregates ───────────────────────────────────────────────────────

fn aggregate_kind(marker: Int) -> AggregateKind {
  case marker {
    0x25 -> MapKind
    0x7E -> SetKind
    0x3E -> PushKind
    _ -> ArrayKind
  }
}

fn start_aggregate(
  decoder: Decoder,
  kind: AggregateKind,
  count: Int,
) -> Decoded {
  case count, kind {
    -1, ArrayKind -> emit(decoder, Null)
    _, _ if count < 0 -> Invalid(InvalidLength(count))
    _, _ if count > max_aggregate_count -> Invalid(AggregateTooLarge(count))
    0, _ -> emit(decoder, close_aggregate(kind, []))
    _, MapKind ->
      open_aggregate(decoder, Open(kind:, remaining: 2 * count, items: []))
    _, _ -> open_aggregate(decoder, Open(kind:, remaining: count, items: []))
  }
}

fn open_aggregate(decoder: Decoder, open: Open) -> Decoded {
  run(
    Decoder(..decoder, open: [open, ..decoder.open], depth: decoder.depth + 1),
  )
}

/// Hands a finished value to the innermost open aggregate, closing every
/// aggregate it completes, or returns it when no aggregate is open.
fn emit(decoder: Decoder, value: Value) -> Decoded {
  case decoder.open {
    [] -> Complete(value, decoder.buffer)
    [Open(kind:, remaining: 1, items:), ..outer] ->
      Decoder(..decoder, open: outer, depth: decoder.depth - 1)
      |> emit(close_aggregate(kind, list.reverse([value, ..items])))
    [Open(kind:, remaining:, items:), ..outer] ->
      run(
        Decoder(..decoder, open: [
          Open(kind:, remaining: remaining - 1, items: [value, ..items]),
          ..outer
        ]),
      )
  }
}

fn close_aggregate(kind: AggregateKind, items: List(Value)) -> Value {
  case kind {
    ArrayKind -> Array(items)
    MapKind -> Map(pairs(items, []))
    SetKind -> Set(items)
    PushKind -> Push(items)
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
  use <- bool.guard(!is_signed_digits(text), Error(Nil))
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

/// Digits with an optional leading sign.
fn is_signed_digits(text: String) -> Bool {
  case text {
    "-" <> digits | "+" <> digits -> is_digits(digits)
    digits -> is_digits(digits)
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
