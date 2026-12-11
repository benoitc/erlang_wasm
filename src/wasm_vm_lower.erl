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
the locals first, then one slot per operand on the stack, two for a v128.
Each instruction names the registers it reads and writes.

An operand is not always copied to its slot. A `local.get` leaves the
operand reading the local where it is, and a constant stays a constant, so
`i32.add (local.get 0) (i32.const 1)` is one instruction that adds an
immediate to register 0. Before a local is written, every operand still
reading it gets its own copy; at every label, the start or end of a block
and an `else`, every operand is in its slot, so paths that meet agree on
where things are. A `local.set` right after the instruction that made its
value makes that instruction write the local. A comparison read only by
`br_if` or `if` becomes one instruction that compares and branches.

A block's results land in their slots, so only a branch moves values, to
the label's slots. A call passes the register where its arguments start,
and the callee's frame begins there.

## What the engine runs

The numeric instructions of WebAssembly 2.0 on i32, i64, f32 and f64, the
integer SIMD subset in `c_src/wasm_vm.h` (`VM_SIMD`), locals,
globals, every branch (`br_table` included), direct, indirect and tail calls,
loads and stores on memory 0, `memory.size`, `memory.grow`, `memory.fill` and
`memory.copy`, `select`, and blocks with any number of parameters and
results. A v128 never crosses a call. A function that uses anything
else, holds a value of another type, or has a v128 in its signature is
*external*: the engine hands a call to it back to Erlang, which runs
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
-define(ABI, 3).
%% The most words between checkpoints on any path, as `c_src/wasm_vm.h'
%% (VM_POLL_WORDS) has it.
-define(POLL_WORDS, 4096).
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
    views :: #{non_neg_integer() => non_neg_integer()},
    forms :: #{term() => term()}
}).

%% One operand on the stack: the register its slot starts at, how many
%% registers it takes (two for a v128), and where its value is now. `stk' is
%% in the slot itself; `{local, R}' is still in the local at register R, not
%% copied; `{imm, Bits}' is a constant not yet written anywhere.
-record(e, {
    r :: non_neg_integer(),
    w = 1 :: 1 | 2,
    at = stk :: stk | {local, non_neg_integer()} | {imm, non_neg_integer()}
}).

