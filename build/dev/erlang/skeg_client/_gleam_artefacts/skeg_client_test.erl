-module(skeg_client_test).
-compile([no_auto_import, nowarn_unused_vars, nowarn_unused_function, nowarn_nomatch, inline]).
-define(FILEPATH, "test/skeg_client_test.gleam").
-export([main/0, ping_test/0, ping_repeated_test/0, connect_to_bad_port_returns_connect_error_test/0, set_get_roundtrip_test/0, set_overwrites_existing_value_test/0, get_missing_returns_none_test/0, empty_value_roundtrip_test/0, binary_value_with_nulls_test/0, large_value_4kib_roundtrip_test/0, delete_existing_returns_true_test/0, delete_missing_returns_false_test/0, delete_idempotent_after_first_call_test/0, mget_mixed_returns_order_preserved_test/0, mget_all_missing_returns_all_none_test/0, mget_empty_list_returns_empty_test/0, vector_create_drop_test/0, vector_set_get_roundtrip_test/0, vector_get_missing_returns_none_test/0, vector_delete_existing_returns_true_test/0, vector_search_self_returns_top_hit_test/0, vector_search_returns_k_in_descending_score_test/0, vector_search_on_missing_index_surfaces_server_error_test/0, vindex_list_only_test_owned_when_clean_test/0, vindex_list_reports_created_indexes_test/0, shards_returns_at_least_one_row_test/0, vector_create_duplicate_surfaces_error_test/0, ping_after_set_and_delete_keeps_connection_alive_test/0, multiple_set_get_cycles_are_stable_test/0]).

-if(?OTP_RELEASE >= 27).
-define(MODULEDOC(Str), -moduledoc(Str)).
-define(DOC(Str), -doc(Str)).
-else.
-define(MODULEDOC(Str), -compile([])).
-define(DOC(Str), -compile([])).
-endif.

?MODULEDOC(
    " Gleam integration tests.\n"
    "\n"
    " These tests require a running skeg-server. Export SKEG_TEST_PORT\n"
    " before running `gleam test`:\n"
    "\n"
    "    SKEG_TEST_PORT=7400 gleam test\n"
    "\n"
    " When SKEG_TEST_PORT is not set the suite no-ops (gleeunit lacks a\n"
    " \"skip\" primitive; each test guards with `with_socket`).\n"
).

-file("test/skeg_client_test.gleam", 28).
-spec range_loop(integer(), list(integer())) -> list(integer()).
range_loop(I, Acc) ->
    case I < 0 of
        true ->
            Acc;

        false ->
            range_loop(I - 1, [I | Acc])
    end.

-file("test/skeg_client_test.gleam", 24).
?DOC(
    " Helper: 0..n-1 as a list. Lets us avoid depending on `list.range`,\n"
    " which is not exposed in every gleam_stdlib version this project may\n"
    " build against.\n"
).
-spec range(integer()) -> list(integer()).
range(N) ->
    range_loop(N - 1, []).

-file("test/skeg_client_test.gleam", 35).
-spec main() -> nil.
main() ->
    gleeunit:main().

-file("test/skeg_client_test.gleam", 42).
-spec server_port() -> {ok, integer()} | {error, nil}.
server_port() ->
    case skeg_client_ffi:get_env(
        gleam_stdlib:identity(<<"SKEG_TEST_PORT"/utf8>>)
    ) of
        {ok, Raw} ->
            case gleam@bit_array:to_string(Raw) of
                {ok, S} ->
                    gleam_stdlib:parse_int(S);

                {error, _} ->
                    {error, nil}
            end;

        {error, _} ->
            {error, nil}
    end.

-file("test/skeg_client_test.gleam", 53).
-spec with_socket(fun((skeg_client@binary:socket()) -> nil)) -> nil.
with_socket(Continuation) ->
    case server_port() of
        {ok, Port} ->
            Socket@1 = case skeg_client@binary:connect(
                <<"127.0.0.1"/utf8>>,
                Port
            ) of
                {ok, Socket} -> Socket;
                _assert_fail ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"with_socket"/utf8>>,
                                line => 56,
                                value => _assert_fail,
                                start => 1371,
                                'end' => 1428,
                                pattern_start => 1382,
                                pattern_end => 1392})
            end,
            Continuation(Socket@1),
            _ = skeg_client@binary:close(Socket@1),
            nil;

        {error, _} ->
            nil
    end.

-file("test/skeg_client_test.gleam", 67).
-spec ping_test() -> nil.
ping_test() ->
    with_socket(
        fun(Socket) ->
            case skeg_client@binary:ping(Socket) of
                {ok, nil} -> nil;
                _assert_fail ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"ping_test"/utf8>>,
                                line => 69,
                                value => _assert_fail,
                                start => 1760,
                                'end' => 1800,
                                pattern_start => 1771,
                                pattern_end => 1778})
            end,
            nil
        end
    ).

-file("test/skeg_client_test.gleam", 74).
-spec ping_repeated_test() -> nil.
ping_repeated_test() ->
    with_socket(
        fun(Socket) ->
            _pipe = range(50),
            gleam@list:each(
                _pipe,
                fun(_) ->
                    case skeg_client@binary:ping(Socket) of
                        {ok, nil} -> nil;
                        _assert_fail ->
                            erlang:error(#{gleam_error => let_assert,
                                        message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                        file => <<?FILEPATH/utf8>>,
                                        module => <<"skeg_client_test"/utf8>>,
                                        function => <<"ping_repeated_test"/utf8>>,
                                        line => 78,
                                        value => _assert_fail,
                                        start => 1919,
                                        'end' => 1959,
                                        pattern_start => 1930,
                                        pattern_end => 1937})
                    end,
                    nil
                end
            ),
            nil
        end
    ).

