#!/usr/bin/env escript
main([Dir]) ->
    {ok, [Counts]} = file:consult(filename:join(Dir, "counts.term")),
    Nif = maps:from_list([{F, N} || {wasm_mem_nif, F, _, N} <- Counts]),
    G = fun(K) -> maps:get(K, Nif, 0) end,
    Marks = G(size) + G(reserved) + G(ld16s) + G(ld32s),
    Real = lists:sum(maps:values(Nif)) - Marks,
    P = fun(L, X) -> io:format("~-46s ~12b  ~5.2f% of memory calls~n", [L, X, X * 100 / Real]) end,
    io:format("memory calls, marks taken off: ~b (ld64s ~b, st64 ~b)~n", [Real, G(ld64s), G(st64)]),
    P("i64 load pairs, first result on the stack", G(size)),
    P("i64 load pairs, first result put in a local", G(reserved)),
    P("i64 store pairs", G(ld16s)),
    P("pairs of another one operation (less 111,461)", G(ld32s) - 111461),
    io:format("i64 loads in a pair: ~.1f% of i64 loads; i64 stores in a pair: ~.1f% of i64 stores~n",
              [(G(size) + G(reserved)) * 200 / G(ld64s), G(ld16s) * 200 / G(st64)]).
