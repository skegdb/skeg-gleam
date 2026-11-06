//// Live cases for the RESP3 client against a strict multi-tenant server
//// with two tenant logins, `alice` and `bob`.

import gleam/erlang/process
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import skeg_client
import skeg_client/connection.{type Connection}
import skeg_client/error.{ServerError}
import skeg_client/kv
import skeg_client/server
import skeg_client/vector.{Disk, Durable, Ephemeral, Flat, Hit, Item, Tq2}

pub type Live {
  Live(
    port: Int,
    alice: #(String, String),
    bob: #(String, String),
    /// Restarts the server on the same data directory; returns the new port.
    restart: fn() -> Int,
  )
}

pub type Case {
  Case(name: String, run: fn(Live) -> Nil)
}

pub fn cases() -> List(Case) {
  [
    Case("anonymous connection is refused", anonymous_is_refused),
    Case("wrong password is refused", wrong_password_is_refused),
    Case("whoami names a distinct tenant per login", whoami_per_login),
    Case("capabilities describe a strict writable server", capabilities),
    Case("kv round trip", kv_round_trip),
    Case("durable index lifecycle", durable_index_lifecycle),
    Case("batch reports each item", batch_reports_each_item),
    Case("in-memory index is flat and ephemeral", in_memory_index),
    Case("if_not_exists accepts only identical settings", if_not_exists),
    Case("missing index is a server error", missing_index),
    Case("tenants do not see each other's indexes", tenants_are_isolated),
    Case("concurrent callers share one connection", concurrent_callers),
    // Last: it restarts the server.
    Case("durable data survives a restart", survives_restart),
  ]
}

const dim = 8

/// `from` to `to`, both included.
fn ids(from: Int, to: Int) -> List(Int) {
  int.range(from:, to: to + 1, with: [], run: fn(acc, i) { [i, ..acc] })
  |> list.reverse
}

fn open(live: Live, login: #(String, String)) -> Connection {
  let assert Ok(conn) =
    connection.new("127.0.0.1", live.port)
    |> connection.credentials(username: login.0, password: login.1)
    |> connection.connect
  conn
}

/// Components are multiples of 1/32, exact in float32, so a vector read
/// back can be compared for equality with the one written. Seeds that
/// differ modulo 64 give different vectors.
fn embedding(seed: Int) -> List(Float) {
  list.map(ids(0, dim - 1), fn(i) {
    int.to_float({ seed * 31 + i * 17 + seed * i * 7 } % 64) /. 32.0 -. 1.0
  })
}

fn payload(id: Int) -> BitArray {
  let lang = case id % 2 {
    0 -> "it"
    _ -> "en"
  }
  <<{ "lang=" <> lang <> " year=" <> int.to_string(2000 + id) }:utf8>>
}

// ── Authentication ───────────────────────────────────────────────────

fn anonymous_is_refused(live: Live) -> Nil {
  let assert Error(ServerError(code: "NOAUTH", ..)) =
    skeg_client.connect("127.0.0.1", live.port)
  Nil
}

fn wrong_password_is_refused(live: Live) -> Nil {
  let assert Error(ServerError(code: "WRONGPASS", ..)) =
    connection.new("127.0.0.1", live.port)
    |> connection.credentials(
      username: live.alice.0,
      password: "not-the-password",
    )
    |> connection.connect
  Nil
}

fn whoami_per_login(live: Live) -> Nil {
  let alice = open(live, live.alice)
  let bob = open(live, live.bob)
  let assert Ok(a) = server.whoami(alice)
  let assert Ok(b) = server.whoami(bob)
  assert a.mode == "tenant-aware"
  assert a.tenant != b.tenant
  connection.close(alice)
  connection.close(bob)
}

fn capabilities(live: Live) -> Nil {
  let conn = open(live, live.alice)
  let assert Ok(caps) = server.capabilities(conn)
  assert caps.auth_supported
  assert caps.auth_required
  assert !caps.read_only
  assert list.contains(caps.kinds, Tq2)
  assert server.has_feature(caps, "vsearch.filter")
  assert server.has_feature(caps, "vindex.create.persistence")
  assert caps.limits.max_dim >= dim
  assert caps.limits.max_k > 0
  connection.close(conn)
}