-file("test/skeg_client_test.gleam", 85).
-spec connect_to_bad_port_returns_connect_error_test() -> nil.
connect_to_bad_port_returns_connect_error_test() ->
    case skeg_client@binary:connect(<<"127.0.0.1"/utf8>>, 1) of
        {ok, _} ->
            gleeunit@should:fail();

        {error, {connect_error, _}} ->
            nil;

        {error, _} ->
            gleeunit@should:fail()
    end.

-file("test/skeg_client_test.gleam", 97).
-spec set_get_roundtrip_test() -> nil.
set_get_roundtrip_test() ->
    with_socket(
        fun(Socket) ->
            Key = gleam_stdlib:identity(<<"gleam-test-key"/utf8>>),
            Value = gleam_stdlib:identity(<<"gleam-test-value"/utf8>>),
            case skeg_client@binary:set(Socket, Key, Value) of
                {ok, nil} -> nil;
                _assert_fail ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"set_get_roundtrip_test"/utf8>>,
                                line => 101,
                                value => _assert_fail,
                                start => 2690,
                                'end' => 2741,
                                pattern_start => 2701,
                                pattern_end => 2708})
            end,
            Got@1 = case skeg_client@binary:get(Socket, Key) of
                {ok, {some, Got}} -> Got;
                _assert_fail@1 ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"set_get_roundtrip_test"/utf8>>,
                                line => 102,
                                value => _assert_fail@1,
                                start => 2746,
                                'end' => 2796,
                                pattern_start => 2757,
                                pattern_end => 2770})
            end,
            gleeunit@should:equal(Got@1, Value)
        end
    ).

-file("test/skeg_client_test.gleam", 107).
-spec set_overwrites_existing_value_test() -> nil.
set_overwrites_existing_value_test() ->
    with_socket(
        fun(Socket) ->
            Key = gleam_stdlib:identity(<<"gleam-overwrite"/utf8>>),
            case skeg_client@binary:set(
                Socket,
                Key,
                gleam_stdlib:identity(<<"first"/utf8>>)
            ) of
                {ok, nil} -> nil;
                _assert_fail ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"set_overwrites_existing_value_test"/utf8>>,
                                line => 110,
                                value => _assert_fail,
                                start => 2966,
                                'end' => 3042,
                                pattern_start => 2977,
                                pattern_end => 2984})
            end,
            case skeg_client@binary:set(
                Socket,
                Key,
                gleam_stdlib:identity(<<"second"/utf8>>)
            ) of
                {ok, nil} -> nil;
                _assert_fail@1 ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"set_overwrites_existing_value_test"/utf8>>,
                                line => 111,
                                value => _assert_fail@1,
                                start => 3047,
                                'end' => 3130,
                                pattern_start => 3058,
                                pattern_end => 3065})
            end,
            Got@1 = case skeg_client@binary:get(Socket, Key) of
                {ok, {some, Got}} -> Got;
                _assert_fail@2 ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"set_overwrites_existing_value_test"/utf8>>,
                                line => 113,
                                value => _assert_fail@2,
                                start => 3135,
                                'end' => 3185,
                                pattern_start => 3146,
                                pattern_end => 3159})
            end,
            gleeunit@should:equal(
                Got@1,
                gleam_stdlib:identity(<<"second"/utf8>>)
            )
        end
    ).

-file("test/skeg_client_test.gleam", 118).
-spec get_missing_returns_none_test() -> nil.
get_missing_returns_none_test() ->
    with_socket(
        fun(Socket) ->
            Key = gleam_stdlib:identity(
                <<"gleam-key-that-does-not-exist-12345"/utf8>>
            ),
            case skeg_client@binary:get(Socket, Key) of
                {ok, none} -> nil;
                _assert_fail ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"get_missing_returns_none_test"/utf8>>,
                                line => 121,
                                value => _assert_fail,
                                start => 3396,
                                'end' => 3441,
                                pattern_start => 3407,
                                pattern_end => 3415})
            end,
            nil
        end
    ).

-file("test/skeg_client_test.gleam", 126).
-spec empty_value_roundtrip_test() -> nil.
empty_value_roundtrip_test() ->
    with_socket(
        fun(Socket) ->
            Key = gleam_stdlib:identity(<<"gleam-empty-val"/utf8>>),
            case skeg_client@binary:set(Socket, Key, <<>>) of
                {ok, nil} -> nil;
                _assert_fail ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"empty_value_roundtrip_test"/utf8>>,
                                line => 129,
                                value => _assert_fail,
                                start => 3582,
                                'end' => 3632,
                                pattern_start => 3593,
                                pattern_end => 3600})
            end,
            Got@1 = case skeg_client@binary:get(Socket, Key) of
                {ok, {some, Got}} -> Got;
                _assert_fail@1 ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"empty_value_roundtrip_test"/utf8>>,
                                line => 130,
                                value => _assert_fail@1,
                                start => 3637,
                                'end' => 3687,
                                pattern_start => 3648,
                                pattern_end => 3661})
            end,
            gleeunit@should:equal(Got@1, <<>>)
        end
    ).

