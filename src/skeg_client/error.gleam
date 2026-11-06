//// Errors returned by `skeg_client/connection` and the commands built on it.
////
//// What an error proves about the request decides what the caller may do
//// next:
////
//// - `ConnectFailed`, `InvalidArgument` and `NotSent`: no byte of the
////   request reached the server, so nothing was applied. `nothing_applied`
////   is true only here.
//// - `ServerError`: the server answered with an error. It may have applied
////   part of the request before failing.
//// - `OutcomeUnknown`: no complete answer arrived. The request may have been
////   applied in full, in part, or not at all.
////
//// Send a write again only when `nothing_applied` is true, or after reading
//// back what the server holds.

import gleam/string
import skeg_client/resp_codec.{
  type DecodeError, type Value, BlobError, SimpleError,
}

pub type Error {
  /// The TCP connection could not be opened.
  ConnectFailed(reason: String)
  /// An argument cannot be sent as given, for example an id outside the
  /// unsigned 64-bit range. Nothing was sent.
  InvalidArgument(reason: String)
  /// The server answered with an error reply. `code` is the first word of
  /// the reply, such as `ERR`, `WRONGPASS` or `BACKPRESSURE`; `reply` is the
  /// reply exactly as received. The connection stays usable.
  ServerError(code: String, message: String, reply: Value)
  /// The request was not sent. The connection stays usable only after
  /// `DeadlineExceeded`.
  NotSent(reason: NotSentReason)
  /// The request may have been applied. The connection is closed.
  OutcomeUnknown(reason: UnknownReason)
  /// The server answered with a reply of a shape this command does not
  /// expect. The connection stays usable.
  UnexpectedReply(Value)
}

pub type NotSentReason {
  /// The connection was closed, by `close` or after an earlier failure.
  ConnectionClosed
  /// The request's deadline passed while it waited for earlier requests on
  /// the same connection. It is discarded, never sent later.
  DeadlineExceeded
  /// The server sent bytes nobody asked for. The connection is closed,
  /// because those bytes could otherwise be taken as the next reply.
  UnsolicitedData
}

pub type UnknownReason {
  /// No complete reply arrived before the deadline.
  Timeout
  /// The server closed the connection before replying in full.
  PeerClosed
  TransportFailed(String)
  /// The reply is not valid RESP.
  MalformedReply(DecodeError)
  /// More than one reply arrived for a single request.
  TrailingData
  /// The reply exceeds the connection's `max_reply_bytes`.
  ReplyTooLarge
}

/// Whether the error proves that the server applied nothing: the connection
/// was never opened, or the request was rejected or dropped before sending.
pub fn nothing_applied(error: Error) -> Bool {
  case error {
    ConnectFailed(_) | InvalidArgument(_) | NotSent(_) -> True
    _ -> False
  }
}

/// Whether the server described its refusal as temporary (`BACKPRESSURE`,
/// or `RATELIMITED` from a tenant backend), so the same request may succeed
/// later. This says nothing about effects already applied: combine it with
/// `nothing_applied`, or with a request that is safe to repeat.
pub fn is_temporary(error: Error) -> Bool {
  case error {
    ServerError(code: "BACKPRESSURE", ..)
    | ServerError(code: "RATELIMITED", ..) -> True
    _ -> False
  }
}

/// The `ServerError` for an error reply (`-...` or `!...`), or `Error(Nil)`
/// for any other value.
pub fn from_reply(reply: Value) -> Result(Error, Nil) {
  case reply {
    SimpleError(line) ->
      case string.split_once(line, " ") {
        Ok(#(code, message)) -> Ok(ServerError(code:, message:, reply:))
        Error(Nil) -> Ok(ServerError(code: line, message: "", reply:))
      }
    BlobError(code:, message:) -> Ok(ServerError(code:, message:, reply:))
    _ -> Error(Nil)
  }
}
