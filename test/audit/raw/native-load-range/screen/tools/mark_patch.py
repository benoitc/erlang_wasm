#!/usr/bin/env python3
"""Measurement only: make a marked copy of src/wasm_core.erl.

usage: mark_patch.py PATH/TO/wasm_core.erl

Every replacement must match exactly once. The marks are calls of
bsa_mark:hit/1 (an ETS counter); they never change what a unit computes.
"""
import sys

p = sys.argv[1]
s = open(p).read()


def rep(old, new):
    global s
    n = s.count(old)
    assert n == 1, (n, old[:80])
    s = s.replace(old, new)


# op1 / op2 crossings, by operation
rep("""        false -> call_op(op1, [cerl:c_atom(Op), A]);
        Expr -> Expr(A)""",
    """        false -> bsa_mark({op1, Op}, call_op(op1, [cerl:c_atom(Op), A]));
        Expr -> Expr(A)""")
rep("""                false -> call_op(op2, [cerl:c_atom(Op), A, B]);
                Expr -> Expr(A, B)""",
    """                false -> bsa_mark({op2, Op},
                                  call_op(op2, [cerl:c_atom(Op), A, B]));
                Expr -> Expr(A, B)""")
rep("""                 cerl:c_clause([], call_op(op2, [cerl:c_atom(Op), A, B]))]).""",
    """                 cerl:c_clause([], bsa_mark({op2f, Op},
                                   call_op(op2, [cerl:c_atom(Op), A, B])))]).""")

# unsigned64 and wrap_sum sites
rep("""unsigned64(Erl, A, B) ->
    Na = bif('<', [A, cerl:abstract(0)]),""",
    """unsigned64(Erl, A, B) -> bsa_mark({unsigned64, Erl}, unsigned64_(Erl, A, B)).
unsigned64_(Erl, A, B) ->
    Na = bif('<', [A, cerl:abstract(0)]),""")
rep("""wrap_sum(E, W) ->
    cerl:c_case(""",
    """wrap_sum(E, W) -> bsa_mark(wrap_sum64, wrap_sum_(E, W)).
wrap_sum_(E, W) ->
    cerl:c_case(""")

# global_get
rep("""    cerl:c_let([V], call_op(global_at, [G0#g.mut, cerl:abstract(I)]),""",
    """    cerl:c_let([V], bsa_mark(global_get,
                             call_op(global_at, [G0#g.mut, cerl:abstract(I)])),""")

# native narrow loads: the site and its cold arm
rep("""      cerl:c_case(native(native_ld(N, Kind), [Nif, A]),
                  [cerl:c_clause([R], bif(is_integer, [R]),
                                 native_value(Kind, R)),
                   cerl:c_clause([cerl:c_var('_Oob')],
                                 load_at(Mut, 0, N, Kind, A))])).""",
    """      bsa_mark({nload, N, Kind},
      cerl:c_case(native(native_ld(N, Kind), [Nif, A]),
                  [cerl:c_clause([R], bif(is_integer, [R]),
                                 native_value(Kind, R)),
                   cerl:c_clause([cerl:c_var('_Oob')],
                                 bsa_mark({nload_cold, N, Kind},
                                          load_at(Mut, 0, N, Kind, A)))]))).""")

# ld64s_2 sites
rep("""          cerl:c_case(native(ld64s_2, [Nif, A1, A2]),""",
    """          bsa_mark(ld64s_2, cerl:c_case(native(ld64s_2, [Nif, A1, A2]),""")
rep("""                       cerl:c_clause([cerl:c_var('_Oob')], Loads)]),
          cerl:c_case(Pair,""",
    """                       cerl:c_clause([cerl:c_var('_Oob')], Loads)])),
          cerl:c_case(Pair,""")

# T5 (b): does a stateful call inside the unit give back the state it took?
rep("""                cerl:c_case(
                  local_call(Pos, NP + 3, [G0#g.inst, G0#g.mut,
                                           left(G0, Cycle) | Args]),
                  [cerl:c_clause([cerl:c_tuple([results_pat(Rs), M1])],
                                 seq(Rest, G3#g{mut = M1, stack = Stack},
                                     Exit))]);""",
    """                cerl:c_case(
                  local_call(Pos, NP + 3, [G0#g.inst, G0#g.mut,
                                           left(G0, Cycle) | Args]),
                  [cerl:c_clause([cerl:c_tuple([results_pat(Rs), M1])],
                                 cerl:c_seq(bsa_same({mut, Pos}, M1, G0#g.mut),
                                 seq(Rest, G3#g{mut = M1, stack = Stack},
                                     Exit)))]);""")
