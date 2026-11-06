//// What the connected server is and can do.

import gleam/list
import gleam/result
import gleam/string
import skeg_client/connection.{type Connection}
import skeg_client/error.{type Error, UnexpectedReply}
import skeg_client/internal/reply
import skeg_client/resp_codec.{type Value, SimpleString}
import skeg_client/vector.{type Kind}

/// Limits the server advertises. They can change between releases: read
/// them from the server rather than hard-coding them.
pub type Limits {
  Limits(
    /// Widest vector an index accepts.
    max_dim: Int,
    /// Largest `k` a search honours; a larger `k` is reduced to this.
    max_k: Int,
    /// Largest search list for `create` (refused above) and for a search
    /// (reduced to this above).
    max_l: Int,
  )
}

pub type Capabilities {
  Capabilities(
    version: String,
    /// Index kinds the server accepts, in the server's order.
    kinds: List(Kind),
    /// The kind used by a create that names none.
    default_kind: Kind,
    /// Optional features this build supports, such as `vsearch.filter`.
    features: List(String),
    limits: Limits,
    /// True for a server that refuses every write.
    read_only: Bool,
    /// The server can authenticate tenants.
    auth_supported: Bool,
    /// The server refuses unauthenticated connections.
    auth_required: Bool,
    /// The reply as received, including fields this client does not read.
    raw: Value,
  )
}

/// The tenant this connection acts as.
pub type Identity {
  Identity(tenant: String, mode: String)
}

/// Checks that the server answers.
pub fn ping(connection: Connection) -> Result(Nil, Error) {
  case connection.command(connection, [<<"PING">>]) {
    Ok(SimpleString("PONG")) -> Ok(Nil)
    Ok(other) -> Error(UnexpectedReply(other))
    Error(error) -> Error(error)
  }
}

pub fn capabilities(connection: Connection) -> Result(Capabilities, Error) {
  use value <- reply.decode_with(
    connection.command(connection, [<<"SKEG.CAPABILITIES">>]),
  )
  use pairs <- result.try(reply.map(value))
  use version <- result.try(reply.text_field(pairs, "version"))
  use kinds <- result.try(
    reply.field(pairs, "kinds") |> result.try(reply.texts),
  )
  use default_kind <- result.try(reply.text_field(pairs, "create_default_kind"))
  use features <- result.try(
    reply.field(pairs, "features") |> result.try(reply.texts),
  )
  use limits <- result.try(
    reply.field(pairs, "limits") |> result.try(reply.map),
  )
  use max_dim <- result.try(reply.int_field(limits, "max_dim"))
  use max_k <- result.try(reply.int_field(limits, "max_k"))
  use max_l <- result.try(reply.int_field(limits, "max_l"))
  use access_mode <- result.try(reply.text_field(pairs, "access_mode"))
  use auth <- result.try(reply.field(pairs, "auth") |> result.try(reply.map))
  use auth_supported <- result.try(reply.bool_field(auth, "supported"))
  use auth_required <- result.try(reply.bool_field(auth, "required"))
  Ok(Capabilities(
    version:,
    kinds: list.map(kinds, vector.kind_from_string),
    default_kind: vector.kind_from_string(default_kind),
    features:,
    limits: Limits(max_dim:, max_k:, max_l:),
    read_only: access_mode == "read-only",
    auth_supported:,
    auth_required:,
    raw: value,
  ))
}

/// Whether `capabilities` lists `feature`.
pub fn has_feature(capabilities: Capabilities, feature: String) -> Bool {
  list.contains(capabilities.features, feature)
}

pub fn whoami(connection: Connection) -> Result(Identity, Error) {
  use value <- reply.decode_with(
    connection.command(connection, [<<"SKEG.WHOAMI">>]),
  )
  use text <- result.try(reply.text(value))
  case string.split(text, " ") {
    ["tenant=" <> tenant, "mode=" <> mode] -> Ok(Identity(tenant:, mode:))
    _ -> Error(Nil)
  }
}
