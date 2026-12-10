-module(wasm_vm_lower).
-moduledoc """
Turns a module's validated functions into the engine's bytecode.

You do not call this; `wasm_vm` does, once per module, the first time an
instance made with `execution => native` runs. It reads only what validation
already accepted, and the C loader checks what it writes again before
anything runs (`c_src/wasm_vm.c`, `verify_func`), so a mistake here is a
refused module, never a wrong access.

## How a function becomes registers

WebAssembly's locals and its operand stack become one frame of registers:
local `i` is register `i`, and the operand at stack height `h` is register
`NLocals + h`. Nothing is allocated: each instruction reads and writes the
registers its stack positions name. A block's results land where its
fallthrough leaves them, so only a branch moves values, from the top of the
stack to the label's base. A call passes the register where its arguments
start, and the callee's frame begins there.

## What the engine runs

Integer arithmetic, locals, globals, `block`, `loop`, `if`, `br`, `br_if`,
`return`, direct calls, loads and stores on memory 0, `memory.size`, `select`
and the sign extensions, in functions whose own values are all i32 or i64.
Any other function is *external*: the engine hands a call to it back to
Erlang, which runs it in `wasm_exec`. `lower/1` answers how many of each, and
why the others were left out.

## Where things are

| you want | look at |
| --- | --- |
| the bytecode layout and every opcode | `c_src/wasm_vm.h` |
| the opcode table this module writes | `ops/0`, which must equal `wasm_mem_nif:vm_ops/0` |
| one function | `function/3`, `instr/2` |
| a branch and the values it moves | `branch/2` |
""".

-export([lower/1, ops/0]).

-include("wasm.hrl").
-include("wasm_exec.hrl").

