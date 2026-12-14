-module(lookups).
-export([main/0]).
%% What one lookup of a slot's index costs: a persistent_term read with a
%% tuple key and with an atom key, and map_get/2 over the 256 slot names.
%% Run with the branch's wasm_code_slots on the path:
%%   erl -noshell -pa <ebin> -pa . -s lookups main
main() ->
    ok = wasm_code_slots:ensure_table(),
    Names = wasm_code_slots:slots(),
    Idx = maps:from_list(lists:zip(Names, lists:seq(1, length(Names)))),
    persistent_term:put({lookups, idx}, Idx),
    persistent_term:put(lookups_idx, Idx),
    Mods = list_to_tuple([lists:nth(rand:uniform(64), Names)
                          || _ <- lists:seq(1, 1024)]),
    N = 2_000_000,
    T = fun(F) ->
            F(20000),
            Ts = [element(1, timer:tc(fun() -> F(N) end))
                  || _ <- lists:seq(1, 7)],
            lists:min(Ts) * 1000 / N
        end,
    Run = fun(G) -> T(fun(K) -> l(G, Mods, K, 0) end) end,
    R = [{pt_tuple_key, Run(fun(_) -> persistent_term:get({lookups, idx}) end)},
         {pt_atom_key, Run(fun(_) -> persistent_term:get(lookups_idx) end)},
         {map_get_256, Run(fun(M) -> map_get(M, Idx) end)},
         {fun_only, Run(fun(M) -> M end)}],
    io:format("~p~n", [R]),
    halt().

l(_, _, 0, _) -> ok;
l(F, T, K, I) -> _ = F(element((I band 1023) + 1, T)), l(F, T, K - 1, I + 1).
