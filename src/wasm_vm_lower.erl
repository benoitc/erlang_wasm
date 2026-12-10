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

The numeric instructions of WebAssembly 2.0 on i32, i64, f32 and f64, locals,
globals, every branch (`br_table` included), direct, indirect and tail calls,
loads and stores on memory 0, `memory.size`, `memory.grow`, `memory.fill` and
`memory.copy`, `select`, and blocks with any number of parameters and
results. A function that uses anything else, or holds a value of another
type, is *external*: the engine hands a call to it back to Erlang, which runs
it in `wasm_exec`. `lower/1` answers how many of each, and why the others
were left out.

An indirect call through a table the module alone decides (the validator's
`table_candidates`, less every table some function writes) is resolved in
the engine from a copy of the table, its *view*. Any other indirect call, and
any slot the view cannot settle, is resolved in Erlang.

## Where things are

| you want | look at |
| --- | --- |
| the bytecode layout and every opcode | `c_src/wasm_vm.h` |
| the opcode table this module writes | `ops/0`, held to the engine's |
| one function | `function/2`, `instr/2` |
| a branch and the values it moves | `branch/2`, `br_table/3` |
| an indirect call | `indirect/4` |
| the tables the engine reads itself | `views/1` |
""".

-export([lower/1, ops/0]).

-include("wasm.hrl").
-include("wasm_exec.hrl").
-include("wasm_validate.hrl").

-define(MAGIC, 16#314D5657).
-define(ABI, 1).
-define(MAX_FRAME, 65535).
-define(NATIVE, 0).
-define(EXTERNAL, 1).
-define(NULL_SLOT, 16#FFFFFFFF).
-define(NO_VIEW, 16#FFFFFFFF).
%% A canonical type nothing else has: one for a function whose type this
%% cannot read, another for a type index that is not a function type, so the
%% two never match and the call goes to Erlang.
-define(NO_FN_CANON, 16#FFFFFFFE).
-define(NO_TYPE_CANON, 16#FFFFFFFD).

%% What every function of the module is lowered against.
-record(env, {
    funcs :: tuple(),
    types :: tuple(),
    gtypes :: tuple(),
    ops :: #{atom() => non_neg_integer()},
    arith :: #{atom() => un | bin | none},
    tables :: tuple(),
    views :: #{non_neg_integer() => non_neg_integer()}
}).

%% The generator's state for one function.
-record(g, {
    out = [] :: [term()],        % tokens, newest first
    pos = 0 :: non_neg_integer(),% words written
    h = 0 :: non_neg_integer() | unreachable, % operand stack height
    maxh = 0 :: non_neg_integer(),
    nl :: non_neg_integer(),     % locals, parameters included
    ctrl = [] :: [tuple()],      % innermost first
    labels = 0 :: non_neg_integer(),
    env :: #env{}
}).

%%% ------------------------------------------------------------- the api ---

-doc """
The bytecode of every function of an instance's module, and what was left to
Erlang.

