//// A RESP3 connection to a skeg server.
////
//// ```gleam
//// let assert Ok(conn) =
////   connection.new("127.0.0.1", 6379)
////   |> connection.credentials(username: "alice", password: "secret")
////   |> connection.connect
//// let assert Ok(_) = connection.command(conn, [<<"SET">>, <<"k">>, <<"v">>])
//// connection.close(conn)
//// ```
////
//// `connect` returns only after the server has accepted the `HELLO 3`
//// handshake, credentials included, so every command runs authenticated.
////
//// The socket is owned by a process started by `connect` and linked to the
//// caller. Commands from any number of processes are sent one at a time, in
//// arrival order, and each caller receives its own reply.
////
//// Every command has one deadline for the whole exchange: waiting behind
//// other commands, sending, and reading the full reply. When the outcome of
//// a command is unknown (timeout, broken stream, peer closed) the connection
//// is closed, so a late reply can never be read as the answer to a later
//// command. Commands are never retried automatically.

import gleam/bit_array
import gleam/bool
import gleam/erlang/process.{type Pid, type Subject}
import gleam/int
import gleam/option.{type Option, None, Some}
import gleam/otp/actor
import gleam/result
import skeg_client/error.{
  type Error, ConnectFailed, ConnectionClosed, DeadlineExceeded, MalformedReply,
  NotSent, OutcomeUnknown, PeerClosed, ReplyTooLarge, ServerError, Timeout,
  TrailingData, TransportFailed, UnexpectedReply, UnsolicitedData,
}
import skeg_client/resp_codec.{
  type Value, BlobError, Complete, Incomplete, Invalid, Map, SimpleError,
}

/// How to reach and authenticate with a server. Build it with `new`.
pub opaque type Config {
  Config(
    host: String,
    port: Int,
    credentials: Option(Credentials),
    connect_timeout: Int,
    request_timeout: Int,
    max_reply_bytes: Int,
  )
}

type Credentials {
  // The password sits behind a function so that printing a `Config` does
  // not reveal it.
  Credentials(username: String, password: fn() -> String)
}

pub opaque type Connection {
  Connection(subject: Subject(Message), owner: Pid, request_timeout: Int)
}

type Message {
  Request(
    request: BitArray,
    deadline: Int,
    reply_to: Subject(Result(Value, Error)),
  )
  Shutdown(reply_to: Subject(Nil))
}

type Socket

type TransportError {
  TimedOut
  Closed
  Failed(String)
}

type Poll {
  Idle
  PendingData
  PeerGone
}

type Owner {
  Owner(socket: Socket, max_reply_bytes: Int)
}

/// Extra time a caller waits beyond its deadline for the owner process to
/// report the outcome, which it always does by the deadline itself.
const reply_grace_ms = 1000

/// Default settings: no credentials, 5 s to connect, 5 s per command, and
/// replies up to 256 MiB.
pub fn new(host: String, port: Int) -> Config {
  Config(
    host:,
    port:,
    credentials: None,
    connect_timeout: 5000,
    request_timeout: 5000,
    max_reply_bytes: 268_435_456,
  )
}

/// Authenticates as `username` during the handshake.
pub fn credentials(
  config: Config,
  username username: String,
  password password: String,
) -> Config {
  Config(..config, credentials: Some(Credentials(username, fn() { password })))
}

/// Time allowed to open the TCP connection.
pub fn connect_timeout(config: Config, milliseconds: Int) -> Config {
  Config(..config, connect_timeout: milliseconds)
}

/// Deadline for the handshake and the default deadline for each command.
pub fn request_timeout(config: Config, milliseconds: Int) -> Config {
  Config(..config, request_timeout: milliseconds)
}

/// Largest reply accepted. A larger one closes the connection with
/// `OutcomeUnknown(ReplyTooLarge)`.
pub fn max_reply_bytes(config: Config, bytes: Int) -> Config {
  Config(..config, max_reply_bytes: bytes)
}

