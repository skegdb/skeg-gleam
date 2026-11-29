//// Vector index commands.
////
//// ```gleam
//// let assert Ok(Nil) = vector.create(conn, vector.index("docs", 768))
//// let assert Ok(Nil) =
////   vector.set_with_payload(conn, "docs", 1, embedding, <<"lang=it">>)
//// let assert Ok(hits) =
////   vector.search(
////     conn,
////     "docs",
////     vector.query(question, 10) |> vector.filter("lang = it"),
////   )
//// ```
////
//// Vectors are lists of floats sent as little-endian float32, so every
//// component must fit in a float32. Ids are unsigned 64-bit integers.
//// Arguments outside those ranges are rejected with `InvalidArgument`
//// before anything is sent.

import gleam/bit_array
import gleam/float
import gleam/int
import gleam/list
import gleam/option.{type Option, None, Some}
import gleam/result
import gleam/string
import skeg_client/connection.{type Connection}
import skeg_client/error.{type Error, InvalidArgument}
import skeg_client/internal/reply
import skeg_client/resp_codec.{
  type Value, Array, BulkString, Double, Finite, Integer, Null,
}

/// Most items `set_many` sends in one request. The server refuses a larger
/// batch as a whole.
pub const max_batch_items = 4096

/// Largest payload stored with one vector.
pub const max_payload_bytes = 1_048_576

const max_float32 = 3.4028234663852886e38

/// How an index stores its vectors. `UnknownKind` holds a name this client
/// does not know, as reported by a newer server.
pub type Kind {
  F32
  Int8
  Binary
  Tq1
  Tq2
  Tq4
  UnknownKind(String)
}

pub type Backend {
  /// Exhaustive in-memory search.
  Flat
  /// Graph index stored on disk.
  Disk
  UnknownBackend(String)
}

pub type Persistence {
  /// Removed when the server restarts.
  Ephemeral
  /// Survives restarts.
  Durable
  UnknownPersistence(String)
}

/// The settings of an index to create. Build it with `index`.
pub opaque type IndexSpec {
  IndexSpec(
    name: String,
    dim: Int,
    kind: Kind,
    in_memory: Bool,
    search_list: Option(Int),
    if_not_exists: Bool,
  )
}

pub type IndexInfo {
  IndexInfo(
    dim: Int,
    kind: Kind,
    backend: Backend,
    persistence: Persistence,
    /// Default search list length of a disk index.
    search_list: Int,
    /// Graph degree of a disk index.
    degree: Int,
    /// Live vectors.
    count: Int,
    /// Bytes on disk, when the server can measure them.
    bytes_disk: Option(Int),
    bytes_ram: Int,
    /// Creation time in Unix milliseconds, when recorded.
    created_at: Option(Int),
    /// Identifies this creation of the index: it changes when the index is
    /// dropped and created again under the same name.
    incarnation: Option(String),
    /// Whether recent writes are not yet folded into the base index.
    dirty: Bool,
    /// The reply as received, including fields this client does not read.
    raw: Value,
  )
}

pub type IndexSummary {
  IndexSummary(
    name: String,
    dim: Int,
    kind: Kind,
    backend: Backend,
    vectors: Int,
    /// Counts cover only the resident shards. When fewer than
    /// `shards_total` are resident, they are a partial reading.
    shards_resident: Int,
    shards_total: Int,
  )
}

/// One row for `set_many`. `payload: None` stores no payload.
pub type Item {
  Item(id: Int, vector: List(Float), payload: Option(BitArray))
}

/// A search result. `payload` is `None` unless the query asked for
/// payloads and the row has one.
pub type Hit {
  Hit(id: Int, score: Float, payload: Option(BitArray))
}

/// A search request. Build it with `query`.
pub opaque type Query {
  Query(
    vector: List(Float),
    k: Int,
    search_list: Int,
    with_payload: Bool,
    filter: Option(String),
  )
}

// ── Index lifecycle ──────────────────────────────────────────────────

