-module(lsched).
-export([main/1]).
main([V]) ->
    {ok, _} = application:ensure_all_started(wasm),
    Bin = case V of
              "growth" -> victims:growth_module(30000, 200);
              "globals" -> victims:globals_module(20000)
          end,
    {ok, M} = wasm:load(Bin),
    {ok, I} = wasm:instantiate(M, #{}, #{execution => native}),
    {ok, []} = wasm:call(I, <<"run">>, []),
    erlang:system_monitor(self(), [{long_schedule, 2}, {long_gc, 2}]),
    S = spawn(fun Loop() -> {ok, []} = wasm:call(I, <<"run">>, []), Loop() end),
    timer:sleep(3000),
    exit(S, kill),
    Ms = flush([]),
    io:format("victim ~p, ~b reports~n", [S, length(Ms)]),
    [io:format("~p~n", [M1]) || M1 <- lists:sublist(Ms, 8)],
    halt().
flush(Acc) -> receive {monitor, P, K, Info} -> flush([{P, K, Info} | Acc]) after 0 -> lists:reverse(Acc) end.
