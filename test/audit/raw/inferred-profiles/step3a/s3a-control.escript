#!/usr/bin/env escript
%% Measurement only. Step 3a, S3a and P3a: the functions SQLite's point
%% selects record after a mark, tier off. Run from a wasm_storage tree.
%%   s3a.escript REQ.hot
-mode(compile).
-define(ROWS, 10000).

main([ReqF]) ->
    {ok, _} = application:ensure_all_started(wasm_sqlite),
    logger:set_primary_config(level, error),
    Dir = "/tmp/step3a-sqlite",
    ok = filelib:ensure_path(Dir),
    Path = filename:join(Dir, "bench.sqlite"),
    _ = [file:delete(F) || F <- [Path, Path ++ "-journal"]],
    {ok, Db} = wasm_sqlite:open(#{storage => {wasm_storage_file, Path},
                                  owner => none, timeout => infinity,
                                  compile => true,
                                  instance => #{compile => true, compile_after => 1000000000}}),
    fill(Db),
    Keys = wasm_sqlite_bench:rand_keys(?ROWS, 5000),
    _ = selects(Db, Keys),
    {ok, H} = wasm_storage_guest:module(wasm_sqlite, "wasm_sqlite.wasm"),
    {ok, Load} = wasm_jit:executed_functions(H),
    {ok, Mark} = wasm_jit:mark(H),
    P0 = publishing(),
    _ = selects(Db, Keys),
    P1 = publishing(),
    {ok, Since} = wasm_jit:executed_functions(H, #{since => Mark}),
    {ok, RB} = file:read_file(ReqF),
    Req = [binary_to_integer(L) || L <- binary:split(RB, <<"\n">>,
                                                     [global, trim_all])],
    Extra = Since -- Req,
    Missing = Req -- Since,
    io:format("since load ~b, mark ~b, since mark ~b, step 2b set ~b~n"
              "since mark and not in the set: ~w~n"
              "in the set and not since mark: ~w~n"
              "S3a ~s~n"
              "publishing at the mark ~p~npublishing after ~p~nP3a ~s~n",
              [length(Load), Mark, length(Since), length(Req), Extra,
               Missing, verdict(Extra =:= [] andalso Missing =:= []),
               P0, P1, verdict(P0 =:= P1)]),
    halt().

verdict(true) -> "passes";
verdict(false) -> "fails".

%% Generations published node-wide, and what each process has queued to
%% publish (bytes pending, bytes it published).
publishing() ->
    Gens = length([K || {K, _} <- persistent_term:get(),
                        is_tuple(K), tuple_size(K) =:= 4,
                        element(1, K) =:= wasm_ir_shared]),
    Pend = lists:sort(
             [{B, M, length(Bs)}
              || P <- processes(),
                 {dictionary, D} <- [process_info(P, dictionary)],
                 {{wasm_ir_pend, _}, {pend, Bs, B, M, _, _}} <- D]),
    #{generations => Gens, pend => Pend}.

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
