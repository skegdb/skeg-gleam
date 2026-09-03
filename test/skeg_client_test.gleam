//// Gleam integration tests.
////
//// These tests require a running skeg-server. Export SKEG_TEST_PORT
//// before running `gleam test`:
////
////    SKEG_TEST_PORT=7400 gleam test
////
//// When SKEG_TEST_PORT is not set the suite no-ops (gleeunit lacks a
//// "skip" primitive; each test guards with `with_socket`).

import gleam/bit_array
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import gleeunit
import gleeunit/should

import skeg_client/binary
import skeg_client/resp3

/// Helper: 0..n-1 as a list. Lets us avoid depending on `list.range`,
/// which is not exposed in every gleam_stdlib version this project may
/// build against.
fn range(n: Int) -> List(Int) {
  range_loop(n - 1, [])
}

fn range_loop(i: Int, acc: List(Int)) -> List(Int) {
  case i < 0 {
    True -> acc
    False -> range_loop(i - 1, [i, ..acc])
  }
}

pub fn main() -> Nil {
  gleeunit.main()
}

@external(erlang, "skeg_client_ffi", "get_env")
fn ffi_get_env(name: BitArray) -> Result(BitArray, Nil)

fn server_port() -> Result(Int, Nil) {
  case ffi_get_env(bit_array.from_string("SKEG_TEST_PORT")) {
    Ok(raw) ->
      case bit_array.to_string(raw) {
        Ok(s) -> int.parse(s)
        Error(_) -> Error(Nil)
      }
    Error(_) -> Error(Nil)
  }
}

fn with_socket(continuation: fn(binary.Socket) -> Nil) -> Nil {
  case server_port() {
    Ok(port) -> {
      let assert Ok(socket) = binary.connect("127.0.0.1", port)
      continuation(socket)
      let _ = binary.close(socket)
      Nil
    }
    Error(_) -> Nil
  }
}

// ── connection / PING ────────────────────────────────────────────────

pub fn ping_test() {
  with_socket(fn(socket) {
    let assert Ok(Nil) = binary.ping(socket)
    Nil
  })
}

pub fn ping_repeated_test() {
  with_socket(fn(socket) {
    range(50)
    |> list.each(fn(_) {
      let assert Ok(Nil) = binary.ping(socket)
      Nil
    })
    Nil
  })
}

pub fn connect_to_bad_port_returns_connect_error_test() {
  // Port 1 is privileged & almost never listening. The TCP layer rejects
  // the connect quickly; we surface that as ConnectError.
  case binary.connect("127.0.0.1", 1) {
    Ok(_) -> should.fail()
    Error(binary.ConnectError(_)) -> Nil
    Error(_) -> should.fail()
  }
}

// ── KV roundtrip ─────────────────────────────────────────────────────

pub fn set_get_roundtrip_test() {
  with_socket(fn(socket) {
    let key = bit_array.from_string("gleam-test-key")
    let value = bit_array.from_string("gleam-test-value")
    let assert Ok(Nil) = binary.set(socket, key, value)
    let assert Ok(Some(got)) = binary.get(socket, key)
    should.equal(got, value)
  })
}

pub fn set_overwrites_existing_value_test() {
  with_socket(fn(socket) {
    let key = bit_array.from_string("gleam-overwrite")
    let assert Ok(Nil) = binary.set(socket, key, bit_array.from_string("first"))
    let assert Ok(Nil) =
      binary.set(socket, key, bit_array.from_string("second"))
    let assert Ok(Some(got)) = binary.get(socket, key)
    should.equal(got, bit_array.from_string("second"))
  })
}

pub fn get_missing_returns_none_test() {
  with_socket(fn(socket) {
    let key = bit_array.from_string("gleam-key-that-does-not-exist-12345")
    let assert Ok(None) = binary.get(socket, key)
    Nil
  })
}

pub fn empty_value_roundtrip_test() {
  with_socket(fn(socket) {
    let key = bit_array.from_string("gleam-empty-val")
    let assert Ok(Nil) = binary.set(socket, key, <<>>)
    let assert Ok(Some(got)) = binary.get(socket, key)
    should.equal(got, <<>>)
  })
}

pub fn binary_value_with_nulls_test() {
  with_socket(fn(socket) {
    let key = bit_array.from_string("gleam-bin")
    let value = <<0x00, 0x01, 0xFF, 0x42, 0x00>>
    let assert Ok(Nil) = binary.set(socket, key, value)
    let assert Ok(Some(got)) = binary.get(socket, key)
    should.equal(got, value)
  })
}

