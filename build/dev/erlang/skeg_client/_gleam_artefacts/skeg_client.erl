-module(skeg_client).
-compile([no_auto_import, nowarn_unused_vars, nowarn_unused_function, nowarn_nomatch, inline]).
-define(FILEPATH, "src/skeg_client.gleam").
-export([connect_binary/2, connect_resp/2]).

-if(?OTP_RELEASE >= 27).
-define(MODULEDOC(Str), -moduledoc(Str)).
-define(DOC(Str), -doc(Str)).
-else.
-define(MODULEDOC(Str), -compile([])).
-define(DOC(Str), -compile([])).
-endif.

?MODULEDOC(
    " skeg_client: Gleam client for the skeg KV+vector store.\n"
    "\n"
    " Two transports share a single error type:\n"
    "   - `skeg_client/binary`: native skeg-proto on port 7379\n"
    "   - `skeg_client/resp3`:  RESP2/3 wire (Redis-compat) on port 6379\n"
    "\n"
    " Quick start (binary):\n"
    "\n"
    "   import skeg_client/binary\n"
    "   let assert Ok(client) = binary.connect(\"127.0.0.1\", 7379)\n"
    "   let assert Ok(Nil) = binary.set(client, <<\"hello\">>, <<\"world\">>)\n"
    "   let assert Ok(Some(value)) = binary.get(client, <<\"hello\">>)\n"
    "   let assert Ok(Nil) = binary.close(client)\n"
    "\n"
    " Status: alpha. The binary client covers PING, GET, SET, DEL, MGET,\n"
    " VINDEX CREATE/DROP, VSET, VGET, VDEL, VSEARCH. RESP3 client covers\n"
    " PING, GET, SET, DEL, INCR/DECR + SKEG.STATS. Tenant AUTH (HELLO AUTH)\n"
    " is a follow-up.\n"
).

-file("src/skeg_client.gleam", 29).
-spec connect_binary(binary(), integer()) -> {ok, skeg_client@binary:socket()} |
    {error, skeg_client@binary:skeg_error()}.
connect_binary(Host, Port) ->
    skeg_client@binary:connect(Host, Port).

-file("src/skeg_client.gleam", 33).
-spec connect_resp(binary(), integer()) -> {ok, skeg_client@resp3:socket()} |
    {error, skeg_client@binary:skeg_error()}.
connect_resp(Host, Port) ->
    skeg_client@resp3:connect(Host, Port).
