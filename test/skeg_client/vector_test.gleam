import gleam/bit_array
import gleam/int
import gleam/list
import gleam/option.{None, Some}
import skeg_client/connection
import skeg_client/error.{InvalidArgument, NotSent, ServerError, UnexpectedReply}
import skeg_client/resp_codec.{
  Array, BulkString, Integer, SimpleError, SimpleString,
}
import skeg_client/test_peer.{Expect, ExpectSilence, Send, expect_command}
import skeg_client/vector.{
  Binary, Disk, Durable, Ephemeral, F32, Flat, Hit, IndexInfo, IndexSummary,
  Item, Tq2, Tq4, UnknownKind,
}

// ── Arguments rejected before sending ────────────────────────────────

pub fn ids_outside_unsigned_64_bits_are_not_sent_test() {
  let #(peer, conn) = test_peer.session([ExpectSilence(150)])
  let assert Error(InvalidArgument(_)) = vector.set(conn, "docs", -1, [1.0])
  let assert Error(InvalidArgument(_)) =
    vector.set(conn, "docs", 18_446_744_073_709_551_616, [1.0])
  let assert Error(InvalidArgument(_)) = vector.get(conn, "docs", -1)
  let assert Error(InvalidArgument(_)) = vector.delete(conn, "docs", -1)
  assert test_peer.outcome(peer) == Ok(Nil)
  connection.close(conn)
}

pub fn components_outside_float32_are_not_sent_test() {
  let #(peer, conn) = test_peer.session([ExpectSilence(150)])
  let assert Error(InvalidArgument(_)) =
    vector.set(conn, "docs", 1, [1.0, 3.5e38])
  let assert Error(InvalidArgument(_)) = vector.set(conn, "docs", 1, [-3.5e38])
  let assert Error(InvalidArgument(_)) = vector.set(conn, "docs", 1, [])
  let assert Error(InvalidArgument(_)) =
    vector.search(conn, "docs", vector.query([], 10))
  assert test_peer.outcome(peer) == Ok(Nil)
  connection.close(conn)
}

pub fn search_with_a_non_positive_k_is_not_sent_test() {
  let #(peer, conn) = test_peer.session([ExpectSilence(150)])
  let assert Error(InvalidArgument(_)) =
    vector.search(conn, "docs", vector.query([1.0], 0))
  let assert Error(InvalidArgument(_)) =
    vector.search(
      conn,
      "docs",
      vector.query([1.0], 5) |> vector.search_list(-1),
    )
  assert test_peer.outcome(peer) == Ok(Nil)
  connection.close(conn)
}

pub fn batch_that_breaks_a_server_limit_is_not_sent_test() {
  let #(peer, conn) = test_peer.session([ExpectSilence(150)])
  let item = Item(id: 1, vector: [1.0], payload: None)
  assert vector.set_many(conn, "docs", [])
    == Error(InvalidArgument("a batch needs at least one item"))
  let assert Error(InvalidArgument(_)) =
    vector.set_many(conn, "docs", list.repeat(item, vector.max_batch_items + 1))
  let assert Error(InvalidArgument(_)) =
    vector.set_many(conn, "docs", [
      Item(id: 1, vector: [1.0], payload: Some(<<0:size(8_388_616)>>)),
    ])
  assert test_peer.outcome(peer) == Ok(Nil)
  connection.close(conn)
}

pub fn empty_payload_in_a_batch_is_not_sent_test() {
  // The server stores an empty batch payload as no payload at all, which
  // would silently differ from `set_with_payload(.., <<>>)`.
  let #(peer, conn) = test_peer.session([ExpectSilence(150)])
  let assert Error(InvalidArgument(_)) =
    vector.set_many(conn, "docs", [
      Item(id: 1, vector: [1.0], payload: Some(<<>>)),
    ])
  assert test_peer.outcome(peer) == Ok(Nil)
  connection.close(conn)
}

// ── Replies of the wrong shape ───────────────────────────────────────

pub fn vector_of_a_length_not_divisible_by_four_is_unexpected_test() {
  let #(_, conn) =
    test_peer.session([
      expect_command([<<"SKEG.VGET">>, <<"docs">>, <<"7">>]),
      Send(<<"$3\r\nabc\r\n">>),
    ])
  assert vector.get(conn, "docs", 7)
    == Error(UnexpectedReply(BulkString(<<"abc">>)))
  connection.close(conn)
}

