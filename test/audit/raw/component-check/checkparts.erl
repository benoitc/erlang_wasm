-module(checkparts).
%% Scratch: where wasm_canon:check/2 spends its time on small arguments.
%% Each row is the lowest of five rounds of N calls, less an empty loop.
-export([main/0]).

main() ->
    N = 2000000,
    Rec = {record, [{<<"x">>, s32}, {<<"y">>, s32}]},
    P = #{<<"x">> => -12345, <<"y">> => 678910},
    Rows = [{"[s32]", [s32], [5]},
            {"[s32, s32]", [s32, s32], [-12345, 678910]},
            {"[u32, u32]", [u32, u32], [12345, 678910]},
            {"[tuple s32 s32]", [{tuple, [s32, s32]}], [{-12345, 678910}]},
            {"[record x y]", [Rec], [P]},
            {"[record x y] x2", [Rec, Rec], [P, P]},
            {"[string 15 B]", [string], [<<"hello, world 15">>]}],
    Empty = best(fun() -> loop(fun() -> ok end, N) end),
    io:format("empty loop ~.1f ns~n", [Empty * 1000 / N]),
    [begin
         ok = wasm_canon:check(D, A),
         T = best(fun() -> loop(fun() -> wasm_canon:check(D, A) end, N) end),
         io:format("~-18s ~.1f ns~n", [Name, (T - Empty) * 1000 / N])
     end || {Name, D, A} <- Rows],
    halt().

loop(_F, 0) -> ok;
loop(F, K) -> ok = F(), loop(F, K - 1).

best(F) ->
    lists:min([element(1, timer:tc(F)) || _ <- lists:seq(1, 5)]).
