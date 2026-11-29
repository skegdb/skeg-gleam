import gleam/bit_array
import gleam/string
import skeg_client/connection
import skeg_client/error.{UnexpectedReply}
import skeg_client/resp_codec.{BulkString, SimpleString}
import skeg_client/server.{Capabilities, Identity, Limits}
import skeg_client/test_peer.{Send, expect_command}
import skeg_client/vector.{Tq2, UnknownKind}

const capabilities_reply = <<
  "%12\r\n",
  "$6\r\nserver\r\n$4\r\nskeg\r\n",
  "$7\r\nversion\r\n$5\r\n0.8.0\r\n",
  "$4\r\nwire\r\n$4\r\nresp\r\n",
  "$13\r\nresp_versions\r\n*2\r\n:2\r\n:3\r\n",
  "$5\r\nkinds\r\n*2\r\n$3\r\ntq2\r\n$3\r\ntq7\r\n",
  "$19\r\ncreate_default_kind\r\n$3\r\ntq2\r\n",
  "$8\r\nbackends\r\n*2\r\n$4\r\nflat\r\n$4\r\ndisk\r\n",
  "$11\r\npersistence\r\n*2\r\n$9\r\nephemeral\r\n$7\r\ndurable\r\n",
  "$8\r\nfeatures\r\n*2\r\n$11\r\nvindex.info\r\n$14\r\nvsearch.filter\r\n",
  "$6\r\nlimits\r\n%3\r\n$7\r\nmax_dim\r\n:4096\r\n$5\r\nmax_k\r\n:1000\r\n$5\r\nmax_l\r\n:8192\r\n",
  "$11\r\naccess_mode\r\n$10\r\nread-write\r\n",
  "$4\r\nauth\r\n%2\r\n$9\r\nsupported\r\n#t\r\n$8\r\nrequired\r\n#f\r\n",
>>

pub fn capabilities_are_typed_test() {
  let #(_, conn) =
    test_peer.session([
      expect_command([<<"SKEG.CAPABILITIES">>]),
      Send(capabilities_reply),
    ])
  let assert Ok(caps) = server.capabilities(conn)
  assert caps.version == "0.8.0"
  assert caps.kinds == [Tq2, UnknownKind("tq7")]
  assert caps.default_kind == Tq2
  assert caps.features == ["vindex.info", "vsearch.filter"]
  assert caps.limits == Limits(max_dim: 4096, max_k: 1000, max_l: 8192)
  assert caps.read_only == False
  assert caps.auth_supported == True
  assert caps.auth_required == False
  assert server.has_feature(caps, "vsearch.filter")
  assert !server.has_feature(caps, "vsearch.explain")
  connection.close(conn)
}

pub fn capabilities_without_limits_are_unexpected_test() {
  let #(_, conn) =
    test_peer.session([
      expect_command([<<"SKEG.CAPABILITIES">>]),
      Send(<<"%1\r\n$6\r\nserver\r\n$4\r\nskeg\r\n">>),
    ])
  let assert Error(UnexpectedReply(_)) = server.capabilities(conn)
  connection.close(conn)
}

pub fn capabilities_missing_one_limit_are_unexpected_test() {
  let reply =
    replace(
      capabilities_reply,
      <<
        "%3\r\n$7\r\nmax_dim\r\n:4096\r\n$5\r\nmax_k\r\n:1000\r\n$5\r\nmax_l\r\n:8192\r\n",
      >>,
      <<"%2\r\n$7\r\nmax_dim\r\n:4096\r\n$5\r\nmax_k\r\n:1000\r\n">>,
    )
  let #(_, conn) =
    test_peer.session([
      expect_command([<<"SKEG.CAPABILITIES">>]),
      Send(reply),
    ])
  let assert Error(UnexpectedReply(_)) = server.capabilities(conn)
  connection.close(conn)
}

pub fn read_only_server_is_reported_test() {
  let reply =
    replace(capabilities_reply, <<"$10\r\nread-write">>, <<"$9\r\nread-only">>)
  let #(_, conn) =
    test_peer.session([
      expect_command([<<"SKEG.CAPABILITIES">>]),
      Send(reply),
    ])
  let assert Ok(Capabilities(read_only: True, ..)) = server.capabilities(conn)
  connection.close(conn)
}

pub fn whoami_reports_tenant_and_mode_test() {
  let #(_, conn) =
    test_peer.session([
      expect_command([<<"SKEG.WHOAMI">>]),
      Send(<<
        "$57\r\ntenant=0000000000000000000000000000002a mode=tenant-aware\r\n",
      >>),
      expect_command([<<"SKEG.WHOAMI">>]),
      Send(<<"$5\r\nhello\r\n">>),
    ])
  assert server.whoami(conn)
    == Ok(Identity(
      tenant: "0000000000000000000000000000002a",
      mode: "tenant-aware",
    ))
  assert server.whoami(conn) == Error(UnexpectedReply(BulkString(<<"hello">>)))
  connection.close(conn)
}

pub fn ping_expects_pong_test() {
  let #(_, conn) =
    test_peer.session([
      expect_command([<<"PING">>]),
      Send(<<"+PONG\r\n">>),
      expect_command([<<"PING">>]),
      Send(<<"+OK\r\n">>),
    ])
  assert server.ping(conn) == Ok(Nil)
  assert server.ping(conn) == Error(UnexpectedReply(SimpleString("OK")))
  connection.close(conn)
}

fn replace(bytes: BitArray, old: BitArray, new: BitArray) -> BitArray {
  let assert Ok(text) = bit_array.to_string(bytes)
  let assert Ok(old) = bit_array.to_string(old)
  let assert Ok(new) = bit_array.to_string(new)
  <<string.replace(text, old, new):utf8>>
}