pub fn large_value_4kib_roundtrip_test() {
  with_socket(fn(socket) {
    // Build a 4 KiB blob without leaning on string repetition.
    let value =
      range(4096)
      |> list.fold(<<>>, fn(acc, i) {
        let byte = case i % 256 {
          n -> n
        }
        bit_array.append(acc, <<byte:size(8)>>)
      })
    let key = bit_array.from_string("gleam-4kib")
    let assert Ok(Nil) = binary.set(socket, key, value)
    let assert Ok(Some(got)) = binary.get(socket, key)
    should.equal(got, value)
  })
}

// ── DELETE ───────────────────────────────────────────────────────────

pub fn delete_existing_returns_true_test() {
  with_socket(fn(socket) {
    let key = bit_array.from_string("gleam-to-delete")
    let assert Ok(Nil) = binary.set(socket, key, bit_array.from_string("x"))
    let assert Ok(True) = binary.delete(socket, key)
    let assert Ok(None) = binary.get(socket, key)
    Nil
  })
}

pub fn delete_missing_returns_false_test() {
  with_socket(fn(socket) {
    let key = bit_array.from_string("gleam-never-existed-xyz")
    let assert Ok(False) = binary.delete(socket, key)
    Nil
  })
}

pub fn delete_idempotent_after_first_call_test() {
  with_socket(fn(socket) {
    let key = bit_array.from_string("gleam-del-twice")
    let assert Ok(Nil) = binary.set(socket, key, bit_array.from_string("x"))
    let assert Ok(True) = binary.delete(socket, key)
    let assert Ok(False) = binary.delete(socket, key)
    Nil
  })
}

// ── MGET ─────────────────────────────────────────────────────────────

pub fn mget_mixed_returns_order_preserved_test() {
  with_socket(fn(socket) {
    let assert Ok(Nil) =
      binary.set(
        socket,
        bit_array.from_string("gm-a"),
        bit_array.from_string("av"),
      )
    let assert Ok(Nil) =
      binary.set(
        socket,
        bit_array.from_string("gm-c"),
        bit_array.from_string("cv"),
      )
    let assert Ok(items) =
      binary.mget(socket, [
        bit_array.from_string("gm-a"),
        bit_array.from_string("gm-b-missing"),
        bit_array.from_string("gm-c"),
      ])
    case items {
      [Some(_), None, Some(_)] -> Nil
      _ -> should.fail()
    }
  })
}

pub fn mget_all_missing_returns_all_none_test() {
  with_socket(fn(socket) {
    let assert Ok(items) =
      binary.mget(socket, [
        bit_array.from_string("gm-none-a"),
        bit_array.from_string("gm-none-b"),
      ])
    case items {
      [None, None] -> Nil
      _ -> should.fail()
    }
  })
}

pub fn mget_empty_list_returns_empty_test() {
  with_socket(fn(socket) {
    let assert Ok(items) = binary.mget(socket, [])
    should.equal(list.length(items), 0)
  })
}

// ── vectors ──────────────────────────────────────────────────────────

pub fn vector_create_drop_test() {
  with_socket(fn(socket) {
    let assert Ok(Nil) =
      binary.vindex_create(
        socket,
        test_prefix <> "cd-test",
        4,
        binary.KindF32,
        binary.BackendFlat,
      )
    let assert Ok(Nil) = binary.vindex_drop(socket, test_prefix <> "cd-test")
    Nil
  })
}

pub fn vector_set_get_roundtrip_test() {
  with_socket(fn(socket) {
    let name = test_prefix <> "vrt"
    let v = [0.1, 0.2, 0.3, 0.4]
    let assert Ok(Nil) =
      binary.vindex_create(socket, name, 4, binary.KindF32, binary.BackendFlat)
    let assert Ok(Nil) = binary.vset(socket, name, 7, v)
    let assert Ok(Some(got)) = binary.vget(socket, name, 7)
    should.equal(list.length(got), 4)
    let _ = binary.vindex_drop(socket, name)
    Nil
  })
}

pub fn vector_get_missing_returns_none_test() {
  with_socket(fn(socket) {
    let name = test_prefix <> "vmiss"
    let assert Ok(Nil) =
      binary.vindex_create(socket, name, 4, binary.KindF32, binary.BackendFlat)
    let assert Ok(None) = binary.vget(socket, name, 9999)
    let _ = binary.vindex_drop(socket, name)
    Nil
  })
}

