#!/usr/bin/env python3
"""Measurement only: the Track A prototypes in one copy of wasm_core.erl.

usage: proto_patch.py PATH/TO/wasm_core.erl

Each item is on only when its name is in the BSA_ITEMS environment variable
(comma separated) of the process that generates the unit:

  T1   narrow native loads guarded by their range, cold arm too
  T2a  is_integer on i64 parameters at the interpreter's edge
  T2b  the cold arm of an 8-byte native load guarded by is_integer
  T2c  ld64s_2's pair matched with is_integer guards (cons kept)
  T2cv ld64s_2 as a value list at full quality (guards too), T2c at baseline
  T2d  op1/op2 results guarded by their range (i32) or is_integer (i64)
  T3a  unsigned64 as guarded branches
  T3b  global.get as element/2 on #mut.globals
  T3c  bounds: extend_i32_s, narrow i64 loads, constant and/shr_u, add/sub
       and the results of bounded mul/shl; a bounded add/sub is not wrapped

With BSA_ITEMS unset or empty the generator is the base one.
"""
import sys

p = sys.argv[1]
s = open(p).read()


def rep(old, new):
    global s
    n = s.count(old)
    assert n == 1, (n, old[:90])
    s = s.replace(old, new)


# ---- T1 / T2b: native loads
rep("""native_load(Mut, Nif, N, Kind, Addr) ->
    A = cerl:c_var('A'), R = cerl:c_var('R'),
    cerl:c_let(
      [A], Addr,
      cerl:c_case(native(native_ld(N, Kind), [Nif, A]),
                  [cerl:c_clause([R], bif(is_integer, [R]),
                                 native_value(Kind, R)),
                   cerl:c_clause([cerl:c_var('_Oob')],
                                 load_at(Mut, 0, N, Kind, A))])).""",
    """native_load(Mut, Nif, N, Kind, Addr) ->
    A = cerl:c_var('A'), R = cerl:c_var('R'),
    Cold0 = load_at(Mut, 0, N, Kind, A),
    {Guard, Cold} =
        case {bsa_range(N, Kind), bsa_on('T1'), bsa_on('T2b')} of
            {{Lo, Hi}, true, _} ->
                {bsa_in(R, Lo, Hi), bsa_typed(Cold0, Lo, Hi)};
            {int, _, true} ->
                {bif(is_integer, [R]), bsa_typed(Cold0, int, int)};
            _ ->
                {bif(is_integer, [R]), Cold0}
        end,
    cerl:c_let(
      [A], Addr,
      cerl:c_case(native(native_ld(N, Kind), [Nif, A]),
                  [cerl:c_clause([R], Guard, native_value(Kind, R)),
                   cerl:c_clause([cerl:c_var('_Oob')], Cold)])).""")

# ---- T2a: i64 parameters at the edge
rep("""    Bind = cerl:c_case(cerl:c_var('Args'),
                       [cerl:c_clause([list_pat(Vs)], Body)]),""",
    """    Bind = case bsa_on('T2a') of
               false ->
                   cerl:c_case(cerl:c_var('Args'),
                               [cerl:c_clause([list_pat(Vs)], Body)]);
               true ->
                   I64 = [V || {V, true} <- lists:zip(Vs, bsa_i64_flags(F))],
                   case I64 of
                       [] -> cerl:c_case(cerl:c_var('Args'),
                                         [cerl:c_clause([list_pat(Vs)], Body)]);
                       _ -> cerl:c_case(cerl:c_var('Args'),
                                        [cerl:c_clause(
                                           [list_pat(Vs)],
                                           conj([bif(is_integer, [V])
                                                 || V <- I64]),
                                           Body)])
                   end
           end,""")

# ---- T2c / T2cv: the pair of ld64s_2
rep("""    Cell = cerl:c_cons(cerl:c_var('_H'), cerl:c_var('_T')),
    cerl:c_let(
      [A1], Addr1,""",
    """    Cell = cerl:c_cons(cerl:c_var('_H'), cerl:c_var('_T')),
    case {bsa_on('T2cv'), G0#g.quality} of
        {true, full} ->
            bsa_pair_values(Addr1, V1, V2, A1, A2, L1, L2, Base2, Offset2,
                            Nif, Mut, Rest, G0, G2, Exit);
        _ ->
    cerl:c_let(
      [A1], Addr1,""")
rep("""          cerl:c_case(Pair,
                      [cerl:c_clause([cerl:c_cons(V1, V2)],
                                     seq(Rest, push(V2, G2), Exit))]))));""",
    """          cerl:c_case(Pair,
                      [case bsa_on('T2c') orelse bsa_on('T2cv') of
                           false ->
                               cerl:c_clause([cerl:c_cons(V1, V2)],
                                             seq(Rest, push(V2, G2), Exit));
                           true ->
                               cerl:c_clause([cerl:c_cons(V1, V2)],
                                             conj([bif(is_integer, [V1]),
                                                   bif(is_integer, [V2])]),
                                             seq(Rest, push(V2, G2), Exit))
                       end]))))
    end;""")

