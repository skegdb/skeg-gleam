import gleam/bit_array
import gleam/erlang/process
import gleam/int
import gleam/list
import gleam/string
import skeg_client
import skeg_client/connection
import skeg_client/error.{
  ConnectFailed, ConnectionClosed, DeadlineExceeded, MalformedReply, NotSent,
  OutcomeUnknown, PeerClosed, ReplyTooLarge, ServerError, Timeout, TrailingData,
  UnexpectedReply, UnsolicitedData,
}
import skeg_client/resp_codec.{
  Array, BlobError, BulkString, SimpleError, SimpleString, UnknownMarker,
}
import skeg_client/test_peer.{
  Close, Expect, ExpectClosed, ExpectSilence, Pause, Respond, Send,
}

const hello = <<"*2\r\n$5\r\nHELLO\r\n$1\r\n3\r\n">>

const hello_with_auth = <<
  "*5\r\n$5\r\nHELLO\r\n$1\r\n3\r\n$4\r\nAUTH\r\n$5\r\nalice\r\n$6\r\nsecret\r\n",
>>

const hello_reply = <<"%1\r\n+proto\r\n:3\r\n">>

const ping = <<"*1\r\n$4\r\nPING\r\n">>

const get_a = <<"*2\r\n$3\r\nGET\r\n$1\r\na\r\n">>

// ── Connecting ───────────────────────────────────────────────────────

pub fn connect_to_a_closed_port_fails_test() {
  let assert Error(ConnectFailed(_)) =
    connection.new("127.0.0.1", test_peer.closed_port())
    |> connection.connect
}

pub fn default_connect_sends_a_bare_hello_test() {
  let peer = test_peer.start([Expect(hello), Send(hello_reply), ExpectClosed])
  let assert Ok(conn) = skeg_client.connect("127.0.0.1", peer.port)
  connection.close(conn)
  assert test_peer.outcome(peer) == Ok(Nil)
}

pub fn refused_credentials_fail_and_close_the_socket_test() {
  let peer =
    test_peer.start([
      Expect(hello_with_auth),
      Send(<<"-WRONGPASS invalid username-password pair\r\n">>),
      ExpectClosed,
    ])
  assert connection.new("127.0.0.1", peer.port)
    |> connection.credentials(username: "alice", password: "secret")
    |> connection.connect
    == Error(ServerError(
      "WRONGPASS",
      "invalid username-password pair",
      SimpleError("WRONGPASS invalid username-password pair"),
    ))
  assert test_peer.outcome(peer) == Ok(Nil)
}

pub fn handshake_reply_that_is_not_a_map_is_rejected_test() {
  let peer = test_peer.start([Expect(hello), Send(<<"+OK\r\n">>), ExpectClosed])
  assert connection.new("127.0.0.1", peer.port) |> connection.connect
    == Error(UnexpectedReply(SimpleString("OK")))
  assert test_peer.outcome(peer) == Ok(Nil)
}

pub fn silent_handshake_times_out_and_closes_test() {
  let peer = test_peer.start([Expect(hello), ExpectClosed])
  assert connection.new("127.0.0.1", peer.port)
    |> connection.request_timeout(200)
    |> connection.connect
    == Error(OutcomeUnknown(Timeout))
  assert test_peer.outcome(peer) == Ok(Nil)
}

pub fn credentials_are_sent_in_the_handshake_test() {
  let peer =
    test_peer.start([
      Expect(hello_with_auth),
      Send(hello_reply),
      Expect(ping),
      Send(<<"+PONG\r\n">>),
    ])
  let assert Ok(conn) =
    connection.new("127.0.0.1", peer.port)
    |> connection.credentials(username: "alice", password: "secret")
    |> connection.connect
  assert connection.command(conn, [<<"PING">>]) == Ok(SimpleString("PONG"))
  assert test_peer.outcome(peer) == Ok(Nil)
  connection.close(conn)
}

pub fn password_does_not_appear_when_the_config_is_printed_test() {
  let printed =
    connection.new("127.0.0.1", 6379)
    |> connection.credentials(username: "alice", password: "hunter2-secret")
    |> string.inspect
  assert !string.contains(printed, "hunter2")
  assert string.contains(printed, "alice")
}

// ── Reading replies ──────────────────────────────────────────────────

