#!/usr/bin/env escript
-mode(compile).
main([Dir]) ->
    {ok, [Counts]} = file:consult(filename:join(Dir, "counts.term")),
    {ok, [Seq]} = file:consult(filename:join(Dir, "seq.term")),
    NifT = lists:sum([N || {wasm_mem_nif, _, _, N} <- Counts]),
    Ent = [{kind(F), A, N} || {M, F, A, N} <- Counts, M =/= wasm_mem_nif],
    EntT = lists:sum([N || {_, _, N} <- Ent]),
    io:format("memory calls ~b, entries ~b~n", [NifT, EntT]),
    Kinds = lists:usort([K || {K, _, _} <- Ent]),
    [begin
         Ns = [N || {K1, _, N} <- Ent, K1 =:= K],
         Args = lists:sum([N * A || {K1, A, N} <- Ent, K1 =:= K]),
         T = lists:sum(Ns),
         io:format("  ~-6w entered-defs ~5b entered ~12b ~5.1f%  mean arity ~5.1f~n",
                   [K, length(Ns), T, T * 100 / EntT, Args / max(1, T)])
     end || K <- Kinds],
    Sum = fun(Pred) -> lists:sum([N || {K, _, N} <- Ent, Pred(atom_to_list(K))]) end,
    IsE = fun([_, $e | _]) -> true; (_) -> false end,
    Is1 = fun(S) -> lists:suffix("1", S) end,
    Cont = fun(S) -> hd(S) =/= $f andalso S =/= "other" andalso hd(S) =/= $i end,
    P = fun(L, X) -> io:format("~-52s ~12b ~5.1f% of entries~n", [L, X, X * 100 / EntT]) end,
    P("could answer values (block or if)", Sum(IsE)),
    P("  of those, small (up to 16 instructions)", Sum(fun([_, $e, $s | _]) -> true; (_) -> false end)),
    P("  of those, medium (17 to 64)", Sum(fun([_, $e, $m | _]) -> true; (_) -> false end)),
    P("  of those, big (65 to 256)", Sum(fun([_, $e, $b | _]) -> true; (_) -> false end)),
    P("  of those, huge (more)", Sum(fun([_, $e, $h | _]) -> true; (_) -> false end)),
    P("one call site", Sum(fun(S) -> Cont(S) andalso Is1(S) end)),
    P("one call site and could not answer values", Sum(fun(S) -> Cont(S) andalso Is1(S) andalso not IsE(S) end)),
    P("either", Sum(fun(S) -> Cont(S) andalso (Is1(S) orelse IsE(S)) end)),
    P("loop heads", Sum(fun(S) -> hd(S) =:= $l end)),
    P("neither, not a loop head", Sum(fun(S) -> Cont(S) andalso hd(S) =/= $l andalso not Is1(S) andalso not IsE(S) end)),
    Uni = [{T, N} || {{uni, T}, N} <- maps:to_list(Seq)],
    AccT = lists:sum([N || {T, N} <- Uni, is_atom(T)]),
    io:format("windows: accesses ~b~n", [AccT]),
    [begin
         Pairs = [{F, Near, N} || {{pair, V1, F, Near, _}, N} <- maps:to_list(Seq), V1 =:= V],
         G = fun(Pred) -> lists:sum([N || {F, Near, N} <- Pairs, Pred(F, Near)]) end,
         io:format("view ~-4w: ld64s pairs ~5.1f% of calls removed (contiguous ~4.1f%), st64 pairs ~4.1f% (contiguous ~4.1f%), "
                   "ld32 pairs ~4.1f%, other load pairs ~4.1f%, other store pairs ~4.1f%, rmw64 ~4.1f%~n",
                   [V, G(fun(F, _) -> F =:= ld64s end) * 100 / AccT,
                    G(fun(F, Nr) -> F =:= ld64s andalso Nr =:= contiguous end) * 100 / AccT,
                    G(fun(F, _) -> F =:= st64 end) * 100 / AccT,
                    G(fun(F, Nr) -> F =:= st64 andalso Nr =:= contiguous end) * 100 / AccT,
                    G(fun(F, _) -> F =:= ld32 end) * 100 / AccT,
                    G(fun(F, _) -> is_tuple(F) andalso element(1, F) =:= loads end) * 100 / AccT,
                    G(fun(F, _) -> is_tuple(F) andalso element(1, F) =:= stores end) * 100 / AccT,
                    lists:sum([N || {{rmw, V1, ld64s, st64, _}, N} <- maps:to_list(Seq), V1 =:= V]) * 100 / AccT])
     end || V <- [v0, ve, v1, ve1, va]].

kind(F) ->
    case atom_to_list(F) of
        "wasm_f_" ++ _ -> f;
        "wasm_" ++ R -> list_to_atom(hd(string:split(R, "_")));
        _ -> other
    end.
