#!/usr/bin/env escript
%% Measurement only. wasm_sqlite's point select, as wasm_sqlite_bench runs it.
%%
%%   sqlite.escript count KIND OUTDIR
%%       open with the tier on (memory of KIND), capture the Core the tier
%%       compiles, warm up and wait for it, save the hot list and a unit
%%       built from it, then 5,000 point selects under call_count
%%   sqlite.escript time KIND UNIT HOT N
%%       preload UNIT, open, fill, then N rounds of 5,000 point selects;
%%       prints the mean microseconds per select of each round
%% Run from the wasm_storage tree (ERL_LIBS at its _build).
-mode(compile).

-define(ROWS, 10000).

main(["count", Kind, Out]) ->
    ok = filelib:ensure_path(Out),
    {ok, _} = application:ensure_all_started(wasm_sqlite),
    mark_init(),
    logger:set_primary_config(level, error),
    Self = self(),
    Tracer = spawn(fun() -> collect(Self, []) end),
    {module, compile} = code:ensure_loaded(compile),
    1 = erlang:trace_pattern({compile, forms, 2}, true, [global]),
    _ = erlang:trace(all, true, [call, {tracer, Tracer}]),
    Db = open(Kind, Out, #{compile_after => 1000}),
    Before = maps:get(compiled, wasm_jit:counts()),
    wasm_sqlite_bench:warm_up(Db),
    wait_compiled(Before, erlang:monotonic_time(millisecond) + 1800000),
    _ = erlang:trace(all, false, [call]),
    Ref = erlang:trace_delivered(all),
    receive {trace_delivered, all, Ref} -> ok end,
    Tracer ! done,
    Cores = receive {cores, Cs} -> Cs end,
    [ok = file:write_file(filename:join(Out, io_lib:format("core-~b.bin", [N])),
                          term_to_binary(C))
     || {N, C} <- lists:zip(lists:seq(1, length(Cores)), Cores)],
    {ok, H} = wasm_storage_guest:module(wasm_sqlite, "wasm_sqlite.wasm"),
    {ok, Fs} = wasm_jit:compiled_functions(H),
    ok = file:write_file(filename:join(Out, "sqlite.hot"),
                         [[integer_to_list(F), $\n] || F <- Fs]),
    {ok, Unit, Info} = wasm:precompile(H, #{functions => Fs,
                                            memory => list_to_atom(Kind)}),
    ok = file:write_file(filename:join(Out, "unit.bin"), Unit),
    io:format("cores ~b hot ~b unit ~b bytes ~p~n",
              [length(Cores), length(Fs), byte_size(Unit), Info]),
    fill(Db),
    Keys = wasm_sqlite_bench:rand_keys(?ROWS, 5000),
    _ = selects(Db, Keys),
    Units = units(H),
    Local = [{wasm_mem_nif, '_', '_'} | [{U, '_', '_'} || U <- Units]],
    Global = [{wasm_exec, '_', '_'}, {bsa_mark, '_', '_'}],
    [erlang:trace_pattern(P, true, [local, call_count]) || P <- Local],
    [erlang:trace_pattern(P, true, [local, call_count]) || P <- Global],
    mark_reset(),
    Us = selects(Db, Keys),
    Marks = mark_dump(),
    Mods = [wasm_mem_nif, wasm_exec, bsa_mark | Units],
    Counts = [{M, F, A, N}
              || M <- Mods, code:is_loaded(M) =/= false,
                 {F, A} <- erlang:get_module_info(M, functions),
                 {call_count, N} <- [erlang:trace_info({M, F, A}, call_count)],
                 is_integer(N), N > 0],
    ok = file:write_file(filename:join(Out, "dyn.term"),
                         io_lib:format("~p.~n", [#{units => Units, us => Us,
                                                   marks => Marks,
                                                   counts => Counts}])),
    io:format("units ~p counted 5000 selects ~b us~n", [Units, Us]),
    halt();
