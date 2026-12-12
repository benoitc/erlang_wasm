#!/usr/bin/env escript
%% One run of the reads-built-by-a-comprehension measurements (gates.md):
%% every number, each the median of 15 timed rounds after 3 untimed ones,
%% then the counts, on one line of key=value. Run with ERL_LIBS naming the
%% tree's `_build/test/lib'. `ok=1' only when every read and the decode
%% returned what they should.
-mode(compile).

-define(PAGE, 65536).

main(_) ->
    {ok, _} = application:ensure_all_started(wasm),
    Two = binary:copy(<<7>>, 2 * ?PAGE),
    {ok, M} = wasm_memory:create({limits, 2, undefined, false, i32}, #{}),
    ok = wasm_memory:store_bytes(M, 0, Two),
    Big = binary:copy(<<7>>, 32 * ?PAGE),
    {ok, B} = wasm_memory:create({limits, 32, undefined, false, i32}, #{}),
    ok = wasm_memory:store_bytes(B, 0, Big),
    {ok, I} = wasm_memory:create({limits, 2, 6, false, i32},
                                 #{image => wasm_memory:image_of(Two),
                                   observable => true}),
    ok = wasm_memory:store(I, 8, 8, 16#0707070707070707),
    Reads = [{rs20, M, 5, 20, Two},
             {rs100, M, 3, 100, Two},
             {rs256, M, 0, 256, Two},
             {r4k, M, 0, 4096, Two},
             {r64k, M, 0, ?PAGE, Two},
             {ru, M, 3, 4097, Two},
             {rm, B, 15 * ?PAGE, 3 * ?PAGE, Big},
             {ri, I, 4096, 4096, Two},
             {rp, I, 0, 4096, Two}],
    ReadsOk = [wasm_memory:load_bytes(Mem, A, L) =:= binary:part(Src, A, L)
               || {_, Mem, A, L, Src} <- Reads],
    Times = [{K, median(fun() -> wasm_memory:load_bytes(Mem, A, L) end)}
             || {K, Mem, A, L, _} <- Reads],
    N = 20000,
    Table = [case X rem 3 of 0 -> null; _ -> {funcref, self, X} end
             || X <- lists:seq(1, N)],
    Snap = wasm_snapshot_file:encode(
             #{hash => <<0:256>>, version => ~"1", key => ~"k",
               shape => undefined, globals => [], tables => [Table],
               mems => [], dropped => {#{}, #{}}, hooks => #{}}),
    {ok, Lim} = wasm_snapshot_file:limits(),
    Decode = fun() -> wasm_snapshot_file:decode(Snap, Lim) end,
    DecodeOk = case Decode() of
                   {ok, #{tables := [P]}} -> byte_size(P) =:= 4 * N;
                   _ -> false
               end,
    D20 = median(Decode),
    W4k = words(wasm_memory, fun() -> wasm_memory:load_bytes(M, 0, 4096) end),
    W64k = words(wasm_memory, fun() -> wasm_memory:load_bytes(M, 0, ?PAGE) end),
    WD20 = words(wasm_snapshot_file, Decode),
    Gets = gets(fun() -> wasm_memory:load_bytes(M, 27, 4010) end),
    Fns = wasm_memory:module_info(functions),
    Ok = lists:all(fun(X) -> X end, [DecodeOk | ReadsOk]),
    io:format("~ts~n",
              [lists:join(" ",
                 [io_lib:format("~s_ns=~.1f", [K, T]) || {K, T} <- Times]
                 ++ [io_lib:format("d20_ns=~.1f", [D20]),
                     io_lib:format("w4k=~b w64k=~b wd20=~b gets_long=~b",
                                   [W4k, W64k, WD20, Gets]),
                     io_lib:format("comprehension=~b",
                                   [length([F || {run_bytes, 3} = F <- Fns])]),
                     io_lib:format("ok=~b", [bool(Ok)])])]),
    halt().

bool(true) -> 1;
bool(false) -> 0.

%% Nanoseconds a call: the median of 15 rounds after 3, a round being the
%% mean of enough calls to last about 5 ms.
median(F) ->
    {T0, _} = timer:tc(fun() -> loop(F, 10) end, nanosecond),
    K = max(5, round(5.0e6 / max(1, T0 / 10))),
    Round = fun() ->
                    {T, _} = timer:tc(fun() -> loop(F, K) end, nanosecond),
                    T / K
            end,
    _ = [Round() || _ <- lists:seq(1, 3)],
    Ts = lists:sort([Round() || _ <- lists:seq(1, 15)]),
    lists:nth(8, Ts).

loop(_F, 0) -> ok;
loop(F, K) -> _ = F(), loop(F, K - 1).

%% Heap words the functions of `Mod' allocate for one call of `F', in a
%% fresh process, as the suites count them.
words(Mod, F) ->
    traced(fun() ->
                   _ = erlang:trace_pattern({Mod, '_', '_'}, true,
                                            [call_memory]),
                   1 = erlang:trace(self(), true, [call]),
                   _ = F(),
                   1 = erlang:trace(self(), false, [call]),
                   W = lists:sum(
                         [Wd || {Fn, Ar} <- Mod:module_info(functions),
                                {call_memory, Rows}
                                    <- [erlang:trace_info({Mod, Fn, Ar},
                                                          call_memory)],
                                is_list(Rows),
                                {P, _, Wd} <- Rows, P =:= self()]),
                   _ = erlang:trace_pattern({Mod, '_', '_'}, false,
                                            [call_memory]),
                   W
           end).

%% The `atomics:get/2' calls of one call of `F', in a fresh process.
gets(F) ->
    traced(fun() ->
                   MFA = {atomics, get, 2},
                   _ = erlang:trace_pattern(MFA, true, [call_count]),
                   1 = erlang:trace(self(), true, [call]),
                   _ = F(),
                   1 = erlang:trace(self(), false, [call]),
                   {call_count, C} = erlang:trace_info(MFA, call_count),
                   _ = erlang:trace_pattern(MFA, false, [call_count]),
                   C
           end).

traced(G) ->
    Self = self(),
    {Pid, Ref} = spawn_monitor(fun() -> Self ! {self(), G()} end),
    receive
        {Pid, V} -> erlang:demonitor(Ref, [flush]), V;
        {'DOWN', Ref, process, Pid, Why} -> error(Why)
    end.
