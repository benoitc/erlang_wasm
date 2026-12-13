-module(growt).
-export([main/0]).
%% grow_stage/grow_unstage on the normal scheduler: time per call for
%% growths of 64 KiB to 4 GiB, each on a fresh memory, median of 9.
main() ->
    G = 1 bsl 30,
    _ = [begin
             Ts = [one(N) || _ <- lists:seq(1, 9)],
             {S, U} = lists:unzip(Ts),
             io:format("~b MiB: stage med ~b us max ~b, unstage med ~b us max ~b~n",
                       [N bsr 20, med(S), lists:max(S), med(U), lists:max(U)])
         end || N <- [65536, 1 bsl 20, 64 bsl 20, G, 4 * G]],
    halt().
one(N) ->
    {ok, M} = wasm_mem_nif:new(0, 8 bsl 30),
    {TS, {ok, T}} = timer:tc(wasm_mem_nif, grow_stage, [M, N]),
    {TU, ok} = timer:tc(wasm_mem_nif, grow_unstage, [M, T]),
    _ = wasm_mem_nif:retire(M), _ = wasm_mem_nif:finish_release(M),
    {TS, TU}.
med(L) -> lists:nth(5, lists:sort(L)).
