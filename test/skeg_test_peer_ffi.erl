%% A scripted TCP server for connection tests. It accepts one client and runs
%% the steps it was given in order, recording the first step that fails.
-module(skeg_test_peer_ffi).
-export([start/1, outcome/2, closed_port/0]).

start(Steps) ->
    Parent = self(),
    Ref = make_ref(),
    Pid = spawn(fun() ->
        {ok, Listen} = gen_tcp:listen(0, [binary, {active, false}, {packet, raw},
                                          {reuseaddr, true}, {ip, {127, 0, 0, 1}}]),
        {ok, Port} = inet:port(Listen),
        Parent ! {Ref, Port},
        Result = case gen_tcp:accept(Listen, 5000) of
            {ok, Socket} -> run(Socket, Steps);
            {error, Reason} -> {error, describe("accept", Reason)}
        end,
        receive {outcome, From, Tag} -> From ! {Tag, Result} end
    end),
    receive {Ref, Port} -> {Port, Pid} after 5000 -> erlang:error(peer_start_timeout) end.

outcome(Pid, Timeout) ->
    Tag = make_ref(),
    Pid ! {outcome, self(), Tag},
    receive {Tag, Result} -> Result after Timeout -> {error, <<"peer did not finish">>} end.

run(_Socket, []) ->
    {ok, nil};
run(Socket, [Step | Rest]) ->
    case step(Socket, Step) of
        ok -> run(Socket, Rest);
        {error, _} = Error -> Error
    end.

step(Socket, {expect, Bytes}) ->
    case gen_tcp:recv(Socket, byte_size(Bytes), 5000) of
        {ok, Bytes} -> ok;
        {ok, Other} -> {error, iolist_to_binary(io_lib:format("expected ~p, got ~p", [Bytes, Other]))};
        {error, Reason} -> {error, describe("expect", Reason)}
    end;
step(Socket, {send, Bytes}) ->
    case gen_tcp:send(Socket, Bytes) of
        ok -> ok;
        {error, Reason} -> {error, describe("send", Reason)}
    end;
step(_Socket, {pause, Ms}) ->
    timer:sleep(Ms),
    ok;
step(Socket, {respond, Length, Reply}) ->
    case gen_tcp:recv(Socket, Length, 5000) of
        {ok, Request} -> step(Socket, {send, Reply(Request)});
        {error, Reason} -> {error, describe("respond", Reason)}
    end;
step(Socket, {expect_silence, Ms}) ->
    case gen_tcp:recv(Socket, 0, Ms) of
        {error, timeout} -> ok;
        {ok, Data} -> {error, iolist_to_binary(io_lib:format("expected silence, got ~p", [Data]))};
        {error, Reason} -> {error, describe("expect_silence", Reason)}
    end;
step(Socket, expect_closed) ->
    case gen_tcp:recv(Socket, 0, 5000) of
        {error, closed} -> ok;
        {ok, Data} -> {error, iolist_to_binary(io_lib:format("expected close, got ~p", [Data]))};
        {error, Reason} -> {error, describe("expect_closed", Reason)}
    end;
step(Socket, close) ->
    gen_tcp:close(Socket),
    ok.

describe(Step, Reason) ->
    iolist_to_binary(io_lib:format("~s: ~p", [Step, Reason])).

closed_port() ->
    {ok, Listen} = gen_tcp:listen(0, [{ip, {127, 0, 0, 1}}]),
    {ok, Port} = inet:port(Listen),
    gen_tcp:close(Listen),
    Port.
