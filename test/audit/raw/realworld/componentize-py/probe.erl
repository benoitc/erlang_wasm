%% The componentize-py probe in PERF.md: the first instance and call, then
%% three restores from an image. The refusals in results.txt came from the
%% same module with `wasi_preview2:imports()' and `wasi_preview2:command(#{})'
%% in place of the host map below.
-module(probe).
-export([main/1]).
main([Path]) ->
    {ok, _} = application:ensure_all_started(wasm),
    T0 = erlang:monotonic_time(millisecond),
    {ok, Bin} = file:read_file(Path),
    {ok, Inst} = wasm_component:instantiate(
                   Bin, wasi_preview2:command(#{network => none})),
    T1 = erlang:monotonic_time(millisecond),
    {ok, Greeting} = wasm_component:call(Inst, ~"greet", {[string], string},
                                         [~"Erlang"]),
    T2 = erlang:monotonic_time(millisecond),
    ok = wasm_component:destroy(Inst),
    io:format("~ts instantiate ~b ms call ~b ms~n",
              [Greeting, T1 - T0, T2 - T1]),
    {ok, I} = wasm_component:instantiate(
                Bin, wasi_preview2:command(#{network => none}),
                #{snapshotable => true}),
    {ok, Image} = wasm_component:snapshot(
                    I, #{snapshot_hooks => wasi_preview2:snapshot_hooks()}),
    ok = wasm_component:destroy(I),
    [begin
         T3 = erlang:monotonic_time(millisecond),
         {ok, R} = wasm_component:restore(
                     Image, wasi_preview2:command(#{network => none}), #{}),
         {ok, G} = wasm_component:call(R, ~"greet", {[string], string},
                                       [~"again"]),
         ok = wasm_component:destroy(R),
         io:format("restored: ~ts ~b ms~n",
                   [G, erlang:monotonic_time(millisecond) - T3])
     end || _ <- [1, 2, 3]],
    halt().