# ---- T2d: op1 / op2 results
rep("""        false -> call_op(op1, [cerl:c_atom(Op), A]);
        Expr -> Expr(A)""",
    """        false -> bsa_result(Op, call_op(op1, [cerl:c_atom(Op), A]));
        Expr -> Expr(A)""")
rep("""                false -> call_op(op2, [cerl:c_atom(Op), A, B]);
                Expr -> Expr(A, B)""",
    """                false -> bsa_result(Op,
                                    call_op(op2, [cerl:c_atom(Op), A, B]));
                Expr -> Expr(A, B)""")

# ---- T3a: unsigned64
rep("""unsigned64(Erl, A, B) ->
    Na = bif('<', [A, cerl:abstract(0)]),""",
    """unsigned64(Erl, A, B) ->
    case bsa_on('T3a') of
        true -> bsa_unsigned64(Erl, A, B);
        false -> unsigned64_(Erl, A, B)
    end.
unsigned64_(Erl, A, B) ->
    Na = bif('<', [A, cerl:abstract(0)]),""")

# ---- T3b: global.get inline
rep("""    cerl:c_let([V], call_op(global_at, [G0#g.mut, cerl:abstract(I)]),""",
    """    cerl:c_let([V], case bsa_on('T3b') of
                        true -> bif(element,
                                    [cerl:abstract(I + 1),
                                     bif(element, [cerl:abstract(#mut.globals),
                                                   G0#g.mut])]);
                        false -> call_op(global_at, [G0#g.mut,
                                                     cerl:abstract(I)])
                    end,""")

# ---- T3c: bounds
rep("""bound(i64_extend_i32_u, V, #g{bounds = Bs} = G) ->
    G#g{bounds = Bs#{cerl:var_name(V) => 16#FFFFFFFF}};""",
    """bound(i64_extend_i32_u, V, #g{bounds = Bs} = G) ->
    G#g{bounds = Bs#{cerl:var_name(V) => 16#FFFFFFFF}};
bound(i64_extend_i32_s, V, #g{bounds = Bs} = G) ->
    case bsa_on('T3c') of
        true -> G#g{bounds = Bs#{cerl:var_name(V) => 16#80000000}};
        false -> G
    end;""")
rep("""    Expr = case fits_immediate(Op, A, B, G0) of
               true -> unbounded(Op, A, B);
               false -> binop(Op, A, B, W)
           end,
    cerl:c_let([V], Expr, seq(Rest, push(V, G4), Exit)).""",
    """    {Expr, Bound} =
        case bsa_on('T3c') of
            false ->
                {case fits_immediate(Op, A, B, G0) of
                     true -> unbounded(Op, A, B);
                     false -> binop(Op, A, B, W)
                 end, none};
            true -> bsa_bounded(Op, A, B, W, G0)
        end,
    G5 = case Bound of
             none -> G4;
             _ -> G4#g{bounds = (G4#g.bounds)#{cerl:var_name(V) => Bound}}
         end,
    cerl:c_let([V], Expr, seq(Rest, push(V, G5), Exit)).""")
for site in ["seq(Rest, push(V, loaded(Kind, V, G2)), Exit))\n            end;",
             "seq(Rest, push(V, loaded(Kind, V, G5#g{tlb = Next})), Exit));",
             "seq(Rest, push(V, loaded(Kind, V, G2)), Exit));"]:
    rep(site, site.replace("loaded(Kind, V,", "bsa_loaded(N, Kind, V,"))

