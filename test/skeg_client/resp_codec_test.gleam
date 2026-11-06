import gleam/bit_array
import gleam/int
import gleam/list
import gleam/string
import skeg_client/resp_codec.{
  AggregateTooLarge, Array, BigNumber, BlobError, Boolean, BulkString,
  BulkTooLarge, Complete, Double, Finite, HeaderTooLong, Incomplete, Infinity,
  Integer, Invalid, InvalidBoolean, InvalidDouble, InvalidInteger, InvalidLength,
  InvalidUtf8, InvalidVerbatim, Map, MissingTerminator, NegativeInfinity,
  NestingTooDeep, NotANumber, Null, Push, Set, SimpleError, SimpleString,
  UnexpectedPayload, UnknownMarker, Verbatim,
}

// ── Malformed input ──────────────────────────────────────────────────

pub fn unknown_marker_is_rejected_test() {
  assert resp_codec.decode(<<"X1\r\n">>) == Invalid(UnknownMarker(0x58))
}

pub fn attribute_marker_is_rejected_test() {
  assert resp_codec.decode(<<"|1\r\n+a\r\n+b\r\n">>)
    == Invalid(UnknownMarker(0x7C))
}

pub fn streamed_bulk_length_is_rejected_test() {
  assert resp_codec.decode(<<"$?\r\n">>) == Invalid(InvalidInteger("?"))
}

pub fn bulk_without_terminator_is_rejected_once_bytes_arrive_test() {
  assert resp_codec.decode(<<"$3\r\nabcXY">>) == Invalid(MissingTerminator)
}

pub fn bulk_with_half_terminator_is_rejected_test() {
  assert resp_codec.decode(<<"$3\r\nabc\rX">>) == Invalid(MissingTerminator)
}

pub fn bulk_with_negative_length_is_rejected_test() {
  assert resp_codec.decode(<<"$-2\r\n">>) == Invalid(InvalidLength(-2))
}

pub fn bulk_over_the_limit_is_rejected_before_the_body_test() {
  let over = resp_codec.max_bulk_bytes + 1
  let frame = bit_array.from_string("$" <> int.to_string(over) <> "\r\n")
  assert resp_codec.decode(frame) == Invalid(BulkTooLarge(over))
}

pub fn bulk_at_the_limit_waits_for_the_body_test() {
  let frame =
    bit_array.from_string(
      "$" <> int.to_string(resp_codec.max_bulk_bytes) <> "\r\n",
    )
  let assert Incomplete(_) = resp_codec.decode(frame)
}

pub fn aggregate_over_the_limit_is_rejected_test() {
  let over = resp_codec.max_aggregate_count + 1
  list.each(["*", "%", "~", ">"], fn(marker) {
    let frame = bit_array.from_string(marker <> int.to_string(over) <> "\r\n")
    assert resp_codec.decode(frame) == Invalid(AggregateTooLarge(over))
  })
}

pub fn aggregate_at_the_limit_waits_for_elements_test() {
  let frame =
    bit_array.from_string(
      "*" <> int.to_string(resp_codec.max_aggregate_count) <> "\r\n",
    )
  let assert Incomplete(_) = resp_codec.decode(frame)
}

pub fn negative_one_is_null_only_for_array_and_bulk_test() {
  assert resp_codec.decode(<<"*-1\r\n">>) == Complete(Null, <<>>)
  assert resp_codec.decode(<<"$-1\r\n">>) == Complete(Null, <<>>)
  assert resp_codec.decode(<<"%-1\r\n">>) == Invalid(InvalidLength(-1))
  assert resp_codec.decode(<<"~-1\r\n">>) == Invalid(InvalidLength(-1))
  assert resp_codec.decode(<<">-1\r\n">>) == Invalid(InvalidLength(-1))
  assert resp_codec.decode(<<"!-1\r\n">>) == Invalid(InvalidLength(-1))
  assert resp_codec.decode(<<"=-1\r\n">>) == Invalid(InvalidLength(-1))
}

