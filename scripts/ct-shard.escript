#!/usr/bin/env escript
%% The suites shard K of N runs, comma-separated for `rebar3 ct --suite='.
%%
%%     rebar3 ct --suite="$(scripts/ct-shard.escript 3 1)"
%%
%% Every suite under test/ goes to exactly one shard, so a new suite is never
%% left out. The slowest go first, each to the shard with the least time so
%% far. The weights are seconds on CI's macOS shards, the slowest runner, the
%% median of four green runs on main (2026-12-14); a suite not listed took
%% under five and counts as two. They only balance the shards: a wrong weight
%% makes one shard slower, never a suite missing.
-mode(compile).

weight("wasm_precompile_SUITE") -> 242;
weight("wasm_worker_lang_SUITE") -> 189;
weight("wasi_file_stream_SUITE") -> 130;
weight("wasi_sock_SUITE") -> 93;
weight("wasm_worker_kernel_SUITE") -> 90;
weight("wasm_core_SUITE") -> 74;
weight("wasm_spec_SUITE") -> 74;
weight("wasi_nif_SUITE") -> 65;
weight("wasm_jit_lifetime_SUITE") -> 51;
weight("wasm_worker_sup_SUITE") -> 38;
weight("wasm_lang_SUITE") -> 35;
weight("wasm_docs_SUITE") -> 29;
weight("wasm_component_malformed_SUITE") -> 23;
weight("wasm_jit_bounds_SUITE") -> 23;
weight("wasm_gc_roots_SUITE") -> 20;
weight("wasm_core_prop_SUITE") -> 17;
weight("wasm_gc_lease_SUITE") -> 16;
weight("wasm_shared_pages_SUITE") -> 16;
weight("wasm_module_cache_SUITE") -> 14;
weight("wasm_scripts_SUITE") -> 12;
weight("wasm_snapshot_SUITE") -> 12;
weight("wasm_prop_SUITE") -> 11;
weight("wasm_paged_memory_SUITE") -> 10;
weight("wasm_cleanup_steward_SUITE") -> 9;
weight("wasm_component_async_abi_SUITE") -> 9;
weight("wasm_scale_SUITE") -> 9;
weight("wasm_wasi2_nn_SUITE") -> 9;
weight("wasm_wasi2_tcp_SUITE") -> 9;
weight("wasm_wat_lex_SUITE") -> 8;
weight("wasm_code_slots_SUITE") -> 7;
weight("wasm_resource_SUITE") -> 7;
weight("wasm_native_kind_SUITE") -> 6;
weight("wasm_rust_SUITE") -> 6;
weight("wasm_examples_SUITE") -> 5;
weight("wasm_native_memory_SUITE") -> 5;
weight(_) -> 2.

main([N0, K0]) ->
    case {string:to_integer(N0), string:to_integer(K0)} of
        {{N, ""}, {K, ""}} when N >= 1, K >= 1, K =< N -> shard(N, K);
        _ -> usage()
    end;
main(_) ->
    usage().

shard(N, K) ->
    Suites = [filename:basename(F, ".erl")
              || F <- filelib:wildcard("test/*_SUITE.erl")],
    Suites =/= [] orelse halt(1),
    Order = [S || {_, S} <- lists:sort([{-weight(S), S} || S <- Suites])],
    Shards = lists:foldl(fun place/2, [{0, I, []} || I <- lists:seq(1, N)],
                         Order),
    {_, K, Mine} = lists:keyfind(K, 2, Shards),
    Paths = ["test/" ++ S || S <- lists:sort(Mine)],
    io:format("~s~n", [lists:join(",", Paths)]).

usage() ->
    io:format(standard_error, "usage: ct-shard.escript N K, 1 =< K =< N~n",
              []),
    halt(2).

%% Onto the shard with the least time so far, the lowest number on a tie.
place(S, Shards) ->
    {T, I, Ss} = lists:min(Shards),
    lists:keyreplace(I, 2, Shards, {T + weight(S), I, [S | Ss]}).