`Info` is `#{native := N, external := M, reasons := #{Reason => Count}}`:
how many functions the engine runs, how many it hands back, and why.
""".
-spec lower(#inst{}) -> {ok, binary(), map()}.
lower(#inst{funcs = Funcs, types = Types, globaltypes = GTypes} = Inst) ->
    N = tuple_size(Funcs),
    Ops = maps:from_list([{Name, I}
                          || {I, {Name, _}} <- lists:enumerate(0, ops())]),
    {Canon, Canons} = canons(Inst),
    {Views, ViewWords, Slots} = views(Inst),
    Env = #env{funcs = Funcs, types = Types, gtypes = GTypes, ops = Ops,
               arith = arith_table(), tables = tables(Inst),
               views = Views},
    {Heads, Codes, _Off, Info} =
        lists:foldl(
          fun(I, {Hs, Cs, Off, Inf}) ->
                  F = element(I, Funcs),
                  C = fn_canon(F, Canons),
                  case function(F, Env) of
                      {native, NP, NR, NL, Frame, Code} ->
                          Len = byte_size(Code) div 4,
                          {[[?NATIVE, NP, NR, NL, Frame, Off, Len, C] | Hs],
                           [Code | Cs], Off + Len, count(native, Inf)};
                      {external, NP, NR, Why} ->
                          {[[?EXTERNAL, NP, NR, 0, 0, 0, 0, C] | Hs], Cs, Off,
                           reason(Why, count(external, Inf))}
                  end
          end, {[], [], 0, #{native => 0, external => 0, reasons => #{}}},
          lists:seq(1, N)),
    TypeWords = [type_words(T, element(I + 1, Canon), Canons)
                 || {I, T} <- lists:enumerate(0, tuple_to_list(Types))],
    Code = iolist_to_binary(lists:reverse(Codes)),
    Head = words([?MAGIC, ?ABI, N, tuple_size(GTypes), tuple_size(Types),
                  map_size(Views), length(Slots), byte_size(Code) div 4
                  | lists:append([lists:append(lists:reverse(Heads)),
                                  lists:append(TypeWords), ViewWords,
                                  Slots])]),
    {ok, <<Head/binary, Code/binary>>, Info}.

count(K, Info) -> maps:update_with(K, fun(V) -> V + 1 end, Info).

reason(Why, #{reasons := R} = Info) ->
    Info#{reasons := maps:update_with(Why, fun(V) -> V + 1 end, 1, R)}.

words(Ws) -> << <<W:32/little>> || W <- Ws >>.

%% Each canonical type the module names, numbered: the engine runs an
%% indirect call itself only when the function's number is the type's.
canons(#inst{canon = Canon, types = Types}) ->
    Padded = case tuple_size(Canon) =:= tuple_size(Types) of
                 true -> Canon;
                 false -> list_to_tuple(lists:duplicate(tuple_size(Types),
                                                        none))
             end,
    Ids = lists:foldl(fun(none, M) -> M;
                         (C, M) -> case is_map_key(C, M) of
                                       true -> M;
                                       false -> M#{C => map_size(M)}
                                   end
                      end, #{}, tuple_to_list(Padded)),
    {Padded, Ids}.

fn_canon(#fn{type = T}, Canons) -> canon_of(T, Canons);
fn_canon(#hostfn{type = T}, Canons) -> canon_of(T, Canons).

canon_of({C, _Supers, #functype{}}, Canons) ->
    maps:get(C, Canons, ?NO_FN_CANON);
canon_of({C, #functype{}}, Canons) -> maps:get(C, Canons, ?NO_FN_CANON);
canon_of(_, _Canons) -> ?NO_FN_CANON.

type_words(T, C, Canons) ->
    case tsig(T) of
        {NP, NR} -> [NP, NR, maps:get(C, Canons, ?NO_TYPE_CANON)];
        undefined -> [0, 0, ?NO_TYPE_CANON]
    end.

%% A struct or array type has no signature, and no indirect call names one.
tsig(#functype{params = P, results = R}) -> {length(P), length(R)};
tsig(#subtype{body = #functype{params = P, results = R}}) ->
    {length(P), length(R)};
tsig({_Canon, #functype{} = T}) -> tsig(T);
tsig({_Canon, _Supers, #functype{} = T}) -> tsig(T);
tsig(_) -> undefined.

tables(#inst{ctx = #ctx{tables = Ts}}) -> Ts;
tables(#inst{}) -> {}.

%% The tables whose contents the module alone decides, as `wasm_jit' finds
%% them: each a view, numbered, and its slots one after another.
views(#inst{funcs = Funcs, ctx = #ctx{table_candidates = Cands}})
  when map_size(Cands) > 0 ->
    Written = wasm_validate:written_tables(
                [F#fn.raw || F <- tuple_to_list(Funcs), is_record(F, fn)]),
    Static = lists:sort(maps:to_list(maps:without(maps:keys(Written), Cands))),
    {Views, Words, Slots, _} =
        lists:foldl(
          fun({T, Contents}, {Vs, Ws, Ss, Off}) ->
                  L = [case S of null -> ?NULL_SLOT; F -> F end
                       || S <- tuple_to_list(Contents)],
                  {Vs#{T => map_size(Vs)}, [Ws, Off, length(L)], [Ss, L],
                   Off + length(L)}
          end, {#{}, [], [], 0}, Static),
    {Views, lists:flatten(Words), lists:flatten(Slots)};
views(#inst{}) ->
    {#{}, [], []}.

-doc """
The opcodes, in the engine's order, as `{Name, Operands}`. The C table is the
authority; `wasm_vm_SUITE` checks this equals the table the memory library
answers.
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
    ++ [{memory_size, "R"}]
    ++ [{op(T, O), "RRR"} || T <- [f32, f64], O <- fbinops()]
    ++ [{op(T, O), "RR"} || T <- [f32, f64], O <- funops()]
    ++ [{N, "RR"} || N <- convs()]
    ++ [{memory_grow, "RR"}, {memory_fill, "RRR"}, {memory_copy, "RRR"},
        {br, "T"}, {br_back, "TW"}, {br_if, "RT"}, {br_if_back, "RTW"},
        {br_unless, "RT"}, {br_table, "RL"}, {call, "FB"},
        {call_indirect, "RYIVB"}, {return_call, "FB"},
        {return_call_indirect, "RYIVB"}, {return, ""}].