pub fn vector_delete_existing_returns_true_test() {
  with_socket(fn(socket) {
    let name = test_prefix <> "vdel"
    let assert Ok(Nil) =
      binary.vindex_create(socket, name, 4, binary.KindF32, binary.BackendFlat)
    let assert Ok(Nil) = binary.vset(socket, name, 1, [0.1, 0.2, 0.3, 0.4])
    let assert Ok(True) = binary.vdel(socket, name, 1)
    let assert Ok(None) = binary.vget(socket, name, 1)
    let _ = binary.vindex_drop(socket, name)
    Nil
  })
}

pub fn vector_search_self_returns_top_hit_test() {
  with_socket(fn(socket) {
    let name = test_prefix <> "vsearch"
    let v = [0.5, 0.5, 0.5, 0.5]
    let assert Ok(Nil) =
      binary.vindex_create(socket, name, 4, binary.KindF32, binary.BackendFlat)
    let assert Ok(Nil) = binary.vset(socket, name, 42, v)
    let assert Ok(hits) = binary.vsearch(socket, name, v, 1)
    case hits {
      [hit] -> should.equal(hit.id, 42)
      _ -> should.fail()
    }
    let _ = binary.vindex_drop(socket, name)
    Nil
  })
}

pub fn vector_search_returns_k_in_descending_score_test() {
  with_socket(fn(socket) {
    let name = test_prefix <> "vsearch-k"
    let assert Ok(Nil) =
      binary.vindex_create(socket, name, 4, binary.KindF32, binary.BackendFlat)
    range(10)
    |> list.each(fn(i) {
      let id = i + 1
      let f = int.to_float(id)
      let assert Ok(Nil) =
        binary.vset(socket, name, id, [f, f /. 2.0, f /. 3.0, f /. 4.0])
      Nil
    })
    let assert Ok(hits) =
      binary.vsearch(socket, name, [5.0, 2.5, 1.667, 1.25], 5)
    should.equal(list.length(hits), 5)
    // Scores must be non-increasing (descending order).
    case hits {
      [a, b, c, d, e] -> {
        should.be_true(a.score >=. b.score -. 0.000001)
        should.be_true(b.score >=. c.score -. 0.000001)
        should.be_true(c.score >=. d.score -. 0.000001)
        should.be_true(d.score >=. e.score -. 0.000001)
      }
      _ -> should.fail()
    }
    let _ = binary.vindex_drop(socket, name)
    Nil
  })
}

pub fn vector_search_on_missing_index_surfaces_server_error_test() {
  with_socket(fn(socket) {
    case binary.vsearch(socket, "gleam-nonexistent-index", [0.0], 1) {
      Ok(_) -> should.fail()
      Error(binary.ServerError(_, _)) -> Nil
      Error(_) -> should.fail()
    }
    // Connection survives a typed server error.
    let assert Ok(Nil) = binary.ping(socket)
    Nil
  })
}

// test_prefix is used for every VINDEX the test suite creates. The
// cleanup logic only ever touches names starting with this prefix, so
// running `gleam test` against a server with real data (a demo, a
// production node accidentally pointed at) does NOT wipe its
// indexes. The earlier "drop everything we see" pattern was
// destructive; this prefix-scoped pattern is the safe replacement.
const test_prefix: String = "gltest-"

/// Drop only the VINDEXes this test suite owns (prefix-matched).
fn cleanup_test_indexes(socket: binary.Socket) -> Nil {
  let assert Ok(existing) = binary.vindex_list(socket)
  list.each(existing, fn(v) {
    case string.starts_with(v.name, test_prefix) {
      True -> {
        let _ = binary.vindex_drop(socket, v.name)
        Nil
      }
      False -> Nil
    }
  })
}

pub fn vindex_list_only_test_owned_when_clean_test() {
  with_socket(fn(socket) {
    cleanup_test_indexes(socket)
    let assert Ok(rows) = binary.vindex_list(socket)
    let owned =
      list.filter(rows, fn(v) { string.starts_with(v.name, test_prefix) })
    should.equal(list.length(owned), 0)
  })
}

