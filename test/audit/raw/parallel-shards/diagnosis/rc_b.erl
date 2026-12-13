-module(rc_b).
-export([f/2]).
f(X, A) when is_integer(X), is_integer(A) -> A + X * 3 + 1.
