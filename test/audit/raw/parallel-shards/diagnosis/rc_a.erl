-module(rc_a).
-export([run/2, f/2]).
%% N calls of f, local or remote; f is exported either way.
run(local, N) -> loop_l(N, 0);
run(remote, N) -> loop_r(N, 0).
loop_l(0, A) -> A;
loop_l(N, A) -> loop_l(N - 1, f(N band 255, A) band 16#FFFFFFFF).
loop_r(0, A) -> A;
loop_r(N, A) -> loop_r(N - 1, rc_b:f(N band 255, A) band 16#FFFFFFFF).
f(X, A) when is_integer(X), is_integer(A) -> A + X * 3 + 1.