pub fn nesting_beyond_the_limit_is_rejected_test() {
  let frame = nested_arrays(resp_codec.max_depth + 1, <<":1\r\n">>)
  assert resp_codec.decode(frame) == Invalid(NestingTooDeep)
}

pub fn nesting_at_the_limit_is_accepted_test() {
  let frame = nested_arrays(resp_codec.max_depth, <<":1\r\n">>)
  let assert Complete(value, <<>>) = resp_codec.decode(frame)
  assert depth_of(value) == resp_codec.max_depth
}

pub fn closed_aggregates_do_not_count_towards_the_depth_of_siblings_test() {
  let siblings = resp_codec.max_depth + 10
  let child = <<"*1\r\n:1\r\n">>
  let frame = <<
    "*",
    int.to_string(siblings):utf8,
    "\r\n",
    bit_array.concat(list.repeat(child, siblings)):bits,
  >>
  assert resp_codec.decode(frame)
    == Complete(Array(list.repeat(Array([Integer(1)]), siblings)), <<>>)
}

pub fn length_header_without_terminator_is_bounded_test() {
  let limit = resp_codec.max_header_bytes
  let at_limit = bit_array.from_string("$" <> string.repeat("1", limit))
  let over_limit = bit_array.from_string("$" <> string.repeat("1", limit + 1))
  let assert Incomplete(_) = resp_codec.decode(at_limit)
  assert resp_codec.decode(over_limit) == Invalid(HeaderTooLong)
  assert resp_codec.decode(<<over_limit:bits, "\r\n">>)
    == Invalid(HeaderTooLong)
}

pub fn header_ending_in_a_lone_carriage_return_waits_test() {
  let limit = resp_codec.max_header_bytes
  let frame = bit_array.from_string("*" <> string.repeat("1", limit) <> "\r")
  let assert Incomplete(_) = resp_codec.decode(frame)
}

pub fn integer_line_is_bounded_test() {
  let frame = bit_array.from_string(":" <> string.repeat("9", 64))
  assert resp_codec.decode(frame) == Invalid(HeaderTooLong)
}

pub fn malformed_integers_are_rejected_test() {
  assert resp_codec.decode(<<":abc\r\n">>) == Invalid(InvalidInteger("abc"))
  assert resp_codec.decode(<<":\r\n">>) == Invalid(InvalidInteger(""))
  assert resp_codec.decode(<<": 1\r\n">>) == Invalid(InvalidInteger(" 1"))
  assert resp_codec.decode(<<":1_000\r\n">>) == Invalid(InvalidInteger("1_000"))
  assert resp_codec.decode(<<":1.0\r\n">>) == Invalid(InvalidInteger("1.0"))
  assert resp_codec.decode(<<":-\r\n">>) == Invalid(InvalidInteger("-"))
}

pub fn integers_outside_signed_64_bits_are_rejected_test() {
  assert resp_codec.decode(<<":9223372036854775808\r\n">>)
    == Invalid(InvalidInteger("9223372036854775808"))
  assert resp_codec.decode(<<":-9223372036854775809\r\n">>)
    == Invalid(InvalidInteger("-9223372036854775809"))
}

pub fn non_utf8_lines_are_rejected_test() {
  assert resp_codec.decode(<<"+", 0xFF, "\r\n">>) == Invalid(InvalidUtf8)
  assert resp_codec.decode(<<"-", 0xC3, "\r\n">>) == Invalid(InvalidUtf8)
  assert resp_codec.decode(<<":", 0xFF, "\r\n">>) == Invalid(InvalidUtf8)
  assert resp_codec.decode(<<"!3\r\n", 0xFF, "ab\r\n">>) == Invalid(InvalidUtf8)
}

pub fn malformed_booleans_are_rejected_test() {
  assert resp_codec.decode(<<"#x\r\n">>) == Invalid(InvalidBoolean)
  assert resp_codec.decode(<<"#\r\n">>) == Invalid(InvalidBoolean)
  assert resp_codec.decode(<<"#T\r\n">>) == Invalid(InvalidBoolean)
}