/// Opens the connection and performs the handshake. On any error the socket
/// is closed before returning.
pub fn connect(config: Config) -> Result(Connection, Error) {
  use socket <- result.try(
    ffi_connect(config.host, config.port, config.connect_timeout)
    |> result.map_error(ConnectFailed),
  )
  let owner = Owner(socket:, max_reply_bytes: config.max_reply_bytes)
  let deadline = ffi_monotonic_ms() + config.request_timeout
  case handshake(owner, config.credentials, deadline) {
    Error(error) -> {
      ffi_close(socket)
      Error(error)
    }
    Ok(Nil) ->
      case start_owner(owner) {
        Ok(#(subject, pid)) ->
          Ok(Connection(
            subject:,
            owner: pid,
            request_timeout: config.request_timeout,
          ))
        Error(reason) -> {
          ffi_close(socket)
          Error(ConnectFailed(reason))
        }
      }
  }
}

/// Sends a command, given as its arguments, and returns the reply. A
/// top-level error reply becomes `Error(ServerError(..))`; errors nested in
/// an aggregate stay values.
pub fn command(
  connection: Connection,
  arguments: List(BitArray),
) -> Result(Value, Error) {
  command_within(connection, arguments, connection.request_timeout)
}

/// Like `command`, with a deadline of `milliseconds` from now instead of the
/// connection's default.
pub fn command_within(
  connection: Connection,
  arguments: List(BitArray),
  milliseconds: Int,
) -> Result(Value, Error) {
  let deadline = ffi_monotonic_ms() + milliseconds
  let request = resp_codec.encode_command(arguments)
  let outcome =
    call(connection, milliseconds + reply_grace_ms, fn(reply_to) {
      Request(request:, deadline:, reply_to:)
    })
  case outcome {
    Answered(result) -> result
    OwnerGone -> Error(NotSent(ConnectionClosed))
    NoAnswer -> Error(OutcomeUnknown(Timeout))
  }
}

/// Closes the connection. Commands still waiting are not sent. Closing a
/// closed connection does nothing.
pub fn close(connection: Connection) -> Nil {
  let _ = call(connection, reply_grace_ms, Shutdown)
  Nil
}

// ── Caller side ──────────────────────────────────────────────────────

type CallOutcome(reply) {
  Answered(reply)
  OwnerGone
  NoAnswer
}

/// Like `process.call`, but reports a stopped owner or a missing answer
/// instead of crashing the caller.
fn call(
  connection: Connection,
  timeout: Int,
  message: fn(Subject(reply)) -> Message,
) -> CallOutcome(reply) {
  let reply_to = process.new_subject()
  let monitor = process.monitor(connection.owner)
  process.send(connection.subject, message(reply_to))
  let outcome =
    process.new_selector()
    |> process.select_map(reply_to, Answered)
    |> process.select_specific_monitor(monitor, fn(_) { OwnerGone })
    |> process.selector_receive(timeout)
  process.demonitor_process(monitor)
  case outcome {
    Ok(outcome) -> outcome
    Error(Nil) -> NoAnswer
  }
}

// ── Owner process ────────────────────────────────────────────────────

fn start_owner(owner: Owner) -> Result(#(Subject(Message), Pid), String) {
  let started =
    actor.new(owner)
    |> actor.on_message(handle_message)
    |> actor.start
  case started {
    Error(_) -> Error("could not start the connection process")
    Ok(actor.Started(pid:, data: subject)) -> {
      use Nil <- result.map(ffi_hand_over(owner.socket, pid))
      #(subject, pid)
    }
  }
}

fn handle_message(
  owner: Owner,
  message: Message,
) -> actor.Next(Owner, Message) {
  case message {
    Shutdown(reply_to) -> {
      ffi_close(owner.socket)
      process.send(reply_to, Nil)
      actor.stop()
    }
    Request(request:, deadline:, reply_to:) -> {
      let result = exchange(owner, request, deadline)
      process.send(reply_to, result)
      case keeps_connection(result) {
        True -> actor.continue(owner)
        False -> {
          ffi_close(owner.socket)
          actor.stop()
        }
      }
    }
  }
}

fn keeps_connection(result: Result(Value, Error)) -> Bool {
  case result {
    Ok(_) | Error(ServerError(..)) | Error(UnexpectedReply(_)) -> True
    Error(NotSent(DeadlineExceeded)) -> True
    Error(_) -> False
  }
}

// ── Wire exchange ────────────────────────────────────────────────────

fn handshake(
  owner: Owner,
  credentials: Option(Credentials),
  deadline: Int,
) -> Result(Nil, Error) {
  let auth = case credentials {
    None -> []
    Some(Credentials(username:, password:)) -> [
      <<"AUTH">>,
      <<username:utf8>>,
      <<password():utf8>>,
    ]
  }
  let request = resp_codec.encode_command([<<"HELLO">>, <<"3">>, ..auth])
  case exchange(owner, request, deadline) {
    Ok(Map(_)) -> Ok(Nil)
    Ok(other) -> Error(UnexpectedReply(other))
    Error(error) -> Error(error)
  }
}

/// Sends one request and reads exactly one reply before `deadline`.
fn exchange(
  owner: Owner,
  request: BitArray,
  deadline: Int,
) -> Result(Value, Error) {
  let remaining = deadline - ffi_monotonic_ms()
  use <- bool.guard(remaining <= 0, Error(NotSent(DeadlineExceeded)))
  case ffi_poll(owner.socket) {
    PendingData -> Error(NotSent(UnsolicitedData))
    PeerGone -> Error(NotSent(ConnectionClosed))
    Idle ->
      case ffi_send(owner.socket, request, remaining) {
        Ok(Nil) -> read_reply(owner, <<>>, deadline)
        Error(error) -> Error(OutcomeUnknown(unknown_reason(error)))
      }
  }
}

fn read_reply(
  owner: Owner,
  buffer: BitArray,
  deadline: Int,
) -> Result(Value, Error) {
  let remaining = int.max(deadline - ffi_monotonic_ms(), 0)
  case ffi_recv(owner.socket, remaining) {
    Error(error) -> Error(OutcomeUnknown(unknown_reason(error)))
    Ok(chunk) -> {
      let buffer = <<buffer:bits, chunk:bits>>
      use <- bool.guard(
        bit_array.byte_size(buffer) > owner.max_reply_bytes,
        Error(OutcomeUnknown(ReplyTooLarge)),
      )
      // shortcut: each read decodes the buffer from its start, which is
      // quadratic for a large aggregate arriving in many small reads; keep
      // the decoder's position if that shows up in profiles.
      case resp_codec.decode(buffer) {
        Complete(value, <<>>) -> top_level(value)
        Complete(_, _) -> Error(OutcomeUnknown(TrailingData))
        Invalid(reason) -> Error(OutcomeUnknown(MalformedReply(reason)))
        Incomplete -> read_reply(owner, buffer, deadline)
      }
    }
  }
}

fn top_level(value: Value) -> Result(Value, Error) {
  case value {
    SimpleError(line) -> Error(error.from_error_line(line))
    BlobError(code:, message:) -> Error(ServerError(code:, message:))
    _ -> Ok(value)
  }
}

fn unknown_reason(error: TransportError) -> error.UnknownReason {
  case error {
    TimedOut -> Timeout
    Closed -> PeerClosed
    Failed(reason) -> TransportFailed(reason)
  }
}

@external(erlang, "skeg_client_ffi", "connect")
fn ffi_connect(host: String, port: Int, timeout: Int) -> Result(Socket, String)

@external(erlang, "skeg_client_ffi", "send")
fn ffi_send(
  socket: Socket,
  data: BitArray,
  timeout: Int,
) -> Result(Nil, TransportError)

@external(erlang, "skeg_client_ffi", "recv")
fn ffi_recv(socket: Socket, timeout: Int) -> Result(BitArray, TransportError)

@external(erlang, "skeg_client_ffi", "poll")
fn ffi_poll(socket: Socket) -> Poll

@external(erlang, "skeg_client_ffi", "close")
fn ffi_close(socket: Socket) -> Nil

@external(erlang, "skeg_client_ffi", "hand_over")
fn ffi_hand_over(socket: Socket, owner: Pid) -> Result(Nil, String)

@external(erlang, "skeg_client_ffi", "monotonic_ms")
fn ffi_monotonic_ms() -> Int