s += r'''

%%% -------------------------------------------- measurement prototypes only ---

bsa_on(Item) ->
    lists:member(atom_to_list(Item),
                 string:tokens(os:getenv("BSA_ITEMS", ""), ",")).

%% The range a narrow native load answers, `int' for an 8-byte integer one.
bsa_range(8, Kind) when Kind =:= i64_u; Kind =:= i64_s -> int;
bsa_range(N, Kind) when N < 8, (Kind =:= i32_s orelse Kind =:= i64_s) ->
    {-(1 bsl (8 * N - 1)), (1 bsl (8 * N - 1)) - 1};
bsa_range(N, Kind) when N < 8, (Kind =:= i32_u orelse Kind =:= u32 orelse
                                Kind =:= i64_u) ->
    {0, (1 bsl (8 * N)) - 1};
bsa_range(_, _) -> none.

bsa_in(R, Lo, Hi) ->
    conj([bif(is_integer, [R]), bif('>=', [R, cerl:abstract(Lo)]),
          bif('=<', [R, cerl:abstract(Hi)])]).

%% A value the helper answers, stated: a `case' of one clause.
bsa_typed(E, int, int) ->
    V = cerl:c_var('Cv'),
    cerl:c_case(E, [cerl:c_clause([V], bif(is_integer, [V]), V)]);
bsa_typed(E, Lo, Hi) ->
    V = cerl:c_var('Cv'),
    cerl:c_case(E, [cerl:c_clause([V], bsa_in(V, Lo, Hi), V)]).

bsa_i64_flags(#fn{type = {_, _, {functype, Ps, _}}}) -> [T =:= i64 || T <- Ps];
bsa_i64_flags(#fn{nparams = NP}) -> lists:duplicate(NP, false).

bsa_pair_values(Addr1, V1, V2, A1, A2, L1, L2, Base2, Offset2, Nif, Mut, Rest,
                G0, G2, Exit) ->
    H = cerl:c_var('Ph'), T = cerl:c_var('Pt'),
    Ints = fun(X, Y) -> conj([bif(is_integer, [X]), bif(is_integer, [Y])]) end,
    Loads = cerl:c_let(
              [L1], bsa_typed(load_at(Mut, 0, 8, i64_s, A1), int, int),
              cerl:c_let([L2], bsa_typed(load_at(Mut, 0, 8, i64_s, A2),
                                         int, int),
                         cerl:c_values([L1, L2]))),
    cerl:c_let(
      [A1], Addr1,
      cerl:c_let(
        [A2], address(Base2, Offset2, G0),
        cerl:c_let(
          [V1, V2],
          cerl:c_case(native(ld64s_2, [Nif, A1, A2]),
                      [cerl:c_clause([cerl:c_cons(H, T)], Ints(H, T),
                                     cerl:c_values([H, T])),
                       cerl:c_clause([cerl:c_var('_Oob')], Loads)]),
          seq(Rest, push(V2, G2), Exit)))).

bsa_result(Op, E) ->
    case bsa_on('T2d') of
        true -> bsa_result_(Op, E);
        false -> E
    end.
bsa_result_(Op, E) ->
    case atom_to_list(Op) of
        "i32_" ++ _ -> bsa_typed(E, -16#80000000, 16#7FFFFFFF);
        "i64_" ++ _ -> bsa_typed(E, int, int);
        _ -> E
    end.

%% Same sign: the signed order is the unsigned one. Different signs: the
%% negative one is the larger.
bsa_unsigned64(Erl, A, B) ->
    Z = cerl:abstract(0),
    One = cerl:abstract(1), Zero = cerl:abstract(0),
    {IfBNeg, IfANeg} = case Erl of
                           '<' -> {One, Zero};
                           '=<' -> {One, Zero};
                           '>' -> {Zero, One};
                           '>=' -> {Zero, One}
                       end,
    cerl:c_case(
      cerl:c_values([]),
      [cerl:c_clause([], conj([bif('>=', [A, Z]), bif('>=', [B, Z])]),
                     test(Erl, A, B)),
       cerl:c_clause([], conj([bif('<', [A, Z]), bif('<', [B, Z])]),
                     test(Erl, A, B)),
       cerl:c_clause([], bif('<', [B, Z]), IfBNeg),
       cerl:c_clause([], cerl:abstract(true), IfANeg)]).

%% An i64 binary operation with what is known of its operands' magnitudes.
bsa_bounded(Op, A, B, W, G) ->
    BA = bound_of(A, G), BB = bound_of(B, G),
    case {Op, BA, BB} of
        {Add, {ok, X}, {ok, Y}} when (Add =:= i64_add orelse Add =:= i64_sub),
                                     X + Y =< ?SMALL ->
            {bif(case Add of i64_add -> '+'; i64_sub -> '-' end, [A, B]),
             X + Y};
        {i64_and, _, _} ->
            %% Only a non-negative literal mask bounds it: two negative
            %% operands can give a larger magnitude than either.
            Lit = [cerl:concrete(E) || E <- [A, B], cerl:is_c_int(E),
                                       cerl:concrete(E) >= 0],
            case Lit of
                [] -> {binop(Op, A, B, W), none};
                Ms -> {binop(Op, A, B, W), lists:min(Ms)}
            end;
        {i64_shr_u, _, _} ->
            case cerl:is_c_int(B) andalso cerl:concrete(B) band 63 of
                S when is_integer(S), S >= 5 ->
                    {binop(Op, A, B, W), (1 bsl (64 - S)) - 1};
                _ -> {binop(Op, A, B, W), none}
            end;
        _ ->
            case fits_immediate(Op, A, B, G) of
                true ->
                    {unbounded(Op, A, B),
                     case {Op, BA, BB} of
                         {i64_mul, {ok, X}, {ok, Y}} -> X * Y;
                         {i64_shl, {ok, X}, _} ->
                             X bsl (cerl:concrete(B) band 63);
                         _ -> none
                     end};
                false -> {binop(Op, A, B, W), none}
            end
    end.

bsa_loaded(N, Kind, V, G0) ->
    G = loaded(Kind, V, G0),
    case bsa_on('T3c') andalso N < 8 andalso
         (Kind =:= i64_u orelse Kind =:= i64_s) of
        true ->
            M = case Kind of
                    i64_u -> (1 bsl (8 * N)) - 1;
                    i64_s -> 1 bsl (8 * N - 1)
                end,
            G#g{bounds = (G#g.bounds)#{cerl:var_name(V) => M}};
        false -> G
    end.
'''
open(p, 'w').write(s)
print("patched")