main(["time", Kind, UnitFile, _Hot, N]) ->
    {ok, _} = application:ensure_all_started(wasm_sqlite),
    logger:set_primary_config(level, error),
    ok = wasm:preload(UnitFile),
    Dir = "/tmp/bsa-sqlite-time",
    Db = open(Kind, Dir, #{compile_after => 1000000000}),
    fill(Db),
    Keys = wasm_sqlite_bench:rand_keys(?ROWS, 5000),
    _ = selects(Db, Keys),
    _ = N,
    MFAs = cross:start(),
    _ = selects(Db, Keys),
    io:format("crossings per select ~.1f over ~b exported~n",
              [cross:stop(MFAs) / 5000, length(MFAs)]),
    halt(),
    L0 = string:trim(os:cmd("sysctl -n vm.loadavg")),
    Rs = [selects(Db, Keys) / 5000 || _ <- lists:seq(1, list_to_integer(N))],
    io:format("load start ~s~nload end ~s~nrounds ~w~nmin ~.3f~ncounts ~p~n",
              [L0, string:trim(os:cmd("sysctl -n vm.loadavg")), Rs,
               lists:min(Rs), wasm_jit:counts()]),
    halt().

open(Kind, Dir, Inst0) ->
    ok = filelib:ensure_path(Dir),
    Path = filename:join(Dir, "bench.sqlite"),
    _ = [file:delete(F) || F <- [Path, Path ++ "-journal"]],
    Inst = case Kind of
               "native" -> Inst0#{memory_opts => #{0 => #{kind => native}}};
               "words64" -> Inst0
           end,
    {ok, Db} = wasm_sqlite:open(#{storage => {wasm_storage_file, Path},
                                  owner => none, timeout => infinity,
                                  compile => true, instance => Inst}),
    Db.

fill(Db) ->
    {ok, _} = wasm_sqlite:exec(Db, <<"DROP TABLE IF EXISTS t; "
                                     "CREATE TABLE t (id INTEGER PRIMARY KEY, "
                                     "k TEXT, v BLOB, n INTEGER);">>),
    Blob = {blob, binary:copy(<<7>>, 100)},
    {ok, ok} = wasm_sqlite:transaction(Db, fun() ->
        {ok, S} = wasm_sqlite:prepare(Db, <<"INSERT INTO t VALUES "
                                            "(?, ?, ?, ?)">>),
        [begin
             ok = wasm_sqlite:bind(S, [I, <<"k">>, Blob, I rem 1000]),
             {done, []} = wasm_sqlite:step(S, 1)
         end || I <- lists:seq(0, ?ROWS - 1)],
        ok = wasm_sqlite:finalize(S)
    end),
    ok.

selects(Db, Keys) ->
    {Us, _} = timer:tc(fun() ->
        [{ok, [_]} = wasm_sqlite:query(Db, <<"SELECT k, v FROM t "
                                             "WHERE id = ?">>, [I])
         || I <- Keys]
    end),
    Us.

wait_compiled(Before, Deadline) ->
    case maps:get(compiled, wasm_jit:counts()) > Before of
        true -> ok;
        false ->
            case erlang:monotonic_time(millisecond) > Deadline of
                true -> error(compile_timeout);
                false -> timer:sleep(200), wait_compiled(Before, Deadline)
            end
    end.

collect(Owner, Acc) ->
    receive
        {trace, _, call, {compile, forms, [Core | _]}} ->
            collect(Owner, [Core | Acc]);
        done -> Owner ! {cores, lists:reverse(Acc)};
        _ -> collect(Owner, Acc)
    end.

units(H) ->
    {wasm_module, Hash} = H,
    [M || {M, {Id, _Abi}, _Owners} <- wasm_code_slots:resident(),
          hash_of(Id) =:= Hash].

hash_of({sha256, H}) -> H;
hash_of({{sha256, H}, _}) -> H;
hash_of(_) -> undefined.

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
