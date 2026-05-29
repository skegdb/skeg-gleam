-module(skeg_client@resp3).
-compile([no_auto_import, nowarn_unused_vars, nowarn_unused_function, nowarn_nomatch, inline]).
-define(FILEPATH, "src/skeg_client/resp3.gleam").
-export([connect/2, close/1, hello/2, ping/1, get/2, set/3, delete/2, skeg_stats/1, skeg_whoami/1]).
-export_type([sock_handle/0, socket/0, reply/0]).

-if(?OTP_RELEASE >= 27).
-define(MODULEDOC(Str), -moduledoc(Str)).
-define(DOC(Str), -doc(Str)).
-else.
-define(MODULEDOC(Str), -compile([])).
-define(DOC(Str), -compile([])).
-endif.

?MODULEDOC(
    " RESP2/3 client (Redis wire).\n"
    "\n"
    " Minimal subset matching `skeg-resp3`: HELLO, PING, GET, SET, DEL,\n"
    " INCR/DECR, EXISTS, MGET, MSET, plus SKEG.STATS and SKEG.WHOAMI.\n"
    "\n"
    " The protocol parser handles RESP3 reply prefixes; SET/GET frames\n"
    " are byte-identical between RESP2 and RESP3 so the same encoder\n"
    " works for both.\n"
).

-type sock_handle() :: any().

-opaque socket() :: {socket, sock_handle(), bitstring()}.

-type reply() :: {reply_bulk, bitstring()} |
    {reply_int, integer()} |
    {reply_array, list(reply())} |
    reply_null.

-file("src/skeg_client/resp3.gleam", 24).
-spec connect(binary(), integer()) -> {ok, socket()} |
    {error, skeg_client@binary:skeg_error()}.
connect(Host, Port) ->
    case skeg_client_ffi:tcp_connect(gleam_stdlib:identity(Host), Port) of
        {ok, H} ->
            {ok, {socket, H, <<>>}};

        {error, Reason} ->
            {error, {connect_error, Reason}}
    end.

-file("src/skeg_client/resp3.gleam", 31).
-spec close(socket()) -> {ok, nil} | {error, skeg_client@binary:skeg_error()}.
close(Socket) ->
    case skeg_client_ffi:tcp_close(erlang:element(2, Socket)) of
        {ok, _} ->
            {ok, nil};

        {error, Reason} ->
            {error, {io_error, Reason}}
    end.

-file("src/skeg_client/resp3.gleam", 180).
-spec read_until_crlf_loop(bitstring(), integer()) -> {ok,
        {bitstring(), bitstring()}} |
    {error, skeg_client@binary:skeg_error()}.
