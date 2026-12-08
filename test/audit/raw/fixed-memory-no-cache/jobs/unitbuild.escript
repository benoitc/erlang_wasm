#!/usr/bin/env escript
%% Measurement only. Build one hot-set unit and write it.
%% usage: unitbuild.escript WASM HOTFILE KIND QUALITY OUT
-mode(compile).
main([Wasm, HotFile, Kind, Quality, Out]) ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, H} = wasm:load_file(Wasm),
    Fn = case HotFile of
             "all" -> #{};
             _ ->
                 {ok, B} = file:read_file(HotFile),
                 #{functions => [binary_to_integer(string:trim(L))
                                 || L <- binary:split(B, <<"\n">>,
                                                      [global, trim_all])]}
         end,
    {Us, {ok, Unit, _}} = timer:tc(wasm, precompile,
                                   [H, Fn#{quality => list_to_atom(Quality),
                                           memory => list_to_atom(Kind)}]),
    ok = file:write_file(Out, Unit),
    io:format("precompile_s ~.3f bytes ~b load ~s~n",
              [Us / 1.0e6, byte_size(Unit),
               string:trim(os:cmd("sysctl -n vm.loadavg"))]),
    halt().