rep("""                cerl:c_case(outward(F, Args, G0),
                            [cerl:c_clause([cerl:c_tuple([list_pat(Rs), M1])],
                                           seq(Rest,
                                               G3#g{mut = M1, stack = Stack},
                                               Exit))])""",
    """                cerl:c_case(outward(F, Args, G0),
                            [cerl:c_clause([cerl:c_tuple([list_pat(Rs), M1])],
                                           cerl:c_seq(bsa_same(out, M1, G0#g.mut),
                                           seq(Rest,
                                               G3#g{mut = M1, stack = Stack},
                                               Exit)))])""")
# ... and at the edge from the interpreter
rep("""            stateful ->
                cerl:c_case(cerl:c_apply(Name, [Inst, Mut, Left | In]),
                            [cerl:c_clause([cerl:c_tuple([Pat, M1])],
                                           cerl:c_tuple([cerl:c_atom(ok),
                                                         Out, M1]))])""",
    """            stateful ->
                cerl:c_case(cerl:c_apply(Name, [Inst, Mut, Left | In]),
                            [cerl:c_clause([cerl:c_tuple([Pat, M1])],
                                           cerl:c_seq(bsa_same({entry, Pos}, M1, Mut),
                                           cerl:c_tuple([cerl:c_atom(ok),
                                                         Out, M1])))])""")

# T5: a continuation jump, is the state still the one the function took?
rep("""go({K, NArgs, Flags, Carry}, #g{stack = S} = G) ->
    cerl:c_apply(K, carried(Carry, G) ++ as_slots(top(NArgs, S), Flags, G)).""",
    """go({K, NArgs, Flags, Carry}, #g{stack = S, mut = Mut} = G) ->
    Jump = cerl:c_apply(K, carried(Carry, G) ++ as_slots(top(NArgs, S), Flags, G)),
    case {Mut, get(bsa_entry_mut)} of
        {undefined, _} -> Jump;
        {_, undefined} -> Jump;
        {_, Entry} -> cerl:c_seq(bsa_same(carry, Mut, Entry), Jump)
    end.""")
rep("""            stateful ->
                I = cerl:c_var(NP), M = cerl:c_var(NP + 1),
                Lv = cerl:c_var(NP + 2),
                {[I, M, Lv], I, M, Lv, NP + 3}
        end,""",
    """            stateful ->
                I = cerl:c_var(NP), M = cerl:c_var(NP + 1),
                Lv = cerl:c_var(NP + 2),
                {[I, M, Lv], I, M, Lv, NP + 3}
        end,
    put(bsa_entry_mut, Mut),""")

# T5 (a): which stateful functions write nothing that rebinds the state
rep("""classify(Unit) ->
    Info = [{Pos, Idx, base(IR), callees(IR)} || {Pos, Idx, _, IR} <- Unit],""",
    """classify(Unit) ->
    R = classify_(Unit),
    bsa_note(Unit, R),
    R.
classify_(Unit) ->
    Info = [{Pos, Idx, base(IR), callees(IR)} || {Pos, Idx, _, IR} <- Unit],""")

# T6: i32 load and store pairs one call could take (count3's rule)
rep("""seq([I | Rest], G, Exit) -> instr(I, Rest, G, Exit).""",
    """seq([I | Rest], G, Exit) -> instr(I, count_mark(I, Rest, G), G, Exit).""")
rep("""instr({block, NPar, NRes, Body, _}, Rest, G, Exit)""",
    """instr({count_marked, F, Inner}, Rest, G, Exit) ->
    bsa_mark({pair, F, element(1, Inner)}, instr(Inner, Rest, G, Exit));
instr({block, NPar, NRes, Body, _}, Rest, G, Exit)""")