pub fn short_reply_returns_without_waiting_for_the_deadline_test() {
  let peer = handshake_then([Expect(ping), Send(<<"+PONG\r\n">>)])
  let conn = open(peer, 5000)
  let started = monotonic_ms()
  assert connection.command(conn, [<<"PING">>]) == Ok(SimpleString("PONG"))
  assert monotonic_ms() - started < 1000
  connection.close(conn)
}

pub fn reply_arriving_one_byte_at_a_time_is_assembled_test() {
  let reply = <<"*2\r\n$5\r\nhello\r\n-ERR x\r\n">>
  let trickle =
    bytes_of(reply)
    |> list.flat_map(fn(byte) { [Send(byte), Pause(2)] })
  let peer = handshake_then([Expect(get_a), ..trickle])
  let conn = open(peer, 5000)
  assert connection.command(conn, [<<"GET">>, <<"a">>])
    == Ok(Array([BulkString(<<"hello">>), SimpleError("ERR x")]))
  assert test_peer.outcome(peer) == Ok(Nil)
  connection.close(conn)
}

pub fn slow_peer_is_bounded_by_one_deadline_for_the_whole_reply_test() {
  let drip = list.repeat([Send(<<"a">>), Pause(50)], 40) |> list.flatten
  let peer = handshake_then([Expect(get_a), Send(<<"$100\r\n">>), ..drip])
  let conn = open(peer, 300)
  let started = monotonic_ms()
  assert connection.command(conn, [<<"GET">>, <<"a">>])
    == Error(OutcomeUnknown(Timeout))
  let elapsed = monotonic_ms() - started
  assert elapsed >= 300
  assert elapsed < 700
}

pub fn reply_larger_than_the_limit_is_rejected_test() {
  let peer =
    handshake_then([
      Expect(get_a),
      Send(<<"$20\r\n", 0:size(160), "\r\n">>),
      ExpectClosed,
    ])
  let assert Ok(conn) =
    connection.new("127.0.0.1", peer.port)
    |> connection.max_reply_bytes(16)
    |> connection.connect
  assert connection.command(conn, [<<"GET">>, <<"a">>])
    == Error(OutcomeUnknown(ReplyTooLarge))
  assert test_peer.outcome(peer) == Ok(Nil)
}

pub fn reply_over_the_limit_in_small_fragments_is_rejected_test() {
  let fragments = list.repeat([Send(<<"abcd">>), Pause(10)], 5) |> list.flatten
  let peer =
    handshake_then([Expect(get_a), Send(<<"$20\r\n">>), Pause(10), ..fragments])
  let assert Ok(conn) =
    connection.new("127.0.0.1", peer.port)
    |> connection.max_reply_bytes(16)
    |> connection.connect
  assert connection.command(conn, [<<"GET">>, <<"a">>])
    == Error(OutcomeUnknown(ReplyTooLarge))
}

// ── Errors and the state of the connection afterwards ────────────────

pub fn server_error_leaves_the_connection_usable_test() {
  let peer =
    handshake_then([
      Expect(get_a),
      Send(<<"-ERR unknown command\r\n">>),
      Expect(ping),
      Send(<<"+PONG\r\n">>),
    ])
  let conn = open(peer, 1000)
  assert connection.command(conn, [<<"GET">>, <<"a">>])
    == Error(ServerError(
      "ERR",
      "unknown command",
      SimpleError("ERR unknown command"),
    ))
  assert connection.command(conn, [<<"PING">>]) == Ok(SimpleString("PONG"))
  assert test_peer.outcome(peer) == Ok(Nil)
  connection.close(conn)
}

pub fn blob_error_is_a_server_error_test() {
  let peer =
    handshake_then([Expect(get_a), Send(<<"!21\r\nSYNTAX invalid syntax\r\n">>)])
  let conn = open(peer, 1000)
  assert connection.command(conn, [<<"GET">>, <<"a">>])
    == Error(ServerError(
      "SYNTAX",
      "invalid syntax",
      BlobError("SYNTAX", "invalid syntax"),
    ))
  connection.close(conn)
}

pub fn error_line_without_a_message_keeps_its_code_test() {
  let peer = handshake_then([Expect(get_a), Send(<<"-NOAUTH\r\n">>)])
  let conn = open(peer, 1000)
  assert connection.command(conn, [<<"GET">>, <<"a">>])
    == Error(ServerError("NOAUTH", "", SimpleError("NOAUTH")))
  connection.close(conn)
}

