#!/usr/bin/env escript
%% Read-only: static counts of memory accesses a memory library could fuse, over
%% the compiler's IR. usage: fusion.escript LABEL WASM all|hot:FILE|IDX...
-mode(compile).
-include_lib("wasm/include/wasm.hrl").
-include_lib("wasm/include/wasm_exec.hrl").

main([Label, Wasm | Sel]) ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, Bin} = file:read_file(Wasm),
    {ok, H} = wasm:load(Bin),
    {ok, M} = wasm_module_cache:get(H),
    View = wasm_instance:compile_view(M),
    Fns = [F || F <- tuple_to_list(View#inst.funcs), is_record(F, fn)],
    Want = case Sel of
               ["all"] -> all;
               ["hot:" ++ File] ->
                   {ok, B} = file:read_file(File),
                   maps:from_keys([binary_to_integer(L) || L <- binary:split(B, <<"\n">>, [global, trim_all])], true);
               _ -> maps:from_keys([list_to_integer(I) || I <- Sel], true)
           end,
    Arity = maps:from_list(wasm_core:ops()),
    put(arity, Arity),
    {N, C} = lists:foldl(
               fun(#fn{idx = Idx} = F, {K, Acc}) ->
                       case Want =:= all orelse is_map_key(Idx, Want) of
                           false -> {K, Acc};
                           true ->
                               IR = wasm_instance:compiler_ir(F, View),
                               case wasm_core:can_compile(F, IR) of
                                   {ok, _} -> {K + 1, body(IR, Acc)};
                                   _ -> {K, Acc}
                               end
                       end
               end, {0, #{}}, Fns),
    report(Label, N, C),
    halt(0).

%%% --------------------------------------------------------------- walking ---

%% `strict' is the pending access under the rule a fused call needs: `last'
%% only asks that nothing but arithmetic lies between.
-record(s, {stack = [], ver = #{}, epoch = 0, last = none, strict = none, c}).

body(IR, C) ->
    #s{c = C1} = seq(IR, fresh(#s{c = C})),
    C1.

fresh(#s{epoch = E} = S) -> S#s{stack = [], ver = #{}, epoch = E + 1, last = none, strict = none}.

seq([], S) -> S;
seq([I | Rest], S) -> seq(Rest, instr(I, Rest, S)).

bump(K, #s{c = C} = S) -> S#s{c = maps:update_with(K, fun(V) -> V + 1 end, 1, C)}.
bump(K, N, #s{c = C} = S) -> S#s{c = maps:update_with(K, fun(V) -> V + N end, N, C)}.

%% Taking the result of the load that is waiting for a partner off the stack
%% ends the wait: the next load would depend on it, or follow a use of it.
pop(#s{stack = [V | T], strict = {load, _, H}} = S) when length(T) + 1 =:= H ->
    {V, (bump(strict_load_consumed, S))#s{stack = T, strict = none}};
pop(#s{stack = [V | T]} = S) -> {V, S#s{stack = T}};
pop(#s{} = S) -> {{opaque, make_ref()}, S#s{strict = none}}.
push(V, #s{stack = T} = S) -> S#s{stack = [V | T]}.

ver(L, #s{ver = Vs, epoch = E}) -> {E, maps:get(L, Vs, 0)}.

%% Reading the local the waiting load's result went to makes what follows
%% depend on it.
instr({local_get, L}, _, #s{strict = {load_set, _, L}} = S) ->
    push({local, L, ver(L, S)}, S#s{strict = none});
instr({local_get, L}, _, S) -> push({local, L, ver(L, S)}, S);
%% The waiting load's result put straight into a local: still waiting, as long
%% as nothing reads that local before the next load.
instr({local_set, L}, _, #s{stack = [_ | T], strict = {load, Op, H}} = S0) when length(T) + 1 =:= H ->
    S0#s{stack = T, strict = {load_set, Op, L},
         ver = maps:update_with(L, fun(V) -> V + 1 end, 1, S0#s.ver)};
instr({local_set, L}, _, #s{strict = {load_set, _, L}} = S0) ->
    {_, S} = pop(S0),
    S#s{strict = none, ver = maps:update_with(L, fun(V) -> V + 1 end, 1, S#s.ver)};
instr({local_set, L}, _, S0) ->
    {_, S} = pop(S0),
    S#s{ver = maps:update_with(L, fun(V) -> V + 1 end, 1, S#s.ver)};
instr({local_tee, L}, _, S0) ->
    {_, S1} = pop(S0),
    S = S1#s{ver = maps:update_with(L, fun(V) -> V + 1 end, 1, S1#s.ver)},
    push({local, L, ver(L, S)}, S);
instr({Const, V}, _, S) when Const =:= i32_const; Const =:= i64_const -> push({const, V}, S);
instr({Const, _}, _, S) when Const =:= f32_const; Const =:= f64_const -> push({opaque, make_ref()}, S);
instr({block, _, _, B, _}, _, S) -> control(seq(B, fresh(bump(blocks, S))));
instr({loop, _, _, B, _}, _, S) -> control(seq(B, fresh(bump(loops, S))));
instr({if_, _, _, T, E, _} = If, Rest, S0) ->
    S1 = ifs(If, Rest, S0),
    S2 = seq(T, fresh(S1)),
    control(seq(E, fresh(S2)));
instr({br, _}, _, S) -> control(S);
instr({br_if, _}, _, S) -> control(S);
instr({br_table, _, _}, _, S) -> control(S);
instr(return, _, S) -> control(S);
instr(unreachable, _, S) -> control(S);
instr(drop, _, S0) -> {_, S} = pop(S0), S;
instr(select, _, S0) ->
    {_, S1} = pop(S0), {_, S2} = pop(S1), {_, S3} = pop(S2),
    push({opaque, make_ref()}, S3);
instr(nop, _, S) -> S;
instr({simd_load, _, _, _, _, _}, _, S) -> control(bump({total, v128_load}, S));
instr({simd_store, _, _, _}, _, S) -> control(bump({total, v128_store}, S));
instr({Op, {_Align, Off, Mem}}, _, S0) when is_atom(Op), is_integer(Off) ->
    Name = atom_to_list(Op),
    case {string:find(Name, "load") =/= nomatch, string:find(Name, "store") =/= nomatch} of
        {true, _} ->
            {Base, S1} = pop(S0),
            S2 = load(Op, Base, Off, Mem, S1),
            push({loadv, Op, Base, Off}, S2);
        {_, true} ->
            {Val, S1} = pop(S0), {Base, S2} = pop(S1),
            store(Op, Base, Off, Mem, Val, S2)
    end;
instr(Op, _, S0) when is_atom(Op) ->
    case maps:find(Op, get(arity)) of
        {ok, 1} -> {A, S1} = pop(S0), push({op, Op, [A]}, traps(Op, S1));
        {ok, 2} -> {B, S1} = pop(S0), {A, S2} = pop(S1), push({op, Op, [A, B]}, traps(Op, S2));
        error -> control(S0)
    end;
instr({Get, _}, _, S) when Get =:= global_get; Get =:= global_get_slot -> push({opaque, make_ref()}, S);
instr({Set, _}, _, S0) when Set =:= global_set; Set =:= global_set_slot ->
    {_, S} = pop(S0), S#s{strict = none};
%% A call, a bulk operation, anything else: nothing is known across it.
instr(_Other, _, S) -> control(bump(boundary_other, S)).

%% An operation that can trap between two accesses fixes their order.
traps(Op, S) ->
    N = atom_to_list(Op),
    case lists:any(fun(P) -> string:find(N, P) =/= nomatch end, ["_div_", "_rem_", "_trunc_f"])
         andalso string:find(N, "_sat_") =:= nomatch of
        true -> S#s{strict = none};
        false -> S
    end.

%% A point two accesses cannot be joined across.
control(S) -> fresh(S).

width(Op) ->
    case atom_to_list(Op) of
        "i64_load" -> 8; "i64_store" -> 8; "f64_load" -> 8; "f64_store" -> 8;
        "i32_load" -> 4; "i32_store" -> 4; "f32_load" -> 4; "f32_store" -> 4;
        N ->
            case {string:find(N, "8"), string:find(N, "16"), string:find(N, "32")} of
                {_, _, R} when R =/= nomatch -> 4;
                {_, R, _} when R =/= nomatch -> 2;
                _ -> 1
            end
    end.

known({opaque, _}) -> false;
known(_) -> true.

load(Op, Base, Off, 0, #s{last = Last, strict = Strict} = S00) ->
    %% The height the stack will have once this load's result is on it.
    H = length(S00#s.stack) + 1,
    S0 = case Strict of
             {load, Op, _} -> (bump({strict_pair, Op}, S00))#s{strict = none};
             {load, _, _} -> (bump({strict_pair, mixed_loads}, S00))#s{strict = none};
             {load_set, Op, _} -> (bump({strict_pair_set, Op}, S00))#s{strict = none};
             {load_set, _, _} -> (bump({strict_pair_set, mixed_loads}, S00))#s{strict = none};
             _ -> S00#s{strict = {load, Op, H}}
         end,
    S = bump({total, Op}, S0),
    case Last of
        {load, Op, B1, O1} ->
            Kind = case known(Base) andalso B1 =:= Base andalso abs(Off - O1) =:= width(Op) of
                       true -> contiguous;
                       false ->
                           case known(Base) andalso B1 =:= Base of
                               true -> same_base;
                               false -> two_address
                           end
                   end,
            (bump({pair, Op, Kind}, S))#s{last = none};
        _ ->
            S#s{last = {load, Op, Base, Off}}
    end;
load(Op, _, _, _, S) -> control(bump({total_other_memory, Op}, S)).

store(Op, Base, Off, 0, Val, #s{last = Last, strict = Strict} = S00) ->
    S0 = case Strict of
             {store, Op} -> (bump({strict_pair, Op}, S00))#s{strict = none};
             {store, _} -> (bump({strict_pair, mixed_stores}, S00))#s{strict = none};
             _ -> S00#s{strict = {store, Op}}
         end,
    S1 = bump({total, Op}, S0),
    S2 = case rmw(Op, Base, Off, Val) of
             false -> S1;
             Kind -> bump({rmw, Op, Kind}, S1)
         end,
    case Last of
        {store, Op, B1, O1} ->
            Kind2 = case known(Base) andalso B1 =:= Base andalso abs(Off - O1) =:= width(Op) of
                        true -> contiguous;
                        false ->
                            case known(Base) andalso B1 =:= Base of
                                true -> same_base;
                                false -> two_address
                            end
                    end,
            (bump({pair, Op, Kind2}, S2))#s{last = none};
        _ ->
            S2#s{last = {store, Op, Base, Off}}
    end;
store(Op, _, _, _, _, S) -> control(bump({total_other_memory, Op}, S)).

%% The stored value is the same cell loaded, plus or minus something.
rmw(Op, Base, Off, {op, Arith, [A, B]}) ->
    W = width(Op),
    Same = fun({loadv, L, Bs, O}) -> known(Base) andalso Bs =:= Base andalso O =:= Off andalso width(L) =:= W;
              (_) -> false
           end,
    Name = atom_to_list(Arith),
    AddSub = lists:suffix("_add", Name) orelse lists:suffix("_sub", Name),
    case {AddSub, Same(A), Same(B)} of
        {true, true, _} -> case B of {const, _} -> add_const; _ -> add_value end;
        {true, _, true} -> case A of {const, _} -> add_const; _ -> add_value end;
        {false, true, _} -> other_op;
        {false, _, true} -> other_op;
        _ -> false
    end;
rmw(_, _, _, _) -> false.

%%% --------------------------------------------------------------- the ifs ---

ifs({if_, _, _, T, E, _}, Rest, S0) ->
    S1 = bump(if_total, S0),
    case Rest of
        [] -> bump(if_last_in_body, S1);
        _ ->
            S2 = bump(if_lifted, S1),
            Own = targets(T, 0) orelse targets(E, 0),
            Nested = nested(T) orelse nested(E),
            Size = size_of(T) + size_of(E),
            Mem = mem_of(T) + mem_of(E),
            S3 = case Own of
                     true -> bump(if_lifted_branched_to, S2);
                     false -> bump(if_lifted_join_only, S2)
                 end,
            S4 = case {Own, Nested} of
                     {false, false} ->
                         Bucket = if Size =< 8 -> le8; Size =< 16 -> le16; Size =< 32 -> le32; true -> gt32 end,
                         bump({if_join_only_flat, Bucket}, bump(if_join_only_flat, S3));
                     _ -> S3
                 end,
            S5 = case {Own, Mem > 0} of
                     {false, true} -> bump(if_join_only_with_memory, bump(if_join_only_memory_ops, Mem, S4));
                     _ -> S4
                 end,
            %% No way out of an arm but its end: it could be a case answering values.
            case pure(T) andalso pure(E) of
                false -> S5;
                true ->
                    PB = if Size =< 8 -> le8; Size =< 16 -> le16; Size =< 32 -> le32;
                            Size =< 64 -> le64; true -> gt64 end,
                    W = length(lists:usort(sets_of(T) ++ sets_of(E))),
                    WB = if W =:= 0 -> w0; W =:= 1 -> w1; W =:= 2 -> w2; W =< 4 -> w3_4;
                            W =< 8 -> w5_8; true -> w9_up end,
                    bump({if_pure_writes, WB},
                         bump({if_pure, PB}, bump(if_pure_memory_ops, Mem, bump(if_pure, S5))))
            end
    end.

pure(Is) -> lists:all(fun pure1/1, Is).
pure1({if_, _, _, T, E, _}) -> pure(T) andalso pure(E);
pure1({block, _, _, _, _}) -> false;
pure1({loop, _, _, _, _}) -> false;
pure1({br, _}) -> false;
pure1({br_if, _}) -> false;
pure1({br_table, _, _}) -> false;
pure1(return) -> false;
pure1({return_call, _}) -> false;
pure1({return_call_indirect, _, _}) -> false;
pure1({return_call_ref, _}) -> false;
pure1(_) -> true.

sets_of(Is) when is_list(Is) -> lists:append([sets_of(I) || I <- Is]);
sets_of({if_, _, _, T, E, _}) -> sets_of(T) ++ sets_of(E);
sets_of({local_set, L}) -> [L];
sets_of({local_tee, L}) -> [L];
sets_of(_) -> [].

%% Whether any branch in a body targets the label `D' frames out.
targets(Is, D) when is_list(Is) -> lists:any(fun(I) -> targets(I, D) end, Is);
targets({br, N}, D) -> N =:= D;
targets({br_if, N}, D) -> N =:= D;
targets({br_table, Ls, Def}, D) -> lists:member(D, [Def | tuple_to_list(Ls)]);
targets({block, _, _, B, _}, D) -> targets(B, D + 1);
targets({loop, _, _, B, _}, D) -> targets(B, D + 1);
targets({if_, _, _, T, E, _}, D) -> targets(T, D + 1) orelse targets(E, D + 1);
targets(_, _) -> false.

nested(Is) -> lists:any(fun({block, _, _, _, _}) -> true; ({loop, _, _, _, _}) -> true;
                           ({if_, _, _, _, _, _}) -> true; (_) -> false end, Is).

size_of(Is) when is_list(Is) -> lists:sum([size_of(I) || I <- Is]);
size_of({block, _, _, B, _}) -> 1 + size_of(B);
size_of({loop, _, _, B, _}) -> 1 + size_of(B);
size_of({if_, _, _, T, E, _}) -> 1 + size_of(T) + size_of(E);
size_of(_) -> 1.

mem_of(Is) when is_list(Is) -> lists:sum([mem_of(I) || I <- Is]);
mem_of({block, _, _, B, _}) -> mem_of(B);
mem_of({loop, _, _, B, _}) -> mem_of(B);
mem_of({if_, _, _, T, E, _}) -> mem_of(T) + mem_of(E);
mem_of({Op, {_, Off, 0}}) when is_atom(Op), is_integer(Off) -> 1;
mem_of(_) -> 0.

%%% ---------------------------------------------------------------- report ---

report(Label, N, C) ->
    io:format("~n== ~s: ~b functions~n", [Label, N]),
    Tot = [{Op, V} || {total, Op} := V <- C],
    Loads = lists:sum([V || {Op, V} <- Tot, string:find(atom_to_list(Op), "load") =/= nomatch]),
    Stores = lists:sum([V || {Op, V} <- Tot, string:find(atom_to_list(Op), "store") =/= nomatch]),
    io:format("memory 0 accesses: ~b loads, ~b stores~n", [Loads, Stores]),
    [io:format("  ~-16w ~7b ~5.1f%~n", [Op, V, V * 100 / max(1, Loads + Stores)])
     || {V, Op} <- lists:reverse(lists:sort([{V, Op} || {Op, V} <- Tot]))],
    io:format("pairs (two of one kind in a row, nothing but arithmetic between; each access in at most one pair)~n"),
    [io:format("  ~-12w ~-12w ~7b   ~5.1f% of its accesses~n",
               [Op, K, V, V * 200 / max(1, maps:get({total, Op}, C, 1))])
     || {{pair, Op, K}, V} <- lists:sort(maps:to_list(C)), is_tuple({Op, K})],
    io:format("pairs a fused call could take: the first result not used before the second access, "
              "no trap and no global written between~n"),
    [io:format("  ~-14w ~7b   ~5.1f% of its accesses~n",
               [Op, V, case maps:find({total, Op}, C) of {ok, T} -> V * 200 / T; error -> 0.0 end])
     || {{strict_pair, Op}, V} <- lists:sort(maps:to_list(C))],
    io:format("the same, the first load's result put in a local the second address does not read~n"),
    [io:format("  ~-14w ~7b   ~5.1f% of its accesses~n",
               [Op, V, case maps:find({total, Op}, C) of {ok, T} -> V * 200 / T; error -> 0.0 end])
     || {{strict_pair_set, Op}, V} <- lists:sort(maps:to_list(C))],
    io:format("load, add or subtract, store to the same cell~n"),
    [io:format("  ~-12w ~-10w ~7b   ~5.1f% of its stores~n",
               [Op, K, V, V * 100 / max(1, maps:get({total, Op}, C, 1))])
     || {{rmw, Op, K}, V} <- lists:sort(maps:to_list(C))],
    G = fun(K) -> maps:get(K, C, 0) end,
    io:format("if: ~b in all, ~b last in their body (no continuation), ~b lifted~n",
              [G(if_total), G(if_last_in_body), G(if_lifted)]),
    io:format("  lifted and branched to by label: ~b~n  lifted and reached only by falling off an arm: ~b~n",
              [G(if_lifted_branched_to), G(if_lifted_join_only)]),
    io:format("    of those with no nested construct: ~b (instructions in both arms: up to 8: ~b, 9 to 16: ~b, 17 to 32: ~b, more: ~b)~n",
              [G(if_join_only_flat), G({if_join_only_flat, le8}), G({if_join_only_flat, le16}),
               G({if_join_only_flat, le32}), G({if_join_only_flat, gt32})]),
    io:format("    of those with a memory access in an arm: ~b, holding ~b accesses~n",
              [G(if_join_only_with_memory), G(if_join_only_memory_ops)]),
    io:format("  lifted with no way out of an arm but its end: ~b, holding ~b accesses~n",
              [G(if_pure), G(if_pure_memory_ops)]),
    io:format("    instructions in both arms: up to 8: ~b, 9 to 16: ~b, 17 to 32: ~b, 33 to 64: ~b, more: ~b~n",
              [G({if_pure, le8}), G({if_pure, le16}), G({if_pure, le32}), G({if_pure, le64}), G({if_pure, gt64})]),
    io:format("    locals written in the arms: none: ~b, 1: ~b, 2: ~b, 3 to 4: ~b, 5 to 8: ~b, more: ~b~n",
              [G({if_pure_writes, w0}), G({if_pure_writes, w1}), G({if_pure_writes, w2}),
               G({if_pure_writes, w3_4}), G({if_pure_writes, w5_8}), G({if_pure_writes, w9_up})]),
    io:format("blocks: ~b, loops: ~b~n", [G(blocks), G(loops)]),
    io:format("other boundaries (calls, bulk, unknown): ~b~n", [G(boundary_other)]).
