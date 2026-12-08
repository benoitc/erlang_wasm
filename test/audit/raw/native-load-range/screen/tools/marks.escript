#!/usr/bin/env escript
%% Measurement only. Read one workload's base counts and marked counts.
%%
%% usage: marks.escript BASE_DYN.term MARK_DYN.term NOTE.term
-mode(compile).

main([BaseF, MarkF, NoteF]) ->
    {ok, [#{counts := BC}]} = file:consult(BaseF),
    {ok, [#{counts := MC, marks := Marks}]} = file:consult(MarkF),
    Notes = case file:consult(NoteF) of
                {ok, Ns} -> lists:append(Ns);
                _ -> []
            end,
    Unit = fun(Cs) -> [{{F, A}, N} || {M, F, A, N} <- Cs,
                                      M =/= wasm_exec, M =/= wasm_mem_nif,
                                      M =/= bsa_mark] end,
    Entries = lists:sum([N || {_, N} <- Unit(BC)]),
    Nif = lists:sum([N || {wasm_mem_nif, _, _, N} <- BC]),
    io:format("base: function entries ~s, memory library calls ~s~n",
              [n(Entries), n(Nif)]),
    io:format("memory library by call:~n"),
    [io:format("  ~p ~s~n", [F, n(N)])
     || {wasm_mem_nif, F, _, N} <- lists:reverse(lists:keysort(4, BC)),
        N > Nif div 1000],
    M = maps:from_list(Marks),
    Get = fun(K) -> maps:get(K, M, 0) end,
    Sum = fun(P) -> lists:sum([V || {K, V} <- Marks, P(K)]) end,
    io:format("~nTrack A sites executed (marked run):~n"),
    [io:format("  ~-34s ~s~n", [io_lib:format("~p", [K]), n(V)])
     || {K, V} <- Marks,
        case K of
            {nload, _, _} -> true; {nload_cold, _, _} -> true;
            ld64s_2 -> true; {unsigned64, _} -> true; wrap_sum64 -> true;
            global_get -> true; _ -> false
        end],
    io:format("~nTrack C, op1/op2 from generated code:~n"),
    [io:format("  ~-34s ~s~n", [io_lib:format("~p", [K]), n(V)])
     || {K, V} <- lists:reverse(lists:keysort(2, Marks)),
        case K of {op1, _} -> true; {op2, _} -> true; {op2f, _} -> true;
            _ -> false end],
    io:format("~nTrack C, i32 pairs one call could take:~n"),
    [io:format("  ~-34s ~s~n", [io_lib:format("~p", [K]), n(V)])
     || {K, V} <- Marks, element(1, K) =:= pair],
    io:format("  i32 loads ~s, i32 stores ~s (all nload 4 u32 / st32)~n",
              [n(Get({nload, 4, u32})),
               n(lists:sum([N || {wasm_mem_nif, st32, _, N} <- MC]))]),
    Same = fun(T) -> {Sum(fun({{X, _}, true}) when X =:= T -> true;
                             ({X, true}) when X =:= T -> true;
                             (_) -> false end),
                      Sum(fun({{X, _}, false}) when X =:= T -> true;
                             ({X, false}) when X =:= T -> true;
                             (_) -> false end)} end,
    io:format("~nTrack B, state handed back unchanged / changed:~n"),
    [begin {S, C} = Same(T),
           io:format("  ~-10s ~s / ~s (~.1f% unchanged)~n",
                     [T, n(S), n(C), 100 * S / max(1, S + C)])
     end || T <- [mut, out, entry, carry]],
    %% Per callee: which stateful functions ever hand back a changed state.
    Callees = lists:foldl(
                fun({{{mut, P}, B}, V}, Acc) ->
                        maps:update_with(P, fun({S, C}) ->
                                                    case B of true -> {S + V, C};
                                                        false -> {S, C + V} end
                                            end,
                                         case B of true -> {V, 0};
                                             false -> {0, V} end, Acc);
                   (_, Acc) -> Acc
                end, #{}, Marks),
    Never = [P || {P, {_, 0}} <- maps:to_list(Callees)],
    NeverCalls = lists:sum([S || {P, {S, 0}} <- maps:to_list(Callees),
                                 lists:member(P, Never)]),
    io:format("  callees called inside the unit: ~b, never changed it: ~b "
              "(~s of the calls)~n",
              [map_size(Callees), length(Never), n(NeverCalls)]),
    %% Row (a) from the note, weighted by the base run's entries.
    case Notes of
        [] -> io:format("~nno note~n");
        _ ->
            E = maps:from_list(Unit(BC)),
            EntryOf = fun(Name) ->
                              lists:sum([N || {{F, _}, N} <- maps:to_list(E),
                                              F =:= Name])
                      end,
            St = [{Name, RO} || {_, Name, stateful, RO} <- Notes],
            StE = lists:sum([EntryOf(Nm) || {Nm, _} <- St]),
            RoE = lists:sum([EntryOf(Nm) || {Nm, true} <- St]),
            io:format("~nrow (a): stateful functions ~b, read-only or "
                      "slot-only ~b; entries ~s of ~s (~.1f%)~n",
                      [length(St), length([x || {_, true} <- St]), n(RoE),
                       n(StE), 100 * RoE / max(1, StE)]),
            io:format("shapes: ~p~n",
                      [lists:foldl(fun({_, _, Sh, _}, A) ->
                                           maps:update_with(Sh, fun(V) -> V + 1 end,
                                                            1, A)
                                   end, #{}, Notes)])
    end,
    halt().

n(N) when is_integer(N) ->
    S = integer_to_list(N), L = length(S),
    lists:flatten([[C | case (L - I) rem 3 =:= 0 andalso I < L of
                            true -> ","; false -> "" end]
                   || {C, I} <- lists:zip(S, lists:seq(1, L))]).
