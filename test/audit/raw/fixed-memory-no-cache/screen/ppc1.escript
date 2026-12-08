#!/usr/bin/env escript
%% Measurement only. Checkpoint 1 of the pure-Erlang parity cycle: P1, P2,
%% P3, P5a and P5b counts over a hot set's IR, weighted by a kept counted run.
%%
%% usage: ppc1.escript WASM HOTFILE KEPTDIR WORKLOAD
%%   KEPTDIR holds WORKLOAD-words64/dyn.term and mark-WORKLOAD-words64/
%%   {dyn.term, note.term}
-mode(compile).
-include_lib("wasm/include/wasm.hrl").
-include_lib("wasm/include/wasm_exec.hrl").

-define(LOADS, [i32_load, i64_load, i32_load8_s, i32_load8_u, i32_load16_s,
                i32_load16_u, i64_load8_s, i64_load8_u, i64_load16_s,
                i64_load16_u, i64_load32_s, i64_load32_u, f32_load, f64_load]).
-define(STORES, [i32_store, i64_store, i32_store8, i32_store16, i64_store8,
                 i64_store16, i64_store32, f32_store, f64_store]).

main([Wasm, HotF, Kept, W]) ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, H} = wasm:load_file(Wasm),
    {ok, M} = wasm_module_cache:get(H),
    View = wasm_instance:compile_view(M),
    Hot = hot(HotF),
    Fns = [F || F <- tuple_to_list(View#inst.funcs), is_record(F, fn),
                maps:is_key(F#fn.idx, Hot)],
    IRs = [{F#fn.idx, F, wasm_instance:compiler_ir(F, View)} || F <- Fns],
    {ok, [#{counts := BC}]} = file:consult(filename:join([Kept, W ++ "-words64", "dyn.term"])),
    {ok, [#{marks := Marks}]} = file:consult(filename:join([Kept, "mark-" ++ W ++ "-words64", "dyn.term"])),
    {ok, Notes0} = file:consult(filename:join([Kept, "mark-" ++ W ++ "-words64", "note.term"])),
    Notes = hd(Notes0),
    NameOf = maps:from_list([{Idx, Name} || {Idx, Name, _, _} <- Notes]),
    ShapeOf = maps:from_list([{Idx, Sh} || {Idx, _, Sh, _} <- Notes]),
    Entries = lists:foldl(fun({Mo, Fn, _A, N}, Acc) when Mo =/= wasm_exec,
                                                        Mo =/= wasm_mem_nif ->
                                  maps:update_with(Fn, fun(V) -> V + N end, N, Acc);
                             (_, Acc) -> Acc
                          end, #{}, BC),
    E = fun(Idx) -> maps:get(maps:get(Idx, NameOf, none), Entries, 0) end,
    io:format("== ~s: ~b hot functions~n", [W, length(IRs)]),
    %% ---- totals
    FnEntries = lists:sum([E(Idx) || {Idx, _, _} <- IRs]),
    MissEntries = lists:sum([N || {Fn, N} <- maps:to_list(Entries),
                                  lists:prefix("wasm_m_", atom_to_list(Fn))]),
    ContEntries = lists:sum([N || {Fn, N} <- maps:to_list(Entries),
                                  lists:prefix("wasm_k_", atom_to_list(Fn))]),
    io:format("entries: wasm functions ~s, continuations ~s, miss functions ~s~n",
              [n(FnEntries), n(ContEntries), n(MissEntries)]),
    %% ---- P1
    Sites = lists:foldl(fun({_, _, IR}, Acc) ->
                                fold(IR, fun({call, C}, A) -> bump(C, A);
                                            ({return_call, C}, A) -> bump(C, A);
                                            (_, A) -> A end, Acc)
                        end, #{}, IRs),
    Leaves = [{Idx, size(IR), mem(IR), maps:get(Idx, Sites, 0), E(Idx),
               maps:get(Idx, ShapeOf, '?')}
              || {Idx, _, IR} <- IRs, leaf(IR)],
    io:format("~nP1 leaves (no call, no call_indirect): ~b~n", [length(Leaves)]),
    [begin
         L = [X || {_, S, _, _, _, _} = X <- Leaves, S =< K],
         LE = lists:sum([Ent || {_, _, _, _, Ent, _} <- L]),
         LM = lists:sum([Ent || {_, _, Mm, _, Ent, _} <- L, Mm > 0]),
         io:format("  <= ~b ops: ~b leaves, ~b call sites, entries ~s "
                   "(~.1f% of wasm-function entries), memory-touching entries ~s "
                   "(~.1f% of miss-function entries as a floor)~n",
                   [K, length(L), lists:sum([Sc || {_, _, _, Sc, _, _} <- L]),
                    n(LE), 100 * LE / max(1, FnEntries), n(LM),
                    100 * LM / max(1, MissEntries)])
     end || K <- [15, 25, 40]],
    Top = lists:sublist(lists:reverse(lists:keysort(5, [X || {_, S, _, _, _, _} = X <- Leaves, S =< 40])), 8),
    io:format("  hottest small leaves {idx, ops, accesses, call sites, entries, shape}:~n"),
    [io:format("    ~p~n", [X]) || X <- Top],
    %% ---- P2
    #module{mems = Mems, imports = Imps, exports = Exps} = M,
    Grow = lists:any(fun({_, _, IR}) -> fold(IR, fun({memory_grow, _}, _) -> true;
                                                    (_, A) -> A end, false) end,
                     [{0, 0, ir_all(F, View)} || F <- tuple_to_list(View#inst.funcs),
                                                 is_record(F, fn)]),
    io:format("~nP2 memory 0: defined ~p imported ~p exported ~p, "
              "memory.grow anywhere ~p~n",
              [[{L#limits.min, L#limits.max} || #memtype{limits = L} <- Mems],
               [I || #import{desc = {mem, _}} = I <- Imps] =/= [],
               [X || #export{desc = {mem, _}} = X <- Exps] =/= [], Grow]),
    Carry = lists:sum([V || {{carry, _}, V} <- Marks]),
    NoGrow = [Idx || {Idx, _, IR} <- IRs, not fold(IR, fun({memory_grow, _}, _) -> true;
                                                         ({call, _}, _) -> true;
                                                         ({call_indirect, _, _}, _) -> true;
                                                         (_, A) -> A end, false)],
    io:format("  continuation jumps carrying the cache ~s; hot functions that "
              "cannot grow memory (no grow, no call) ~b, entries ~s~n",
              [n(Carry), length(NoGrow), n(lists:sum([E(I) || I <- NoGrow]))]),
    %% ---- P3
    {Groups, Same} = lists:foldl(fun({Idx, _, IR}, {G, S}) ->
                                         {G1, S1} = runs(IR),
                                         {G + G1 * E(Idx), S + S1 * E(Idx)}
                                 end, {0, 0}, IRs),
    {SG, SS} = lists:foldl(fun({_, _, IR}, {G, S}) ->
                                   {G1, S1} = runs(IR), {G + G1, S + S1}
                           end, {0, 0}, IRs),
    io:format("~nP3 per straight-line run: extra accesses on a base already "
              "accessed ~b static (weighted at most ~s); extra narrow loads "
              "in the same 8-byte window ~b static (at most ~s)~n",
              [SG, n(Groups), SS, n(Same)]),
    %% ---- P5a
    {Cp, Ct} = lists:foldl(fun({Idx, _, IR}, {A, B}) ->
                                   {C1, K1} = copies(IR),
                                   {A + C1 * max(1, E(Idx)) * 0 + C1, B + K1}
                           end, {0, 0}, IRs),
    io:format("~nP5a static: local.get;local.set copies ~b, const;local.set ~b, "
              "over ~b IR ops~n",
              [Cp, Ct, lists:sum([size(IR) || {_, _, IR} <- IRs])]),
    %% ---- P5b
    Big = lists:reverse(lists:keysort(1, [{mem(IR), Idx, F} || {Idx, F, IR} <- IRs])),
    case Big of
        [{Acc, KIdx, #fn{nparams = NP, locals = Ls} = KF} | _] when W =:= "kernel" ->
            io:format("~nP5b the function with the most accesses (~b): ~p~n", [Acc, accesses(element(3, lists:keyfind(KIdx, 1, IRs)))]),
            Ps = case KF#fn.type of {_, _, {functype, P, _}} -> P; _ -> [] end,
            Ts = Ps ++ Ls,
            io:format("~nP5b the function with the most accesses is ~b: ~b params, ~b locals: i64 ~b, i32 ~b, "
                      "other ~b; entries ~s~n",
                      [KIdx, NP, length(Ls), length([t || i64 <- Ts]),
                       length([t || i32 <- Ts]),
                       length([t || T <- Ts, T =/= i64, T =/= i32]), n(E(KIdx))]);
        _ -> ok
    end,
    halt().

hot(F) ->
    {ok, B} = file:read_file(F),
    maps:from_keys([binary_to_integer(string:trim(L))
                    || L <- binary:split(B, <<"\n">>, [global, trim_all])], true).

ir_all(F, View) -> try wasm_instance:compiler_ir(F, View) catch _:_ -> [] end.

fold(L, F, Acc0) when is_list(L) -> lists:foldl(fun(I, A) -> fold(I, F, A) end, Acc0, L);
fold({block, _, _, B, _} = I, F, Acc) -> fold(B, F, F(I, Acc));
fold({loop, _, _, B, _} = I, F, Acc) -> fold(B, F, F(I, Acc));
fold({try_table, _, _, _, B} = I, F, Acc) -> fold(B, F, F(I, Acc));
fold({if_, _, _, T, E, _} = I, F, Acc) -> fold(E, F, fold(T, F, F(I, Acc)));
fold(I, F, Acc) -> F(I, Acc).

bump(K, M) -> maps:update_with(K, fun(V) -> V + 1 end, 1, M).
size(IR) -> fold(IR, fun(_, A) -> A + 1 end, 0).
leaf(IR) -> not fold(IR, fun({call, _}, _) -> true; ({return_call, _}, _) -> true;
                            ({call_indirect, _, _}, _) -> true;
                            ({return_call_indirect, _, _}, _) -> true;
                            (_, A) -> A end, false).
mem(IR) -> fold(IR, fun({Op, {_, _, 0}}, A) when is_atom(Op) ->
                            case lists:member(Op, ?LOADS ++ ?STORES) of
                                true -> A + 1; false -> A end;
                       (_, A) -> A end, 0).
accesses(IR) -> fold(IR, fun({Op, {_, _, 0}}, {L, S}) when is_atom(Op) ->
                                 {L + b(lists:member(Op, ?LOADS)),
                                  S + b(lists:member(Op, ?STORES))};
                            (_, A) -> A end, {0, 0}).
b(true) -> 1; b(false) -> 0.

%% Straight-line runs: the instruction lists of every body, cut at control.
runs(IR) -> fold(IR, fun({block, _, _, B, _}, A) -> add(run(B), A);
                        ({loop, _, _, B, _}, A) -> add(run(B), A);
                        ({if_, _, _, T, E, _}, A) -> add(run(E), add(run(T), A));
                        (_, A) -> A end, run(IR)).
add({X, Y}, {A, B}) -> {X + A, Y + B}.
run(L) when is_list(L) -> seg(L, #{}, {0, 0});
run(_) -> {0, 0}.
seg([{local_get, X}, {Op, {_, Off, 0}} | T], Seen, {G, S}) when is_atom(Op), is_integer(Off) ->
    case lists:member(Op, ?LOADS ++ ?STORES) of
        false -> seg(T, Seen, {G, S});
        true ->
            Prev = maps:get(X, Seen, []),
            G1 = case Prev of [] -> G; _ -> G + 1 end,
            Narrow = width(Op) < 8 andalso lists:member(Op, ?LOADS),
            S1 = case Narrow andalso lists:member(Off div 8, [O div 8 || {narrow, O} <- Prev]) of
                     true -> S + 1; false -> S end,
            Tag = case Narrow of true -> {narrow, Off}; false -> wide end,
            seg(T, Seen#{X => [Tag | Prev]}, {G1, S1})
    end;
seg([{local_set, X} | T], Seen, A) -> seg(T, maps:remove(X, Seen), A);
seg([{local_tee, X} | T], Seen, A) -> seg(T, maps:remove(X, Seen), A);
seg([I | T], Seen, A) when is_tuple(I), (element(1, I) =:= block orelse element(1, I) =:= loop
                                          orelse element(1, I) =:= if_
                                          orelse element(1, I) =:= call
                                          orelse element(1, I) =:= call_indirect) ->
    seg(T, #{}, A);
seg([_ | T], Seen, A) -> seg(T, Seen, A);
seg([], _, A) -> A.

width(Op) ->
    case atom_to_list(Op) of
        "i64_load" -> 8; "f64_load" -> 8; "i64_store" -> 8; "f64_store" -> 8;
        N -> case lists:suffix("8_s", N) orelse lists:suffix("8_u", N) of
                 true -> 1;
                 false -> case lists:suffix("16_s", N) orelse lists:suffix("16_u", N) of
                              true -> 2; false -> 4 end
             end
    end.

copies(IR) -> fold(IR, fun({block, _, _, B, _}, A) -> add(cp(B), A);
                          ({loop, _, _, B, _}, A) -> add(cp(B), A);
                          ({if_, _, _, T, E, _}, A) -> add(cp(E), add(cp(T), A));
                          (_, A) -> A end, cp(IR)).
cp(L) when is_list(L) -> cp(L, {0, 0});
cp(_) -> {0, 0}.
cp([{local_get, _}, {local_set, _} | T], {C, K}) -> cp(T, {C + 1, K});
cp([{C0, _}, {local_set, _} | T], {C, K}) when C0 =:= i32_const; C0 =:= i64_const -> cp(T, {C, K + 1});
cp([_ | T], A) -> cp(T, A);
cp([], A) -> A.

n(N) when is_integer(N) ->
    S = integer_to_list(N), L = length(S),
    lists:flatten([[C | case (L - I) rem 3 =:= 0 andalso I < L of
                            true -> ","; false -> "" end]
                   || {C, I} <- lists:zip(S, lists:seq(1, L))]).