pub fn stored_nan_is_unexpected_test() {
  let nan = <<0, 0, 0xC0, 0x7F>>
  let #(_, conn) =
    test_peer.session([
      expect_command([<<"SKEG.VGET">>, <<"docs">>, <<"7">>]),
      Send(<<"$4\r\n", nan:bits, "\r\n">>),
    ])
  assert vector.get(conn, "docs", 7) == Error(UnexpectedReply(BulkString(nan)))
  connection.close(conn)
}

pub fn delete_reply_other_than_zero_or_one_is_unexpected_test() {
  let #(_, conn) =
    test_peer.session([
      expect_command([<<"SKEG.VDEL">>, <<"docs">>, <<"7">>]),
      Send(<<":2\r\n">>),
    ])
  assert vector.delete(conn, "docs", 7) == Error(UnexpectedReply(Integer(2)))
  connection.close(conn)
}

pub fn malformed_search_replies_are_unexpected_test() {
  let query = vector.query([1.0], 2)
  let request = [
    <<"SKEG.VSEARCH">>,
    <<"docs">>,
    <<"2">>,
    <<"0">>,
    <<1.0:float-size(32)-little>>,
  ]
  let replies = [
    // An id without its score.
    <<"*3\r\n$1\r\n1\r\n,0.5\r\n$1\r\n2\r\n">>,
    // An id that is not a decimal number.
    <<"*2\r\n$2\r\nx1\r\n,0.5\r\n">>,
    // Ids not written in canonical decimal.
    <<"*2\r\n$2\r\n+1\r\n,0.5\r\n">>,
    <<"*2\r\n$3\r\n007\r\n,0.5\r\n">>,
    // An id beyond the unsigned 64-bit range.
    <<"*2\r\n$20\r\n18446744073709551616\r\n,0.5\r\n">>,
    // A score that is not a finite double.
    <<"*2\r\n$1\r\n1\r\n,nan\r\n">>,
    <<"*2\r\n$1\r\n1\r\n:1\r\n">>,
    <<"+OK\r\n">>,
  ]
  let steps =
    list.flat_map(replies, fn(reply) { [expect_command(request), Send(reply)] })
  let #(peer, conn) = test_peer.session(steps)
  list.each(replies, fn(_) {
    let assert Error(UnexpectedReply(_)) = vector.search(conn, "docs", query)
  })
  assert test_peer.outcome(peer) == Ok(Nil)
  connection.close(conn)
}

pub fn batch_reply_with_the_wrong_count_is_unexpected_test() {
  let items = [
    Item(id: 1, vector: [1.0], payload: None),
    Item(id: 2, vector: [2.0], payload: None),
  ]
  let #(_, conn) =
    test_peer.session([
      expect_command(vmset_request(items)),
      Send(<<"*1\r\n+OK\r\n">>),
    ])
  assert vector.set_many(conn, "docs", items)
    == Error(UnexpectedReply(Array([SimpleString("OK")])))
  connection.close(conn)
}

pub fn info_missing_a_required_field_is_unexpected_test() {
  let reply = <<"%1\r\n+dim\r\n:4\r\n">>
  let #(_, conn) =
    test_peer.session([
      expect_command([<<"SKEG.VINDEX.INFO">>, <<"docs">>]),
      Send(reply),
    ])
  let assert Error(UnexpectedReply(_)) = vector.info(conn, "docs")
  connection.close(conn)
}

pub fn list_lines_with_missing_or_malformed_fields_are_unexpected_test() {
  let complete = "name=docs dim=4 kind=tq2 backend=disk n_vectors=1"
  let bodies = [
    "name=docs dim=4\n",
    complete <> " resident=4\n",
    complete <> " resident=4/x\n",
    complete <> " resident=x/4\n",
    "name=docs dim=four kind=tq2 backend=disk n_vectors=1 resident=1/1\n",
  ]
  let steps =
    list.flat_map(bodies, fn(body) {
      [expect_command([<<"SKEG.VINDEX.LIST">>]), Send(bulk(body))]
    })
  let #(peer, conn) = test_peer.session(steps)
  list.each(bodies, fn(_) {
    let assert Error(UnexpectedReply(_)) = vector.list(conn)
  })
  assert test_peer.outcome(peer) == Ok(Nil)
  connection.close(conn)
}

// ── Server refusals ──────────────────────────────────────────────────

