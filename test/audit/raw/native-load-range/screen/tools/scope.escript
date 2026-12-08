#!/usr/bin/env escript
%% Measurement only. Static counts over one captured Core module of the
%% compiled tier and over the BEAM assembly the OTP compiler makes of it.
%%
%% usage: scope.escript CORE.bin OUT.term [full|baseline]
%%
%% Per function (every lifted continuation is one):
%%   core: candidate sites in the generated Core
%%   asm:  instruction count, frame size, typed operands of arithmetic and
%%         comparisons, remote calls, two-element tuple returns, and what
%%         happens to a narrow native load's result moved to a y register
-mode(compile).

-define(ARITH, ['+', '-', '*', 'bsl', 'bsr', 'band', 'bor', 'bxor', 'div',
                'rem']).
-define(TESTS, [is_lt, is_ge, is_eq_exact, is_ne_exact, is_eq, is_ne]).
-define(CMPS, ['<', '>', '=<', '>=', '=:=', '=/=', '==', '/=']).
-define(NARROW, [ld8, ld16, ld32, ld8s, ld16s, ld32s]).

main([In, Out]) -> main([In, Out, "full"]);
main([In, Out, Q]) ->
    {ok, B} = file:read_file(In),
    Core = binary_to_term(B),
    Mod = cerl:atom_val(cerl:module_name(Core)),
    CoreStats = maps:from_list(
                  [{{cerl:fname_id(N), cerl:fname_arity(N)}, core_fun(F)}
                   || {N, F} <- cerl:module_defs(Core)]),
    Copts = [from_core, binary, 'S', return_errors] ++
            case Q of "baseline" -> [no_ssa_opt]; _ -> [] end,
    {T, {ok, Mod, {Mod, _, _, _, Fs, _}}} = timer:tc(compile, forms, [Core, Copts]),
    AsmStats = maps:from_list([{{F, A}, asm_fun(Is)}
                               || {function, F, A, _, Is} <- Fs]),
    Keys = lists:usort(maps:keys(CoreStats) ++ maps:keys(AsmStats)),
    Funs = [{K, maps:get(K, CoreStats, #{}), maps:get(K, AsmStats, #{})}
            || K <- Keys],
    ok = file:write_file(Out, term_to_binary(#{module => Mod, quality => Q,
                                               compile_us => T,
                                               funs => Funs})),
    io:format("~s: ~b functions, compile ~.1f s~n",
              [Mod, length(Funs), T / 1.0e6]),
    halt().

%%% ------------------------------------------------------------- Core ---

core_fun(F) ->
    Arity = cerl:fun_arity(F),
    C0 = #{arity => Arity, nif_binding => nif_binding(cerl:fun_body(F))},
    cerl_trees:fold(fun core_node/2, C0, cerl:fun_body(F)).

bump(K, M) -> maps:update_with(K, fun(V) -> V + 1 end, 1, M).

core_node(N, Acc) ->
    case cerl:type(N) of
        call ->
            M = cerl:call_module(N), F = cerl:call_name(N),
            case cerl:is_c_atom(M) andalso cerl:is_c_atom(F) of
                true -> core_call(cerl:atom_val(M), cerl:atom_val(F),
                                  cerl:call_args(N), Acc);
                false -> Acc
            end;
        _ -> Acc
    end.

core_call(wasm_mem_nif, F, _Args, Acc) -> bump({nif, F}, Acc);
core_call(wasm_exec, F, [Op | _], Acc) when F =:= op1; F =:= op2 ->
    case cerl:is_c_atom(Op) of
        true -> bump({exec, F, cerl:atom_val(Op)}, Acc);
        false -> bump({exec, F, '?'}, Acc)
    end;
core_call(wasm_exec, F, _Args, Acc) -> bump({exec, F}, Acc);
core_call(erlang, '=:=', [A, B], Acc) ->
    case neg_test(A) andalso neg_test(B) of
        true -> bump(unsigned64, Acc);
        false -> Acc
    end;
core_call(erlang, '>=', [_, L], Acc) ->
    case cerl:is_c_int(L) andalso cerl:concrete(L) =:= -(1 bsl 63) of
        true -> bump(wrap_sum64, Acc);
        false -> Acc
    end;
core_call(atomics, F, _, Acc) -> bump({atomics, F}, Acc);
core_call(_, _, _, Acc) -> Acc.

neg_test(E) ->
    cerl:type(E) =:= call andalso
        cerl:is_c_atom(cerl:call_module(E)) andalso
        cerl:atom_val(cerl:call_module(E)) =:= erlang andalso
        cerl:atom_val(cerl:call_name(E)) =:= '<' andalso
        case cerl:call_args(E) of
            [_, Z] -> cerl:is_c_int(Z) andalso cerl:concrete(Z) =:= 0;
            _ -> false
        end.

%% `let Nif = element(I, element(M + 1, element(#mut.mems, Mut)))' first.
nif_binding(Body) ->
    case cerl:type(Body) of
        'let' ->
            elements(cerl:let_arg(Body), 0) >= 3;
        _ -> false
    end.

elements(E, N) ->
    case cerl:type(E) =:= call andalso
         cerl:is_c_atom(cerl:call_name(E)) andalso
         cerl:atom_val(cerl:call_name(E)) =:= element of
        true -> elements(lists:last(cerl:call_args(E)), N + 1);
        false -> N
    end.

%%% -------------------------------------------------------------- asm ---

asm_fun(Is) ->
    A0 = #{instrs => length(Is), frame => frame(Is)},
    A1 = lists:foldl(fun asm_instr/2, A0, Is),
    A2 = tuple_returns(Is, A1),
    spills(Is, A2).

frame(Is) ->
    lists:max([0 | [N || I <- Is, N <- [alloc(I)], is_integer(N)]]).

alloc({allocate, N, _}) -> N;
alloc({allocate_heap, N, _, _}) -> N;
alloc({allocate_zero, N, _}) -> N;
alloc({allocate_heap_zero, N, _, _}) -> N;
alloc(_) -> none.

asm_instr({gc_bif, Op, _, _, Args, _}, Acc) ->
    arith(Op, Args, Acc);
asm_instr({bif, Op, _, Args, _}, Acc) ->
    case lists:member(Op, ?CMPS) of
        true -> bump({bool, Op, class(Args)}, Acc);
        false -> arith(Op, Args, Acc)
    end;
asm_instr({test, T, _, Args}, Acc) ->
    case lists:member(T, ?TESTS) andalso
         not lists:any(fun({atom, _}) -> true; (nil) -> true;
                          (_) -> false end, Args) of
        true -> bump({test, T, class(Args)}, Acc);
        false -> Acc
    end;
asm_instr({Call, _, {extfunc, M, F, A}}, Acc)
  when Call =:= call_ext; Call =:= call_ext_only ->
    bump({call_ext, M, F, A}, Acc);
asm_instr({call_ext_last, _, {extfunc, M, F, A}, _}, Acc) ->
    bump({call_ext, M, F, A}, Acc);
asm_instr({Call, _, _}, Acc) when Call =:= call; Call =:= call_only ->
    bump(local_call, Acc);
asm_instr({call_last, _, _, _}, Acc) -> bump(local_call, Acc);
asm_instr({move, _, {y, _}}, Acc) -> bump(move_to_y, Acc);
asm_instr({move, {y, _}, _}, Acc) -> bump(move_from_y, Acc);
asm_instr({put_tuple2, _, {list, L}}, Acc) ->
    bump({tuple, length(L)}, Acc);
asm_instr({put_list, _, _, _}, Acc) -> bump(cons, Acc);
asm_instr({get_list, _, _, _}, Acc) -> bump(get_list, Acc);
asm_instr({get_tuple_element, _, _, _}, Acc) -> bump(get_tuple_element, Acc);
asm_instr(_, Acc) -> Acc.

arith(Op, Args, Acc) ->
    case lists:member(Op, ?ARITH) of
        true -> bump({arith, Op, class(Args)}, Acc);
        false -> Acc
    end.

%% The worst operand decides: lit < range < half < int < number < any.
class(Args) ->
    Cs = [C || A <- Args, C <- [operand(A)], C =/= lit],
    case Cs of
        [] -> lit;
        _ -> lists:foldl(fun worse/2, range, Cs)
    end.

rank(range) -> 1; rank(half) -> 2; rank(int) -> 3; rank(number) -> 4;
rank(other) -> 5; rank(any) -> 6.

worse(A, B) -> case rank(A) >= rank(B) of true -> A; false -> B end.

operand({integer, _}) -> lit;
operand({float, _}) -> lit;
operand({atom, _}) -> lit;
operand({literal, _}) -> lit;
operand(nil) -> lit;
operand({tr, _, {t_integer, {L, H}}}) when is_integer(L), is_integer(H) ->
    range;
operand({tr, _, {t_integer, {_, _}}}) -> half;
operand({tr, _, {t_integer, any}}) -> int;
operand({tr, _, {t_number, _}}) -> number;
operand({tr, _, _}) -> other;
operand({x, _}) -> any;
operand({y, _}) -> any;
operand(_) -> other.

%% A two-element tuple built and returned: `{Result, Mut}'.
tuple_returns([{put_tuple2, {x, 0}, {list, [_, _]}} | Rest], Acc) ->
    case returns(Rest) of
        true -> tuple_returns(Rest, bump(pair_return, Acc));
        false -> tuple_returns(Rest, Acc)
    end;
tuple_returns([_ | Rest], Acc) -> tuple_returns(Rest, Acc);
tuple_returns([], Acc) -> Acc.

returns([{deallocate, _} | R]) -> returns(R);
returns([return | _]) -> true;
returns(_) -> false.

%% After a narrow native load the result is in x0. If it is moved to a y
%% register, is that copy read only before the next call (a spill that a
%% register would have held) or after it (a value live across a call)?
%% A linear scan that ignores branches: an estimate, reported as one.
spills([{call_ext, _, {extfunc, wasm_mem_nif, F, 2}} | Rest], Acc) ->
    case lists:member(F, ?NARROW) of
        true -> spills(Rest, spill_after(Rest, Acc));
        false -> spills(Rest, Acc)
    end;
spills([_ | Rest], Acc) -> spills(Rest, Acc);
spills([], Acc) -> Acc.

spill_after([{move, {x, 0}, {y, _} = Y} | Rest], Acc) ->
    bump({narrow_spill, first_use(Y, Rest, false)}, Acc);
spill_after(_, Acc) -> bump({narrow_spill, none}, Acc).

first_use(_Y, [], _Called) -> unread;
first_use(Y, [I | Rest], Called) ->
    case {reads(Y, I), is_call(I)} of
        {true, _} when Called -> after_call;
        {true, _} -> before_call;
        {false, true} -> first_use(Y, Rest, true);
        {false, false} ->
            case writes(Y, I) of
                true -> unread;
                false -> first_use(Y, Rest, Called)
            end
    end.

reads(Y, I) ->
    Args = case I of
               {move, S, _} -> [S];
               {test, _, _, As} -> As;
               {gc_bif, _, _, _, As, _} -> As;
               {bif, _, _, As, _} -> As;
               {put_list, H, T, _} -> [H, T];
               {put_tuple2, _, {list, L}} -> L;
               {get_tuple_element, S, _, _} -> [S];
               {get_list, S, _, _} -> [S];
               {select_val, S, _, _} -> [S];
               {test, _, _, _, As, _} -> As;
               _ -> []
           end,
    lists:any(fun({tr, R, _}) -> R =:= Y; (R) -> R =:= Y end, Args).

writes(Y, {move, _, D}) -> D =:= Y;
writes(_, _) -> false.

is_call(I) ->
    element(1, I) =:= call orelse element(1, I) =:= call_ext orelse
        element(1, I) =:= call_ext_only orelse element(1, I) =:= call_only orelse
        element(1, I) =:= call_last orelse element(1, I) =:= call_ext_last orelse
        element(1, I) =:= call_fun orelse element(1, I) =:= call_fun2.
