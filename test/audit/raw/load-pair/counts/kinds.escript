#!/usr/bin/env escript
-mode(compile).
main([Dir]) ->
    {ok, [Counts]} = file:consult(filename:join(Dir, "counts.term")),
    {ok, [Seq]} = file:consult(filename:join(Dir, "seq.term")),
    io:format("== whole lookup, calls counted~n"),
    Nif = [{F, N} || {wasm_mem_nif, F, _, N} <- Counts],
    NifT = lists:sum([N || {_, N} <- Nif]),
    io:format("memory library calls: ~b~n", [NifT]),
    [io:format("  ~-10w ~12b ~5.1f%~n", [F, N, N * 100 / NifT]) || {N, F} <- lists:reverse(lists:sort([{N, F} || {F, N} <- Nif]))],
    Ent = [{kind(F), A, N} || {M, F, A, N} <- Counts, M =/= wasm_mem_nif],
    Kinds = lists:usort([K || {K, _, _} <- Ent]),
    EntT = lists:sum([N || {_, _, N} <- Ent]),
    io:format("entries of the unit's functions: ~b (~.2f per memory call)~n", [EntT, EntT / NifT]),
    [begin
         Ns = [N || {K1, _, N} <- Ent, K1 =:= K],
         Args = lists:sum([N * A || {K1, A, N} <- Ent, K1 =:= K]),
         T = lists:sum(Ns),
         io:format("  ~-6w defined ~5b entered ~12b ~5.1f%  mean arity ~5.1f~n",
                   [K, length(Ns), T, T * 100 / EntT, Args / max(1, T)])
     end || K <- Kinds],
    io:format("  static: defined in the unit by kind (entered at least once)~n"),
    io:format("== windows~n"),
    Uni = [{T, N} || {{uni, T}, N} <- maps:to_list(Seq)],
    UT = lists:sum([N || {_, N} <- Uni]),
    Acc = [{T, N} || {T, N} <- Uni, is_atom(T)],
    AccT = lists:sum([N || {_, N} <- Acc]),
    io:format("events ~b, memory accesses ~b~n", [UT, AccT]),
    [io:format("  ~-22w ~9b ~5.1f%~n", [T, N, N * 100 / UT]) || {N, T} <- lists:reverse(lists:sort([{N, T} || {T, N} <- Uni]))],
    [begin
         io:format("view ~w (~s)~n", [V, D]),
         Pairs = [{K, N} || {{pair, V1, F, Near, Thru}, N} <- maps:to_list(Seq), V1 =:= V, K <- [{F, Near, Thru}]],
         [io:format("  pair ~-28w ~-10w ~-8w ~9b  ~5.1f% of accesses~n", [F, Near, Thru, N, N * 200 / AccT])
          || {N, {F, Near, Thru}} <- lists:reverse(lists:sort([{N, K} || {K, N} <- Pairs])), N * 200 / AccT >= 0.1],
         PT = lists:sum([N || {_, N} <- Pairs]),
         Same = lists:sum([N || {{F, _, _}, N} <- Pairs, is_atom(F)]),
         io:format("  all pairs ~b: ~.1f% of accesses in a pair; one op twice ~.1f%~n", [PT, PT * 200 / AccT, Same * 200 / AccT]),
         Rmw = [{{F0, F, Thru}, N} || {{rmw, V1, F0, F, Thru}, N} <- maps:to_list(Seq), V1 =:= V],
         [io:format("  load then store, one address ~-20w ~9b  ~5.1f% of accesses~n", [K, N, N * 200 / AccT]) || {K, N} <- lists:sort(Rmw)]
     end || {V, D} <- [{v0, "no entry between"}, {vp, "through joins of branch-free ifs"}, {va, "through any continuation"}]],
    io:format("load directly followed by a store to its address:~n"),
    [io:format("  ~w ~b ~5.1f% of accesses~n", [K, N, N * 200 / AccT]) || {{rmw_adjacent, _, _} = K, N} <- lists:sort(maps:to_list(Seq))],
    io:format("what follows a memory access (next event of the process):~n"),
    Bi = [{P, T, N} || {{bi, P, T}, N} <- maps:to_list(Seq)],
    After = lists:foldl(fun({P, T, N}, A) when is_atom(P), P =/= start ->
                                C = case T of {enter, K} -> {enter, K}; {nif, _} -> other_nif; _ -> access end,
                                maps:update_with(C, fun(X) -> X + N end, N, A);
                           (_, A) -> A end, #{}, Bi),
    AT = lists:sum(maps:values(After)),
    [io:format("  ~-16w ~9b ~5.1f%~n", [K, N, N * 100 / AT]) || {N, K} <- lists:reverse(lists:sort([{N, K} || K := N <- After]))],
    io:format("arguments passed at entries (windows): ~p~n", [[{K, N, maps:get({uni, {enter, K}}, Seq, 0)} || {{args, K}, N} <- lists:sort(maps:to_list(Seq))]]).

kind(F) ->
    case atom_to_list(F) of
        "wasm_f_" ++ _ -> f;
        "wasm_" ++ R -> list_to_atom(hd(string:split(R, "_")));
        _ -> other
    end.