pub fn refused_create_keeps_the_server_reply_test() {
  let #(_, conn) =
    test_peer.session([
      Expect(<<
        "*9\r\n$18\r\nSKEG.VINDEX.CREATE\r\n$4\r\ndocs\r\n$1\r\n6\r\n",
        "$4\r\nKIND\r\n$3\r\ntq2\r\n$7\r\nBACKEND\r\n$4\r\ndisk\r\n",
        "$11\r\nPERSISTENCE\r\n$7\r\ndurable\r\n",
      >>),
      Send(<<"-ERR dim 6 is not a multiple of 4 for tq2\r\n">>),
    ])
  assert vector.create(conn, vector.index("docs", 6))
    == Error(ServerError(
      "ERR",
      "dim 6 is not a multiple of 4 for tq2",
      SimpleError("ERR dim 6 is not a multiple of 4 for tq2"),
    ))
  connection.close(conn)
}

pub fn batch_reports_each_item_test() {
  let items = [
    Item(id: 1, vector: [1.0, 0.0], payload: Some(<<"lang=it">>)),
    Item(id: 2, vector: [0.0], payload: None),
    Item(id: 3, vector: [0.5, 0.5], payload: None),
  ]
  let #(_, conn) =
    test_peer.session([
      expect_command(vmset_request(items)),
      Send(<<"*3\r\n+OK\r\n-ERR vector dim 1 != index dim 2\r\n+OK\r\n">>),
    ])
  assert vector.set_many(conn, "docs", items)
    == Ok([
      Ok(Nil),
      Error(ServerError(
        "ERR",
        "vector dim 1 != index dim 2",
        SimpleError("ERR vector dim 1 != index dim 2"),
      )),
      Ok(Nil),
    ])
  connection.close(conn)
}

pub fn batch_refused_as_a_whole_is_a_server_error_test() {
  let items = [Item(id: 1, vector: [1.0], payload: None)]
  let #(_, conn) =
    test_peer.session([
      expect_command(vmset_request(items)),
      Send(<<"-BACKPRESSURE ingress budget: full\r\n">>),
    ])
  let assert Error(ServerError("BACKPRESSURE", _, _)) =
    vector.set_many(conn, "docs", items)
  connection.close(conn)
}

// ── Requests on the wire ─────────────────────────────────────────────

pub fn create_sends_every_option_explicitly_test() {
  let spec =
    vector.index("scratch", 8)
    |> vector.kind(Binary)
    |> vector.in_memory
    |> vector.with_search_list(64)
    |> vector.if_not_exists
  let #(peer, conn) =
    test_peer.session([
      expect_command([
        <<"SKEG.VINDEX.CREATE">>,
        <<"scratch">>,
        <<"8">>,
        <<"KIND">>,
        <<"binary">>,
        <<"BACKEND">>,
        <<"flat">>,
        <<"PERSISTENCE">>,
        <<"ephemeral">>,
        <<"L">>,
        <<"64">>,
        <<"IFNOTEXISTS">>,
      ]),
      Send(<<"+OK\r\n">>),
    ])
  assert vector.create(conn, spec) == Ok(Nil)
  assert test_peer.outcome(peer) == Ok(Nil)
  connection.close(conn)
}

pub fn create_reply_other_than_ok_is_unexpected_test() {
  let #(_, conn) =
    test_peer.session([
      expect_command([
        <<"SKEG.VINDEX.CREATE">>,
        <<"docs">>,
        <<"4">>,
        <<"KIND">>,
        <<"tq2">>,
        <<"BACKEND">>,
        <<"disk">>,
        <<"PERSISTENCE">>,
        <<"durable">>,
      ]),
      Send(<<":1\r\n">>),
    ])
  assert vector.create(conn, vector.index("docs", 4))
    == Error(UnexpectedReply(Integer(1)))
  connection.close(conn)
}

pub fn set_encodes_float32_little_endian_test() {
  let #(peer, conn) =
    test_peer.session([
      Expect(<<
        "*4\r\n$9\r\nSKEG.VSET\r\n$4\r\ndocs\r\n$20\r\n18446744073709551615\r\n",
        "$8\r\n", 0, 0, 0x80, 0x3F, 0, 0, 0, 0x80, "\r\n",
      >>),
      Send(<<"+OK\r\n">>),
      expect_command([
        <<"SKEG.VSET">>,
        <<"docs">>,
        <<"0">>,
        <<0.25:float-size(32)-little>>,
        <<"PAYLOAD">>,
        <<"lang=it">>,
      ]),
      Send(<<"+OK\r\n">>),
    ])
  assert vector.set(conn, "docs", 18_446_744_073_709_551_615, [1.0, -0.0])
    == Ok(Nil)
  assert vector.set_with_payload(conn, "docs", 0, [0.25], <<"lang=it">>)
    == Ok(Nil)
  assert test_peer.outcome(peer) == Ok(Nil)
  connection.close(conn)
}