-file("test/skeg_client_test.gleam", 135).
-spec binary_value_with_nulls_test() -> nil.
binary_value_with_nulls_test() ->
    with_socket(
        fun(Socket) ->
            Key = gleam_stdlib:identity(<<"gleam-bin"/utf8>>),
            Value = <<16#00, 16#01, 16#FF, 16#42, 16#00>>,
            case skeg_client@binary:set(Socket, Key, Value) of
                {ok, nil} -> nil;
                _assert_fail ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"binary_value_with_nulls_test"/utf8>>,
                                line => 139,
                                value => _assert_fail,
                                start => 3893,
                                'end' => 3944,
                                pattern_start => 3904,
                                pattern_end => 3911})
            end,
            Got@1 = case skeg_client@binary:get(Socket, Key) of
                {ok, {some, Got}} -> Got;
                _assert_fail@1 ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"binary_value_with_nulls_test"/utf8>>,
                                line => 140,
                                value => _assert_fail@1,
                                start => 3949,
                                'end' => 3999,
                                pattern_start => 3960,
                                pattern_end => 3973})
            end,
            gleeunit@should:equal(Got@1, Value)
        end
    ).

-file("test/skeg_client_test.gleam", 145).
-spec large_value_4kib_roundtrip_test() -> nil.
large_value_4kib_roundtrip_test() ->
    with_socket(
        fun(Socket) ->
            Value = begin
                _pipe = range(4096),
                gleam@list:fold(
                    _pipe,
                    <<>>,
                    fun(Acc, I) ->
                        Byte = case I rem 256 of
                            N ->
                                N
                        end,
                        gleam@bit_array:append(Acc, <<Byte:8>>)
                    end
                )
            end,
            Key = gleam_stdlib:identity(<<"gleam-4kib"/utf8>>),
            case skeg_client@binary:set(Socket, Key, Value) of
                {ok, nil} -> nil;
                _assert_fail ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"large_value_4kib_roundtrip_test"/utf8>>,
                                line => 157,
                                value => _assert_fail,
                                start => 4415,
                                'end' => 4466,
                                pattern_start => 4426,
                                pattern_end => 4433})
            end,
            Got@1 = case skeg_client@binary:get(Socket, Key) of
                {ok, {some, Got}} -> Got;
                _assert_fail@1 ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"large_value_4kib_roundtrip_test"/utf8>>,
                                line => 158,
                                value => _assert_fail@1,
                                start => 4471,
                                'end' => 4521,
                                pattern_start => 4482,
                                pattern_end => 4495})
            end,
            gleeunit@should:equal(Got@1, Value)
        end
    ).

-file("test/skeg_client_test.gleam", 165).
-spec delete_existing_returns_true_test() -> nil.
delete_existing_returns_true_test() ->
    with_socket(
        fun(Socket) ->
            Key = gleam_stdlib:identity(<<"gleam-to-delete"/utf8>>),
            case skeg_client@binary:set(
                Socket,
                Key,
                gleam_stdlib:identity(<<"x"/utf8>>)
            ) of
                {ok, nil} -> nil;
                _assert_fail ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"delete_existing_returns_true_test"/utf8>>,
                                line => 168,
                                value => _assert_fail,
                                start => 4886,
                                'end' => 4958,
                                pattern_start => 4897,
                                pattern_end => 4904})
            end,
            case skeg_client@binary:delete(Socket, Key) of
                {ok, true} -> nil;
                _assert_fail@1 ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"delete_existing_returns_true_test"/utf8>>,
                                line => 169,
                                value => _assert_fail@1,
                                start => 4963,
                                'end' => 5011,
                                pattern_start => 4974,
                                pattern_end => 4982})
            end,
            case skeg_client@binary:get(Socket, Key) of
                {ok, none} -> nil;
                _assert_fail@2 ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"delete_existing_returns_true_test"/utf8>>,
                                line => 170,
                                value => _assert_fail@2,
                                start => 5016,
                                'end' => 5061,
                                pattern_start => 5027,
                                pattern_end => 5035})
            end,
            nil
        end
    ).

-file("test/skeg_client_test.gleam", 175).
-spec delete_missing_returns_false_test() -> nil.
delete_missing_returns_false_test() ->
    with_socket(
        fun(Socket) ->
            Key = gleam_stdlib:identity(<<"gleam-never-existed-xyz"/utf8>>),
            case skeg_client@binary:delete(Socket, Key) of
                {ok, false} -> nil;
                _assert_fail ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"delete_missing_returns_false_test"/utf8>>,
                                line => 178,
                                value => _assert_fail,
                                start => 5217,
                                'end' => 5266,
                                pattern_start => 5228,
                                pattern_end => 5237})
            end,
            nil
        end
    ).

