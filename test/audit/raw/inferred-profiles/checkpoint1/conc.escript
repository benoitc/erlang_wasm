#!/usr/bin/env escript
%% Measurement only. Per wasm function of one compiled unit: its work in a
%% counted run (entries of the function and of every continuation lifted
%% from it, from call_count) against its size (BEAM instructions of the
%% same functions, from scope.escript). Prints how concentrated work is.
%%
%% usage: conc.escript CORE.bin SCOPE.term DYN.term NOTE.term REQS
-mode(compile).

main([CoreF, ScopeF, DynF, NoteF, Reqs]) ->
    {ok, CB} = file:read_file(CoreF),
    Core = binary_to_term(CB),
    Defs = [{{cerl:fname_id(N), cerl:fname_arity(N)}, F}
            || {N, F} <- cerl:module_defs(Core)],
    Calls = maps:from_list([{K, callees(F)} || {K, F} <- Defs]),
    Owner = owners(Calls),
    {ok, SB} = file:read_file(ScopeF),
    #{funs := Funs} = binary_to_term(SB),
    Size = maps:from_list([{K, maps:get(instrs, A, 0)} || {K, _, A} <- Funs]),
    {ok, [#{counts := Counts, units := [Unit]}]} = file:consult(DynF),
    Work = maps:from_list([{{F, A}, N} || {M, F, A, N} <- Counts,
                                          M =:= Unit]),
    {ok, [Note | _]} = file:consult(NoteF),
    Idx = maps:from_list([{P, I} || {I, P, _, _} <- Note]),
    Ps = lists:usort(maps:values(Owner)),
    Rows = [row(P, Owner, Size, Work, Idx) || P <- Ps],
    R = list_to_integer(Reqs),
    report(Rows, R).

row(P, Owner, Size, Work, Idx) ->
    Ks = [K || {K, O} <- maps:to_list(Owner), O =:= P],
    Ent = lists:sum([maps:get(K, Work, 0) || {F, _} = K <- Ks,
                     F =:= P]),
    W = lists:sum([maps:get(K, Work, 0) || K <- Ks]),
    S = lists:sum([maps:get(K, Size, 0) || K <- Ks]),
    #{pos => P, idx => maps:get(P, Idx, -1), work => W, entries => Ent,
      size => S, conts => length(Ks)}.

report(Rows, R) ->
    TW = lists:sum([W || #{work := W} <- Rows]),
    TS = lists:sum([S || #{size := S} <- Rows]),
    N = length(Rows),
    io:format("functions ~b, BEAM instructions ~b, work ~b (~.1f per "
              "request)~n", [N, TS, TW, TW / R]),
    Zero = [X || #{work := 0} = X <- Rows],
    io:format("ran 0 times in the counted run: ~b functions, ~.1f% of "
              "instructions~n", [length(Zero), pct(sz(Zero), TS)]),
    Once = [X || #{work := W} = X <- Rows, W > 0, W =< R],
    io:format("at most once per request: ~b functions, ~.1f% of "
              "instructions, ~.2f% of work~n",
              [length(Once), pct(sz(Once), TS), pct(wk(Once), TW)]),
    ByD = lists:sort(fun(#{work := A, size := SA}, #{work := B, size := SB})
                       -> A * max(SB, 1) >= B * max(SA, 1) end, Rows),
    [io:format("top ~b% of instructions by work/size holds ~.1f% of "
               "work~n", [P, pct(within(ByD, TS * P / 100), TW)])
     || P <- [5, 10, 25, 50]],
    [begin
         {K, Sz} = reach(ByD, TW * P / 100),
         io:format("~b% of work: ~b functions, ~.1f% of instructions~n",
                   [P, K, pct(Sz, TS)])
     end || P <- [90, 99, 100]],
    Probe = [list_to_integer(X) || X <- string:lexemes(os:getenv("PROBE", ""), ",")],
    [case [{Rank, X} || {Rank, #{idx := I} = X} <- lists:enumerate(ByD), I =:= Want] of
         [{Rank, #{work := W, size := S, entries := E}}] ->
             {Kc, _} = reach(ByD, TW * 99 / 100),
             io:format("fn ~b: rank ~b of ~b by work/size (99% cut at ~b), "
                       "entries ~b, work ~b, instructions ~b~n",
                       [Want, Rank, N, Kc, E, W, S]);
         [] -> io:format("fn ~b: not in unit~n", [Want])
     end || Want <- Probe],
    ok.

sz(L) -> lists:sum([S || #{size := S} <- L]).
wk(L) -> lists:sum([W || #{work := W} <- L]).
pct(_, 0) -> 0.0;
pct(A, B) -> 100 * A / B.

within(L, Cap) -> within(L, Cap, 0, 0).
within([#{size := S, work := W} | T], Cap, Acc, WA) when Acc + S =< Cap ->
    within(T, Cap, Acc + S, WA + W);
within(_, _, _, WA) -> WA.

reach(L, Need) -> reach(L, Need, 0, 0, 0).
reach(_, Need, W, K, S) when W >= Need, K > 0 -> {K, S};
reach([], _, _, K, S) -> {K, S};
reach([#{size := Sz, work := Wx} | T], Need, W, K, S) ->
    reach(T, Need, W + Wx, K + 1, S + Sz).

callees(F) ->
    cerl_trees:fold(fun(N, Acc) ->
                            case cerl:type(N) of
                                apply ->
                                    Op = cerl:apply_op(N),
                                    case cerl:is_c_fname(Op) of
                                        true -> [{cerl:fname_id(Op),
                                                  cerl:fname_arity(Op)}
                                                 | Acc];
                                        false -> Acc
                                    end;
                                _ -> Acc
                            end
                    end, [], F).

%% A continuation belongs to the wasm function it is reached from through
%% continuations only.
owners(Calls) ->
    Roots = [K || {F, _} = K <- maps:keys(Calls), is_f(F)],
    lists:foldl(fun({F, _} = K, Acc) -> walk([K], F, Calls, Acc) end,
                #{}, Roots).

walk([], _, _, Acc) -> Acc;
walk([K | T], P, Calls, Acc) when is_map_key(K, Acc) -> walk(T, P, Calls, Acc);
walk([K | T], P, Calls, Acc) ->
    Next = [C || {F, _} = C <- maps:get(K, Calls, []), is_k(F)],
    walk(Next ++ T, P, Calls, Acc#{K => P}).

is_f(A) -> lists:prefix("wasm_f_", atom_to_list(A)).
is_k(A) -> lists:prefix("wasm_k_", atom_to_list(A)).