-define(MAGIC, 16#314D5657).
-define(ABI, 1).
-define(MAX_FRAME, 65535).
-define(NATIVE, 0).
-define(EXTERNAL, 1).

%% The generator's state for one function.
-record(g, {
    out = [] :: [term()],        % tokens, newest first
    pos = 0 :: non_neg_integer(),% words written
    h = 0 :: non_neg_integer() | unreachable, % operand stack height
    maxh = 0 :: non_neg_integer(),
    nl :: non_neg_integer(),     % locals, parameters included
    ctrl = [] :: [tuple()],      % innermost first
    labels = 0 :: non_neg_integer(),
    funcs :: tuple(),
    types :: tuple(),
    gtypes :: tuple(),
    ops :: #{atom() => non_neg_integer()}
}).

%%% ------------------------------------------------------------- the api ---

-doc """
The bytecode of every function of an instance's module, and what was left to
Erlang.

`Info` is `#{native := N, external := M, reasons := #{Reason => Count}}`:
how many functions the engine runs, how many it hands back, and why.
""".
-spec lower(#inst{}) -> {ok, binary(), map()}.
lower(#inst{funcs = Funcs, types = Types, globaltypes = GTypes}) ->
    N = tuple_size(Funcs),
    Ops = maps:from_list([{Name, I} || {I, {Name, _}} <- lists:enumerate(0, ops())]),
    {Heads, Codes, _Off, Info} =
        lists:foldl(
          fun(I, {Hs, Cs, Off, Inf}) ->
                  case function(element(I, Funcs), Funcs,
                                {Types, GTypes, Ops}) of
                      {native, NP, NR, NL, Frame, Code} ->
                          Len = byte_size(Code) div 4,
                          {[[?NATIVE, NP, NR, NL, Frame, Off, Len] | Hs],
                           [Code | Cs], Off + Len, count(native, Inf)};
                      {external, NP, NR, Why} ->
                          {[[?EXTERNAL, NP, NR, 0, 0, 0, 0] | Hs], Cs, Off,
                           reason(Why, count(external, Inf))}
                  end
          end, {[], [], 0, #{native => 0, external => 0, reasons => #{}}},
          lists:seq(1, N)),
    Code = iolist_to_binary(lists:reverse(Codes)),
    Head = words([?MAGIC, ?ABI, N, tuple_size(GTypes), byte_size(Code) div 4
                  | lists:append(lists:reverse(Heads))]),
    {ok, <<Head/binary, Code/binary>>, Info}.

count(K, Info) -> maps:update_with(K, fun(V) -> V + 1 end, Info).

reason(Why, #{reasons := R} = Info) ->
    Info#{reasons := maps:update_with(Why, fun(V) -> V + 1 end, 1, R)}.

words(Ws) -> << <<W:32/little>> || W <- Ws >>.

-doc """
The opcodes, in the engine's order, as `{Name, Operands}`. The C table is the
authority; `wasm_vm_SUITE` checks this equals `wasm_mem_nif:vm_ops/0`.
""".
-spec ops() -> [{atom(), string()}].
ops() ->
    [{unreachable, ""}, {const32, "RI"}, {const64, "RII"}, {mov, "RR"}]
    ++ [{op(i32, O), "RRR"} || O <- binops()]
    ++ [{op(i64, O), "RRR"} || O <- binops()]
    ++ [{N, "RR"} || N <- unops()]
    ++ [{select, "RRRR"}, {global_get, "RG"}, {global_set, "GR"}]
    ++ [{N, "RRI"} || {N, _, _} <- loads()]
    ++ [{N, "RRI"} || {N, _} <- stores()]
    ++ [{memory_size, "R"}, {br, "T"}, {br_back, "TW"}, {br_if, "RT"},
        {br_if_back, "RTW"}, {br_unless, "RT"}, {call, "FR"}, {return, ""}].

binops() ->
    [add, sub, mul, div_s, div_u, rem_s, rem_u, 'and', 'or', 'xor', shl,
     shr_s, shr_u, rotl, rotr, eq, ne, lt_s, lt_u, gt_s, gt_u, le_s, le_u,
     ge_s, ge_u].

unops() ->
    [i32_eqz, i32_clz, i32_ctz, i32_popcnt, i64_eqz, i64_clz, i64_ctz,
     i64_popcnt, i32_wrap_i64, i64_extend_i32_s, i64_extend_i32_u,
     i32_extend8_s, i32_extend16_s, i64_extend8_s, i64_extend16_s,
     i64_extend32_s].

loads() ->
    [{i32_load, i32, 4}, {i64_load, i64, 8}, {i32_load8_s, i32, 1},
     {i32_load8_u, i32, 1}, {i32_load16_s, i32, 2}, {i32_load16_u, i32, 2},
     {i64_load8_s, i64, 1}, {i64_load8_u, i64, 1}, {i64_load16_s, i64, 2},
     {i64_load16_u, i64, 2}, {i64_load32_s, i64, 4}, {i64_load32_u, i64, 4}].

stores() ->
    [{i32_store, 4}, {i64_store, 8}, {i32_store8, 1}, {i32_store16, 2},
     {i64_store8, 1}, {i64_store16, 2}, {i64_store32, 4}].

op(T, O) -> list_to_atom(atom_to_list(T) ++ "_" ++ atom_to_list(O)).

%%% ----------------------------------------------------------- functions ---

%% A host function, or any function whose values are not all integers, is
%% external. Anything the generator does not handle throws `{unsupported, _}'
%% and makes the function external too: a refusal is a value, never a crash.
function(#hostfn{nparams = NP, nresults = NR}, _Funcs, _Ts) ->
    {external, NP, NR, host};
function(#fn{nparams = NP, nresults = NR, raw = Raw, type = Type} = F,
         Funcs, {Types, GTypes, Ops}) ->
    #functype{params = Ps, results = Rs} = functype(Type),
    case lists:all(fun int/1, Ps ++ Rs ++ local_types(F)) of
        false ->
            {external, NP, NR, float_value};
        true ->
            NL = NP + length(F#fn.defaults),
            G0 = #g{nl = NL, funcs = Funcs, types = Types, gtypes = GTypes,
                    ops = Ops, ctrl = [{func, 0, 0, NR, none}]},
            try body(wasm_validate_code:strip(Raw), G0) of
                G1 ->
                    G2 = finish(G1, NR),
                    %% At least the results: a body that never returns
                    %% still declares where they would go.
                    Frame = max(NL + G2#g.maxh, NR),
                    case Frame > ?MAX_FRAME of
                        true -> {external, NP, NR, frame_too_large};
                        false ->
                            {native, NP, NR, NL, Frame, resolve(G2)}
                    end
            catch
                throw:{unsupported, Why} -> {external, NP, NR, Why}
            end
    end.

functype({_Canon, #functype{} = T}) -> T;
functype({_Canon, _Group, #functype{} = T}) -> T;
functype(#functype{} = T) -> T;
functype(#subtype{body = #functype{} = T}) -> T.

local_types(#fn{locals = Ts, defaults = Ds}) when length(Ts) =:= length(Ds) ->
    Ts;
local_types(#fn{defaults = Ds}) ->
    %% A hand-made function without its types: zero defaults say nothing, so
    %% only an all-integer default list is taken as integers.
    [case is_integer(D) of true -> i64; false -> f64 end || D <- Ds].

int(i32) -> true;
int(i64) -> true;
int(_) -> false.

%% The end of the body: the results to the first registers, then return.
finish(#g{ctrl = [{func, _, _, _, _}]} = G, NR) ->
    case unreachable(G) of
        true -> emit(unreachable, [], G);
        false -> ret(NR, G)
    end.

%%% ----------------------------------------------------------- the stream ---

emit(Name, Operands, #g{out = Out, pos = Pos, ops = Ops} = G) ->
    Ws = [map_get(Name, Ops) | Operands],
    G#g{out = lists:reverse(Ws, Out), pos = Pos + length(Ws)}.

label(#g{labels = L} = G) -> {L, G#g{labels = L + 1}}.

define(L, #g{out = Out, pos = Pos} = G) ->
    G#g{out = [{def, L, Pos} | Out]}.

%% Labels take no words: a second pass puts each definition's position where
%% it was referred to.
resolve(#g{out = Out}) ->
    Toks = lists:reverse(Out),
    Defs = maps:from_list([{L, P} || {def, L, P} <- Toks]),
    words([case T of
               {ref, L} -> map_get(L, Defs);
               W -> W
           end || T <- Toks, not is_tuple(T) orelse element(1, T) =:= ref]).

reg(H, #g{nl = NL}) -> NL + H.

push(#g{h = H, maxh = M} = G) -> G#g{h = H + 1, maxh = max(M, H + 1)}.
pop(N, #g{h = H} = G) -> G#g{h = H - N}.
set_h(H, #g{maxh = M} = G) -> G#g{h = H, maxh = max(M, H)}.

unreachable(#g{h = H}) -> H =:= unreachable.

%%% --------------------------------------------------------------- bodies ---

%% After an instruction that never falls through, the rest of a body is
%% unreachable and is not written.
body([], G) -> G;
body([I | Rest], G) ->
    G1 = instr(I, G),
    case unreachable(G1) of
        true -> G1;
        false -> body(Rest, G1)
    end.

block_arity(empty, _G) -> {0, 0};
block_arity({valtype, T}, _G) -> int(T) orelse throw({unsupported, float_value}),
                                  {0, 1};
block_arity({typeidx, I}, #g{types = Ts}) ->
    #functype{params = P, results = R} = functype(element(I + 1, Ts)),
    lists:all(fun int/1, P ++ R) orelse throw({unsupported, float_value}),
    {length(P), length(R)}.

%% The end of a block: its results are where the fallthrough left them.
close({_Kind, Base, _NP, NR, _L}, G) -> set_h(Base + NR, G).

instr(nop, G) -> G;
instr(unreachable, G) ->
    (emit(unreachable, [], G))#g{h = unreachable};
instr({block, BT, Body}, #g{h = H, ctrl = C} = G0) ->
    {NP, NR} = block_arity(BT, G0),
    {L, G1} = label(G0),
    Frame = {block, H - NP, NP, NR, L},
    G2 = body(Body, G1#g{ctrl = [Frame | C]}),
    close(Frame, define(L, G2#g{ctrl = C}));
instr({loop, BT, Body}, #g{h = H, ctrl = C} = G0) ->
    {NP, NR} = block_arity(BT, G0),
    {L, G1} = label(G0),
    G2 = define(L, G1),
    Frame = {loop, H - NP, NP, NR, {L, G2#g.pos}},
    G3 = body(Body, G2#g{ctrl = [Frame | C]}),
    close(Frame, G3#g{ctrl = C});
instr({if_, BT, Then, Else}, #g{ctrl = C} = G0) ->
    {NP, NR} = block_arity(BT, G0),
    Cond = reg(G0#g.h - 1, G0),
    G1 = pop(1, G0),
    Base = G1#g.h - NP,
    {LEnd, G2} = label(G1),
    {LElse, G3} = case Else of
                      [] -> {LEnd, G2};
                      _ -> label(G2)
                  end,
    Frame = {block, Base, NP, NR, LEnd},
    G4 = emit(br_unless, [Cond, {ref, LElse}], G3),
    G5 = body(Then, G4#g{ctrl = [Frame | C]}),
    G6 = case Else of
             [] ->
                 G5;
             _ ->
                 G5a = case unreachable(G5) of
                           true -> G5;
                           false -> emit(br, [{ref, LEnd}], G5)
                       end,
                 body(Else, define(LElse, set_h(Base + NP, G5a)))
         end,
    close(Frame, define(LEnd, G6#g{ctrl = C}));
instr({br, N}, G) ->
    (branch(N, G))#g{h = unreachable};
instr({br_if, N}, G0) ->
    Cond = reg(G0#g.h - 1, G0),
    G = pop(1, G0),
    br_if(Cond, N, G);
instr(return, #g{ctrl = C} = G) ->
    {func, _, _, NR, _} = lists:last(C),
    (ret(NR, G))#g{h = unreachable};
instr({call, F}, #g{funcs = Funcs} = G) ->
    {NP, NR, Ps, Rs} = callee(element(F + 1, Funcs)),
    lists:all(fun int/1, Ps ++ Rs) orelse throw({unsupported, float_value}),
    Base = reg(G#g.h - NP, G),
    G1 = emit(call, [F, Base], G),
    set_h(G#g.h - NP + NR, G1);
instr(drop, G) -> pop(1, G);
instr({select, _}, #g{h = H} = G) ->
    G1 = emit(select, [reg(H - 3, G), reg(H - 1, G), reg(H - 3, G),
                       reg(H - 2, G)], G),
    pop(2, G1);
instr({local_get, I}, #g{h = H} = G) ->
    push(emit(mov, [reg(H, G), I], G));
instr({local_set, I}, #g{h = H} = G) ->
    pop(1, emit(mov, [I, reg(H - 1, G)], G));
instr({local_tee, I}, #g{h = H} = G) ->
    emit(mov, [I, reg(H - 1, G)], G);
instr({global_get, I}, #g{h = H} = G) ->
    global_int(I, G),
    push(emit(global_get, [reg(H, G), I], G));
instr({global_set, I}, #g{h = H} = G) ->
    global_int(I, G),
    pop(1, emit(global_set, [I, reg(H - 1, G)], G));
instr({i32_const, V}, #g{h = H} = G) ->
    push(emit(const32, [reg(H, G), V band 16#FFFFFFFF], G));
instr({i64_const, V}, #g{h = H} = G) ->
    U = V band 16#FFFFFFFFFFFFFFFF,
    push(emit(const64, [reg(H, G), U band 16#FFFFFFFF, U bsr 32], G));
instr({memory_size, 0}, #g{h = H} = G) ->
    push(emit(memory_size, [reg(H, G)], G));
instr({Op, {_Align, Offset, Mem}} = I, #g{h = H} = G) when is_atom(Op) ->
    (Mem =:= 0 andalso Offset =< 16#FFFFFFFF)
        orelse throw({unsupported, memory}),
    case {lists:keyfind(Op, 1, loads()), lists:keyfind(Op, 1, stores())} of
        {{Op, _, _}, false} ->
            emit(Op, [reg(H - 1, G), reg(H - 1, G), Offset], G);
        {false, {Op, _}} ->
            pop(2, emit(Op, [reg(H - 2, G), reg(H - 1, G), Offset], G));
        _ ->
            throw({unsupported, element(1, I)})
    end;
instr(Op, #g{h = H} = G) when is_atom(Op) ->
    case arith(Op) of
        bin -> pop(1, emit(Op, [reg(H - 2, G), reg(H - 2, G),
                                reg(H - 1, G)], G));
        un -> emit(Op, [reg(H - 1, G), reg(H - 1, G)], G);
        none -> throw({unsupported, Op})
    end;
instr(I, _G) when is_tuple(I) ->
    throw({unsupported, element(1, I)}).

arith(Op) ->
    case lists:member(Op, unops()) of
        true -> un;
        false ->
            case [x || T <- [i32, i64], O <- binops(), op(T, O) =:= Op] of
                [x] -> bin;
                [] -> none
            end
    end.

callee(#fn{nparams = NP, nresults = NR, type = T}) ->
    #functype{params = P, results = R} = functype(T),
    {NP, NR, P, R};
callee(#hostfn{nparams = NP, nresults = NR, type = T}) ->
    #functype{params = P, results = R} = functype(T),
    {NP, NR, P, R}.

global_int(I, #g{gtypes = GTs}) ->
    #globaltype{valtype = T} = element(I + 1, GTs),
    int(T) orelse throw({unsupported, float_value}).

%%% ------------------------------------------------------------- branches ---

%% A branch moves the values its label takes from the top of the stack to the
%% label's base, in ascending order: the base is never above the source, so
%% each register is read before anything writes it.
moves(Arity, Base, #g{h = H} = G) ->
    lists:foldl(fun(I, Acc) ->
                        Src = reg(H - Arity + I, G),
                        Dst = reg(Base + I, G),
                        case Src =:= Dst of
                            true -> Acc;
                            false -> emit(mov, [Dst, Src], Acc)
                        end
                end, G, lists:seq(0, Arity - 1)).

target(N, #g{ctrl = C}) -> lists:nth(N + 1, C).

%% Unconditional: the moves, then the jump. A branch to the function's own
%% label is a return; one to a loop goes back to its start and is charged.
branch(N, G) ->
    case target(N, G) of
        {func, _, _, NR, _} ->
            ret(NR, G);
        {loop, Base, NP, _NR, {L, Start}} ->
            G1 = moves(NP, Base, G),
            emit(br_back, [{ref, L}, max(1, G1#g.pos - Start)], G1);
        {block, Base, _NP, NR, L} ->
            emit(br, [{ref, L}], moves(NR, Base, G))
    end.

%% Conditional. When nothing has to move, one instruction; otherwise skip the
%% moves and the jump unless the condition holds.
br_if(Cond, N, G) ->
    case needs_moves(target(N, G), G) of
        false ->
            case target(N, G) of
                {loop, _Base, _NP, _NR, {L, Start}} ->
                    emit(br_if_back, [Cond, {ref, L},
                                      max(1, G#g.pos - Start)], G);
                {block, _Base, _NP, _NR, L} ->
                    emit(br_if, [Cond, {ref, L}], G);
                {func, _, _, _, _} ->
                    skip_unless(Cond, N, G)
            end;
        true ->
            skip_unless(Cond, N, G)
    end.

skip_unless(Cond, N, G0) ->
    {Skip, G1} = label(G0),
    G2 = emit(br_unless, [Cond, {ref, Skip}], G1),
    H = G2#g.h,
    G3 = branch(N, G2),
    define(Skip, G3#g{h = H}).

needs_moves({func, _, _, _, _}, _G) -> true;
needs_moves({loop, Base, NP, _, _}, #g{h = H}) -> NP > 0 andalso Base =/= H - NP;
needs_moves({block, Base, _, NR, _}, #g{h = H}) -> NR > 0 andalso Base =/= H - NR.

%% The function's results to its first registers, then return.
ret(NR, #g{h = H} = G) ->
    G1 = lists:foldl(fun(I, Acc) ->
                             Src = reg(H - NR + I, Acc),
                             case Src =:= I of
                                 true -> Acc;
                                 false -> emit(mov, [I, Src], Acc)
                             end
                     end, G, lists:seq(0, NR - 1)),
    emit(return, [], G1).
