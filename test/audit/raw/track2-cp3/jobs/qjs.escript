#!/usr/bin/env escript
%% Measurement only. QuickJS running realbench's script on one side.
%%
%%   qjs.escript time QJS.wasm SIDE UNIT N
%%       SIDE engine | interp | compiled (UNIT is read for compiled only);
%%       one warm _start, then N _starts, each on a fresh instance in a fresh
%%       process; prints each in microseconds and the minimum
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
                    {ok, I} = wasm:instantiate(H, imports(), Opts),
                    {ok, _} = wasm:call(I, ~"_start", []),
                    ok = wasm:destroy(I)
            end).

in_proc(F) ->
    {Pid, Ref} = spawn_monitor(fun() -> exit({done, F()}) end),
    receive {'DOWN', Ref, process, Pid, {done, R}} -> R;
            {'DOWN', Ref, process, Pid, Why} -> error(Why)
    end.

load() -> string:trim(os:cmd("sysctl -n vm.loadavg")).

imports() ->
    Dir = "/tmp/wasm-realbench",
    ok = filelib:ensure_path(Dir),
    ok = file:write_file(filename:join(Dir, "bench.js"),
                         <<"var a=0; for (var i=0;i<30000;i++) "
                           "{ a=(a+i*3)^(a>>>7); } print(a);">>),
    wasi_preview1:imports(
      #{args => [~"qjs", ~"/s/bench.js"], env => #{},
        dirs => [{~"/s", Dir, read}],
        clocks => [monotonic, realtime], random => strong,
        stdout => fun(_) -> ok end, stderr => fun(_) -> ok end}).