pub fn boolean_with_extra_bytes_is_rejected_without_terminator_test() {
  assert resp_codec.decode(<<"#tt">>) == Invalid(InvalidBoolean)
}

pub fn null_with_payload_is_rejected_test() {
  assert resp_codec.decode(<<"_x\r\n">>) == Invalid(UnexpectedPayload)
  assert resp_codec.decode(<<"_x">>) == Invalid(UnexpectedPayload)
}

pub fn malformed_doubles_are_rejected_test() {
  list.each(
    ["abc", "", "1.2.3", "1e", "e5", ".", "-", "1e+", "--1", "0x10"],
    fn(text) {
      let frame = bit_array.from_string("," <> text <> "\r\n")
      assert resp_codec.decode(frame) == Invalid(InvalidDouble(text))
    },
  )
}

pub fn doubles_beyond_the_float_range_are_rejected_test() {
  assert resp_codec.decode(<<",1e309\r\n">>) == Invalid(InvalidDouble("1e309"))
}

pub fn malformed_verbatim_strings_are_rejected_test() {
  assert resp_codec.decode(<<"=3\r\ntxt\r\n">>) == Invalid(InvalidVerbatim)
  assert resp_codec.decode(<<"=5\r\ntxt-x\r\n">>) == Invalid(InvalidVerbatim)
  assert resp_codec.decode(<<"=5\r\ntxt:xYZ">>) == Invalid(MissingTerminator)
  assert resp_codec.decode(<<"=5\r\n", 0xFF, "xt:x\r\n">>)
    == Invalid(InvalidUtf8)
}

pub fn short_verbatim_length_is_rejected_before_the_body_test() {
  assert resp_codec.decode(<<"=3\r\n">>) == Invalid(InvalidVerbatim)
}

pub fn blob_error_without_terminator_is_rejected_test() {
  assert resp_codec.decode(<<"!3\r\nERRxy">>) == Invalid(MissingTerminator)
}

pub fn malformed_big_numbers_are_rejected_test() {
  assert resp_codec.decode(<<"(12a\r\n">>) == Invalid(InvalidInteger("12a"))
  assert resp_codec.decode(<<"(\r\n">>) == Invalid(InvalidInteger(""))
  assert resp_codec.decode(<<"(-\r\n">>) == Invalid(InvalidInteger("-"))
}

pub fn malformed_element_inside_an_aggregate_fails_the_frame_test() {
  assert resp_codec.decode(<<"*2\r\n:1\r\n#x\r\n">>) == Invalid(InvalidBoolean)
  assert resp_codec.decode(<<"%1\r\n+k\r\nX\r\n">>)
    == Invalid(UnknownMarker(0x58))
}

// ── Incomplete input ─────────────────────────────────────────────────

pub fn empty_input_is_incomplete_test() {
  let assert Incomplete(_) = resp_codec.decode(<<>>)
}

pub fn every_strict_prefix_of_a_frame_is_incomplete_test() {
  let frame = composite_frame()
  let size = bit_array.byte_size(frame)
  int.range(from: 0, to: size, with: Nil, run: fn(_, cut) {
    let assert Ok(prefix) = bit_array.slice(frame, 0, cut)
    let assert Incomplete(_) = resp_codec.decode(prefix)
    Nil
  })
  assert resp_codec.decode(frame) == Complete(composite_value(), <<>>)
}

pub fn map_missing_its_last_value_is_incomplete_test() {
  let assert Incomplete(_) = resp_codec.decode(<<"%2\r\n+a\r\n:1\r\n+b\r\n">>)
}

// ── Frame boundaries ─────────────────────────────────────────────────

pub fn bytes_after_a_frame_are_returned_untouched_test() {
  let second = <<"$3\r\nxyz\r\n">>
  let assert Complete(first, rest) =
    resp_codec.decode(<<"*2\r\n+a\r\n:7\r\n", second:bits>>)
  assert first == Array([SimpleString("a"), Integer(7)])
  assert rest == second
  assert resp_codec.decode(rest) == Complete(BulkString(<<"xyz">>), <<>>)
}

