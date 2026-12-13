#!/usr/bin/env escript
%% Measurement only. QuickJS running realbench's script on one side.
%%
%%   qjs.escript time QJS.wasm SIDE UNIT N
%%       SIDE engine | interp | compiled (UNIT is read for compiled only);
%%       one warm _start, then N _starts, each on a fresh instance in a fresh
%%       process; prints each in microseconds and the minimum. Every run's
%%       output is checked against the value the script must print.
%% Run with ERL_LIBS pointing at the tree under test.
-mode(compile).

main(["time", Wasm, Side, Unit, N]) ->
    {ok, _} = application:ensure_all_started(wasm),
    logger:set_primary_config(level, error),
    {ok, H} = wasm:load_file(Wasm),
    Opts = opts(Side, Unit),
    count(true),
    start(H, Opts),
    L0 = load(),
    Ts = [element(1, timer:tc(fun() -> start(H, Opts) end))
          || _ <- lists:seq(1, list_to_integer(N))],
    io:format("side ~s~nload start ~s~nload end ~s~nruns ~w~nmin ~b~n"
              "engine ~s~ncounts ~p~n",
              [Side, L0, load(), Ts, lists:min(Ts), engine(H, Side),
               wasm_jit:counts()]),
    halt().

opts("engine", _) -> #{execution => native};
opts("interp", _) -> #{memory_opts => #{0 => #{kind => native}}};
opts("compiled", Unit) ->
    ok = wasm:preload(Unit),
    #{compile => true, memory_opts => #{0 => #{kind => native}}}.

%% For the engine side: entered, and the module loaded into it whole.
engine(H, "engine") ->
    {wasm_module, Hash} = H,
    {call_count, Starts} = erlang:trace_info({wasm_mem_nif, vm_start, 8},
                                             call_count),
    Code = case wasm_store:vm_code({sha256, Hash}) of
               {ok, _, _} -> loaded;
               Other -> Other
           end,
    (Starts > 0 andalso Code =:= loaded) orelse
        error({not_in_engine, Starts, Code}),
    io_lib:format("entered ~b code ~p", [Starts, Code]);
engine(_, _) -> "n/a".

count(On) ->
    {module, _} = code:ensure_loaded(wasm_mem_nif),
    _ = erlang:trace_pattern({wasm_mem_nif, vm_start, 8}, On, [call_count]),
    ok.

start(H, Opts) ->
    in_proc(fun() ->
                    Self = self(),
                    {ok, I} = wasm:instantiate(H, imports(Self), Opts),
                    {ok, _} = wasm:call(I, ~"_start", []),
                    ok = wasm:destroy(I),
                    Out = output(<<>>),
                    Out =:= expected() orelse error({wrong_output, Out})
            end).

output(Acc) ->
    receive {qjs_out, B} -> output(<<Acc/binary, B/binary>>)
    after 0 -> Acc
    end.

%% What the script prints: `a' is an int32 after each step, `^' takes
%% both sides to int32 and `>>>' takes `a' to uint32.
expected() ->
    <<(integer_to_binary(js(0, 0)))/binary, "\n">>.

js(30000, A) -> A;
js(I, A) -> js(I + 1, int32(int32(A + I * 3) bxor ((A band 16#FFFFFFFF) bsr 7))).

int32(X) ->
    U = X band 16#FFFFFFFF,
    if U >= 16#80000000 -> U - 16#100000000; true -> U end.

in_proc(F) ->
    {Pid, Ref} = spawn_monitor(fun() -> exit({done, F()}) end),
    receive {'DOWN', Ref, process, Pid, {done, R}} -> R;
            {'DOWN', Ref, process, Pid, Why} -> error(Why)
    end.

load() -> string:trim(os:cmd("sysctl -n vm.loadavg")).

imports(Out) ->
    Dir = "/tmp/wasm-realbench",
    ok = filelib:ensure_path(Dir),
    ok = file:write_file(filename:join(Dir, "bench.js"),
                         <<"var a=0; for (var i=0;i<30000;i++) "
                           "{ a=(a+i*3)^(a>>>7); } print(a);">>),
    wasi_preview1:imports(
      #{args => [~"qjs", ~"/s/bench.js"], env => #{},
        dirs => [{~"/s", Dir, read}],
        clocks => [monotonic, realtime], random => strong,
        stdout => fun(B) -> Out ! {qjs_out, iolist_to_binary(B)}, ok end,
        stderr => fun(_) -> ok end}).
