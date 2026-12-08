#!/usr/bin/env escript
%% Measurement only. Build SQLite's unit from a list, timed.
%%   build.escript HOT OUT.unit
-mode(compile).
main([Hot, Out]) ->
    {ok, _} = application:ensure_all_started(wasm_sqlite),
    logger:set_primary_config(level, error),
    {ok, HB} = file:read_file(Hot),
    Fs = [binary_to_integer(L) || L <- binary:split(HB, <<"\n">>,
                                                     [global, trim_all])],
    {ok, H} = wasm_storage_guest:module(wasm_sqlite, "wasm_sqlite.wasm"),
    {T, {ok, Unit, Info}} =
        timer:tc(fun() -> wasm:precompile(H, #{functions => Fs}) end),
    ok = file:write_file(Out, Unit),
    io:format("build ~s ~b us ~b bytes ~p~n",
              [filename:basename(Hot), T, byte_size(Unit), Info]),
    halt().