pub fn a_partial_second_frame_is_kept_as_rest_test() {
  assert resp_codec.decode(<<"+OK\r\n$5\r\nab">>)
    == Complete(SimpleString("OK"), <<"$5\r\nab">>)
}

pub fn every_split_of_two_frames_decodes_both_test() {
  let first = composite_frame()
  let second = <<"*2\r\n$1\r\n\r\r\n_\r\n">>
  let stream = <<first:bits, second:bits>>
  let size = bit_array.byte_size(stream)
  int.range(from: 0, to: size + 1, with: Nil, run: fn(_, cut) {
    let assert Ok(head) = bit_array.slice(stream, 0, cut)
    let assert Ok(tail) = bit_array.slice(stream, cut, size - cut)
    assert drain(head, tail)
      == [composite_value(), Array([BulkString(<<"\r">>), Null])]
  })
}

// ── Well-formed values ───────────────────────────────────────────────

pub fn non_empty_array_keeps_its_elements_test() {
  assert resp_codec.decode(<<"*3\r\n:1\r\n:2\r\n:3\r\n">>)
    == Complete(Array([Integer(1), Integer(2), Integer(3)]), <<>>)
}

pub fn empty_aggregates_test() {
  assert resp_codec.decode(<<"*0\r\n">>) == Complete(Array([]), <<>>)
  assert resp_codec.decode(<<"%0\r\n">>) == Complete(Map([]), <<>>)
  assert resp_codec.decode(<<"~0\r\n">>) == Complete(Set([]), <<>>)
}

pub fn errors_inside_an_array_stay_values_test() {
  assert resp_codec.decode(<<"*3\r\n+OK\r\n-ERR bad vector\r\n+OK\r\n">>)
    == Complete(
      Array([
        SimpleString("OK"),
        SimpleError("ERR bad vector"),
        SimpleString("OK"),
      ]),
      <<>>,
    )
}

pub fn top_level_error_is_a_value_test() {
  assert resp_codec.decode(<<"-BACKPRESSURE ingress full\r\n">>)
    == Complete(SimpleError("BACKPRESSURE ingress full"), <<>>)
}

