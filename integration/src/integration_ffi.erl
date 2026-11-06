%% Process, file and manifest primitives for the integration runner.
-module(integration_ffi).
-export([
    getenv/1, read_manifest/1, sha256_file/1, private_dir/1, write_private/2,
    read_file/1, run/3, spawn_server/3, stop_server/2, run_case/1,
    monotonic_ms/0, sleep/1, halt/1, new_cell/1, get_cell/1, set_cell/2,
    delete_tree/1, copy_file/2
]).

getenv(Name) ->
    case os:getenv(binary_to_list(Name)) of
        false -> {error, nil};
        Value -> {ok, unicode:characters_to_binary(Value)}
    end.

%% {ok, {BinaryPath, Sha256, SourceCommit, SourceDirty}} from a schema 1
%% server or CLI manifest.
read_manifest(Path) ->
    try
        {ok, Bin} = file:read_file(Path),
        #{<<"schema">> := 1,
          <<"binary_path">> := Binary,
          <<"binary_sha256">> := Sha,
          <<"source_commit">> := Commit,
          <<"source_dirty">> := Dirty} = json:decode(Bin),
        true = is_boolean(Dirty),
        {ok, {Binary, Sha, Commit, Dirty}}
    catch
        _:Reason -> {error, iolist_to_binary(io_lib:format("~s: ~p", [Path, Reason]))}
    end.

sha256_file(Path) ->
    case file:read_file(Path) of
        {ok, Bin} -> {ok, binary:encode_hex(crypto:hash(sha256, Bin), lowercase)};
        {error, Reason} -> {error, iolist_to_binary(io_lib:format("~s: ~p", [Path, Reason]))}
    end.

%% A new directory readable only by its owner.
private_dir(Prefix) ->
    Base = case os:getenv("TMPDIR") of false -> "/tmp"; T -> T end,
    Name = io_lib:format("~s~b-~b", [Prefix, os:system_time(microsecond), erlang:unique_integer([positive])]),
    Dir = filename:join(Base, lists:flatten(Name)),
    ok = file:make_dir(Dir),
    ok = file:change_mode(Dir, 8#700),
    unicode:characters_to_binary(Dir).

%% Writes a file readable only by its owner, as the CLI requires for
%% password files.
write_private(Path, Bytes) ->
    ok = file:write_file(Path, <<>>),
    ok = file:change_mode(Path, 8#600),
    ok = file:write_file(Path, Bytes),
    nil.

read_file(Path) ->
    case file:read_file(Path) of
        {ok, Bin} -> {ok, Bin};
        {error, _} -> {error, nil}
    end.

%% Runs a command to completion and returns {ExitStatus, Output}.
run(Exe, Args, Timeout) ->
    Port = open_port({spawn_executable, binary_to_list(Exe)},
                     [{args, [binary_to_list(A) || A <- Args]}, exit_status,
                      stderr_to_stdout, binary, {cd, "/"}]),
    collect(Port, [], erlang:monotonic_time(millisecond) + Timeout).

collect(Port, Acc, Deadline) ->
    Left = max(Deadline - erlang:monotonic_time(millisecond), 0),
    receive
        {Port, {data, Data}} -> collect(Port, [Acc, Data], Deadline);
        {Port, {exit_status, Status}} -> {ok, {Status, iolist_to_binary(Acc)}}
    after Left ->
        {os_pid, Pid} = erlang:port_info(Port, os_pid),
        os:cmd("kill -KILL " ++ integer_to_list(Pid)),
        {error, <<"timed out">>}
    end.

%% Starts the server with its output appended to `Log` and the environment
%% variables in `Env` set. Inherited SKEG_* variables are removed, so only
%% the runner decides the server's configuration. Returns the port and the
%% OS pid.
spawn_server(Exe, Args, {Log, Env}) ->
    Script = "exec \"$0\" \"$@\" >>\"$SKEG_RUNNER_LOG\" 2>&1",
    Inherited = [{Name, false} || Var <- os:getenv(),
                                  [Name | _] <- [string:split(Var, "=")],
                                  lists:prefix("SKEG_", Name)],
    Set = [{binary_to_list(K), binary_to_list(V)} || {K, V} <- Env],
    Port = open_port({spawn_executable, "/bin/sh"},
                     [{args, ["-c", Script, binary_to_list(Exe) | [binary_to_list(A) || A <- Args]]},
                      {env, Inherited ++ [{"SKEG_RUNNER_LOG", binary_to_list(Log)} | Set]},
                      exit_status, binary]),
    {os_pid, Pid} = erlang:port_info(Port, os_pid),
    {Port, Pid}.

%% Sends SIGTERM and waits `Grace` ms for the server to exit. The stop is
%% clean only when the server exits by itself with status 0 after SIGTERM.
%% Otherwise it is SIGKILLed if still running, and the error names what
%% happened: an exit status other than 0, a server that had already exited
%% before the stop, or one that ignored SIGTERM.
stop_server({Port, Pid}, Grace) ->
    case erlang:port_info(Port) of
        undefined ->
            receive
                {Port, {exit_status, Status}} ->
                    {error, iolist_to_binary(io_lib:format("server had already exited with status ~b", [Status]))}
            after 0 ->
                {error, <<"server had already exited, status unknown">>}
            end;
        _ ->
            os:cmd("kill -TERM " ++ integer_to_list(Pid)),
            receive
                {Port, {exit_status, 0}} -> {ok, nil};
                {Port, {exit_status, Status}} ->
                    {error, iolist_to_binary(io_lib:format("server exited with status ~b after SIGTERM", [Status]))}
            after Grace ->
                os:cmd("kill -KILL " ++ integer_to_list(Pid)),
                receive {Port, {exit_status, _}} -> ok after Grace -> ok end,
                {error, iolist_to_binary(io_lib:format("server still running ~b ms after SIGTERM; SIGKILLed", [Grace]))}
            end
    end.

%% Runs a test case, turning a panic or failed assertion into an error.
run_case(Fun) ->
    try Fun() of
        _ -> {ok, nil}
    catch
        Class:Reason -> {error, iolist_to_binary(io_lib:format("~p: ~p", [Class, Reason]))}
    end.

monotonic_ms() -> erlang:monotonic_time(millisecond).

sleep(Ms) -> timer:sleep(Ms), nil.

halt(Code) -> erlang:halt(Code).

%% A mutable value private to the calling process.
new_cell(Value) ->
    Ref = make_ref(),
    put(Ref, Value),
    Ref.

get_cell(Ref) -> get(Ref).

set_cell(Ref, Value) ->
    put(Ref, Value),
    nil.

delete_tree(Path) ->
    _ = file:del_dir_r(Path),
    nil.

copy_file(From, To) ->
    case file:copy(From, To) of
        {ok, _} -> nil;
        {error, _} -> nil
    end.