pub fn peer_closing_mid_reply_closes_the_connection_test() {
  let peer = handshake_then([Expect(get_a), Send(<<"$5\r\nhe">>), Close])
  let conn = open(peer, 1000)
  assert connection.command(conn, [<<"GET">>, <<"a">>])
    == Error(OutcomeUnknown(PeerClosed))
  assert connection.command(conn, [<<"PING">>])
    == Error(NotSent(ConnectionClosed))
}

pub fn peer_closing_while_idle_stops_the_next_request_before_it_is_sent_test() {
  let peer = handshake_then([Close])
  let conn = open(peer, 1000)
  assert test_peer.outcome(peer) == Ok(Nil)
  process.sleep(50)
  assert connection.command(conn, [<<"GET">>, <<"a">>])
    == Error(NotSent(ConnectionClosed))
}

pub fn late_reply_never_reaches_the_next_request_test() {
  let peer =
    handshake_then([Expect(get_a), Pause(400), Send(<<"$4\r\nlate\r\n">>)])
  let conn = open(peer, 200)
  assert connection.command(conn, [<<"GET">>, <<"a">>])
    == Error(OutcomeUnknown(Timeout))
  process.sleep(300)
  assert connection.command(conn, [<<"GET">>, <<"a">>])
    == Error(NotSent(ConnectionClosed))
}

pub fn malformed_reply_closes_the_connection_test() {
  let peer = handshake_then([Expect(get_a), Send(<<"X\r\n">>), ExpectClosed])
  let conn = open(peer, 1000)
  assert connection.command(conn, [<<"GET">>, <<"a">>])
    == Error(OutcomeUnknown(MalformedReply(UnknownMarker(0x58))))
  assert test_peer.outcome(peer) == Ok(Nil)
}

pub fn second_frame_after_a_reply_closes_the_connection_test() {
  let peer =
    handshake_then([Expect(get_a), Send(<<"+OK\r\n+OK\r\n">>), ExpectClosed])
  let conn = open(peer, 1000)
  assert connection.command(conn, [<<"GET">>, <<"a">>])
    == Error(OutcomeUnknown(TrailingData))
  assert test_peer.outcome(peer) == Ok(Nil)
}

pub fn unsolicited_bytes_stop_the_next_request_before_it_is_sent_test() {
  let peer =
    handshake_then([
      Expect(ping),
      Send(<<"+PONG\r\n">>),
      Pause(20),
      Send(<<"+EXTRA\r\n">>),
      ExpectClosed,
    ])
  let conn = open(peer, 1000)
  assert connection.command(conn, [<<"PING">>]) == Ok(SimpleString("PONG"))
  process.sleep(100)
  assert connection.command(conn, [<<"GET">>, <<"a">>])
    == Error(NotSent(UnsolicitedData))
  assert test_peer.outcome(peer) == Ok(Nil)
}

pub fn request_whose_deadline_passes_in_the_queue_is_not_sent_test() {
  let peer =
    handshake_then([
      Expect(ping),
      Pause(300),
      Send(<<"+PONG\r\n">>),
      // The expired request must not follow once the first is answered.
      ExpectSilence(300),
      Expect(ping),
      Send(<<"+PONG\r\n">>),
    ])
  let conn = open(peer, 1000)
  let first = process.new_subject()
  process.spawn(fn() {
    process.send(first, connection.command(conn, [<<"PING">>]))
  })
  process.sleep(50)
  assert connection.command_within(conn, [<<"GET">>, <<"a">>], 100)
    == Error(NotSent(DeadlineExceeded))
  assert process.receive(first, 2000) == Ok(Ok(SimpleString("PONG")))
  process.sleep(400)
  assert connection.command(conn, [<<"PING">>]) == Ok(SimpleString("PONG"))
  assert test_peer.outcome(peer) == Ok(Nil)
  connection.close(conn)
}