binops() ->
    [add, sub, mul, div_s, div_u, rem_s, rem_u, 'and', 'or', 'xor', shl,
     shr_s, shr_u, rotl, rotr, eq, ne, lt_s, lt_u, gt_s, gt_u, le_s, le_u,
     ge_s, ge_u].

unops() ->
    [i32_eqz, i32_clz, i32_ctz, i32_popcnt, i64_eqz, i64_clz, i64_ctz,
     i64_popcnt, i32_wrap_i64, i64_extend_i32_s, i64_extend_i32_u,
     i32_extend8_s, i32_extend16_s, i64_extend8_s, i64_extend16_s,
     i64_extend32_s].

fbinops() ->
    [add, sub, mul, 'div', min, max, copysign, eq, ne, lt, gt, le, ge].

funops() -> [abs, neg, ceil, floor, trunc, nearest, sqrt].

convs() ->
    [i32_trunc_f32_s, i32_trunc_f32_u, i32_trunc_f64_s, i32_trunc_f64_u,
     i64_trunc_f32_s, i64_trunc_f32_u, i64_trunc_f64_s, i64_trunc_f64_u,
     i32_trunc_sat_f32_s, i32_trunc_sat_f32_u, i32_trunc_sat_f64_s,
     i32_trunc_sat_f64_u, i64_trunc_sat_f32_s, i64_trunc_sat_f32_u,
     i64_trunc_sat_f64_s, i64_trunc_sat_f64_u,
     f32_convert_i32_s, f32_convert_i32_u, f32_convert_i64_s,
     f32_convert_i64_u, f64_convert_i32_s, f64_convert_i32_u,
     f64_convert_i64_s, f64_convert_i64_u, f32_demote_f64, f64_promote_f32].

%% A value is its bits in a register, so reinterpreting one moves nothing.
reinterprets() ->
    [i32_reinterpret_f32, i64_reinterpret_f64, f32_reinterpret_i32,
     f64_reinterpret_i64].

loads() ->
    [{i32_load, i32, 4}, {i64_load, i64, 8}, {i32_load8_s, i32, 1},
     {i32_load8_u, i32, 1}, {i32_load16_s, i32, 2}, {i32_load16_u, i32, 2},
     {i64_load8_s, i64, 1}, {i64_load8_u, i64, 1}, {i64_load16_s, i64, 2},
     {i64_load16_u, i64, 2}, {i64_load32_s, i64, 4}, {i64_load32_u, i64, 4}].

stores() ->
    [{i32_store, 4}, {i64_store, 8}, {i32_store8, 1}, {i32_store16, 2},
     {i64_store8, 1}, {i64_store16, 2}, {i64_store32, 4}].

%% A float load or store moves the same bits as the integer one of its width.
access(f32_load) -> i32_load;
access(f64_load) -> i64_load;
access(f32_store) -> i32_store;
access(f64_store) -> i64_store;
access(Op) -> Op.

op(T, O) -> list_to_atom(atom_to_list(T) ++ "_" ++ atom_to_list(O)).

%%% ----------------------------------------------------------- functions ---