-file("test/skeg_client_test.gleam", 183).
-spec delete_idempotent_after_first_call_test() -> nil.
delete_idempotent_after_first_call_test() ->
    with_socket(
        fun(Socket) ->
            Key = gleam_stdlib:identity(<<"gleam-del-twice"/utf8>>),
            case skeg_client@binary:set(
                Socket,
                Key,
                gleam_stdlib:identity(<<"x"/utf8>>)
            ) of
                {ok, nil} -> nil;
                _assert_fail ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"delete_idempotent_after_first_call_test"/utf8>>,
                                line => 186,
                                value => _assert_fail,
                                start => 5420,
                                'end' => 5492,
                                pattern_start => 5431,
                                pattern_end => 5438})
            end,
            case skeg_client@binary:delete(Socket, Key) of
                {ok, true} -> nil;
                _assert_fail@1 ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"delete_idempotent_after_first_call_test"/utf8>>,
                                line => 187,
                                value => _assert_fail@1,
                                start => 5497,
                                'end' => 5545,
                                pattern_start => 5508,
                                pattern_end => 5516})
            end,
            case skeg_client@binary:delete(Socket, Key) of
                {ok, false} -> nil;
                _assert_fail@2 ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"delete_idempotent_after_first_call_test"/utf8>>,
                                line => 188,
                                value => _assert_fail@2,
                                start => 5550,
                                'end' => 5599,
                                pattern_start => 5561,
                                pattern_end => 5570})
            end,
            nil
        end
    ).

-file("test/skeg_client_test.gleam", 195).
-spec mget_mixed_returns_order_preserved_test() -> nil.
mget_mixed_returns_order_preserved_test() ->
    with_socket(
        fun(Socket) ->
            case skeg_client@binary:set(
                Socket,
                gleam_stdlib:identity(<<"gm-a"/utf8>>),
                gleam_stdlib:identity(<<"av"/utf8>>)
            ) of
                {ok, nil} -> nil;
                _assert_fail ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"mget_mixed_returns_order_preserved_test"/utf8>>,
                                line => 197,
                                value => _assert_fail,
                                start => 5898,
                                'end' => 6036,
                                pattern_start => 5909,
                                pattern_end => 5916})
            end,
            case skeg_client@binary:set(
                Socket,
                gleam_stdlib:identity(<<"gm-c"/utf8>>),
                gleam_stdlib:identity(<<"cv"/utf8>>)
            ) of
                {ok, nil} -> nil;
                _assert_fail@1 ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"mget_mixed_returns_order_preserved_test"/utf8>>,
                                line => 203,
                                value => _assert_fail@1,
                                start => 6041,
                                'end' => 6179,
                                pattern_start => 6052,
                                pattern_end => 6059})
            end,
            Items@1 = case skeg_client@binary:mget(
                Socket,
                [gleam_stdlib:identity(<<"gm-a"/utf8>>),
                    gleam_stdlib:identity(<<"gm-b-missing"/utf8>>),
                    gleam_stdlib:identity(<<"gm-c"/utf8>>)]
            ) of
                {ok, Items} -> Items;
                _assert_fail@2 ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"mget_mixed_returns_order_preserved_test"/utf8>>,
                                line => 209,
                                value => _assert_fail@2,
                                start => 6184,
                                'end' => 6368,
                                pattern_start => 6195,
                                pattern_end => 6204})
            end,
            case Items@1 of
                [{some, _}, none, {some, _}] ->
                    nil;

                _ ->
                    gleeunit@should:fail()
            end
        end
    ).

-file("test/skeg_client_test.gleam", 222).
-spec mget_all_missing_returns_all_none_test() -> nil.
mget_all_missing_returns_all_none_test() ->
    with_socket(
        fun(Socket) ->
            Items@1 = case skeg_client@binary:mget(
                Socket,
                [gleam_stdlib:identity(<<"gm-none-a"/utf8>>),
                    gleam_stdlib:identity(<<"gm-none-b"/utf8>>)]
            ) of
                {ok, Items} -> Items;
                _assert_fail ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"mget_all_missing_returns_all_none_test"/utf8>>,
                                line => 224,
                                value => _assert_fail,
                                start => 6544,
                                'end' => 6691,
                                pattern_start => 6555,
                                pattern_end => 6564})
            end,
            case Items@1 of
                [none, none] ->
                    nil;

                _ ->
                    gleeunit@should:fail()
            end
        end
    ).

-file("test/skeg_client_test.gleam", 236).
-spec mget_empty_list_returns_empty_test() -> nil.
mget_empty_list_returns_empty_test() ->
    with_socket(
        fun(Socket) ->
            Items@1 = case skeg_client@binary:mget(Socket, []) of
                {ok, Items} -> Items;
                _assert_fail ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"mget_empty_list_returns_empty_test"/utf8>>,
                                line => 238,
                                value => _assert_fail,
                                start => 6851,
                                'end' => 6897,
                                pattern_start => 6862,
                                pattern_end => 6871})
            end,
            gleeunit@should:equal(erlang:length(Items@1), 0)
        end
    ).

-file("test/skeg_client_test.gleam", 245).
-spec vector_create_drop_test() -> nil.
vector_create_drop_test() ->
    with_socket(
        fun(Socket) ->
            case skeg_client@binary:vindex_create(
                Socket,
                <<"gltest-"/utf8, "cd-test"/utf8>>,
                4,
                kind_f32,
                backend_flat
            ) of
                {ok, nil} -> nil;
                _assert_fail ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"vector_create_drop_test"/utf8>>,
                                line => 247,
                                value => _assert_fail,
                                start => 7206,
                                'end' => 7375,
                                pattern_start => 7217,
                                pattern_end => 7224})
            end,
            case skeg_client@binary:vindex_drop(
                Socket,
                <<"gltest-"/utf8, "cd-test"/utf8>>
            ) of
                {ok, nil} -> nil;
                _assert_fail@1 ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"vector_create_drop_test"/utf8>>,
                                line => 255,
                                value => _assert_fail@1,
                                start => 7380,
                                'end' => 7453,
                                pattern_start => 7391,
                                pattern_end => 7398})
            end,
            nil
        end
    ).

