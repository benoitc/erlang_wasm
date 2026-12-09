#!/usr/bin/env escript
-mode(compile).
main([In]) ->
    {ok, B} = file:read_file(In),
    Core = binary_to_term(B),
    {T, {ok, _, _}} = timer:tc(compile, forms,
                               [Core, [from_core, binary, return_errors,
                                       time]]),
    io:format("TOTAL ~.1f s~n", [T / 1.0e6]),
    halt().
