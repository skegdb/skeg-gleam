%% Erlang FFI for skeg_client.
%%
%% Wraps gen_tcp into a tiny synchronous API that Gleam can call without
%% pulling in glisten or another high-level socket library. Keeping the
%% surface narrow makes the binding portable across BEAM versions.

-module(skeg_client_ffi).

-export([
    tcp_connect/2,
    tcp_send/2,
    tcp_recv/2,
    tcp_close/1,
    get_env/1,
    connect/3,
    send/3,
    recv/2,
    poll/1,
    close/1,
    hand_over/2,
    monotonic_ms/0
]).

%% Read an OS environment variable. Returns {ok, Value :: binary()} or
%% {error, nil} so the Gleam side can pattern-match on `Result(BitArray, Nil)`.
get_env(Name) when is_binary(Name) ->
    case os:getenv(binary_to_list(Name)) of
        false -> {error, nil};
        Value -> {ok, list_to_binary(Value)}
    end.

%% Open a TCP connection to Host:Port. Returns {ok, Socket} | {error, Reason}.
%% Socket is in `binary` mode with `packet` raw and 5s timeout default.
tcp_connect(Host, Port) when is_binary(Host), is_integer(Port) ->
    HostList = binary_to_list(Host),
    Opts = [binary, {active, false}, {packet, raw}, {nodelay, true}],
    case gen_tcp:connect(HostList, Port, Opts, 5000) of
        {ok, Sock} -> {ok, Sock};
        {error, Reason} -> {error, format_reason(Reason)}
    end.

%% Send a binary blob on the socket.
tcp_send(Socket, Data) when is_binary(Data) ->
    case gen_tcp:send(Socket, Data) of
        ok -> {ok, nil};
        {error, Reason} -> {error, format_reason(Reason)}
    end.

%% Receive exactly `N` bytes. Blocks until N bytes arrive or the peer closes.
tcp_recv(Socket, N) when is_integer(N), N >= 0 ->
    case gen_tcp:recv(Socket, N, 5000) of
        {ok, Bin} -> {ok, Bin};
        {error, Reason} -> {error, format_reason(Reason)}
    end.

tcp_close(Socket) ->
    gen_tcp:close(Socket),
    {ok, nil}.

format_reason(Reason) when is_atom(Reason) ->
    atom_to_binary(Reason, utf8);
format_reason(Reason) ->
    iolist_to_binary(io_lib:format("~p", [Reason])).

%% Connection primitives for `skeg_client/connection`.
%%
%% Every call takes an explicit timeout in milliseconds, derived by the caller
%% from one deadline for the whole request. Errors are returned as
%% `timed_out`, `closed` or `{failed, Reason}`.

connect(Host, Port, Timeout) when is_binary(Host), is_integer(Port) ->
    Opts = [binary, {active, false}, {packet, raw}, {nodelay, true},
            {send_timeout, Timeout}, {send_timeout_close, true}],
    case gen_tcp:connect(binary_to_list(Host), Port, Opts, Timeout) of
        {ok, Socket} -> {ok, Socket};
        {error, Reason} -> {error, format_reason(Reason)}
    end.

send(Socket, Data, Timeout) ->
    case inet:setopts(Socket, [{send_timeout, Timeout}]) of
        ok ->
            case gen_tcp:send(Socket, Data) of
                ok -> {ok, nil};
                {error, Reason} -> {error, transport_error(Reason)}
            end;
        {error, Reason} ->
            {error, transport_error(Reason)}
    end.

%% Returns whatever bytes are available, waiting at most `Timeout` ms.
recv(Socket, Timeout) ->
    case gen_tcp:recv(Socket, 0, Timeout) of
        {ok, Data} -> {ok, Data};
        {error, Reason} -> {error, transport_error(Reason)}
    end.

%% Reports, without waiting, whether the peer has sent bytes or closed.
poll(Socket) ->
    case gen_tcp:recv(Socket, 0, 0) of
        {ok, _} -> pending_data;
        {error, timeout} -> idle;
        {error, _} -> peer_gone
    end.

close(Socket) ->
    gen_tcp:close(Socket),
    nil.

%% Makes `Pid` the owner of `Socket`: the socket closes when `Pid` exits.
hand_over(Socket, Pid) ->
    case gen_tcp:controlling_process(Socket, Pid) of
        ok -> {ok, nil};
        {error, Reason} -> {error, format_reason(Reason)}
    end.

monotonic_ms() ->
    erlang:monotonic_time(millisecond).

transport_error(timeout) -> timed_out;
transport_error(closed) -> closed;
transport_error(Reason) -> {failed, format_reason(Reason)}.
