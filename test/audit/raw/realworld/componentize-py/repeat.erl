-module(repeat).
-export([main/1]).
main([Path]) ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, Bin} = file:read_file(Path),
    Imports = wasi_preview2:command(#{network => none}),
    [begin
         T0 = erlang:monotonic_time(millisecond),
         {ok, Inst} = wasm_component:instantiate(Bin, Imports),
         T1 = erlang:monotonic_time(millisecond),
         {ok, G} = wasm_component:call(Inst, ~"greet", {[string], string},
                                       [~"Erlang"]),
         T2 = erlang:monotonic_time(millisecond),
         ok = wasm_component:destroy(Inst),
         io:format("~b: ~ts instantiate ~b ms call ~b ms~n",
                   [N, G, T1 - T0, T2 - T1])
     end || N <- [1, 2, 3]],
    halt().