read_until_crlf_loop(Buf, Pos) ->
    case gleam_stdlib:bit_array_slice(Buf, Pos, 2) of
        {ok, <<16#0D, 16#0A>>} ->
            case {gleam_stdlib:bit_array_slice(Buf, 0, Pos),
                gleam_stdlib:bit_array_slice(
                    Buf,
                    Pos + 2,
                    (erlang:byte_size(Buf) - Pos) - 2
                )} of
                {{ok, Line}, {ok, Rest}} ->
                    {ok, {Line, Rest}};

                {_, _} ->
                    {error, {protocol_error, <<"CRLF slice failure"/utf8>>}}
            end;

        {ok, _} ->
            read_until_crlf_loop(Buf, Pos + 1);

        {error, _} ->
            {error, {protocol_error, <<"no CRLF in RESP line"/utf8>>}}
    end.

-file("src/skeg_client/resp3.gleam", 176).
-spec read_until_crlf(bitstring()) -> {ok, {bitstring(), bitstring()}} |
    {error, skeg_client@binary:skeg_error()}.
read_until_crlf(Buf) ->
    read_until_crlf_loop(Buf, 0).

-file("src/skeg_client/resp3.gleam", 245).
-spec read_array(bitstring()) -> {ok, reply()} |
    {error, skeg_client@binary:skeg_error()}.
read_array(Buf) ->
    gleam@result:'try'(
        read_until_crlf(Buf),
        fun(_use0) ->
            {Line, _} = _use0,
            case gleam@bit_array:to_string(Line) of
                {ok, _} ->
                    {ok, {reply_array, []}};

                {error, _} ->
                    {error, {protocol_error, <<"array header not UTF-8"/utf8>>}}
            end
        end
    ).

-file("src/skeg_client/resp3.gleam", 227).
-spec read_bulk(bitstring()) -> {ok, reply()} |
    {error, skeg_client@binary:skeg_error()}.
read_bulk(Buf) ->
    gleam@result:'try'(
        read_until_crlf(Buf),
        fun(_use0) ->
            {Line, Rest} = _use0,
            gleam@result:'try'(case gleam@bit_array:to_string(Line) of
                    {ok, S} ->
                        _pipe = gleam_stdlib:parse_int(S),
                        gleam@result:map_error(
                            _pipe,
                            fun(_) ->
                                {protocol_error,
                                    <<"bulk length parse failed"/utf8>>}
                            end
                        );

                    {error, _} ->
                        {error,
                            {protocol_error, <<"bulk length not UTF-8"/utf8>>}}
                end, fun(N) -> case N of
                        -1 ->
                            {ok, reply_null};

                        _ ->
                            case gleam_stdlib:bit_array_slice(Rest, 0, N) of
                                {ok, Body} ->
                                    {ok, {reply_bulk, Body}};

                                {error, _} ->
                                    {error,
                                        {protocol_error,
                                            <<"bulk body truncated"/utf8>>}}
                            end
                    end end)
        end
    ).

-file("src/skeg_client/resp3.gleam", 219).
-spec read_error(bitstring()) -> {ok, reply()} |
    {error, skeg_client@binary:skeg_error()}.
read_error(Buf) ->
    gleam@result:'try'(
        read_until_crlf(Buf),
        fun(_use0) ->
            {Line, _} = _use0,
            case gleam@bit_array:to_string(Line) of
                {ok, Msg} ->
                    {error, {server_error, 0, Msg}};

                {error, _} ->
                    {error, {protocol_error, <<"error body not UTF-8"/utf8>>}}
            end
        end
    ).

-file("src/skeg_client/resp3.gleam", 207).
-spec read_integer(bitstring()) -> {ok, reply()} |
    {error, skeg_client@binary:skeg_error()}.
read_integer(Buf) ->
    gleam@result:'try'(
        read_until_crlf(Buf),
        fun(_use0) ->
            {Line, _} = _use0,
            case gleam@bit_array:to_string(Line) of
                {ok, S} ->
                    case gleam_stdlib:parse_int(S) of
                        {ok, N} ->
                            {ok, {reply_int, N}};

                        {error, _} ->
                            {error,
                                {protocol_error,
                                    <<"integer parse failed"/utf8>>}}
                    end;

                {error, _} ->
                    {error, {protocol_error, <<"integer body not UTF-8"/utf8>>}}
            end
        end
    ).

-file("src/skeg_client/resp3.gleam", 199).
-spec read_simple(bitstring()) -> {ok, reply()} |
    {error, skeg_client@binary:skeg_error()}.
read_simple(Buf) ->
    gleam@result:'try'(
        read_until_crlf(Buf),
        fun(_use0) ->
            {Line, _} = _use0,
            case gleam@bit_array:to_string(Line) of
                {ok, _} ->
                    {ok, {reply_bulk, Line}};

                {error, _} ->
                    {error,
                        {protocol_error, <<"simple string not UTF-8"/utf8>>}}
            end
        end
    ).

-file("src/skeg_client/resp3.gleam", 152).
-spec parse_reply(bitstring()) -> {ok, reply()} |
    {error, skeg_client@binary:skeg_error()}.
parse_reply(Buf) ->
    case Buf of
        <<Kind:8, Rest/binary>> ->
            case Kind of
                16#2B ->
                    read_simple(Rest);

                16#3A ->
                    read_integer(Rest);

                16#2D ->
                    read_error(Rest);

                16#24 ->
                    read_bulk(Rest);

                16#2A ->
                    read_array(Rest);

                16#5F ->
                    {ok, reply_null};

                16#25 ->
                    read_array(Rest);

                _ ->
                    {error, {protocol_error, <<"unknown RESP prefix"/utf8>>}}
            end;

        _ ->
            {error, {protocol_error, <<"empty RESP frame"/utf8>>}}
    end.

-file("src/skeg_client/resp3.gleam", 137).
-spec read_reply(socket()) -> {ok, reply()} |
    {error, skeg_client@binary:skeg_error()}.
read_reply(Socket) ->
    gleam@result:'try'(
        begin
            _pipe = skeg_client_ffi:tcp_recv(erlang:element(2, Socket), 1024),
            gleam@result:map_error(
                _pipe,
                fun(Field@0) -> {io_error, Field@0} end
            )
        end,
        fun(Chunk) ->
            _ = Chunk,
            parse_reply(Chunk)
        end
    ).

-file("src/skeg_client/resp3.gleam", 124).
-spec encode_array(list(bitstring())) -> bitstring().
encode_array(Parts) ->
    N = erlang:length(Parts),
    Head = gleam_stdlib:identity(
        <<<<"*"/utf8, (erlang:integer_to_binary(N))/binary>>/binary,
            "\r\n"/utf8>>
    ),
    Bodies = gleam@list:fold(
        Parts,
        Head,
        fun(Acc, P) ->
            Len = erlang:byte_size(P),
            Prefix = gleam_stdlib:identity(
                <<<<"$"/utf8, (erlang:integer_to_binary(Len))/binary>>/binary,
                    "\r\n"/utf8>>
            ),
            Tail = gleam_stdlib:identity(<<"\r\n"/utf8>>),
            gleam_stdlib:bit_array_concat([Acc, Prefix, P, Tail])
        end
    ),
    Bodies.

-file("src/skeg_client/resp3.gleam", 115).
-spec command(socket(), list(bitstring())) -> {ok, reply()} |
    {error, skeg_client@binary:skeg_error()}.
command(Socket, Parts) ->
    Msg = encode_array(Parts),
    gleam@result:'try'(
        begin
            _pipe = skeg_client_ffi:tcp_send(erlang:element(2, Socket), Msg),
            gleam@result:map_error(
                _pipe,
                fun(Field@0) -> {io_error, Field@0} end
            )
        end,
        fun(_) -> read_reply(Socket) end
    ).

-file("src/skeg_client/resp3.gleam", 47).
-spec hello(socket(), integer()) -> {ok, reply()} |
    {error, skeg_client@binary:skeg_error()}.
hello(Socket, Version) ->
    command(
        Socket,
        [gleam_stdlib:identity(<<"HELLO"/utf8>>),
            gleam_stdlib:identity(erlang:integer_to_binary(Version))]
    ).

-file("src/skeg_client/resp3.gleam", 54).
-spec ping(socket()) -> {ok, reply()} | {error, skeg_client@binary:skeg_error()}.
ping(Socket) ->
    command(Socket, [gleam_stdlib:identity(<<"PING"/utf8>>)]).

-file("src/skeg_client/resp3.gleam", 58).
-spec get(socket(), bitstring()) -> {ok, gleam@option:option(bitstring())} |
    {error, skeg_client@binary:skeg_error()}.
get(Socket, Key) ->
    case command(Socket, [gleam_stdlib:identity(<<"GET"/utf8>>), Key]) of
        {ok, {reply_bulk, Value}} ->
            {ok, {some, Value}};

        {ok, reply_null} ->
            {ok, none};

        {ok, _} ->
            {error, {protocol_error, <<"GET returned non-bulk"/utf8>>}};

        {error, E} ->
            {error, E}
    end.

-file("src/skeg_client/resp3.gleam", 70).
-spec set(socket(), bitstring(), bitstring()) -> {ok, nil} |
    {error, skeg_client@binary:skeg_error()}.
set(Socket, Key, Value) ->
    case command(Socket, [gleam_stdlib:identity(<<"SET"/utf8>>), Key, Value]) of
        {ok, _} ->
            {ok, nil};

        {error, E} ->
            {error, E}
    end.

-file("src/skeg_client/resp3.gleam", 81).
-spec delete(socket(), bitstring()) -> {ok, integer()} |
    {error, skeg_client@binary:skeg_error()}.
delete(Socket, Key) ->
    case command(Socket, [gleam_stdlib:identity(<<"DEL"/utf8>>), Key]) of
        {ok, {reply_int, N}} ->
            {ok, N};

        {ok, _} ->
            {error, {protocol_error, <<"DEL returned non-integer"/utf8>>}};

        {error, E} ->
            {error, E}
    end.

-file("src/skeg_client/resp3.gleam", 89).
-spec skeg_stats(socket()) -> {ok, binary()} |
    {error, skeg_client@binary:skeg_error()}.
skeg_stats(Socket) ->
    case command(Socket, [gleam_stdlib:identity(<<"SKEG.STATS"/utf8>>)]) of
        {ok, {reply_bulk, Body}} ->
            case gleam@bit_array:to_string(Body) of
                {ok, S} ->
                    {ok, S};

                {error, _} ->
                    {error,
                        {protocol_error,
                            <<"SKEG.STATS body is not UTF-8"/utf8>>}}
            end;

        {ok, _} ->
            {error, {protocol_error, <<"SKEG.STATS returned non-bulk"/utf8>>}};

        {error, E} ->
            {error, E}
    end.

-file("src/skeg_client/resp3.gleam", 101).
-spec skeg_whoami(socket()) -> {ok, binary()} |
    {error, skeg_client@binary:skeg_error()}.
skeg_whoami(Socket) ->
    case command(Socket, [gleam_stdlib:identity(<<"SKEG.WHOAMI"/utf8>>)]) of
        {ok, {reply_bulk, Body}} ->
            case gleam@bit_array:to_string(Body) of
                {ok, S} ->
                    {ok, S};

                {error, _} ->
                    {error,
                        {protocol_error,
                            <<"SKEG.WHOAMI body is not UTF-8"/utf8>>}}
            end;

        {ok, _} ->
            {error, {protocol_error, <<"SKEG.WHOAMI returned non-bulk"/utf8>>}};

        {error, E} ->
            {error, E}
    end.
