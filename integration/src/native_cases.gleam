//// Regression cases for the native-protocol client (`skeg_client/binary`)
//// against a live server started with `--protocol native`.

import gleam/bit_array
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import gleam/string
import skeg_client/binary

pub type Case {
  Case(name: String, run: fn(binary.Socket) -> Nil)
}

pub fn cases() -> List(Case) {
  [
    // Native v1 frames create durable disk indexes only, and a disk index
    // takes int8 among the v1 kinds. Flat indexes and the other kinds need
    // native v2 or RESP3.
    Case("v1_creates_only_int8_disk_indexes", fn(socket) {
      let assert Error(binary.ServerError(code, message)) =
        binary.vindex_create(
          socket,
          test_prefix <> "flat",
          4,
          binary.KindInt8,
          binary.BackendFlat,
        )
      assert code == binary.err_invalid_request
      assert string.contains(message, "native v2")
      let assert Error(binary.ServerError(code, _)) =
        binary.vindex_create(
          socket,
          test_prefix <> "disk-f32",
          4,
          binary.KindF32,
          binary.BackendDiskVamana,
        )
      assert code == binary.err_invalid_request
    }),
    Case("ping", fn(socket) {
      let assert Ok(Nil) = binary.ping(socket)
      Nil
    }),
    Case("ping_repeated", fn(socket) {
      range(50)
      |> list.each(fn(_) {
        let assert Ok(Nil) = binary.ping(socket)
        Nil
      })
      Nil
    }),
    Case("set_get_roundtrip", fn(socket) {
      let key = bit_array.from_string("gleam-test-key")
      let value = bit_array.from_string("gleam-test-value")
      let assert Ok(Nil) = binary.set(socket, key, value)
      let assert Ok(Some(got)) = binary.get(socket, key)
      assert got == value
    }),
    Case("set_overwrites_existing_value", fn(socket) {
      let key = bit_array.from_string("gleam-overwrite")
      let assert Ok(Nil) =
        binary.set(socket, key, bit_array.from_string("first"))
      let assert Ok(Nil) =
        binary.set(socket, key, bit_array.from_string("second"))
      let assert Ok(Some(got)) = binary.get(socket, key)
      assert got == bit_array.from_string("second")
    }),
    Case("get_missing_returns_none", fn(socket) {
      let key = bit_array.from_string("gleam-key-that-does-not-exist-12345")
      let assert Ok(None) = binary.get(socket, key)
      Nil
    }),
    Case("empty_value_roundtrip", fn(socket) {
      let key = bit_array.from_string("gleam-empty-val")
      let assert Ok(Nil) = binary.set(socket, key, <<>>)
      let assert Ok(Some(got)) = binary.get(socket, key)
      assert got == <<>>
    }),
    Case("binary_value_with_nulls", fn(socket) {
      let key = bit_array.from_string("gleam-bin")
      let value = <<0x00, 0x01, 0xFF, 0x42, 0x00>>
      let assert Ok(Nil) = binary.set(socket, key, value)
      let assert Ok(Some(got)) = binary.get(socket, key)
      assert got == value
    }),
    Case("large_value_4kib_roundtrip", fn(socket) {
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
      assert got == value
    }),
    Case("delete_existing_returns_true", fn(socket) {
      let key = bit_array.from_string("gleam-to-delete")
      let assert Ok(Nil) = binary.set(socket, key, bit_array.from_string("x"))
      let assert Ok(True) = binary.delete(socket, key)
      let assert Ok(None) = binary.get(socket, key)
      Nil
    }),
    Case("delete_missing_returns_false", fn(socket) {
      let key = bit_array.from_string("gleam-never-existed-xyz")
      let assert Ok(False) = binary.delete(socket, key)
      Nil
    }),
    Case("delete_idempotent_after_first_call", fn(socket) {
      let key = bit_array.from_string("gleam-del-twice")
      let assert Ok(Nil) = binary.set(socket, key, bit_array.from_string("x"))
      let assert Ok(True) = binary.delete(socket, key)
      let assert Ok(False) = binary.delete(socket, key)
      Nil
    }),
    Case("mget_mixed_returns_order_preserved", fn(socket) {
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
        _ -> panic as "unexpected result"
      }
    }),
    Case("mget_all_missing_returns_all_none", fn(socket) {
      let assert Ok(items) =
        binary.mget(socket, [
          bit_array.from_string("gm-none-a"),
          bit_array.from_string("gm-none-b"),
        ])
      case items {
        [None, None] -> Nil
        _ -> panic as "unexpected result"
      }
    }),
    Case("mget_empty_list_returns_empty", fn(socket) {
      let assert Ok(items) = binary.mget(socket, [])
      assert items == []
    }),
    Case("vector_create_drop", fn(socket) {
      let assert Ok(Nil) =
        binary.vindex_create(
          socket,
          test_prefix <> "cd-test",
          4,
          binary.KindInt8,
          binary.BackendDiskVamana,
        )
      let assert Ok(Nil) = binary.vindex_drop(socket, test_prefix <> "cd-test")
      Nil
    }),
    Case("vector_set_get_roundtrip", fn(socket) {
      let name = test_prefix <> "vrt"
      let v = [0.1, 0.2, 0.3, 0.4]
      let assert Ok(Nil) =
        binary.vindex_create(
          socket,
          name,
          4,
          binary.KindInt8,
          binary.BackendDiskVamana,
        )
      let assert Ok(Nil) = binary.vset(socket, name, 7, v)
      let assert Ok(Some(got)) = binary.vget(socket, name, 7)
      assert list.length(got) == 4
      let _ = binary.vindex_drop(socket, name)
      Nil
    }),
    Case("vector_get_missing_returns_none", fn(socket) {
      let name = test_prefix <> "vmiss"
      let assert Ok(Nil) =
        binary.vindex_create(
          socket,
          name,
          4,
          binary.KindInt8,
          binary.BackendDiskVamana,
        )
      let assert Ok(None) = binary.vget(socket, name, 9999)
      let _ = binary.vindex_drop(socket, name)
      Nil
    }),
    Case("vector_delete_existing_returns_true", fn(socket) {
      let name = test_prefix <> "vdel"
      let assert Ok(Nil) =
        binary.vindex_create(
          socket,
          name,
          4,
          binary.KindInt8,
          binary.BackendDiskVamana,
        )
      let assert Ok(Nil) = binary.vset(socket, name, 1, [0.1, 0.2, 0.3, 0.4])
      let assert Ok(True) = binary.vdel(socket, name, 1)
      let assert Ok(None) = binary.vget(socket, name, 1)
      let _ = binary.vindex_drop(socket, name)
      Nil
    }),
    Case("vector_search_self_returns_top_hit", fn(socket) {
      let name = test_prefix <> "vsearch"
      let v = [0.5, 0.5, 0.5, 0.5]
      let assert Ok(Nil) =
        binary.vindex_create(
          socket,
          name,
          4,
          binary.KindInt8,
          binary.BackendDiskVamana,
        )
      let assert Ok(Nil) = binary.vset(socket, name, 42, v)
      let assert Ok(hits) = binary.vsearch(socket, name, v, 1)
      case hits {
        [hit] -> {
          assert hit.id == 42
        }
        _ -> panic as "unexpected result"
      }
      let _ = binary.vindex_drop(socket, name)
      Nil
    }),
    Case("vector_search_returns_k_in_descending_score", fn(socket) {
      let name = test_prefix <> "vsearch-k"
      let assert Ok(Nil) =
        binary.vindex_create(
          socket,
          name,
          4,
          binary.KindInt8,
          binary.BackendDiskVamana,
        )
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
      assert list.length(hits) == 5
      // Scores must be non-increasing (descending order).
      case hits {
        [a, b, c, d, e] -> {
          assert a.score >=. b.score -. 0.000001
          assert b.score >=. c.score -. 0.000001
          assert c.score >=. d.score -. 0.000001
          assert d.score >=. e.score -. 0.000001
        }
        _ -> panic as "unexpected result"
      }
      let _ = binary.vindex_drop(socket, name)
      Nil
    }),
    Case("vector_search_on_missing_index_surfaces_server_error", fn(socket) {
      case binary.vsearch(socket, "gleam-nonexistent-index", [0.0], 1) {
        Ok(_) -> panic as "unexpected result"
        Error(binary.ServerError(_, _)) -> Nil
        Error(_) -> panic as "unexpected result"
      }
      // Connection survives a typed server error.
      let assert Ok(Nil) = binary.ping(socket)
      Nil
    }),
    Case("vindex_list_only_test_owned_when_clean", fn(socket) {
      cleanup_test_indexes(socket)
      let assert Ok(rows) = binary.vindex_list(socket)
      let owned =
        list.filter(rows, fn(v) { string.starts_with(v.name, test_prefix) })
      assert owned == []
    }),
    Case("vindex_list_reports_created_indexes", fn(socket) {
      cleanup_test_indexes(socket)
      let assert Ok(Nil) =
        binary.vindex_create(
          socket,
          test_prefix <> "vl-f32",
          4,
          binary.KindInt8,
          binary.BackendDiskVamana,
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
      assert list.length(owned) == 2
      // Alphabetical within the prefix: gltest-vl-disk before gltest-vl-f32.
      case owned {
        [a, b] -> {
          assert a.name == test_prefix <> "vl-disk"
          assert a.dim == 8
          assert a.backend == 1
          assert b.name == test_prefix <> "vl-f32"
          assert b.dim == 4
          assert b.backend == 1
        }
        _ -> panic as "unexpected result"
      }
      let _ = binary.vindex_drop(socket, test_prefix <> "vl-f32")
      let _ = binary.vindex_drop(socket, test_prefix <> "vl-disk")
      Nil
    }),
    Case("shards_returns_at_least_one_row", fn(socket) {
      let assert Ok(rows) = binary.shards(socket)
      assert list.length(rows) >= 1
      // Every row carries a positive cache budget by construction.
      list.each(rows, fn(r) {
        assert r.cache_budget > 0
        Nil
      })
    }),
    Case("vector_create_duplicate_surfaces_error", fn(socket) {
      let name = test_prefix <> "vdup"
      let assert Ok(Nil) =
        binary.vindex_create(
          socket,
          name,
          4,
          binary.KindInt8,
          binary.BackendDiskVamana,
        )
      case
        binary.vindex_create(
          socket,
          name,
          4,
          binary.KindInt8,
          binary.BackendDiskVamana,
        )
      {
        Ok(_) -> panic as "unexpected result"
        Error(binary.ServerError(_, _)) -> Nil
        Error(_) -> panic as "unexpected result"
      }
      let _ = binary.vindex_drop(socket, name)
      Nil
    }),
    Case("ping_after_set_and_delete_keeps_connection_alive", fn(socket) {
      let key = bit_array.from_string("gleam-lifecycle")
      let assert Ok(Nil) = binary.set(socket, key, bit_array.from_string("v"))
      let assert Ok(True) = binary.delete(socket, key)
      let assert Ok(Nil) = binary.ping(socket)
      Nil
    }),
    Case("multiple_set_get_cycles_are_stable", fn(socket) {
      range(50)
      |> list.each(fn(i) {
        let k = bit_array.from_string("cycle-" <> int.to_string(i))
        let v = bit_array.from_string("v-" <> int.to_string(i))
        let assert Ok(Nil) = binary.set(socket, k, v)
        let assert Ok(Some(got)) = binary.get(socket, k)
        assert got == v
        Nil
      })
      Nil
    }),
  ]
}

fn range(n: Int) -> List(Int) {
  range_loop(n - 1, [])
}

fn range_loop(i: Int, acc: List(Int)) -> List(Int) {
  case i < 0 {
    True -> acc
    False -> range_loop(i - 1, [i, ..acc])
  }
}

// test_prefix is used for every VINDEX the test suite creates. The
// cleanup logic only ever touches names starting with this prefix, so
// running `gleam test` against a server with real data (a demo, a
// production node accidentally pointed at) does NOT wipe its
// indexes. The earlier "drop everything we see" pattern was
// destructive; this prefix-scoped pattern is the safe replacement.
const test_prefix: String = "gltest-"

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
