#!/usr/bin/env escript
%% Measurement only. Build a unit of py_reactor.wasm from a list.
%%   build.escript WASM HOTFILE OUT.unit
-mode(compile).
main([Wasm, Hot, Out]) ->
    {ok, _} = application:ensure_all_started(wasm),
    logger:set_primary_config(level, error),
    {ok, H} = wasm:load_file(Wasm),
    {ok, B} = file:read_file(Hot),
    Fs = [binary_to_integer(L)
          || L <- binary:split(B, <<"\n">>, [global, trim_all])],
    {T, {ok, Unit, Info}} =
        timer:tc(wasm, precompile, [H, #{functions => Fs}]),
    ok = file:write_file(Out, Unit),
    io:format("build ~s functions=~b us=~b bytes=~b info=~0p~n",
              [filename:basename(Hot), length(Fs), T, byte_size(Unit),
               maps:map(fun(_, V) when is_list(V) -> length(V);
                           (_, V) -> V end, Info)]),
    halt().