%% A host function, or any function holding a value of a type the engine
%% does not have, is external. Anything the generator does not handle throws
%% `{unsupported, _}' and makes the function external too: a refusal is a
%% value, never a crash.
function(#hostfn{nparams = NP, nresults = NR}, _Env) ->
    {external, NP, NR, host};
function(#fn{nparams = NP, nresults = NR, raw = Raw, type = Type} = F, Env) ->
    #functype{params = Ps, results = Rs} = functype(Type),
    case lists:all(fun num/1, Ps ++ Rs ++ local_types(F)) of
        false ->
            {external, NP, NR, value_type};
        true ->
            NL = NP + length(F#fn.defaults),
            G0 = #g{nl = NL, env = Env, ctrl = [{func, 0, 0, NR, none}]},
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
functype({_Canon, _Supers, #functype{} = T}) -> T;
functype(#functype{} = T) -> T;
functype(#subtype{body = #functype{} = T}) -> T.

local_types(#fn{locals = Ts, defaults = Ds}) when length(Ts) =:= length(Ds) ->
    Ts;
local_types(#fn{defaults = Ds}) ->
    %% A hand-made function without its types: a default says only whether
    %% it is a number, and that is all this asks.
    [if is_integer(D) -> i64; is_float(D) -> f64; true -> ref end || D <- Ds].

num(i32) -> true;
num(i64) -> true;
num(f32) -> true;
num(f64) -> true;
num(_) -> false.

nums(Ts) -> lists:all(fun num/1, Ts) orelse throw({unsupported, value_type}).

%% The end of the body: the results to the first registers, then return.
finish(#g{ctrl = [{func, _, _, _, _}]} = G, NR) ->
    case unreachable(G) of
        true -> emit(unreachable, [], G);
        false -> ret(NR, G)
    end.

%%% ----------------------------------------------------------- the stream ---

emit(Name, Operands, #g{out = Out, pos = Pos, env = #env{ops = Ops}} = G) ->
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
block_arity({valtype, T}, _G) -> nums([T]), {0, 1};
block_arity({typeidx, I}, G) ->
    #functype{params = P, results = R} = type_at(I, G),
    nums(P ++ R),
    {length(P), length(R)}.

type_at(I, #g{env = #env{types = Ts}}) -> functype(element(I + 1, Ts)).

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
instr({br_table, Labels, Default}, G) ->
    (br_table(Labels, Default, G))#g{h = unreachable};
instr(return, #g{ctrl = C} = G) ->
    {func, _, _, NR, _} = lists:last(C),
    (ret(NR, G))#g{h = unreachable};
instr({call, F}, G) ->
    {NP, NR} = callee(F, G),
    Base = reg(G#g.h - NP, G),
    G1 = emit(call, [F, Base], G),
    set_h(G#g.h - NP + NR, G1);
instr({return_call, F}, G) ->
    {NP, _NR} = callee(F, G),
    (emit(return_call, [F, reg(G#g.h - NP, G)], G))#g{h = unreachable};
instr({call_indirect, TI, TabI}, G) ->
    indirect(call_indirect, TI, TabI, G);
instr({return_call_indirect, TI, TabI}, G) ->
    (indirect(return_call_indirect, TI, TabI, G))#g{h = unreachable};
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
    global_num(I, G),
    push(emit(global_get, [reg(H, G), I], G));
instr({global_set, I}, #g{h = H} = G) ->
    global_num(I, G),
    pop(1, emit(global_set, [I, reg(H - 1, G)], G));
instr({i32_const, V}, #g{h = H} = G) ->
    push(emit(const32, [reg(H, G), V band 16#FFFFFFFF], G));
instr({i64_const, V}, #g{h = H} = G) ->
    push(const64(reg(H, G), V band 16#FFFFFFFFFFFFFFFF, G));
instr({f32_const, V}, #g{h = H} = G) ->
    push(emit(const32, [reg(H, G), wasm_num:f32_to_bits(V)], G));
instr({f64_const, V}, #g{h = H} = G) ->
    push(const64(reg(H, G), wasm_num:f64_to_bits(V), G));
instr({memory_size, 0}, #g{h = H} = G) ->
    push(emit(memory_size, [reg(H, G)], G));
instr({memory_grow, 0}, #g{h = H} = G) ->
    emit(memory_grow, [reg(H - 1, G), reg(H - 1, G)], G);
instr({memory_fill, 0}, #g{h = H} = G) ->
    pop(3, emit(memory_fill, [reg(H - 3, G), reg(H - 2, G), reg(H - 1, G)],
                G));
instr({memory_copy, 0, 0}, #g{h = H} = G) ->
    pop(3, emit(memory_copy, [reg(H - 3, G), reg(H - 2, G), reg(H - 1, G)],
                G));
instr({Op0, {_Align, Offset, Mem}} = I, #g{h = H} = G) when is_atom(Op0) ->
    (Mem =:= 0 andalso Offset =< 16#FFFFFFFF)
        orelse throw({unsupported, memory}),
    Op = access(Op0),
    case {lists:keyfind(Op, 1, loads()), lists:keyfind(Op, 1, stores())} of
        {{Op, _, _}, false} ->
            emit(Op, [reg(H - 1, G), reg(H - 1, G), Offset], G);
        {false, {Op, _}} ->
            pop(2, emit(Op, [reg(H - 2, G), reg(H - 1, G), Offset], G));
        _ ->
            throw({unsupported, element(1, I)})
    end;
instr(Op, #g{h = H} = G) when is_atom(Op) ->
    case maps:get(Op, G#g.env#env.arith, unknown) of
        bin -> pop(1, emit(Op, [reg(H - 2, G), reg(H - 2, G),
                                reg(H - 1, G)], G));
        un -> emit(Op, [reg(H - 1, G), reg(H - 1, G)], G);
        none -> G;
        unknown -> throw({unsupported, Op})
    end;
instr(I, _G) when is_tuple(I) ->
    throw({unsupported, element(1, I)}).

const64(R, U, G) -> emit(const64, [R, U band 16#FFFFFFFF, U bsr 32], G).

%% How each plain instruction is written, by its name.
arith_table() ->
    maps:from_list(
      [{N, un} || N <- unops() ++ convs()]
      ++ [{op(T, O), un} || T <- [f32, f64], O <- funops()]
      ++ [{op(T, O), bin} || T <- [i32, i64], O <- binops()]
      ++ [{op(T, O), bin} || T <- [f32, f64], O <- fbinops()]
      ++ [{N, none} || N <- reinterprets()]).

callee(F, #g{env = #env{funcs = Funcs}}) ->
    #functype{params = P, results = R} =
        case element(F + 1, Funcs) of
            #fn{type = T} -> functype(T);
            #hostfn{type = T} -> functype(T)
        end,
    nums(P ++ R),
    {length(P), length(R)}.

%% An indirect call: the index on top, the arguments under it. The engine
%% settles it from the table's view when there is one.
indirect(Op, TI, TabI, #g{h = H, env = #env{views = Views}} = G) ->
    i32_table(TabI, G),
    #functype{params = P, results = R} = type_at(TI, G),
    nums(P ++ R),
    NP = length(P),
    View = maps:get(TabI, Views, ?NO_VIEW),
    G1 = emit(Op, [reg(H - 1, G), TI, TabI, View, reg(H - 1 - NP, G)], G),
    set_h(H - 1 - NP + length(R), G1).

%% The engine reads a table index as an i32.
i32_table(TabI, #g{env = #env{tables = Ts}}) when TabI < tuple_size(Ts) ->
    case element(TabI + 1, Ts) of
        #tabletype{limits = #limits{index_type = i32}} -> ok;
        _ -> throw({unsupported, table64})
    end;
i32_table(_TabI, _G) ->
    throw({unsupported, table}).

global_num(I, #g{env = #env{gtypes = GTs}}) ->
    #globaltype{valtype = T} = element(I + 1, GTs),
    nums([T]).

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

%% A table of labels. A block ahead with nothing to move is reached straight
%% from the table; any other label, a loop or a return included, through a
%% stub after it that does what `br' would. Every target of the table is then
%% ahead of it, and only a stub's own back-edge goes back.
br_table(Labels, Default, #g{h = H} = G0) ->
    Idx = reg(H - 1, G0),
    G1 = pop(1, G0),
    All = Labels ++ [Default],
    {Refs, Stubs, G2} =
        lists:foldl(
          fun(N, {Rs, Ss, G}) when is_map_key(N, Rs) -> {Rs, Ss, G};
             (N, {Rs, Ss, G}) ->
                  case {target(N, G), needs_moves(target(N, G), G)} of
                      {{block, _, _, _, L}, false} -> {Rs#{N => L}, Ss, G};
                      _ ->
                          {S, G3} = label(G),
                          {Rs#{N => S}, [{N, S} | Ss], G3}
                  end
          end, {#{}, [], G1}, All),
    G4 = emit(br_table, [Idx, length(Labels)
                         | [{ref, map_get(N, Refs)} || N <- All]], G2),
    lists:foldl(fun({N, S}, G) ->
                        branch(N, define(S, G#g{h = G1#g.h}))
                end, G4, lists:reverse(Stubs)).

needs_moves({func, _, _, _, _}, _G) -> true;
needs_moves({loop, Base, NP, _, _}, #g{h = H}) ->
    NP > 0 andalso Base =/= H - NP;
needs_moves({block, Base, _, NR, _}, #g{h = H}) ->
    NR > 0 andalso Base =/= H - NR.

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
