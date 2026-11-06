//// Scripted TCP peer used to drive `skeg_client/connection` through
//// network conditions a real server rarely produces on demand.

import gleam/erlang/process.{type Pid}

pub type Step {
  /// Read exactly these bytes from the client.
  Expect(BitArray)
  Send(BitArray)
  Pause(milliseconds: Int)
  /// Read `length` bytes and send back `reply(request)`.
  Respond(length: Int, reply: fn(BitArray) -> BitArray)
  /// Fail if the client sends any byte within this many milliseconds.
  ExpectSilence(milliseconds: Int)
  /// Wait until the client closes the connection.
  ExpectClosed
  Close
}

pub type Peer {
  Peer(port: Int, pid: Pid)
}

pub fn start(steps: List(Step)) -> Peer {
  let #(port, pid) = ffi_start(steps)
  Peer(port:, pid:)
}

/// Waits for the script to finish. `Error` names the first step that failed.
pub fn outcome(peer: Peer) -> Result(Nil, String) {
  ffi_outcome(peer.pid, 5000)
}

/// A port with nothing listening on it.
pub fn closed_port() -> Int {
  ffi_closed_port()
}

@external(erlang, "skeg_test_peer_ffi", "start")
fn ffi_start(steps: List(Step)) -> #(Int, Pid)

@external(erlang, "skeg_test_peer_ffi", "outcome")
fn ffi_outcome(pid: Pid, timeout: Int) -> Result(Nil, String)

@external(erlang, "skeg_test_peer_ffi", "closed_port")
fn ffi_closed_port() -> Int
