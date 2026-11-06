//// Errors returned by `skeg_client/connection` and the commands built on it.
////
//// The variants say what happened to the request, which is what decides
//// whether sending it again is safe:
////
//// - `ServerError`: the server read the request and refused it.
//// - `NotSent`: no byte of the request reached the server.
//// - `OutcomeUnknown`: the request may or may not have been applied. A write
////   must not be sent again blindly; read the data back first.

import gleam/string
import skeg_client/resp_codec.{type DecodeError, type Value}

pub type Error {
  /// The TCP connection could not be opened.
  ConnectFailed(reason: String)
  /// The server refused the request. `code` is the first word of the error
  /// line, such as `ERR`, `WRONGPASS` or `BACKPRESSURE`. The connection
  /// stays usable.
  ServerError(code: String, message: String)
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
  /// the same connection.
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

/// Whether sending the same request again cannot apply it twice and may
/// succeed: a refusal the server marks as temporary, or a request that
/// expired before it was sent. Every other error is permanent or needs a
/// decision from the caller.
pub fn is_retryable(error: Error) -> Bool {
  case error {
    ServerError(code: "BACKPRESSURE", ..)
    | ServerError(code: "RATELIMITED", ..) -> True
    NotSent(DeadlineExceeded) -> True
    _ -> False
  }
}

/// Builds a `ServerError` from a RESP error line such as `ERR bad request`.
pub fn from_error_line(line: String) -> Error {
  case string.split_once(line, " ") {
    Ok(#(code, message)) -> ServerError(code:, message:)
    Error(Nil) -> ServerError(code: line, message: "")
  }
}