/// A durable disk index of `dim` dimensions, kind `Tq2`.
pub fn index(name: String, dim: Int) -> IndexSpec {
  IndexSpec(
    name:,
    dim:,
    kind: Tq2,
    in_memory: False,
    search_list: None,
    if_not_exists: False,
  )
}

pub fn kind(spec: IndexSpec, kind: Kind) -> IndexSpec {
  IndexSpec(..spec, kind:)
}

/// Makes the index a flat in-memory index, removed when the server restarts.
pub fn in_memory(spec: IndexSpec) -> IndexSpec {
  IndexSpec(..spec, in_memory: True)
}

/// Sets the default search list length of a disk index.
pub fn with_search_list(spec: IndexSpec, length: Int) -> IndexSpec {
  IndexSpec(..spec, search_list: Some(length))
}

/// Succeeds without changes when an index with the same settings exists.
/// An existing index with other settings is still an error.
pub fn if_not_exists(spec: IndexSpec) -> IndexSpec {
  IndexSpec(..spec, if_not_exists: True)
}

/// Creates an index. Every setting is sent explicitly, so the result does
/// not depend on server defaults.
pub fn create(connection: Connection, spec: IndexSpec) -> Result(Nil, Error) {
  let #(backend, persistence) = case spec.in_memory {
    True -> #(<<"flat">>, <<"ephemeral">>)
    False -> #(<<"disk">>, <<"durable">>)
  }
  let search_list = case spec.search_list {
    Some(length) -> [<<"L">>, decimal(length)]
    None -> []
  }
  let if_not_exists = case spec.if_not_exists {
    True -> [<<"IFNOTEXISTS">>]
    False -> []
  }
  connection.command(
    connection,
    list.flatten([
      [
        <<"SKEG.VINDEX.CREATE">>,
        <<spec.name:utf8>>,
        decimal(spec.dim),
        <<"KIND">>,
        <<kind_to_string(spec.kind):utf8>>,
        <<"BACKEND">>,
        backend,
        <<"PERSISTENCE">>,
        persistence,
      ],
      search_list,
      if_not_exists,
    ]),
  )
  |> reply.ok
}

/// Removes the index and every vector in it.
pub fn drop(connection: Connection, name: String) -> Result(Nil, Error) {
  connection.command(connection, [<<"SKEG.VINDEX.DROP">>, <<name:utf8>>])
  |> reply.ok
}

pub fn info(connection: Connection, name: String) -> Result(IndexInfo, Error) {
  use value <- reply.decode_with(
    connection.command(connection, [<<"SKEG.VINDEX.INFO">>, <<name:utf8>>]),
  )
  use pairs <- result.try(reply.map(value))
  use dim <- result.try(reply.int_field(pairs, "dim"))
  use kind <- result.try(reply.text_field(pairs, "kind"))
  use backend <- result.try(reply.text_field(pairs, "backend"))
  use persistence <- result.try(reply.text_field(pairs, "persistence"))
  use search_list <- result.try(reply.int_field(pairs, "l"))
  use degree <- result.try(reply.int_field(pairs, "r"))
  use count <- result.try(reply.int_field(pairs, "count"))
  use bytes_disk <- result.try(reply.optional_int_field(pairs, "bytes_disk"))
  use bytes_ram <- result.try(reply.int_field(pairs, "bytes_ram"))
  use created_at <- result.try(reply.optional_int_field(pairs, "created_at"))
  use incarnation <- result.try(case reply.field(pairs, "incarnation") {
    Ok(Null) -> Ok(None)
    Ok(other) -> reply.text(other) |> result.map(Some)
    Error(Nil) -> Error(Nil)
  })
  use dirty <- result.try(reply.bool_field(pairs, "dirty"))
  Ok(IndexInfo(
    dim:,
    kind: kind_from_string(kind),
    backend: backend_from_string(backend),
    persistence: persistence_from_string(persistence),
    search_list:,
    degree:,
    count:,
    bytes_disk:,
    bytes_ram:,
    created_at:,
    incarnation:,
    dirty:,
    raw: value,
  ))
}

