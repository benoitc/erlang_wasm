-module(wasi3_testsuite_runner).
-moduledoc """
Runs the official WASI 0.3 tests, `tests/rust/testsuite/wasm32-wasip3/` of
the wasi-testsuite checkout, the way its own runner does
(`test-runner/wasi_test_runner/test_suite_runner.py`) with wasmtime.

A case is a component and, beside it, an optional JSON spec. A legacy spec
(`args`, `env`, `root`, `exit_code`, `stdout`, `stderr`) is a run, the reads
it names and a wait; no spec is a run and a wait for 0. Any other spec is a
list of operations, done in order:

- `run` starts the guest: a `wasi:cli/command` through
  `wasi_preview3:run_command/3`, with its stdout and stderr read as they are
  written and its stdin fed as `write` operations come; a `wasi:http/service`
  behind `wasi_http_listener`. `root` is the guest's `/`, writable, and the
  arguments start with the program's name, as wasmtime gives them.
- `read` takes as many bytes as its payload from stdout or stderr and compares
  them; `write` feeds stdin; `wait` closes stdin and compares the exit code
  (a service stopped by `kill` exits 0, as `wasmtime serve` does on SIGINT).
- `connect` reads `host:port` from the guest's stdout and connects, `send`
  and `recv` use that connection.
- `request` sends an HTTP request to the service and checks the status, the
  headers it names and the body; `servers` are the HTTP servers a client test
  calls, their addresses given as `HTTP_SERVER_<NAME>`.

The network is granted as wasmtime's `inherit-network` grants it: any
address, TCP and UDP, and name lookup.
""".

-export([dir/0, cases/0, run_case/1]).

-define(READ_TIMEOUT, 30000).
-define(WAIT_TIMEOUT, 120000).

-doc "The directory of the 0.3 cases, whether or not it exists.".
-spec dir() -> file:filename_all().
dir() ->
    filename:join([wasi_testsuite_runner:suite_dir(), "tests", "rust",
                   "testsuite", "wasm32-wasip3"]).

-doc "Every case, by name.".
-spec cases() -> [binary()].
cases() ->
    lists:sort([list_to_binary(filename:basename(F, ".wasm"))
                || F <- filelib:wildcard(filename:join(dir(), "*.wasm"))]).

-doc """
Run one case in a process of its own. `ok`, or the first failure.
""".
-spec run_case(binary()) -> ok | {failed, term()}.
run_case(Name) ->
    Self = self(),
    Ref = make_ref(),
    {Pid, Mon} = spawn_monitor(fun() -> Self ! {Ref, execute(Name)} end),
    receive
        {Ref, Result} ->
            demonitor(Mon, [flush]),
            Result;
        {'DOWN', Mon, process, Pid, Why} ->
            {failed, {runner_died, Why}}
    end.

%%% ------------------------------------------------------------- the case ---

execute(Name) ->
    {ok, Bin} = file:read_file(filename:join(dir(), <<Name/binary, ".wasm">>)),
    Spec = spec(Name),
    {Addrs, Servers} = servers(maps:get(servers, Spec, [])),
    St = #{name => Name, bin => Bin, world => maps:get(world, Spec),
           addrs => Addrs, sockets => #{}, out => <<>>, err => <<>>},
    try
        ops(maps:get(operations, Spec), St)
    catch
        throw:{failed, Why} -> {failed, Why}
    after
        [wasi3_endpoint_server:stop(S) || S <- Servers]
    end.

ops([], St) ->
    finish(St);
ops([Op | Rest], St) ->
    ops(Rest, op(Op, St)).

