#!/usr/bin/env escript
%% The suites shard K of N runs, comma-separated for `rebar3 ct --suite='.
%%
%%     rebar3 ct --suite="$(scripts/ct-shard.escript 3 1)"
%%
%% Every suite under test/ goes to exactly one shard, so a new suite is never
%% left out. The slowest go first, each to the shard with the least time so
%% far. The weights are seconds from a full local run (2026-11-29); a suite not
%% listed counts as one second. They only balance the shards: a wrong weight
%% makes one shard slower, never a suite missing.
-mode(compile).

weight("wasm_docs_SUITE") -> 335;
weight("wasm_worker_lang_SUITE") -> 121;
weight("wasm_spec_SUITE") -> 92;
weight("wasi_sock_SUITE") -> 90;
weight("wasm_worker_kernel_SUITE") -> 51;
weight("wasm_wasi3_p3_SUITE") -> 29;
weight("wasm_wat_SUITE") -> 22;
weight("wasm_worker_sup_SUITE") -> 20;
weight("wasm_jit_bounds_SUITE") -> 11;
weight("wasm_shared_pages_SUITE") -> 11;
weight("wasi_nif_SUITE") -> 10;
weight("wasm_gc_roots_SUITE") -> 9;
weight("wasm_wasi2_p2_SUITE") -> 8;
weight("wasm_cleanup_steward_SUITE") -> 7;
weight("wasm_core_SUITE") -> 7;
weight(_) -> 1.

main([N0, K0]) ->
    case {string:to_integer(N0), string:to_integer(K0)} of
        {{N, ""}, {K, ""}} when N >= 1, K >= 1, K =< N -> shard(N, K);
        _ -> usage()
    end;
main(_) ->
    usage().

shard(N, K) ->
    Entries = [{"test/" ++ filename:basename(F, ".erl"), filename:basename(F, ".erl")}
               || F <- filelib:wildcard("test/*_SUITE.erl")]
        ++ [{"apps/" ++ filename:basename(D) ++ "/test/" ++ filename:basename(F, ".erl"),
             filename:basename(F, ".erl")}
            || D <- filelib:wildcard("apps/*"),
               F <- filelib:wildcard(filename:join(D, "test/*_SUITE.erl"))],
    Entries =/= [] orelse halt(1),
    Order = [S || {_, S} <- lists:sort([{-weight(S), S} || {_, S} <- Entries])],
    Shards = lists:foldl(fun place/2, [{0, I, []} || I <- lists:seq(1, N)],
                         Order),
    {_, K, Mine} = lists:keyfind(K, 2, Shards),
    Paths = lists:sort([P || {P, S} <- Entries, lists:member(S, Mine)]),
    io:format("~s~n", [lists:join(",", Paths)]).

usage() ->
    io:format(standard_error, "usage: ct-shard.escript N K, 1 =< K =< N~n",
              []),
    halt(2).

%% Onto the shard with the least time so far, the lowest number on a tie.
place(S, Shards) ->
    {T, I, Ss} = lists:min(Shards),
    lists:keyreplace(I, 2, Shards, {T + weight(S), I, [S | Ss]}).
