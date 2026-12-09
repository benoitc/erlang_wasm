-module(t1).
-export([loop/3, f/1]).
loop(I, N, Acc) when I >= N -> Acc;
loop(I, N, Acc) ->
    A1 = (Acc + ((I * 3) band 16#FFFFFFFF)) band 16#FFFFFFFF,
    A2 = A1 bxor (A1 bsr 7),
    loop((I + 1) band 16#FFFFFFFF, N, A2).
f(X) when is_float(X) -> X * 2.0 + 1.0.