%% Whatever the spec left running is stopped, and a run that was never waited
%% for is a failure, as upstream's cleanup reports it.
finish(#{listener := L}) ->
    ok = wasi_http_listener:stop(L),
    {failed, not_waited};
finish(#{runner := _}) ->
    {failed, not_waited};
finish(_) ->
    ok.

op(#{<<"type">> := <<"run">>} = Op, #{world := <<"wasi:http/service">>} = St) ->
    Self = self(),
    %% What the service writes, as `wasmtime serve -Scli' shows it.
    Opts = (run_opts(Op, St))#{stdout => fun(B) -> Self ! {out, B}, ok end,
                               stderr => fun(B) -> Self ! {err, B}, ok end},
    {ok, L} = wasi_http_listener:start(#{component => maps:get(bin, St),
                                         serve_opts => Opts}),
    St#{listener => L};
op(#{<<"type">> := <<"run">>} = Op, St) ->
    Self = self(),
    Feeder = spawn_link(fun() -> feeder(queue:new(), false) end),
    Stdin = fun(_Want) ->
                    Feeder ! {want, self()},
                    receive
                        {stdin, B} -> {ok, B};
                        stdin_eof -> eof
                    end
            end,
    Opts = (run_opts(Op, St))#{stdout => fun(B) -> Self ! {out, B}, ok end,
                               stderr => fun(B) -> Self ! {err, B}, ok end},
    Bin = maps:get(bin, St),
    Runner = spawn_link(fun() ->
                            Self ! {done, wasi_preview3:run_command(Bin, Stdin,
                                                                    Opts)}
                        end),
    St#{runner => Runner, feeder => Feeder, root => root(Op)};
op(#{<<"type">> := <<"read">>} = Op, St) ->
    Id = maps:get(<<"id">>, Op, <<"stdout">>),
    Want = maps:get(<<"payload">>, Op, <<>>),
    {Got, St1} = take(Id, byte_size(Want), St),
    Got =:= Want orelse throw({failed, {read, Id, Want, Got}}),
    St1;
op(#{<<"type">> := <<"write">>} = Op, #{feeder := Feeder} = St) ->
    Feeder ! {data, maps:get(<<"payload">>, Op, <<>>)},
    St;
op(#{<<"type">> := <<"wait">>} = Op, St) ->
    Want = maps:get(<<"exit_code">>, Op, 0),
    {Code, St1} = wait(St),
    Code =:= Want orelse throw({failed, {exit_code, Want, Code,
                                         maps:get(out, St1),
                                         maps:get(err, St1)}}),
    St1;
op(#{<<"type">> := <<"connect">>} = Op, St) ->
    {Line, St1} = line(St),
    [Host, Port] = binary:split(string:trim(Line), <<":">>),
    case gen_tcp:connect(binary_to_list(Host), binary_to_integer(Port),
                         [binary, {active, false}], 10000) of
        {ok, S} ->
            Id = maps:get(<<"id">>, Op, <<"server">>),
            St1#{sockets := (maps:get(sockets, St1))#{Id => S}};
        {error, Why} ->
            throw({failed, {connect, Line, Why}})
    end;
op(#{<<"type">> := <<"send">>, <<"id">> := Id} = Op, St) ->
    ok = gen_tcp:send(maps:get(Id, maps:get(sockets, St)),
                      maps:get(<<"payload">>, Op, <<>>)),
    St;
op(#{<<"type">> := <<"recv">>, <<"id">> := Id} = Op, St) ->
    Want = maps:get(<<"payload">>, Op, <<>>),
    case gen_tcp:recv(maps:get(Id, maps:get(sockets, St)), byte_size(Want),
                      ?READ_TIMEOUT) of
        {ok, Want} -> St;
        Other -> throw({failed, {recv, Id, Want, Other}})
    end;
op(#{<<"type">> := <<"request">>} = Op, #{listener := L} = St) ->
    try request(wasi_http_listener:address(L), Op) of
        ok -> St
    catch
        throw:{failed, Why} ->
            St1 = drain(St),
            throw({failed, {Why, {stderr, maps:get(err, St1)}}})
    end;
op(#{<<"type">> := <<"kill">>}, #{listener := L} = St) ->
    ok = wasi_http_listener:stop(L),
    (maps:remove(listener, St))#{stopped => true};
op(Op, _St) ->
    throw({failed, {unsupported_operation, Op}}).

run_opts(Op, St) ->
    Name = maps:get(name, St),
    Args = [<<Name/binary, ".wasm">> | maps:get(<<"args">>, Op, [])],
    Env = maps:to_list(maps:get(<<"env">>, Op, #{})) ++ maps:get(addrs, St),
    Mounts = case root(Op) of
                 none -> [];
                 Root -> [{<<"/">>, Root, true}]
             end,
    %% Compiled where it runs, not through the module cache, whose load rate
    %% a suite of 55 components would pass, as the other WASI suites do.
    #{args => Args, env => Env, preopens => Mounts, network => grant(),
      compile => true}.

root(Op) ->
    case maps:find(<<"root">>, Op) of
        {ok, Root} -> filename:join(dir(), Root);
        error -> none
    end.

grant() ->
    All = [{P, A, any} || P <- [tcp, udp], A <- [~"0.0.0.0/0", ~"::/0"]],
    #{connect => All, listen => All, resolve => allow}.

%%% ---------------------------------------------------------------- stdio ---

%% Stdin's bytes as `write' operations give them, until `wait' closes it.
feeder(Q, Closed) ->
    receive
        {data, B} ->
            feeder(queue:in(B, Q), Closed);
        eof ->
            feeder(Q, true);
        {want, From} ->
            case queue:out(Q) of
                {{value, B}, Q1} ->
                    From ! {stdin, B},
                    feeder(Q1, Closed);
                {empty, _} when Closed ->
                    From ! stdin_eof,
                    feeder(Q, Closed);
                {empty, _} ->
                    receive
                        {data, B} -> From ! {stdin, B}, feeder(Q, Closed);
                        eof -> From ! stdin_eof, feeder(Q, true)
                    end
            end
    end.

%% `N' bytes of stdout or stderr, waiting for them to be written.
take(Id, N, St) ->
    Key = stream_key(Id),
    Buf = gather(Key, N, maps:get(Key, St)),
    case Buf of
        <<Got:N/binary, Rest/binary>> -> {Got, St#{Key := Rest}};
        _ -> throw({failed, {read_timeout, Id, Buf}})
    end.

stream_key(<<"stdout">>) -> out;
stream_key(<<"stderr">>) -> err.

gather(_Key, N, Buf) when byte_size(Buf) >= N ->
    Buf;
gather(Key, N, Buf) ->
    receive
        {Key, B} -> gather(Key, N, <<Buf/binary, B/binary>>)
    after ?READ_TIMEOUT ->
        Buf
    end.

%% One line of stdout, waiting for it to be written.
line(St) ->
    line(St, maps:get(out, St)).

line(St, Buf) ->
    case binary:split(Buf, <<"\n">>) of
        [Line, Rest] ->
            {Line, St#{out := Rest}};
        [_] ->
            receive
                {out, B} -> line(St, <<Buf/binary, B/binary>>)
            after ?READ_TIMEOUT ->
                throw({failed, {no_line, Buf}})
            end
    end.

%% The exit code, with the output written up to it.
wait(#{stopped := true} = St) ->
    {0, St};
wait(#{feeder := Feeder} = St) ->
    Feeder ! eof,
    receive
        {done, Result} ->
            St1 = drain(maps:without([runner, feeder], St)),
            cleanup(St),
            case Result of
                {ok, #{exit_code := Code}} -> {Code, St1};
                {error, E} ->
                    Err = maps:get(err, St1),
                    throw({failed, {run_error, E, {stderr, Err}}})
            end
    after ?WAIT_TIMEOUT ->
        throw({failed, wait_timeout})
    end.

drain(St) ->
    receive
        {out, B} -> drain(St#{out := <<(maps:get(out, St))/binary, B/binary>>});
        {err, B} -> drain(St#{err := <<(maps:get(err, St))/binary, B/binary>>})
    after 0 ->
        St
    end.

cleanup(#{root := none}) -> ok;
cleanup(#{root := Root}) ->
    _ = wasi_testsuite_runner:cleanup(unicode:characters_to_list(Root)),
    ok;
cleanup(_) -> ok.

%%% ----------------------------------------------------------------- http ---

request(Address, Op) ->
    {ok, _} = application:ensure_all_started(inets),
    Method = method(maps:get(<<"method">>, Op, <<"GET">>)),
    Url = binary_to_list(<<(base(Address))/binary,
                           (maps:get(<<"path">>, Op, <<"/">>))/binary>>),
    Headers = [{binary_to_list(K), binary_to_list(V)}
               || {K, V} <- maps:to_list(maps:get(<<"headers">>, Op, #{}))],
    %% A method that carries a body takes one, empty or not, as `httpc'
    %% requires; the others carry one only when the spec gives it.
    Req = case {maps:get(<<"body">>, Op, <<>>), Method} of
              {<<>>, M} when M =/= post, M =/= put, M =/= patch ->
                  {Url, Headers};
              {Body, _} ->
                  {Url, Headers, "application/octet-stream", Body}
          end,
    Want = maps:get(<<"response">>, Op, #{}),
    case httpc:request(Method, Req, [{timeout, 10000}, {autoredirect, false}],
                       [{body_format, binary}]) of
        {ok, {{_, Status, _}, RespHeaders, RespBody}} ->
            check_response(Want, Status, RespHeaders, RespBody);
        {error, Why} ->
            throw({failed, {request, Why}})
    end.

check_response(Want, Status, Headers, Body) ->
    WantStatus = maps:get(<<"status">>, Want, 200),
    Status =:= WantStatus orelse throw({failed, {status, WantStatus, Status}}),
    [case proplists:get_value(string:lowercase(binary_to_list(N)), Headers) of
         V when V =:= undefined -> throw({failed, {missing_header, N}});
         V -> list_to_binary(V) =:= Expected
                  orelse throw({failed, {header, N, Expected, V}})
     end || {N, Expected} <- maps:to_list(maps:get(<<"headers">>, Want, #{}))],
    WantBody = maps:get(<<"body">>, Want, <<>>),
    Body =:= WantBody orelse throw({failed, {body, WantBody, Body}}),
    ok.

base(<<"http", _/binary>> = Address) -> Address;
base(Address) -> <<"http://", Address/binary>>.

method(<<"GET">>) -> get;
method(<<"POST">>) -> post;
method(<<"PUT">>) -> put;
method(<<"DELETE">>) -> delete;
method(<<"PATCH">>) -> patch;
method(<<"HEAD">>) -> head;
method(<<"OPTIONS">>) -> options.

%%% ----------------------------------------------------------------- spec ---

%% The spec as operations, upstream's two forms made one.
spec(Name) ->
    Path = filename:join(dir(), <<Name/binary, ".json">>),
    case file:read_file(Path) of
        {ok, Json} -> from_json(json:decode(Json));
        {error, enoent} -> #{world => <<"wasi:cli/command">>,
                             operations => [#{<<"type">> => <<"run">>},
                                            #{<<"type">> => <<"wait">>}]}
    end.

from_json(#{<<"operations">> := Ops} = J) ->
    #{world => maps:get(<<"world">>, J, <<"wasi:cli/command">>),
      servers => maps:get(<<"servers">>, J, []),
      operations => Ops};
from_json(J) ->
    Run = (maps:with([<<"args">>, <<"env">>, <<"root">>], J))#{
            <<"type">> => <<"run">>},
    Reads = [#{<<"type">> => <<"read">>, <<"id">> => Id, <<"payload">> => P}
             || Id <- [<<"stdout">>, <<"stderr">>],
                {ok, P} <- [maps:find(Id, J)]],
    Wait = #{<<"type">> => <<"wait">>,
             <<"exit_code">> => maps:get(<<"exit_code">>, J, 0)},
    #{world => <<"wasi:cli/command">>, operations => [Run | Reads] ++ [Wait]}.

%% Each server a spec asks for, and the `HTTP_SERVER_<NAME>' variables naming
%% them.
servers(Specs) ->
    Started = [{N, wasi3_endpoint_server:start(S)}
               || #{<<"name">> := N} = S <- Specs],
    {[{<<"HTTP_SERVER_", (string:uppercase(N))/binary>>, Addr}
      || {N, {Addr, _}} <- Started],
     [Stop || {_, {_, Stop}} <- Started]}.