-file("test/skeg_client_test.gleam", 260).
-spec vector_set_get_roundtrip_test() -> nil.
vector_set_get_roundtrip_test() ->
    with_socket(
        fun(Socket) ->
            Name = <<"gltest-"/utf8, "vrt"/utf8>>,
            V = [0.1, 0.2, 0.3, 0.4],
            case skeg_client@binary:vindex_create(
                Socket,
                Name,
                4,
                kind_f32,
                backend_flat
            ) of
                {ok, nil} -> nil;
                _assert_fail ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"vector_set_get_roundtrip_test"/utf8>>,
                                line => 264,
                                value => _assert_fail,
                                start => 7611,
                                'end' => 7711,
                                pattern_start => 7622,
                                pattern_end => 7629})
            end,
            case skeg_client@binary:vset(Socket, Name, 7, V) of
                {ok, nil} -> nil;
                _assert_fail@1 ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"vector_set_get_roundtrip_test"/utf8>>,
                                line => 266,
                                value => _assert_fail@1,
                                start => 7716,
                                'end' => 7768,
                                pattern_start => 7727,
                                pattern_end => 7734})
            end,
            Got@1 = case skeg_client@binary:vget(Socket, Name, 7) of
                {ok, {some, Got}} -> Got;
                _assert_fail@2 ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"vector_set_get_roundtrip_test"/utf8>>,
                                line => 267,
                                value => _assert_fail@2,
                                start => 7773,
                                'end' => 7828,
                                pattern_start => 7784,
                                pattern_end => 7797})
            end,
            gleeunit@should:equal(erlang:length(Got@1), 4),
            _ = skeg_client@binary:vindex_drop(Socket, Name),
            nil
        end
    ).

-file("test/skeg_client_test.gleam", 274).
-spec vector_get_missing_returns_none_test() -> nil.
vector_get_missing_returns_none_test() ->
    with_socket(
        fun(Socket) ->
            Name = <<"gltest-"/utf8, "vmiss"/utf8>>,
            case skeg_client@binary:vindex_create(
                Socket,
                Name,
                4,
                kind_f32,
                backend_flat
            ) of
                {ok, nil} -> nil;
                _assert_fail ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"vector_get_missing_returns_none_test"/utf8>>,
                                line => 277,
                                value => _assert_fail,
                                start => 8045,
                                'end' => 8145,
                                pattern_start => 8056,
                                pattern_end => 8063})
            end,
            case skeg_client@binary:vget(Socket, Name, 9999) of
                {ok, none} -> nil;
                _assert_fail@1 ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"vector_get_missing_returns_none_test"/utf8>>,
                                line => 279,
                                value => _assert_fail@1,
                                start => 8150,
                                'end' => 8203,
                                pattern_start => 8161,
                                pattern_end => 8169})
            end,
            _ = skeg_client@binary:vindex_drop(Socket, Name),
            nil
        end
    ).

-file("test/skeg_client_test.gleam", 285).
-spec vector_delete_existing_returns_true_test() -> nil.
vector_delete_existing_returns_true_test() ->
    with_socket(
        fun(Socket) ->
            Name = <<"gltest-"/utf8, "vdel"/utf8>>,
            case skeg_client@binary:vindex_create(
                Socket,
                Name,
                4,
                kind_f32,
                backend_flat
            ) of
                {ok, nil} -> nil;
                _assert_fail ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"vector_delete_existing_returns_true_test"/utf8>>,
                                line => 288,
                                value => _assert_fail,
                                start => 8385,
                                'end' => 8485,
                                pattern_start => 8396,
                                pattern_end => 8403})
            end,
            case skeg_client@binary:vset(Socket, Name, 1, [0.1, 0.2, 0.3, 0.4]) of
                {ok, nil} -> nil;
                _assert_fail@1 ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"vector_delete_existing_returns_true_test"/utf8>>,
                                line => 290,
                                value => _assert_fail@1,
                                start => 8490,
                                'end' => 8561,
                                pattern_start => 8501,
                                pattern_end => 8508})
            end,
            case skeg_client@binary:vdel(Socket, Name, 1) of
                {ok, true} -> nil;
                _assert_fail@2 ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"vector_delete_existing_returns_true_test"/utf8>>,
                                line => 291,
                                value => _assert_fail@2,
                                start => 8566,
                                'end' => 8616,
                                pattern_start => 8577,
                                pattern_end => 8585})
            end,
            case skeg_client@binary:vget(Socket, Name, 1) of
                {ok, none} -> nil;
                _assert_fail@3 ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"vector_delete_existing_returns_true_test"/utf8>>,
                                line => 292,
                                value => _assert_fail@3,
                                start => 8621,
                                'end' => 8671,
                                pattern_start => 8632,
                                pattern_end => 8640})
            end,
            _ = skeg_client@binary:vindex_drop(Socket, Name),
            nil
        end
    ).