// ── Key-value ────────────────────────────────────────────────────────

fn kv_round_trip(live: Live) -> Nil {
  let conn = open(live, live.alice)
  let value = <<0, "\r\n", 255, "value">>
  let assert Ok(Nil) = kv.set(conn, <<"k1">>, value)
  let assert Ok(Nil) = kv.set(conn, <<"empty">>, <<>>)
  assert kv.get(conn, <<"k1">>) == Ok(Some(value))
  assert kv.get(conn, <<"empty">>) == Ok(Some(<<>>))
  assert kv.get(conn, <<"missing">>) == Ok(None)
  assert kv.mget(conn, [<<"missing">>, <<"k1">>, <<"empty">>])
    == Ok([None, Some(value), Some(<<>>)])
  assert kv.incr(conn, <<"counter">>) == Ok(1)
  assert kv.incr_by(conn, <<"counter">>, 41) == Ok(42)
  assert kv.delete(conn, [<<"k1">>, <<"missing">>]) == Ok(1)
  assert kv.get(conn, <<"k1">>) == Ok(None)
  let assert Ok(Nil) = kv.set(conn, <<"durable-key">>, <<"kept">>)
  connection.close(conn)
}

// ── Vectors ──────────────────────────────────────────────────────────

fn durable_index_lifecycle(live: Live) -> Nil {
  let conn = open(live, live.alice)
  let assert Ok(Nil) = vector.create(conn, vector.index("docs", dim))
  let assert Ok(info) = vector.info(conn, "docs")
  assert info.dim == dim
  assert info.kind == Tq2
  assert info.backend == Disk
  assert info.persistence == Durable
  let assert Some(_) = info.incarnation

  list.each(ids(1, 20), fn(id) {
    let assert Ok(Nil) =
      vector.set_with_payload(conn, "docs", id, embedding(id), payload(id))
    Nil
  })
  let max_id = 18_446_744_073_709_551_615
  let assert Ok(Nil) = vector.set(conn, "docs", max_id, embedding(99))

  let assert Ok(Some(stored)) = vector.get(conn, "docs", 7)
  assert stored == embedding(7)
  assert vector.get(conn, "docs", 12_345) == Ok(None)

  let assert Ok([Hit(id: 7, ..), ..]) =
    vector.search(conn, "docs", vector.query(embedding(7), 3))
  let assert Ok(italian) =
    vector.search(
      conn,
      "docs",
      vector.query(embedding(7), 20)
        |> vector.search_list(64)
        |> vector.with_payload
        |> vector.filter("lang = it"),
    )
  assert italian != []
  list.each(italian, fn(hit) {
    assert hit.id % 2 == 0
    assert hit.payload == Some(payload(hit.id))
  })
  let assert Ok(maximum) =
    vector.search(conn, "docs", vector.query(embedding(99), 1))
  assert list.map(maximum, fn(hit) { hit.id }) == [max_id]

  assert vector.delete(conn, "docs", 20) == Ok(True)
  assert vector.delete(conn, "docs", 20) == Ok(False)
  let assert Ok(indexes) = vector.list(conn)
  let assert Ok(docs) = list.find(indexes, fn(index) { index.name == "docs" })
  assert docs.dim == dim
  connection.close(conn)
}

fn batch_reports_each_item(live: Live) -> Nil {
  let conn = open(live, live.alice)
  let assert Ok(Nil) = vector.create(conn, vector.index("batch", dim))
  let assert Ok([Ok(Nil), Error(ServerError(code: "ERR", ..)), Ok(Nil)]) =
    vector.set_many(conn, "batch", [
      Item(id: 1, vector: embedding(1), payload: Some(<<"lang=it">>)),
      Item(id: 2, vector: [1.0, 2.0], payload: None),
      Item(id: 3, vector: embedding(3), payload: None),
    ])
  let assert Ok(Some(_)) = vector.get(conn, "batch", 1)
  assert vector.get(conn, "batch", 2) == Ok(None)
  let assert Ok(Some(_)) = vector.get(conn, "batch", 3)
  connection.close(conn)
}