pub fn concurrent_callers_each_get_their_own_reply_test() {
  let callers = 20
  let echo_last = fn(request: BitArray) {
    let assert Ok(letter) = bit_array.slice(request, 18, 1)
    <<"$1\r\n", letter:bits, "\r\n">>
  }
  let peer = handshake_then(list.repeat(Respond(21, echo_last), callers))
  let conn = open(peer, 2000)
  let results = process.new_subject()
  int.range(from: 0, to: callers, with: Nil, run: fn(_, i) {
    let letter = <<{ 0x41 + i }>>
    process.spawn(fn() {
      let reply = connection.command(conn, [<<"ECHO">>, letter])
      process.send(results, #(letter, reply))
    })
    Nil
  })
  int.range(from: 0, to: callers, with: Nil, run: fn(_, _) {
    let assert Ok(#(letter, reply)) = process.receive(results, 3000)
    assert reply == Ok(BulkString(letter))
  })
  assert test_peer.outcome(peer) == Ok(Nil)
  connection.close(conn)
}

// ── Closing ──────────────────────────────────────────────────────────

pub fn closed_connection_rejects_requests_without_sending_test() {
  let peer = handshake_then([ExpectClosed])
  let conn = open(peer, 1000)
  connection.close(conn)
  connection.close(conn)
  assert connection.command(conn, [<<"PING">>])
    == Error(NotSent(ConnectionClosed))
  assert test_peer.outcome(peer) == Ok(Nil)
}

// ── Error classification ─────────────────────────────────────────────

pub fn only_requests_never_sent_prove_nothing_was_applied_test() {
  assert error.nothing_applied(ConnectFailed("econnrefused"))
  assert error.nothing_applied(NotSent(DeadlineExceeded))
  assert error.nothing_applied(NotSent(ConnectionClosed))
  assert error.nothing_applied(NotSent(UnsolicitedData))
  assert !error.nothing_applied(backpressure())
  assert !error.nothing_applied(ServerError(
    "ERR",
    "bad",
    SimpleError("ERR bad"),
  ))
  assert !error.nothing_applied(OutcomeUnknown(Timeout))
  assert !error.nothing_applied(OutcomeUnknown(PeerClosed))
  assert !error.nothing_applied(UnexpectedReply(SimpleString("OK")))
}

pub fn temporary_refusals_are_named_by_the_server_test() {
  assert error.is_temporary(backpressure())
  assert error.is_temporary(ServerError(
    "RATELIMITED",
    "try again later",
    SimpleError("RATELIMITED try again later"),
  ))
  assert !error.is_temporary(ServerError(
    "ERR",
    "tenant vector quota exceeded",
    SimpleError("ERR tenant vector quota exceeded"),
  ))
  assert !error.is_temporary(ServerError(
    "BACKPRESSUREX",
    "",
    SimpleError("BACKPRESSUREX"),
  ))
  assert !error.is_temporary(NotSent(DeadlineExceeded))
  assert !error.is_temporary(OutcomeUnknown(Timeout))
}

pub fn error_reply_keeps_word_message_and_reply_test() {
  assert error.from_reply(SimpleError("BACKPRESSURE ingress budget: full"))
    == Ok(ServerError(
      "BACKPRESSURE",
      "ingress budget: full",
      SimpleError("BACKPRESSURE ingress budget: full"),
    ))
  assert error.from_reply(BlobError("ERR", "x"))
    == Ok(ServerError("ERR", "x", BlobError("ERR", "x")))
  assert error.from_reply(SimpleString("OK")) == Error(Nil)
}

pub fn temporary_word_counts_only_as_the_whole_first_word_test() {
  let temporary = fn(line) {
    let assert Ok(error) = error.from_reply(SimpleError(line))
    error.is_temporary(error)
  }
  assert temporary("BACKPRESSURE")
  assert !temporary("ERR see BACKPRESSURE for details")
  assert !temporary("RATELIMIT")
  assert !temporary("BACKPRESSUREX something")
}

fn backpressure() -> error.Error {
  ServerError(
    "BACKPRESSURE",
    "ingress budget: full",
    SimpleError("BACKPRESSURE ingress budget: full"),
  )
}

// ── Helpers ──────────────────────────────────────────────────────────

fn handshake_then(steps: List(test_peer.Step)) -> test_peer.Peer {
  test_peer.start([Expect(hello), Send(hello_reply), ..steps])
}

fn open(peer: test_peer.Peer, timeout: Int) -> connection.Connection {
  let assert Ok(conn) =
    connection.new("127.0.0.1", peer.port)
    |> connection.request_timeout(timeout)
    |> connection.connect
  conn
}

fn bytes_of(bytes: BitArray) -> List(BitArray) {
  case bytes {
    <<byte, rest:bytes>> -> [<<byte>>, ..bytes_of(rest)]
    _ -> []
  }
}

@external(erlang, "skeg_client_ffi", "monotonic_ms")
fn monotonic_ms() -> Int