-file("test/skeg_client_test.gleam", 298).
-spec vector_search_self_returns_top_hit_test() -> nil.
vector_search_self_returns_top_hit_test() ->
    with_socket(
        fun(Socket) ->
            Name = <<"gltest-"/utf8, "vsearch"/utf8>>,
            V = [0.5, 0.5, 0.5, 0.5],
            case skeg_client@binary:vindex_create(
                Socket,
                Name,
                4,
                kind_f32,
                backend_flat
            ) of
                {ok, nil} -> nil;
                _assert_fail ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"vector_search_self_returns_top_hit_test"/utf8>>,
                                line => 302,
                                value => _assert_fail,
                                start => 8888,
                                'end' => 8988,
                                pattern_start => 8899,
                                pattern_end => 8906})
            end,
            case skeg_client@binary:vset(Socket, Name, 42, V) of
                {ok, nil} -> nil;
                _assert_fail@1 ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"vector_search_self_returns_top_hit_test"/utf8>>,
                                line => 304,
                                value => _assert_fail@1,
                                start => 8993,
                                'end' => 9046,
                                pattern_start => 9004,
                                pattern_end => 9011})
            end,
            Hits@1 = case skeg_client@binary:vsearch(Socket, Name, V, 1) of
                {ok, Hits} -> Hits;
                _assert_fail@2 ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"vector_search_self_returns_top_hit_test"/utf8>>,
                                line => 305,
                                value => _assert_fail@2,
                                start => 9051,
                                'end' => 9107,
                                pattern_start => 9062,
                                pattern_end => 9070})
            end,
            case Hits@1 of
                [Hit] ->
                    gleeunit@should:equal(erlang:element(2, Hit), 42);

                _ ->
                    gleeunit@should:fail()
            end,
            _ = skeg_client@binary:vindex_drop(Socket, Name),
            nil
        end
    ).

-file("test/skeg_client_test.gleam", 315).
-spec vector_search_returns_k_in_descending_score_test() -> nil.
vector_search_returns_k_in_descending_score_test() ->
    with_socket(
        fun(Socket) ->
            Name = <<"gltest-"/utf8, "vsearch-k"/utf8>>,
            case skeg_client@binary:vindex_create(
                Socket,
                Name,
                4,
                kind_f32,
                backend_flat
            ) of
                {ok, nil} -> nil;
                _assert_fail ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"vector_search_returns_k_in_descending_score_test"/utf8>>,
                                line => 318,
                                value => _assert_fail,
                                start => 9389,
                                'end' => 9489,
                                pattern_start => 9400,
                                pattern_end => 9407})
            end,
            _pipe = range(10),
            gleam@list:each(
                _pipe,
                fun(I) ->
                    Id = I + 1,
                    F = erlang:float(Id),
                    case skeg_client@binary:vset(
                        Socket,
                        Name,
                        Id,
                        [F, F / 2.0, F / 3.0, F / 4.0]
                    ) of
                        {ok, nil} -> nil;
                        _assert_fail@1 ->
                            erlang:error(#{gleam_error => let_assert,
                                        message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                        file => <<?FILEPATH/utf8>>,
                                        module => <<"skeg_client_test"/utf8>>,
                                        function => <<"vector_search_returns_k_in_descending_score_test"/utf8>>,
                                        line => 324,
                                        value => _assert_fail@1,
                                        start => 9587,
                                        'end' => 9680,
                                        pattern_start => 9598,
                                        pattern_end => 9605})
                    end,
                    nil
                end
            ),
            Hits@1 = case skeg_client@binary:vsearch(
                Socket,
                Name,
                [5.0, 2.5, 1.667, 1.25],
                5
            ) of
                {ok, Hits} -> Hits;
                _assert_fail@2 ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"vector_search_returns_k_in_descending_score_test"/utf8>>,
                                line => 328,
                                value => _assert_fail@2,
                                start => 9702,
                                'end' => 9786,
                                pattern_start => 9713,
                                pattern_end => 9721})
            end,
            gleeunit@should:equal(erlang:length(Hits@1), 5),
            case Hits@1 of
                [A, B, C, D, E] ->
                    gleeunit@should:be_true(
                        erlang:element(3, A) >= (erlang:element(3, B) - 0.000001)
                    ),
                    gleeunit@should:be_true(
                        erlang:element(3, B) >= (erlang:element(3, C) - 0.000001)
                    ),
                    gleeunit@should:be_true(
                        erlang:element(3, C) >= (erlang:element(3, D) - 0.000001)
                    ),
                    gleeunit@should:be_true(
                        erlang:element(3, D) >= (erlang:element(3, E) - 0.000001)
                    );

                _ ->
                    gleeunit@should:fail()
            end,
            _ = skeg_client@binary:vindex_drop(Socket, Name),
            nil
        end
    ).

-file("test/skeg_client_test.gleam", 346).
-spec vector_search_on_missing_index_surfaces_server_error_test() -> nil.
vector_search_on_missing_index_surfaces_server_error_test() ->
    with_socket(
        fun(Socket) ->
            case skeg_client@binary:vsearch(
                Socket,
                <<"gleam-nonexistent-index"/utf8>>,
                [+0.0],
                1
            ) of
                {ok, _} ->
                    gleeunit@should:fail();

                {error, {server_error, _, _}} ->
                    nil;

                {error, _} ->
                    gleeunit@should:fail()
            end,
            case skeg_client@binary:ping(Socket) of
                {ok, nil} -> nil;
                _assert_fail ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"vector_search_on_missing_index_surfaces_server_error_test"/utf8>>,
                                line => 354,
                                value => _assert_fail,
                                start => 10582,
                                'end' => 10622,
                                pattern_start => 10593,
                                pattern_end => 10600})
            end,
            nil
        end
    ).

