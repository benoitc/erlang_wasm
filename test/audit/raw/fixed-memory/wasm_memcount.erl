-module(wasm_memcount).
%% Counting only. Called from generated code that erlang_wasm 0.14.0, patched
%% by memcount-patch.py, emits at every access to memory 0 through the cache:
%% count/1 for the real outcome, access/1 before it with the address, which
%% also runs simulated caches per process.
-export([init/0, count/1, access/1, report/0]).
-define(SIMS, [{2, 16}, {4, 16}, {8, 16}, {16, 16}, {2, 20}, {4, 20}, {8, 20}]).
-define(NREAL, 6).
-define(ACC, 12).

init() ->
    persistent_term:put(?MODULE, counters:new(?ACC + length(?SIMS), [write_concurrency])).

count(I) -> counters:add(persistent_term:get(?MODULE), I, 1).

access(A) ->
    C = persistent_term:get(?MODULE),
    counters:add(C, ?ACC, 1),
    sims(?SIMS, ?ACC + 1, A, C).

sims([], _, _, _) -> ok;
sims([{N, Sh} = K | T], I, A, C) ->
    B = A bsr Sh,
    L = case get(K) of undefined -> []; L0 -> L0 end,
    case L of
        [B | _] -> ok;
        _ ->
            case lists:member(B, L) of
                true -> put(K, [B | lists:delete(B, L)]);
                false -> counters:add(C, I, 1), put(K, lists:sublist([B | L], N))
            end
    end,
    sims(T, I + 1, A, C).

report() ->
    C = persistent_term:get(?MODULE),
    G = fun(I) -> counters:get(C, I) end,
    Acc = G(?ACC),
    Names = [site_hit, hit2, refill, image, site_slow, miss_slow],
    io:format("8-byte int loads: small word ~b, bignum word ~b; 8-byte int stores: non-negative ~b, negative (bignum word) ~b~n",
              [G(8), G(9), G(10), G(11)]),
    io:format("ACCESSES ~b~n", [Acc]),
    _ = [io:format("  ~-10s ~12b  ~5.1f%~n", [N, G(I), 100 * G(I) / max(1, Acc)])
         || {I, N} <- lists:zip(lists:seq(1, ?NREAL), Names)],
    io:format("SIMULATED, a cache per process that survives calls (misses):~n"),
    _ = [io:format("  ~2b entries x ~4b KiB ~12b  ~5.1f%~n",
                   [N, 1 bsl (Sh - 10), G(I), 100 * G(I) / max(1, Acc)])
         || {I, {N, Sh}} <- lists:zip(lists:seq(?ACC + 1, ?ACC + length(?SIMS)), ?SIMS)],
    ok.