%% The generator's state for one function.
-record(g, {
    out = [] :: [term()],        % tokens, newest first
    pos = 0 :: non_neg_integer(),% words written
    stack = [] :: [#e{}] | unreachable, % the operand stack, top first
    maxr = 0 :: non_neg_integer(),% registers the frame needs so far
    nlr :: non_neg_integer(),    % registers the locals take
    locals :: tuple(),           % local index -> {Register, Width}
    ctrl = [] :: [tuple()],      % innermost first
    labels = 0 :: non_neg_integer(),
    %% The last instruction written, when it wrote one value and its
    %% destination is its first operand: `{Words, Destination}'.
    last = none :: none | {pos_integer(), non_neg_integer()},
    %% The most words a path may have run here since its last checkpoint,
    %% and the same for each label a forward branch has named.
    since = 0 :: non_neg_integer(),
    reach = #{} :: #{non_neg_integer() => non_neg_integer()},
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
               views = Views, forms = forms()},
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
        {return_call_indirect, "RYIVB"}, {return, ""}]
    ++ [{op(T, op(O, i)), "RRI"} || T <- [i32, i64], O <- imm_ops()]
    ++ [{N, K} || T <- [i32, i64],
                  {Sfx, K} <- [{"", "RRT"}, {"_i", "RIT"}, {"_back", "RRTW"},
                               {"_i_back", "RITW"}],
                  C <- cmps(),
                  N <- [list_to_atom("br_" ++ atom_to_list(op(T, C))
                                     ++ Sfx)]]
    ++ [{br_unless_back, "RTW"}]
    ++ simd()
    ++ [{poll, ""}].

%% The integer operations that also take an immediate, and the comparisons
%% that also branch.
imm_ops() ->
    [add, sub, mul, 'and', 'or', 'xor', shl, shr_s, shr_u, rotl, rotr
     | cmps()].

cmps() -> [eq, ne, lt_s, lt_u, gt_s, gt_u, le_s, le_u, ge_s, ge_u].

%% The SIMD subset: what `qjs.wasm' uses, every operation on integers.
simd() ->
    [{v128_const, "QIIII"}, {v128_load, "QRI"}, {v128_store, "RQI"},
     {v128_load8x8_u, "QRI"}, {v128_load16x4_u, "QRI"},
     {v128_load32_splat, "QRI"}, {i32x4_splat, "QR"}, {i64x2_splat, "QR"},
     {i16x8_extract_lane_u, "RQI"}, {i32x4_extract_lane, "RQI"},
     {i64x2_extract_lane, "RQI"}, {i32x4_replace_lane, "QQRI"}]
    ++ [{N, "QQQ"} || N <- simd_bins()]
    ++ [{N, "QQR"} || N <- simd_shifts()]
    ++ [{i64x2_add, "QQQ"}, {i64x2_sub, "QQQ"}, {i64x2_mul, "QQQ"},
        {i64x2_shl, "QQR"}, {i64x2_shr_u, "QQR"}]
    ++ [{v128_and, "QQQ"}, {v128_or, "QQQ"}, {i8x16_shuffle, "QQQIIII"}].

simd_bins() ->
    [i32x4_add, i32x4_sub, i32x4_mul, i32x4_eq, i32x4_ne, i32x4_lt_s,
     i32x4_lt_u, i32x4_gt_s, i32x4_ge_s, i32x4_ge_u].

simd_shifts() -> [i32x4_shl, i32x4_shr_s, i32x4_shr_u].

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

%% What a memory instruction is looked up in: the SIMD ones too, each
%% written with a register pair.
mem_loads() ->
    loads() ++ [{v128_load, v128, 16}, {v128_load8x8_u, v128, 8},
                {v128_load16x4_u, v128, 8}, {v128_load32_splat, v128, 4}].

mem_stores() -> stores() ++ [{v128_store, 16}].

%% A float load or store moves the same bits as the integer one of its width.
access(f32_load) -> i32_load;
access(f64_load) -> i64_load;
access(f32_store) -> i32_store;
access(f64_store) -> i64_store;
access(Op) -> Op.

op(T, O) -> list_to_atom(atom_to_list(T) ++ "_" ++ atom_to_list(O)).


%%% ----------------------------------------------------------- functions ---

%% A host function, a function with a value other than a number in its
%% signature, or one with a local of a type the engine does not have, is
%% external. Anything the generator does not handle throws
%% `{unsupported, _}' and makes the function external too: a refusal is a
%% value, never a crash.
function(#hostfn{nparams = NP, nresults = NR}, _Env) ->
    {external, NP, NR, host};
function(#fn{nparams = NP, nresults = NR, raw = Raw, type = Type} = F, Env) ->
    #functype{params = Ps, results = Rs} = functype(Type),
    Ls = local_types(F),
    case lists:all(fun num/1, Ps ++ Rs)
        andalso lists:all(fun(T) -> num(T) orelse T =:= v128 end, Ls) of
        false ->
            {external, NP, NR, value_type};
        true ->
            {Locals, NLR} = local_regs(Ps ++ Ls),
            G0 = #g{nlr = NLR, maxr = NLR, locals = Locals, env = Env,
                    ctrl = [{func, [], 0, [], ones(NR), none}]},
            try body(wasm_validate_code:strip(Raw), G0) of
                G1 ->
                    G2 = finish(G1),
                    %% At least the results: a body that never returns
                    %% still declares where they would go.
                    Frame = max(G2#g.maxr, NR),
                    case Frame > ?MAX_FRAME of
                        true -> {external, NP, NR, frame_too_large};
                        false ->
                            {native, NP, NR, NLR, Frame, resolve(G2)}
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

%% Each local's first register and width, and how many registers they take.
local_regs(Ts) ->
    {Rs, N} = lists:mapfoldl(fun(T, R) -> W = width(T), {{R, W}, R + W} end,
                             0, Ts),
    {list_to_tuple(Rs), N}.

num(i32) -> true;
num(i64) -> true;
num(f32) -> true;
num(f64) -> true;
num(_) -> false.

nums(Ts) -> lists:all(fun num/1, Ts) orelse throw({unsupported, value_type}).

width(v128) -> 2;
width(T) -> nums([T]), 1.

ones(N) -> lists:duplicate(N, 1).

%% The end of the body: the results to the first registers, then return.
finish(#g{ctrl = [{func, _, _, _, _, _}]} = G) ->
    case unreachable(G) of
        true -> emit(unreachable, [], G);
        false -> ret(G)
    end.

%%% ----------------------------------------------------------- the stream ---

%% Before an instruction that would take a path past ?POLL_WORDS words since
%% its last checkpoint, a POLL, which is one: the engine then reads its clock
%% however long the straight-line code, and the loader checks it does.
emit(Name, Operands, #g{since = S} = G0) ->
    N = 1 + length(Operands),
    G = case Name =/= poll andalso S + N + 1 > ?POLL_WORDS of
            true -> emit(poll, [], G0);
            false -> G0
        end,
    #g{out = Out, pos = Pos, env = #env{ops = Ops}, since = Since,
       reach = Reach} = G,
    After = Since + N,
    Reach1 = lists:foldl(fun({ref, L}, R) ->
                                 maps:update_with(L, fun(V) -> max(V, After)
                                                     end, After, R);
                            (_, R) ->
                                 R
                         end, Reach, Operands),
    G#g{out = lists:reverse([map_get(Name, Ops) | Operands], Out),
        pos = Pos + N, last = none, reach = Reach1,
        since = case resets(Name) of
                    true -> 0;
                    false -> After
                end}.

%% A checkpoint, after which a path starts afresh, or an instruction nothing
%% falls through, after which only a branch reaches the next one.
resets(Name) ->
    lists:member(Name, [poll, call, call_indirect, return, return_call,
                        return_call_indirect, br, br_back, br_table,
                        unreachable]).

%% An instruction whose first operand is where its one value goes: a
%% `local.set' right after it may write the local there instead.
emit_def(Name, [Dst | _] = Operands, G) ->
    (emit(Name, Operands, G))#g{last = {length(Operands) + 1, Dst}}.

%% The last instruction's destination, changed. It is the operand just after
%% the opcode, the instruction's length less two words from the newest.
retarget(Dst, #g{out = Out, last = {Len, _}} = G) ->
    {Newer, [_Old | Older]} = lists:split(Len - 2, Out),
    G#g{out = Newer ++ [Dst | Older], last = none}.

label(#g{labels = L} = G) -> {L, G#g{labels = L + 1}}.

%% A label is where paths meet, so what the last instruction wrote can no
%% longer be moved.
define(L, #g{out = Out, pos = Pos, since = S, reach = R} = G) ->
    G#g{out = [{def, L, Pos} | Out], last = none,
        since = max(S, maps:get(L, R, 0))}.

%% Labels take no words: a second pass puts each definition's position where
%% it was referred to.
resolve(#g{out = Out}) ->
    Toks = lists:reverse(Out),
    Defs = maps:from_list([{L, P} || {def, L, P} <- Toks]),
    words([case T of
               {ref, L} -> map_get(L, Defs);
               W -> W
           end || T <- Toks, not is_tuple(T) orelse element(1, T) =:= ref]).

unreachable(#g{stack = S}) -> S =:= unreachable.

%%% ------------------------------------------------------------ operands ---

%% The register the next value pushed starts at.
next_reg(#g{stack = [], nlr = N}) -> N;
next_reg(#g{stack = [#e{r = R, w = W} | _]}) -> R + W.

push(W, At, #g{stack = S, maxr = M} = G) ->
    R = next_reg(G),
    G#g{stack = [#e{r = R, w = W, at = At} | S], maxr = max(M, R + W)}.

%% A value just written to its own slot.
push_stk(W, G) -> push(W, stk, G).

pop(#g{stack = [E | S]} = G) -> {E, G#g{stack = S}}.

%% The top N, the deepest first.
pops(N, #g{stack = S} = G) ->
    {Top, Rest} = lists:split(N, S),
    {lists:reverse(Top), G#g{stack = Rest}}.

%% A register holding the operand's value. A constant is written to the
%% operand's own slot first; a local is read where it is.
src(#e{at = stk, r = R}, G) -> {R, G};
src(#e{at = {local, L}}, G) -> {L, G};
src(#e{at = {imm, V}, r = R}, G) -> {R, const(R, V, G)}.

const(R, V, G) when V =< 16#FFFFFFFF -> emit_def(const32, [R, V], G);
const(R, V, G) -> emit_def(const64, [R, V band 16#FFFFFFFF, V bsr 32], G).

%% Write the operand's value to registers Dst and up, unless it is there.
put(#e{at = stk, r = R}, R, G) -> G;
put(#e{at = {local, L}}, L, G) -> G;
put(#e{at = {imm, V}}, Dst, G) -> const(Dst, V, G);
put(#e{w = W} = E, Dst, G) ->
    {Src, G1} = src(E, G),
    lists:foldl(fun(I, Acc) -> emit_def(mov, [Dst + I, Src + I], Acc) end,
                G1, lists:seq(0, W - 1)).

%% Every operand on the stack, or the top N, written to its own slot.
flush(#g{stack = S} = G) -> flush(length(S), G).

flush(N, #g{stack = S} = G0) ->
    {Top, Rest} = lists:split(N, S),
    {Top1, G1} = lists:mapfoldr(fun(#e{at = stk} = E, G) -> {E, G};
                                   (#e{r = R} = E, G) ->
                                        {E#e{at = stk}, put(E, R, G)}
                                end, G0, Top),
    G1#g{stack = Top1 ++ Rest}.

%% Before local L is written, every operand still reading it gets its copy.
flush_local(L, #g{stack = S} = G0) ->
    {S1, G1} = lists:mapfoldr(fun(#e{at = {local, L1}, r = R} = E, G)
                                    when L1 =:= L ->
                                      {E#e{at = stk}, put(E, R, G)};
                                 (E, G) -> {E, G}
                              end, G0, S),
    G1#g{stack = S1}.

reads_local(L, #g{stack = S}) ->
    lists:any(fun(#e{at = At}) -> At =:= {local, L} end, S).

%% The last instruction wrote the top operand, and nothing else reads local
%% L: that instruction may write L instead.
retargetable(#e{at = stk, r = R}, L, #g{last = {_, R}} = G) ->
    not reads_local(L, G);
retargetable(_E, _L, _G) ->
    false.

local(I, #g{locals = Ls}) when I < tuple_size(Ls) -> element(I + 1, Ls).

%%% --------------------------------------------------------------- bodies ---

%% After an instruction that never falls through, the rest of a body is
%% unreachable and is not written.
body([], G) -> G;
body(Is, G) ->
    {I, Rest} = fuse(Is, G#g.env#env.forms),
    G1 = instr(I, G),
    case unreachable(G1) of
        true -> G1;
        false -> body(Rest, G1)
    end.

%% A comparison read only by the branch after it becomes one instruction
%% that compares and branches, so its value is never written.
fuse([Op, {br_if, N} | Rest], Forms) when is_atom(Op) ->
    case maps:get({test, Op}, Forms, none) of
        none -> {Op, [{br_if, N} | Rest]};
        T -> {{test_br_if, T, N}, Rest}
    end;
fuse([Op, i32_eqz, {br_if, N} | Rest], Forms) when is_atom(Op) ->
    case maps:get({test, Op}, Forms, none) of
        {cmp, Ty, C} -> {{test_br_if, {cmp, Ty, negate(C)}, N}, Rest};
        _ -> {Op, [i32_eqz, {br_if, N} | Rest]}
    end;
fuse([Op, {if_, BT, Then, Else} | Rest], Forms) when is_atom(Op) ->
    case maps:get({test, Op}, Forms, none) of
        none -> {Op, [{if_, BT, Then, Else} | Rest]};
        T -> {{test_if, T, BT, Then, Else}, Rest}
    end;
fuse([I | Rest], _Forms) -> {I, Rest}.

negate(eq) -> ne;
negate(ne) -> eq;
negate(lt_s) -> ge_s;
negate(ge_s) -> lt_s;
negate(lt_u) -> ge_u;
negate(ge_u) -> lt_u;
negate(gt_s) -> le_s;
negate(le_s) -> gt_s;
negate(gt_u) -> le_u;
negate(le_u) -> gt_u.

%% The comparison with its operands swapped.
mirror(lt_s) -> gt_s;
mirror(gt_s) -> lt_s;
mirror(lt_u) -> gt_u;
mirror(gt_u) -> lt_u;
mirror(le_s) -> ge_s;
mirror(ge_s) -> le_s;
mirror(le_u) -> ge_u;
mirror(ge_u) -> le_u;
mirror(C) -> C.

%% The block's parameters and results, as widths.
block_widths(empty, _G) -> {[], []};
block_widths({valtype, T}, _G) -> {[], [width(T)]};
block_widths({typeidx, I}, G) ->
    #functype{params = P, results = R} = type_at(I, G),
    {[width(T) || T <- P], [width(T) || T <- R]}.

type_at(I, #g{env = #env{types = Ts}}) -> functype(element(I + 1, Ts)).

%% A block, loop or if starts with everything written to its slot, so where
%% paths meet the operands are always where their slots say.
open(Kind, BT, G0) ->
    {PWs, RWs} = block_widths(BT, G0),
    G1 = flush(G0),
    {_, Below} = lists:split(length(PWs), G1#g.stack),
    Base = next_reg(G1#g{stack = Below}),
    {L, G2} = label(G1),
    {{Kind, Below, Base, PWs, RWs, L}, G2}.

%% The end of a block: its results are in their slots, where a branch to its
%% label leaves them too.
close({_Kind, Below, _Base, _PWs, RWs, _L}, G0) ->
    G1 = case unreachable(G0) of
             true -> G0;
             false -> flush(G0)
         end,
    lists:foldl(fun(W, G) -> push_stk(W, G) end, G1#g{stack = Below}, RWs).

instr(nop, G) -> G;
instr(unreachable, G) ->
    (emit(unreachable, [], G))#g{stack = unreachable};
instr({block, BT, Body}, #g{ctrl = C} = G0) ->
    {{block, _, _, _, _, L} = Frame, G1} = open(block, BT, G0),
    G2 = body(Body, G1#g{ctrl = [Frame | C]}),
    G3 = close(Frame, G2#g{ctrl = C}),
    define(L, G3);
instr({loop, BT, Body}, #g{ctrl = C} = G0) ->
    {{loop, Below, Base, PWs, RWs, L}, G1} = open(loop, BT, G0),
    G2 = define(L, G1),
    Frame = {loop, Below, Base, PWs, RWs, {L, G2#g.pos}},
    G3 = body(Body, G2#g{ctrl = [Frame | C]}),
    close(Frame, G3#g{ctrl = C});
instr({if_, BT, Then, Else}, G0) ->
    {C, G1} = pop(G0),
    {R, G2} = src(C, G1),
    if_({nez, R}, BT, Then, Else, G2);
instr({test_if, T, BT, Then, Else}, G0) ->
    {Cond, G1} = test_cond(T, G0),
    if_(Cond, BT, Then, Else, G1);
instr({br, N}, G) ->
    (branch(N, G))#g{stack = unreachable};
instr({br_if, N}, G0) ->
    {C, G1} = pop(G0),
    {R, G2} = src(C, G1),
    br_if({nez, R}, N, G2);
instr({test_br_if, T, N}, G0) ->
    {Cond, G1} = test_cond(T, G0),
    br_if(Cond, N, G1);
instr({br_table, Labels, Default}, G) ->
    (br_table(Labels, Default, G))#g{stack = unreachable};
instr(return, G) ->
    (ret(G))#g{stack = unreachable};
instr({call, F}, G) ->
    {NP, NR} = callee(F, G),
    {Base, G1} = args(NP, G),
    results(NR, emit(call, [F, Base], G1));
instr({return_call, F}, G) ->
    {NP, _NR} = callee(F, G),
    {Base, G1} = args(NP, G),
    (emit(return_call, [F, Base], G1))#g{stack = unreachable};
instr({call_indirect, TI, TabI}, G) ->
    indirect(call_indirect, TI, TabI, G);
instr({return_call_indirect, TI, TabI}, G) ->
    (indirect(return_call_indirect, TI, TabI, G))#g{stack = unreachable};
instr(drop, G) ->
    element(2, pop(G));
instr({select, _}, G0) ->
    {[A, B, C], G1} = pops(3, G0),
    {RC, G2} = src(C, G1),
    {RA, G3} = src(A, G2),
    {RB, G4} = src(B, G3),
    #e{r = Dst, w = W} = A,
    G5 = case W of
             1 -> emit_def(select, [Dst, RC, RA, RB], G4);
             2 -> emit(select, [Dst + 1, RC, RA + 1, RB + 1],
                       emit(select, [Dst, RC, RA, RB], G4))
         end,
    push_stk(W, G5);
instr({local_get, I}, G) ->
    {L, W} = local(I, G),
    push(W, {local, L}, G);
instr({local_set, I}, G0) ->
    {L, _W} = local(I, G0),
    {E, G1} = pop(G0),
    set_local(E, L, G1);
instr({local_tee, I}, G0) ->
    {L, _W} = local(I, G0),
    {E, G1} = pop(G0),
    case E#e.at =:= {local, L} of
        true ->
            G0;
        false ->
            Retarget = retargetable(E, L, G1),
            G2 = set_local(E, L, G1),
            At = case Retarget of
                     true -> {local, L};
                     false -> E#e.at
                 end,
            G2#g{stack = [E#e{at = At} | G2#g.stack]}
    end;
instr({global_get, I}, G) ->
    global_num(I, G),
    R = next_reg(G),
    push_stk(1, emit_def(global_get, [R, I], G));
instr({global_set, I}, G0) ->
    global_num(I, G0),
    {E, G1} = pop(G0),
    {R, G2} = src(E, G1),
    emit(global_set, [I, R], G2);
instr({i32_const, V}, G) ->
    push(1, {imm, V band 16#FFFFFFFF}, G);
instr({i64_const, V}, G) ->
    push(1, {imm, V band 16#FFFFFFFFFFFFFFFF}, G);
instr({f32_const, V}, G) ->
    push(1, {imm, wasm_num:f32_to_bits(V)}, G);
instr({f64_const, V}, G) ->
    push(1, {imm, wasm_num:f64_to_bits(V)}, G);
instr({v128_const, <<A:32/little, B:32/little, C:32/little, D:32/little>>},
      G) ->
    R = next_reg(G),
    push_stk(2, emit_def(v128_const, [R, A, B, C, D], G));
instr({memory_size, 0}, G) ->
    R = next_reg(G),
    push_stk(1, emit_def(memory_size, [R], G));
instr({memory_grow, 0}, G0) ->
    G1 = flush(1, G0),
    {#e{r = R}, G2} = pop(G1),
    push_stk(1, emit(memory_grow, [R, R], G2));
instr({memory_fill, 0}, G) ->
    bulk(memory_fill, G);
instr({memory_copy, 0, 0}, G) ->
    bulk(memory_copy, G);
instr({Op, Lane}, G) when Op =:= i16x8_extract_lane_u;
                          Op =:= i32x4_extract_lane;
                          Op =:= i64x2_extract_lane;
                          Op =:= i32x4_replace_lane ->
    lane(Op, Lane, G);
instr({i8x16_shuffle, Lanes}, G0) ->
    {[A, B], G1} = pops(2, G0),
    {RA, G2} = src(A, G1),
    {RB, G3} = src(B, G2),
    Ws = [W || <<W:32/little>> <= Lanes],
    push_stk(2, emit_def(i8x16_shuffle, [A#e.r, RA, RB | Ws], G3));
instr({Op0, {_Align, Offset, Mem}} = I, G0) when is_atom(Op0) ->
    (Mem =:= 0 andalso Offset =< 16#FFFFFFFF)
        orelse throw({unsupported, memory}),
    Op = access(Op0),
    case {lists:keyfind(Op, 1, mem_loads()),
          lists:keyfind(Op, 1, mem_stores())} of
        {{Op, Ty, _}, false} ->
            {A, G1} = pop(G0),
            {RA, G2} = src(A, G1),
            push_stk(width(Ty), emit_def(Op, [A#e.r, RA, Offset], G2));
        {false, {Op, _}} ->
            {[A, V], G1} = pops(2, G0),
            {RA, G2} = src(A, G1),
            {RV, G3} = src(V, G2),
            emit(Op, [RA, RV, Offset], G3);
        _ ->
            throw({unsupported, element(1, I)})
    end;
instr(Op, G) when is_atom(Op) ->
    case maps:get(Op, G#g.env#env.arith, unknown) of
        bin -> binary(Op, 1, G);
        un -> unary(Op, 1, G);
        vbin -> binary(Op, 2, G);
        vun -> unary(Op, 2, G);
        none -> G;
        unknown -> throw({unsupported, Op})
    end;
instr(I, _G) when is_tuple(I) ->
    throw({unsupported, element(1, I)}).

%% Into local L: an operand already there needs nothing; one the last
%% instruction just wrote is written to L by that instruction instead;
%% anything else is copied, after every operand still reading L gets its own
%% copy.
set_local(#e{at = {local, L}}, L, G) ->
    G;
set_local(E, L, G) ->
    case retargetable(E, L, G) of
        true -> retarget(L, G);
        false -> put(E, L, flush_local(L, G))
    end.

%% A two-operand instruction. An integer one whose second operand is a
%% constant takes it as an immediate, and so does one whose first is, when
%% the operands can be swapped.
binary(Op, W, G0) ->
    {[A, B], G1} = pops(2, G0),
    #e{r = Dst} = A,
    G2 = case {imm(Op, B, G1), swapped(Op, A, B, G1)} of
             {{ok, OpI, Word}, _} ->
                 {RA, Ga} = src(A, G1),
                 emit_def(OpI, [Dst, RA, Word], Ga);
             {error, {ok, OpI, Word}} ->
                 {RB, Gb} = src(B, G1),
                 emit_def(OpI, [Dst, RB, Word], Gb);
             _ ->
                 {RA, Ga} = src(A, G1),
                 {RB, Gb} = src(B, Ga),
                 emit_def(Op, [Dst, RA, RB], Gb)
         end,
    push_stk(W, G2).

%% `{ok, Op_i, Word}' when the operand is a constant the immediate form of
%% Op can hold: any i32, and an i64 that is a sign-extended i32.
imm(Op, #e{at = {imm, V}}, #g{env = #env{forms = Forms}}) ->
    case maps:get({imm, Op}, Forms, none) of
        none -> error;
        OpI ->
            case fits(Op, V) of
                true -> {ok, OpI, V band 16#FFFFFFFF};
                false -> error
            end
    end;
imm(_Op, _E, _G) ->
    error.

%% The same, with the constant first, for an operation whose operands can
%% be swapped.
swapped(Op, #e{at = {imm, _}} = A, #e{at = BAt},
        #g{env = #env{forms = Forms}} = G) when not is_tuple(BAt);
                                                 element(1, BAt) =/= imm ->
    case maps:get({swap, Op}, Forms, none) of
        none -> error;
        Op1 -> imm(Op1, A, G)
    end;
swapped(_Op, _A, _B, _G) ->
    error.

fits(Op, V) ->
    case atom_to_list(Op) of
        "i64" ++ _ -> V < 16#80000000 orelse V >= 16#FFFFFFFF80000000;
        _ -> V =< 16#FFFFFFFF
    end.

unary(Op, W, G0) ->
    {A, G1} = pop(G0),
    {RA, G2} = src(A, G1),
    push_stk(W, emit_def(Op, [A#e.r, RA], G2)).

%% A lane instruction: an extract answers a number, a replace a vector.
lane(Op, Lane, G0) when Op =:= i32x4_replace_lane ->
    {[V, X], G1} = pops(2, G0),
    {RV, G2} = src(V, G1),
    {RX, G3} = src(X, G2),
    push_stk(2, emit_def(Op, [V#e.r, RV, RX, Lane], G3));
lane(Op, Lane, G0) ->
    {V, G1} = pop(G0),
    {RV, G2} = src(V, G1),
    push_stk(1, emit_def(Op, [V#e.r, RV, Lane], G2)).

bulk(Op, G0) ->
    {[A, B, C], G1} = pops(3, G0),
    {RA, G2} = src(A, G1),
    {RB, G3} = src(B, G2),
    {RC, G4} = src(C, G3),
    emit(Op, [RA, RB, RC], G4).

%% A comparison's operands, popped, as a condition a branch can test.
test_cond({eqz, i32}, G0) ->
    {A, G1} = pop(G0),
    {R, G2} = src(A, G1),
    {{eqz, R}, G2};
test_cond({eqz, i64}, G0) ->
    {A, G1} = pop(G0),
    {R, G2} = src(A, G1),
    {{cmp_i, i64, eq, R, 0}, G2};
test_cond({cmp, Ty, C}, #g{env = #env{forms = Forms}} = G0) ->
    {[A, B], G1} = pops(2, G0),
    Op = map_get({op, Ty, C}, Forms),
    case {imm(Op, B, G1), A#e.at, B#e.at} of
        {{ok, _, Word}, _, _} ->
            {RA, G2} = src(A, G1),
            {{cmp_i, Ty, C, RA, Word}, G2};
        {error, {imm, V}, BAt} when BAt =:= stk;
                                    element(1, BAt) =:= local ->
            case fits(Op, V) of
                true ->
                    {RB, G2} = src(B, G1),
                    {{cmp_i, Ty, mirror(C), RB, V band 16#FFFFFFFF}, G2};
                false ->
                    test_regs(Ty, C, A, B, G1)
            end;
        _ ->
            test_regs(Ty, C, A, B, G1)
    end.

test_regs(Ty, C, A, B, G0) ->
    {RA, G1} = src(A, G0),
    {RB, G2} = src(B, G1),
    {{cmp, Ty, C, RA, RB}, G2}.

not_cond({nez, R}) -> {eqz, R};
not_cond({eqz, R}) -> {nez, R};
not_cond({cmp, Ty, C, A, B}) -> {cmp, Ty, negate(C), A, B};
not_cond({cmp_i, Ty, C, A, I}) -> {cmp_i, Ty, negate(C), A, I}.

%% A branch on a condition, forward to a label or back to a loop's start.
test_branch({nez, R}, {fwd, T}, G) -> emit(br_if, [R, T], G);
test_branch({nez, R}, {back, T, W}, G) -> emit(br_if_back, [R, T, W], G);
test_branch({eqz, R}, {fwd, T}, G) -> emit(br_unless, [R, T], G);
test_branch({eqz, R}, {back, T, W}, G) ->
    emit(br_unless_back, [R, T, W], G);
test_branch({Kind, Ty, C, A, B}, To, #g{env = #env{forms = Forms}} = G) ->
    case To of
        {fwd, T} ->
            emit(map_get({br, Kind, Ty, C, fwd}, Forms), [A, B, T], G);
        {back, T, W} ->
            emit(map_get({br, Kind, Ty, C, back}, Forms), [A, B, T, W], G)
    end.

if_(Cond, BT, Then, Else, #g{ctrl = C} = G0) ->
    {{block, _Below, _Base, _PWs, _RWs, LEnd} = Frame, G1} =
        open(block, BT, G0),
    Entry = G1#g.stack,
    {LElse, G2} = case Else of
                      [] -> {LEnd, G1};
                      _ -> label(G1)
                  end,
    G3 = test_branch(not_cond(Cond), {fwd, {ref, LElse}}, G2),
    G4 = body(Then, G3#g{ctrl = [Frame | C]}),
    G6 = case Else of
             [] ->
                 G4;
             _ ->
                 G5 = case unreachable(G4) of
                          true -> G4;
                          false -> emit(br, [{ref, LEnd}], flush(G4))
                      end,
                 body(Else, define(LElse, G5#g{stack = Entry}))
         end,
    define(LEnd, close(Frame, G6#g{ctrl = C})).

callee(F, #g{env = #env{funcs = Funcs}}) ->
    #functype{params = P, results = R} =
        case element(F + 1, Funcs) of
            #fn{type = T} -> functype(T);
            #hostfn{type = T} -> functype(T)
        end,
    nums(P ++ R),
    {length(P), length(R)}.

%% A call's arguments, in their slots, where the callee's frame starts.
args(NP, G0) ->
    G1 = flush(NP, G0),
    {_, Below} = lists:split(NP, G1#g.stack),
    Base = next_reg(G1#g{stack = Below}),
    {Base, G1#g{stack = Below}}.

results(NR, G) ->
    lists:foldl(fun(_, Acc) -> push_stk(1, Acc) end, G, lists:seq(1, NR)).

%% An indirect call: the index on top, the arguments under it. The engine
%% settles it from the table's view when there is one.
indirect(Op, TI, TabI, #g{env = #env{views = Views}} = G0) ->
    i32_table(TabI, G0),
    #functype{params = P, results = R} = type_at(TI, G0),
    nums(P ++ R),
    {Ix, G1} = pop(G0),
    {RI, G2} = src(Ix, G1),
    {Base, G3} = args(length(P), G2),
    View = maps:get(TabI, Views, ?NO_VIEW),
    results(length(R), emit(Op, [RI, TI, TabI, View, Base], G3)).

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

target(N, #g{ctrl = C}) -> lists:nth(N + 1, C).

%% What a branch to the label carries: a loop's parameters, a block's or the
%% function's results.
carried({loop, _, _, PWs, _, _}) -> PWs;
carried({_, _, _, _, RWs, _}) -> RWs.

%% A branch moves the values its label takes from the top of the stack to the
%% label's slots, in ascending order: those slots are never above the
%% values', so each register is read before anything writes it.
moves(Frame, G0) ->
    Base = element(3, Frame),
    {Es, _} = pops(length(carried(Frame)), G0),
    {G1, _} = lists:foldl(fun(#e{w = W} = E, {G, Dst}) ->
                                  {put(E, Dst, G), Dst + W}
                          end, {G0, Base}, Es),
    G1.

%% Whether the values are not already where the label takes them.
needs_moves({func, _, _, _, _, _}, _G) ->
    true;
needs_moves(Frame, #g{stack = S}) ->
    case length(carried(Frame)) of
        0 -> false;
        K ->
            [#e{r = R} | _] = Top = lists:reverse(lists:sublist(S, K)),
            R =/= element(3, Frame)
                orelse lists:any(fun(#e{at = At}) -> At =/= stk end, Top)
    end.

%% Unconditional: the moves, then the jump. A branch to the function's own
%% label is a return; one to a loop goes back to its start and is charged.
branch(N, G) ->
    case target(N, G) of
        {func, _, _, _, _, _} ->
            ret(G);
        {loop, _, _, _, _, {L, Start}} = F ->
            G1 = moves(F, G),
            emit(br_back, [{ref, L}, max(1, G1#g.pos - Start)], G1);
        {block, _, _, _, _, L} = F ->
            emit(br, [{ref, L}], moves(F, G))
    end.

%% Conditional. The values the label takes are written to their slots
%% first, on both paths. When they are then where the label wants them, one
%% instruction; otherwise skip the moves and the jump unless the condition
%% holds.
br_if(Cond, N, G0) ->
    Frame = target(N, G0),
    G = case Frame of
            {func, _, _, _, _, _} -> G0;
            _ -> flush(length(carried(Frame)), G0)
        end,
    case {needs_moves(Frame, G), Frame} of
        {false, {loop, _, _, _, _, {L, Start}}} ->
            test_branch(Cond, {back, {ref, L}, max(1, G#g.pos - Start)}, G);
        {false, {block, _, _, _, _, L}} ->
            test_branch(Cond, {fwd, {ref, L}}, G);
        {true, _} ->
            {Skip, G1} = label(G),
            G2 = test_branch(not_cond(Cond), {fwd, {ref, Skip}}, G1),
            G3 = branch(N, G2),
            define(Skip, G3#g{stack = G2#g.stack})
    end.

%% A table of labels. A block ahead with nothing to move is reached straight
%% from the table; any other label, a loop or a return included, through a
%% stub after it that does what `br' would. Every target of the table is then
%% ahead of it, and only a stub's own back-edge goes back.
br_table(Labels, Default, G0) ->
    %% A table longer than the run allowed between checkpoints cannot be one
    %% instruction; it is left to Erlang.
    length(Labels) + 4 < ?POLL_WORDS orelse throw({unsupported, br_table}),
    {Ix, G1} = pop(G0),
    {RI, G2} = src(Ix, G1),
    G3 = case target(Default, G2) of
             {func, _, _, _, _, _} -> G2;
             F -> flush(length(carried(F)), G2)
         end,
    All = Labels ++ [Default],
    {Refs, Stubs, G4} =
        lists:foldl(
          fun(N, {Rs, Ss, G}) when is_map_key(N, Rs) -> {Rs, Ss, G};
             (N, {Rs, Ss, G}) ->
                  case {target(N, G), needs_moves(target(N, G), G)} of
                      {{block, _, _, _, _, L}, false} -> {Rs#{N => L}, Ss, G};
                      _ ->
                          {S, G5} = label(G),
                          {Rs#{N => S}, [{N, S} | Ss], G5}
                  end
          end, {#{}, [], G3}, All),
    G6 = emit(br_table, [RI, length(Labels)
                         | [{ref, map_get(N, Refs)} || N <- All]], G4),
    lists:foldl(fun({N, S}, G) ->
                        branch(N, define(S, G#g{stack = G3#g.stack}))
                end, G6, lists:reverse(Stubs)).

%% The function's results to its first registers, then return. One result
%% is written from wherever it is; several are first written to their slots,
%% since a result's register may be a local another result still reads.
ret(#g{ctrl = C} = G0) ->
    {func, _, _, _, RWs, _} = lists:last(C),
    NR = length(RWs),
    G1 = case NR of
             0 -> G0;
             1 -> put(hd(G0#g.stack), 0, G0);
             _ ->
                 Gf = flush(NR, G0),
                 {Es, _} = pops(NR, Gf),
                 element(1, lists:foldl(fun(E, {G, I}) ->
                                                {put(E, I, G), I + 1}
                                        end, {Gf, 0}, Es))
         end,
    emit(return, [], G1).

%% How each plain instruction is written, by its name: one operand or two,
%% and whether it answers a v128.
arith_table() ->
    maps:from_list(
      [{N, un} || N <- unops() ++ convs()]
      ++ [{op(T, O), un} || T <- [f32, f64], O <- funops()]
      ++ [{op(T, O), bin} || T <- [i32, i64], O <- binops()]
      ++ [{op(T, O), bin} || T <- [f32, f64], O <- fbinops()]
      ++ [{N, none} || N <- reinterprets()]
      ++ [{N, vbin} || N <- simd_bins() ++ simd_shifts()]
      ++ [{N, vbin} || N <- [i64x2_add, i64x2_sub, i64x2_mul, i64x2_shl,
                            i64x2_shr_u, v128_and, v128_or]]
      ++ [{i32x4_splat, vun}, {i64x2_splat, vun}]).

%% The names of the forms the lowering picks between, made once from the
%% opcode table, so that lowering a module never makes an atom: an
%% operation's immediate form, the one it becomes with its operands swapped,
%% the comparison an operation tests, and each fused branch.
forms() ->
    Ty = [i32, i64],
    maps:from_list(
      [{{imm, op(T, O)}, op(T, op(O, i))} || T <- Ty, O <- imm_ops()]
      ++ [{{swap, op(T, O)}, op(T, O)} || T <- Ty,
                                          O <- [add, mul, 'and', 'or', 'xor']]
      ++ [{{swap, op(T, C)}, op(T, mirror(C))} || T <- Ty, C <- cmps()]
      ++ [{{test, op(T, C)}, {cmp, T, C}} || T <- Ty, C <- cmps()]
      ++ [{{op, T, C}, op(T, C)} || T <- Ty, C <- cmps()]
      ++ [{{test, i32_eqz}, {eqz, i32}}, {{test, i64_eqz}, {eqz, i64}}]
      ++ [{{br, K, T, C, D}, br_name(T, C, K, D)}
          || T <- Ty, C <- cmps(), K <- [cmp, cmp_i], D <- [fwd, back]]).

br_name(T, C, K, D) ->
    list_to_atom("br_" ++ atom_to_list(op(T, C))
                 ++ case K of cmp -> ""; cmp_i -> "_i" end
                 ++ case D of fwd -> ""; back -> "_back" end).
