import gleam/option.{None, Some}
import skeg_client/connection
import skeg_client/error.{ServerError, UnexpectedReply}
import skeg_client/kv
import skeg_client/resp_codec.{Array, BulkString, Integer, Null, SimpleString}
import skeg_client/test_peer.{Send, expect_command}

pub fn get_distinguishes_missing_from_empty_test() {
  let #(_, conn) =
    test_peer.session([
      expect_command([<<"GET">>, <<"a">>]),
      Send(<<"_\r\n">>),
      expect_command([<<"GET">>, <<"a">>]),
      Send(<<"$0\r\n\r\n">>),
      expect_command([<<"GET">>, <<0, 255>>]),
      Send(<<"$2\r\n", 0, 255, "\r\n">>),
    ])
  assert kv.get(conn, <<"a">>) == Ok(None)
  assert kv.get(conn, <<"a">>) == Ok(Some(<<>>))
  assert kv.get(conn, <<0, 255>>) == Ok(Some(<<0, 255>>))
  connection.close(conn)
}

pub fn get_reply_of_another_type_is_unexpected_test() {
  let #(_, conn) =
    test_peer.session([
      expect_command([<<"GET">>, <<"a">>]),
      Send(<<":1\r\n">>),
    ])
  assert kv.get(conn, <<"a">>) == Error(UnexpectedReply(Integer(1)))
  connection.close(conn)
}

pub fn set_expects_ok_test() {
  let #(_, conn) =
    test_peer.session([
      expect_command([<<"SET">>, <<"a">>, <<"v">>]),
      Send(<<"+OK\r\n">>),
      expect_command([<<"SET">>, <<"a">>, <<"v">>]),
      Send(<<"+QUEUED\r\n">>),
    ])
  assert kv.set(conn, <<"a">>, <<"v">>) == Ok(Nil)
  assert kv.set(conn, <<"a">>, <<"v">>)
    == Error(UnexpectedReply(SimpleString("QUEUED")))
  connection.close(conn)
}

pub fn delete_returns_the_number_removed_test() {
  let #(_, conn) =
    test_peer.session([
      expect_command([<<"DEL">>, <<"a">>, <<"b">>]),
      Send(<<":1\r\n">>),
    ])
  assert kv.delete(conn, [<<"a">>, <<"b">>]) == Ok(1)
  connection.close(conn)
}

pub fn delete_and_mget_need_a_key_test() {
  let #(peer, conn) = test_peer.session([test_peer.ExpectSilence(150)])
  let assert Error(error.InvalidArgument(_)) = kv.delete(conn, [])
  let assert Error(error.InvalidArgument(_)) = kv.mget(conn, [])
  assert test_peer.outcome(peer) == Ok(Nil)
  connection.close(conn)
}

pub fn mget_keeps_one_entry_per_key_test() {
  let #(_, conn) =
    test_peer.session([
      expect_command([<<"MGET">>, <<"a">>, <<"b">>, <<"c">>]),
      Send(<<"*3\r\n$1\r\nx\r\n_\r\n$0\r\n\r\n">>),
      expect_command([<<"MGET">>, <<"a">>, <<"b">>]),
      Send(<<"*1\r\n$1\r\nx\r\n">>),
    ])
  assert kv.mget(conn, [<<"a">>, <<"b">>, <<"c">>])
    == Ok([Some(<<"x">>), None, Some(<<>>)])
  assert kv.mget(conn, [<<"a">>, <<"b">>])
    == Error(UnexpectedReply(Array([BulkString(<<"x">>)])))
  connection.close(conn)
}

pub fn increments_return_the_new_value_test() {
  let #(_, conn) =
    test_peer.session([
      expect_command([<<"INCR">>, <<"n">>]),
      Send(<<":1\r\n">>),
      expect_command([<<"INCRBY">>, <<"n">>, <<"-5">>]),
      Send(<<":-4\r\n">>),
      expect_command([<<"INCR">>, <<"s">>]),
      Send(<<"-ERR value is not an integer or out of range\r\n">>),
    ])
  assert kv.incr(conn, <<"n">>) == Ok(1)
  assert kv.incr_by(conn, <<"n">>, -5) == Ok(-4)
  let assert Error(ServerError("ERR", _, _)) = kv.incr(conn, <<"s">>)
  connection.close(conn)
}

pub fn null_set_reply_is_unexpected_test() {
  let #(_, conn) =
    test_peer.session([
      expect_command([<<"SET">>, <<"a">>, <<"v">>]),
      Send(<<"_\r\n">>),
    ])
  assert kv.set(conn, <<"a">>, <<"v">>) == Error(UnexpectedReply(Null))
  connection.close(conn)
}