/// The indexes visible to this connection's tenant.
pub fn list(connection: Connection) -> Result(List(IndexSummary), Error) {
  use value <- reply.decode_with(
    connection.command(connection, [<<"SKEG.VINDEX.LIST">>]),
  )
  use text <- result.try(reply.text(value))
  text
  |> string.split("\n")
  |> list.filter(fn(line) { line != "" })
  |> list.try_map(parse_summary)
}

fn parse_summary(line: String) -> Result(IndexSummary, Nil) {
  let fields =
    line
    |> string.split(" ")
    |> list.filter_map(string.split_once(_, "="))
  let lookup = fn(key) { list.key_find(fields, key) }
  let number = fn(key) { lookup(key) |> result.try(int.parse) }
  use name <- result.try(lookup("name"))
  use dim <- result.try(number("dim"))
  use kind <- result.try(lookup("kind"))
  use backend <- result.try(lookup("backend"))
  use vectors <- result.try(number("n_vectors"))
  use resident <- result.try(lookup("resident"))
  use #(resident, total) <- result.try(string.split_once(resident, "/"))
  use shards_resident <- result.try(int.parse(resident))
  use shards_total <- result.try(int.parse(total))
  Ok(IndexSummary(
    name:,
    dim:,
    kind: kind_from_string(kind),
    backend: backend_from_string(backend),
    vectors:,
    shards_resident:,
    shards_total:,
  ))
}

// ── Rows ─────────────────────────────────────────────────────────────

/// Stores `vector` under `id`, replacing the row and dropping any payload
/// it had.
pub fn set(
  connection: Connection,
  name: String,
  id: Int,
  vector: List(Float),
) -> Result(Nil, Error) {
  use id <- with_id(id)
  use vector <- with_vector(vector)
  connection.command(connection, [<<"SKEG.VSET">>, <<name:utf8>>, id, vector])
  |> reply.ok
}

/// Stores `vector` and `payload` under `id`, replacing the row. A payload
/// of `key=value` fields can be used in search filters.
pub fn set_with_payload(
  connection: Connection,
  name: String,
  id: Int,
  vector: List(Float),
  payload: BitArray,
) -> Result(Nil, Error) {
  use id <- with_id(id)
  use vector <- with_vector(vector)
  use <- guard(
    bit_array.byte_size(payload) > max_payload_bytes,
    "payload exceeds " <> int.to_string(max_payload_bytes) <> " bytes",
  )
  connection.command(connection, [
    <<"SKEG.VSET">>,
    <<name:utf8>>,
    id,
    vector,
    <<"PAYLOAD">>,
    payload,
  ])
  |> reply.ok
}

/// Stores many rows in one request. The result has one entry per item, in
/// order: `Ok(Nil)` for a stored row, `Error(ServerError(..))` for a row
/// the server refused. A refusal of the whole request is the outer `Error`;
/// it does not prove that no row was stored.
///
/// Items must respect `max_batch_items` and `max_payload_bytes`; the server
/// also refuses a batch whose vectors exceed 64 MiB in total. An empty payload cannot be sent in a batch, because
/// the server stores it as no payload: use `Item(.., payload: None)`, or
/// `set_with_payload` for an empty payload.
pub fn set_many(
  connection: Connection,
  name: String,
  items: List(Item),
) -> Result(List(Result(Nil, Error)), Error) {
  let count = list.length(items)
  use <- guard(count == 0, "a batch needs at least one item")
  use <- guard(
    count > max_batch_items,
    "a batch holds at most " <> int.to_string(max_batch_items) <> " items",
  )
  use triples <- result.try(list.try_map(items, encode_item))
  let arguments =
    list.flat_map(triples, fn(triple) { [triple.0, triple.1, triple.2] })
  use value <- reply.decode_with(
    connection.command(connection, [
      <<"SKEG.VMSET">>,
      <<name:utf8>>,
      ..arguments
    ]),
  )
  case value {
    Array(results) ->
      case list.length(results) == count {
        True -> list.try_map(results, item_result)
        False -> Error(Nil)
      }
    _ -> Error(Nil)
  }
}

