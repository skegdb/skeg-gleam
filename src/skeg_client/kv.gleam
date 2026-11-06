//// Key-value commands. Keys and values are bytes, sent and returned as is.

import gleam/int
import gleam/list
import gleam/option.{type Option}
import skeg_client/connection.{type Connection}
import skeg_client/error.{type Error, InvalidArgument}
import skeg_client/internal/reply
import skeg_client/resp_codec.{Array}

/// The value stored under `key`, or `None` when there is none. An empty
/// value is `Some(<<>>)`.
pub fn get(
  connection: Connection,
  key: BitArray,
) -> Result(Option(BitArray), Error) {
  connection.command(connection, [<<"GET">>, key])
  |> reply.decode_with(reply.optional_bulk)
}

/// Stores `value` under `key`, replacing any previous value.
pub fn set(
  connection: Connection,
  key: BitArray,
  value: BitArray,
) -> Result(Nil, Error) {
  connection.command(connection, [<<"SET">>, key, value]) |> reply.ok
}

/// Deletes `keys` and returns how many existed.
pub fn delete(
  connection: Connection,
  keys: List(BitArray),
) -> Result(Int, Error) {
  case keys {
    [] -> Error(InvalidArgument("DEL needs at least one key"))
    _ -> connection.command(connection, [<<"DEL">>, ..keys]) |> reply.integer
  }
}

/// The values of `keys`, in the same order, `None` where a key is missing.
pub fn mget(
  connection: Connection,
  keys: List(BitArray),
) -> Result(List(Option(BitArray)), Error) {
  case keys {
    [] -> Error(InvalidArgument("MGET needs at least one key"))
    _ -> {
      use value <- reply.decode_with(
        connection.command(connection, [<<"MGET">>, ..keys]),
      )
      case value {
        Array(items) ->
          case list.length(items) == list.length(keys) {
            True -> list.try_map(items, reply.optional_bulk)
            False -> Error(Nil)
          }
        _ -> Error(Nil)
      }
    }
  }
}

/// Adds one to the integer stored under `key` and returns the new value.
pub fn incr(connection: Connection, key: BitArray) -> Result(Int, Error) {
  connection.command(connection, [<<"INCR">>, key]) |> reply.integer
}

/// Adds `delta` to the integer stored under `key` and returns the new value.
pub fn incr_by(
  connection: Connection,
  key: BitArray,
  delta: Int,
) -> Result(Int, Error) {
  connection.command(connection, [
    <<"INCRBY">>,
    key,
    <<int.to_string(delta):utf8>>,
  ])
  |> reply.integer
}
