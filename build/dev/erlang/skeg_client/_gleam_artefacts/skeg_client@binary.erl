-module(skeg_client@binary).
-compile([no_auto_import, nowarn_unused_vars, nowarn_unused_function, nowarn_nomatch, inline]).
-define(FILEPATH, "src/skeg_client/binary.gleam").
-export([connect/2, close/1, ping/1, set/3, get/2, delete/2, mget/2, vindex_create/5, vindex_drop/2, vindex_list/1, shards/1, vset/4, vget/3, vdel/3, vsearch/4]).
-export_type([skeg_error/0, sock_handle/0, socket/0, kind/0, backend/0, hit/0, vindex_info/0, shard_stats/0]).

-if(?OTP_RELEASE >= 27).
-define(MODULEDOC(Str), -moduledoc(Str)).
-define(DOC(Str), -doc(Str)).
-else.
-define(MODULEDOC(Str), -compile([])).
-define(DOC(Str), -compile([])).
-endif.

?MODULEDOC(
    " Binary-protocol client (skeg-proto).\n"
    "\n"
    " Wire format mirrors the Python `skeg/_wire.py`: 24-byte header,\n"
    " little-endian throughout. See FEATURES.md §6.1 for the canonical\n"
    " reference.\n"
).

-type skeg_error() :: {connect_error, binary()} |
    {io_error, binary()} |
    {protocol_error, binary()} |
    {server_error, integer(), binary()}.

-type sock_handle() :: any().

-opaque socket() :: {socket, sock_handle()}.

-type kind() :: kind_f32 | kind_int8 | kind_binary.

-type backend() :: backend_flat | backend_disk_vamana.

-type hit() :: {hit, integer(), float()}.

-type vindex_info() :: {vindex_info,
        binary(),
        integer(),
        integer(),
        integer(),
        integer()}.

-type shard_stats() :: {shard_stats,
        integer(),
        integer(),
        integer(),
        integer(),
        integer()}.

-file("src/skeg_client/binary.gleam", 77).
-spec connect(binary(), integer()) -> {ok, socket()} | {error, skeg_error()}.
connect(Host, Port) ->
    case skeg_client_ffi:tcp_connect(gleam_stdlib:identity(Host), Port) of
        {ok, H} ->
            {ok, {socket, H}};

        {error, Reason} ->
            {error, {connect_error, Reason}}
    end.

-file("src/skeg_client/binary.gleam", 84).
-spec close(socket()) -> {ok, nil} | {error, skeg_error()}.
close(Socket) ->
    case skeg_client_ffi:tcp_close(erlang:element(2, Socket)) of
        {ok, _} ->
            {ok, nil};

        {error, Reason} ->
            {error, {io_error, Reason}}
    end.

-file("src/skeg_client/binary.gleam", 610).
-spec decode_err(bitstring()) -> skeg_error().
decode_err(Body) ->
    case Body of
        <<Code:8, Msg_len:8, Rest/binary>> ->
            case gleam_stdlib:bit_array_slice(Rest, 0, Msg_len) of
                {ok, Msg_bytes} ->
                    case gleam@bit_array:to_string(Msg_bytes) of
                        {ok, Msg} ->
                            {server_error, Code, Msg};

                        {error, _} ->
                            {server_error, Code, <<""/utf8>>}
                    end;

                {error, _} ->
                    {server_error, Code, <<""/utf8>>}
            end;

        _ ->
            {server_error, 0, <<""/utf8>>}
    end.

-file("src/skeg_client/binary.gleam", 312).
-spec decode_header(bitstring()) -> {ok, {integer(), integer()}} |
    {error, skeg_error()}.
