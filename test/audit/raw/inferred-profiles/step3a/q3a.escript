#!/usr/bin/env escript
%% Measurement only. Step 3a, Q3a: an interpreted SQLite point select (tier
%% off), the fastest of 5 rounds of 1,000, mean microseconds a select.
-mode(compile).
-define(ROWS, 10000).
main([]) ->
    {ok, _} = application:ensure_all_started(wasm_sqlite),
    logger:set_primary_config(level, error),
    Dir = "/tmp/step3a-q",
    ok = filelib:ensure_path(Dir),
    Path = filename:join(Dir, "bench.sqlite"),
    _ = [file:delete(F) || F <- [Path, Path ++ "-journal"]],
    {ok, Db} = wasm_sqlite:open(#{storage => {wasm_storage_file, Path},
                                  owner => none, timeout => infinity,
                                  compile => false,
                                  instance => #{compile => false}}),
    {ok, _} = wasm_sqlite:exec(Db, <<"CREATE TABLE t (id INTEGER PRIMARY KEY, "
                                     "k TEXT, v BLOB, n INTEGER);">>),
    Blob = {blob, binary:copy(<<7>>, 100)},
    {ok, ok} = wasm_sqlite:transaction(Db, fun() ->
        {ok, S} = wasm_sqlite:prepare(Db, <<"INSERT INTO t VALUES (?, ?, ?, ?)">>),
        [begin ok = wasm_sqlite:bind(S, [I, <<"k">>, Blob, I rem 1000]),
               {done, []} = wasm_sqlite:step(S, 1) end || I <- lists:seq(0, ?ROWS - 1)],
        ok = wasm_sqlite:finalize(S)
    end),
    Keys = wasm_sqlite_bench:rand_keys(?ROWS, 1000),
    _ = [sel(Db, Keys) || _ <- [1, 2, 3]],
    Rs = [sel(Db, Keys) / 1000 || _ <- lists:seq(1, 5)],
    io:format("q3a_us ~.3f~n", [lists:min(Rs)]),
    halt().
sel(Db, Keys) ->
    {Us, _} = timer:tc(fun() ->
        [{ok, [_]} = wasm_sqlite:query(Db, <<"SELECT k, v FROM t WHERE id = ?">>, [I])
         || I <- Keys] end),
    Us.