s += r'''

%%% ---------------------------------------------- measurement marks only ---

bsa_mark(Tag, Expr) ->
    cerl:c_seq(cerl:c_call(cerl:c_atom(bsa_mark), cerl:c_atom(hit),
                           [cerl:abstract(Tag)]),
               Expr).

bsa_same(Tag, A, B) ->
    cerl:c_call(cerl:c_atom(bsa_mark), cerl:c_atom(same),
                [cerl:abstract(Tag), bif('=:=', [A, B])]).

%% Row (a): stateful, and nothing in it or any callee rebinds `#mut{}' or
%% leaves the unit. Slot and cell writes are in place and do not count.
bsa_note(Unit, Shapes) ->
    case os:getenv("BSA_NOTE") of
        false -> ok;
        File ->
            Members = maps:from_list([{Idx, true} || {_, Idx, _, _} <- Unit]),
            Own = maps:from_list(
                    [{Idx, {bsa_writes(IR, Members),
                            [C || C <- bsa_callees(IR)]}}
                     || {_, Idx, _, IR} <- Unit]),
            A0 = [Idx || {Idx, {false, _}} <- maps:to_list(Own)],
            A = bsa_fix(sets:from_list(A0), Own),
            ShapeOf = maps:from_list(Shapes),
            Rows = [{Idx, fun_name(Pos), maps:get(Pos, ShapeOf),
                     sets:is_element(Idx, A)}
                    || {Pos, Idx, _, _} <- Unit],
            ok = file:write_file(File, io_lib:format("~p.~n", [Rows]),
                                 [append])
    end.

bsa_fix(A, Own) ->
    Next = sets:filter(
             fun(I) ->
                     {_, Cs} = maps:get(I, Own),
                     lists:all(fun(C) -> sets:is_element(C, A) end, Cs)
             end, A),
    case sets:size(Next) =:= sets:size(A) of
        true -> A;
        false -> bsa_fix(Next, Own)
    end.

bsa_callees(IR) ->
    lists:usort(fold(IR, fun({call, F}, Acc) -> [F | Acc];
                            ({return_call, F}, Acc) -> [F | Acc];
                            (_, Acc) -> Acc
                         end, [])).

bsa_writes(IR, Members) ->
    fold(IR, fun(_, true) -> true;
                ({C, F}, _) when C =:= call; C =:= return_call ->
                     not maps:is_key(F, Members);
                ({Op, {_, _, _}}, _) -> lists:member(Op, ?STORES);
                (I, _) when is_tuple(I) ->
                     lists:member(element(1, I),
                                  [global_set, memory_grow, memory_fill,
                                   memory_copy, memory_init, data_drop,
                                   call_indirect, return_call_indirect,
                                   simd_store, simd_store_lane,
                                   table_set, table_grow, table_fill,
                                   table_copy, table_init, elem_drop]);
                (_, Acc) -> Acc
             end, false).

%% count3's pairing rule, for i32 loads and stores only, so the i64 load
%% pairs `ld64s_2' takes are left as they are.
count_mark({Op, {_, Off, 0}}, Rest, #g{nif = Nif})
  when Nif =/= undefined, (Op =:= i32_load orelse Op =:= i32_store),
       is_integer(Off) ->
    Found = case {lists:member(Op, ?LOADS), lists:member(Op, ?STORES), Rest} of
                {true, _, [{local_set, L} = I | T]} ->
                    count_scan(T, {set, L}, 0, Op, [I]);
                {true, _, _} -> count_scan(Rest, direct, 0, Op, []);
                {_, true, _} -> count_scan(Rest, store, 0, Op, []);
                _ -> no
            end,
    case Found of
        {ok, Rest1} -> Rest1;
        no -> Rest
    end;
count_mark(_, Rest, _) -> Rest.

count_scan([{Op2, {_, Off, 0}} = I | T], Mode, D, Op, Acc)
  when is_atom(Op2), is_integer(Off) ->
    Load2 = lists:member(Op2, ?LOADS),
    Store2 = lists:member(Op2, ?STORES),
    Mark = if
               Mode =:= direct, Load2, D >= 1, Op2 =:= Op -> load_direct;
               element(1, Mode) =:= set, Load2, Op2 =:= Op -> load_set;
               Mode =:= store, Store2, Op2 =:= Op -> store;
               true -> none
           end,
    case Mark of
        none -> no;
        _ -> {ok, lists:reverse(Acc, [{count_marked, Mark, I} | T])}
    end;
count_scan([I | T], Mode, D, Op, Acc) ->
    case count_effect(I, Mode) of
        {Pops, Pushes} when Mode =/= direct; Pops =< D ->
            count_scan(T, Mode, D - Pops + Pushes, Op, [I | Acc]);
        _ -> no
    end;
count_scan([], _, _, _, _) -> no.

count_effect({local_get, L}, {set, L}) -> no;
count_effect({local_set, L}, {set, L}) -> no;
count_effect({local_tee, L}, {set, L}) -> no;
count_effect({local_get, _}, _) -> {0, 1};
count_effect({local_set, _}, _) -> {1, 0};
count_effect({local_tee, _}, _) -> {1, 1};
count_effect({C, _}, _) when C =:= i32_const; C =:= i64_const;
                              C =:= f32_const; C =:= f64_const -> {0, 1};
count_effect({G, _}, _) when G =:= global_get; G =:= global_get_slot -> {0, 1};
count_effect(drop, _) -> {1, 0};
count_effect(nop, _) -> {0, 0};
count_effect(select, _) -> {3, 1};
count_effect(Op, _) when is_atom(Op) ->
    Name = atom_to_list(Op),
    Traps = lists:any(fun(P) -> string:find(Name, P) =/= nomatch end,
                      ["_div_", "_rem_", "_trunc_f"])
        andalso string:find(Name, "_sat_") =:= nomatch,
    case {Traps, lists:member(Op, ?BINOPS), lists:member(Op, ?UNOPS)} of
        {false, true, _} -> {2, 1};
        {false, _, true} -> {1, 1};
        _ -> no
    end;
count_effect(_, _) -> no.
'''
open(p, 'w').write(s)
print("patched")