decode_header(Buf) ->
    case Buf of
        <<M:16/little,
            V:8,
            Op:8,
            _:32/little,
            _:64/little,
            Payload_len:32/little,
            _:32/little>> when (M =:= 16#564B) andalso (V =:= 1) ->
            {ok, {Op, Payload_len}};

        _ ->
            {error, {protocol_error, <<"bad header"/utf8>>}}
    end.

-file("src/skeg_client/binary.gleam", 298).
-spec encode_header(integer(), integer(), integer()) -> bitstring().
encode_header(Op, Req_id, Payload_len) ->
    <<16#564B:16/little,
        1:8,
        Op:8,
        0:32/little,
        Req_id:64/little,
        Payload_len:32/little,
        0:32/little>>.

-file("src/skeg_client/binary.gleam", 266).
?DOC(
    " Send a request frame, read the response. Caller's req_id correlation\n"
    " is implicit (we send one and immediately read one - no pipelining\n"
    " in this simple client).\n"
).
-spec call(socket(), integer(), bitstring()) -> {ok, bitstring()} |
    {error, skeg_error()}.
call(Socket, Op, Payload) ->
    Payload_len = erlang:byte_size(Payload),
    Header = encode_header(Op, 1, Payload_len),
    Frame = gleam@bit_array:append(Header, Payload),
    gleam@result:'try'(
        begin
            _pipe = skeg_client_ffi:tcp_send(erlang:element(2, Socket), Frame),
            gleam@result:map_error(
                _pipe,
                fun(Field@0) -> {io_error, Field@0} end
            )
        end,
        fun(_) ->
            gleam@result:'try'(
                begin
                    _pipe@1 = skeg_client_ffi:tcp_recv(
                        erlang:element(2, Socket),
                        24
                    ),
                    gleam@result:map_error(
                        _pipe@1,
                        fun(Field@0) -> {io_error, Field@0} end
                    )
                end,
                fun(Head) ->
                    gleam@result:'try'(
                        decode_header(Head),
                        fun(_use0) ->
                            {Resp_op, Resp_len} = _use0,
                            gleam@result:'try'(case Resp_len of
                                    0 ->
                                        {ok, <<>>};

                                    N ->
                                        _pipe@2 = skeg_client_ffi:tcp_recv(
                                            erlang:element(2, Socket),
                                            N
                                        ),
                                        gleam@result:map_error(
                                            _pipe@2,
                                            fun(Field@0) -> {io_error, Field@0} end
                                        )
                                end, fun(Body) -> case Resp_op of
                                        Code when Code =:= 16#C0 ->
                                            {ok, Body};

                                        Code@1 when Code@1 =:= 16#C1 ->
                                            {error, decode_err(Body)};

                                        _ ->
                                            {error,
                                                {protocol_error,
                                                    <<"unexpected response op"/utf8>>}}
                                    end end)
                        end
                    )
                end
            )
        end
    ).

-file("src/skeg_client/binary.gleam", 91).
-spec ping(socket()) -> {ok, nil} | {error, skeg_error()}.
ping(Socket) ->
    gleam@result:'try'(call(Socket, 16#80, <<>>), fun(_) -> {ok, nil} end).

-file("src/skeg_client/binary.gleam", 336).
-spec encode_set_payload(bitstring(), bitstring()) -> bitstring().
encode_set_payload(Key, Value) ->
    Key_len = erlang:byte_size(Key),
    Val_len = erlang:byte_size(Value),
    Head = <<Key_len:16/little, Val_len:32/little>>,
    gleam_stdlib:bit_array_concat([Head, Key, Value]).

-file("src/skeg_client/binary.gleam", 96).
-spec set(socket(), bitstring(), bitstring()) -> {ok, nil} |
    {error, skeg_error()}.
set(Socket, Key, Value) ->
    Payload = encode_set_payload(Key, Value),
    gleam@result:'try'(call(Socket, 16#02, Payload), fun(_) -> {ok, nil} end).

-file("src/skeg_client/binary.gleam", 430).
-spec decode_value_response(bitstring()) -> {ok, bitstring()} |
    {error, skeg_error()}.
decode_value_response(Body) ->
    case Body of
        <<Vlen:32/little, Rest/binary>> ->
            case gleam_stdlib:bit_array_slice(Rest, 0, Vlen) of
                {ok, Value} ->
                    {ok, Value};

                {error, _} ->
                    {error,
                        {protocol_error, <<"value response truncated"/utf8>>}}
            end;

        _ ->
            {error, {protocol_error, <<"value response too short"/utf8>>}}
    end.

-file("src/skeg_client/binary.gleam", 331).
-spec encode_key_payload(bitstring()) -> bitstring().
encode_key_payload(Key) ->
    Key_len = erlang:byte_size(Key),
    gleam@bit_array:append(<<Key_len:16/little>>, Key).

-file("src/skeg_client/binary.gleam", 106).
-spec get(socket(), bitstring()) -> {ok, gleam@option:option(bitstring())} |
    {error, skeg_error()}.
get(Socket, Key) ->
    Payload = encode_key_payload(Key),
    case call(Socket, 16#01, Payload) of
        {ok, Body} ->
            _pipe = decode_value_response(Body),
            gleam@result:map(_pipe, fun(Field@0) -> {some, Field@0} end);

        {error, {server_error, Code, _}} when Code =:= 16#01 ->
            {ok, none};

        {error, Other} ->
            {error, Other}
    end.

-file("src/skeg_client/binary.gleam", 441).
-spec decode_bool_response(bitstring()) -> boolean().
decode_bool_response(Body) ->
    case Body of
        <<B:8, _/binary>> ->
            B /= 0;

        _ ->
            false
    end.

-file("src/skeg_client/binary.gleam", 118).
-spec delete(socket(), bitstring()) -> {ok, boolean()} | {error, skeg_error()}.
delete(Socket, Key) ->
    Payload = encode_key_payload(Key),
    case call(Socket, 16#03, Payload) of
        {ok, Body} ->
            {ok, decode_bool_response(Body)};

        {error, {server_error, Code, _}} when Code =:= 16#01 ->
            {ok, false};

        {error, Other} ->
            {error, Other}
    end.

-file("src/skeg_client/binary.gleam", 487).
-spec drop_bytes(bitstring(), integer()) -> bitstring().
drop_bytes(Buf, N) ->
    case gleam_stdlib:bit_array_slice(Buf, N, erlang:byte_size(Buf) - N) of
        {ok, B} ->
            B;

        {error, _} ->
            <<>>
    end.

-file("src/skeg_client/binary.gleam", 457).
-spec read_mget_items(
    bitstring(),
    integer(),
    list(gleam@option:option(bitstring()))
) -> {ok, list(gleam@option:option(bitstring()))} | {error, skeg_error()}.
read_mget_items(Buf, Remaining, Acc) ->
    case Remaining of
        0 ->
            {ok, lists:reverse(Acc)};

        _ ->
            case Buf of
                <<Status:8, Rest/binary>> ->
                    case Status of
                        0 ->
                            case Rest of
                                <<Vlen:32/little, Rest2/binary>> ->
                                    case gleam_stdlib:bit_array_slice(
                                        Rest2,
                                        0,
                                        Vlen
                                    ) of
                                        {ok, Value} ->
                                            Tail = drop_bytes(Rest2, Vlen),
                                            read_mget_items(
                                                Tail,
                                                Remaining - 1,
                                                [{some, Value} | Acc]
                                            );

                                        {error, _} ->
                                            {error,
                                                {protocol_error,
                                                    <<"mget value truncated"/utf8>>}}
                                    end;

                                _ ->
                                    {error,
                                        {protocol_error,
                                            <<"mget length truncated"/utf8>>}}
                            end;

                        _ ->
                            read_mget_items(Rest, Remaining - 1, [none | Acc])
                    end;

                _ ->
                    {error,
                        {protocol_error, <<"mget status byte truncated"/utf8>>}}
            end
    end.

-file("src/skeg_client/binary.gleam", 448).
-spec decode_mget_response(bitstring()) -> {ok,
        list(gleam@option:option(bitstring()))} |
    {error, skeg_error()}.
decode_mget_response(Body) ->
    case Body of
        <<N:32/little, Rest/binary>> ->
            read_mget_items(Rest, N, []);

        _ ->
            {error, {protocol_error, <<"mget response too short"/utf8>>}}
    end.

-file("src/skeg_client/binary.gleam", 343).
-spec encode_mget_payload(list(bitstring())) -> bitstring().
encode_mget_payload(Keys) ->
    N = erlang:length(Keys),
    Parts = gleam@list:map(
        Keys,
        fun(K) ->
            Kl = erlang:byte_size(K),
            gleam@bit_array:append(<<Kl:16/little>>, K)
        end
    ),
    gleam_stdlib:bit_array_concat([<<N:32/little>> | Parts]).

-file("src/skeg_client/binary.gleam", 127).
-spec mget(socket(), list(bitstring())) -> {ok,
        list(gleam@option:option(bitstring()))} |
    {error, skeg_error()}.
mget(Socket, Keys) ->
    Payload = encode_mget_payload(Keys),
    gleam@result:'try'(
        call(Socket, 16#04, Payload),
        fun(Body) -> decode_mget_response(Body) end
    ).

-file("src/skeg_client/binary.gleam", 376).
-spec backend_to_byte(backend()) -> integer().
backend_to_byte(B) ->
    case B of
        backend_flat ->
            0;

        backend_disk_vamana ->
            1
    end.

-file("src/skeg_client/binary.gleam", 368).
-spec kind_to_byte(kind()) -> integer().
kind_to_byte(K) ->
    case K of
        kind_f32 ->
            0;

        kind_int8 ->
            1;

        kind_binary ->
            2
    end.

-file("src/skeg_client/binary.gleam", 353).
-spec encode_name(binary()) -> bitstring().
encode_name(Name) ->
    Bytes = gleam_stdlib:identity(Name),
    N = erlang:byte_size(Bytes),
    gleam@bit_array:append(<<N:16/little>>, Bytes).

-file("src/skeg_client/binary.gleam", 383).
-spec encode_vindex_create_payload(binary(), integer(), kind(), backend()) -> bitstring().
encode_vindex_create_payload(Name, Dim, Kind, Backend) ->
    Name_part = encode_name(Name),
    Tail = <<Dim:32/little,
        ((kind_to_byte(Kind))):8,
        ((backend_to_byte(Backend))):8>>,
    gleam@bit_array:append(Name_part, Tail).

-file("src/skeg_client/binary.gleam", 153).
-spec vindex_create(socket(), binary(), integer(), kind(), backend()) -> {ok,
        nil} |
    {error, skeg_error()}.
vindex_create(Socket, Name, Dim, Kind, Backend) ->
    Payload = encode_vindex_create_payload(Name, Dim, Kind, Backend),
    gleam@result:'try'(call(Socket, 16#10, Payload), fun(_) -> {ok, nil} end).

-file("src/skeg_client/binary.gleam", 165).
-spec vindex_drop(socket(), binary()) -> {ok, nil} | {error, skeg_error()}.
vindex_drop(Socket, Name) ->
    Payload = encode_name(Name),
    gleam@result:'try'(call(Socket, 16#11, Payload), fun(_) -> {ok, nil} end).

-file("src/skeg_client/binary.gleam", 540).
-spec read_vindex_rows(bitstring(), integer(), list(vindex_info())) -> {ok,
        list(vindex_info())} |
    {error, skeg_error()}.
read_vindex_rows(Buf, Remaining, Acc) ->
    case Remaining of
        0 ->
            {ok, lists:reverse(Acc)};

        _ ->
            case Buf of
                <<Nlen:16/little, Rest1/binary>> ->
                    case gleam_stdlib:bit_array_slice(Rest1, 0, Nlen) of
                        {ok, Name_bytes} ->
                            case gleam@bit_array:to_string(Name_bytes) of
                                {ok, Name} ->
                                    After_name = drop_bytes(Rest1, Nlen),
                                    case After_name of
                                        <<Dim:32/little,
                                            Kind:8,
                                            Backend:8,
                                            N_vec:64/little,
                                            Tail/binary>> ->
                                            Info = {vindex_info,
                                                Name,
                                                Dim,
                                                Kind,
                                                Backend,
                                                N_vec},
                                            read_vindex_rows(
                                                Tail,
                                                Remaining - 1,
                                                [Info | Acc]
                                            );

                                        _ ->
                                            {error,
                                                {protocol_error,
                                                    <<"vindex_list row truncated"/utf8>>}}
                                    end;

                                {error, _} ->
                                    {error,
                                        {protocol_error,
                                            <<"vindex name not UTF-8"/utf8>>}}
                            end;

                        {error, _} ->
                            {error,
                                {protocol_error,
                                    <<"vindex_list name truncated"/utf8>>}}
                    end;

                _ ->
                    {error,
                        {protocol_error, <<"vindex_list nlen truncated"/utf8>>}}
            end
    end.

-file("src/skeg_client/binary.gleam", 533).
-spec decode_vindex_list(bitstring()) -> {ok, list(vindex_info())} |
    {error, skeg_error()}.
decode_vindex_list(Body) ->
    case Body of
        <<N:32/little, Rest/binary>> ->
            read_vindex_rows(Rest, N, []);

        _ ->
            {error, {protocol_error, <<"vindex_list response too short"/utf8>>}}
    end.

-file("src/skeg_client/binary.gleam", 178).
?DOC(
    " List every VINDEX on the server. Returns one entry per name with\n"
    " `dim`, `kind` (0=f32 / 1=int8 / 2=binary), `backend` (0=flat /\n"
    " 1=disk-vamana), and `n_vectors` aggregated across shards.\n"
).
-spec vindex_list(socket()) -> {ok, list(vindex_info())} | {error, skeg_error()}.
vindex_list(Socket) ->
    gleam@result:'try'(
        call(Socket, 16#16, <<>>),
        fun(Body) -> decode_vindex_list(Body) end
    ).

-file("src/skeg_client/binary.gleam", 585).
-spec read_shard_rows(bitstring(), integer(), list(shard_stats())) -> {ok,
        list(shard_stats())} |
    {error, skeg_error()}.
read_shard_rows(Buf, Remaining, Acc) ->
    case Remaining of
        0 ->
            {ok, lists:reverse(Acc)};

        _ ->
            case Buf of
                <<Sid:32/little,
                    Cb:64/little,
                    Evict:64/little,
                    Nk:64/little,
                    Bud:64/little,
                    Tail/binary>> ->
                    Stats = {shard_stats, Sid, Cb, Evict, Nk, Bud},
                    read_shard_rows(Tail, Remaining - 1, [Stats | Acc]);

                _ ->
                    {error, {protocol_error, <<"shards row truncated"/utf8>>}}
            end
    end.

-file("src/skeg_client/binary.gleam", 578).
-spec decode_shards(bitstring()) -> {ok, list(shard_stats())} |
    {error, skeg_error()}.
decode_shards(Body) ->
    case Body of
        <<N:32/little, Rest/binary>> ->
            read_shard_rows(Rest, N, []);

        _ ->
            {error, {protocol_error, <<"shards response too short"/utf8>>}}
    end.

-file("src/skeg_client/binary.gleam", 196).
?DOC(
    " Per-shard stats breakdown. The aggregate is the sum across these\n"
    " rows; observability tooling (skeg-top, dashboards) renders one row\n"
    " per shard.\n"
).
-spec shards(socket()) -> {ok, list(shard_stats())} | {error, skeg_error()}.
shards(Socket) ->
    gleam@result:'try'(
        call(Socket, 16#83, <<>>),
        fun(Body) -> decode_shards(Body) end
    ).

-file("src/skeg_client/binary.gleam", 359).
-spec encode_f32_vec(list(float())) -> bitstring().
encode_f32_vec(V) ->
    Dim = erlang:length(V),
    Floats = gleam@list:fold(
        V,
        <<>>,
        fun(Acc, X) -> gleam@bit_array:append(Acc, <<X:32/little-float>>) end
    ),
    gleam@bit_array:append(<<Dim:32/little>>, Floats).

-file("src/skeg_client/binary.gleam", 398).
-spec encode_vset_payload(binary(), integer(), list(float())) -> bitstring().
encode_vset_payload(Name, Vec_id, Vector) ->
    gleam_stdlib:bit_array_concat(
        [encode_name(Name), <<Vec_id:64/little>>, encode_f32_vec(Vector)]
    ).

-file("src/skeg_client/binary.gleam", 201).
-spec vset(socket(), binary(), integer(), list(float())) -> {ok, nil} |
    {error, skeg_error()}.
vset(Socket, Name, Vec_id, Vector) ->
    Payload = encode_vset_payload(Name, Vec_id, Vector),
    gleam@result:'try'(call(Socket, 16#12, Payload), fun(_) -> {ok, nil} end).

-file("src/skeg_client/binary.gleam", 499).
-spec decode_f32_list(bitstring(), list(float())) -> {ok, list(float())} |
    {error, skeg_error()}.
decode_f32_list(Buf, Acc) ->
    case Buf of
        <<>> ->
            {ok, lists:reverse(Acc)};

        <<X:32/little-float, Rest/binary>> ->
            decode_f32_list(Rest, [X | Acc]);

        _ ->
            {error, {protocol_error, <<"vector body not aligned to f32"/utf8>>}}
    end.

-file("src/skeg_client/binary.gleam", 494).
-spec decode_vget_response(bitstring()) -> {ok, list(float())} |
    {error, skeg_error()}.
decode_vget_response(Body) ->
    gleam@result:'try'(
        decode_value_response(Body),
        fun(Raw) -> decode_f32_list(Raw, []) end
    ).

-file("src/skeg_client/binary.gleam", 410).
-spec encode_vget_payload(binary(), integer()) -> bitstring().
encode_vget_payload(Name, Vec_id) ->
    gleam@bit_array:append(encode_name(Name), <<Vec_id:64/little>>).

-file("src/skeg_client/binary.gleam", 212).
-spec vget(socket(), binary(), integer()) -> {ok,
        gleam@option:option(list(float()))} |
    {error, skeg_error()}.
vget(Socket, Name, Vec_id) ->
    Payload = encode_vget_payload(Name, Vec_id),
    case call(Socket, 16#13, Payload) of
        {ok, Body} ->
            _pipe = decode_vget_response(Body),
            gleam@result:map(_pipe, fun(Field@0) -> {some, Field@0} end);

        {error, {server_error, Code, _}} when Code =:= 16#01 ->
            {ok, none};

        {error, Other} ->
            {error, Other}
    end.

-file("src/skeg_client/binary.gleam", 225).
-spec vdel(socket(), binary(), integer()) -> {ok, boolean()} |
    {error, skeg_error()}.
vdel(Socket, Name, Vec_id) ->
    Payload = encode_vget_payload(Name, Vec_id),
    case call(Socket, 16#14, Payload) of
        {ok, Body} ->
            {ok, decode_bool_response(Body)};

        {error, {server_error, Code, _}} when Code =:= 16#01 ->
            {ok, false};

        {error, Other} ->
            {error, Other}
    end.

-file("src/skeg_client/binary.gleam", 517).
-spec read_hits(bitstring(), integer(), list(hit())) -> {ok, list(hit())} |
    {error, skeg_error()}.
read_hits(Buf, Remaining, Acc) ->
    case Remaining of
        0 ->
            {ok, lists:reverse(Acc)};

        _ ->
            case Buf of
                <<Id:64/little, Score:32/little-float, Rest/binary>> ->
                    read_hits(Rest, Remaining - 1, [{hit, Id, Score} | Acc]);

                _ ->
                    {error, {protocol_error, <<"vsearch hit truncated"/utf8>>}}
            end
    end.

-file("src/skeg_client/binary.gleam", 510).
-spec decode_vsearch_response(bitstring()) -> {ok, list(hit())} |
    {error, skeg_error()}.
decode_vsearch_response(Body) ->
    case Body of
        <<N:32/little, Rest/binary>> ->
            read_hits(Rest, N, []);

        _ ->
            {error, {protocol_error, <<"vsearch response too short"/utf8>>}}
    end.

-file("src/skeg_client/binary.gleam", 414).
-spec encode_vsearch_payload(binary(), list(float()), integer()) -> bitstring().
encode_vsearch_payload(Name, Query, K) ->
    gleam_stdlib:bit_array_concat(
        [encode_name(Name),
            <<K:32/little>>,
            encode_f32_vec(Query),
            <<0:32/little>>]
    ).

-file("src/skeg_client/binary.gleam", 238).
-spec vsearch(socket(), binary(), list(float()), integer()) -> {ok, list(hit())} |
    {error, skeg_error()}.
vsearch(Socket, Name, Query, K) ->
    Payload = encode_vsearch_payload(Name, Query, K),
    gleam@result:'try'(
        call(Socket, 16#15, Payload),
        fun(Body) -> decode_vsearch_response(Body) end
    ).
