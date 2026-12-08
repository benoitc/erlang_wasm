#!/usr/bin/env escript
%% Measurement only. Compare two jdcount.escript outputs (base, change) over
%% the functions with the most entries in a Step 1 counted run.
%%
%% usage: jdcmp.escript BASE_JD.term CHANGE_JD.term DYN.term TOP
-mode(compile).

main([BF, CF, DF, TopS]) ->
    B = load(BF), C = load(CF),
    {ok, [#{counts := Cs}]} = file:consult(DF),
    Entries = lists:foldl(
                fun({M, F, A, N}, Acc) when M =/= wasm_exec,
                                            M =/= wasm_mem_nif,
                                            M =/= bsa_mark ->
                        K = {atom_to_binary(F), A},
                        maps:update_with(K, fun(V) -> V + N end, N, Acc);
                   (_, Acc) -> Acc
                end, #{}, Cs),
    Tot = fun(M) -> lists:sum([T || #{total := T} <- maps:values(M)]) end,
    io:format("ARM64 instructions in the unit: base ~b change ~b (~.3f)~n",
              [Tot(B), Tot(C), Tot(C) / Tot(B)]),
    %% Weighted by entries: what one counted run executes at most.
    W = fun(M) -> lists:sum([maps:get(total, maps:get(K, M, #{total => 0})) * E
                             || {K, E} <- maps:to_list(Entries)]) end,
    io:format("entries x instructions: base ~b change ~b (~.3f)~n",
              [W(B), W(C), W(C) / max(1, W(B))]),
    Top = lists:sublist(lists:reverse(lists:keysort(2, maps:to_list(Entries))),
                        list_to_integer(TopS)),
    io:format("~n~-22s ~14s ~8s ~8s ~7s~n",
              ["function", "entries", "base", "change", "ratio"]),
    [begin
         Tb = maps:get(total, maps:get(K, B, #{total => 0})),
         Tc = maps:get(total, maps:get(K, C, #{total => 0})),
         io:format("~-22s ~14b ~8b ~8b ~7.3f~n",
                   [io_lib:format("~s/~b", [F, A]), E, Tb, Tc,
                    Tc / max(1, Tb)])
     end || {{F, A} = K, E} <- Top],
    %% Per BEAM instruction kind, summed over the whole unit.
    Ops = fun(M) -> lists:foldl(
                      fun(#{ops := O}, Acc) ->
                              maps:fold(fun(K, V, A2) ->
                                                maps:update_with(K, fun(X) -> X + V end,
                                                                 V, A2)
                                        end, Acc, O)
                      end, #{}, maps:values(M)) end,
    OB = Ops(B), OC = Ops(C),
    D = [{K, maps:get(K, OB, 0), maps:get(K, OC, 0)}
         || K <- lists:usort(maps:keys(OB) ++ maps:keys(OC))],
    Big = lists:sublist(lists:sort(fun({_, X1, Y1}, {_, X2, Y2}) ->
                                           abs(Y1 - X1) >= abs(Y2 - X2)
                                   end, D), 16),
    io:format("~nARM64 instructions by BEAM instruction, largest changes:~n"),
    [io:format("  ~-34s ~10b ~10b ~10b~n", [K, X, Y, Y - X])
     || {K, X, Y} <- Big],
    halt().

load(F) -> {ok, B} = file:read_file(F), binary_to_term(B).