-file("test/skeg_client_test.gleam", 368).
?DOC(" Drop only the VINDEXes this test suite owns (prefix-matched).\n").
-spec cleanup_test_indexes(skeg_client@binary:socket()) -> nil.
cleanup_test_indexes(Socket) ->
    Existing@1 = case skeg_client@binary:vindex_list(Socket) of
        {ok, Existing} -> Existing;
        _assert_fail ->
            erlang:error(#{gleam_error => let_assert,
                        message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                        file => <<?FILEPATH/utf8>>,
                        module => <<"skeg_client_test"/utf8>>,
                        function => <<"cleanup_test_indexes"/utf8>>,
                        line => 369,
                        value => _assert_fail,
                        start => 11199,
                        'end' => 11251,
                        pattern_start => 11210,
                        pattern_end => 11222})
    end,
    gleam@list:each(
        Existing@1,
        fun(V) ->
            case gleam_stdlib:string_starts_with(
                erlang:element(2, V),
                <<"gltest-"/utf8>>
            ) of
                true ->
                    _ = skeg_client@binary:vindex_drop(
                        Socket,
                        erlang:element(2, V)
                    ),
                    nil;

                false ->
                    nil
            end
        end
    ).

-file("test/skeg_client_test.gleam", 381).
-spec vindex_list_only_test_owned_when_clean_test() -> nil.
vindex_list_only_test_owned_when_clean_test() ->
    with_socket(
        fun(Socket) ->
            cleanup_test_indexes(Socket),
            Rows@1 = case skeg_client@binary:vindex_list(Socket) of
                {ok, Rows} -> Rows;
                _assert_fail ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"vindex_list_only_test_owned_when_clean_test"/utf8>>,
                                line => 384,
                                value => _assert_fail,
                                start => 11572,
                                'end' => 11620,
                                pattern_start => 11583,
                                pattern_end => 11591})
            end,
            Owned = gleam@list:filter(
                Rows@1,
                fun(V) ->
                    gleam_stdlib:string_starts_with(
                        erlang:element(2, V),
                        <<"gltest-"/utf8>>
                    )
                end
            ),
            gleeunit@should:equal(erlang:length(Owned), 0)
        end
    ).

-file("test/skeg_client_test.gleam", 391).
-spec vindex_list_reports_created_indexes_test() -> nil.
vindex_list_reports_created_indexes_test() ->
    with_socket(
        fun(Socket) ->
            cleanup_test_indexes(Socket),
            case skeg_client@binary:vindex_create(
                Socket,
                <<"gltest-"/utf8, "vl-flat"/utf8>>,
                4,
                kind_f32,
                backend_flat
            ) of
                {ok, nil} -> nil;
                _assert_fail ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"vindex_list_reports_created_indexes_test"/utf8>>,
                                line => 394,
                                value => _assert_fail,
                                start => 11876,
                                'end' => 12045,
                                pattern_start => 11887,
                                pattern_end => 11894})
            end,
            case skeg_client@binary:vindex_create(
                Socket,
                <<"gltest-"/utf8, "vl-disk"/utf8>>,
                8,
                kind_int8,
                backend_disk_vamana
            ) of
                {ok, nil} -> nil;
                _assert_fail@1 ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"vindex_list_reports_created_indexes_test"/utf8>>,
                                line => 402,
                                value => _assert_fail@1,
                                start => 12050,
                                'end' => 12226,
                                pattern_start => 12061,
                                pattern_end => 12068})
            end,
            Rows@1 = case skeg_client@binary:vindex_list(Socket) of
                {ok, Rows} -> Rows;
                _assert_fail@2 ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"vindex_list_reports_created_indexes_test"/utf8>>,
                                line => 410,
                                value => _assert_fail@2,
                                start => 12231,
                                'end' => 12279,
                                pattern_start => 12242,
                                pattern_end => 12250})
            end,
            Owned = gleam@list:filter(
                Rows@1,
                fun(V) ->
                    gleam_stdlib:string_starts_with(
                        erlang:element(2, V),
                        <<"gltest-"/utf8>>
                    )
                end
            ),
            gleeunit@should:equal(erlang:length(Owned), 2),
            case Owned of
                [A, B] ->
                    gleeunit@should:equal(
                        erlang:element(2, A),
                        <<"gltest-"/utf8, "vl-disk"/utf8>>
                    ),
                    gleeunit@should:equal(erlang:element(3, A), 8),
                    gleeunit@should:equal(erlang:element(5, A), 1),
                    gleeunit@should:equal(
                        erlang:element(2, B),
                        <<"gltest-"/utf8, "vl-flat"/utf8>>
                    ),
                    gleeunit@should:equal(erlang:element(3, B), 4),
                    gleeunit@should:equal(erlang:element(5, B), 0);

                _ ->
                    gleeunit@should:fail()
            end,
            _ = skeg_client@binary:vindex_drop(
                Socket,
                <<"gltest-"/utf8, "vl-flat"/utf8>>
            ),
            _ = skeg_client@binary:vindex_drop(
                Socket,
                <<"gltest-"/utf8, "vl-disk"/utf8>>
            ),
            nil
        end
    ).