fn in_memory_index(live: Live) -> Nil {
  let conn = open(live, live.alice)
  let assert Ok(Nil) =
    vector.create(conn, vector.index("scratch", dim) |> vector.in_memory)
  let assert Ok(info) = vector.info(conn, "scratch")
  assert info.backend == Flat
  assert info.persistence == Ephemeral
  let assert Ok(Nil) = vector.drop(conn, "scratch")
  let assert Error(ServerError(..)) = vector.info(conn, "scratch")
  connection.close(conn)
}

fn if_not_exists(live: Live) -> Nil {
  let conn = open(live, live.alice)
  let spec = vector.index("idem", dim) |> vector.if_not_exists
  let assert Ok(Nil) = vector.create(conn, spec)
  let assert Ok(Nil) = vector.create(conn, spec)
  let assert Error(ServerError(..)) =
    vector.create(conn, vector.index("idem", dim * 2) |> vector.if_not_exists)
  let assert Error(ServerError(..)) =
    vector.create(conn, vector.index("idem", dim))
  connection.close(conn)
}

fn missing_index(live: Live) -> Nil {
  let conn = open(live, live.alice)
  let assert Error(ServerError(..)) = vector.info(conn, "absent")
  let assert Error(ServerError(..)) =
    vector.search(conn, "absent", vector.query(embedding(1), 1))
  connection.close(conn)
}

fn tenants_are_isolated(live: Live) -> Nil {
  let alice = open(live, live.alice)
  let bob = open(live, live.bob)
  let assert Ok(indexes) = vector.list(bob)
  assert !list.any(indexes, fn(index) { index.name == "docs" })
  let assert Ok(Nil) = vector.create(bob, vector.index("docs", 4))
  let assert Ok(Nil) = vector.set(bob, "docs", 7, [1.0, 0.0, 0.0, 0.0])
  let assert Ok(alice_info) = vector.info(alice, "docs")
  assert alice_info.dim == dim
  let assert Ok(Some(alice_vector)) = vector.get(alice, "docs", 7)
  assert alice_vector == embedding(7)
  let assert Ok(Nil) = kv.set(bob, <<"durable-key">>, <<"bob">>)
  assert kv.get(alice, <<"durable-key">>) == Ok(Some(<<"kept">>))
  connection.close(alice)
  connection.close(bob)
}

fn concurrent_callers(live: Live) -> Nil {
  let conn = open(live, live.alice)
  let assert Ok(Nil) = vector.create(conn, vector.index("shared", dim))
  let done = process.new_subject()
  let callers = 16
  list.each(ids(1, callers), fn(id) {
    process.spawn(fn() {
      process.send(done, #(id, vector.set(conn, "shared", id, embedding(id))))
    })
  })
  list.each(ids(1, callers), fn(_) {
    let assert Ok(#(_, Ok(Nil))) = process.receive(done, 10_000)
    Nil
  })
  list.each(ids(1, callers), fn(id) {
    assert vector.get(conn, "shared", id) == Ok(Some(embedding(id)))
  })
  connection.close(conn)
}

fn survives_restart(live: Live) -> Nil {
  let before = open(live, live.alice)
  let assert Ok(info) = vector.info(before, "docs")
  let query = vector.query(embedding(7), 5) |> vector.filter("lang = it")
  let assert Ok(hits) = vector.search(before, "docs", query)
  connection.close(before)

  let port = live.restart()
  let after = open(Live(..live, port:), live.alice)
  let assert Ok(reopened) = vector.info(after, "docs")
  assert reopened.incarnation == info.incarnation
  assert reopened.dim == info.dim
  assert reopened.persistence == Durable
  assert vector.get(after, "docs", 7) == Ok(Some(embedding(7)))
  assert vector.get(after, "docs", 20) == Ok(None)
  let assert Ok(hits_after) = vector.search(after, "docs", query)
  assert list.map(hits_after, fn(hit) { hit.id })
    == list.map(hits, fn(hit) { hit.id })
  assert kv.get(after, <<"durable-key">>) == Ok(Some(<<"kept">>))
  let assert Error(ServerError(..)) = vector.info(after, "scratch")
  connection.close(after)
}
