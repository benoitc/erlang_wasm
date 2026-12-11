#!/usr/bin/env escript
%% Measurement only. wasm_sqlite's point select on one side.
%%
%%   sqlite.escript time SIDE UNIT N
%%       SIDE engine | interp | compiled (UNIT is read for compiled only);
%%       open, fill 10,000 rows, one warm round, then N rounds of 5,000 point
%%       selects; prints each round's mean microseconds a select, and the
%%       lowest
%%   sqlite.escript unit HOT OUT
%%       a unit for a native memory 0 from the functions listed in HOT
%% Run from the wasm_storage tree (ERL_LIBS at its _build).
-mode(compile).

-define(ROWS, 10000).

main(["unit", Hot, Out]) ->
    {ok, _} = application:ensure_all_started(wasm_sqlite),
    logger:set_primary_config(level, error),
    {ok, H} = wasm_storage_guest:module(wasm_sqlite, "wasm_sqlite.wasm"),
    {ok, B} = file:read_file(Hot),
    Fs = [binary_to_integer(L) || L <- binary:split(B, <<"\n">>, [global]),
                                  L =/= <<>>],
    {T, {ok, Unit, Info}} =
        timer:tc(wasm, precompile, [H, #{functions => Fs, memory => native}]),
    ok = file:write_file(Out, Unit),
    io:format("~b functions, ~b bytes, ~b ms, ~p~n",
              [length(Fs), byte_size(Unit), T div 1000, Info]),
    halt();
main(["time", Side, UnitFile, N]) ->
    {ok, _} = application:ensure_all_started(wasm_sqlite),
    logger:set_primary_config(level, error),
    Inst = case Side of
               "engine" -> #{execution => native};
               "interp" -> #{memory_opts => #{0 => #{kind => native}}};
               "compiled" ->
                   ok = wasm:preload(UnitFile),
                   #{compile => true, compile_after => 1000000000,
                     memory_opts => #{0 => #{kind => native}}}
           end,
    {module, _} = code:ensure_loaded(wasm_mem_nif),
    _ = erlang:trace_pattern({wasm_mem_nif, vm_start, 8}, true, [call_count]), [erlang:trace_pattern(MFA, true, [call_count]) || MFA <- [{wasm_mem_nif, vm_resume, 4}, {wasm_exec, call_out, 7}, {wasm_exec, foreign_out, 5}, {wasm_exec, indirect_index_checked, 5}, {wasm_exec, memory_grow_at, 5}, {wasm_exec, memory_fill_at, 6}, {wasm_exec, memory_copy_at, 8}]],
    Db = open("/tmp/t2-sqlite-time", Inst),
    fill(Db),
    Keys = wasm_sqlite_bench:rand_keys(?ROWS, 5000),
    _ = selects(Db, Keys),
    L0 = load(), [erlang:trace_pattern(MFA, restart, [call_count]) || MFA <- [{wasm_mem_nif, vm_start, 8}, {wasm_mem_nif, vm_resume, 4}, {wasm_exec, call_out, 7}, {wasm_exec, foreign_out, 5}, {wasm_exec, indirect_index_checked, 5}, {wasm_exec, memory_grow_at, 5}, {wasm_exec, memory_fill_at, 6}, {wasm_exec, memory_copy_at, 8}]],
    Rs = [selects(Db, Keys) / 5000 || _ <- lists:seq(1, list_to_integer(N))],
    {call_count, Starts} = erlang:trace_info({wasm_mem_nif, vm_start, 8},
                                             call_count),
    {ok, {wasm_module, Hash}} =
        wasm_storage_guest:module(wasm_sqlite, "wasm_sqlite.wasm"),
    Code = case wasm_store:vm_code({sha256, Hash}) of
               {ok, _, _} -> loaded;
               Other -> Other
           end,
    Side =:= "engine" andalso
        ((Starts > 0 andalso Code =:= loaded) orelse
         error({not_in_engine, Starts, Code})),
    io:format("exits ~p~n", [[{M, F, element(2, erlang:trace_info({M, F, A}, call_count))} || {M, F, A} <- [{wasm_mem_nif, vm_start, 8}, {wasm_mem_nif, vm_resume, 4}, {wasm_exec, call_out, 7}, {wasm_exec, foreign_out, 5}, {wasm_exec, indirect_index_checked, 5}, {wasm_exec, memory_grow_at, 5}, {wasm_exec, memory_fill_at, 6}, {wasm_exec, memory_copy_at, 8}]]]),
    io:format("side ~s~nload start ~s~nload end ~s~nrounds ~w~nmin ~.3f~n"
              "engine entered ~b code ~p~ncounts ~p~n",
              [Side, L0, load(), Rs, lists:min(Rs), Starts, Code,
               wasm_jit:counts()]),
    halt().

open(Dir, Inst) ->
    ok = filelib:ensure_path(Dir),
    Path = filename:join(Dir, "bench.sqlite"),
    _ = [file:delete(F) || F <- [Path, Path ++ "-journal"]],
    {ok, Db} = wasm_sqlite:open(#{storage => {wasm_storage_file, Path},
                                  owner => none, timeout => infinity,
                                  compile => maps:get(compile, Inst, false),
                                  instance => Inst}),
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

load() -> string:trim(os:cmd("sysctl -n vm.loadavg")).