pub fn get_returns_the_stored_components_test() {
  let stored = <<1.5:float-size(32)-little, -0.0:float-size(32)-little>>
  let #(_, conn) =
    test_peer.session([
      expect_command([<<"SKEG.VGET">>, <<"docs">>, <<"7">>]),
      Send(<<"$8\r\n", stored:bits, "\r\n">>),
      expect_command([<<"SKEG.VGET">>, <<"docs">>, <<"8">>]),
      Send(<<"_\r\n">>),
    ])
  let assert Ok(Some([first, second])) = vector.get(conn, "docs", 7)
  assert first == 1.5
  assert <<second:float>> == <<-0.0:float>>
  assert vector.get(conn, "docs", 8) == Ok(None)
  connection.close(conn)
}

pub fn delete_reports_whether_a_row_was_removed_test() {
  let #(_, conn) =
    test_peer.session([
      expect_command([<<"SKEG.VDEL">>, <<"docs">>, <<"7">>]),
      Send(<<":1\r\n">>),
      expect_command([<<"SKEG.VDEL">>, <<"docs">>, <<"7">>]),
      Send(<<":0\r\n">>),
    ])
  assert vector.delete(conn, "docs", 7) == Ok(True)
  assert vector.delete(conn, "docs", 7) == Ok(False)
  connection.close(conn)
}

pub fn drop_expects_ok_test() {
  let #(_, conn) =
    test_peer.session([
      expect_command([<<"SKEG.VINDEX.DROP">>, <<"docs">>]),
      Send(<<"+OK\r\n">>),
    ])
  assert vector.drop(conn, "docs") == Ok(Nil)
  connection.close(conn)
}

pub fn search_returns_hits_in_server_order_test() {
  let query_bytes = <<0.5:float-size(32)-little, 0.5:float-size(32)-little>>
  let #(peer, conn) =
    test_peer.session([
      expect_command([
        <<"SKEG.VSEARCH">>,
        <<"docs">>,
        <<"3">>,
        <<"0">>,
        query_bytes,
      ]),
      Send(<<
        "*4\r\n$2\r\n42\r\n,0.875\r\n$20\r\n18446744073709551615\r\n,-0.25\r\n",
      >>),
    ])
  assert vector.search(conn, "docs", vector.query([0.5, 0.5], 3))
    == Ok([
      Hit(id: 42, score: 0.875, payload: None),
      Hit(id: 18_446_744_073_709_551_615, score: -0.25, payload: None),
    ])
  assert test_peer.outcome(peer) == Ok(Nil)
  connection.close(conn)
}

pub fn search_with_payload_and_filter_test() {
  let query =
    vector.query([1.0], 5)
    |> vector.search_list(200)
    |> vector.with_payload
    |> vector.filter("lang = it AND year >= 2020")
  let #(peer, conn) =
    test_peer.session([
      expect_command([
        <<"SKEG.VSEARCH">>,
        <<"docs">>,
        <<"5">>,
        <<"200">>,
        <<1.0:float-size(32)-little>>,
        <<"WITHPAYLOAD">>,
        <<"FILTER">>,
        <<"lang = it AND year >= 2020">>,
      ]),
      Send(<<
        "*9\r\n",
        "$1\r\n1\r\n,0.5\r\n$7\r\nlang=it\r\n",
        "$1\r\n2\r\n,0.25\r\n_\r\n",
        "$1\r\n3\r\n,0\r\n$0\r\n\r\n",
      >>),
    ])
  assert vector.search(conn, "docs", query)
    == Ok([
      Hit(id: 1, score: 0.5, payload: Some(<<"lang=it">>)),
      Hit(id: 2, score: 0.25, payload: None),
      Hit(id: 3, score: 0.0, payload: Some(<<>>)),
    ])
  assert test_peer.outcome(peer) == Ok(Nil)
  connection.close(conn)
}