-file("test/skeg_client_test.gleam", 432).
-spec shards_returns_at_least_one_row_test() -> nil.
shards_returns_at_least_one_row_test() ->
    with_socket(
        fun(Socket) ->
            Rows@1 = case skeg_client@binary:shards(Socket) of
                {ok, Rows} -> Rows;
                _assert_fail ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"shards_returns_at_least_one_row_test"/utf8>>,
                                line => 434,
                                value => _assert_fail,
                                start => 13029,
                                'end' => 13072,
                                pattern_start => 13040,
                                pattern_end => 13048})
            end,
            gleeunit@should:be_true(erlang:length(Rows@1) >= 1),
            gleam@list:each(
                Rows@1,
                fun(R) ->
                    gleeunit@should:be_true(erlang:element(6, R) > 0),
                    nil
                end
            )
        end
    ).

-file("test/skeg_client_test.gleam", 444).
-spec vector_create_duplicate_surfaces_error_test() -> nil.
vector_create_duplicate_surfaces_error_test() ->
    with_socket(
        fun(Socket) ->
            Name = <<"gltest-"/utf8, "vdup"/utf8>>,
            case skeg_client@binary:vindex_create(
                Socket,
                Name,
                4,
                kind_f32,
                backend_flat
            ) of
                {ok, nil} -> nil;
                _assert_fail ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"vector_create_duplicate_surfaces_error_test"/utf8>>,
                                line => 447,
                                value => _assert_fail,
                                start => 13399,
                                'end' => 13499,
                                pattern_start => 13410,
                                pattern_end => 13417})
            end,
            case skeg_client@binary:vindex_create(
                Socket,
                Name,
                4,
                kind_f32,
                backend_flat
            ) of
                {ok, _} ->
                    gleeunit@should:fail();

                {error, {server_error, _, _}} ->
                    nil;

                {error, _} ->
                    gleeunit@should:fail()
            end,
            _ = skeg_client@binary:vindex_drop(Socket, Name),
            nil
        end
    ).

-file("test/skeg_client_test.gleam", 463).
-spec ping_after_set_and_delete_keeps_connection_alive_test() -> nil.
ping_after_set_and_delete_keeps_connection_alive_test() ->
    with_socket(
        fun(Socket) ->
            Key = gleam_stdlib:identity(<<"gleam-lifecycle"/utf8>>),
            case skeg_client@binary:set(
                Socket,
                Key,
                gleam_stdlib:identity(<<"v"/utf8>>)
            ) of
                {ok, nil} -> nil;
                _assert_fail ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"ping_after_set_and_delete_keeps_connection_alive_test"/utf8>>,
                                line => 466,
                                value => _assert_fail,
                                start => 14089,
                                'end' => 14161,
                                pattern_start => 14100,
                                pattern_end => 14107})
            end,
            case skeg_client@binary:delete(Socket, Key) of
                {ok, true} -> nil;
                _assert_fail@1 ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"ping_after_set_and_delete_keeps_connection_alive_test"/utf8>>,
                                line => 467,
                                value => _assert_fail@1,
                                start => 14166,
                                'end' => 14214,
                                pattern_start => 14177,
                                pattern_end => 14185})
            end,
            case skeg_client@binary:ping(Socket) of
                {ok, nil} -> nil;
                _assert_fail@2 ->
                    erlang:error(#{gleam_error => let_assert,
                                message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                file => <<?FILEPATH/utf8>>,
                                module => <<"skeg_client_test"/utf8>>,
                                function => <<"ping_after_set_and_delete_keeps_connection_alive_test"/utf8>>,
                                line => 468,
                                value => _assert_fail@2,
                                start => 14219,
                                'end' => 14259,
                                pattern_start => 14230,
                                pattern_end => 14237})
            end,
            nil
        end
    ).

-file("test/skeg_client_test.gleam", 473).
-spec multiple_set_get_cycles_are_stable_test() -> nil.
multiple_set_get_cycles_are_stable_test() ->
    with_socket(
        fun(Socket) ->
            _pipe = range(50),
            gleam@list:each(
                _pipe,
                fun(I) ->
                    K = gleam_stdlib:identity(
                        <<"cycle-"/utf8, (erlang:integer_to_binary(I))/binary>>
                    ),
                    V = gleam_stdlib:identity(
                        <<"v-"/utf8, (erlang:integer_to_binary(I))/binary>>
                    ),
                    case skeg_client@binary:set(Socket, K, V) of
                        {ok, nil} -> nil;
                        _assert_fail ->
                            erlang:error(#{gleam_error => let_assert,
                                        message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                        file => <<?FILEPATH/utf8>>,
                                        module => <<"skeg_client_test"/utf8>>,
                                        function => <<"multiple_set_get_cycles_are_stable_test"/utf8>>,
                                        line => 479,
                                        value => _assert_fail,
                                        start => 14527,
                                        'end' => 14572,
                                        pattern_start => 14538,
                                        pattern_end => 14545})
                    end,
                    Got@1 = case skeg_client@binary:get(Socket, K) of
                        {ok, {some, Got}} -> Got;
                        _assert_fail@1 ->
                            erlang:error(#{gleam_error => let_assert,
                                        message => <<"Pattern match failed, no pattern matched the value."/utf8>>,
                                        file => <<?FILEPATH/utf8>>,
                                        module => <<"skeg_client_test"/utf8>>,
                                        function => <<"multiple_set_get_cycles_are_stable_test"/utf8>>,
                                        line => 480,
                                        value => _assert_fail@1,
                                        start => 14579,
                                        'end' => 14627,
                                        pattern_start => 14590,
                                        pattern_end => 14603})
                    end,
                    gleeunit@should:equal(Got@1, V),
                    nil
                end
            ),
            nil
        end
    ).
