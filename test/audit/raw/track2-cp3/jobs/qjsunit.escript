#!/usr/bin/env escript
%% Measurement only. A QuickJS unit for a native memory 0 from a hot list.
%%   qjsunit.escript QJS.wasm HOT OUT
-mode(compile).
main([Wasm, Hot, Out]) ->
    {ok, _} = application:ensure_all_started(wasm),
    logger:set_primary_config(level, error),
    {ok, H} = wasm:load_file(Wasm),
    {ok, B} = file:read_file(Hot),
    Fs = [binary_to_integer(L) || L <- binary:split(B, <<"\n">>, [global]),
                                  L =/= <<>>],
    {T, {ok, Unit, Info}} =
        timer:tc(wasm, precompile, [H, #{functions => Fs, memory => native}]),
    ok = file:write_file(Out, Unit),
    io:format("~b functions, ~b bytes, ~b ms, ~p~n",
              [length(Fs), byte_size(Unit), T div 1000, Info]),
    halt().