pub fn info_reads_the_documented_fields_test() {
  let reply = <<
    "%13\r\n",
    "+dim\r\n:768\r\n",
    "+kind\r\n+tq2\r\n",
    "+backend\r\n+disk\r\n",
    "+persistence\r\n+durable\r\n",
    "+r\r\n:64\r\n",
    "+l\r\n:100\r\n",
    "+count\r\n:12000\r\n",
    "+bytes_disk\r\n_\r\n",
    "+bytes_ram\r\n:4096\r\n",
    "+created_at\r\n:1767225600000\r\n",
    "+incarnation\r\n$32\r\n0000000000000000000000000000002a\r\n",
    "+dirty\r\n#f\r\n",
    "+future_field\r\n:1\r\n",
  >>
  let #(_, conn) =
    test_peer.session([
      expect_command([<<"SKEG.VINDEX.INFO">>, <<"docs">>]),
      Send(reply),
    ])
  let assert Ok(info) = vector.info(conn, "docs")
  assert info.dim == 768
  assert info.kind == Tq2
  assert info.backend == Disk
  assert info.persistence == Durable
  assert info.degree == 64
  assert info.search_list == 100
  assert info.count == 12_000
  assert info.bytes_disk == None
  assert info.bytes_ram == 4096
  assert info.created_at == Some(1_767_225_600_000)
  assert info.incarnation == Some("0000000000000000000000000000002a")
  assert info.dirty == False
  let assert IndexInfo(raw: resp_codec.Map(pairs), ..) = info
  assert list.length(pairs) == 13
  connection.close(conn)
}

pub fn list_parses_one_summary_per_line_test() {
  let body =
    "name=docs dim=768 kind=tq2 backend=disk n_vectors=12000 delta=0 runs=1 run_rows=10 tombs=0 base=11990 resident=4/4\n"
    <> "name=tmp.v2 dim=8 kind=tq9 backend=flat n_vectors=0 delta=0 runs=0 run_rows=0 tombs=0 base=0 resident=1/2\n"
  let #(_, conn) =
    test_peer.session([
      expect_command([<<"SKEG.VINDEX.LIST">>]),
      Send(bulk(body)),
      expect_command([<<"SKEG.VINDEX.LIST">>]),
      Send(bulk("")),
    ])
  assert vector.list(conn)
    == Ok([
      IndexSummary(
        name: "docs",
        dim: 768,
        kind: Tq2,
        backend: Disk,
        vectors: 12_000,
        shards_resident: 4,
        shards_total: 4,
      ),
      IndexSummary(
        name: "tmp.v2",
        dim: 8,
        kind: UnknownKind("tq9"),
        backend: Flat,
        vectors: 0,
        shards_resident: 1,
        shards_total: 2,
      ),
    ])
  assert vector.list(conn) == Ok([])
  connection.close(conn)
}

pub fn kinds_round_trip_through_their_wire_names_test() {
  [F32, vector.Int8, Binary, vector.Tq1, Tq2, Tq4]
  |> list.each(fn(kind) {
    assert vector.kind_from_string(vector.kind_to_string(kind)) == kind
  })
  assert vector.kind_from_string("tq8") == UnknownKind("tq8")
  assert vector.kind_to_string(UnknownKind("tq8")) == "tq8"
}

pub fn backends_and_persistence_parse_their_wire_names_test() {
  assert vector.backend_from_string("flat") == Flat
  assert vector.backend_from_string("disk") == Disk
  assert vector.backend_from_string("hnsw") == vector.UnknownBackend("hnsw")
  assert vector.persistence_from_string("ephemeral") == Ephemeral
  assert vector.persistence_from_string("durable") == Durable
  assert vector.persistence_from_string("tiered")
    == vector.UnknownPersistence("tiered")
}

pub fn unsent_requests_prove_nothing_was_applied_test() {
  assert error.nothing_applied(InvalidArgument("id"))
  assert error.nothing_applied(NotSent(error.DeadlineExceeded))
}

// ── Helpers ──────────────────────────────────────────────────────────

fn vmset_request(items: List(vector.Item)) -> List(BitArray) {
  let triples =
    list.flat_map(items, fn(item) {
      let Item(id:, vector: components, payload:) = item
      [
        <<int.to_string(id):utf8>>,
        bit_array.concat(
          list.map(components, fn(x) { <<x:float-size(32)-little>> }),
        ),
        option.unwrap(payload, <<>>),
      ]
    })
  [<<"SKEG.VMSET">>, <<"docs">>, ..triples]
}

fn bulk(text: String) -> BitArray {
  let bytes = bit_array.from_string(text)
  <<
    "$",
    int.to_string(bit_array.byte_size(bytes)):utf8,
    "\r\n",
    bytes:bits,
    "\r\n",
  >>
}