pub fn vindex_list_reports_created_indexes_test() {
  with_socket(fn(socket) {
    cleanup_test_indexes(socket)
    let assert Ok(Nil) =
      binary.vindex_create(
        socket,
        test_prefix <> "vl-flat",
        4,
        binary.KindF32,
        binary.BackendFlat,
      )
    let assert Ok(Nil) =
      binary.vindex_create(
        socket,
        test_prefix <> "vl-disk",
        8,
        binary.KindInt8,
        binary.BackendDiskVamana,
      )
    let assert Ok(rows) = binary.vindex_list(socket)
    let owned =
      list.filter(rows, fn(v) { string.starts_with(v.name, test_prefix) })
    should.equal(list.length(owned), 2)
    // Alphabetical within the prefix: gltest-vl-disk before gltest-vl-flat.
    case owned {
      [a, b] -> {
        should.equal(a.name, test_prefix <> "vl-disk")
        should.equal(a.dim, 8)
        should.equal(a.backend, 1)
        should.equal(b.name, test_prefix <> "vl-flat")
        should.equal(b.dim, 4)
        should.equal(b.backend, 0)
      }
      _ -> should.fail()
    }
    let _ = binary.vindex_drop(socket, test_prefix <> "vl-flat")
    let _ = binary.vindex_drop(socket, test_prefix <> "vl-disk")
    Nil
  })
}

pub fn shards_returns_at_least_one_row_test() {
  with_socket(fn(socket) {
    let assert Ok(rows) = binary.shards(socket)
    should.be_true(list.length(rows) >= 1)
    // Every row carries a positive cache budget by construction.
    list.each(rows, fn(r) {
      should.be_true(r.cache_budget > 0)
      Nil
    })
  })
}

pub fn vector_create_duplicate_surfaces_error_test() {
  with_socket(fn(socket) {
    let name = test_prefix <> "vdup"
    let assert Ok(Nil) =
      binary.vindex_create(socket, name, 4, binary.KindF32, binary.BackendFlat)
    case
      binary.vindex_create(socket, name, 4, binary.KindF32, binary.BackendFlat)
    {
      Ok(_) -> should.fail()
      Error(binary.ServerError(_, _)) -> Nil
      Error(_) -> should.fail()
    }
    let _ = binary.vindex_drop(socket, name)
    Nil
  })
}

// ── transport lifecycle ──────────────────────────────────────────────

pub fn ping_after_set_and_delete_keeps_connection_alive_test() {
  with_socket(fn(socket) {
    let key = bit_array.from_string("gleam-lifecycle")
    let assert Ok(Nil) = binary.set(socket, key, bit_array.from_string("v"))
    let assert Ok(True) = binary.delete(socket, key)
    let assert Ok(Nil) = binary.ping(socket)
    Nil
  })
}

pub fn multiple_set_get_cycles_are_stable_test() {
  with_socket(fn(socket) {
    range(50)
    |> list.each(fn(i) {
      let k = bit_array.from_string("cycle-" <> int.to_string(i))
      let v = bit_array.from_string("v-" <> int.to_string(i))
      let assert Ok(Nil) = binary.set(socket, k, v)
      let assert Ok(Some(got)) = binary.get(socket, k)
      should.equal(got, v)
      Nil
    })
    Nil
  })
}

// ── native ErrCode / retryability (0.8.0, pure, no server needed) ─────
//
// skeg-server 0.8.0 adds a fourth native error code, `0x04 Backpressure`,
// which is the only retryable one. These tests exercise the decoder and
// the classification helper directly against hand-built frame bodies -
// no live server required, unlike everything else in this file.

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

// ── RESP3 retryable classification (0.8.0) ─────────────────────────────
//
// Retryable refusals on RESP3 begin with `BACKPRESSURE` (server-decided)
// or `RATELIMITED` (passed through verbatim from a tenant backend).
// `is_retryable` must be a table of exact first words, not a prefix
// check on one of them - a message that merely starts with the same
// letters, or carries the word anywhere but first, must not match.

pub fn resp3_backpressure_line_is_retryable_test() {
  should.be_true(resp3.is_retryable("BACKPRESSURE ingress budget: full"))
}

pub fn resp3_ratelimited_line_is_retryable_test() {
  should.be_true(resp3.is_retryable("RATELIMITED try again later"))
}

pub fn resp3_err_line_is_not_retryable_test() {
  should.be_false(resp3.is_retryable("ERR tenant vector quota exceeded"))
}

pub fn resp3_word_containing_backpressure_is_not_a_prefix_match_test() {
  // Same leading letters as BACKPRESSURE but not an exact word match -
  // a prefix check on "BACKPRESSURE" would wrongly accept this.
  should.be_false(resp3.is_retryable("BACKPRESSUREX something"))
}

pub fn resp3_backpressure_not_as_first_word_is_not_retryable_test() {
  should.be_false(resp3.is_retryable("ERR see BACKPRESSURE for details"))
}

pub fn resp3_line_with_no_space_matches_whole_line_test() {
  should.be_true(resp3.is_retryable("BACKPRESSURE"))
  should.be_false(resp3.is_retryable("RATELIMIT"))
}
