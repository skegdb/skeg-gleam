//// Native-protocol client tests that need no server. The live cases are in
//// `integration/src/native_cases.gleam`.

import gleeunit/should
import skeg_client/binary

pub fn connect_to_bad_port_returns_connect_error_test() {
  // Port 1 is privileged & almost never listening. The TCP layer rejects
  // the connect quickly; we surface that as ConnectError.
  case binary.connect("127.0.0.1", 1) {
    Ok(_) -> should.fail()
    Error(binary.ConnectError(_)) -> Nil
    Error(_) -> should.fail()
  }
}

// ── Error codes ──────────────────────────────────────────────────────
//
// `0x04 Backpressure` is the only retryable native error code.

pub fn backpressure_frame_decodes_and_is_retryable_test() {
  let body = <<binary.err_backpressure:size(8), 0:size(8)>>
  case binary.decode_err(body) {
    binary.ServerError(code, _) -> {
      should.equal(code, binary.err_backpressure)
      should.be_true(binary.is_retryable(code))
    }
    _ -> should.fail()
  }
}

pub fn known_permanent_codes_are_not_retryable_test() {
  should.be_false(binary.is_retryable(binary.err_not_found))
  should.be_false(binary.is_retryable(binary.err_invalid_request))
  should.be_false(binary.is_retryable(binary.err_internal))
}

pub fn unknown_error_code_keeps_its_byte_and_is_not_retryable_test() {
  // 0x2A is not a code any build of skeg-server has ever emitted. The
  // decoder must keep the raw byte rather than substitute a known code
  // (substituting would be a client inventing a classification the
  // server never sent), and it must not be treated as retryable.
  let unknown_code = 0x2A
  let body = <<unknown_code:size(8), 0:size(8)>>
  case binary.decode_err(body) {
    binary.ServerError(code, _) -> {
      should.equal(code, unknown_code)
      should.be_false(binary.is_retryable(code))
    }
    _ -> should.fail()
  }
}
