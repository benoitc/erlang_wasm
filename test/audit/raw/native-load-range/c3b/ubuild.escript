#!/usr/bin/env escript
%% usage: ubuild.escript WASM HOTFILE KIND QUALITY OUT
-mode(compile).
main([Wasm, Hot, Kind, Q, Out]) ->
    {ok, _} = application:ensure_all_started(wasm),
    logger:set_primary_config(level, error),
    {ok, H} = wasm:load_file(Wasm),
    {ok, B} = file:read_file(Hot),
    Fs = [binary_to_integer(string:trim(L))
          || L <- binary:split(B, <<"\n">>, [global, trim_all])],
    {T, {ok, Unit, _Info}} =
        timer:tc(wasm, precompile, [H, #{functions => Fs,
                                         quality => list_to_atom(Q),
                                         memory => list_to_atom(Kind)}]),
    ok = file:write_file(Out, Unit),
    io:format("~s ~s ~s us=~b bytes=~b~n",
              [filename:basename(Hot), Kind, Q, T, byte_size(Unit)]),
    halt().
