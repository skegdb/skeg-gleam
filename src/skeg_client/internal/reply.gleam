//// Helpers that turn RESP values into typed results. Every failure becomes
//// `UnexpectedReply` holding the whole reply, so the caller sees what the
//// server actually sent.

import gleam/bit_array
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import skeg_client/error.{type Error, UnexpectedReply}
import skeg_client/resp_codec.{
  type Value, Boolean, BulkString, Integer, Map, Null, SimpleString,
}

pub const max_u64 = 18_446_744_073_709_551_615

/// Expects `+OK`.
pub fn ok(reply: Result(Value, Error)) -> Result(Nil, Error) {
  case reply {
    Ok(SimpleString("OK")) -> Ok(Nil)
    Ok(other) -> Error(UnexpectedReply(other))
    Error(error) -> Error(error)
  }
}

pub fn integer(reply: Result(Value, Error)) -> Result(Int, Error) {
  case reply {
    Ok(Integer(n)) -> Ok(n)
    Ok(other) -> Error(UnexpectedReply(other))
    Error(error) -> Error(error)
  }
}

/// A bulk string, or `None` for null.
pub fn optional_bulk(reply: Value) -> Result(Option(BitArray), Nil) {
  case reply {
    BulkString(bytes) -> Ok(Some(bytes))
    Null -> Ok(None)
    _ -> Error(Nil)
  }
}

/// The text of a simple or bulk string.
pub fn text(value: Value) -> Result(String, Nil) {
  case value {
    SimpleString(text) -> Ok(text)
    BulkString(bytes) -> bit_array.to_string(bytes)
    _ -> Error(Nil)
  }
}

/// The pairs of a map reply.
pub fn map(value: Value) -> Result(List(#(Value, Value)), Nil) {
  case value {
    Map(pairs) -> Ok(pairs)
    _ -> Error(Nil)
  }
}

/// The value under `key`, whether the server sent the key as a simple or a
/// bulk string.
pub fn field(pairs: List(#(Value, Value)), key: String) -> Result(Value, Nil) {
  list.find_map(pairs, fn(pair) {
    case text(pair.0) {
      Ok(name) if name == key -> Ok(pair.1)
      _ -> Error(Nil)
    }
  })
}

pub fn int_field(
  pairs: List(#(Value, Value)),
  key: String,
) -> Result(Int, Nil) {
  case field(pairs, key) {
    Ok(Integer(n)) -> Ok(n)
    _ -> Error(Nil)
  }
}

/// An integer field that the server reports as null when it has no value.
pub fn optional_int_field(
  pairs: List(#(Value, Value)),
  key: String,
) -> Result(Option(Int), Nil) {
  case field(pairs, key) {
    Ok(Integer(n)) -> Ok(Some(n))
    Ok(Null) -> Ok(None)
    _ -> Error(Nil)
  }
}

pub fn text_field(
  pairs: List(#(Value, Value)),
  key: String,
) -> Result(String, Nil) {
  field(pairs, key) |> result.try(text)
}

pub fn bool_field(
  pairs: List(#(Value, Value)),
  key: String,
) -> Result(Bool, Nil) {
  case field(pairs, key) {
    Ok(Boolean(value)) -> Ok(value)
    _ -> Error(Nil)
  }
}

/// A list of strings, from an array of simple or bulk strings.
pub fn texts(value: Value) -> Result(List(String), Nil) {
  case value {
    resp_codec.Array(items) | resp_codec.Set(items) -> list.try_map(items, text)
    _ -> Error(Nil)
  }
}

/// An unsigned 64-bit id written in decimal.
pub fn u64(text: String) -> Result(Int, Nil) {
  case int.parse(text) {
    Ok(n) if n >= 0 && n <= max_u64 ->
      case int.to_string(n) == text {
        True -> Ok(n)
        False -> Error(Nil)
      }
    _ -> Error(Nil)
  }
}

/// Runs `decode` on `value`, turning a failure into `UnexpectedReply(value)`.
pub fn decode_with(
  reply: Result(Value, Error),
  decode: fn(Value) -> Result(a, Nil),
) -> Result(a, Error) {
  use value <- result.try(reply)
  decode(value) |> result.replace_error(UnexpectedReply(value))
}