fn encode_item(item: Item) -> Result(#(BitArray, BitArray, BitArray), Error) {
  use id <- with_id(item.id)
  use vector <- with_vector(item.vector)
  case item.payload {
    None -> Ok(#(id, vector, <<>>))
    Some(<<>>) ->
      Error(InvalidArgument(
        "an empty payload cannot be sent in a batch; use payload: None",
      ))
    Some(payload) ->
      case bit_array.byte_size(payload) > max_payload_bytes {
        True ->
          Error(InvalidArgument(
            "payload exceeds " <> int.to_string(max_payload_bytes) <> " bytes",
          ))
        False -> Ok(#(id, vector, payload))
      }
  }
}

fn item_result(value: Value) -> Result(Result(Nil, Error), Nil) {
  case value, error.from_reply(value) {
    resp_codec.SimpleString("OK"), _ -> Ok(Ok(Nil))
    _, Ok(refusal) -> Ok(Error(refusal))
    _, Error(Nil) -> Error(Nil)
  }
}

/// The stored vector, or `None` when the row does not exist.
pub fn get(
  connection: Connection,
  name: String,
  id: Int,
) -> Result(Option(List(Float)), Error) {
  use id <- with_id(id)
  use value <- reply.decode_with(
    connection.command(connection, [<<"SKEG.VGET">>, <<name:utf8>>, id]),
  )
  case value {
    Null -> Ok(None)
    BulkString(bytes) -> decode_vector(bytes, []) |> result.map(Some)
    _ -> Error(Nil)
  }
}

/// Deletes the row and reports whether a live row was removed.
pub fn delete(
  connection: Connection,
  name: String,
  id: Int,
) -> Result(Bool, Error) {
  use id <- with_id(id)
  case connection.command(connection, [<<"SKEG.VDEL">>, <<name:utf8>>, id]) {
    Ok(Integer(1)) -> Ok(True)
    Ok(Integer(0)) -> Ok(False)
    Ok(other) -> Error(error.UnexpectedReply(other))
    Error(error) -> Error(error)
  }
}

// ── Search ───────────────────────────────────────────────────────────

/// The `k` nearest rows to `vector`, with the index's default search list.
pub fn query(vector: List(Float), k: Int) -> Query {
  Query(vector:, k:, search_list: 0, with_payload: False, filter: None)
}

/// Search list length for this query: larger is slower and more accurate.
/// `0` uses the index default; the server reduces values above its
/// `max_l` limit.
pub fn search_list(query: Query, length: Int) -> Query {
  Query(..query, search_list: length)
}

/// Returns each hit's payload.
pub fn with_payload(query: Query) -> Query {
  Query(..query, with_payload: True)
}

/// Keeps only rows whose payload matches `expression`, such as
/// `lang = it AND year >= 2020`.
pub fn filter(query: Query, expression: String) -> Query {
  Query(..query, filter: Some(expression))
}

/// Runs `query` against the index. Hits come in the server's order, best
/// first. The server reduces `k` above its `max_k` limit.
pub fn search(
  connection: Connection,
  name: String,
  query: Query,
) -> Result(List(Hit), Error) {
  use <- guard(query.k < 1, "k must be at least 1")
  use <- guard(query.search_list < 0, "the search list cannot be negative")
  use vector <- with_vector(query.vector)
  let payload = case query.with_payload {
    True -> [<<"WITHPAYLOAD">>]
    False -> []
  }
  let filter = case query.filter {
    Some(expression) -> [<<"FILTER">>, <<expression:utf8>>]
    None -> []
  }
  use value <- reply.decode_with(connection.command(
    connection,
    list.flatten([
      [
        <<"SKEG.VSEARCH">>,
        <<name:utf8>>,
        decimal(query.k),
        decimal(query.search_list),
        vector,
      ],
      payload,
      filter,
    ]),
  ))
  case value {
    Array(items) -> hits(items, query.with_payload, [])
    _ -> Error(Nil)
  }
}

fn hits(
  items: List(Value),
  with_payload: Bool,
  acc: List(Hit),
) -> Result(List(Hit), Nil) {
  case items, with_payload {
    [], _ -> Ok(list.reverse(acc))
    [id, score, payload, ..rest], True -> {
      use hit <- result.try(hit(id, score))
      use payload <- result.try(reply.optional_bulk(payload))
      hits(rest, with_payload, [Hit(..hit, payload:), ..acc])
    }
    [id, score, ..rest], False -> {
      use hit <- result.try(hit(id, score))
      hits(rest, with_payload, [hit, ..acc])
    }
    _, _ -> Error(Nil)
  }
}

fn hit(id: Value, score: Value) -> Result(Hit, Nil) {
  use id <- result.try(reply.text(id) |> result.try(reply.u64))
  case score {
    Double(Finite(score)) -> Ok(Hit(id:, score:, payload: None))
    _ -> Error(Nil)
  }
}

// ── Wire names ───────────────────────────────────────────────────────

pub fn kind_to_string(kind: Kind) -> String {
  case kind {
    F32 -> "f32"
    Int8 -> "int8"
    Binary -> "binary"
    Tq1 -> "tq1"
    Tq2 -> "tq2"
    Tq4 -> "tq4"
    UnknownKind(name) -> name
  }
}

pub fn kind_from_string(name: String) -> Kind {
  case name {
    "f32" -> F32
    "int8" -> Int8
    "binary" -> Binary
    "tq1" -> Tq1
    "tq2" -> Tq2
    "tq4" -> Tq4
    _ -> UnknownKind(name)
  }
}

pub fn backend_from_string(name: String) -> Backend {
  case name {
    "flat" -> Flat
    "disk" -> Disk
    _ -> UnknownBackend(name)
  }
}

pub fn persistence_from_string(name: String) -> Persistence {
  case name {
    "ephemeral" -> Ephemeral
    "durable" -> Durable
    _ -> UnknownPersistence(name)
  }
}

// ── Encoding ─────────────────────────────────────────────────────────

fn decimal(n: Int) -> BitArray {
  <<int.to_string(n):utf8>>
}

fn with_id(
  id: Int,
  next: fn(BitArray) -> Result(a, Error),
) -> Result(a, Error) {
  case id >= 0 && id <= reply.max_u64 {
    True -> next(decimal(id))
    False ->
      Error(InvalidArgument(
        "id " <> int.to_string(id) <> " is outside the unsigned 64-bit range",
      ))
  }
}

fn with_vector(
  vector: List(Float),
  next: fn(BitArray) -> Result(a, Error),
) -> Result(a, Error) {
  case vector {
    [] -> Error(InvalidArgument("a vector needs at least one component"))
    _ ->
      case list.find(vector, fn(x) { float.absolute_value(x) >. max_float32 }) {
        Ok(x) ->
          Error(InvalidArgument(
            "component " <> float.to_string(x) <> " does not fit in a float32",
          ))
        Error(Nil) ->
          next(
            bit_array.concat(
              list.map(vector, fn(x) { <<x:float-size(32)-little>> }),
            ),
          )
      }
  }
}

fn decode_vector(
  bytes: BitArray,
  acc: List(Float),
) -> Result(List(Float), Nil) {
  case bytes {
    <<>> -> Ok(list.reverse(acc))
    <<x:float-size(32)-little, rest:bytes>> -> decode_vector(rest, [x, ..acc])
    // A length that is not a multiple of four, or a NaN or infinite
    // component, which Erlang floats cannot hold.
    _ -> Error(Nil)
  }
}

fn guard(
  invalid: Bool,
  reason: String,
  next: fn() -> Result(a, Error),
) -> Result(a, Error) {
  case invalid {
    True -> Error(InvalidArgument(reason))
    False -> next()
  }
}
