-module(measure).
-moduledoc "Scratch: allocation shapes of load_bytes and the packed decode.".
-export([main/1]).
-include("wasm.hrl").

main(_) ->
    {ok, _} = application:ensure_all_started(wasm),
    _ = application:load(compiler),
    {ok, CV} = application:get_key(compiler, vsn),
    io:format("compiler ~s~n", [CV]),
    [read(L) || L <- [4096, 65536]],
    [snap(N) || N <- [20000, 40000]],
    halt().

read(L) ->
    Bin = binary:copy(<<7>>, 2 * 65536),
    {ok, M} = wasm_memory:create(#limits{min = 2}, #{}),
    ok = wasm_memory:store_bytes(M, 0, Bin),
    R = run(fun() -> wasm_memory:load_bytes(M, 0, L) end),
    {Out, _} = maps:get(result, R),
    Out = binary:part(Bin, 0, L),
    io:format("read ~6b: alloc ~7b words, peak live ~6b, "
              "off-heap distinct ~8b bytes~n",
              [L, maps:get(alloc, R), maps:get(live, R), maps:get(bins, R)]),
    ok = wasm_memory:free(M).

snap(N) ->
    Table = [case I rem 3 of 0 -> null; _ -> {funcref, self, I} end
             || I <- lists:seq(1, N)],
    Bin = wasm_snapshot_file:encode(
            maps:merge(#{hash => <<0:256>>, version => ~"1", key => ~"k",
                         shape => undefined, globals => [], tables => [Table],
                         mems => [], dropped => {#{}, #{}}, hooks => #{}},
                       #{})),
    {ok, Lim} = wasm_snapshot_file:limits(),
    R = run(fun() -> wasm_snapshot_file:decode(Bin, Lim) end),
    {{ok, #{tables := [P]}}, _} = maps:get(result, R),
    true = is_binary(P),
    io:format("snap ~6b: alloc ~7b words, peak live ~6b, "
              "off-heap distinct ~8b bytes~n",
              [N, maps:get(alloc, R), maps:get(live, R), maps:get(bins, R)]).

%% alloc: words allocated, as the suites count them (call_memory on the
%% module for a read, the traced collections for a decode); live: the most
%% words live after any collection, on a default heap; bins: bytes of
%% distinct off-heap binaries the call left referenced, before any
%% collection, beyond the 128 KiB input.
run(F) ->
    {Bins, Res} = bins(F),
    #{alloc => alloc(F), live => small(F), bins => Bins, result => Res}.

alloc(F) ->
    Self = self(),
    P = spawn_opt(fun() ->
                          receive go -> ok end,
                          _ = F(),
                          true = erlang:garbage_collect(),
                          Self ! {done, self()}
                  end, [{min_heap_size, 4000000},
                        {min_bin_vheap_size, 100000000}]),
    1 = erlang:trace(P, true, [garbage_collection]),
    P ! go,
    receive {done, P} -> ok end,
    Ref = erlang:trace_delivered(P),
    receive {trace_delivered, P, Ref} -> ok end,
    gc_alloc(0, 0).

gc_alloc(After, Acc) ->
    receive
        {trace, _, S, I} when S =:= gc_major_start; S =:= gc_minor_start ->
            gc_alloc_end(Acc + used(I) - After);
        {trace, _, _, _} -> gc_alloc(After, Acc)
    after 0 -> Acc
    end.

gc_alloc_end(Acc) ->
    receive
        {trace, _, E, I} when E =:= gc_major_end; E =:= gc_minor_end ->
            gc_alloc(used(I), Acc)
    end.

used(I) ->
    proplists:get_value(heap_size, I) + proplists:get_value(old_heap_size, I).

bins(F) ->
    Self = self(),
    P = spawn_opt(fun() ->
                          receive go -> ok end,
                          R = F(),
                          {binary, Bs} = process_info(self(), binary),
                          Ids = maps:from_list([{Id, Sz} || {Id, Sz, _} <- Bs]),
                          Self ! {done, self(), lists:sum(maps:values(Ids)),
                                  {R, x}}
                  end, [{min_heap_size, 4000000},
                        {min_bin_vheap_size, 100000000}]),
    P ! go,
    receive {done, P, B, R} -> {B, R} end.

small(F) ->
    Self = self(),
    P = spawn(fun() -> receive go -> ok end, _ = F(),
                       Self ! {done, self()} end),
    1 = erlang:trace(P, true, [garbage_collection]),
    P ! go,
    receive {done, P} -> ok end,
    Ref = erlang:trace_delivered(P),
    receive {trace_delivered, P, Ref} -> ok end,
    peak(0).

peak(Max) ->
    receive
        {trace, _, E, I} when E =:= gc_minor_end; E =:= gc_major_end ->
            peak(max(Max, used(I)));
        {trace, _, _, _} -> peak(Max)
    after 0 -> Max
    end.
