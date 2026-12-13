#!/usr/bin/env escript
%% The memory kernels for the NIF safety gates, on the engine
%% (`execution => native`), one launch:
%%
%%   escript memk.escript
%%
%% Each line is a kernel and the minimum of five rounds in this launch, in
%% microseconds. Scalar kernels make 2^22 accesses, at an offset of 0 or one
%% that crosses a word; `fill', `copy' and `copy_mis' (destination one byte
%% off the source's alignment) move SIZE bytes REPS times in the engine, and
%% `nif_fill' and `nif_copy' the same through the memory NIF, as an
%% interpreted guest on a native memory does. `shared/K' is K processes
%% copying the same 64 KiB of one native memory 512 times each, as threads
%% sharing a memory do, the slowest process's time. The engine takes no
%% shared memory, so that one is the NIF's. `release' is a gigabyte filled,
%% then given back, the giving back timed.
-mode(compile).

wat() -> ~"(module
  (memory 600)
  (func (export \"ld32\") (param $n i32) (param $o i32) (result i32)
    (local $i i32) (local $a i32)
    (loop $l
      (local.set $a (i32.add (local.get $a) (i32.load (i32.add (local.get $o)
        (i32.and (i32.shl (local.get $i) (i32.const 2))
                 (i32.const 0xFFFFF))))))
      (local.set $i (i32.add (local.get $i) (i32.const 1)))
      (br_if $l (i32.lt_u (local.get $i) (local.get $n))))
    (local.get $a))
  (func (export \"ld64\") (param $n i32) (param $o i32) (result i64)
    (local $i i32) (local $a i64)
    (loop $l
      (local.set $a (i64.add (local.get $a) (i64.load (i32.add (local.get $o)
        (i32.and (i32.shl (local.get $i) (i32.const 3))
                 (i32.const 0xFFFFF))))))
      (local.set $i (i32.add (local.get $i) (i32.const 1)))
      (br_if $l (i32.lt_u (local.get $i) (local.get $n))))
    (local.get $a))
  (func (export \"st32\") (param $n i32) (param $o i32)
    (local $i i32)
    (loop $l
      (i32.store (i32.add (local.get $o)
        (i32.and (i32.shl (local.get $i) (i32.const 2)) (i32.const 0xFFFFF)))
        (local.get $i))
      (local.set $i (i32.add (local.get $i) (i32.const 1)))
      (br_if $l (i32.lt_u (local.get $i) (local.get $n)))))
  (func (export \"st64\") (param $n i32) (param $o i32)
    (local $i i32)
    (loop $l
      (i64.store (i32.add (local.get $o)
        (i32.and (i32.shl (local.get $i) (i32.const 3)) (i32.const 0xFFFFF)))
        (i64.extend_i32_u (local.get $i)))
      (local.set $i (i32.add (local.get $i) (i32.const 1)))
      (br_if $l (i32.lt_u (local.get $i) (local.get $n)))))
  (func (export \"fill\") (param $size i32) (param $reps i32)
    (loop $l
      (memory.fill (i32.const 0) (i32.const 7) (local.get $size))
      (local.set $reps (i32.sub (local.get $reps) (i32.const 1)))
      (br_if $l (local.get $reps))))
  (func (export \"copy\") (param $size i32) (param $reps i32) (param $d i32)
    (loop $l
      (memory.copy (local.get $d) (i32.const 0) (local.get $size))
      (local.set $reps (i32.sub (local.get $reps) (i32.const 1)))
      (br_if $l (local.get $reps)))))".

main(_) ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, M} = wasm:load({wat, wat()}),
    {ok, I} = wasm:instantiate(M, #{}, #{execution => native}),
    N = 1 bsl 22,
    Scalar = [{K, F, O} || {F, Os} <- [{~"ld32", [0, 1]}, {~"ld64", [0, 3]},
                                        {~"st32", [0, 1]}, {~"st64", [0, 3]}],
                           O <- Os,
                           K <- [io_lib:format("~s+~b", [F, O])]],
    _ = [line(K, fun() -> {ok, _} = wasm:call(I, F, [N, O]) end)
         || {K, F, O} <- Scalar],
    Sizes = [{64, 65536}, {4096, 4096}, {65536, 256}, {1 bsl 20, 16},
             {16 bsl 20, 1}],
    _ = [line(io_lib:format("fill/~b", [S]),
              fun() -> {ok, []} = wasm:call(I, ~"fill", [S, R]) end)
         || {S, R} <- Sizes],
    _ = [line(io_lib:format("~s/~b", [K, S]),
              fun() -> {ok, []} = wasm:call(I, ~"copy", [S, R, D]) end)
         || {S, R} <- Sizes, {K, D} <- [{"copy", 16 bsl 20},
                                        {"copy_mis", (16 bsl 20) + 1}]],
    {ok, Nif} = wasm_mem_nif:new(600 * 65536, 600 * 65536),
    _ = [line(io_lib:format("nif_fill/~b", [S]),
              fun() -> reps(R, fun() ->
                                       ok = wasm_mem_nif:fill(Nif, 0, 7, S)
                               end) end)
         || {S, R} <- Sizes],
    _ = [line(io_lib:format("nif_~s/~b", [K, S]),
              fun() -> reps(R, fun() ->
                                       ok = wasm_mem_nif:copy(Nif, D, Nif, 0,
                                                              S)
                               end) end)
         || {S, R} <- Sizes, {K, D} <- [{"copy", 16 bsl 20},
                                        {"copy_mis", (16 bsl 20) + 1}]],
    _ = [line(io_lib:format("shared/~b", [K]), fun() -> shared(Nif, K) end)
         || K <- [1, 2, 4]],
    io:format("release ~b~n", [lists:min([release() || _ <- lists:seq(1, 3)])]),
    ok.

release() ->
    {ok, M} = wasm_mem_nif:new(1 bsl 30, 1 bsl 30),
    ok = wasm_mem_nif:fill(M, 0, 1, 1 bsl 30),
    remap = wasm_mem_nif:retire(M),
    {T, ok} = timer:tc(wasm_mem_nif, finish_release, [M]),
    T.

reps(0, _) -> ok;
reps(N, F) -> F(), reps(N - 1, F).

%% K processes on one native memory, each copying the same 64 KiB to the
%% next 64 KiB and back, 512 times: the slowest of them.
shared(Nif, K) ->
    Self = self(),
    Ps = [spawn_link(fun() ->
                             receive go -> ok end,
                             {T, _} = timer:tc(fun() ->
                                 reps(256, fun() ->
                                     ok = wasm_mem_nif:copy(Nif, 65536, Nif,
                                                            0, 65536),
                                     ok = wasm_mem_nif:copy(Nif, 0, Nif,
                                                            65536, 65536)
                                 end)
                             end),
                             Self ! {self(), T}
                     end) || _ <- lists:seq(1, K)],
    _ = [P ! go || P <- Ps],
    lists:max([receive {P, T} -> T end || P <- Ps]).

line(K, F) ->
    _ = F(),
    Ts = [element(1, timer:tc(F)) || _ <- lists:seq(1, 5)],
    io:format("~s ~b~n", [K, lists:min(Ts)]).
