-module(vtime).
-export([main/1]).
main([F]) ->
    {ok, B} = file:read_file(F),
    {ok, M} = wasm_decode:module(B),
    Ts = [element(1, timer:tc(fun() -> {ok, _} = wasm_validate:module(M) end)) div 1000
          || _ <- lists:seq(1, 10)],
    io:format("~w ms; heap ~p~n", [Ts, process_info(self(), [heap_size, total_heap_size])]),
    halt().
