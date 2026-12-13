-module(vorder).
-export([main/1]).
main([Dir, Order]) ->
    {ok, _} = application:ensure_all_started(wasm),
    Imports = wasi_preview1:imports(#{args => [<<"x">>], env => #{}}),
    Mods = case Order of
               "qjs" -> ["qjs.wasm"];
               "both" -> ["python.wasm", "qjs.wasm"]
           end,
    [begin
         {ok, B} = file:read_file(filename:join(Dir, F)),
         {ok, P} = wasm_decode:module(B),
         V = [element(1, timer:tc(fun() -> {ok, _} = wasm_validate:module(P) end)) div 1000
              || _ <- lists:seq(1, 4)],
         {ok, M} = wasm_validate:module(P),
         I = [element(1, timer:tc(fun() -> {ok, X} = wasm:instantiate(M, Imports),
                                           ok = wasm:destroy(X) end)) div 1000
              || _ <- lists:seq(1, 4)],
         io:format("~s validate ~w instantiate ~w heap ~p~n",
                   [F, V, I, element(2, process_info(self(), total_heap_size))])
     end || F <- Mods],
    halt().