pub fn map_preserves_pair_order_test() {
  assert resp_codec.decode(<<"%2\r\n+z\r\n:1\r\n+a\r\n:2\r\n">>)
    == Complete(
      Map([#(SimpleString("z"), Integer(1)), #(SimpleString("a"), Integer(2))]),
      <<>>,
    )
}

pub fn set_and_push_are_distinct_from_array_test() {
  assert resp_codec.decode(<<"~2\r\n:1\r\n:2\r\n">>)
    == Complete(Set([Integer(1), Integer(2)]), <<>>)
  assert resp_codec.decode(<<">2\r\n+invalidate\r\n_\r\n">>)
    == Complete(Push([SimpleString("invalidate"), Null]), <<>>)
}

pub fn null_and_empty_bulk_differ_test() {
  assert resp_codec.decode(<<"$0\r\n\r\n">>) == Complete(BulkString(<<>>), <<>>)
  assert resp_codec.decode(<<"_\r\n">>) == Complete(Null, <<>>)
  assert resp_codec.decode(<<"+\r\n">>) == Complete(SimpleString(""), <<>>)
}

pub fn bulk_is_binary_safe_test() {
  assert resp_codec.decode(<<"$4\r\n\r\n\r\n\r\n">>)
    == Complete(BulkString(<<"\r\n\r\n">>), <<>>)
  assert resp_codec.decode(<<"$3\r\n", 0, 0xFF, 0x80, "\r\n">>)
    == Complete(BulkString(<<0, 0xFF, 0x80>>), <<>>)
}

pub fn bulk_keeps_little_endian_float_bits_test() {
  let vector = <<-0.0:float-32-little, 1.5:float-32-little>>
  let assert Complete(BulkString(bytes), <<>>) =
    resp_codec.decode(<<"$8\r\n", vector:bits, "\r\n">>)
  assert bytes == <<0, 0, 0, 0x80, 0, 0, 0xC0, 0x3F>>
}

pub fn signed_64_bit_integer_bounds_test() {
  assert resp_codec.decode(<<":9223372036854775807\r\n">>)
    == Complete(Integer(9_223_372_036_854_775_807), <<>>)
  assert resp_codec.decode(<<":-9223372036854775808\r\n">>)
    == Complete(Integer(-9_223_372_036_854_775_808), <<>>)
  assert resp_codec.decode(<<":+5\r\n">>) == Complete(Integer(5), <<>>)
  assert resp_codec.decode(<<":0\r\n">>) == Complete(Integer(0), <<>>)
}

pub fn booleans_test() {
  assert resp_codec.decode(<<"#t\r\n">>) == Complete(Boolean(True), <<>>)
  assert resp_codec.decode(<<"#f\r\n">>) == Complete(Boolean(False), <<>>)
}

pub fn doubles_test() {
  assert resp_codec.decode(<<",1\r\n">>) == Complete(Double(Finite(1.0)), <<>>)
  assert resp_codec.decode(<<",0.25\r\n">>)
    == Complete(Double(Finite(0.25)), <<>>)
  assert resp_codec.decode(<<",-1.5e3\r\n">>)
    == Complete(Double(Finite(-1500.0)), <<>>)
  assert resp_codec.decode(<<",2E-2\r\n">>)
    == Complete(Double(Finite(0.02)), <<>>)
  assert resp_codec.decode(<<",.5\r\n">>) == Complete(Double(Finite(0.5)), <<>>)
  assert resp_codec.decode(<<",5.\r\n">>) == Complete(Double(Finite(5.0)), <<>>)
  assert resp_codec.decode(<<",1.7976931348623157e308\r\n">>)
    == Complete(Double(Finite(1.7976931348623157e308)), <<>>)
}

pub fn negative_zero_double_keeps_its_sign_test() {
  let assert Complete(Double(Finite(value)), <<>>) =
    resp_codec.decode(<<",-0\r\n">>)
  assert <<value:float>> == <<0x80, 0, 0, 0, 0, 0, 0, 0>>
}

pub fn non_finite_doubles_test() {
  assert resp_codec.decode(<<",inf\r\n">>) == Complete(Double(Infinity), <<>>)
  assert resp_codec.decode(<<",-inf\r\n">>)
    == Complete(Double(NegativeInfinity), <<>>)
  assert resp_codec.decode(<<",nan\r\n">>) == Complete(Double(NotANumber), <<>>)
}

pub fn big_number_is_exact_test() {
  assert resp_codec.decode(<<
      "(3492890328409238509324850943850943825024385\r\n",
    >>)
    == Complete(
      BigNumber(3_492_890_328_409_238_509_324_850_943_850_943_825_024_385),
      <<>>,
    )
  assert resp_codec.decode(<<"(-18446744073709551616\r\n">>)
    == Complete(BigNumber(-18_446_744_073_709_551_616), <<>>)
}

pub fn blob_error_splits_code_and_message_test() {
  assert resp_codec.decode(<<"!21\r\nSYNTAX invalid syntax\r\n">>)
    == Complete(BlobError("SYNTAX", "invalid syntax"), <<>>)
  assert resp_codec.decode(<<"!6\r\nNOAUTH\r\n">>)
    == Complete(BlobError("NOAUTH", ""), <<>>)
}

pub fn verbatim_string_test() {
  assert resp_codec.decode(<<"=15\r\ntxt:Some string\r\n">>)
    == Complete(Verbatim("txt", <<"Some string">>), <<>>)
  assert resp_codec.decode(<<"=4\r\nmkd:\r\n">>)
    == Complete(Verbatim("mkd", <<>>), <<>>)
}

// ── Fragmented input ─────────────────────────────────────────────────

pub fn fed_fragments_decode_like_the_whole_buffer_test() {
  let frame = composite_frame()
  assert feed_in_fragments(frame, 1) == #(composite_value(), <<>>)
  assert feed_in_fragments(frame, 3) == #(composite_value(), <<>>)
  assert feed_in_fragments(frame, 7) == #(composite_value(), <<>>)
}

pub fn fed_fragments_keep_the_bytes_after_the_frame_test() {
  let frame = <<"*2\r\n:1\r\n:2\r\n">>
  assert feed_in_fragments(<<frame:bits, "+next\r\n">>, 1)
    == #(Array([Integer(1), Integer(2)]), <<"+next\r\n">>)
}

pub fn each_byte_is_examined_once_when_fed_one_at_a_time_test() {
  // A large aggregate of long lines and payloads: a decoder that restarts
  // from the frame's first byte on every fragment examines far more bytes
  // than it has received.
  let element = <<"+", string.repeat("x", 200):utf8, "\r\n">>
  let payload = <<"$300\r\n", 0:size(2400), "\r\n">>
  let frame = <<
    "*1000\r\n",
    bit_array.concat(list.flatten(list.repeat([element, payload], 500))):bits,
  >>
  assert examined_while_feeding(frame) <= bit_array.byte_size(frame)
}

pub fn a_line_split_at_its_carriage_return_is_examined_once_test() {
  let frame = <<"+", string.repeat("y", 1000):utf8, "\r\n">>
  assert examined_while_feeding(frame) <= bit_array.byte_size(frame)
}

pub fn examined_bytes_account_for_every_complete_element_test() {
  let assert Incomplete(decoder) =
    resp_codec.decode(<<"*3\r\n+ab\r\n$2\r\nxy\r\n:4">>)
  // Three complete elements, then the marker and digit of `:4`.
  assert resp_codec.examined_bytes(decoder) == 4 + 5 + 8 + 2
}

pub fn invalid_bytes_in_a_later_fragment_are_rejected_test() {
  let assert Incomplete(decoder) = resp_codec.decode(<<"*2\r\n:1\r\n">>)
  assert resp_codec.feed(decoder, <<"#x\r\n">>) == Invalid(InvalidBoolean)
  let assert Incomplete(decoder) = resp_codec.decode(<<"$3\r\nab">>)
  assert resp_codec.feed(decoder, <<"cXY">>) == Invalid(MissingTerminator)
}

pub fn limits_hold_across_fragments_test() {
  let assert Incomplete(decoder) = resp_codec.decode(<<"$1">>)
  let header = string.repeat("1", resp_codec.max_header_bytes)
  assert resp_codec.feed(decoder, bit_array.from_string(header))
    == Invalid(HeaderTooLong)
  let assert Incomplete(decoder) =
    resp_codec.decode(nested_arrays(resp_codec.max_depth, <<>>))
  assert resp_codec.feed(decoder, <<"*1\r\n:1\r\n">>) == Invalid(NestingTooDeep)
}

// ── Encoding ─────────────────────────────────────────────────────────

pub fn command_is_encoded_as_an_array_of_bulk_strings_test() {
  assert resp_codec.encode_command([<<"SET">>, <<"k">>, <<0, 13, 10>>])
    == <<"*3\r\n$3\r\nSET\r\n$1\r\nk\r\n$3\r\n", 0, 13, 10, "\r\n">>
}

pub fn empty_argument_is_encoded_with_zero_length_test() {
  assert resp_codec.encode_command([<<"GET">>, <<>>])
    == <<"*2\r\n$3\r\nGET\r\n$0\r\n\r\n">>
}

pub fn encoded_command_decodes_to_the_same_arguments_test() {
  let parts = [<<"SKEG.VSET">>, <<"idx">>, <<1.0:float-32-little>>, <<>>]
  assert resp_codec.decode(resp_codec.encode_command(parts))
    == Complete(Array(list.map(parts, BulkString)), <<>>)
}

// ── Helpers ──────────────────────────────────────────────────────────

fn nested_arrays(levels: Int, leaf: BitArray) -> BitArray {
  case levels {
    0 -> leaf
    _ -> <<"*1\r\n", nested_arrays(levels - 1, leaf):bits>>
  }
}

fn depth_of(value: resp_codec.Value) -> Int {
  case value {
    Array([inner]) -> 1 + depth_of(inner)
    _ -> 0
  }
}

fn composite_frame() -> BitArray {
  <<
    "%3\r\n",
    "+ids\r\n",
    "*2\r\n:1\r\n:-2\r\n",
    "$4\r\nmeta\r\n",
    "~2\r\n#t\r\n,0.5\r\n",
    "+results\r\n",
    "*3\r\n+OK\r\n-ERR dim\r\n!6\r\nNOAUTH\r\n",
  >>
}

fn composite_value() -> resp_codec.Value {
  Map([
    #(SimpleString("ids"), Array([Integer(1), Integer(-2)])),
    #(BulkString(<<"meta">>), Set([Boolean(True), Double(Finite(0.5))])),
    #(
      SimpleString("results"),
      Array([
        SimpleString("OK"),
        SimpleError("ERR dim"),
        BlobError("NOAUTH", ""),
      ]),
    ),
  ])
}

/// Feeds `head`, then `tail`, through the decoder the way a socket reader
/// does: decode what is buffered, append more bytes when it is incomplete.
fn drain(buffer: BitArray, pending: BitArray) -> List(resp_codec.Value) {
  case resp_codec.decode(buffer) {
    Complete(value, rest) -> [value, ..drain(rest, pending)]
    Incomplete(_) ->
      case pending {
        <<>> -> {
          assert buffer == <<>>
          []
        }
        _ -> drain(<<buffer:bits, pending:bits>>, <<>>)
      }
    Invalid(reason) ->
      panic as { "unexpected decode error: " <> string.inspect(reason) }
  }
}

/// Feeds `frame` in fragments of `size` bytes and returns the decoded value
/// with the bytes left after it.
fn feed_in_fragments(
  frame: BitArray,
  size: Int,
) -> #(resp_codec.Value, BitArray) {
  let assert [first, ..rest] = chunks(frame, size)
  feed_all(resp_codec.decode(first), rest)
}

