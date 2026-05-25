//// skeg_client: Gleam client for the skeg KV+vector store.
////
//// Two transports share a single error type:
////   - `skeg_client/binary`: native skeg-proto on port 7379
////   - `skeg_client/resp3`:  RESP2/3 wire (Redis-compat) on port 6379
////
//// Quick start (binary):
////
////   import skeg_client/binary
////   let assert Ok(client) = binary.connect("127.0.0.1", 7379)
////   let assert Ok(Nil) = binary.set(client, <<"hello">>, <<"world">>)
////   let assert Ok(Some(value)) = binary.get(client, <<"hello">>)
////   let assert Ok(Nil) = binary.close(client)
////
//// Status: alpha. The binary client covers PING, GET, SET, DEL, MGET,
//// VINDEX CREATE/DROP, VSET, VGET, VDEL, VSEARCH. RESP3 client covers
//// PING, GET, SET, DEL, INCR/DECR + SKEG.STATS. Tenant AUTH (HELLO AUTH)
//// is a follow-up.

import skeg_client/binary
import skeg_client/resp3

pub type SkegError =
  binary.SkegError

pub type Hit =
  binary.Hit

pub fn connect_binary(host: String, port: Int) {
  binary.connect(host, port)
}

pub fn connect_resp(host: String, port: Int) {
  resp3.connect(host, port)
}
