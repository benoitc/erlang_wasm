#!/usr/bin/env escript
%% Measurement only. Join scope.escript's static counts with a counted run's
%% function entries and print static and execution-weighted totals.
%%
%% usage: report.escript SCOPE.term [DYN.term] [TOP]
%%   DYN.term holds #{counts => [{M, F, A, N}]}; entries are matched by {F, A}.
%%   The weighted figure is entries x static sites per function: an upper
%%   bound, since a site in an arm not taken counts too.
-mode(compile).

main([Scope]) -> report(Scope, none, 20);
main([Scope, Dyn]) -> report(Scope, Dyn, 20);
main([Scope, Dyn, Top]) -> report(Scope, Dyn, list_to_integer(Top)).

report(ScopeF, DynF, Top) ->
    {ok, B} = file:read_file(ScopeF),
    #{module := Mod, funs := Funs} = binary_to_term(B),
    {Entries, Exec} = entries(DynF),
    io:format("module ~s, ~b functions~n", [Mod, length(Funs)]),
    W = fun(K) -> maps:get(K, Entries, 0) end,
    %% Sum every key of core and asm maps, static and weighted.
    Tot = lists:foldl(
            fun({K, C, A}, Acc) ->
                    E = W(K),
                    M = maps:merge(maps:without([arity, nif_binding], C),
                                   maps:without([instrs, frame], A)),
                    maps:fold(fun(Key, N, Acc1) when is_integer(N) ->
                                      maps:update_with(
                                        Key, fun({S, D}) -> {S + N, D + N * E} end,
                                        {N, N * E}, Acc1);
                                 (_, _, Acc1) -> Acc1
                              end, Acc, M)
            end, #{}, Funs),
    TotalEntries = lists:sum(maps:values(Entries)),
    io:format("function entries in the counted run: ~s~n", [n(TotalEntries)]),
    section("arithmetic by operand class", Tot,
            fun({arith, _, _}) -> true; (_) -> false end),
    section("value comparisons (booleans built)", Tot,
            fun({bool, _, _}) -> true; (_) -> false end),
    section("tests by operand class", Tot,
            fun({test, _, _}) -> true; (_) -> false end),
    section("core sites", Tot,
            fun({nif, _}) -> true; ({exec, _}) -> true; ({exec, _, _}) -> true;
               (unsigned64) -> true; (wrap_sum64) -> true;
               ({atomics, _}) -> true; (_) -> false end),
    section("calls and data", Tot,
            fun({call_ext, _, _, _}) -> true; (local_call) -> true;
               (pair_return) -> true; ({tuple, _}) -> true; (cons) -> true;
               (get_list) -> true; (get_tuple_element) -> true;
               (move_to_y) -> true; (move_from_y) -> true;
               ({narrow_spill, _}) -> true; (_) -> false end),
    Nb = [{K, W(K)} || {K, C, _} <- Funs, maps:get(nif_binding, C, false)],
    io:format("~nfunctions with a nif_binding entry: ~b, entries ~s~n",
              [length(Nb), n(lists:sum([E || {_, E} <- Nb]))]),
    Ar = [{maps:get(arity, C, 0), W(K)} || {K, C, _} <- Funs],
    io:format("entries weighted by arity: ~s (mean arity at entry ~.2f)~n",
              [n(lists:sum([A * E || {A, E} <- Ar])),
               lists:sum([A * E || {A, E} <- Ar]) / max(1, TotalEntries)]),
    io:format("~nremote calls counted (global):~n", []),
    [io:format("  ~p:~p/~b ~s~n", [M, F, A, n(N)])
     || {M, F, A, N} <- lists:reverse(lists:keysort(4, Exec))],
    io:format("~ntop ~b functions by entries:~n", [Top]),
    Hot = lists:sublist(lists:reverse(lists:keysort(2, maps:to_list(Entries))),
                        Top),
    [begin
         {_, C, A} = lists:keyfind(K, 1, Funs),
         io:format("  ~p ~s instrs ~b frame ~b arity ~b~n",
                   [K, n(E), maps:get(instrs, A, 0), maps:get(frame, A, 0),
                    maps:get(arity, C, 0)])
     end || {K, E} <- Hot, lists:keymember(K, 1, Funs)],
    halt().

entries(none) -> {#{}, []};
entries(F) ->
    {ok, [#{counts := Cs} | _]} = file:consult(F),
    Unit = [{{Fn, A}, N} || {M, Fn, A, N} <- Cs,
                            M =/= wasm_exec, M =/= wasm_mem_nif, M =/= bsa_mark],
    Exec = [C || {M, _, _, _} = C <- Cs,
                 M =:= wasm_exec orelse M =:= wasm_mem_nif orelse M =:= bsa_mark],
    {lists:foldl(fun({K, N}, Acc) ->
                         maps:update_with(K, fun(V) -> V + N end, N, Acc)
                 end, #{}, Unit), Exec}.

section(Title, Tot, Pred) ->
    io:format("~n~s:~n~-44s ~14s ~16s~n", [Title, "", "static", "weighted"]),
    Rows = lists:sort([{K, V} || {K, V} <- maps:to_list(Tot), Pred(K)]),
    [io:format("  ~-42s ~14s ~16s~n", [io_lib:format("~p", [K]), n(S), n(D)])
     || {K, {S, D}} <- Rows],
    ok.

n(N) when is_integer(N) ->
    S = integer_to_list(N),
    L = length(S),
    lists:flatten([[C | case (L - I) rem 3 =:= 0 andalso I < L of
                            true -> ","; false -> "" end]
                   || {C, I} <- lists:zip(S, lists:seq(1, L))]).
