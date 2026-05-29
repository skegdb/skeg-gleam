-module(skeg_demo).
-compile([no_auto_import, nowarn_unused_vars, nowarn_unused_function, nowarn_nomatch, inline]).
-define(FILEPATH, "src/skeg_demo.gleam").
-export([main/0]).

-if(?OTP_RELEASE >= 27).
-define(MODULEDOC(Str), -moduledoc(Str)).
-define(DOC(Str), -doc(Str)).
-else.
-define(MODULEDOC(Str), -compile([])).
-define(DOC(Str), -compile([])).
-endif.

?MODULEDOC(
    " Live demo of skeg_client from Gleam.\n"
    "\n"
    " Run with:\n"
    "     SKEG_DEMO_PORT=7379 gleam run -m skeg_demo\n"
    "\n"
    " Exercises the library the way an end-user would (no test framework,\n"
    " no fixtures): connect, KV roundtrip, vector ops. Prints results to\n"
    " stdout. Exits non-zero on the first failure.\n"
).

-file("src/skeg_demo.gleam", 124).
-spec error_to_string(skeg_client@binary:skeg_error()) -> binary().
error_to_string(E) ->
    case E of
        {connect_error, R} ->
            <<"ConnectError: "/utf8, R/binary>>;

        {io_error, R@1} ->
            <<"IoError: "/utf8, R@1/binary>>;

        {protocol_error, R@2} ->
            <<"ProtocolError: "/utf8, R@2/binary>>;

        {server_error, Code, Msg} ->
            <<<<<<"ServerError("/utf8, (erlang:integer_to_binary(Code))/binary>>/binary,
                    "): "/utf8>>/binary,
                Msg/binary>>
    end.

-file("src/skeg_demo.gleam", 119).
-spec die(binary()) -> any().
die(Msg) ->
    gleam_stdlib:println(<<"[skeg-demo] FAIL: "/utf8, Msg/binary>>),
    erlang:halt(1).

-file("src/skeg_demo.gleam", 25).
-spec main() -> nil.
main() ->
    Port = case skeg_client_ffi:get_env(
        gleam_stdlib:identity(<<"SKEG_DEMO_PORT"/utf8>>)
    ) of
        {ok, Raw} ->
            case gleam@bit_array:to_string(Raw) of
                {ok, S} ->
                    case gleam_stdlib:parse_int(S) of
                        {ok, N} ->
                            N;

                        {error, _} ->
                            die(<<"SKEG_DEMO_PORT not a number"/utf8>>)
                    end;

                {error, _} ->
                    die(<<"SKEG_DEMO_PORT not utf-8"/utf8>>)
            end;

        {error, _} ->
            7379
    end,
    _ = erlang:binary_to_atom(<<"skeg-demo"/utf8>>),
    gleam_stdlib:println(
        <<"[skeg-demo] connecting to 127.0.0.1:"/utf8,
            (erlang:integer_to_binary(Port))/binary>>
    ),
    Socket = case skeg_client@binary:connect(<<"127.0.0.1"/utf8>>, Port) of
        {ok, S@1} ->
            S@1;

        {error, E} ->
            die(<<"connect failed: "/utf8, (error_to_string(E))/binary>>)
    end,
    gleam_stdlib:println(<<"[skeg-demo] PING"/utf8>>),
    case skeg_client@binary:ping(Socket) of
        {ok, nil} ->
            gleam_stdlib:println(<<"  ok"/utf8>>);

        {error, E@1} ->
            die(<<"ping: "/utf8, (error_to_string(E@1))/binary>>)
    end,
    gleam_stdlib:println(<<"[skeg-demo] SET / GET roundtrip"/utf8>>),
    Key = gleam_stdlib:identity(<<"skeg-demo:from-gleam"/utf8>>),
    Value = gleam_stdlib:identity(<<"hello from a Gleam program"/utf8>>),
    case skeg_client@binary:set(Socket, Key, Value) of
        {ok, nil} ->
            nil;

        {error, E@2} ->
            die(<<"set: "/utf8, (error_to_string(E@2))/binary>>)
    end,
    case skeg_client@binary:get(Socket, Key) of
        {ok, {some, Got}} ->
            Same = Got =:= Value,
            case Same of
                true ->
                    gleam_stdlib:println(<<"  ok (roundtrip matches)"/utf8>>);

                false ->
                    die(<<"get returned different bytes than set"/utf8>>)
            end;

        {ok, none} ->
            die(<<"get returned None right after set"/utf8>>);

        {error, E@3} ->
            die(<<"get: "/utf8, (error_to_string(E@3))/binary>>)
    end,
    gleam_stdlib:println(<<"[skeg-demo] VINDEX list"/utf8>>),
    case skeg_client@binary:vindex_list(Socket) of
        {ok, Rows} ->
            gleam_stdlib:println(
                <<<<"  "/utf8,
                        (erlang:integer_to_binary(erlang:length(Rows)))/binary>>/binary,
                    " indexes:"/utf8>>
            ),
            gleam@list:each(
                Rows,
                fun(V) ->
                    gleam_stdlib:println(
                        <<<<<<<<<<"    "/utf8, (erlang:element(2, V))/binary>>/binary,
                                        " dim="/utf8>>/binary,
                                    (erlang:integer_to_binary(
                                        erlang:element(3, V)
                                    ))/binary>>/binary,
                                " n_vec="/utf8>>/binary,
                            (erlang:integer_to_binary(erlang:element(6, V)))/binary>>
                    )
                end
            );

        {error, E@4} ->
            die(<<"vindex_list: "/utf8, (error_to_string(E@4))/binary>>)
    end,
    gleam_stdlib:println(<<"[skeg-demo] shards breakdown"/utf8>>),
    case skeg_client@binary:shards(Socket) of
        {ok, Rows@1} ->
            gleam_stdlib:println(
                <<<<"  "/utf8,
                        (erlang:integer_to_binary(erlang:length(Rows@1)))/binary>>/binary,
                    " shards"/utf8>>
            ),
            gleam@list:each(
                Rows@1,
                fun(S@2) ->
                    gleam_stdlib:println(
                        <<<<<<<<<<"    shard "/utf8,
                                            (erlang:integer_to_binary(
                                                erlang:element(2, S@2)
                                            ))/binary>>/binary,
                                        " n_keys="/utf8>>/binary,
                                    (erlang:integer_to_binary(
                                        erlang:element(5, S@2)
                                    ))/binary>>/binary,
                                " cache_bytes="/utf8>>/binary,
                            (erlang:integer_to_binary(erlang:element(3, S@2)))/binary>>
                    )
                end
            );

        {error, E@5} ->
            die(<<"shards: "/utf8, (error_to_string(E@5))/binary>>)
    end,
    gleam_stdlib:println(<<"[skeg-demo] cleanup: DEL the demo key"/utf8>>),
    case skeg_client@binary:delete(Socket, Key) of
        {ok, true} ->
            gleam_stdlib:println(<<"  deleted"/utf8>>);

        {ok, false} ->
            die(<<"DEL returned False for a key we just set"/utf8>>);

        {error, E@6} ->
            die(<<"delete: "/utf8, (error_to_string(E@6))/binary>>)
    end,
    _ = skeg_client@binary:close(Socket),
    gleam_stdlib:println(<<"[skeg-demo] all ops succeeded"/utf8>>).
