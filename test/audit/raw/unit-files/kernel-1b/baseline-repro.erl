-module(rep).
-export([main/1]).
%% The shape of unkernel function 16719, compiled and interpreted.
main(_) ->
    {ok, _} = application:ensure_all_started(wasm),
    Wat = ~"""
    (module
      (type $t3 (func (param i64 i64 i64)))
      (type $t1 (func (param i64) (result i32)))
      (memory 2048 2048)
      (table 4 funcref)
      (elem (i32.const 1) $target $other)
      (global $hits (mut i32) (i32.const 0))
      (func $target (type $t3) (global.set $hits (i32.add (global.get $hits) (i32.const 1))))
      (func $other (type $t1) (i32.const 7))
      (func $f (export "f") (param i64 i64 i64) (local i64)
        (i32.store (i32.wrap_i64 (local.get 1)) (i32.const 0))
        (i32.store (i32.wrap_i64 (local.get 2)) (i32.const 0))
        (local.tee 3 (i64.load (i32.wrap_i64 (i64.add (i64.load (i32.wrap_i64 (i64.add (local.get 0) (i64.const 40)))) (i64.const 40)))))
        (i64.const 0) (i64.ne)
        (if (then (call_indirect (type $t3) (local.get 0) (local.get 1) (local.get 2) (i32.wrap_i64 (local.get 3))))))
      (func (export "setup") (param $a i64) (param $b i64) (param $fp i64)
        (i64.store (i32.wrap_i64 (i64.add (local.get $a) (i64.const 40))) (local.get $b))
        (i64.store (i32.wrap_i64 (i64.add (local.get $b) (i64.const 40))) (local.get $fp)))
      (func (export "g") (param i64 i64 i64)
        (drop (ref.null func))
        (call $f (local.get 0) (local.get 1) (local.get 2)))
      (func (export "hits") (result i32) (global.get $hits)))
    """,
    {ok, P} = wasm_wat:module(Wat), {ok, M} = wasm_validate:module(P),
    Opts = #{compile => true, compile_whole => true, compile_sync => true, compile_after => 1, compile_quality => baseline},
    Hi = fun(X) -> 16#FFFFFFFF00000000 + X - (1 bsl 64) end,
    Addrs = [1000, 65536 - 40, 1048576 - 40, 1048576 + 8, 8388608 - 44, 8388608 + 1000,
             50000000, 50000000 + 3, 67108864 - 40, 100000000, 134217728 - 4096],
    Cases = [{A, B, Fp, P1, P2, Hb}
             || A <- Addrs, B <- [3000, 16777216 + 8, 120000000],
                Fp <- [1, 16#100000001], {P1, P2} <- [{150000, 150008}, {90000000, 90000008}],
                Hb <- [false, true]],
    Bad = lists:filtermap(fun({A0, B0, Fp, P1, P2, Hb}) ->
         {A, B} = case Hb of true -> {Hi(A0), Hi(B0)}; false -> {A0, B0} end,
         R = [begin
                  {ok, I} = wasm:instantiate(M, #{}, O),
                  _ = wasm:call(I, ~"hits", []), _ = wasm:call(I, ~"hits", []),
                  {ok, []} = wasm:call(I, ~"setup", [A, B, Fp]),
                  _ = wasm:call(I, ~"f", [A, P1, P2]),
                  Out = [wasm:call(I, ~"g", [A, P1, P2]) || _ <- [1, 2]],
                  {ok, [H]} = wasm:call(I, ~"hits", []),
                  ok = wasm:destroy(I),
                  {Out, H}
              end || O <- [#{}, Opts]],
         case R of [X, X] -> false; _ -> {true, {A0, B0, Fp, Hb, R}} end
     end, Cases),
    io:format("cases ~b differing ~b~n~p~n", [length(Cases), length(Bad), lists:sublist(Bad, 5)]),
    io:format("counts ~0p~n", [wasm_jit:counts()]),
    halt().