fn feed_all(
  decoded: resp_codec.Decoded,
  fragments: List(BitArray),
) -> #(resp_codec.Value, BitArray) {
  case decoded, fragments {
    Complete(value, rest), _ -> #(value, bit_array.concat([rest, ..fragments]))
    Incomplete(decoder), [next, ..others] ->
      feed_all(resp_codec.feed(decoder, next), others)
    Incomplete(_), [] -> panic as "frame ended early"
    Invalid(reason), _ ->
      panic as { "unexpected decode error: " <> string.inspect(reason) }
  }
}

/// Bytes examined by the decoder up to the last fragment before the frame
/// completes, feeding one byte at a time.
fn examined_while_feeding(frame: BitArray) -> Int {
  let assert [first, ..rest] = chunks(frame, 1)
  examined_loop(resp_codec.decode(first), rest, 0)
}

fn examined_loop(
  decoded: resp_codec.Decoded,
  fragments: List(BitArray),
  last: Int,
) -> Int {
  case decoded, fragments {
    Incomplete(decoder), [next, ..others] ->
      examined_loop(
        resp_codec.feed(decoder, next),
        others,
        resp_codec.examined_bytes(decoder),
      )
    Complete(_, <<>>), [] -> last
    _, _ -> panic as "frame did not decode to its end"
  }
}

fn chunks(bytes: BitArray, size: Int) -> List(BitArray) {
  case bytes {
    <<chunk:bytes-size(size), rest:bytes>> if rest != <<>> -> [
      chunk,
      ..chunks(rest, size)
    ]
    _ -> [bytes]
  }
}
