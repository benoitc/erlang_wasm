#!/usr/bin/env escript
%% Measurement only. QuickJS running realbench's script.
%%
%%   qjs.escript hot QJS.wasm OUT.hot
%%       the functions the tier compiles for the script (compiled_functions)
%%   qjs.escript dyn QJS.wasm KIND UNIT OUT.term
%%       preload UNIT, one warm _start, then one under call_count
%%   qjs.escript time QJS.wasm KIND UNIT N
%%       preload UNIT, one warm _start, then N _starts, each in a fresh
%%       process; prints each in microseconds
%% Run with ERL_LIBS pointing at the tree under test.
-mode(compile).

main(["hot", Wasm, Out]) ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, H} = wasm:load_file(Wasm),
    Opts = #{compile => true, compile_after => 1},
    in_proc(fun() ->
                    {ok, I} = wasm:instantiate(H, imports(), Opts),
                    {ok, _} = wasm:call(I, ~"_start", []),
                    {ok, J} = wasm:instantiate(H, imports(), Opts),
                    ok = wasm_jit:await(J, 900000)
            end),
    {ok, Fs} = wasm_jit:compiled_functions(H),
    ok = file:write_file(Out, [[integer_to_list(F), $\n] || F <- Fs]),
    io:format("~b functions~n", [length(Fs)]),
    halt();
main(["dyn", Wasm, Kind, Unit, Out]) ->
    mark_init(),
    {H, Opts} = setup(Wasm, Kind, Unit),
    warm(H, Opts),
    Units = units(Wasm),
    mark_reset(),
    Local = [{wasm_mem_nif, '_', '_'} | [{U, '_', '_'} || U <- Units]],
    Global = [{wasm_exec, '_', '_'}, {bsa_mark, '_', '_'}],
    [erlang:trace_pattern(P, true, [local, call_count]) || P <- Local],
    [erlang:trace_pattern(P, true, [local, call_count]) || P <- Global],
    {T, _} = timer:tc(fun() -> start(H, Opts) end),
    Marks = mark_dump(),
    Mods = [wasm_mem_nif, wasm_exec, bsa_mark | Units],
    Counts = [{M, F, A, N}
              || M <- Mods, code:is_loaded(M) =/= false,
                 {F, A} <- erlang:get_module_info(M, functions),
                 {call_count, N} <- [erlang:trace_info({M, F, A}, call_count)],
                 is_integer(N), N > 0],
    ok = file:write_file(Out, io_lib:format("~p.~n", [#{units => Units,
                                                        us => T,
                                                        marks => Marks,
                                                        counts => Counts}])),
    io:format("units ~p counted run ~b us~n", [Units, T]),
    halt();
main(["timei", Wasm, Kind, N]) ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, H} = wasm:load_file(Wasm),
    Opts = case Kind of
               "native" -> #{memory_opts => #{0 => #{kind => native}}};
               "words64" -> #{}
           end,
    warm(H, Opts),
    L0 = string:trim(os:cmd("sysctl -n vm.loadavg")),
    Ts = [element(1, timer:tc(fun() -> start(H, Opts) end))
          || _ <- lists:seq(1, list_to_integer(N))],
    io:format("load start ~s~nload end ~s~nruns ~w~nmin ~b~ncounts ~p~n",
              [L0, string:trim(os:cmd("sysctl -n vm.loadavg")), Ts,
               lists:min(Ts), wasm_jit:counts()]),
    halt();
main(["time", Wasm, Kind, Unit, N]) ->
    {H, Opts} = setup(Wasm, Kind, Unit),
    warm(H, Opts),
    L0 = string:trim(os:cmd("sysctl -n vm.loadavg")),
    Ts = [element(1, timer:tc(fun() -> start(H, Opts) end))
          || _ <- lists:seq(1, list_to_integer(N))],
    io:format("load start ~s~nload end ~s~nruns ~w~nmin ~b~ncounts ~p~n",
              [L0, string:trim(os:cmd("sysctl -n vm.loadavg")), Ts,
               lists:min(Ts), wasm_jit:counts()]),
    halt().

setup(Wasm, Kind, Unit) ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, H} = wasm:load_file(Wasm),
    ok = wasm:preload(Unit),
    Opts = case Kind of
               "native" -> #{compile => true,
                             memory_opts => #{0 => #{kind => native}}};
               "words64" -> #{compile => true}
           end,
    {H, Opts}.

warm(H, Opts) -> start(H, Opts).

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

units(Wasm) ->
    {ok, Bin} = file:read_file(Wasm),
    Hash = crypto:hash(sha256, Bin),
    [M || {M, {Id, _Abi}, _Owners} <- wasm_code_slots:resident(),
          hash_of(Id) =:= Hash].

hash_of({sha256, H}) -> H;
hash_of({{sha256, H}, _}) -> H;
hash_of(_) -> undefined.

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

mark_init() ->
    case code:ensure_loaded(bsa_mark) of
        {module, _} -> bsa_mark:init();
        _ -> ok
    end.

mark_reset() ->
    case code:is_loaded(bsa_mark) of
        false -> ok;
        _ -> bsa_mark:reset()
    end.

mark_dump() ->
    case code:is_loaded(bsa_mark) of
        false -> [];
        _ -> bsa_mark:dump()
    end.
