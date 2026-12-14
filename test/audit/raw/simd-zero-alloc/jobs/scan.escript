#!/usr/bin/env escript
%% Measurement only. A scan of 64 KiB with i8x16.bitmask and i8x16.all_true,
%% for gates.md's P3-A.
%%
%%   scan.escript
%%
%% Prints scan_us, the median of 50 timed scans after 20 untimed, and words,
%% the heap words one scan allocates from its collection trace. Run with
%% ERL_LIBS pointing at the tree under test.
-mode(compile).

main([]) ->
    {module, wasm_simd} = code:ensure_loaded(wasm_simd),
    Vs = [binary:copy(V) || <<V:16/binary>> <= crypto:strong_rand_bytes(65536)],
    T = fun() -> {U, _} = timer:tc(fun() -> scan(Vs, 0) end), U end,
    [T() || _ <- lists:seq(1, 20)],
    Ts = lists:sort([T() || _ <- lists:seq(1, 50)]),
    io:format("scan_us=~b words=~b~n",
              [lists:nth(25, Ts), allocated(fun() -> scan(Vs, 0) end)]),
    halt().

scan([], Acc) ->
    Acc;
scan([V | Vs], Acc) ->
    scan(Vs, Acc + wasm_simd:unary(i8x16_bitmask, V)
             + wasm_simd:unary(i8x16_all_true, V)).

%% As `bench/paths/allocwords.erl' measures: reclaimed words between two
%% forced collections, plus what is live after less what was live before.
allocated(F) ->
    Parent = self(),
    Pid = spawn(fun() ->
                        receive go -> ok end,
                        erlang:garbage_collect(),
                        R = F(),
                        erlang:garbage_collect(),
                        Parent ! {done, self(), R}
                end),
    erlang:trace(Pid, true, [garbage_collection]),
    Pid ! go,
    receive {done, Pid, _} -> ok end,
    Ref = erlang:trace_delivered(Pid),
    receive {trace_delivered, Pid, Ref} -> ok end,
    [Open | Rest] = ends([]),
    Live = fun(I) -> proplists:get_value(heap_size, I, 0)
                         + proplists:get_value(old_heap_size, I, 0)
           end,
    Last = case Rest of [] -> Open; _ -> lists:last(Rest) end,
    lists:sum([proplists:get_value(wordsize, I, 0) || I <- Rest])
        + Live(Last) - Live(Open).

ends(Acc) ->
    receive
        {trace, _, K, I} when K =:= gc_minor_end; K =:= gc_major_end ->
            ends([I | Acc]);
        {trace, _, _, _} -> ends(Acc)
    after 0 -> lists:reverse(Acc)
    end.
