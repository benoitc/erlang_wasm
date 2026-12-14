-module(wasm_core).
-moduledoc """
The Core Erlang back end: it generates the forms for a set of WebAssembly
functions, and compiles them.

`wasm_jit` decides *when* to compile and `wasm_code_slots` decides *which
module name* the result gets; this decides what the code says. `module/4` and
its longer arities take the functions and answer a loaded module;
`can_compile/2` and `supported/1` are the filter that says whether a function
is inside the subset at all, and `wasm_jit` asks them before building anything.

## Where things are

| you want | look at |
| --- | --- |
| whether a function can be compiled | `can_compile/2`, `supported/1` |
| the generated shape of one instruction | `binop/4`, `cmp/1`, `access/7`, `call_op/2` |
| a whole function's forms | `function/4`, `forms/5` |
| the module around them, and the compiler run | `module/4`, `run_compiler/4` |
| the atoms a name can be | `fun_name/1`, `frame_name/1`, `atoms/0` |
| which locals a continuation takes | `carries/1`, under `%%% liveness` |
| continuations made functions of the module, and the values they take | `lift/1`, `needs/3`, under `%%% lifting` |
| a continuation with one call put where the call is | `in_place/1`, `place/4`, under `%%% continuations put in place` |
| a loop's outside values handed on as one tuple | `envs/5`, under `%%% loop environments` |
| the bounds a generator refuses past | `limits/0`, and the table below |
| a load or store generated inline | `access/7`, under `%%% inline memory access` and the banners after it: `%%% translation cache`, `%%% miss functions`, `%%% answers and their order`, `%%% image regions`, `%%% words in bounds`, `%%% word splicing`, `%%% widening` |
| a group of units: the convention every unit agrees on, and each unit's peers | `analyze/1`, `group/4`, `forms/11` |
| a load or store on a memory of the `native` kind | `native_load/5`, `native_store/6`, and `second_load/2` under `%%% two loads in one call` |
| a load or store on a memory 0 that is one array for its whole life, with no cache | `fixed_access/8`, `fixed_slow_fn/1`, and the `fixed` case of `tag_bindings/4` |

The rest of this doc is about naming, which is one concern of several here but
the one that can leak the node.

## Names, and why they are bounded

Read this before you generate a name, because a Core function identifier has
to be an
atom and the atom table is node-wide and never reclaimed: a name derived from a
module's own bytes is a permanent leak with a remote attacker holding the tap.

`wasm_code_slots` solves that for *module* names by writing 256 of them out
longhand. Function and frame names cannot be written out longhand, because
QuickJS has 1666 compilable functions, so they are computed instead -- once, at
first use, from a bound that is a literal in this file. The property is the same
one and is what matters: **the set of atoms this module can ever create is
decidable by reading it**, and nothing user-controlled reaches a name.

## The bounds, and where they came from

`bench/paths/subset.erl` reports the shapes a generator is bounded by, over the
Rust plugin and over QuickJS:

| | plugin max | qjs max | qjs p99 |
| --- | ---: | ---: | ---: |
| bound on continuation arity | 20 | 71 | 37 |
| control frames per function | 118 | 1016 | 165 |
| control nesting | 18 | 257 | 30 |
| compilable functions | 150 | 1666 | |

**Arity is not the constraint it looks like.** The worst function in QuickJS
would generate a 71-argument continuation against the BEAM's limit of 255, so
`?MAX_ARITY` costs no coverage at all and exists to refuse the pathological
rather than to shape the common case. It bounds the locals a function reads or
writes, since a continuation takes some of the ones its construct writes and
`lift/1` adds the ones it reads. `subset.erl` counts every parameter, local and stack
value a continuation could take, so the table's arity row is an upper bound:
a continuation takes only what it reads and writes, and a loop's values from
outside it travel in one tuple. The decoder admits a million locals, which
`wasm_decode` expands, and that is what a bound has to survive rather than what
it has to accommodate.

**Frame names are bounded by nesting, not by count.** A function with 1016
control frames needs far fewer than 1016 names, because Core `letrec` scoping
puts a sibling frame's name out of scope: names have to be unique only along a
nesting path, which is 257 deep at worst.

**Continuations leave their function here, not in the OTP compiler.** A
`letrec` left in the Core is lifted by the compiler, which names the function
it makes after the enclosing function, the continuation's name and arity and a
counter. Each such name is an atom, and the guest's code decides all of them:
every block a guest JIT made added about sixty. `lift/1` makes each
continuation a function of the module before the compiler runs, named by a
frame name and an arity. A module holds up to `?MAX_FRAMES` continuations of
one arity, and one past that takes the next arity up and is padded with `[]`,
so no module is refused for the number of its continuations.

A module or function past a bound is not compiled. That is the same answer as
every other refusal here: interpret it.
""".

-export([fun_name/1, frame_name/1, limits/0, atoms/0]).
-export([supported/1, can_compile/2, ops/0, module/4, module/6]).
-export([module/7, module/8, module/9, module/10]).
-export([forms/5, forms/6, forms/7, forms/8, forms/9, forms/10, forms/11]).
-export([analyze/1, group/4]).

-include("wasm_exec.hrl").
-include("wasm_memory.hrl").

-define(W32, 16#FFFFFFFF).
-define(S32, 16#80000000).
-define(W64, 16#FFFFFFFFFFFFFFFF).
-define(P64, 16#10000000000000000).
%% The largest BEAM small integer: 60 bits, signed. A literal at or below this
%% is an immediate and a literal above it is a bignum, which is the whole
%% reason `wrap_sum/2` has two range tests instead of one.
-define(SMALL, 576460752303423487).
-define(P32, 16#100000000).
-define(S64, 16#8000000000000000).

%% Read these as the answer to "how many atoms can this module make", which is
%% `?MAX_FUNS + ?MAX_FRAMES` and nothing else, ever.
%% 4096, sized against CPython rather than QuickJS. QuickJS is 1666 compilable
%% functions and fitted 2048 comfortably; CPython 3.12 reaches 2,333 in one
%% `_start' and 11,447 in the whole module, and the first of those is the number
%% that matters. A hot set inside one unit is a hot set `wasm_jit:artifact/10'
%% can put in the on-disk cache, because a unit on its own is cacheable and a
%% unit of a group never is; split in two it is recompiled on every node.
-define(MAX_FUNS, 4096).
%% The most results a `call_indirect' dispatcher answers; see `dispatchers/5'.
-define(MAX_DISPATCH_RESULTS, 7).
-define(MAX_FRAMES, 512).     % qjs nests 257 deep at worst
-define(MAX_ARITY, 128).      % qjs would generate 71 at worst; the BEAM allows 255

-define(PT_NAMES, {?MODULE, names}).

-doc """
The name of the Nth function of a compiled unit, counting from zero.

Named by position in the unit rather than by WebAssembly index, so a module that
compiles a hundred of its five thousand functions uses a hundred names.
""".
-spec fun_name(non_neg_integer()) -> atom().
fun_name(N) when N < ?MAX_FUNS ->
    element(N + 1, element(1, names()));
fun_name(_) ->
    erlang:error({limit, too_many_functions}).

-doc "The name of the Nth control frame along one nesting path within a function.".
-spec frame_name(non_neg_integer()) -> atom().
frame_name(N) when N < ?MAX_FRAMES ->
    element(N + 1, element(2, names()));
frame_name(_) ->
    erlang:error({limit, too_deeply_nested}).

-doc "Every bound, so a caller can refuse before it starts rather than part way.".
-spec limits() -> #{atom() => pos_integer()}.
limits() ->
    #{max_funs => ?MAX_FUNS, max_frames => ?MAX_FRAMES, max_arity => ?MAX_ARITY}.

-doc "Every atom this module can create. The whole set, for tests to assert on.".
-spec atoms() -> [atom()].
atoms() ->
    {F, K} = names(),
    tuple_to_list(F) ++ tuple_to_list(K).

%% Tuples rather than lists, so a name is `element/2' and not a walk, and in
%% `persistent_term' rather than the process dictionary because every process
%% that generates code needs the same ones and they never change.
%%
%% Built at most once per node. Two processes racing here both build the pool
%% and one `put' wins; the atoms are the same either way, which is the point of
%% deriving them from a literal.
names() ->
    case persistent_term:get(?PT_NAMES, undefined) of
        undefined ->
            Names = {build("wasm_f_", ?MAX_FUNS), build("wasm_k_", ?MAX_FRAMES)},
            persistent_term:put(?PT_NAMES, Names),
            Names;
        Names ->
            Names
    end.

build(Prefix, N) ->
    list_to_tuple([list_to_atom(Prefix ++ integer_to_list(I))
                   || I <- lists:seq(0, N - 1)]).

%%% ---------------------------------------------------------------- subset ---

%% Every operation the generator emits a call to, and nothing else.
%%
%% Named rather than matched by prefix, because a prefix rule accepts an
%% instruction nobody has implemented and the failure is a wrong answer rather
%% than a refusal. `wasm_core_SUITE' asserts every one of these reaches an
%% implementation in `wasm_exec:op1/2' and `op2/3'.
-define(BINOPS,
        [i32_add, i32_sub, i32_mul, i32_div_s, i32_div_u, i32_rem_s, i32_rem_u,
         i32_and, i32_or, i32_xor, i32_shl, i32_shr_s, i32_shr_u, i32_rotl,
         i32_rotr,
         i64_add, i64_sub, i64_mul, i64_div_s, i64_div_u, i64_rem_s, i64_rem_u,
         i64_and, i64_or, i64_xor, i64_shl, i64_shr_s, i64_shr_u, i64_rotl,
         i64_rotr,
         i32_eq, i32_ne, i32_lt_s, i32_lt_u, i32_gt_s, i32_gt_u, i32_le_s,
         i32_le_u, i32_ge_s, i32_ge_u,
         i64_eq, i64_ne, i64_lt_s, i64_lt_u, i64_gt_s, i64_gt_u, i64_le_s,
         i64_le_u, i64_ge_s, i64_ge_u,
         f32_add, f32_sub, f32_mul, f32_div, f32_min, f32_max, f32_copysign,
         f64_add, f64_sub, f64_mul, f64_div, f64_min, f64_max, f64_copysign,
         f32_eq, f32_ne, f32_lt, f32_gt, f32_le, f32_ge,
         f64_eq, f64_ne, f64_lt, f64_gt, f64_le, f64_ge]).

-define(UNOPS,
        [i32_eqz, i64_eqz,
         i32_clz, i32_ctz, i32_popcnt, i64_clz, i64_ctz, i64_popcnt,
         i32_wrap_i64, i64_extend_i32_s, i64_extend_i32_u,
         i32_extend8_s, i32_extend16_s,
         i64_extend8_s, i64_extend16_s, i64_extend32_s,
         f32_abs, f32_neg, f32_ceil, f32_floor, f32_trunc, f32_nearest,
         f32_sqrt,
         f64_abs, f64_neg, f64_ceil, f64_floor, f64_trunc, f64_nearest,
         f64_sqrt,
         f32_convert_i32_s, f32_convert_i32_u, f32_convert_i64_s,
         f32_convert_i64_u,
         f64_convert_i32_s, f64_convert_i32_u, f64_convert_i64_s,
         f64_convert_i64_u,
         f32_demote_f64, f64_promote_f32,
         i32_trunc_f32_s, i32_trunc_f32_u, i32_trunc_f64_s, i32_trunc_f64_u,
         i64_trunc_f32_s, i64_trunc_f32_u, i64_trunc_f64_s, i64_trunc_f64_u,
         i32_trunc_sat_f32_s, i32_trunc_sat_f32_u, i32_trunc_sat_f64_s,
         i32_trunc_sat_f64_u, i64_trunc_sat_f32_s, i64_trunc_sat_f32_u,
         i64_trunc_sat_f64_s, i64_trunc_sat_f64_u,
         i32_reinterpret_f32, i64_reinterpret_f64,
         f32_reinterpret_i32, f64_reinterpret_i64]).

%% Floats were excluded from this subset on the grounds that
%% `bench/paths/subset.erl' put them under a percentage point of QuickJS
%% coverage. That was a static count of functions, and the time-weighted answer
%% is the opposite: with the boundary made two-way, 95.6% of QuickJS's calls
%% reach compiled code and the run is no faster, because the one function
%% carrying it is refused for `f64_convert_i32_u'. JavaScript numbers are f64.
%% See `test/audit/PERF.md'.
%%
%% They still carry the NaN-payload and symbolic-infinity surface Erlang cannot
%% represent, which is exactly why every one of them routes to `wasm_num_float'
%% through `wasm_exec' rather than being open-coded here. The four that are
%% *total* are the exception and are inlined below.
-define(LOADS,
        [i32_load, i64_load, i32_load8_s, i32_load8_u, i32_load16_s,
         i32_load16_u, i64_load8_s, i64_load8_u, i64_load16_s, i64_load16_u,
         i64_load32_s, i64_load32_u, f32_load, f64_load]).

-define(STORES, [i32_store, i64_store, i32_store8, i32_store16,
                 i64_store8, i64_store16, i64_store32, f32_store, f64_store]).

-define(NULLARY, [nop, drop, select, unreachable, return]).

%% The operations of the two lists above that can trap: an integer division or
%% remainder, and a float cut to an integer without saturating.
-define(TRAPS,
        [i32_div_s, i32_div_u, i32_rem_s, i32_rem_u,
         i64_div_s, i64_div_u, i64_rem_s, i64_rem_u,
         i32_trunc_f32_s, i32_trunc_f32_u, i32_trunc_f64_s, i32_trunc_f64_u,
         i64_trunc_f32_s, i64_trunc_f32_u, i64_trunc_f64_s, i64_trunc_f64_u]).

-doc """
Every operation `wasm_exec:op1/2` and `op2/3` are expected to implement, with
the number of operands it takes.

The arity is answered here rather than guessed by the caller, because guessing
it is how a unary operation gets checked as a binary one and silently passes.
""".
-spec ops() -> [{atom(), 1 | 2}].
ops() -> [{Op, 2} || Op <- ?BINOPS] ++ [{Op, 1} || Op <- ?UNOPS].

-doc """
Whether the generator can emit code for one lowered instruction.

Control instructions carry a body and are answered `true` here; whether their
*contents* are supported is `can_compile/2`'s recursion, not this.
""".
-spec supported(term()) -> boolean().
supported(I) when is_atom(I) ->
    lists:member(I, ?NULLARY) orelse lists:member(I, ?BINOPS)
        orelse lists:member(I, ?UNOPS);
supported({block, _, _, _, _}) -> true;
supported({loop, _, _, _, _}) -> true;
supported({if_, _, _, _, _, _}) -> true;
supported({br, _}) -> true;
supported({br_if, _}) -> true;
supported({br_table, _, _}) -> true;
supported({local_get, _}) -> true;
supported({local_set, _}) -> true;
supported({local_tee, _}) -> true;
supported({i32_const, _}) -> true;
supported({i64_const, _}) -> true;
%% A float constant may be a symbolic infinity or a NaN with a payload, which
%% are an atom and a tuple. `cerl:abstract/1` takes either, so the immediate is
%% a literal whatever shape it has.
supported({f32_const, _}) -> true;
supported({f64_const, _}) -> true;
supported({global_get, _}) -> true;
supported({global_set, _}) -> true;
%% A global another module can observe is a cell, which generated code reads
%% and writes through `wasm_exec', as the interpreter does.
supported({global_get_ref, _}) -> true;
supported({global_set_ref, _}) -> true;
%% A mutable integer global nothing else can see is a word of the instance's
%% counter array, which generated code reads and writes itself.
supported({global_get_slot, _}) -> true;
supported({global_set_slot, _}) -> true;
%% `select' carries its optional type annotation, which the interpreter ignores
%% and so does this: the operands are already the right shape.
supported({select, _}) -> true;
supported({call, _}) -> true;
%% Indirect calls resolve and cross at run time.
supported({call_indirect, _, _}) -> true;
supported({return_call_indirect, _, _}) -> true;
supported({Op, {_Align, _Off, _Mem}}) ->
    lists:member(Op, ?LOADS) orelse lists:member(Op, ?STORES);
%% Bulk memory. The memory64 forms carry a trailing width tag and so are four
%% and five elements wide; matching only the narrow shapes admits the 32-bit
%% memories and refuses memory64 without a word about it, exactly as the
%% load and store clause above does.
%% Vector instructions. `wasm_instance:ir_instr/2` has already sorted them into
%% a handful of shapes, so this is that handful and not the 240 opcodes the
%% proposal lists. They were left out on a static count that put them at a few
%% points of coverage; the time-weighted answer is that one `v128.const` in
%% QuickJS's bytecode interpreter kept 99% of its execution out of compiled
%% code. See `test/audit/PERF.md`.
supported({v128_const, _}) -> true;
supported({i8x16_shuffle, _}) -> true;
supported({simd_unary, _}) -> true;
supported({simd_binary, _}) -> true;
supported({simd_shift, _}) -> true;
supported({simd_splat, _}) -> true;
supported({simd_ternary, _}) -> true;
supported({simd_lane, _, _}) -> true;
supported({simd_replace, _, _}) -> true;
supported({simd_load, _, _, _, _, _}) -> true;
supported({simd_store, _, _, _}) -> true;
supported({simd_load_lane, _, _, _, _, _, _}) -> true;
supported({simd_store_lane, _, _, _, _, _}) -> true;
supported({memory_size, _}) -> true;
supported({memory_grow, _}) -> true;
supported({memory_fill, _}) -> true;
supported({memory_copy, _, _}) -> true;
supported({memory_init, _, _}) -> true;
supported({data_drop, _}) -> true;
supported(_) -> false.

-doc """
Whether a function can be compiled, and what it would cost if so.

Answers a diagnosis rather than a boolean, because a refusal that is expected
and a refusal that is a defect look identical as `false`, and the conformance
suite's force-eligible mode has to tell them apart:

- `{ok, Metadata}`: nothing known to refuse. Generation may still answer
  `{limit, _}`, because a continuation's arity is only known once the
  compile-time operand stack has been walked.
- `{unsupported, Instr}`: outside the subset. Expected, and the common answer.
- `{limit, Reason}`: inside the subset but past a bound. Expected, and rare:
  QuickJS's worst function nests 257 deep against a bound of 512.
""".
-spec can_compile(#fn{}, [term()]) ->
          {ok, map()} | {unsupported, term()} | {limit, atom()}.
can_compile(#fn{nparams = NP, defaults = Defaults}, IR) ->
    #{max_frames := MaxK, max_arity := MaxA} = limits(),
    Locals = NP + length(Defaults),
    case first_unsupported(IR) of
        {value, I} -> {unsupported, I};
        false ->
            Nesting = nesting(IR),
            Referenced = referenced(NP, IR),
            if
                %% A continuation takes locals its construct writes, and
                %% `lift/1' adds the locals it reads from outside as arguments
                %% when it makes it a function of the module. So
                %% the locals a function reads or writes bound the arity of
                %% every continuation it makes, where the locals it declares
                %% bound nothing: a guest JIT's block declares hundreds and
                %% touches a few dozen.
                Referenced > MaxA -> {limit, too_many_locals};
                Nesting >= MaxK -> {limit, too_deeply_nested};
                true ->
                    {ok, #{locals => Locals, nesting => Nesting,
                           shape => shape(IR)}}
            end
    end.

%% What state the generated function has to be handed.
%%
%% `pure' keeps the shape the spike measured at 2.59 ns/iteration: locals are
%% Core variables, the operand stack is gone, and there is nothing to thread.
%% Anything touching memory or a global needs the mutable half of the instance,
%% and `global.set' needs to hand it back and to checkpoint it so that what a
%% trap wrote is still committed.
shape(IR) ->
    case fold(IR, fun(I, Acc) -> max(Acc, touches(I)) end, 0) of
        0 -> pure;
        1 -> reads;
        _ -> writes
    end.

%% Any call at all makes a function stateful. Deciding otherwise means a
%% fixpoint over the call graph to find out whether a callee needs the mutable
%% half, and for real compiler output the answer is almost always yes.
touches({call, _}) -> 2;
touches({call_indirect, _, _}) -> 2;
touches({return_call_indirect, _, _}) -> 2;
touches({global_set, _}) -> 2;
touches({global_get, _}) -> 1;
touches({global_set_ref, _}) -> 2;
touches({global_get_ref, _}) -> 1;
%% A slot is reached through the instance, which only a stateful function has.
touches({global_set_slot, _}) -> 2;
touches({global_get_slot, _}) -> 1;
%% The pure vector operations touch nothing; the four that reach memory do.
touches({simd_load, _, _, _, _, _}) -> 1;
touches({simd_store, _, _, _}) -> 2;
touches({simd_load_lane, _, _, _, _, _, _}) -> 2;
touches({simd_store_lane, _, _, _, _, _}) -> 2;
touches({memory_size, _}) -> 1;
%% `grow' and `data.drop' rebind `#mut{}'; the other three trap, and a trap
%% needs the instance to raise against. Either way the function is stateful.
touches({memory_grow, _}) -> 2;
touches({memory_fill, _}) -> 2;
touches({memory_copy, _, _}) -> 2;
touches({memory_init, _, _}) -> 2;
touches({data_drop, _}) -> 2;
touches({Op, {_, _, _}}) ->
    case lists:member(Op, ?STORES) of
        true -> 2;                    % a store traps, so it needs the instance
        false -> case lists:member(Op, ?LOADS) of true -> 1; false -> 0 end
    end;
touches(_) -> 0.

first_unsupported(IR) ->
    fold(IR, fun(I, false) ->
                     case supported(I) of true -> false; false -> {value, I} end;
                (_, Found) -> Found
             end, false).

%% Every instruction of a body including nested ones, left to right, stopping
%% for nothing: an accumulator that has already decided simply ignores the rest.
fold(L, F, Acc0) when is_list(L) -> lists:foldl(fun(I, A) -> fold(I, F, A) end, Acc0, L);
fold({block, _, _, B, _} = I, F, Acc) -> fold(B, F, F(I, Acc));
fold({loop, _, _, B, _} = I, F, Acc) -> fold(B, F, F(I, Acc));
fold({try_table, _, _, _, B} = I, F, Acc) -> fold(B, F, F(I, Acc));
fold({if_, _, _, T, E, _} = I, F, Acc) ->
    fold(E, F, fold(T, F, F(I, Acc)));
fold(I, F, Acc) -> F(I, Acc).

%% How many locals a function reads or writes, its parameters among them.
referenced(NP, IR) ->
    length(ordsets:union(lists:seq(0, NP - 1),
                         fold(IR, fun({local_get, I}, A) -> ordsets:add_element(I, A);
                                     ({local_set, I}, A) -> ordsets:add_element(I, A);
                                     ({local_tee, I}, A) -> ordsets:add_element(I, A);
                                     (_, A) -> A
                                  end, []))).

nesting(L) when is_list(L) -> lists:max([0 | [nesting(I) || I <- L]]);
nesting({block, _, _, B, _}) -> 1 + nesting(B);
nesting({loop, _, _, B, _}) -> 1 + nesting(B);
nesting({try_table, _, _, _, B}) -> 1 + nesting(B);
nesting({if_, _, _, T, E, _}) -> 1 + max(nesting(T), nesting(E));
nesting(_) -> 0.

%%% ------------------------------------------------------------- generation ---
%%
%% The representation, which is the whole reason a compiler is worth building
%% here rather than a faster interpreter loop:
%%
%%   * **Locals are Core variables.** Core is single-assignment, so `local.set'
%%     is a new binding rather than a `setelement/3' on a locals tuple.
%%   * **The operand stack is compile time.** It is a list of Core expressions
%%     during generation and does not exist at run time at all.
%%   * **Control frames are Core functions and a branch is a tail call**, so
%%     `#st.frames', `branch/3' and the control-stack walk have nothing to do.
%%
%% A continuation takes the locals and the frame's results, and nothing else.
%% Operands *below* a frame's base do not need passing: they are Core variables
%% bound in an enclosing scope and Core is lexically scoped, so a branch nested
%% inside can close over them. That is what keeps the arity down to what
%% `bench/paths/subset.erl' measured.

-doc """
Generate and compile one BEAM module for a set of WebAssembly functions.

`Unit` is `[{Pos, Idx, #fn{}, IR}]`, where `Pos` numbers the functions within
this unit and `Idx` is the WebAssembly function index the generated `invoke/5`
dispatches on. Names come from the pools, by `Pos`, so a module compiling a
hundred of five thousand functions uses a hundred names.
""".
-spec module(module(), [{non_neg_integer(), non_neg_integer(), #fn{}, [term()]}],
             #{non_neg_integer() => {non_neg_integer(), non_neg_integer()}},
             #{non_neg_integer() => {non_neg_integer(), non_neg_integer()}}) ->
          {ok, binary()} | {error, term()}.
module(Name, Unit, Sigs, TSigs) -> module(Name, Unit, Sigs, TSigs, full, 0).

-doc """
As `module/4`, choosing how hard the OTP compiler works.

`baseline` skips the SSA optimiser. On QuickJS's 1666 functions that was
**119.9 seconds down to 45.9 for 10% slower code**, which looked like an easy
trade and is not: the same option costs **86% on `bench/cross/loop.wasm`**,
2.51 nanoseconds an iteration against 4.66. Ten percent was what a bytecode
interpreter's dispatch loop happens to lose; tight arithmetic is what the SSA
optimiser is actually for.

So `full` is the default. It is affordable because the two changes that came
after this one made it so: compilation is off the calling process, and it is
sized to the functions that ran rather than the functions that exist, so the 74
seconds is about 8 and nobody waits for it. `baseline` remains for a caller who
would rather have the module sooner.
""".
-spec module(module(), [term()], map(), map(), baseline | full,
             binary() | non_neg_integer()) -> {ok, binary()} | {error, term()}.
module(Name, Unit, Sigs, TSigs, Mode, Stamp) ->
    module(Name, Unit, Sigs, TSigs, Mode, Stamp, undefined).

-doc """
As `module/6`, naming the generated module that holds the rest of this one.

A wasm module compiled into several units chains them: each answers for the
functions it holds and hands anything else to `Next`, which is a literal it was
built with. The last one answers `not_compiled` and the caller interprets.
""".
-spec module(module(), [term()], map(), map(), baseline | full,
             binary() | non_neg_integer(), undefined | module()) ->
          {ok, binary()} | {error, term()}.
module(Name, Unit, Sigs, TSigs, Mode, Stamp, Next) ->
    module(Name, Unit, Sigs, TSigs, Mode, Stamp, Next, Name).

-doc """
As `module/7`, naming the head of the chain for a crossing to re-enter at.
""".
-spec module(module(), [term()], map(), map(), baseline | full,
             binary() | non_neg_integer(), undefined | module(), module()) ->
          {ok, binary()} | {error, term()}.
module(Name, Unit, Sigs, TSigs, Mode, Stamp, Next, Head) ->
    module(Name, Unit, Sigs, TSigs, Mode, Stamp, Next, Head, #{}).

-doc """
As `module/8`, saying which other unit holds each function this one does not,
as `forms/8` describes. Every caller passes `#{}` since ABI 34.
""".
-spec module(module(), [term()], map(), map(), baseline | full,
             binary() | non_neg_integer(), undefined | module(), module(),
             #{non_neg_integer() => module()}) ->
          {ok, binary()} | {error, term()}.
module(Name, Unit, Sigs, TSigs, Mode, Stamp, Next, Head, Elsewhere) ->
    module(Name, Unit, Sigs, TSigs, Mode, Stamp, Next, Head, Elsewhere, #{}).

-doc """
As `module/9`, bounding the heap of the process that runs the OTP compiler.

`Opts` takes `max_heap_words`, and a unit whose compiler exceeds it answers
`{error, {limit, {compile_memory, Words}}}` rather than dying. Absent means no
ceiling, which is the default and what every caller but `wasm_jit` passes.

It also takes `single_chunk`, what the unit knows about memory 0's layout,
which `forms/10` describes, and, for a unit of a group, the `analysis`,
`peers` and `exported` that `group/4` gives it, which `forms/11` describes.
""".
-spec module(module(), [term()], map(), map(), baseline | full,
             binary() | non_neg_integer(), undefined | module(), module(),
             #{non_neg_integer() => module()},
             #{max_heap_words => pos_integer(),
               single_chunk => undefined | fixed | imported | native,
               analysis => map(), peers => map(),
               exported => [non_neg_integer()]}) ->
          {ok, binary()} | {error, term()}.
module(Name, Unit, Sigs, TSigs, Mode, Stamp, Next, Head, Elsewhere, Opts) ->
    case forms(Name, Unit, Sigs, TSigs, Stamp, Next, Head, Elsewhere, Mode,
               maps:get(single_chunk, Opts, undefined),
               maps:with([analysis, peers, exported], Opts)) of
        {ok, Core} -> run_compiler(Name, Core, copts(Mode), Opts);
        {error, _} = E -> E
    end.

-doc """
Run the OTP compiler in a process this runtime owns.

`compile:forms/2` runs its passes in a process of its own and gives a caller no
way to configure it, so a `max_heap_size` set on the process `wasm_jit` spawns
bounds a process that only waits: 141 MB watched against 2,055 MB spent, in
`test/audit/PERF.md`. `no_spawn_compiler_process` declines that spawn, and this
makes the same one with our options on it.

The child is short-lived by construction, exactly as OTP's own is: it allocates,
answers and exits, so it never pays for a collection of what it built. That is
why this is free, measured at 0.9% over five interleaved samples.

Two things follow from owning it rather than OTP:

- **a ceiling can be set**, which is the point;
- **it can be stopped.** `spawn_monitor/1` does not link, so OTP's child
  outlives the process that asked for it: today a compiler killed by
  `wasm_jit_sup`'s `brutal_kill`, or by `application:stop(wasm)`, leaves the
  OTP compiler running to completion holding its copy of the forms, with
  nothing in the tree able to see it. `wasm_lifetime:bind/1` closes that.
""".
run_compiler(Name, Core, Copts, Opts) ->
    Owner = self(),
    {Pid, Ref} = spawn_opt(fun () -> compiler(Owner, Core, Copts) end,
                           [monitor | heap_opts(Opts)]),
    receive
        {compiled, Pid, R} ->
            demonitor(Ref, [flush]),
            unwrap(Name, R);
        %% `killed' says the process was killed and not why. Its pid is
        %% published nowhere and the only kill this module issues comes from
        %% `wasm_lifetime', which fires solely when the owner is already dead
        %% and so has nobody left to hear an answer. A `killed' seen by a live
        %% owner is the ceiling, unless a third party is killing pids it did
        %% not spawn.
        {'DOWN', Ref, process, Pid, killed} ->
            {error, {limit, {compile_memory, maps:get(max_heap_words, Opts, 0)}}};
        {'DOWN', Ref, process, Pid, Why} ->
            {error, {compiler_died, Why}}
    end.

%% By message rather than by exit reason, which is how OTP returns it. The
%% artifact is a refcounted binary, so either way what crosses is a header, and
%% a message leaves the child exiting `normal'.
%%
%% The compiler dies with its owner: `wasm_lifetime:bind/1', first thing.
compiler(Owner, Core, Copts) ->
    ok = wasm_lifetime:bind(Owner),
    Owner ! {compiled, self(), compile:forms(Core, [no_spawn_compiler_process |
                                                    Copts])},
    ok.

%% `kill` and `error_logger` are set rather than inherited: `+hmaxk false`
%% node-wide would otherwise turn the ceiling into a suggestion, and the outcome
%% is already recorded as a value on a counter and in the diagnostics ring, so a
%% `logger` event beside it is duplicate noise.
%%
%% `include_shared_binaries` counts the artifact itself, which is 7 MB for a
%% QuickJS unit and 80 MB for CPython's, against a working set measured in
%% gigabytes. Conservative, and noise beside what it is bounding.
heap_opts(#{max_heap_words := W}) when is_integer(W), W > 0 ->
    [{max_heap_size, #{size => W, kill => true, error_logger => false,
                       include_shared_binaries => true}}];
heap_opts(_) ->
    [].

%% `compile:forms/2` answers its child's exit reason, so a compiler that died
%% rather than returning arrives here as an arbitrary term. Matching only the
%% two documented shapes made that a `case_clause`.
unwrap(Name, {ok, Name, Bin}) -> {ok, Bin};
unwrap(_Name, {error, Es, _Ws}) -> {error, {compile, Es}};
unwrap(_Name, Other) -> {error, {compiler_died, {unexpected, Other}}}.

-doc """
The Core Erlang this unit lowers to, before the OTP compiler sees it.

Use it when you have changed a clause of the generator and want to know what it
produced. `module/6` calls this and then compiles the result, so what you print
here is what runs, and `wasm_jit:dump/1` is the way to reach it from an
instance you already have:

```erlang
{ok, Core} = wasm_core:forms(wasm_code_0, Unit, Sigs, TSigs, 0),
io:format("~s~n", [core_pp:format(Core)]).
```

This exists because the alternative is reading 1,284 lines of `cerl` calls and
imagining the tree. A differential test tells you the generator is wrong; this
tells you how.
""".
-spec forms(module(), [term()], map(), map(),
            binary() | non_neg_integer()) ->
          {ok, cerl:c_module()} | {error, term()}.
forms(Name, Unit, Sigs, TSigs, Stamp) ->
    forms(Name, Unit, Sigs, TSigs, Stamp, undefined).

-doc """
As `forms/5`, naming the generated module that holds the rest of this one.

`undefined` for a module compiled as a single unit.
""".
-spec forms(module(), [term()], map(), map(),
            binary() | non_neg_integer(), undefined | module()) ->
          {ok, cerl:c_module()} | {error, term()}.
forms(Name, Unit, Sigs, TSigs, Stamp, Next) ->
    forms(Name, Unit, Sigs, TSigs, Stamp, Next, Name).

-doc """
As `forms/6`, naming the head of the chain as well as the next link.

`Head` is where a crossing back into the interpreter says to re-enter, and it is
the *first* unit rather than this one. The chain runs one way, so a caller that
starts in the middle can only reach what is below it: entering at the head is
what makes every function reachable from every shard.
""".
-spec forms(module(), [term()], map(), map(), binary() | non_neg_integer(),
            undefined | module(), module()) ->
          {ok, cerl:c_module()} | {error, term()}.
forms(Name, Unit, Sigs, TSigs, Stamp, Next, Head) ->
    forms(Name, Unit, Sigs, TSigs, Stamp, Next, Head, #{}).

-doc """
As `forms/7`, saying which other unit holds each function this one does not.

A call to one of those goes into that unit through `wasm_exec:shard_call/8`
rather than back through the interpreter. Every caller passes `#{}` since
ABI 34: the units of a group call each other through `forms/11`'s peers, in
the callee's own convention, which is cheaper than this path.
""".
-spec forms(module(), [term()], map(), map(), binary() | non_neg_integer(),
            undefined | module(), module(), #{non_neg_integer() => module()}) ->
          {ok, cerl:c_module()} | {error, term()}.
forms(Name, Unit, Sigs, TSigs, Stamp, Next, Head, Elsewhere) ->
    forms(Name, Unit, Sigs, TSigs, Stamp, Next, Head, Elsewhere, full).

-doc """
As `forms/8`, for the quality the OTP compiler will be asked for.

The Core differs only in how a memory access answers: at `baseline` always one
tuple, because `no_ssa_opt` lets an unused value of a multi-value `let`
overwrite a used one (see `answer/3`).
""".
-spec forms(module(), [term()], map(), map(), binary() | non_neg_integer(),
            undefined | module(), module(), #{non_neg_integer() => module()},
            baseline | full) ->
          {ok, cerl:c_module()} | {error, term()}.
forms(Name, Unit, Sigs, TSigs, Stamp, Next, Head, Elsewhere, Quality) ->
    forms(Name, Unit, Sigs, TSigs, Stamp, Next, Head, Elsewhere, Quality,
          undefined).

-doc """
As `forms/9`, for a memory 0 that may be one chunk.

`Single` says what the unit knows about memory 0 ahead of time:

- `undefined`: it is never one chunk. Generated code is what `forms/9` emits.
- `fixed`: the module defines memory 0 and it is one array for its whole
  life (`wasm_jit` decides). There is no cache: a function binds the array
  and how far it reaches on entry and tests each access against that
  (`fixed_access/8`).
- `imported`: the host made memory 0, and only the memory can say. A
  function that accesses it checks on entry whether the memory it was
  handed is one chunk, and when it is, one cache entry covers the whole
  memory (`tag_bindings/4`).
- `native`: the unit is for a memory 0 of the `native` kind
  (`t:wasm_memory:kind/0`). An access is then a call into the memory library
  and there is no cache: see `native_load/5`.

Whatever the unit assumed, a memory that is not what it assumed, such as a
restored one with an image or a host's memory that grew in chunks, is read
right: the access takes the helper every kind answers to, so `Single` only
ever chooses the faster of two correct paths.
""".
-spec forms(module(), [term()], map(), map(), binary() | non_neg_integer(),
            undefined | module(), module(), #{non_neg_integer() => module()},
            baseline | full, undefined | fixed | imported | native) ->
          {ok, cerl:c_module()} | {error, term()}.
forms(Name, Unit, Sigs, TSigs, Stamp, Next, Head, Elsewhere, Quality,
      Single) ->
    forms(Name, Unit, Sigs, TSigs, Stamp, Next, Head, Elsewhere, Quality,
          Single, #{}).

-doc """
As `forms/10`, for one unit of a group: the units one module was split into,
compiled together and published together.

`Group` is what `group/4` gives for this unit:

- `analysis`: the calling convention and the cycle of every function of the
  whole group, from `analyze/1`. A unit decides neither from its own
  functions alone, because a call into another unit has to agree with the
  callee on both.
- `peers`: the functions of the other units, by index, as
  `{Module, Position, Shape, Cycle, {ParamFlags, ResultFlags}, Canon}`. A
  call to one of them, direct or through a table, is a call into that module
  in the callee's own convention, as a call inside the unit is a local one.
- `exported`: the indexes of this unit's functions that another unit calls,
  which are exported beside `invoke/6`.

An empty map is a unit on its own, which is what `forms/10` builds.

A call into a peer does not go through `invoke/6`, so the stamp is not
checked on the way in. What keeps the peer's code the code this unit was
built against is `wasm_code_slots`: the units of a group are claimed,
published and reclaimed together, and only when no call is inside any of
them.
""".
-spec forms(module(), [term()], map(), map(), binary() | non_neg_integer(),
            undefined | module(), module(), #{non_neg_integer() => module()},
            baseline | full, undefined | fixed | imported | native,
            #{analysis => map(), peers => map(),
              exported => [non_neg_integer()]}) ->
          {ok, cerl:c_module()} | {error, term()}.
forms(Name, Unit, Sigs, TSigs, Stamp, Next, Head, Elsewhere, Quality,
      Single, Group) ->
    try
        {Shapes, Cycles} =
            case maps:find(analysis, Group) of
                {ok, #{shapes := SM, cycles := CM}} ->
                    {[{Pos, maps:get(Idx, SM)} || {Pos, Idx, _, _} <- Unit],
                     CM};
                error ->
                    {classify(Unit), cycles(Unit)}
            end,
        Peers = maps:get(peers, Group, #{}),
        %% What every function needs to know about its siblings, so that a call
        %% to one of them is a local `apply' and a call to anything else is a
        %% crossing back into the interpreter, and whether such a call can
        %% close a cycle, which is the only kind that counts the depth.
        ShapeOf = maps:from_list(Shapes),
        Known = maps:from_list([{Idx, {Pos, maps:get(Pos, ShapeOf),
                                       maps:get(Idx, Cycles), i32_flags(F)}}
                                || {Pos, Idx, F, _} <- Unit]),
        Disp = dispatchers(Unit, Known, Peers, Sigs, TSigs),
        Env = {Known, Sigs, TSigs, Head, Elsewhere, Stamp, Disp, Quality,
               Single, Peers},
        {Defs, Conts} = lift(lists:append(
            [function_defs(Pos, F, IR, S, Env)
             || {{Pos, _, F, IR}, {Pos, S}} <- lists:zip(Unit, Shapes)])),
        Dispatch = [dispatch_fn(Sh, Info, Head, Stamp)
                    || {Sh, Info} <- lists:sort(maps:to_list(Disp))],
        Invoke = invoke_fn(Unit, maps:from_list(Shapes), Stamp, Next),
        %% `invoke/6' for the interpreter, and whatever another unit of the
        %% group calls straight into.
        Wanted = maps:from_keys(maps:get(exported, Group, []), true),
        Exports = [cerl:c_fname(invoke, 6)
                   | [cerl:c_fname(fun_name(Pos), arity_of(F#fn.nparams, S))
                      || {{Pos, Idx, F, _}, {Pos, S}}
                             <- lists:zip(Unit, Shapes),
                         is_map_key(Idx, Wanted)]],
        %% The out-of-line half of every memory-0 access the unit makes: see
        %% `cached/8'.
        Misses = case Single of
                     native -> [];
                     fixed -> [fixed_slow_fn(Sp) || Sp <- miss_shapes(Unit)];
                     _ -> [miss_fn(Sp) || Sp <- miss_shapes(Unit)]
                 end,
        {ok, cerl:c_module(cerl:c_atom(Name), Exports, [],
                           [Invoke | Defs] ++ Conts ++ Misses ++ Dispatch)}
    catch
        %% `error:`, not `throw:`. `fun_name/1` and `frame_name/1` raise with
        %% `erlang:error/1`, and this clause spelled `throw:` for long enough
        %% that a module past `?MAX_FUNS` -- CPython reaches 2,333 functions,
        %% against a then-bound of 2,048 -- escaped as an exception instead of
        %% arriving as a value. `wasm_jit:compiler_loop/0` swallowed it, so the
        %% tier refused the guest silently and for ever. The helpers keep their
        %% contract, which `wasm_core_SUITE` asserts with `?assertError`; the
        %% boundary is what was wrong.
        error:{limit, _} = L -> {error, L};
        throw:{unsupported, _} = U -> {error, U}
    end.

-doc """
The calling convention and the cycle of every function of a whole unit,
before it is split into a group of units.

Both are decided over the whole, so the units agree on them: a function's
convention depends on what it calls (see `classify/1`), and a call between
units is a call in the callee's convention, which the caller has to know.
The cycles are the components of the call graph over all of it, so a
recursion that runs through two units counts its depth as one inside a unit
does.

Answers `#{shapes => #{Idx => pure | calls_only | stateful},
cycles => #{Idx => Component}}`, for `forms/11`'s `analysis`.
""".
-spec analyze([term()]) ->
          #{shapes := #{non_neg_integer() => pure | calls_only | stateful},
            cycles := #{non_neg_integer() => non_neg_integer()}}.
analyze(Unit) ->
    Shapes = [{Idx, S} || {{_, Idx, _, _}, {_, S}}
                              <- lists:zip(Unit, classify(Unit))],
    #{shapes => maps:from_list(Shapes), cycles => cycles(Unit)}.

-doc """
What each unit of a group needs to be generated: `forms/11`'s `Group`, one
map per unit, in the order of `Parts`.

`Parts` are the units, each numbered from position 0 as `forms/10` takes
one, and `Mods` the module each is generated as. A function of one unit
that a call in another can reach, directly or through a table of a matching
signature, is exported from its own unit and is a peer of the others.
""".
-spec group([[term()]], [module()], map(), map()) -> [map()].
group(Parts, Mods, Sigs, TSigs) ->
    Analysis = analyze(lists:append(Parts)),
    #{shapes := SM, cycles := CM} = Analysis,
    Peer = maps:from_list(
             [{Idx, {M, Pos, maps:get(Idx, SM), maps:get(Idx, CM),
                     i32_flags(F), canon_of(F)}}
              || {P, M} <- lists:zip(Parts, Mods), {Pos, Idx, F, _} <- P]),
    Own = [[Idx || {_, Idx, _, _} <- P] || P <- Parts],
    Reach = [reaches(P, Peer, Sigs, TSigs) || P <- Parts],
    [begin
         Others = lists:append([R || {J, R} <- lists:enumerate(Reach),
                                     J =/= K]),
         #{analysis => Analysis,
           peers => maps:without(Mine, Peer),
           exported => lists:usort([I || I <- Others,
                                         lists:member(I, Mine)])}
     end || {K, Mine} <- lists:enumerate(Own)].

%% The functions of the group a unit can call: its direct callees, and every
%% function whose signature one of its `call_indirect's uses, which is what
%% `dispatchers/5' makes a candidate.
reaches(Part, Peer, Sigs, TSigs) ->
    Direct = lists:append([callees(IR) || {_, _, _, IR} <- Part]),
    Used = [Sh || {_, NR} = Sh <- indirect_sigs(Part, TSigs),
                  NR =< ?MAX_DISPATCH_RESULTS],
    Indirect = [Idx || Idx <- maps:keys(Peer),
                       lists:member(maps:get(Idx, Sigs), Used)],
    lists:usort([I || I <- Direct, is_map_key(I, Peer)] ++ Indirect).

%% Only the SSA optimiser is dropped. The three other passes worth turning off
%% (`no_type_opt`, `no_bsm_opt`, `no_postopt`) were measured together and bought
%% a further 3.8 seconds of 45.9, which is not worth giving up whatever they do
%% for.
copts(full) -> [from_core, binary, return_errors];
copts(baseline) -> [from_core, binary, return_errors, no_ssa_opt].

%% The adapter, matching the contract `wasm:invoke_at/6' already calls through
%% (`src/wasm.erl'), so error capture, checkpoint settlement, the heap lease and
%% the budget are untouched by any of this.
%% Three calling conventions, decided per function for the whole unit.
%%
%%   pure        touches nothing and calls nothing: `f(Args) -> Result'.
%%   calls_only  touches no memory, no global and no table, and every call it
%%               makes is a direct call to a unit member that is itself pure
%%               or calls-only: `f(Left, Args) -> Result'. It needs the frames
%%               left before the depth limit, and nothing of the instance.
%%   stateful    anything else: `f(Inst, Mut, Left, Args) -> {Result, Mut}'.
%%
%% Reaching a stateful function, directly or through any chain of calls, makes
%% the caller stateful, because it has to hand the callee the instance and take
%% its state back. A call that leaves the unit (to another shard or to the
%% interpreter) or a `call_indirect' does the same. The fixed point removes
%% candidates until none calls outside `pure' and `calls_only', which is what
%% decides a set of mutually recursive functions together.
%%
%% `Result' is the bare value for one result and a list otherwise.
classify(Unit) ->
    Info = [{Pos, Idx, base(IR), callees(IR)} || {Pos, Idx, _, IR} <- Unit],
    Pure = sets:from_list([Idx || {_, Idx, clean, []} <- Info]),
    Members = sets:from_list([Idx || {_, Idx, _, _} <- Info]),
    Cand0 = sets:from_list(
              [Idx || {_, Idx, clean, Cs} <- Info, Cs =/= [],
                      lists:all(fun(C) -> sets:is_element(C, Members) end,
                                Cs)]),
    Callees = maps:from_list([{Idx, Cs} || {_, Idx, _, Cs} <- Info]),
    Calls = fix_calls_only(Cand0, Pure, Callees),
    [{Pos, case {sets:is_element(Idx, Pure), sets:is_element(Idx, Calls)} of
               {true, _} -> pure;
               {_, true} -> calls_only;
               _ -> stateful
           end} || {Pos, Idx, _, _} <- Info].

fix_calls_only(Cand, Pure, Callees) ->
    Ok = fun(C) -> sets:is_element(C, Pure) orelse sets:is_element(C, Cand) end,
    Next = sets:filter(fun(I) -> lists:all(Ok, maps:get(I, Callees)) end, Cand),
    case sets:size(Next) =:= sets:size(Cand) of
        true -> Cand;
        false -> fix_calls_only(Next, Pure, Callees)
    end.

%% Whether a body touches anything but its own locals, direct calls aside:
%% `clean' when it does not, `dirty' when it touches memory, a global, a table
%% or makes a `call_indirect'.
base(IR) ->
    case fold(IR, fun({call, _}, Acc) -> Acc;
                     (I, Acc) -> max(Acc, touches(I))
                  end, 0) of
        0 -> clean;
        _ -> dirty
    end.

callees(IR) ->
    lists:usort(fold(IR, fun({call, F}, Acc) -> [F | Acc];
                            (_, Acc) -> Acc
                         end, [])).

arity(#fn{nparams = NP}, Shape) -> arity_of(NP, Shape).

arity_of(NP, pure) -> NP;
arity_of(NP, calls_only) -> NP + 1;
arity_of(NP, stateful) -> NP + 3.

%% Which functions of the unit can reach each other by direct calls: wasm
%% function index -> the index of its strongly connected component (Tarjan's
%% algorithm over `callees/1', calls leaving the unit ignored). A call whose
%% callee is in the caller's component can close a cycle, and only such a call
%% has to count the depth: every other call goes from one component to a
%% different one, the components form a DAG, so a stack holds at most one
%% uncounted frame per component. A function with no call back to itself is a
%% component of its own, and a call it makes to itself would be in it.
cycles(Unit) ->
    Members = maps:from_list([{Idx, true} || {_, Idx, _, _} <- Unit]),
    Edges = maps:from_list(
              [{Idx, [C || C <- callees(IR), maps:is_key(C, Members)]}
               || {_, Idx, _, IR} <- Unit]),
    T0 = #{index => 0, idx => #{}, low => #{}, stack => [], on => #{},
           comp => #{}},
    T = lists:foldl(fun(V, T1) ->
                            case maps:is_key(V, maps:get(idx, T1)) of
                                true -> T1;
                                false -> tarjan(V, Edges, T1)
                            end
                    end, T0, [Idx || {_, Idx, _, _} <- Unit]),
    maps:get(comp, T).

tarjan(V, Edges, #{index := I, idx := Ix, low := Lo, stack := St,
                   on := On} = T0) ->
    T1 = T0#{index := I + 1, idx := Ix#{V => I}, low := Lo#{V => I},
             stack := [V | St], on := On#{V => true}},
    T2 = lists:foldl(
           fun(W, T) ->
                   case maps:find(W, maps:get(idx, T)) of
                       error ->
                           Tw = tarjan(W, Edges, T),
                           low(V, maps:get(W, maps:get(low, Tw)), Tw);
                       {ok, Wi} ->
                           case maps:is_key(W, maps:get(on, T)) of
                               true -> low(V, Wi, T);
                               false -> T
                           end
                   end
           end, T1, maps:get(V, Edges)),
    case maps:get(V, maps:get(low, T2)) =:= maps:get(V, maps:get(idx, T2)) of
        true -> pop_component(V, I, T2);
        false -> T2
    end.

low(V, X, #{low := Lo} = T) -> T#{low := Lo#{V => min(maps:get(V, Lo), X)}}.

pop_component(V, Id, #{stack := [W | St], on := On, comp := C} = T) ->
    T1 = T#{stack := St, on := maps:remove(W, On), comp := C#{W => Id}},
    case W of
        V -> T1;
        _ -> pop_component(V, Id, T1)
    end.

invoke_fn(Unit, Shapes, Stamp, Next) ->
    Inst = cerl:c_var('Inst'), Mut = cerl:c_var('Mut'),
    Idx = cerl:c_var('Idx'), Args = cerl:c_var('Args'),
    %% The fifth argument is the caller's call depth, not the limits map it
    %% used to be and ignore. It matters now that the interpreter can re-enter
    %% here part way down a call stack: entering at zero every time would let a
    %% recursion go the whole depth budget deeper at every crossing.
    Depth = cerl:c_var('Depth'),
    %% The depth limit, read once per entry rather than at every call, and
    %% turned into the frames left, which is what a call inside the unit
    %% counts down. The same value `wasm_exec:check_depth/2' reads, so the
    %% limit is the instance's.
    Max = cerl:c_var('Max'), Left = cerl:c_var('Left'),
    Clauses = [invoke_clause(Pos, I, F, maps:get(Pos, Shapes), Inst, Mut,
                             Left)
               || {Pos, I, F, _} <- Unit]
        ++ [invoke_clause(Pos, {tail_step, I}, F, tail_step, Inst, Mut, Left)
            || {Pos, I, F, IR} <- Unit, has_tail(IR)]
        ++ [cerl:c_clause([cerl:c_var('_Other')],
                          miss(Next, Inst, Mut, Idx, Args, Depth))],
    %% Both are non-negative integers by construction: the depth is counted
    %% from zero and `wasm.erl' refuses a limit that is not one. Saying so in
    %% a guard is what lets the compiler's type pass carry it into every
    %% function of the unit, so counting down and comparing compile to integer
    %% operations without the generic number dispatch. The other clause cannot
    %% be reached; if it were, the caller would interpret.
    Typed = cerl:c_case(
              cerl:c_values([]),
              [cerl:c_clause([], conj([bif(is_integer, [Depth]),
                                       bif('>=', [Depth, cerl:abstract(0)]),
                                       bif(is_integer, [Max]),
                                       bif('>=', [Max, cerl:abstract(0)])]),
                             cerl:c_let([Left], bif('-', [Max, Depth]),
                                        cerl:c_case(Idx, Clauses))),
               cerl:c_clause([], cerl:c_tuple([cerl:c_atom(error),
                                               cerl:c_atom(not_compiled)]))]),
    Body = cerl:c_let([Max], call_op(max_depth, [Inst]), Typed),
    %% What this module was built for, checked against what the caller was
    %% promised when it took its call lease.
    %%
    %% This is what makes a slot safe to reuse. A caller reads a slot, decides
    %% which module it means, and only then calls: in that window the slot can
    %% be refilled, and nothing outside the callee can close it, because a lease
    %% is not atomic with the call and `code:soft_purge/1` cannot see a process
    %% that has not entered yet. Comparing here is atomic with the call by
    %% construction, and a mismatch means the caller interprets.
    %%
    %% The stamp is the module's **content hash** where it has one, and the slot
    %% generation otherwise. A hash is what the check actually wants to say --
    %% "am I the code for the module you meant" -- and it is stable across
    %% loads, which is what lets a compiled artifact be cached and reused. The
    %% generation is the fallback for a module built from text, whose identity is
    %% a `reference()` and so not expressible as a literal; those are never
    %% cached, so nothing is lost.
    %% Compared rather than matched. A stamp may be a binary, and
    %% `cerl:abstract/1` gives a *constructed* binary, which is not a pattern:
    %% matching on one makes the whole module fail to compile, and it did, on
    %% every module with a content hash. `=:=` works for a binary and an integer
    %% alike.
    Want = cerl:c_var('Stamp'),
    Checked =
        cerl:c_case(bif('=:=', [Want, cerl:abstract(Stamp)]),
                    [cerl:c_clause([cerl:abstract(true)], Body),
                     cerl:c_clause([cerl:c_var('_Other')],
                                   cerl:c_tuple([cerl:c_atom(error),
                                                 cerl:c_atom(stale)]))]),
    {cerl:c_fname(invoke, 6),
     cerl:c_fun([Inst, Mut, Idx, Args, Depth, Want], Checked)}.

%% An index this unit does not hold.
%%
%% One wasm module may be compiled into several generated ones, and this is the
%% whole of how a caller reaches the right one: each names the next as a
%% literal and hands the call straight over. The chain costs one call per miss
%% and it costs it *inside generated code*, which is why it is here and not in
%% the interpreter. Putting the same decision in `wasm_exec:do_call/4`, as a
%% tuple indexed by function number, cost 8% of a QuickJS run for reasons
%% `ATTEMPTS.md` records and nobody has explained.
%%
%% The last shard in the chain answers `not_compiled` and the caller
%% interprets, exactly as a single unit always has. The stamp is passed along
%% unchanged: every shard of one module was built for the same one, so the
%% check at the far end means what it means here.
miss(undefined, _Inst, _Mut, _Idx, _Args, _Depth) ->
    cerl:c_tuple([cerl:c_atom(error), cerl:c_atom(not_compiled)]);
miss(Next, Inst, Mut, Idx, Args, Depth) ->
    cerl:c_call(cerl:c_atom(Next), cerl:c_atom(invoke),
                [Inst, Mut, Idx, Args, Depth, cerl:c_var('Stamp')]).

%% Inside the unit a one-result function returns its bare value; this is where
%% that becomes the list `invoke/6' has always answered.
invoke_clause(Pos, Idx, #fn{nparams = NP, nresults = NR} = F, Shape, Inst, Mut,
              Left) ->
    Vs = [cerl:c_var(N) || N <- lists:seq(1, NP)],
    Arity = case Shape of tail_step -> NP + 4; _ -> arity(F, Shape) end,
    Name = cerl:c_fname(fun_name(Pos), Arity),
    M1 = cerl:c_var('M1'),
    %% The interpreter's i32 arguments are `canon' and the function takes them
    %% `u32'; its i32 results come back `u32' and leave `canon'.
    {PFlags, RFlags} = i32_flags(F),
    In = [case P of true -> mask32(V); false -> V end
          || {V, P} <- lists:zip(Vs, PFlags)],
    Rs = [cerl:c_var(N) || N <- lists:seq(NP + 1, NP + NR)],
    Out = cerl:make_list([case P of true -> signed(R); false -> R end
                          || {R, P} <- lists:zip(Rs, RFlags)]),
    Pat = results_pat(Rs),
    Body =
        case Shape of
            pure ->
                cerl:c_case(cerl:c_apply(Name, In),
                            [cerl:c_clause([Pat], ok_tuple(Out, Mut))]);
            calls_only ->
                cerl:c_case(cerl:c_apply(Name, [Left | In]),
                            [cerl:c_clause([Pat], ok_tuple(Out, Mut))]);
            tail_step ->
                Call = cerl:c_apply(Name, [cerl:c_atom(step),Inst,Mut,Left|In]),
                Step = cerl:c_var('Step'),
                cerl:c_case(Call, [
                  cerl:c_clause([cerl:c_tuple([Pat, M1])], ok_tuple(Out, M1)),
                  cerl:c_clause([Step], Step)]);
            stateful ->
                cerl:c_case(cerl:c_apply(Name, [Inst, Mut, Left | In]),
                            [cerl:c_clause([cerl:c_tuple([Pat, M1])],
                                           cerl:c_tuple([cerl:c_atom(ok),
                                                         Out, M1]))])
        end,
    %% `Args' is a list, so it is taken apart by matching rather than by
    %% `lists:nth/2': one pattern, no walking, and a wrong arity cannot match.
    Bind = cerl:c_case(cerl:c_var('Args'),
                       [cerl:c_clause([list_pat(Vs)], Body)]),
    cerl:c_clause([cerl:abstract(Idx)], Bind).

ok_tuple(Out, Mut) -> cerl:c_tuple([cerl:c_atom(ok), Out, Mut]).

list_pat([]) -> cerl:c_nil();
list_pat([V | Vs]) -> cerl:c_cons(V, list_pat(Vs)).

%%% -------------------------------------------------------- function bodies ---

%% Generation state, threaded rather than kept in the process dictionary so
%% that a nested body cannot leak a counter into its sibling.
%%
%%   env    local index -> Core expression. A `local.set' rebinds here.
%%   stack  the compile-time operand stack, top first.
%%   frames branch targets, innermost first: `{FName, NArgs}'.
%%   depth  how deep the frames nest, which is what names a continuation.
%%   n      the next Core variable number. Variables are integers, so no atom
%%          is created for one; only *function* identifiers have to be atoms.
%%   inst   the `#inst{}' Core variable, for the checkpoint a `global.set' takes
%%          and for the counter array that holds the slots
%%   mut    the current `#mut{}' Core expression, or `undefined' when the
%%          function is pure. A `global.set' rebinds it, because Core is
%%          single-assignment, and a continuation therefore has to carry it the
%%          way it carries the locals.
%%   d      the frames left before the depth limit, a Core variable. Threaded
%%          *in* and never out: it is restored by returning, so a callee
%%          cannot leak its depth back. See `counted/2'.
%%   cycle  the function's component in `cycles/1': a call to a function of
%%          the same component is the only kind that counts the depth.
%%   unit   wasm function index -> {Position, pure | calls_only | stateful}
%%          for every function compiled alongside this one, which is what
%%          makes a compiled-to-compiled call a local call rather than a
%%          crossing.
%%   sigs   wasm function index -> {NParams, NResults} for *every* function of
%%          the instance, compiled or not: a call has to know how many operands
%%          to take and how many to put back whichever side it lands on.
%%   tsigs  type index -> {NParams, NResults}. An indirect call is typed by the
%%          *type* it names rather than by any function, since which function it
%%          reaches is not known until it runs.
%%   tlb    memory 0's translation cache, two entries of `Page, Array, Base',
%%          the most recently used first, as a tuple of six Core expressions,
%%          or `undefined' in a pure function. Carried through
%%          every continuation as the locals are, and handed on by every access
%%          to memory 0. See `access/8'.
%% The translation cache's Core values: two entries of three.
-define(TLB_SIZE, 6).

-record(g, {env = #{}, stack = [], frames = [], depth = 0, n = 0,
            nlocals = 0, nres = 0, inst, mut, d, cycle, unit = #{}, sigs = #{},
            u32 = #{}, i32l = #{}, rflags = [], disp = #{}, bounds = #{},
            tsigs = #{}, mod, elsewhere = #{}, gen = 0, tlb, tag, nif,
            quality = full, peers = #{}}).

has_tail(IR) ->
    fold(IR, fun({return_call_indirect, _, _}, _) -> true;
                (_, Acc) -> Acc
             end, false).

%% Ordinary callers need Wasm results. A trampoline takes a single step and
%% releases the slot lease before it enters the next instance. Both entries
%% execute the same generated body.
function_defs(Pos, F, IR, Shape, Env) ->
    Name = fun_name(Pos),
    N = arity(F, Shape),
    Fn = function(F, IR, Shape, Env),
    Normal = cerl:c_fname(Name, N),
    case has_tail(IR) of
        false -> [{Normal, Fn}];
        true ->
            Vars = [Inst, _, Left | _] = cerl:fun_vars(Fn),
            Raw = cerl:c_fname(Name, N + 1),
            Call = cerl:c_apply(Raw, [cerl:c_atom(step) | Vars]),
            Step = cerl:c_var('Step'), Ok = cerl:c_var('Ok'),
            D = bif('-', [call_op(max_depth, [Inst]), Left]),
            Done = call_op(finish_tail, [Inst, Step, D]),
            {_, RF} = i32_flags(F),
            Rs = [cerl:c_var(N + I) || I <- lists:seq(1, length(RF))],
            M = cerl:c_var('AfterTail'),
            Out = results([case B of true -> mask32(R); false -> R end
                           || {R, B} <- lists:zip(Rs, RF)]),
            Wrap = cerl:c_case(Call, [
                cerl:c_clause([cerl:c_alias(Ok, cerl:c_tuple(
                                [cerl:c_var('_R'),cerl:c_var('_M')]))], Ok),
                cerl:c_clause([Step], cerl:c_case(Done, [
                    cerl:c_clause([cerl:c_tuple([list_pat(Rs), M])],
                                  cerl:c_tuple([Out,M]))]))]),
            [{Normal, cerl:c_fun(Vars, Wrap)},
             {Raw, cerl:c_fun([cerl:c_var('_Step') | Vars], cerl:fun_body(Fn))}]
    end.

%% Two shapes, not three. `pure' keeps what the spike measured -- locals as Core
%% variables, nothing threaded, a loop that carries no state. Anything touching
%% memory or a global is handed the instance and the mutable half and hands the
%% latter back, which reading alone does not need but is free to do and saves a
%% third calling convention.
function(#fn{nparams = NP, nresults = NRes, defaults = Defaults,
             idx = Self} = F,
         IR, Shape,
         {Unit, Sigs, TSigs, Mod, Elsewhere, Stamp, Disp, Quality, Single,
          Peers}) ->
    NLocals = NP + length(Defaults),
    {Extra, Inst, Mut, D, N0} =
        case Shape of
            pure -> {[], undefined, undefined, undefined, NP};
            calls_only ->
                Lv = cerl:c_var(NP),
                {[Lv], undefined, undefined, Lv, NP + 1};
            stateful ->
                I = cerl:c_var(NP), M = cerl:c_var(NP + 1),
                Lv = cerl:c_var(NP + 2),
                {[I, M, Lv], I, M, Lv, NP + 3}
        end,
    {_, _, Cycle, {PFlags, RFlags}} = maps:get(Self, Unit),
    Params = [cerl:c_var(N) || N <- lists:seq(0, NP - 1)],
    %% Which locals are i32, parameters first: those are held `u32'.
    LFlags = PFlags ++ [T =:= i32 || T <- local_types(F, Defaults)],
    I32L = maps:from_list([{I, true}
                           || {I, true} <- lists:enumerate(0, LFlags)]),
    %% Declared locals start at their type's default; for this subset that is
    %% always the integer zero.
    Env = maps:from_list(
            lists:zip(lists:seq(0, NLocals - 1),
                      Params ++ [cerl:abstract(V) || V <- Defaults])),
    %% Core variable names are atoms or integers and nothing else -- a tuple
    %% name crashes `sys_core_fold'. Integers, so no atom is created for a
    %% variable; only *function* identifiers have to be atoms, which is what the
    %% pools in this module exist for.
    %% The cache starts empty: no page is -1.
    Tlb = case Shape of
              %% A unit for a `native' memory 0 has no cache to carry.
              stateful when Single =:= native -> {};
              %% Nor for one array bound on entry: see `fixed_access/8'.
              stateful when Single =:= fixed -> {};
              stateful -> {cerl:abstract(-1), cerl:abstract(none),
                           cerl:abstract(0), cerl:abstract(-1),
                           cerl:abstract(none), cerl:abstract(0)};
              _ -> undefined
          end,
    %% How much of memory 0 one cache entry covers, decided once on entry and
    %% only where the body has a cached access: see `tag_bindings/4'.
    Reads0 = Tlb =/= undefined andalso cached_access(IR),
    Tag = case {Reads0, Single} of
              {false, _} -> undefined;
              {true, native} -> undefined;
              {true, fixed} -> {fixed, cerl:c_var('Fa'), cerl:c_var('Fl')};
              {true, _} -> cerl:c_var('Ts')
          end,
    %% The region of a `native' memory 0, bound once on entry: it is the same
    %% for as long as the memory lives, so nothing has to carry it.
    Nif = case Reads0 andalso Single =:= native of
              true -> cerl:c_var('Nif');
              false -> undefined
          end,
    G0 = #g{env = Env, nlocals = NLocals, nres = NRes, n = N0,
            inst = Inst, mut = Mut, d = D, cycle = Cycle, unit = Unit,
            sigs = Sigs,
            tsigs = TSigs, mod = Mod, elsewhere = Elsewhere,
            gen = Stamp, tlb = Tlb, tag = Tag, nif = Nif, i32l = I32L,
            rflags = RFlags,
            disp = Disp, quality = Quality, peers = Peers},
    %% An i32 parameter arrives `u32': every caller in the unit converts, and
    %% `invoke/6' converts what the interpreter hands in.
    G = lists:foldl(fun({P, true}, Acc) -> mark(P, Acc);
                       (_, Acc) -> Acc
                    end, G0, lists:zip(Params, PFlags)),
    %% An i32 parameter is `u32' and every other one `canon'; see `u32/2'. A
    %% first attempt at masking parameters masked all of them, which destroyed
    %% the sign of the ones a signed operation reads and made
    %% `i32.div_s(-10, 3)' answer 1431655762. Every operation now converts what
    %% it reads to the form it needs.
    cerl:c_fun(Extra ++ Params,
               nif_binding(Nif, Mut,
                           tag_bindings(Tag, Mut, Single,
                                        seq(carries(IR), G, return)))).

nif_binding(undefined, _Mut, Body) -> Body;
nif_binding(Nif, Mut, Body) ->
    cerl:c_let([Nif], field(mem_at(Mut, 0), ?MEM_NIF), Body).

%% The declared locals' types. A hand-made `#fn{}' without them is treated as
%% having no i32 local, which keeps it `canon' and correct.
local_types(#fn{locals = Ts}, Defaults) when length(Ts) =:= length(Defaults) ->
    Ts;
local_types(_, Defaults) -> [none || _ <- Defaults].

seq([], G, Exit) -> go(Exit, G);
seq([I | Rest], G, Exit) -> instr(I, Rest, G, Exit).

%% Leaving a frame, or the function. `return' takes the function's results off
%% the stack and makes them a list, which is the one place results are built.
%% A function's i32 results leave it `u32', which is what every caller in the
%% unit expects and what `invoke/6' converts back, and so do a frame's: a
%% branch hands each value on in the form its target's parameter holds.
go(return, #g{stack = S, nres = NRes, mut = undefined, rflags = F} = G) ->
    results(as_slots(top(NRes, S), F, G));
go(return, #g{stack = S, nres = NRes, mut = Mut, rflags = F} = G) ->
    cerl:c_tuple([results(as_slots(top(NRes, S), F, G)), Mut]);
go({K, NArgs, Flags, Carry}, #g{stack = S} = G) ->
    cerl:c_apply(K, carried(Carry, G) ++ as_slots(top(NArgs, S), Flags, G)).

%% The top N operands, in stack order bottom first.
top(N, S) -> lists:reverse(lists:sublist(S, N)).

%% One result travels bare, so a call inside the unit builds no list for it;
%% any other count is a list. `invoke_clause/8' restores the list at the edge.
results([R]) -> R;
results(Rs) -> cerl:make_list(Rs).

%% What a continuation takes: `Carry', the locals its construct writes that are
%% read again from where the continuation starts (`carries/1'), and the mutable
%% state when there is any. Both change as a body runs, which is why they are
%% parameters, where a local the construct does not write, an operand below the
%% frame's base and the call depth, which no instruction changes, are closed
%% over instead.
%%
%% Taking every local made a block of a guest JIT, with 70 locals and a dozen
%% written per branch, pass 70 arguments at every join: a third of its Core
%% Erlang, and most of what the compiler's register allocation spent its time
%% on (`test/audit/PERF.md', "Where a guest JIT block's compile goes").
carried(Carry, #g{mut = undefined} = G) -> locals(Carry, G);
carried(Carry, #g{mut = Mut, tlb = Tlb} = G) ->
    locals(Carry, G) ++ [Mut | tuple_to_list(Tlb)].

%% Each local in the form its slot holds: an i32 local's literal is masked on
%% the way into a continuation, whose parameter is `u32'.
locals(Carry, #g{env = Env} = G) ->
    [case i32_local(I, G) of
         true -> u32(maps:get(I, Env), G);
         false -> maps:get(I, Env)
     end || I <- Carry].

%% A fresh Core variable. Integers, so nothing is interned.
var(#g{n = N} = G) -> {cerl:c_var(N), G#g{n = N + 1}}.

%% A continuation takes the locals in `Carry', the state, and the frame's
%% results, and closes over everything else. Its name comes from the nesting
%% depth, because `letrec' scoping puts a sibling's name out of scope and only
%% a nesting path has to be unique; `lift/1' names it again when it makes it a
%% function of the module.
frame(NRes, RFlags, Carry, #g{depth = Depth, n = N0, mut = Mut, env = Env0} = G) ->
    NL = length(Carry),
    NCarried = case Mut of
                   undefined -> NL;
                   _ -> NL + 1 + tuple_size(G#g.tlb)
               end,
    Total = NCarried + NRes,
    Name = cerl:c_fname(frame_name(Depth), Total),
    Vars = [cerl:c_var(N) || N <- lists:seq(N0, N0 + Total - 1)],
    Env = maps:merge(Env0, maps:from_list(lists:zip(Carry,
                                                    lists:sublist(Vars, NL)))),
    {NewMut, NewTlb} =
        case Mut of
            undefined -> {undefined, undefined};
            _ -> {lists:nth(NL + 1, Vars),
                  list_to_tuple(lists:sublist(Vars, NL + 2,
                                              tuple_size(G#g.tlb)))}
        end,
    G1 = lists:foldl(fun({I, V}, Acc) ->
                             case i32_local(I, Acc) of
                                 true -> mark(V, Acc);
                                 false -> Acc
                             end
                     end, G#g{n = N0 + Total},
                     lists:zip(Carry, lists:sublist(Vars, NL))),
    Res = lists:nthtail(NCarried, Vars),
    %% The frame's own i32 values, results or a loop's parameters, are `u32'.
    {Name, Vars, Env, {NewMut, NewTlb}, Res, mark_flagged(Res, RFlags, G1)}.

%%% -------------------------------------------------------------- lifting ---

%% Every continuation leaves its function and becomes a function of the
%% module, named from the frame pool, before the OTP compiler sees the code.
%% Left as a `letrec', the compiler lifts it itself and names it after the
%% function, the continuation's name and arity and a counter
%% (`'-wasm_f_0/7-wasm_k_5/9-23-''): an atom the node keeps for ever, and one
%% that changes with the guest's code, so every new shape of code compiled
%% added tens of atoms that nothing bounded.
%%
%% Lifted here, a continuation takes the variables it reads from outside after
%% its own arguments, as the compiler's own lifting gave them, so the code is
%% the code the compiler made, and its name is a pool name and an arity. A
%% module holds up to `?MAX_FRAMES' continuations of one arity; one past that
%% takes the next arity up and is called with `[]' for each argument it does
%% not read.
lift(Defs) ->
    {Fns, {Lifted, _Used}} =
        lists:mapfoldl(fun({Name, Fun}, Acc) ->
                               {Fun1, Acc1} = lift_fn(Fun, Acc),
                               {{Name, Fun1}, Acc1}
                       end, {[], #{}}, Defs),
    {Fns, lists:reverse(Lifted)}.

lift_fn(Fun, {Lifted0, Used0}) ->
    {Body0, St0} = scan(cerl:fun_body(Fun), #{}, [], scan_state()),
    {Body, #{defs := Defs, edges := Edges, loops := Loops}} =
        case in_place(St0) of
            Placed when map_size(Placed) =:= 0 ->
                {Body0, St0};
            Placed ->
                Top0 = lists:max([map_get(top, St0) |
                                  [V || P <- cerl:fun_vars(Fun),
                                        V <- [cerl:var_name(P)],
                                        is_integer(V)]]),
                scan(put_in_place(Body0, Placed, Top0), #{}, [], scan_state())
        end,
    case map_size(Defs) of
        0 ->
            %% None to lift. `Body' is not the function's own when every
            %% continuation it had was put in place.
            {cerl:update_c_fun(Fun, cerl:fun_vars(Fun), Body),
             {Lifted0, Used0}};
        _ ->
            {_, {Free, Top}} = free(Body, {#{}, 0}),
            Ids = lists:sort(maps:keys(Defs)),
            Needs0 = needs(Ids, Edges, Free),
            Env = envs(Ids, Defs, Loops, Needs0, Top),
            Needs = maps:map(fun(Id, Ns) ->
                                     case Env of
                                         #{Id := {E, S, _}} -> [E | Ns -- S];
                                         _ -> Ns
                                     end
                             end, Needs0),
            {Names, Used} = lift_names(Ids, Needs, Defs, Used0),
            {Body1, Lifted} =
                cerl_trees:mapfold(fun(N, Acc) ->
                                           lift_node(N, Needs, Names, Top, Env,
                                                     Acc)
                                   end, Lifted0, Body),
            {cerl:update_c_fun(Fun, cerl:fun_vars(Fun), Body1),
             {Lifted, Used}}
    end.

%% Numbers each continuation, outer before inner, and marks it and every call
%% to it with its number. A call made inside another continuation that does not
%% contain the callee's definition is an edge: the caller has to be handed what
%% the callee reads, because it cannot bind it.
%%
%% It also takes what `in_place/1' decides from: how many calls each
%% continuation has and where the last one is, how many Core nodes its body is,
%% which ones say where their variables start, and the largest variable number.
scan_state() ->
    #{next => 0, defs => #{}, edges => #{}, loops => #{},
      sites => #{}, nodes => 0, sizes => #{}, first => #{}, top => 0}.

scan(Node, Scope, Stack, #{nodes := Nodes} = St0) ->
    St = St0#{nodes := Nodes + 1},
    case cerl:type(Node) of
        letrec ->
            [{V, F}] = cerl:letrec_defs(Node),
            #{next := Id, defs := Defs, first := First} = St,
            Scope1 = Scope#{cerl:var_name(V) => Id},
            First1 = case lists:keyfind(first, 1, cerl:get_ann(Node)) of
                         {first, N0} -> First#{Id => N0};
                         false -> First
                     end,
            St1 = St#{next := Id + 1, first := First1,
                      defs := Defs#{Id => {Stack, length(cerl:fun_vars(F))}}},
            {FB, St2} = scan(cerl:fun_body(F), Scope1, [Id | Stack], St1),
            #{nodes := After, sizes := Sizes} = St2,
            St2a = St2#{sizes := Sizes#{Id => After - Nodes}},
            {B, St3} = scan(cerl:letrec_body(Node), Scope1, Stack, St2a),
            F1 = cerl:update_c_fun(F, cerl:fun_vars(F), FB),
            {cerl:add_ann([{lift, Id}],
                          cerl:update_c_letrec(Node, [{V, F1}], B)), St3};
        var ->
            case cerl:var_name(Node) of
                N when is_integer(N), N > map_get(top, St) ->
                    {Node, St#{top := N}};
                _ ->
                    {Node, St}
            end;
        apply ->
            Op = cerl:apply_op(Node),
            {As, St1} = scan_all(cerl:apply_args(Node), Scope, Stack, St),
            N1 = cerl:update_c_apply(Node, Op, As),
            case cerl:is_c_fname(Op) andalso
                maps:find(cerl:var_name(Op), Scope) of
                {ok, Id} ->
                    #{defs := Defs, edges := E, loops := Loops,
                      sites := Sites} = St1,
                    {Calls, _} = maps:get(Id, Sites, {0, []}),
                    {Anc, _} = maps:get(Id, Defs),
                    E1 = lists:foldl(
                           fun(D, Acc) ->
                                   maps:update_with(D, fun(L) -> [Id | L] end,
                                                    [Id], Acc)
                           end, E, [D || D <- Stack, D =/= Id,
                                         not lists:member(D, Anc)]),
                    %% A call from inside the continuation's own body, or
                    %% from one defined in it, makes it a loop: `envs/5'.
                    Inner = lists:member(Id, Stack),
                    Loops1 = case Inner of
                                 true -> Loops#{Id => true};
                                 false -> Loops
                             end,
                    {cerl:add_ann([{call, Id}] ++ [inner || Inner], N1),
                     St1#{edges := E1, loops := Loops1,
                          sites := Sites#{Id => {Calls + 1, Stack}}}};
                _ ->
                    {N1, St1}
            end;
        _ ->
            case cerl:subtrees(Node) of
                [] ->
                    {Node, St};
                Gs ->
                    {Gs1, St1} =
                        lists:mapfoldl(fun(Ns, S) ->
                                               scan_all(Ns, Scope, Stack, S)
                                       end, St, Gs),
                    {cerl:update_tree(Node, Gs1), St1}
            end
    end.

scan_all(Ns, Scope, Stack, St) ->
    lists:mapfoldl(fun(N, S) -> scan(N, Scope, Stack, S) end, St, Ns).

%%% ------------------------------------------- continuations put in place ---
%%
%% A continuation called from one place does not have to be a function. Its
%% body goes where the call is, each parameter bound to its argument, before
%% the rest is lifted: the jump, the arguments moved to registers and the stack
%% frame the continuation would have opened for its own calls into memory are
%% not made. A guest's instruction loop entered a continuation 0.70 times for
%% each memory access, and three in ten of those entries were of one with a
%% single call (`test/audit/PERF.md', "A continuation put where its one call
%% is").
%%
%% The order instructions run in does not change, so neither does the order of
%% traps and effects. Each parameter is bound by a `let' of one variable, never
%% a value list, so this is safe at `baseline' too: see `answer/3'.
%%
%% Three kinds stay functions:
%%
%%   * a loop head, which its own body calls;
%%   * a continuation whose call is inside a loop it was defined outside of,
%%     when its own body holds a loop: that loop would become part of the
%%     outer one's nest and lose its tuple of outside values (`envs/5');
%%   * one too large. A function the OTP compiler is handed costs it more than
%%     in proportion to its size, which is why continuations are functions at
%%     all, so a continuation over `?IN_PLACE_CAP' Core nodes stays one, and so
%%     does one that would take the function it lands in over
%%     `?IN_PLACE_BUDGET' nodes put in place.
-ifndef(IN_PLACE_CAP).
-define(IN_PLACE_CAP, 2048).
-endif.
-ifndef(IN_PLACE_BUDGET).
-define(IN_PLACE_BUDGET, 8192).
-endif.

%% The continuations to put in place, as a set.
in_place(#{sites := Sites}) when map_size(Sites) =:= 0 ->
    #{};
in_place(#{defs := Defs, loops := Loops, sites := Sites, sizes := Sizes,
           first := First, nodes := Nodes}) ->
    Anc = fun(Id) -> element(1, map_get(Id, Defs)) end,
    %% Every continuation with a loop defined somewhere in its body.
    Holds = maps:fold(fun(L, _, Acc) ->
                              lists:foldl(fun(A, Acc1) -> Acc1#{A => true} end,
                                          Acc, Anc(L))
                      end, #{}, Loops),
    Leaves = fun(Id, Stack) ->
                     Out = Anc(Id),
                     lists:any(fun(D) ->
                                       is_map_key(D, Loops)
                                           andalso not lists:member(D, Out)
                               end, Stack)
             end,
    %% Each candidate under the function its call is in, `top' for the wasm
    %% function's own body, with whether that call is inside a loop the
    %% candidate was defined outside of.
    Hosted = maps:fold(
               fun(Id, {1, Stack}, Acc) when is_map_key(Id, First),
                                             not is_map_key(Id, Loops) ->
                       Host = case Stack of [H | _] -> H; [] -> top end,
                       C = {Id, Leaves(Id, Stack)},
                       maps:update_with(Host, fun(L) -> [C | L] end, [C], Acc);
                  (_, _, Acc) -> Acc
               end, #{}, Sites),
    %% A body's own nodes: all of them less the continuations defined in it.
    Inside = maps:fold(fun(Id, {Stack, _}, Acc) ->
                               P = case Stack of [H | _] -> H; [] -> top end,
                               maps:update_with(P, fun(N) -> N + map_get(Id, Sizes) end,
                                                map_get(Id, Sizes), Acc)
                       end, #{}, Defs),
    Own = fun(top) -> Nodes - maps:get(top, Inside, 0);
             (Id) -> map_get(Id, Sizes) - maps:get(Id, Inside, 0)
          end,
    Candidate = maps:from_keys([Id || Cs <- maps:values(Hosted), {Id, _} <- Cs],
                               true),
    Roots = [top | [Id || Id <- maps:keys(Defs), not is_map_key(Id, Candidate)]],
    lists:foldl(fun(Root, Acc) ->
                        {_, _, Acc1} = settle(Root, Hosted, Own, Holds, Acc),
                        Acc1
                end, #{}, Roots).

%% The size of a body with everything put in place in it, whether it then
%% holds a loop, and the set grown by what was put in place. Continuations are
%% taken in the order they were defined, each only if it is under the cap, the
%% function still has room for it, and it does not carry a loop into another
%% loop. A body holds a loop when one is defined in it or in anything put in
%% place in it, which is why this is decided here, from the inside out.
settle(Host, Hosted, Own, Holds, Acc0) ->
    {Size, _, Loop, Acc} =
        lists:foldl(
          fun({C, Leaves}, {Total, Used, Loop0, A0}) ->
                  {Eff, CLoop, A1} = settle(C, Hosted, Own, Holds, A0),
                  case Eff =< ?IN_PLACE_CAP
                      andalso Used + Eff =< ?IN_PLACE_BUDGET
                      andalso not (CLoop andalso Leaves) of
                      true ->
                          {Total + Eff, Used + Eff, Loop0 orelse CLoop,
                           A1#{C => true}};
                      false ->
                          {Total, Used, Loop0, A1}
                  end
          end, {Own(Host), 0, is_map_key(Host, Holds), Acc0},
          lists:sort(maps:get(Host, Hosted, []))),
    {Size, Loop, Acc}.

put_in_place(Body, Placed, Top) ->
    {Body1, _} = place(Body, #{}, #{}, #{placed => Placed, top => Top,
                                         kept => #{}}),
    Body1.

%% `Funs' holds the continuations in scope that are to be put in place, each
%% with where its variables start and the named variables bound where it was
%% defined. `Named' counts the bindings of each variable that has a name
%% rather than a number, on the way down to here.
place(Node, Funs, Named, S) ->
    case cerl:type(Node) of
        letrec ->
            [{V, F}] = cerl:letrec_defs(Node),
            Id = lift_id(Node),
            case is_map_key(Id, map_get(placed, S)) of
                true ->
                    {first, N0} = lists:keyfind(first, 1, cerl:get_ann(Node)),
                    {B, S1} = place(cerl:letrec_body(Node),
                                    Funs#{Id => {F, N0, Named}}, Named, S),
                    case is_map_key(Id, map_get(kept, S1)) of
                        false ->
                            {B, S1};
                        true ->
                            {F1, S2} = place(F, Funs, Named, S1),
                            {cerl:c_letrec([{V, F1}], B), S2}
                    end;
                false ->
                    {F1, S1} = place(F, Funs, Named, S),
                    {B, S2} = place(cerl:letrec_body(Node), Funs, Named, S1),
                    {cerl:c_letrec([{V, F1}], B), S2}
            end;
        apply ->
            {Args, S1} = place_all(cerl:apply_args(Node), Funs, Named, S),
            case lists:keyfind(call, 1, cerl:get_ann(Node)) of
                {call, Id} when is_map_key(Id, Funs) ->
                    place_call(Id, map_get(Id, Funs), Node, Args, Funs, Named,
                               S1);
                _ ->
                    {cerl:c_apply(cerl:apply_op(Node), Args), S1}
            end;
        'let' ->
            {Arg, S1} = place(cerl:let_arg(Node), Funs, Named, S),
            {B, S2} = place(cerl:let_body(Node), Funs,
                            named(cerl:let_vars(Node), Named), S1),
            {cerl:update_c_let(Node, cerl:let_vars(Node), Arg, B), S2};
        clause ->
            Named1 = named(cerl:clause_vars(Node), Named),
            {G, S1} = place(cerl:clause_guard(Node), Funs, Named1, S),
            {B, S2} = place(cerl:clause_body(Node), Funs, Named1, S1),
            {cerl:update_c_clause(Node, cerl:clause_pats(Node), G, B), S2};
        'fun' ->
            {B, S1} = place(cerl:fun_body(Node), Funs,
                            named(cerl:fun_vars(Node), Named), S),
            {cerl:update_c_fun(Node, cerl:fun_vars(Node), B), S1};
        'try' ->
            {Arg, S1} = place(cerl:try_arg(Node), Funs, Named, S),
            {B, S2} = place(cerl:try_body(Node), Funs,
                            named(cerl:try_vars(Node), Named), S1),
            {H, S3} = place(cerl:try_handler(Node), Funs,
                            named(cerl:try_evars(Node), Named), S2),
            {cerl:update_c_try(Node, Arg, cerl:try_vars(Node), B,
                               cerl:try_evars(Node), H), S3};
        _ ->
            case cerl:subtrees(Node) of
                [] ->
                    {Node, S};
                Gs ->
                    {Gs1, S1} =
                        lists:mapfoldl(fun(Ns, S0) ->
                                               place_all(Ns, Funs, Named, S0)
                                       end, S, Gs),
                    {cerl:update_tree(Node, Gs1), S1}
            end
    end.

place_all(Ns, Funs, Named, S) ->
    lists:mapfoldl(fun(N, S0) -> place(N, Funs, Named, S0) end, S, Ns).

%% The one call of a continuation, replaced by its body.
%%
%% The body's own variables are numbered again past every number in use: its
%% numbers were handed out from where the construct began, as the numbers of
%% the code around the call were, so the two overlap. What the body reads from
%% outside has a smaller number, or a name. A name bound again between the
%% definition and the call could be a different variable here, so the
%% continuation then stays a function.
place_call(Id, {_, _, Named0}, Node, Args, _Funs, Named, #{kept := Kept} = S)
  when Named0 =/= Named ->
    {cerl:c_apply(cerl:apply_op(Node), Args), S#{kept := Kept#{Id => true}}};
place_call(_Id, {F, N0, _}, _Node, Args, Funs, Named, #{top := Top} = S) ->
    Shift = Top + 1 - N0,
    {F1, Max} = cerl_trees:mapfold(
                  fun(N, M) ->
                          case cerl:type(N) of
                              var ->
                                  case cerl:var_name(N) of
                                      V when is_integer(V), V >= N0 ->
                                          {cerl:update_c_var(N, V + Shift),
                                           max(M, V + Shift)};
                                      _ ->
                                          {N, M}
                                  end;
                              letrec ->
                                  %% Where a continuation defined in this body
                                  %% starts moves with its variables.
                                  {renumbered(N, Shift), M};
                              _ ->
                                  {N, M}
                          end
                  end, Top, F),
    {B, S1} = place(cerl:fun_body(F1), Funs, Named, S#{top := Max}),
    {lists:foldr(fun({P, A}, Acc) -> cerl:c_let([P], A, Acc) end, B,
                 lists:zip(cerl:fun_vars(F1), Args)), S1}.

renumbered(Letrec, Shift) ->
    Anns = cerl:get_ann(Letrec),
    case lists:keyfind(first, 1, Anns) of
        {first, N} ->
            cerl:set_ann(Letrec, lists:keystore(first, 1, Anns,
                                                {first, N + Shift}));
        false ->
            Letrec
    end.

%% A variable an underscore begins is one nothing reads.
named(Vars, Named) ->
    lists:foldl(fun(V, Acc) ->
                        case cerl:var_name(V) of
                            N when is_atom(N) ->
                                case atom_to_list(N) of
                                    [$_ | _] -> Acc;
                                    _ -> maps:update_with(N, fun(C) -> C + 1 end,
                                                          1, Acc)
                                end;
                            _ -> Acc
                        end
                end, Named, Vars).

%% The variables a tree reads and does not bind, as a map used as a set, with
%% each continuation's own recorded on the way and the largest variable number
%% seen, so that the padding a lifted continuation takes is named apart.
free(Node, {Rec, Top} = Acc) ->
    case cerl:type(Node) of
        var ->
            case cerl:var_name(Node) of
                {_, _} -> {#{}, Acc};
                V when is_integer(V) -> {#{V => []}, {Rec, max(V, Top)}};
                V -> {#{V => []}, Acc}
            end;
        'fun' ->
            {B, Acc1} = free(cerl:fun_body(Node), Acc),
            {unbind(cerl:fun_vars(Node), B), Acc1};
        'let' ->
            {A, Acc1} = free(cerl:let_arg(Node), Acc),
            {B, Acc2} = free(cerl:let_body(Node), Acc1),
            {maps:merge(A, unbind(cerl:let_vars(Node), B)), Acc2};
        letrec ->
            [{_, F}] = cerl:letrec_defs(Node),
            {FF, {Rec1, Top1}} = free(F, Acc),
            {B, Acc2} = free(cerl:letrec_body(Node),
                             {Rec1#{lift_id(Node) => FF}, Top1}),
            {maps:merge(FF, B), Acc2};
        clause ->
            {G, Acc1} = free(cerl:clause_guard(Node), Acc),
            {B, Acc2} = free(cerl:clause_body(Node), Acc1),
            {unbind(cerl:clause_vars(Node), maps:merge(G, B)), Acc2};
        _ ->
            lists:foldl(fun(N, {S, A}) ->
                                {S1, A1} = free(N, A),
                                {maps:merge(S, S1), A1}
                        end, {#{}, Acc}, lists:append(cerl:subtrees(Node)))
    end.

unbind(Vars, Set) -> maps:without([cerl:var_name(V) || V <- Vars], Set).

lift_id(Node) ->
    {lift, Id} = lists:keyfind(lift, 1, cerl:get_ann(Node)),
    Id.

%% What each continuation has to be handed: what it reads from outside, and
%% what every continuation it calls has to be handed and it cannot bind. Until
%% nothing grows, since a loop calls itself and an inner exit calls out.
needs(Ids, Edges, Free) ->
    Next = lists:foldl(
             fun(Id, Acc) ->
                     Own = maps:get(Id, Acc),
                     All = lists:foldl(fun(G, S) -> maps:merge(S, maps:get(G, Acc)) end,
                                       Own, maps:get(Id, Edges, [])),
                     Acc#{Id := All}
             end, Free, Ids),
    case [Id || Id <- Ids,
                map_size(maps:get(Id, Next)) =/= map_size(maps:get(Id, Free))] of
        [] -> maps:map(fun(_, S) -> lists:sort(maps:keys(S)) end, Next);
        _ -> needs(Ids, Edges, Next)
    end.

%% A pool name and an arity for each continuation of the module, with the
%% arguments it is padded by. Outer before inner and function by function, so
%% the same module is named the same way every time.
lift_names(Ids, Needs, Defs, Used0) ->
    lists:foldl(
      fun(Id, {Acc, Used}) ->
              {_, NParams} = maps:get(Id, Defs),
              Natural = length(maps:get(Id, Needs)) + NParams,
              {Arity, N} = free_slot(Natural, Used),
              {Acc#{Id => {frame_name(N), Arity, Arity - Natural}},
               Used#{Arity => N + 1}}
      end, {#{}, Used0}, Ids).

free_slot(Arity, _Used) when Arity > 255 ->
    erlang:error({limit, too_many_locals});
free_slot(Arity, Used) ->
    case maps:get(Arity, Used, 0) of
        N when N < ?MAX_FRAMES -> {Arity, N};
        _ -> free_slot(Arity + 1, Used)
    end.

lift_node(Node, Needs, Names, Top, Env, Lifted) ->
    case cerl:type(Node) of
        letrec ->
            Id = lift_id(Node),
            [{_, F}] = cerl:letrec_defs(Node),
            {Name, Arity, Pad} = maps:get(Id, Names),
            Params = cerl:fun_vars(F)
                ++ [cerl:c_var(V) || V <- maps:get(Id, Needs)]
                ++ [cerl:c_var(Top + P) || P <- lists:seq(1, Pad)],
            Body = case Env of
                       #{Id := {E, S, _}} ->
                           env_subst(cerl:fun_body(F),
                                     maps:from_list(
                                       swap(lists:enumerate(1, S))), E);
                       _ -> cerl:fun_body(F)
                   end,
            Def = {cerl:c_fname(Name, Arity), cerl:c_fun(Params, Body)},
            {cerl:letrec_body(Node), [Def | Lifted]};
        apply ->
            case lists:keyfind(call, 1, cerl:get_ann(Node)) of
                {call, Id} ->
                    {Name, Arity, Pad} = maps:get(Id, Names),
                    Inner = lists:member(inner, cerl:get_ann(Node)),
                    Args = cerl:apply_args(Node)
                        ++ [env_arg(V, Id, Inner, Env)
                            || V <- maps:get(Id, Needs)]
                        ++ lists:duplicate(Pad, cerl:c_nil()),
                    {cerl:c_apply(cerl:c_fname(Name, Arity), Args), Lifted};
                false ->
                    {Node, Lifted}
            end;
        _ ->
            {Node, Lifted}
    end.

%%% ---------------------------------------------------- loop environments ---
%%
%% A loop's continuations take what the loop reads from outside it as one
%% tuple, built where the loop is entered, rather than one argument each.
%%
%% A lifted continuation takes every value it, or anything it calls, reads
%% from outside as an argument after its own (`needs/3'). Inside a loop, some
%% of those are values the loop never writes: the same on every iteration, yet
%% passed again at every call, through the stack, because each `atomics' call
%% in between clobbers the registers. The outermost loop of a nest takes them
%% as one tuple, every continuation of the nest that needs any of them takes
%% the tuple instead, and reads one with `element/2' where it is used. The
%% tuple is built once each time the loop is entered from outside. Values that
%% change each iteration are still passed one by one: a tuple of them built per
%% iteration cost more than it saved (`test/audit/PERF.md', "A loop's outside
%% values in one tuple").
-define(ENV_MIN, 6).

%% `#{Id => {EnvVar, Shared, Head}}' for each continuation that takes a
%% loop's tuple. Only the outermost loop of a nest has one, and only when it
%% reads at least `?ENV_MIN' values from outside.
envs(Ids, Defs, Loops, Needs, Top) ->
    Anc = fun(Id) -> element(1, maps:get(Id, Defs)) end,
    Heads = [L || L <- Ids, is_map_key(L, Loops),
                  not lists:any(fun(A) -> is_map_key(A, Loops) end, Anc(L)),
                  length(maps:get(L, Needs)) >= ?ENV_MIN],
    lists:foldl(
      fun(L, Acc) ->
              S = maps:get(L, Needs),
              E = Top + 1000 + L,
              Members = [M || M <- Ids,
                              M =:= L orelse lists:member(L, Anc(M)),
                              maps:get(M, Needs) -- S =/= maps:get(M, Needs)],
              lists:foldl(fun(M, A) -> A#{M => {E, S, L}} end, Acc, Members)
      end, #{}, Heads).

%% The argument a call hands for one of the callee's needs: the loop's tuple,
%% built here when this call enters the loop from outside it.
env_arg(V, Id, Inner, Env) ->
    case Env of
        #{Id := {V, S, Id}} when not Inner ->
            cerl:c_tuple([cerl:c_var(X) || X <- S]);
        _ ->
            cerl:c_var(V)
    end.

swap(Pairs) -> [{V, I} || {I, V} <- Pairs].

%% A continuation's body with each value it reads from the loop's tuple
%% replaced by its `element/2'. Binding occurrences are left alone, and a
%% name bound again inside the body is not replaced under that binding.
env_subst(Node, Ix, E) when map_size(Ix) =:= 0 ->
    _ = E,
    Node;
env_subst(Node, Ix, E) ->
    case cerl:type(Node) of
        var ->
            case maps:find(cerl:var_name(Node), Ix) of
                {ok, I} ->
                    cerl:c_call(cerl:c_atom(erlang), cerl:c_atom(element),
                                [cerl:abstract(I), cerl:c_var(E)]);
                error ->
                    Node
            end;
        'let' ->
            Ix1 = unbind(cerl:let_vars(Node), Ix),
            cerl:update_c_let(Node, cerl:let_vars(Node),
                              env_subst(cerl:let_arg(Node), Ix, E),
                              env_subst(cerl:let_body(Node), Ix1, E));
        clause ->
            Ix1 = unbind(cerl:clause_vars(Node), Ix),
            cerl:update_c_clause(Node, cerl:clause_pats(Node),
                                 env_subst(cerl:clause_guard(Node), Ix1, E),
                                 env_subst(cerl:clause_body(Node), Ix1, E));
        'fun' ->
            Ix1 = unbind(cerl:fun_vars(Node), Ix),
            cerl:update_c_fun(Node, cerl:fun_vars(Node),
                              env_subst(cerl:fun_body(Node), Ix1, E));
        'try' ->
            cerl:update_c_try(
              Node, env_subst(cerl:try_arg(Node), Ix, E), cerl:try_vars(Node),
              env_subst(cerl:try_body(Node),
                        unbind(cerl:try_vars(Node), Ix), E),
              cerl:try_evars(Node),
              env_subst(cerl:try_handler(Node),
                        unbind(cerl:try_evars(Node), Ix), E));
        letrec ->
            Defs = [{N, env_subst(F, Ix, E)} || {N, F} <- cerl:letrec_defs(Node)],
            cerl:update_c_letrec(Node, Defs,
                                 env_subst(cerl:letrec_body(Node), Ix, E));
        _ ->
            case cerl:subtrees(Node) of
                [] -> Node;
                Gs -> cerl:update_tree(Node, [[env_subst(N, Ix, E) || N <- G]
                                              || G <- Gs])
            end
    end.

%%% -------------------------------------------------------------- liveness ---
%%
%% Which locals a continuation takes. `carries/1' answers the body with the
%% types of every block, loop and `if' followed by its `Carry': `{Params,
%% Results, CarryK}', and `{Params, Results, CarryK, CarryLp}' for a loop,
%% whose head and continuation differ.
%%
%% A continuation has to take a local its construct writes, because the Core
%% variable it would close over is the one from before the construct. It does
%% not have to take one that is written again before it is read from there on:
%% that one is dead. Taking every written local made a guest's instruction loop
%% of 80 locals pass 78 values at every join, through the stack, since each
%% `atomics' call in between clobbers the registers; about 28 were live.
%%
%% **A `Carry' may hold a dead local and must hold every live one.** A live
%% local left out reads, in the continuation, the value it had before the
%% construct, and nothing fails. `wasm_core_SUITE' has the cases.
%%
%% Two passes, each over every instruction once. Going up, `summarize/1' gives
%% each construct a summary, so that going down `assign/3' steps over a
%% construct without walking it again. A loop needs no iteration: a local read
%% after a trip round the back edge is read before it is written on a path
%% from the head already, so branches to the head add nothing to what is live
%% there.

%% A summary of a piece of code, each set a list of local indexes in order.
%%   u  read before it is written, on some path
%%   f  written on every path that falls off the end; `none' if no path does
%%   l  label depth => written on every path that branches out to that label,
%%      for the labels still in scope outside the piece
%%   w  written anywhere
-record(s, {u = [], f = [], l = #{}, w = []}).

carries(IR) ->
    {_, Summed} = summarize(IR),
    %% Nothing is live where the function ends, and a label past the outermost
    %% frame is a return.
    assign(Summed, [], []).

%% The summary of a body, and the body with each construct's types followed by
%% the summaries `assign/3' needs.
summarize(Is) ->
    lists:foldr(fun(I, {S, Acc}) ->
                        {SI, I1} = summary(I),
                        {then(SI, S), [I1 | Acc]}
                end, {#s{}, []}, Is).

summary({local_get, I} = In) -> {#s{u = [I]}, In};
summary({local_set, I} = In) -> {#s{f = [I], w = [I]}, In};
summary({local_tee, I} = In) -> {#s{f = [I], w = [I]}, In};
summary({br, N} = In) -> {#s{f = none, l = #{N => []}}, In};
summary({br_if, N} = In) -> {#s{l = #{N => []}}, In};
summary({br_table, Labels, Default} = In) ->
    {#s{f = none, l = maps:from_keys([Default | tuple_to_list(Labels)], [])}, In};
summary(return = In) -> {#s{f = none}, In};
summary(unreachable = In) -> {#s{f = none}, In};
summary({return_call_indirect, _, _} = In) -> {#s{f = none}, In};
summary({block, NPar, NRes, Body, {PTs, RTs}}) ->
    {S, Body1} = summarize(Body),
    {leave(S), {block, NPar, NRes, Body1, {PTs, RTs, S}}};
%% A branch to a loop's own label goes round again and leaves nothing behind.
summary({loop, NPar, NRes, Body, {PTs, RTs}}) ->
    {#s{l = L} = S, Body1} = summarize(Body),
    {leave(S#s{l = maps:remove(0, L)}), {loop, NPar, NRes, Body1, {PTs, RTs, S}}};
summary({if_, NPar, NRes, Then, Else, {PTs, RTs}}) ->
    {St, Then1} = summarize(Then),
    {Se, Else1} = summarize(Else),
    {alternative(leave(St), leave(Se)),
     {if_, NPar, NRes, Then1, Else1, {PTs, RTs, St, Se}}};
summary(In) -> {#s{}, In}.

%% One piece after another. What follows a piece that never falls off its end
%% is not reached, and `seq/3' generates none of it.
then(#s{f = none, w = W1} = S1, #s{w = W2}) ->
    S1#s{w = ordsets:union(W1, W2)};
then(#s{u = U1, f = F1, l = L1, w = W1}, #s{u = U2, f = F2, l = L2, w = W2}) ->
    #s{u = ordsets:union(U1, ordsets:subtract(U2, F1)),
       f = case F2 of none -> none; _ -> ordsets:union(F1, F2) end,
       l = meet_labels(L1, #{D => ordsets:union(F1, K) || D := K <- L2}),
       w = ordsets:union(W1, W2)}.

%% Either of two pieces.
alternative(#s{u = U1, f = F1, l = L1, w = W1}, #s{u = U2, f = F2, l = L2, w = W2}) ->
    #s{u = ordsets:union(U1, U2), f = meet(F1, F2), l = meet_labels(L1, L2),
       w = ordsets:union(W1, W2)}.

%% Out of a construct: a branch to its own label lands where falling off its
%% end does, and every other label is one frame nearer.
leave(#s{f = F, l = L} = S) ->
    S#s{f = meet(F, maps:get(0, L, none)),
        l = #{D - 1 => K || D := K <- L, D > 0}}.

%% Written on every path of two sets of paths.
meet(none, K) -> K;
meet(K, none) -> K;
meet(K1, K2) -> ordsets:intersection(K1, K2).

meet_labels(L1, L2) ->
    maps:merge_with(fun(_, K1, K2) -> ordsets:intersection(K1, K2) end, L1, L2).

%% What is live before a piece, from what is live after it and at each label.
live_in(#s{u = U, f = F, l = L}, Out, Labels) ->
    Fall = case F of none -> []; _ -> ordsets:subtract(Out, F) end,
    ordsets:union([U, Fall | [ordsets:subtract(label(D, Labels), K) || D := K <- L]]).

label(D, Labels) when D < length(Labels) -> lists:nth(D + 1, Labels);
label(_, _) -> [].

%% A body with its constructs' carries, given what is live after it and at
%% each label in scope, the nearest first.
assign(Is, Out, Labels) ->
    {_, Is1} = lists:foldr(fun(I, {Live, Acc}) ->
                                   {Live1, I1} = assign1(I, Live, Labels),
                                   {Live1, [I1 | Acc]}
                           end, {Out, []}, Is),
    Is1.

%% One instruction, from what is live after it to what is live before it.
assign1({local_get, I} = In, Live, _) -> {ordsets:add_element(I, Live), In};
assign1({local_set, I} = In, Live, _) -> {ordsets:del_element(I, Live), In};
assign1({local_tee, I} = In, Live, _) -> {ordsets:del_element(I, Live), In};
assign1({br, N} = In, _Live, Labels) -> {label(N, Labels), In};
assign1({br_if, N} = In, Live, Labels) ->
    {ordsets:union(Live, label(N, Labels)), In};
assign1({br_table, Ls, Default} = In, _Live, Labels) ->
    {ordsets:union([label(N, Labels) || N <- [Default | tuple_to_list(Ls)]]), In};
assign1(return = In, _Live, _) -> {[], In};
assign1(unreachable = In, _Live, _) -> {[], In};
assign1({return_call_indirect, _, _} = In, _Live, _) -> {[], In};
assign1({block, NPar, NRes, Body, {PTs, RTs, #s{w = W} = S}}, After, Labels) ->
    Inner = [After | Labels],
    {live_in(S, After, Inner),
     {block, NPar, NRes, assign(Body, After, Inner),
      {PTs, RTs, ordsets:intersection(W, After)}}};
assign1({loop, NPar, NRes, Body, {PTs, RTs, #s{w = W} = S}}, After, Labels) ->
    Head = live_in(S, After, [[] | Labels]),
    {Head,
     {loop, NPar, NRes, assign(Body, After, [Head | Labels]),
      {PTs, RTs, ordsets:intersection(W, After), ordsets:intersection(W, Head)}}};
assign1({if_, NPar, NRes, Then, Else, {PTs, RTs, #s{w = Wt} = St, #s{w = We} = Se}},
        After, Labels) ->
    Inner = [After | Labels],
    {ordsets:union(live_in(St, After, Inner), live_in(Se, After, Inner)),
     {if_, NPar, NRes, assign(Then, After, Inner), assign(Else, After, Inner),
      {PTs, RTs, ordsets:intersection(ordsets:union(Wt, We), After)}}};
assign1(In, Live, _) -> {Live, In}.

%%% -------------------------------------------------------------- control ---

%% A frame that ends its body forwards: when nothing follows it and its exit
%% takes exactly the frame's results, its continuation would only hand those
%% results on, so the frame branches to the exit itself and no continuation is
%% built. In a function such as `fib', whose `if' is its last instruction, that
%% continuation was a local call on every invocation. Forwarding is also
%% correct for the operands below the frame: the exit takes only its top
%% `NRes', which are the frame's results either way.
-define(FORWARDS(Rest, Exit, NRes, G),
        (Rest =:= [] andalso
         ((Exit =:= return andalso NRes =:= G#g.nres) orelse
          (is_tuple(Exit) andalso element(2, Exit) =:= NRes)))).

instr({block, NPar, NRes, Body, _}, Rest, G, Exit)
  when ?FORWARDS(Rest, Exit, NRes, G) ->
    {Top, _Below} = split_stack(NPar, G#g.stack),
    seq(Body, G#g{stack = Top, frames = [Exit | G#g.frames],
                  depth = G#g.depth + 1}, Exit);
instr({block, NPar, NRes, Body, {_, RTs, Carry}}, Rest, G, Exit) ->
    RF = i32s(RTs),
    {K, KVars, KEnv, {KMut, KTlb}, KRes, G1} = frame(NRes, RF, Carry, G),
    {Top, Below} = split_stack(NPar, G#g.stack),
    Cont = cerl:c_fun(KVars,
                      seq(Rest, G1#g{env = KEnv, mut = KMut,
                                     tlb = KTlb,
                                     stack = lists:reverse(KRes) ++ Below},
                          Exit)),
    Inner = G1#g{stack = Top, frames = [{K, NRes, RF, Carry} | G#g.frames],
                 depth = G#g.depth + 1},
    cerl:ann_c_letrec([{first, G#g.n}], [{K, Cont}],
                      seq(Body, Inner, {K, NRes, RF, Carry}));

%% Branching to a loop label means the top of the loop, so the loop's own frame
%% takes its *parameters* where a block's takes its results, and falling off the
%% end goes to the continuation instead.
instr({loop, NPar, NRes, Body, {PTs, _, _, Carry}}, Rest, G, Exit)
  when ?FORWARDS(Rest, Exit, NRes, G) ->
    PF = i32s(PTs),
    {Top, _Below} = split_stack(NPar, G#g.stack),
    G2 = G#g{depth = G#g.depth + 1},
    {Lp, LpVars, LpEnv, {LpMut, LpTlb}, LpPar, G3} =
        frame(NPar, PF, Carry, G2),
    Inner = G3#g{env = LpEnv, mut = LpMut, tlb = LpTlb,
                 stack = lists:reverse(LpPar),
                 frames = [{Lp, NPar, PF, Carry} | G#g.frames],
                 depth = G2#g.depth + 1},
    Loop = cerl:c_fun(LpVars, seq(Body, Inner, Exit)),
    cerl:c_letrec([{Lp, Loop}],
                  cerl:c_apply(Lp, carried(Carry, G) ++
                                   as_slots(lists:reverse(Top), PF, G)));
%% The two frames of a loop take different locals: its head the ones an
%% iteration reads before it writes them, its continuation the ones read after
%% the loop.
instr({loop, NPar, NRes, Body, {PTs, RTs, CarryK, CarryLp}}, Rest, G, Exit) ->
    PF = i32s(PTs), RF = i32s(RTs),
    {K, KVars, KEnv, {KMut, KTlb}, KRes, G1} = frame(NRes, RF, CarryK, G),
    {Top, Below} = split_stack(NPar, G#g.stack),
    Cont = cerl:c_fun(KVars,
                      seq(Rest, G1#g{env = KEnv, mut = KMut,
                                     tlb = KTlb,
                                     stack = lists:reverse(KRes) ++ Below},
                          Exit)),
    G2 = G1#g{depth = G#g.depth + 1, env = G#g.env},
    {Lp, LpVars, LpEnv, {LpMut, LpTlb}, LpPar, G3} =
        frame(NPar, PF, CarryLp, G2),
    Inner = G3#g{env = LpEnv, mut = LpMut,
                 tlb = LpTlb,
                 stack = lists:reverse(LpPar),
                 frames = [{Lp, NPar, PF, CarryLp} | G#g.frames],
                 depth = G2#g.depth + 1},
    Loop = cerl:c_fun(LpVars, seq(Body, Inner, {K, NRes, RF, CarryK})),
    cerl:ann_c_letrec(
      [{first, G#g.n}],
      [{K, Cont}],
      cerl:c_letrec([{Lp, Loop}],
                    cerl:c_apply(Lp, carried(CarryLp, G) ++
                                     as_slots(lists:reverse(Top), PF, G))));

instr({if_, NPar, NRes, Then, Else, _}, Rest, G0, Exit)
  when ?FORWARDS(Rest, Exit, NRes, G0) ->
    {C, G} = pop_raw(G0),
    {Top, _Below} = split_stack(NPar, G#g.stack),
    Inner = G#g{stack = Top, frames = [Exit | G#g.frames],
                depth = G#g.depth + 1},
    Arm = fun(Body) -> seq(Body, Inner, Exit) end,
    cerl:c_case(C, [cerl:c_clause([cerl:abstract(0)], Arm(Else)),
                    cerl:c_clause([cerl:c_var('_C')], Arm(Then))]);
instr({if_, NPar, NRes, Then, Else, {_, RTs, Carry}}, Rest, G0, Exit) ->
    RF = i32s(RTs),
    {C, G} = pop_raw(G0),
    {K, KVars, KEnv, {KMut, KTlb}, KRes, G1} = frame(NRes, RF, Carry, G),
    {Top, Below} = split_stack(NPar, G#g.stack),
    Cont = cerl:c_fun(KVars,
                      seq(Rest, G1#g{env = KEnv, mut = KMut,
                                     tlb = KTlb,
                                     stack = lists:reverse(KRes) ++ Below},
                          Exit)),
    Inner = G1#g{stack = Top, frames = [{K, NRes, RF, Carry} | G#g.frames],
                 depth = G#g.depth + 1},
    Arm = fun(Body) -> seq(Body, Inner, {K, NRes, RF, Carry}) end,
    cerl:ann_c_letrec([{first, G#g.n}], [{K, Cont}],
                  cerl:c_case(C, [cerl:c_clause([cerl:abstract(0)], Arm(Else)),
                                  cerl:c_clause([cerl:c_var('_C')], Arm(Then))]));

%% Everything after a branch is unreachable, which is why `Rest' is dropped.
instr({br, N}, _Rest, G, _Exit) ->
    go(target(N, G), G);

%% A condition is tested against zero, which reads the same in either form,
%% so it is never converted.
instr({br_if, N}, Rest, G0, Exit) ->
    {C, G} = pop_raw(G0),
    Taken = go(target(N, G), G),
    cerl:c_case(C, [cerl:c_clause([cerl:abstract(0)], seq(Rest, G, Exit)),
                    cerl:c_clause([cerl:c_var('_C')], Taken)]);

instr({br_table, Labels, Default}, _Rest, G0, _Exit) ->
    {I, G} = pop(G0),
    Ls = tuple_to_list(Labels),
    Clauses = [cerl:c_clause([cerl:abstract(N)], go(target(L, G), G))
               || {N, L} <- lists:enumerate(0, Ls)]
        ++ [cerl:c_clause([cerl:c_var('_I')], go(target(Default, G), G))],
    %% An index is unsigned; a negative one takes the default, which is what a
    %% match against the non-negative literals does for free.
    cerl:c_case(I, Clauses);

instr(return, _Rest, G, _Exit) ->
    go(return, G);

%% With the cache handed to the trap, so that a trap is a use of it: see
%% `answer/3' and `cache_use/3'. The state goes too, because a use of the cache
%% has to be a use of the state.
instr(unreachable, _Rest, #g{mut = Mut, tlb = {_, _, _, _, _, _} = Tlb},
      _Exit) ->
    call_op(unreachable_at, [Mut | tuple_to_list(Tlb)]);
instr(unreachable, _Rest, _G, _Exit) ->
    cerl:c_call(cerl:c_atom(wasm_error), cerl:c_atom(trap),
                [cerl:c_atom(unreachable)]);

instr(nop, Rest, G, Exit) ->
    seq(Rest, G, Exit);

%%% ------------------------------------------------------ values and locals ---

instr(drop, Rest, G0, Exit) ->
    {_, G} = pop(G0),
    seq(Rest, G, Exit);

instr({select, _}, Rest, G0, Exit) ->
    {C, G1} = pop_raw(G0), {B, G2} = pop(G1), {A, G3} = pop(G2),
    {V, G4} = var(G3),
    cerl:c_let([V], cerl:c_case(C, [cerl:c_clause([cerl:abstract(0)], B),
                                    cerl:c_clause([cerl:c_var('_C')], A)]),
               seq(Rest, push(V, G4), Exit));

instr({local_get, I}, Rest, #g{env = Env} = G, Exit) ->
    seq(Rest, push(maps:get(I, Env), G), Exit);
%% An i32 local holds a `u32' variable or a `canon' literal, and nothing else.
instr({local_set, I}, Rest, G0, Exit) ->
    {V, G} = pop_raw(G0),
    set_local(I, V, G, fun(_, G1) -> seq(Rest, G1, Exit) end);
instr({local_tee, I}, Rest, G0, Exit) ->
    {V, G} = pop_raw(G0),
    set_local(I, V, G, fun(U, G1) -> seq(Rest, push(U, G1), Exit) end);
instr({i32_const, C}, Rest, G, Exit) ->
    seq(Rest, push(cerl:abstract(C), G), Exit);
instr({i64_const, C}, Rest, G, Exit) ->
    seq(Rest, push(cerl:abstract(C), G), Exit);
instr({f32_const, C}, Rest, G, Exit) ->
    seq(Rest, push(cerl:abstract(C), G), Exit);
instr({f64_const, C}, Rest, G, Exit) ->
    seq(Rest, push(cerl:abstract(C), G), Exit);

%%% --------------------------------------------------- memory and globals ---
%%
%% A 32-bit memory lowers to `{Op, {Align, Offset, M}}' and a 64-bit one to a
%% four-element argument, so `supported/1' matching the three-element shape
%% admits exactly the 32-bit memories and refuses memory64 without a word about
%% it. A store writes into `atomics' in place and does not change `#mut{}',
%% which is why only `global.set' rebinds it.

instr({i64_load_2, Addr1, V1, Offset2}, Rest, #g{nif = Nif, mut = Mut} = G0,
      Exit) ->
    {Base2, G1} = pop_raw(G0),
    {[V2, A1, A2, Pair, Got, L1, L2], G2} = vars(7, G1),
    %% One value, a cons cell, on either path: the two loads one by one build
    %% the cell the call would have answered, in their order, so the one that
    %% is out of bounds traps as it would have alone. No `let' of two values,
    %% and what follows is generated once.
    Loads = cerl:c_let(
              [L1], load_at(Mut, 0, 8, i64_s, A1),
              cerl:c_let([L2], load_at(Mut, 0, 8, i64_s, A2),
                         cerl:c_cons(L1, L2))),
    Cell = cerl:c_cons(cerl:c_var('_H'), cerl:c_var('_T')),
    cerl:c_let(
      [A1], Addr1,
      cerl:c_let(
        [A2], address(Base2, Offset2, G0),
        cerl:c_let(
          [Pair],
          cerl:c_case(native(ld64s_2, [Nif, A1, A2]),
                      [cerl:c_clause([cerl:c_alias(Got, Cell)], Got),
                       cerl:c_clause([cerl:c_var('_Oob')], Loads)]),
          cerl:c_case(Pair,
                      [cerl:c_clause([cerl:c_cons(V1, V2)],
                                     seq(Rest, push(V2, G2), Exit))]))));
instr({Op, {_Align, Offset, 0}}, Rest, #g{nif = Nif, mut = Mut} = G0, Exit)
  when Nif =/= undefined, is_atom(Op), is_integer(Offset) ->
    %% Memory 0 of the `native' kind: one call into the region.
    case lists:member(Op, ?LOADS) of
        true ->
            {Base, G1} = pop_raw(G0),
            {V, G2} = var(G1),
            {load, N, Kind} = load_spec(Op),
            case Op =:= i64_load andalso second_load(Rest, G1) of
                {Between, Offset2, After} ->
                    %% The first of two loads one call makes. Nothing is
                    %% generated for it here: its result is a variable the
                    %% call binds, where the second load is.
                    Both = {i64_load_2, address(Base, Offset, G0), V, Offset2},
                    seq(Between ++ [Both | After], push(V, G2), Exit);
                false ->
                    cerl:c_let([V], native_load(Mut, Nif, N, Kind,
                                                address(Base, Offset, G0)),
                               seq(Rest, push(V, loaded(Kind, V, G2)), Exit))
            end;
        false ->
            true = lists:member(Op, ?STORES) orelse throw({unsupported, Op}),
            {Val, G1} = stored(Op, G0), {Base, G2} = pop_raw(G1),
            {Mut1, G3} = var(G2),
            {store, N, Kind} = wasm_exec:store_spec(Op),
            cerl:c_let([Mut1], native_store(Mut, Nif, N, Kind,
                                            address(Base, Offset, G0), Val),
                       seq(Rest, G3#g{mut = Mut1}, Exit))
    end;
instr({Op, {_Align, Offset, 0}}, Rest, #g{tag = {fixed, Arr, Lim}} = G0,
      Exit)
  when is_atom(Op), is_integer(Offset) ->
    %% Memory 0 is one array bound on entry: one bounds test, no cache.
    case lists:member(Op, ?LOADS) of
        true ->
            {Base, G1} = pop_raw(G0),
            {V, G2} = var(G1),
            {load, N, Kind} = load_spec(Op),
            cerl:c_let([V], fixed_access(load, G0#g.mut, N, Kind,
                                         address(Base, Offset, G0), undefined,
                                         Arr, Lim),
                       seq(Rest, push(V, loaded(Kind, V, G2)), Exit));
        false ->
            true = lists:member(Op, ?STORES) orelse throw({unsupported, Op}),
            {Val, G1} = stored(Op, G0), {Base, G2} = pop_raw(G1),
            {Mut1, G3} = var(G2),
            {store, N, Kind} = wasm_exec:store_spec(Op),
            cerl:c_let([Mut1], fixed_access(store, G0#g.mut, N, Kind,
                                            address(Base, Offset, G0), Val,
                                            Arr, Lim),
                       seq(Rest, G3#g{mut = Mut1}, Exit))
    end;
instr({Op, {_Align, Offset, 0}}, Rest, #g{tlb = {_, _, _, _, _, _}} = G0,
      Exit)
  when is_atom(Op), is_integer(Offset) ->
    %% Memory 0, through the translation cache: the access answers its result
    %% and the cache to go on with, in the form `join/4' explains.
    {P, G1} = var(G0), {Ar, G2} = var(G1), {B, G2a} = var(G2),
    {P2, G2b} = var(G2a), {Ar2, G2c} = var(G2b), {B2, G3} = var(G2c),
    Tlb = G0#g.tlb,
    New = {P, Ar, B, P2, Ar2, B2},
    case lists:member(Op, ?LOADS) of
        true ->
            {Base, G4} = pop_raw(G3),
            {V, G5} = var(G4),
            {load, N, Kind} = load_spec(Op),
            {Form, Next} =
                case {G0#g.quality,
                      cache_use(Rest, Exit, length(G0#g.frames))} of
                    {baseline, _} -> {tuple, New};
                    {full, must} -> {first, New};
                    %% Nothing after this access reads the cache it would
                    %% answer, so what it answers is never referenced and the
                    %% cache it was given goes on.
                    {full, none} -> {last, Tlb};
                    {full, mixed} -> {tuple, New}
                end,
            join(Form, cached(load, G0#g.mut, N, Kind,
                              address(Base, Offset, G0), undefined, Tlb,
                              G0#g.tag, Form),
                 [V | tuple_to_list(New)],
                 seq(Rest, push(V, loaded(Kind, V, G5#g{tlb = Next})), Exit));
        false ->
            true = lists:member(Op, ?STORES) orelse throw({unsupported, Op}),
            {Val, G4} = stored(Op, G3), {Base, G5} = pop_raw(G4),
            {Mut1, G6} = var(G5),
            {store, N, Kind} = wasm_exec:store_spec(Op),
            SForm = case G0#g.quality of baseline -> tuple; full -> last end,
            join(SForm, cached(store, G0#g.mut, N, Kind,
                               address(Base, Offset, G0), Val, Tlb, G0#g.tag,
                               SForm),
                 [Mut1 | tuple_to_list(New)],
                 seq(Rest, G6#g{mut = Mut1, tlb = New}, Exit))
    end;
instr({Op, {_Align, Offset, M}}, Rest, G0, Exit) when is_atom(Op), is_integer(Offset) ->
    case lists:member(Op, ?LOADS) of
        true ->
            {Base, G1} = pop_raw(G0),
            {V, G2} = var(G1),
            {load, N, Kind} = load_spec(Op),
            cerl:c_let([V], access(load, G0#g.mut, M, N, Kind,
                                   address(Base, Offset, G0), undefined),
                       seq(Rest, push(V, loaded(Kind, V, G2)), Exit));
        false ->
            true = lists:member(Op, ?STORES) orelse throw({unsupported, Op}),
            {Val, G1} = stored(Op, G0), {Base, G2} = pop_raw(G1),
            {Mut1, G3} = var(G2),
            {store, N, Kind} = wasm_exec:store_spec(Op),
            cerl:c_let([Mut1], access(store, G0#g.mut, M, N, Kind,
                                      address(Base, Offset, G0), Val),
                       seq(Rest, G3#g{mut = Mut1}, Exit))
    end;

%%% ------------------------------------------------------------------ simd ---
%%
%% One clause per shape, each the operand shuffle and the same `wasm_simd` call
%% the interpreter makes. The pure ones reach `wasm_simd` directly, because that
%% is where the single implementation lives and a hop through `wasm_exec` would
%% only add a call; the four that touch memory go through `wasm_exec` so that
%% the address width and the bounds check have one definition.

instr({v128_const, Bytes}, Rest, G, Exit) ->
    seq(Rest, push(cerl:abstract(Bytes), G), Exit);

instr({i8x16_shuffle, Lanes}, Rest, G0, Exit) ->
    {B, G1} = pop(G0), {A, G2} = pop(G1),
    simd(shuffle, [cerl:abstract(Lanes), A, B], Rest, G2, Exit);

instr({simd_unary, Op}, Rest, G0, Exit) ->
    {A, G1} = pop(G0),
    simd(unary, [cerl:c_atom(Op), A], Rest, G1, Exit);

instr({simd_binary, Op}, Rest, G0, Exit) ->
    {B, G1} = pop(G0), {A, G2} = pop(G1),
    simd(binary_op, [cerl:c_atom(Op), A, B], Rest, G2, Exit);

instr({simd_shift, Op}, Rest, G0, Exit) ->
    {N, G1} = pop(G0), {A, G2} = pop(G1),
    simd(shift, [cerl:c_atom(Op), A, N], Rest, G2, Exit);

instr({simd_splat, Op}, Rest, G0, Exit) ->
    {X, G1} = pop(G0),
    simd(splat, [cerl:c_atom(Op), X], Rest, G1, Exit);

instr({simd_ternary, Op}, Rest, G0, Exit) ->
    {C, G1} = pop(G0), {B, G2} = pop(G1), {A, G3} = pop(G2),
    simd(ternary, [cerl:c_atom(Op), A, B, C], Rest, G3, Exit);

instr({simd_lane, Op, Lane}, Rest, G0, Exit) ->
    {V, G1} = pop(G0),
    simd(extract, [cerl:c_atom(Op), cerl:abstract(Lane), V], Rest, G1, Exit);

instr({simd_replace, Op, Lane}, Rest, G0, Exit) ->
    {X, G1} = pop(G0), {V, G2} = pop(G1),
    simd(replace, [cerl:c_atom(Op), cerl:abstract(Lane), V, X], Rest, G2, Exit);

instr({simd_load, Op, Offset, M, W, N}, Rest, G0, Exit) ->
    {Base, G1} = pop(G0),
    {V, G2} = var(G1),
    cerl:c_let([V], call_op(simd_load_at,
                            [G0#g.mut, cerl:abstract(M), cerl:c_atom(Op),
                             cerl:abstract(Offset), cerl:abstract(W),
                             cerl:abstract(N), Base]),
               seq(Rest, push(V, G2), Exit));

instr({simd_store, Offset, M, W}, Rest, G0, Exit) ->
    {V, G1} = pop(G0), {Base, G2} = pop(G1),
    {M1, G3} = var(G2),
    cerl:c_let([M1], call_op(simd_store_at,
                             [G0#g.mut, cerl:abstract(M), cerl:abstract(Offset),
                              cerl:abstract(W), Base, V]),
               seq(Rest, G3#g{mut = M1}, Exit));

instr({simd_load_lane, Op, Offset, M, W, N, Lane}, Rest, G0, Exit) ->
    {V, G1} = pop(G0), {Base, G2} = pop(G1),
    {R, G3} = var(G2),
    cerl:c_let([R], call_op(simd_load_lane_at,
                            [G0#g.mut, cerl:abstract(M), cerl:c_atom(Op),
                             cerl:abstract(Offset), cerl:abstract(W),
                             cerl:abstract(N), cerl:abstract(Lane), Base, V]),
               seq(Rest, push(R, G3), Exit));

instr({simd_store_lane, Op, Offset, M, W, Lane}, Rest, G0, Exit) ->
    {V, G1} = pop(G0), {Base, G2} = pop(G1),
    {M1, G3} = var(G2),
    cerl:c_let([M1], call_op(simd_store_lane_at,
                             [G0#g.mut, cerl:abstract(M), cerl:c_atom(Op),
                              cerl:abstract(Offset), cerl:abstract(W),
                              cerl:abstract(Lane), Base, V]),
               seq(Rest, G3#g{mut = M1}, Exit));

%% Bulk memory. Each is the operand shuffle and a call to the helper the
%% interpreter's own clause calls, so a bound or a width cannot be restated
%% differently here. Every one but `memory.size' rebinds `#mut{}': the three
%% that write into `atomics' in place answer a handle that has seen the arena
%% chunks a write into an image published.

instr({memory_size, M}, Rest, G0, Exit) ->
    {V, G} = var(G0),
    cerl:c_let([V], call_op(memory_size_at, [G0#g.mut, cerl:abstract(M)]),
               seq(Rest, push(V, G), Exit));

instr({memory_grow, M}, Rest, G0, Exit) ->
    {Delta, G1} = pop(G0),
    {Old, G2} = var(G1),
    {M1, G3} = var(G2),
    cerl:c_case(call_op(memory_grow_at,
                        [G0#g.inst, G0#g.mut, cerl:abstract(M), Delta,
                         cerl:abstract(32)]),
                [cerl:c_clause([cerl:c_tuple([Old, M1])],
                               seq(Rest, push(Old, G3#g{mut = M1}), Exit))]);

instr({memory_fill, M}, Rest, G0, Exit) ->
    {N, G1} = pop(G0), {B, G2} = pop(G1), {D, G3} = pop(G2),
    {M1, G4} = var(G3),
    cerl:c_let([M1], call_op(memory_fill_at,
                             [G0#g.mut, cerl:abstract(M), D, B, N,
                              cerl:abstract(32)]),
               seq(Rest, G4#g{mut = M1}, Exit));

instr({memory_copy, Dm, Sm}, Rest, G0, Exit) ->
    {N, G1} = pop(G0), {Sa, G2} = pop(G1), {Da, G3} = pop(G2),
    {M1, G4} = var(G3),
    cerl:c_let([M1], call_op(memory_copy_at,
                             [G0#g.mut, cerl:abstract(Dm), cerl:abstract(Sm),
                              Da, Sa, N, cerl:abstract(32), cerl:abstract(32)]),
               seq(Rest, G4#g{mut = M1}, Exit));

instr({memory_init, D, M}, Rest, G0, Exit) ->
    {N, G1} = pop(G0), {So, G2} = pop(G1), {Da, G3} = pop(G2),
    {M1, G4} = var(G3),
    cerl:c_let([M1], call_op(memory_init_at,
                             [G0#g.inst, G0#g.mut, cerl:abstract(D),
                              cerl:abstract(M), Da, So, N, cerl:abstract(32)]),
               seq(Rest, G4#g{mut = M1}, Exit));

instr({data_drop, D}, Rest, G0, Exit) ->
    {M1, G1} = var(G0),
    cerl:c_let([M1], call_op(data_drop_at,
                             [G0#g.inst, G0#g.mut, cerl:abstract(D)]),
               seq(Rest, G1#g{mut = M1}, Exit));

instr({global_get, I}, Rest, G0, Exit) ->
    {V, G} = var(G0),
    cerl:c_let([V], call_op(global_at, [G0#g.mut, cerl:abstract(I)]),
               seq(Rest, push(V, G), Exit));

instr({global_set, I}, Rest, G0, Exit) ->
    {Val, G1} = pop(G0),
    {M1, G2} = var(G1),
    cerl:c_let([M1], call_op(set_global_at,
                             [G0#g.inst, G0#g.mut, cerl:abstract(I), Val]),
               seq(Rest, G2#g{mut = M1}, Exit));

%% A cell holds the value outside `#mut{}', so a write leaves the state as it
%% was. `pop/1' gives the signed form, the one an importer of the cell reads.
instr({global_get_ref, I}, Rest, G0, Exit) ->
    {V, G} = var(G0),
    cerl:c_let([V], call_op(global_ref_at, [G0#g.mut, cerl:abstract(I)]),
               seq(Rest, push(V, G), Exit));

instr({global_set_ref, I}, Rest, G0, Exit) ->
    {Val, G1} = pop(G0),
    cerl:c_seq(call_op(set_global_ref_at, [G0#g.mut, cerl:abstract(I), Val]),
               seq(Rest, G1, Exit));

%% A slot is a word of the instance's counter array, written in place as
%% memory is, so a write leaves `#mut{}' as it was and takes no checkpoint: a
%% trap, a host call and the end of the call all read the word itself. The
%% word holds the signed form, which is what `pop/1' gives.
instr({global_get_slot, Ix}, Rest, G0, Exit) ->
    {V, G} = var(G0),
    cerl:c_let([V], atomic(get, [counters(G0), cerl:abstract(Ix)]),
               seq(Rest, push(V, G), Exit));

instr({global_set_slot, Ix}, Rest, G0, Exit) ->
    {Val, G1} = pop(G0),
    cerl:c_seq(atomic(put, [counters(G0), cerl:abstract(Ix), Val]),
               seq(Rest, G1, Exit));

%%% ------------------------------------------------------------------ calls ---
%%
%% A callee compiled alongside this function is a *local* apply, because BeamAsm
%% compiles a remote call by setting up an export entry in a register and a
%% local one is direct. Anything else crosses back into the interpreter through
%% `wasm_exec:call_out/5', priced at 37.4 to 43.4 ns against the interpreter's
%% own 43.5 to 44.7 for the same call.


instr({call, F}, Rest, #g{sigs = Sigs} = G0, Exit) ->
    {NP, NR} = maps:get(F, Sigs),
    {Raw, G1} = take_raw(NP, G0),
    {Rs, G1a} = vars(NR, G1),
    Callee = callee(F, G0),
    %% A function of the unit or of a peer takes its i32 arguments `u32' and
    %% gives its i32 results `u32'; anything else takes and gives `canon'.
    {Args, G2} =
        case Callee of
            {_, _, _, _, {PFlags, RFlags}} ->
                {as_slots(Raw, PFlags, G0), mark_flagged(Rs, RFlags, G1a)};
            none ->
                {[canon(V, G0) || V <- Raw], G1a}
        end,
    Stack = lists:reverse(Rs) ++ G1#g.stack,
    Call =
        case Callee of
            {Where, Pos, stateful, Cycle, _} ->
                %% Only a stateful caller reaches here: `classify/1' never
                %% lets a calls-only function call a stateful one.
                {M1, G3} = var(G2),
                cerl:c_case(
                  call_to(Where, Pos, NP + 3, [G0#g.inst, G0#g.mut,
                                               left(G0, Cycle) | Args]),
                  [cerl:c_clause([cerl:c_tuple([results_pat(Rs), M1])],
                                 seq(Rest, G3#g{mut = M1, stack = Stack},
                                     Exit))]);
            {Where, Pos, Shape, Cycle, _} ->
                %% A pure or calls-only callee returns its results and no
                %% state, so the caller's own state, if it has any, passes
                %% straight through.
                Extra = case Shape of
                            pure -> [];
                            calls_only -> [left(G0, Cycle)]
                        end,
                cerl:c_case(call_to(Where, Pos, NP + length(Extra),
                                    Extra ++ Args),
                            [cerl:c_clause([results_pat(Rs)],
                                           seq(Rest, G2#g{stack = Stack},
                                               Exit))]);
            none ->
                %% The interpreter, or a unit `Elsewhere' names, through
                %% `wasm_exec', which answers `{Results, Mut}' with the
                %% results a list.
                {M1, G3} = var(G2),
                cerl:c_case(outward(F, Args, G0),
                            [cerl:c_clause([cerl:c_tuple([list_pat(Rs), M1])],
                                           seq(Rest,
                                               G3#g{mut = M1, stack = Stack},
                                               Exit))])
        end,
    %% A call that can close a cycle checks the depth, so a runaway recursion
    %% raises what `enter/5' raises instead of growing the Erlang stack until
    %% the process runs out of heap. A call that leaves the group is checked
    %% too: it is a crossing, and one comparison is nothing beside it. The
    %% cycles are the group's, so a recursion through two units counts.
    case Callee of
        {_, _, _, Other, _} when Other =/= G0#g.cycle -> Call;
        {_, _, pure, _, _} -> Call;
        _ -> depth_checked(G0, Call)
    end;

instr({return_call_indirect, T, Table}, _, G, _) ->
    {NP, _} = maps:get(T, G#g.tsigs),
    {I, G1} = pop(G),
    {Args, _} = take(NP, G1),
    call_op(tail_target, [G#g.inst, G#g.mut, cerl:abstract(T),
                          cerl:abstract(Table), I, cerl:make_list(Args)]);

instr({call_indirect, TypeIdx, TableIdx}, Rest,
      #g{tsigs = TSigs, disp = Disp} = G0, Exit) ->
    Sh = maps:get(TypeIdx, TSigs),
    case maps:find(Sh, Disp) of
        {ok, Info} ->
            indirect_local(TypeIdx, TableIdx, Sh, Info, Rest, G0, Exit);
        error -> indirect_crossing(TypeIdx, TableIdx, Sh, Rest, G0, Exit)
    end;

%%% ---------------------------------------------------------------- numeric ---

instr(Op, Rest, G, Exit) when is_atom(Op) ->
    case lists:member(Op, ?UNOPS) of
        true -> emit1(Op, Rest, G, Exit);
        false ->
            true = lists:member(Op, ?BINOPS) orelse throw({unsupported, Op}),
            emit2(Op, Rest, G, Exit)
    end;
instr(I, _Rest, _G, _Exit) ->
    throw({unsupported, I}).

%% A `call_indirect' with no function of the unit to reach: every target goes
%% through `wasm_exec:indirect_out/9'.
indirect_crossing(TypeIdx, TableIdx, {NP, NR}, Rest,
                  #g{mod = Mod, gen = Stamp} = G0, Exit) ->
    %% The table index is on top, above the arguments.
    {I, G1} = pop(G0),
    {Args, G2} = take(NP, G1),
    %% The head of the chain, as a literal, so that a target compiled alongside
    %% the caller is a call into generated code rather than a crossing back into
    %% the interpreter. Passed rather than looked up: which module
    %% this is was decided at generation time, and a bytecode dispatch loop
    %% reaches this often enough that an `atomics` read to rediscover it would
    %% be part of the cost being removed.
    Call = call_op(indirect_out,
                   [G0#g.inst, G0#g.mut, cerl:abstract(TypeIdx),
                    cerl:abstract(TableIdx), I, cerl:make_list(Args),
                    absolute(G0), cerl:c_atom(Mod), cerl:abstract(Stamp)]),
    {Rs, G3} = vars(NR, G2),
    {M1, G4} = var(G3),
    Clause = cerl:c_clause([cerl:c_tuple([list_pat(Rs), M1])],
                           seq(Rest, G4#g{mut = M1,
                                          stack = lists:reverse(Rs) ++ G2#g.stack},
                               Exit)),
    depth_checked(G0, cerl:c_case(Call, [Clause])).

%% A static table's slots as this call sees them: the unit function in each
%% slot whose type is exactly the call's, or `none'. `none' covers every case
%% this cannot settle once and for all (an empty slot, another type, a
%% subtype, a function outside the unit) and sends the call to
%% `indirect_out/9', which traps or calls exactly as the interpreter does.
%% `none' when the table is not static or no slot holds a candidate.
static_slots(TypeIdx, TableIdx, Cands, TSigs) ->
    case {maps:find({table, TableIdx}, TSigs),
          maps:find({canon, TypeIdx}, TSigs)} of
        {{ok, Contents}, {ok, Want}} ->
            Ok = maps:from_list([{Idx, true}
                                 || {Idx, _, _, _, _, C, _} <- Cands,
                                    C =:= Want]),
            Slots = [case is_map_key(F, Ok) of true -> F; false -> none end
                     || F <- tuple_to_list(Contents)],
            case lists:all(fun(X) -> X =:= none end, Slots) of
                true -> none;
                false -> list_to_tuple(Slots)
            end;
        _ ->
            none
    end.

%% A `call_indirect' whose signature some function of the unit has. The target
%% is resolved by `wasm_exec:indirect_index_checked/5', which traps as the
%% interpreter does; a target in this instance goes to the dispatcher for the
%% signature, `dispatch_fn/4'. A foreign target is already type-checked.
%%
%% Both answer `{R1, ..., Rn, Mut}', a tuple, which the OTP note on
%% multi-value joins asks for (`docs/compiled-tier-internals.md', "Values a
%% multi-value `let` must not leave unused"), with each i32 result in the form
%% the dispatcher gives it.
indirect_local(TypeIdx, TableIdx, {NP, NR}, {Name, AF, RF, Cands}, Rest,
               #g{mod = Mod, gen = Stamp, inst = Inst, mut = Mut} = G0, Exit) ->
    {RawI, G1} = pop_raw(G0),
    I = canon(RawI, G0),
    {Raw, G2} = take_raw(NP, G1),
    {Fv, G3} = var(G2),
    {Rs, G4} = vars(NR, G3),
    {M1, G5} = var(G4),
    {Xs, G6} = vars(NR, G5),
    {M2, G7} = var(G6),
    Target = cerl:c_var('ForeignTarget'),
    Args = cerl:make_list([canon(V, G0) || V <- Raw]),
    {Index, Miss} =
        case static_slots(TypeIdx, TableIdx, Cands, G0#g.tsigs) of
            none ->
                {call_op(indirect_index_checked,
                        [cerl:abstract(TypeIdx), cerl:abstract(TableIdx), I,
                         Inst, Mut]),
                 call_op(foreign_out, [Inst, Mut, Target, Args, absolute(G0)])};
            Slots ->
                %% The slot's function, read from a literal: no lookup, no
                %% type check at run time, both done when this was generated.
                Iv = cerl:c_var('Ix'),
                InRange = bif('<', [Iv, cerl:abstract(tuple_size(Slots))]),
                Slot = bif(element, [bif('+', [Iv, cerl:abstract(1)]),
                                     cerl:abstract(Slots)]),
                {cerl:c_let([Iv], u32(RawI, G0),
                           cerl:c_case(InRange,
                                       [cerl:c_clause([cerl:abstract(true)],
                                                      Slot),
                                        cerl:c_clause([cerl:abstract(false)],
                                                      cerl:abstract(none))])),
                 call_op(indirect_out,
                         [Inst, Mut, cerl:abstract(TypeIdx),
                          cerl:abstract(TableIdx), I, Args, absolute(G0),
                          cerl:c_atom(Mod), cerl:abstract(Stamp)])}
        end,
    Local = cerl:c_apply(cerl:c_fname(Name, 4 + NP),
                         [Inst, Mut, bif('-', [G0#g.d, cerl:abstract(1)]), Fv
                          | as_slots(Raw, AF, G0)]),
    Foreign =
        cerl:c_case(
          Miss,
          [cerl:c_clause([cerl:c_tuple([list_pat(Xs), M2])],
                         cerl:c_tuple(as_slots(Xs, RF, G0) ++ [M2]))]),
    Call = cerl:c_case(Index,
                       [cerl:c_clause([Fv], bif(is_integer, [Fv]), Local),
                        cerl:c_clause([Target], Foreign)]),
    G8 = mark_flagged(Rs, RF, G7),
    Stack = lists:reverse(Rs) ++ G2#g.stack,
    Clause = cerl:c_clause([cerl:c_tuple(Rs ++ [M1])],
                           seq(Rest, G8#g{mut = M1, stack = Stack}, Exit)),
    depth_checked(G0, cerl:c_case(Call, [Clause])).

%% The dispatchers a unit needs: one per signature `{NParams, NResults}' that
%% some `call_indirect' of the unit uses and some function of the unit has.
%% Out of line and shared by every site of that signature, as the memory miss
%% path is, because QuickJS has hundreds of functions of one signature and a
%% `case' over all of them at every site would multiply its code.
%%
%% Each maps the signature to `{Name, ArgForms, ResultForms, Candidates}'. A
%% value travels `u32' through the dispatcher where every candidate holds it
%% so (it is an i32 for all of them) and `canon' otherwise.
%%
%% A peer's function, one of another unit of the group, is a candidate as
%% well, reached by a remote call in its own convention: `Where' is `local'
%% or the peer's module.
dispatchers(Unit, Known, Peers, Sigs, TSigs) ->
    Used = indirect_sigs(Unit, TSigs),
    Mine = [{Idx, Pos, Shape, PF, RF, canon_of(F), local}
            || {Pos, Idx, F, _} <- Unit,
               {_, Shape, _, {PF, RF}} <- [maps:get(Idx, Known)]],
    Theirs = [{Idx, Pos, Shape, PF, RF, Canon, Mod}
              || {Idx, {Mod, Pos, Shape, _, {PF, RF}, Canon}}
                     <- lists:sort(maps:to_list(Peers))],
    maps:from_list(
      [{Sh, {dispatch_name(NR), all_true(PFs), all_true(RFs), Cands}}
       || {_NP, NR} = Sh <- Used, NR =< ?MAX_DISPATCH_RESULTS,
          Cands <- [[C || {Idx, _, _, _, _, _, _} = C <- Mine ++ Theirs,
                          maps:get(Idx, Sigs) =:= Sh]],
          Cands =/= [],
          PFs <- [[PF || {_, _, _, PF, _, _, _} <- Cands]],
          RFs <- [[RF || {_, _, _, _, RF, _, _} <- Cands]]]).

%% The signatures a unit's `call_indirect's use.
indirect_sigs(Unit, TSigs) ->
    lists:usort(
      fold([IR || {_, _, _, IR} <- Unit],
           fun({call_indirect, T, _}, Acc) -> [maps:get(T, TSigs) | Acc];
              (_, Acc) -> Acc
           end, [])).

%% A function's canonical type, or `undefined' for a hand-made `#fn{}'.
canon_of(#fn{type = {Canon, _, _}}) -> Canon;
canon_of(_) -> undefined.

%% Position by position, true where every list is.
all_true([L | Ls]) ->
    lists:foldl(fun(X, Acc) -> [A andalso B || {A, B} <- lists:zip(X, Acc)] end,
                L, Ls).

%% `F(Inst, Mut, Left, FuncIdx, A1, ..., An) -> {R1, ..., Rm, Mut}'. `Left' is
%% the callee's frames left, already counted down by the site. A function of
%% the unit is a local call in its own convention; any other function of this
%% instance (another shard, one the compiler refused) goes through
%% `wasm_exec:call_out/7', which is where it went before.
dispatch_fn({NP, NR}, {Name, AF, RF, Cands}, Mod, Stamp) ->
    Inst = cerl:c_var(0), Mut = cerl:c_var(1), L = cerl:c_var(2),
    F = cerl:c_var(3),
    Args = [cerl:c_var(N) || N <- lists:seq(4, 3 + NP)],
    Rs = [cerl:c_var(N) || N <- lists:seq(4 + NP, 3 + NP + NR)],
    M1 = cerl:c_var(4 + NP + NR),
    %% Into a candidate's own form: masked where the dispatcher holds a value
    %% `canon' and the candidate takes it `u32'.
    In = fun(PF) ->
                 [case {A, P} of
                      {false, true} -> mask32(V);
                      _ -> V
                  end || {V, A, P} <- lists:zip3(Args, AF, PF)]
         end,
    %% Out of it: made `canon' where the candidate gives `u32' and the
    %% dispatcher answers `canon'.
    Out = fun(CRF) ->
                  [case {C, D} of
                       {true, false} -> signed(R);
                       _ -> R
                   end || {R, C, D} <- lists:zip3(Rs, CRF, RF)]
          end,
    Pat = results_pat(Rs),
    Clause =
        fun({Idx, Pos, Shape, PF, CRF, _Canon, Where}) ->
                Apply = fun(As) ->
                                call_to(Where, Pos, arity_of(NP, Shape), As)
                        end,
                Body =
                    case Shape of
                        pure ->
                            cerl:c_case(Apply(In(PF)),
                                        [cerl:c_clause(
                                           [Pat],
                                           cerl:c_tuple(Out(CRF) ++ [Mut]))]);
                        calls_only ->
                            cerl:c_case(Apply([L | In(PF)]),
                                        [cerl:c_clause(
                                           [Pat],
                                           cerl:c_tuple(Out(CRF) ++ [Mut]))]);
                        stateful ->
                            cerl:c_case(Apply([Inst, Mut, L | In(PF)]),
                                        [cerl:c_clause(
                                           [cerl:c_tuple([Pat, M1])],
                                           cerl:c_tuple(Out(CRF) ++ [M1]))])
                    end,
                cerl:c_clause([cerl:abstract(Idx)], Body)
        end,
    Canon = [case A of true -> signed(V); false -> V end
             || {V, A} <- lists:zip(Args, AF)],
    Depth = bif('-', [call_op(max_depth, [Inst]), L]),
    Other =
        cerl:c_clause(
          [cerl:c_var('_Other')],
          cerl:c_case(call_op(call_out, [Inst, Mut, F, cerl:make_list(Canon),
                                         Depth, cerl:c_atom(Mod),
                                         cerl:abstract(Stamp)]),
                      [cerl:c_clause([cerl:c_tuple([list_pat(Rs), M1])],
                                     cerl:c_tuple(
                                       [case D of
                                            true -> mask32(R);
                                            false -> R
                                        end || {R, D} <- lists:zip(Rs, RF)]
                                       ++ [M1]))])),
    {cerl:c_fname(Name, 4 + NP),
     cerl:c_fun([Inst, Mut, L, F | Args],
                cerl:c_case(F, [Clause(C) || C <- Cands] ++ [Other]))}.

%% A dispatcher's name. The parameter count is in its arity, so the result
%% count is all the name has to tell apart, and these are literal atoms:
%% nothing is created at run time.
dispatch_name(0) -> wasm_i_0;
dispatch_name(1) -> wasm_i_1;
dispatch_name(2) -> wasm_i_2;
dispatch_name(3) -> wasm_i_3;
dispatch_name(4) -> wasm_i_4;
dispatch_name(5) -> wasm_i_5;
dispatch_name(6) -> wasm_i_6;
dispatch_name(7) -> wasm_i_7.

emit1(Op, Rest, G0, Exit) ->
    case unop32(Op) of
        false ->
            {A, G1} = pop(G0),
            {V, G2} = var(G1),
            cerl:c_let([V], unop(Op, A), seq(Rest, push(V, G2), Exit));
        {Expr, Gives} ->
            {A, G1} = pop_raw(G0),
            {V, G2} = var(G1),
            G3 = case Gives of u32 -> mark(V, G2); canon -> G2 end,
            cerl:c_let([V], Expr(A, G0),
                       seq(Rest, push(V, bound(Op, V, G3)), Exit))
    end.

unop(Op, A) ->
    case inline1(Op) of
        false -> call_op(op1, [cerl:c_atom(Op), A]);
        Expr -> Expr(A)
    end.

emit2(Op, Rest, G0, Exit) ->
    case binop32(Op) of
        false -> emit2_canon(Op, Rest, G0, Exit);
        Expr ->
            {B, G1} = pop_raw(G0), {A, G2} = pop_raw(G1),
            {V, G3} = var(G2),
            cerl:c_let([V], Expr(A, B, G0),
                       seq(Rest, push(V, mark(V, G3)), Exit))
    end.

emit2_canon(Op, Rest, G0, Exit) ->
    {B, G1} = pop(G0), {A, G2} = pop(G1),
    {V, G3} = var(G2),
    %% A second name, for an operation that has to look at its own result before
    %% it can finish. Allocated here because this is where the counter lives.
    {W, G4} = var(G3),
    Expr = case fits_immediate(Op, A, B, G0) of
               true -> unbounded(Op, A, B);
               false -> binop(Op, A, B, W)
           end,
    cerl:c_let([V], Expr, seq(Rest, push(V, G4), Exit)).

%% A product or a left shift whose result is known here to fit an immediate,
%% because each operand is a constant or was widened from an i32. It is in
%% range as it is, and is neither wrapped nor tested: `wrap(64, _)' on it was
%% a mask and a fold with bignum literals, which the compiler removed only
%% where its own type pass could see the operands' range, and `wrap_small/2''s
%% test would stay in the code. A bound that is too wide only picks the
%% slower form; one that is too narrow would be wrong, so `bound_of/2' answers
%% a magnitude and nothing it cannot prove.
fits_immediate(i64_mul, A, B, G) ->
    case {bound_of(A, G), bound_of(B, G)} of
        {{ok, X}, {ok, Y}} -> X * Y =< ?SMALL;
        _ -> false
    end;
fits_immediate(i64_shl, A, B, G) ->
    case {bound_of(A, G), cerl:is_c_int(B)} of
        {{ok, X}, true} -> X bsl (cerl:concrete(B) band 63) =< ?SMALL;
        _ -> false
    end;
fits_immediate(_, _, _, _) ->
    false.

unbounded(i64_mul, A, B) -> bif('*', [A, B]);
unbounded(i64_shl, A, B) -> bif('bsl', [A, shamt(64, B)]).

%% The largest magnitude an operand can have, when it is known here.
bound_of(E, #g{bounds = Bs}) ->
    case cerl:type(E) of
        literal ->
            case cerl:concrete(E) of
                N when is_integer(N) -> {ok, abs(N)};
                _ -> error
            end;
        var -> maps:find(cerl:var_name(E), Bs);
        _ -> error
    end.

%% `i64.extend_i32_u' is `band 16#FFFFFFFF', which the compiler bounds too.
bound(i64_extend_i32_u, V, #g{bounds = Bs} = G) ->
    G#g{bounds = Bs#{cerl:var_name(V) => 16#FFFFFFFF}};
bound(_, _V, G) ->
    G.

%%% ------------------------------------------------------ inline arithmetic ---
%%
%% f64 arithmetic and comparison, inline when both operands are floats of a
%% size whose result cannot overflow; everything else (NaN and the
%% infinities, which are atoms and tuples, never floats, and the operands
%% near the top of the range) goes to `wasm_exec:op2/3' as before.
%%
%% Inline the answer is `wasm_num_float''s, by construction: on two floats its
%% `add', `sub' and `mul' compute this same `A op B', `divide' computes
%% `A / B' once the divisor is not zero, and the comparisons decide on `<',
%% `>' and neither, which on two floats are `<', `>' and `=='. The bounds only
%% keep the BEAM's `badarith' on overflow out of reach:
%%
%%   add, sub  both below 2^1022, so the sum stays below the largest double
%%   mul       both below 2^511, so the product stays below 2^1022
%%   div       a divisor of at least 1.0, so the quotient is no larger than
%%             the dividend, which is finite
%%
%% Inside a function the BEAM keeps such floats unboxed, which is most of
%% what calling the helper cost.
-define(F1022, 4.49423283715579e307).
-define(F511, 6.703903964971299e153).

f64_op(f64_add) -> {'+', add};
f64_op(f64_sub) -> {'-', add};
f64_op(f64_mul) -> {'*', mul};
f64_op(f64_div) -> {'/', 'div'};
f64_op(f64_eq) -> {'==', cmp};
f64_op(f64_ne) -> {'/=', cmp};
f64_op(f64_lt) -> {'<', cmp};
f64_op(f64_gt) -> {'>', cmp};
f64_op(f64_le) -> {'=<', cmp};
f64_op(f64_ge) -> {'>=', cmp};
f64_op(_) -> false.

f64_inline(Op, Erl, Guard, A, B) ->
    Floats = [bif(is_float, [A]), bif(is_float, [B])],
    Below = fun(X, Bound) ->
                    bif('<', [bif(abs, [X]), cerl:abstract(Bound)])
            end,
    Test = case Guard of
               add -> Floats ++ [Below(A, ?F1022), Below(B, ?F1022)];
               mul -> Floats ++ [Below(A, ?F511), Below(B, ?F511)];
               'div' ->
                   Floats ++ [bif('>=', [bif(abs, [B]), cerl:abstract(1.0)])];
               cmp -> Floats
           end,
    Inline = case Guard of
                 cmp -> test(Erl, A, B);
                 _ -> bif(Erl, [A, B])
             end,
    %% A guard, so an operand that is not a float makes it false rather than
    %% raising.
    cerl:c_case(cerl:c_values([]),
                [cerl:c_clause([], conj(Test), Inline),
                 cerl:c_clause([], call_op(op2, [cerl:c_atom(Op), A, B]))]).
%%
%% The i32 operations on `u32' values (see `u32/2'). Each takes its operands in
%% whichever form they arrive, converts what it must, and gives a `u32' result:
%% wrapping is one `band', which also tells the compiler the result's range.
%% A comparison gives 0 or 1, the same in both forms.
binop32(i32_add) -> arith32('+');
binop32(i32_sub) -> arith32('-');
binop32(i32_mul) -> arith32('*');
binop32(i32_and) -> bits32('band');
binop32(i32_or) -> bits32('bor');
binop32(i32_xor) -> bits32('bxor');
binop32(i32_shl) ->
    fun(A, B, G) ->
            mask32(bif('bsl', [u32(A, G), shamt(32, u32(B, G))]))
    end;
binop32(i32_shr_u) ->
    fun(A, B, G) -> bif('bsr', [u32(A, G), shamt(32, u32(B, G))]) end;
%% An arithmetic shift reads the sign, so its operand is made `canon' first.
binop32(i32_shr_s) ->
    fun(A, B, G) ->
            mask32(bif('bsr', [canon(A, G), shamt(32, u32(B, G))]))
    end;
binop32(Op) ->
    case cmp(Op) of
        {Erl, 32} -> fun(A, B, G) -> test(Erl, u32(A, G), u32(B, G)) end;
        {Erl, signed} ->
            case lists:member(Op, [i32_eq, i32_ne, i32_lt_s, i32_le_s,
                                   i32_gt_s, i32_ge_s]) of
                false -> false;
                %% Equality holds in `u32' as it does in `canon'.
                true when Op =:= i32_eq; Op =:= i32_ne ->
                    fun(A, B, G) -> test(Erl, u32(A, G), u32(B, G)) end;
                %% Flipping the top bit maps signed order onto unsigned
                %% order, so a signed comparison is two `bxor's away.
                true ->
                    fun(A, B, G) ->
                            test(Erl, flip32(u32(A, G)), flip32(u32(B, G)))
                    end
            end;
        _ -> false
    end.

arith32(Erl) -> fun(A, B, G) -> mask32(bif(Erl, [u32(A, G), u32(B, G)])) end.
bits32(Erl) -> fun(A, B, G) -> bif(Erl, [u32(A, G), u32(B, G)]) end.
mask32(E) -> bif('band', [E, cerl:abstract(?W32)]).
flip32(E) -> bif('bxor', [E, cerl:abstract(?S32)]).

%% The unary operations that touch an i32, with the form each result is in.
%% An i64 or a float result is `canon', as everything that is not i32 is.
unop32(i32_eqz) ->
    %% Zero is zero in either form, so the operand is not converted.
    {fun(A, _) -> test('=:=', A, cerl:abstract(0)) end, u32};
unop32(i32_wrap_i64) -> {fun(A, G) -> mask32(canon(A, G)) end, u32};
unop32(i64_extend_i32_u) -> {fun(A, G) -> u32(A, G) end, canon};
unop32(i64_extend_i32_s) -> {fun(A, G) -> canon(A, G) end, canon};
unop32(f64_convert_i32_u) ->
    {fun(A, G) -> bif(float, [u32(A, G)]) end, canon};
unop32(f64_convert_i32_s) ->
    {fun(A, G) -> bif(float, [canon(A, G)]) end, canon};
unop32(_) -> false.

%%
%% Routing *every* operation through `wasm_exec:op2/3' is what makes compiled
%% and interpreted arithmetic provably identical, and it costs a remote call per
%% operation: `bench/cross/loop.wasm' came out at 30.5 ns/iteration against the
%% interpreter's 68.2, where the spike that inlined its arithmetic managed 2.59.
%%
%% So the *total* operations are inlined and the rest still go through
%% `wasm_exec'. Total means it cannot trap and cannot depend on a representation
%% decision: addition wraps, division does not. Division, remainder and every
%% conversion keep the single implementation, which is where the semantics are
%% actually difficult.
%%
%% Values are held signed, exactly as the interpreter holds them, so wrapping is
%% masking to width and then flipping and subtracting the sign bit: three BIFs
%% and no test, where a comparison would branch.
binop(Op, A, B, W) ->
    case f64_op(Op) of
        false -> binop_int(Op, A, B, W);
        {Erl, Guard} -> f64_inline(Op, Erl, Guard, A, B)
    end.

binop_int(Op, A, B, W) ->
    case inline_w(Op) of
        false ->
            case inline(Op) of
                false -> call_op(op2, [cerl:c_atom(Op), A, B]);
                Expr -> Expr(A, B)
            end;
        Expr -> Expr(A, B, W)
    end.


%% The i32 and i64 constants are defined at the top of the module.

%% The four integer-to-f64 conversions, which are *total*: every i32 and i64
%% has a nearest-representable f64, so none of them can produce a NaN or an
%% infinity and none needs `wasm_num_float'. `round_to(64, F)' is the identity,
%% so the signed pair is `float/1' and the unsigned pair is `float/1' of the
%% value masked to its width, which is exactly what `wasm_num:to_u32/1' and
%% `to_u64/1' compute on a value held signed.
%%
%% These four and not the rest of the float set, because these are the ones the
%% profile named: `f64_convert_i32_u' alone keeps 55% of QuickJS's remaining
%% interpreted calls out of compiled code. It matters that they are inlined
%% rather than called: the BEAM keeps a float unboxed inside a function and
%% boxes it at a call boundary, so routing these through `wasm_exec:op1/2'
%% would allocate on every conversion in the hottest function of the module.
%%
%% f32 is deliberately not here. Every f32 result has to be rounded to single
%% precision, which Erlang has no native way to do, so those stay in
%% `wasm_num_float' where the one implementation lives.
%% The four unary operations a real workload actually spends its time in.
%%
%% Measured, not guessed: a compiled QuickJS run leaves generated code
%% 1,317,284 times for `wasm_exec:op1/2` and for almost nothing else --
%% `check_depth/2`, the next one down, is 23,085 -- and four operations are the
%% whole of it: `i32_eqz` 581,201, `i32_wrap_i64` 521,684,
%% `i64_extend_i32_u` 154,285, `i64_eqz` 60,031. Every one is pure arithmetic
%% with no trap and no state, and every one was a cross-module call.
%%
%% Each is the interpreter's own definition written in Core rather than a second
%% spelling of it: `wasm_num:wrap_s32/1` is `wrap(32, _)`, `wasm_num:to_u32/1`
%% over the i32 domain is `uns(32, _)`, and `i64.extend_i32_s` is the identity
%% because an i32 is already held signed.
inline1(i32_eqz) -> fun(A) -> test('=:=', A, cerl:abstract(0)) end;
inline1(i64_eqz) -> fun(A) -> test('=:=', A, cerl:abstract(0)) end;
inline1(i32_wrap_i64) -> fun(A) -> wrap(32, A) end;
inline1(i64_extend_i32_u) -> fun(A) -> uns(32, A) end;
inline1(i64_extend_i32_s) -> fun(A) -> A end;
inline1(f64_convert_i32_s) -> fun(A) -> bif(float, [A]) end;
inline1(f64_convert_i64_s) -> fun(A) -> bif(float, [A]) end;
inline1(f64_convert_i32_u) ->
    fun(A) -> bif(float, [bif('band', [A, cerl:abstract(?W32)])]) end;
inline1(f64_convert_i64_u) ->
    fun(A) -> bif(float, [bif('band', [A, cerl:abstract(?W64)])]) end;
inline1(_) -> false.

inline(i32_add) -> fun(A, B) -> wrap(32, bif('+', [A, B])) end;
inline(i32_sub) -> fun(A, B) -> wrap(32, bif('-', [A, B])) end;
inline(i32_mul) -> fun(A, B) -> wrap(32, bif('*', [A, B])) end;
inline(i64_add) -> fun(A, B) -> wrap(64, bif('+', [A, B])) end;
inline(i64_sub) -> fun(A, B) -> wrap(64, bif('-', [A, B])) end;
%% Bitwise operations on signed two's-complement values are the same bits, so
%% `and', `or' and `xor' need no wrapping at all.
inline(i32_and) -> fun(A, B) -> bif('band', [A, B]) end;
inline(i32_or)  -> fun(A, B) -> bif('bor', [A, B]) end;
inline(i32_xor) -> fun(A, B) -> bif('bxor', [A, B]) end;
inline(i64_and) -> fun(A, B) -> bif('band', [A, B]) end;
inline(i64_or)  -> fun(A, B) -> bif('bor', [A, B]) end;
inline(i64_xor) -> fun(A, B) -> bif('bxor', [A, B]) end;
%% A shift count is taken modulo the width, which the specification requires and
%% which also keeps `bsl' from building an enormous bignum.
inline(i32_shl) -> fun(A, B) -> wrap(32, bif('bsl', [A, shamt(32, B)])) end;
inline(i32_shr_s) -> fun(A, B) -> bif('bsr', [A, shamt(32, B)]) end;
inline(i64_shr_s) -> fun(A, B) -> bif('bsr', [A, shamt(64, B)]) end;
%% Wrapped, unlike `shr_s`: this shifts the *unsigned* reinterpretation, and a
%% value is only back in the signed range once the shift has actually moved the
%% top bit down. A masked count of zero leaves it where it was, so
%% `i32.shr_u(-1, 32)` answered 4294967295 where the specification and
%% `wasm_exec:i32_binop/3` both say -1. Every nonzero count happened to be
%% right, which is why nothing caught it until the conformance suite ran
%% through generated code.
inline(i32_shr_u) -> fun(A, B) -> wrap(32, bif('bsr', [uns(32, A), shamt(32, B)])) end;
%% Shifted right by a constant from 1 to 63, an unsigned 64-bit value is below
%% 2^63 and so already in the signed range: nothing to wrap. A guest JIT shifts
%% by constants at nearly every step.
%%
%% By a constant of 5 or more the signed value is shifted as it is and the
%% bits the sign filled in are masked off. The mask has at most 59 bits, an
%% immediate, where masking first takes 2^64-1 and makes a bignum of every
%% negative value and bignum work of every other. No test of the sign: a case
%% on it was measured and lost to the mask (`test/audit/ATTEMPTS.md',
%% "Avoiding `uns(64, _)` in `i64.shr_u`"), so a count below 5, or one not
%% known here, keeps the mask.
inline(i64_shr_u) ->
    fun(A, B) ->
            Shifted = bif('bsr', [uns(64, A), shamt(64, B)]),
            case cerl:is_literal(B) andalso is_integer(cerl:concrete(B)) of
                true ->
                    case cerl:concrete(B) band 63 of
                        0 -> wrap(64, Shifted);
                        S when S < 5 -> Shifted;
                        S -> bif('band', [bif('bsr', [A, cerl:abstract(S)]),
                                          cerl:abstract((1 bsl (64 - S)) - 1)])
                    end;
                false ->
                    wrap(64, Shifted)
            end
    end;
inline(Op) -> relop(Op).

%% A comparison yields the integer 1 or 0, not a boolean. Unsigned comparisons
%% reinterpret both operands first, which is the whole difference between the
%% signed and unsigned forms.
relop(Op) ->
    case cmp(Op) of
        false -> false;
        {Erl, signed} -> fun(A, B) -> test(Erl, A, B) end;
        {Erl, 32} -> fun(A, B) -> test(Erl, uns(32, A), uns(32, B)) end;
        {Erl, 64} -> fun(A, B) -> unsigned64(Erl, A, B) end
    end.

%% An unsigned comparison of two i64s, which are held signed. Two values of
%% one sign are in the same order either way; of two of different signs the
%% negative one is the larger. Masking both with 2^64-1 instead, a literal past
%% the 60 bits of an immediate, made the comparison bignum work however small
%% the values. An operand here is a variable or a literal, so naming it twice
%% evaluates nothing twice.
unsigned64(Erl, A, B) ->
    Na = bif('<', [A, cerl:abstract(0)]),
    Nb = bif('<', [B, cerl:abstract(0)]),
    %% With different signs, `A' is the smaller when `B' is the negative one.
    Differ = case Erl of
                 '<' -> Nb;
                 '=<' -> Nb;
                 '>' -> Na;
                 '>=' -> Na
             end,
    cerl:c_case(bif('=:=', [Na, Nb]),
                [cerl:c_clause([cerl:abstract(true)], test(Erl, A, B)),
                 cerl:c_clause([cerl:abstract(false)],
                               cerl:c_case(Differ,
                                           [cerl:c_clause([cerl:abstract(true)],
                                                          cerl:abstract(1)),
                                            cerl:c_clause([cerl:abstract(false)],
                                                          cerl:abstract(0))]))]).

cmp(i32_eq) -> {'=:=', signed};   cmp(i64_eq) -> {'=:=', signed};
cmp(i32_ne) -> {'=/=', signed};   cmp(i64_ne) -> {'=/=', signed};
cmp(i32_lt_s) -> {'<', signed};   cmp(i64_lt_s) -> {'<', signed};
cmp(i32_le_s) -> {'=<', signed};  cmp(i64_le_s) -> {'=<', signed};
cmp(i32_gt_s) -> {'>', signed};   cmp(i64_gt_s) -> {'>', signed};
cmp(i32_ge_s) -> {'>=', signed};  cmp(i64_ge_s) -> {'>=', signed};
cmp(i32_lt_u) -> {'<', 32};       cmp(i64_lt_u) -> {'<', 64};
cmp(i32_le_u) -> {'=<', 32};      cmp(i64_le_u) -> {'=<', 64};
cmp(i32_gt_u) -> {'>', 32};       cmp(i64_gt_u) -> {'>', 64};
cmp(i32_ge_u) -> {'>=', 32};      cmp(i64_ge_u) -> {'>=', 64};
cmp(_) -> false.

test(Erl, A, B) ->
    cerl:c_case(bif(Erl, [A, B]),
                [cerl:c_clause([cerl:abstract(true)], cerl:abstract(1)),
                 cerl:c_clause([cerl:abstract(false)], cerl:abstract(0))]).

%% The operations that are cheaper for looking at their own result.
%%
%% `wrap(64, _)` masks with 2^64-1 and folds with 2^63, and both literals are
%% past the 60 bits a BEAM immediate covers, so the whole expression is bignum
%% arithmetic however small the value is. That is the entire difference between
%% `i32.add` at 1.26 nanoseconds and `i64.add` at 26.40: the i32 constants are
%% immediates and the i64 ones are not.
%%
%% An i64 is always held in `[-2^63, 2^63)` -- that is the invariant every wrap
%% maintains -- so a sum or difference of two of them lands in `(-2^64, 2^64)`
%% and the correction is a comparison and at most one subtraction.
inline_w(i64_add) -> fun(A, B, W) -> wrap_sum(bif('+', [A, B]), W) end;
inline_w(i64_sub) -> fun(A, B, W) -> wrap_sum(bif('-', [A, B]), W) end;
%% A product or a left shift is unbounded, so only the mask can wrap one that
%% overflows. Most of them do not, an index scaled or a size multiplied, and a
%% result that fits an immediate is already in range.
inline_w(i64_mul) -> fun(A, B, W) -> wrap_small(bif('*', [A, B]), W) end;
inline_w(i64_shl) ->
    fun(A, B, W) -> wrap_small(bif('bsl', [A, shamt(64, B)]), W) end;
%% The 32-bit pair is here for a different reason. Its constants are immediates
%% already, so the branch-free `wrap(32, _)` costs nothing to run -- but it
%% tells the compiler nothing either, and since OTP 25 the JIT emits far better
%% code for arithmetic whose range it knows: an addition drops from ten
%% instructions to four and a comparison from eleven to four. A guard is how
%% that range gets stated, and validation has already proved it.
inline_w(i32_add) -> fun(A, B, W) -> wrap_sum32(bif('+', [A, B]), W) end;
inline_w(i32_sub) -> fun(A, B, W) -> wrap_sum32(bif('-', [A, B]), W) end;
inline_w(_) -> false.

wrap_sum32(E, W) ->
    cerl:c_case(
      E,
      [cerl:c_clause([W],
                     bif('and', [bif('>=', [W, cerl:abstract(-?S32)]),
                                 bif('<', [W, cerl:abstract(?S32)])]),
                     W),
       cerl:c_clause([W], bif('>=', [W, cerl:abstract(?S32)]),
                     bif('-', [W, cerl:abstract(?P32)])),
       cerl:c_clause([W], cerl:abstract(true),
                     bif('+', [W, cerl:abstract(?P32)]))]).

wrap_sum(E, W) ->
    cerl:c_case(
      E,
      [%% Small enough to be a BEAM immediate, which is what almost every value
       %% in real code is. This clause exists because the *next* one compares
       %% against 2^63, and a literal that large is itself a bignum: testing
       %% against it cost about 5.5 nanoseconds a comparison, which was most of
       %% what was left after the mask went.
       cerl:c_clause([W], immediate(W), W),
       %% In range but big enough to be a bignum. Correct, and rare.
       cerl:c_clause([W],
                     bif('and', [bif('>=', [W, cerl:abstract(-?S64)]),
                                 bif('<', [W, cerl:abstract(?S64)])]),
                     W),
       cerl:c_clause([W], bif('>=', [W, cerl:abstract(?S64)]),
                     bif('-', [W, cerl:abstract(?P64)])),
       cerl:c_clause([W], cerl:abstract(true),
                     bif('+', [W, cerl:abstract(?P64)]))]).

wrap_small(E, W) ->
    cerl:c_case(E, [cerl:c_clause([W], immediate(W), W),
                    cerl:c_clause([W], cerl:abstract(true), wrap(64, W))]).

%% Whether `W' fits a BEAM immediate. The bounds are the 60-bit immediate range
%% exactly, so the test is register work.
immediate(W) ->
    bif('and', [bif('>=', [W, cerl:abstract(-?SMALL - 1)]),
                bif('=<', [W, cerl:abstract(?SMALL)])]).

wrap(32, E) -> bif('-', [bif('bxor', [bif('band', [E, cerl:abstract(?W32)]),
                                      cerl:abstract(?S32)]),
                         cerl:abstract(?S32)]);
wrap(64, E) -> bif('-', [bif('bxor', [bif('band', [E, cerl:abstract(?W64)]),
                                      cerl:abstract(?S64)]),
                         cerl:abstract(?S64)]).

uns(32, E) -> bif('band', [E, cerl:abstract(?W32)]);
uns(64, E) -> bif('band', [E, cerl:abstract(?W64)]).

shamt(W, E) -> bif('band', [E, cerl:abstract(W - 1)]).

bif(Name, Args) -> cerl:c_call(cerl:c_atom(erlang), cerl:c_atom(Name), Args).

%% Guard tests joined with `and', which a Core guard accepts as a call.
conj([T]) -> T;
conj([T | Ts]) -> bif('and', [T, conj(Ts)]).

%%% ---------------------------------------------------------------- helpers ---

%%% ----------------------------------------------------- i32 representation ---
%%
%% An i32 has two forms in generated code. `canon' is the interpreter's, held
%% signed, and it is what every boundary takes: `wasm_exec', the interpreter,
%% a host, `invoke/6''s callers. `u32' is the same bits held unsigned, in
%% [0, 2^32), which is what an Erlang programmer writes: wrapping an addition
%% is one `band' instead of two comparisons and a branch.
%%
%% Which form a value is in is a property of the Core variable holding it: a
%% variable is `u32' exactly when its name is in `#g.u32'. A literal is always
%% `canon'. Every i32 local and every i32 parameter and result of a function
%% in the unit is held `u32'; everything else is `canon'.
%%
%% `pop/1' and `take/2' answer `canon', so a consumer that knows nothing of
%% this stays right. Only the consumers that want `u32' ask for the raw value.

pop(#g{stack = [V | S]} = G) -> {canon(V, G), G#g{stack = S}}.

pop_raw(#g{stack = [V | S]} = G) -> {V, G#g{stack = S}}.

%% N operands, in call order rather than stack order.
take(N, G0) ->
    {Vs, G} = take_raw(N, G0),
    {[canon(V, G0) || V <- Vs], G}.

take_raw(N, #g{stack = S} = G) ->
    {lists:reverse(lists:sublist(S, N)), G#g{stack = lists:nthtail(N, S)}}.

is_u32(E, #g{u32 = U}) ->
    cerl:is_c_var(E) andalso maps:is_key(cerl:var_name(E), U).

%% The value in `u32' form: a literal is masked now, a `u32' variable is
%% itself, anything else is masked when it runs.
u32(E, G) ->
    case cerl:is_literal(E) of
        true -> cerl:abstract(cerl:concrete(E) band ?W32);
        false ->
            case is_u32(E, G) of
                true -> E;
                false -> bif('band', [E, cerl:abstract(?W32)])
            end
    end.

%% The value in `canon' form. Only a `u32' variable needs work.
canon(E, G) ->
    case is_u32(E, G) of
        true -> signed(E);
        false -> E
    end.

%% A `u32' variable read as the signed value it is.
signed(E) ->
    cerl:c_case(bif('>=', [E, cerl:abstract(?S32)]),
                [cerl:c_clause([cerl:abstract(true)],
                               bif('-', [E, cerl:abstract(?P32)])),
                 cerl:c_clause([cerl:abstract(false)], E)]).

%% `V' now holds a `u32' value.
mark(V, #g{u32 = U} = G) -> G#g{u32 = U#{cerl:var_name(V) => true}}.

%% Which of a list of value types are i32.
i32s(Ts) -> [T =:= i32 || T <- Ts].

mark_flagged(Vs, Flags, G) ->
    lists:foldl(fun({V, true}, Acc) -> mark(V, Acc);
                   (_, Acc) -> Acc
                end, G, lists:zip(Vs, Flags)).

%% Bind `E' to a fresh variable in `u32' form unless it already is one, and go
%% on with `Then(Var, G)'.
%% A literal stays the `canon' literal it is: a literal is never `u32'.
bind_u32(E, G0, Then) ->
    U = u32(E, G0),
    case cerl:is_literal(E) of
        true -> Then(E, G0);
        false when U =:= E -> Then(U, G0);
        false ->
            {V, G1} = var(G0),
            cerl:c_let([V], U, Then(V, mark(V, G1)))
    end.

i32_local(I, #g{i32l = L}) -> maps:is_key(I, L).

%% Bind local `I' to `V', in `u32' form when it is an i32 local, and go on
%% with `Then(Value, G)', the value as the local now holds it.
set_local(I, V, G, Then) ->
    Set = fun(U, G1) -> Then(U, G1#g{env = (G1#g.env)#{I => U}}) end,
    case i32_local(I, G) of
        true -> bind_u32(V, G, Set);
        false -> Set(V, G)
    end.

%% Convert each value to the form its slot holds: `u32' where the flag is
%% true, `canon' otherwise.
as_slots(Vs, Flags, G) ->
    [case F of true -> u32(V, G); false -> canon(V, G) end
     || {V, F} <- lists:zip(Vs, Flags)].

%% Which of a function's parameters and results are i32, as two lists of
%% booleans. A function built without a type (a test's hand-made `#fn{}')
%% gets none, and everything about it stays `canon'.
%% `#functype{}' is matched as the tuple it is, which spares this module the
%% whole of `wasm.hrl'.
i32_flags(#fn{type = {_, _, {functype, Ps, Rs}}}) ->
    {[T =:= i32 || T <- Ps], [T =:= i32 || T <- Rs]};
i32_flags(#fn{nparams = NP, nresults = NR}) ->
    {lists:duplicate(NP, false), lists:duplicate(NR, false)}.

%% The depth inside generated code is the frames left before the limit:
%% `invoke/6' starts it at `max_depth' less the caller's depth, and a call that
%% can close a cycle hands its callee one fewer. A call that cannot hands the
%% same count on, unchecked; see `cycles/1' for why that still bounds the stack.
left(#g{d = L, cycle = Cycle}, Cycle) -> bif('-', [L, cerl:abstract(1)]);
left(#g{d = L}, _) -> L.

%% The callee's depth as the interpreter counts it, for a call that leaves
%% generated code. Only a stateful function makes one, so the instance is at
%% hand. It is low by at most the uncounted frames `cycles/1' allows.
absolute(#g{inst = Inst, d = L}) ->
    bif('+', [bif('-', [call_op(max_depth, [Inst]), L]), cerl:abstract(1)]).

%% `Body' runs only if this frame may call one deeper: the callee would have
%% `L - 1' frames left, and none is too few. The comparison is against a
%% literal, inline; the error is the one `wasm_exec:check_depth/2' raises.
depth_checked(#g{d = L}, Body) ->
    cerl:c_case(bif('=<', [L, cerl:abstract(1)]),
                [cerl:c_clause([cerl:abstract(true)],
                               call_op(depth_exhausted, [])),
                 cerl:c_clause([cerl:abstract(false)], Body)]).

%% The pattern a call inside the unit matches its callee's results with: a bare
%% variable for one result, a list otherwise. See `results/1'.
results_pat([R]) -> R;
results_pat(Rs) -> list_pat(Rs).

local_call(Pos, Arity, Args) ->
    cerl:c_apply(cerl:c_fname(fun_name(Pos), Arity), Args).

%% Where a direct call lands: `{local | Module, Position, Shape, Cycle, Flags}'
%% for a function of this unit or of a peer, `none' for anything else.
callee(F, #g{unit = Unit, peers = Peers}) ->
    case maps:find(F, Unit) of
        {ok, {Pos, Shape, Cycle, Flags}} -> {local, Pos, Shape, Cycle, Flags};
        error ->
            case maps:find(F, Peers) of
                {ok, {Mod, Pos, Shape, Cycle, Flags, _Canon}} ->
                    {Mod, Pos, Shape, Cycle, Flags};
                error -> none
            end
    end.

%% A local apply into this unit, or a remote call into a peer, in the same
%% convention either way.
call_to(local, Pos, Arity, Args) ->
    local_call(Pos, Arity, Args);
call_to(Mod, Pos, _Arity, Args) ->
    cerl:c_call(cerl:c_atom(Mod), cerl:c_atom(fun_name(Pos)), Args).

vars(0, G) -> {[], G};
vars(N, G0) ->
    {V, G1} = var(G0),
    {Vs, G} = vars(N - 1, G1),
    {[V | Vs], G}.
push(V, #g{stack = S} = G) -> G#g{stack = [V | S]}.

split_stack(N, S) -> {lists:sublist(S, N), lists:nthtail(N, S)}.

target(N, #g{frames = Frames}) when N < length(Frames) -> lists:nth(N + 1, Frames);
%% Branching past the outermost frame is a return, which is what the function
%% frame is in the interpreter.
target(_, _) -> return.

call_op(F, Args) ->
    cerl:c_call(cerl:c_atom(wasm_exec), cerl:c_atom(F), Args).

%% The instance's counter array, which holds the slots; see `wasm_global'.
counters(#g{inst = Inst}) ->
    bif(element, [cerl:abstract(#inst.version), Inst]).

%% The effective address of an access, inline.
%%
%% The address is the unsigned reading of an i32, which is `u32/2' exactly: a
%% `u32' operand is used as it is, any other is masked, two instructions
%% rather than the remote call `wasm_num:to_u32/1' once was. Taking the
%% operand `canon' first, as every address did when i32 values were first held
%% unsigned, converted it and masked it straight back: half the conversions in
%% QuickJS's generated code, and 8% of its size. The offset is a literal, and
%% adding zero is not emitted at all.
address(Base, 0, G) -> u32(Base, G);
address(Base, Offset, G) -> bif('+', [u32(Base, G), cerl:abstract(Offset)]).

%% The value a store writes. Every store of an i32 writes its low bits and
%% masks them to its width (`inline_store/8', `wasm_memory:store/4'), so an
%% i32 is written in whichever form it is in, unconverted. Anything else is
%% `canon'.
stored(Op, G) when Op =:= i32_store; Op =:= i32_store8; Op =:= i32_store16 ->
    pop_raw(G);
stored(_, G) -> pop(G).

%%% ---------------------------------------------------- inline memory access ---
%%
%% A load or a store, performed here rather than by calling `wasm_exec`.
%%
%% The call was 17.6 nanoseconds for a load and 34.6 for a store against an
%% `atomics` floor of 4.8 and 9.6, and almost all of the difference is work this
%% generator can settle: the width and the signedness are literals, the address
%% is already computed, and the handle's fields are at fixed offsets.
%%
%% **Only the ordinary case is inlined**, and everything else calls the helper
%% that was always there. Ordinary means: a private memory, so the page count
%% and the chunk tuple are in the handle rather than published in a cell; the
%% access in bounds; and the access not straddling two 64-bit words. Anything
%% else -- an imported or exported memory, an out-of-bounds address that has to
%% trap, an unaligned access near a word boundary -- goes to `wasm_exec`, which
%% is the tested implementation and stays the only one that can trap.
%%
%% That is what bounds the risk of doing this at all. The inline path cannot
%% reach a trap, cannot see a growing memory, and cannot handle a straddle; the
%% guard is what says so, and everything it excludes is handled by code that has
%% not changed.
access(Dir, Mut, M, N, Kind, Addr, Val) ->
    Mem = cerl:c_var('Mem'), A = cerl:c_var('A'), Sh = cerl:c_var('Sh'),
    Ix = cerl:c_var('Ix'), Ck = cerl:c_var('Ck'), Bit = cerl:c_var('Bit'),
    Ci = cerl:c_var('Ci'),
    Slow = case Dir of
               load -> load_at(Mut, M, N, Kind, A);
               store -> call_op(store_at, [Mut, cerl:abstract(M), cerl:abstract(N),
                                           cerl:c_atom(Kind), A, Val])
           end,
    %% A store answers the state to go on with, which the slow path may have
    %% refreshed and the inline one never changes.
    Fast = case Dir of
               load -> inline_load(N, Kind, A, Sh, Ix, Ck, Bit);
               store -> cerl:c_seq(inline_store(N, Kind, A, Sh, Ix, Ck, Bit, Val),
                                   Mut)
           end,
    %% `Bit' is the bit offset of the access within its word, and the straddle
    %% test is on it, so it is computed once and shared by the guard and the
    %% body.
    Growth = cerl:c_let([Sh], field(Mem, ?MEM_SHIFT),
               cerl:c_let([Ci], bif('bsr', [A, Sh]),
                 cerl:c_let([Ck], chunk_at(Mem, Ci),
                   cerl:c_let([Ix], word_index(A, Sh), Fast)))),
    cerl:c_let([Mem], mem_at(Mut, M),
      cerl:c_let([A], Addr,
        cerl:c_let([Bit], bif('*', [bif('band', [A, cerl:abstract(7)]),
                                    cerl:abstract(8)]),
          ordinary(Mem, A, N, Bit,
                   cerl:c_case(bif('>=', [A, field(Mem, ?MEM_IMG_BYTES)]),
                               [cerl:c_clause([cerl:abstract(true)], Growth),
                                cerl:c_clause([cerl:c_var('_Img')],
                                              image_region(Dir, Mut, Mem, A, N,
                                                           Kind, Bit, Val,
                                                           Slow))]),
                   Slow)))).

%%% ---------------------------------------------------------- native memory ---
%%
%% An access to a memory 0 of the `native' kind is one call into the region
%% that holds its bytes (`wasm_mem_nif'). The library does the bounds check
%% and answers the value in the form the result is held in, so there is no
%% word to shift and mask here and no cache to keep: a function of such a
%% unit carries the state and its locals, and nothing for the memory.
%%
%% Anything but a value, or `ok' for a store, goes to the helper the other
%% kinds use for what they do not inline. That is where an access out of
%% bounds gets its trap, with the address and the limit, and it is also what
%% makes this code right on a memory of another kind: its handle holds no
%% region, the library answers `oob' for what is not one, and `wasm_exec'
%% asks `wasm_memory', which knows every kind.
native_load(Mut, Nif, N, Kind, Addr) ->
    A = cerl:c_var('A'), R = cerl:c_var('R'),
    cerl:c_let(
      [A], Addr,
      cerl:c_case(native(native_ld(N, Kind), [Nif, A]),
                  [cerl:c_clause([R], bif(is_integer, [R]),
                                 native_value(Kind, R)),
                   cerl:c_clause([cerl:c_var('_Oob')],
                                 load_at(Mut, 0, N, Kind, A))])).

native_store(Mut, Nif, N, Kind, Addr, Val) ->
    A = cerl:c_var('A'),
    cerl:c_let(
      [A], Addr,
      cerl:c_case(native(native_st(N), [Nif, A, encode(Kind, Val)]),
                  [cerl:c_clause([cerl:c_atom(ok)], Mut),
                   cerl:c_clause([cerl:c_var('_Oob')],
                                 call_op(store_at,
                                         [Mut, cerl:abstract(0),
                                          cerl:abstract(N), cerl:c_atom(Kind),
                                          A, Val]))])).

native(F, Args) -> cerl:c_call(cerl:c_atom(wasm_mem_nif), cerl:c_atom(F), Args).

%%% -------------------------------------------------- two loads in one call ---
%%
%% A call into the region costs more than what it reads, about 4 of 6.6 ns, so
%% two `i64.load's that follow each other are made by one call,
%% `wasm_mem_nif:ld64s_2/3'. A guest's instruction loop made one call in nine
%% as the second load of such a pair (`test/audit/PERF.md', "Two i64 loads in
%% one call").
%%
%% The second address is worked out before the first load is made, which is
%% only the same program when nothing between the two fixes their order:
%%
%%   * no access to any memory, no call and no control instruction;
%%   * nothing that can trap, because a first load that is out of bounds has to
%%     trap before it does;
%%   * no global written, because that write would be seen after such a trap;
%%   * nothing that takes the first load's result, which is not there yet. It
%%     may stay on the stack under what the second address is made from, or go
%%     straight into a local that is not read before the second load.
%%
%% A load changes nothing, so when either address is out of bounds the call
%% answers `oob' and the two loads are made one by one, the helper's way.

%% `{Between, Offset, After}' when a second `i64.load' follows under the rule:
%% the instructions between the two, its offset, and what comes after it.
second_load([{local_set, L} = I | Rest], G) ->
    %% An i32 local would be converted where it is set, from a value that is
    %% not there yet. A load of 64 bits never goes into one.
    not i32_local(L, G) andalso second_load(Rest, {set, L}, 0, [I]);
second_load(Rest, _G) ->
    second_load(Rest, stack, 0, []).

%% `Above' is how many values lie over the first load's result while it is on
%% the stack: an instruction that takes more than that would take the result.
second_load([{i64_load, {_, Offset, 0}} | After], Mode, Above, Acc)
  when is_integer(Offset), Mode =/= stack orelse Above >= 1 ->
    {lists:reverse(Acc), Offset, After};
second_load([I | Rest], Mode, Above, Acc) ->
    case orderless(I, Mode) of
        {Takes, Gives} when Mode =/= stack; Takes =< Above ->
            second_load(Rest, Mode, Above - Takes + Gives, [I | Acc]);
        _ ->
            false
    end;
second_load([], _, _, _) ->
    false.

%% What an instruction takes from the stack and leaves on it, for the ones that
%% can run before the first load instead of after it; `false' for the rest.
orderless({Local, L}, {set, L})
  when Local =:= local_get; Local =:= local_set; Local =:= local_tee -> false;
orderless({local_get, _}, _) -> {0, 1};
orderless({local_set, _}, _) -> {1, 0};
orderless({local_tee, _}, _) -> {1, 1};
orderless({Const, _}, _)
  when Const =:= i32_const; Const =:= i64_const;
       Const =:= f32_const; Const =:= f64_const -> {0, 1};
orderless({Global, _}, _)
  when Global =:= global_get; Global =:= global_get_slot -> {0, 1};
orderless({select, _}, _) -> {3, 1};
orderless(select, _) -> {3, 1};
orderless(drop, _) -> {1, 0};
orderless(nop, _) -> {0, 0};
orderless(Op, _) when is_atom(Op) ->
    case {lists:member(Op, ?TRAPS), lists:member(Op, ?BINOPS),
          lists:member(Op, ?UNOPS)} of
        {false, true, _} -> {2, 1};
        {false, _, true} -> {1, 1};
        _ -> false
    end;
orderless(_, _) -> false.

%% The load that answers each kind as it is held: an i32 read unsigned is
%% `u32', every signed read is the signed value, a whole i64 is signed, and a
%% float's bits are unsigned for `wasm_num'.
native_ld(1, Kind) when Kind =:= i32_s; Kind =:= i64_s -> ld8s;
native_ld(2, Kind) when Kind =:= i32_s; Kind =:= i64_s -> ld16s;
native_ld(4, i64_s) -> ld32s;
native_ld(8, Kind) when Kind =:= i64_u; Kind =:= i64_s -> ld64s;
native_ld(1, _) -> ld8;
native_ld(2, _) -> ld16;
native_ld(4, _) -> ld32;
native_ld(8, _) -> ld64.

native_st(1) -> st8;
native_st(2) -> st16;
native_st(4) -> st32;
native_st(8) -> st64.

native_value(Kind, R) when Kind =:= f32; Kind =:= f64 -> decode(Kind, 0, R);
native_value(_, R) -> R.

%%% ----------------------------------------------------- translation cache ---

%% An access to memory 0 through its translation cache.
%%
%% The cache holds two translations, the most recently used first: each a
%% block of memory, the array it is in, and the difference between a word's
%% index in that array and its number from the start of memory. A block
%% is 64 KiB on a memory with no image and 4 KiB on a restored one, chosen once
%% on entry (`tag_bindings/4'). Only
%% translations to an array are ever put in it, a private slot or a growth
%% chunk, and both are set once and never move: a page table entry goes from 0
%% to a slot once, and growth only appends chunks. So a cached translation can
%% never go stale, whatever any other process or holder does, and nothing ever
%% has to invalidate one.
%%
%% A hit is the straddle test every fast access makes and one compare against
%% each cached page until one matches; the bounds test is not needed, because a
%% page that was in bounds stays in bounds and a word inside it is inside the
%% memory. A hit on the second entry swaps the two. A miss is the ordinary
%% access, which, when it ends on an array, puts that translation first and
%% the old first entry second. An untouched image page is read from the binary
%% and never cached. An access that straddles a word goes straight to the
%% helper, as the ordinary access would send it.
%%
%% **Only the hits are emitted at the access.** The site is the straddle test
%% with its call to the helper, a compare against each cached page, and one
%% load or store for whichever entry matched; for everything else an `apply'
%% of a function local to the generated module, one per access shape the
%% module uses: `miss_fn/1'. That function holds the bounds test, the page
%% table, the growth chunks, the read of an untouched image page and the call
%% to the helper. A hit on the second entry at the site leaves the two entries
%% as they are; one inside the miss function swaps them.
%%
%% At `full' quality the site tests both entries: it picks the matching
%% entry's array and difference with two compares and makes the one access
%% under them. A guest that works across two regions at once, a fresh
%% QuickJS or a redb database, sent a third or more of its accesses out of
%% line for the second entry alone, and each of those calls built and
%% returned the cache as a tuple. Testing both at the site made a redb get
%% about 14% faster and QuickJS about a quarter, for about 8% more code and
%% 15 to 23% more compile time (`test/audit/PERF.md', "The second cache entry
%% at the access"). At `baseline' the site tests the first entry only: picking
%% an entry binds two values at once, and with `no_ssa_opt' an unused value of
%% such a binding can clobber a used one.
%%
%% All of it used to be emitted at every site, and it is not rare code: the
%% cache starts empty in every function, so 31 to 50% of a real guest's
%% accesses miss. Inlined, the miss path made generated code three times the
%% size it had been before the page table and four times as slow to compile,
%% and made the calls slower as well. Out of line the code is 41 to 43% of
%% that size, compiles in a quarter of the time and its calls are 12 to 35%
%% faster. See `test/audit/PERF.md', "What makes A4's generated code large:
%% two diagnostics" for the cause and "The miss path out of line" for the
%% gates.
cached(Dir, Mut, N, Kind, Addr, Val, Tlb, Ts, Form) ->
    {TP, TA, TB, _TP2, _TA2, _TB2} = Tlb,
    A = cerl:c_var('A'), Ix = cerl:c_var('Ix'), Bit = cerl:c_var('Bit'),
    Pg = cerl:c_var('Pg'),
    %% Either leaves the cache as it was.
    Keep = fun(R) -> answer(Form, R, Tlb) end,
    Access = fun(C, B) ->
                     cerl:c_let([Ix], bif('+', [B, addr_word(A)]),
                                Keep(perform(Dir, Mut, N, Kind, A, C, Ix, Bit,
                                             Val)))
             end,
    Slow = Keep(helper(Dir, Mut, N, Kind, A, Val)),
    Vals = case Dir of load -> []; store -> [Val] end,
    Out = from_tuple(Form,
                     cerl:c_apply(miss_fname(Dir, N, Kind),
                                  [Mut, A | Vals] ++ tuple_to_list(Tlb)
                                  ++ [Ts])),
    Hits = case Form of
               tuple -> all([bif('=:=', [Pg, TP])], Access(TA, TB), Out);
               _ -> either_entry(Pg, Tlb, Access, Out)
           end,
    cerl:c_let([A], Addr,
      cerl:c_let([Bit], bif('*', [bif('band', [A, cerl:abstract(7)]),
                                  cerl:abstract(8)]),
        cerl:c_let([Pg], bif('bsr', [A, Ts]),
          all([bif('=<', [bif('+', [Bit, cerl:abstract(N * 8)]),
                          cerl:abstract(64)])],
              Hits,
              Slow)))).

%% The array and difference of whichever entry holds page `Pg', picked by two
%% compares, and one access under them; `none' when neither does, for the
%% miss function. One access rather than one under each compare keeps the
%% site's code to one copy of the load or store.
either_entry(Pg, {TP, TA, TB, TP2, TA2, TB2}, Access, Out) ->
    C = cerl:c_var('Ec'), B = cerl:c_var('Eb'),
    Pick = cerl:c_case(
             bif('=:=', [Pg, TP]),
             [cerl:c_clause([cerl:abstract(true)], cerl:c_values([TA, TB])),
              cerl:c_clause(
                [cerl:c_var('_E1')],
                cerl:c_case(
                  bif('=:=', [Pg, TP2]),
                  [cerl:c_clause([cerl:abstract(true)],
                                 cerl:c_values([TA2, TB2])),
                   cerl:c_clause([cerl:c_var('_E2')],
                                 cerl:c_values([cerl:abstract(none),
                                                cerl:abstract(0)]))]))]),
    cerl:c_let([C, B], Pick,
               cerl:c_case(C, [cerl:c_clause([cerl:abstract(none)], Out),
                               cerl:c_clause([cerl:c_var('_Ec')],
                                             Access(C, B))])).

%% The number of the word an address is in, counted from the start of memory.
%% Inside one block it and the word's index in the block's array go up
%% together, so an entry keeps their difference, set on refill, and a hit adds
%% this back: no mask, so nothing depends on the block's size but the tag.
addr_word(A) ->
    bif('bsr', [A, cerl:abstract(3)]).

%% The load or the store itself, on a word already found. A store answers the
%% state to go on with, which the inline one never changes.
perform(load, _Mut, N, Kind, A, C, I, Bit, _Val) ->
    inline_load(N, Kind, A, undefined, I, C, Bit);
perform(store, Mut, N, Kind, A, C, I, Bit, Val) ->
    cerl:c_seq(inline_store(N, Kind, A, undefined, I, C, Bit, Val), Mut).

%% An unsigned i32 load, in the generator's own kind: `u32'. Its value is the
%% loaded bits as they are, which is the `u32' form, so the sign fold every
%% load used to make and the mask its next reader made are both gone.
%% `wasm_exec' knows only `i32_u', so the kind is translated back at the two
%% calls into it, `load_at/5', and the answer, `canon' there, is masked.
load_spec(Op) ->
    case wasm_exec:load_spec(Op) of
        {load, N, i32_u} -> {load, N, u32};
        Spec -> Spec
    end.

load_at(Mut, M, N, u32, A) ->
    mask32(load_at(Mut, M, N, i32_u, A));
load_at(Mut, M, N, Kind, A) ->
    call_op(load_at, [Mut, cerl:abstract(M), cerl:abstract(N),
                      cerl:c_atom(Kind), A]).

%% A load's result `V', marked `u32' when its kind gives that form.
loaded(u32, V, G) -> mark(V, G);
loaded(_, _V, G) -> G.

%% An access to a memory 0 that is one array, bound with how far it reaches
%% on the function's entry (`tag_bindings/4'). An access that fits in one word
%% and ends at or before the limit is that word of the array; anything else
%% calls the function of the unit for its shape (`fixed_slow_fn/1'). The limit
%% only ever falls short of the memory: a memory that grows during the call
%% reaches the new pages that way, and the next call binds them.
fixed_access(Dir, Mut, N, Kind, Addr, Val, Arr, Lim) ->
    A = cerl:c_var('Fx'), Bit = cerl:c_var('Fb'), Ix = cerl:c_var('Fi'),
    Fast = case Dir of
               load -> inline_load(N, Kind, A, undefined, Ix, Arr, Bit);
               store -> cerl:c_seq(inline_store(N, Kind, A, undefined, Ix, Arr,
                                                Bit, Val), Mut)
           end,
    cerl:c_let([A], Addr,
      cerl:c_let([Bit], bif('*', [bif('band', [A, cerl:abstract(7)]),
                                  cerl:abstract(8)]),
        all([bif('=<', [bif('+', [Bit, cerl:abstract(N * 8)]),
                        cerl:abstract(64)]),
             bif('=<', [bif('+', [A, cerl:abstract(N)]), Lim])],
            cerl:c_let([Ix], bif('+', [bif('bsr', [A, cerl:abstract(3)]),
                                       cerl:abstract(1)]), Fast),
            cerl:c_apply(fixed_slow_fname(Dir, N, Kind),
                         [Mut, A | case Dir of
                                       load -> [];
                                       store -> [Val]
                                   end])))).

%% What an access to a fixed memory does when the array bound on entry does
%% not cover it: the access every other memory but memory 0 takes
%% (`access/7'), which reads a restored memory's image in place, reaches a
%% growth chunk, and leaves the rest, out of bounds included, to the helper.
%% Out of line, one function for each shape of access the unit makes, as the
%% translation cache's miss functions are, so a restored instance pays a
%% local call where the cache would have hit, not a call into `wasm_exec'.
%% The name is the miss function's at another arity: a unit for a fixed
%% memory has no miss functions, and the set of names stays fixed.
fixed_slow_fn({Dir, N, Kind}) ->
    Mut = cerl:c_var('Mu'), A = cerl:c_var('A'), Val = cerl:c_var('Val'),
    Vals = case Dir of load -> []; store -> [Val] end,
    {fixed_slow_fname(Dir, N, Kind),
     cerl:c_fun([Mut, A | Vals], access(Dir, Mut, 0, N, Kind, A, Val))}.

fixed_slow_fname(Dir, N, Kind) ->
    cerl:c_fname(miss_name(Dir, N, Kind),
                 case Dir of load -> 2; store -> 3 end).

%% The tested implementation, for whatever the inline paths exclude.
helper(load, Mut, N, Kind, A, _Val) ->
    load_at(Mut, 0, N, Kind, A);
helper(store, Mut, N, Kind, A, Val) ->
    call_op(store_at, [Mut, cerl:abstract(0), cerl:abstract(N),
                       cerl:c_atom(Kind), A, Val]).

%% The out-of-line function always answers the tuple, which is one value and
%% so has nothing an unused neighbour can clobber. A site whose continuation
%% wants a value list takes the tuple apart, in a `case' of one clause: that
%% is a match and not a join, so it adds no parallel copy of its own.
from_tuple(tuple, Call) -> Call;
from_tuple(Form, Call) ->
    Vs = [cerl:c_var(V) || V <- ['Or', 'Op', 'Oa', 'Ob', 'Op2', 'Oa2', 'Ob2']],
    cerl:c_case(Call, [cerl:c_clause([cerl:c_tuple(Vs)],
                                     cerl:c_values(order(Form, Vs)))]).

%%% -------------------------------------------------------- miss functions ---

%% What `cached/9' leaves to a function: an access that passed the straddle
%% test and found its page in no entry the site tested. That is both entries
%% at `full', and the first only at `baseline' and for a load that answers a
%% tuple.
%%
%% It takes the state, the address, the value for a store and the six cache
%% values, and answers `{Result, P1, A1, B1, P2, A2, B2}' on every path, where
%% the result of a store is the state to go on with. The body is the access as
%% it was emitted at every site before: a hit on the second entry, which swaps
%% the two; otherwise the ordinary access, which refills the cache when it ends
%% on an array and leaves it alone when it reads an untouched image page or
%% calls the helper.
miss_fn({Dir, N, Kind}) ->
    Mut = cerl:c_var('Mu'), A = cerl:c_var('A'), Val = cerl:c_var('Val'),
    Tlb = {TP, TA, TB, TP2, TA2, TB2} =
        list_to_tuple([cerl:c_var(V)
                       || V <- ['P1', 'A1', 'B1', 'P2', 'A2', 'B2']]),
    Mem = cerl:c_var('Mem'), Sh = cerl:c_var('Sh'), Ix = cerl:c_var('Ix'),
    Ck = cerl:c_var('Ck'), Bit = cerl:c_var('Bit'), Ci = cerl:c_var('Ci'),
    Pg = cerl:c_var('Pg'), Ts = cerl:c_var('Ts'),
    Done = fun(R, Cache) -> answer(tuple, R, Cache) end,
    Keep = fun(R) -> Done(R, Tlb) end,
    Refill = fun(R, C, I) ->
                     Done(R, {Pg, C, bif('-', [I, addr_word(A)]), TP, TA, TB})
             end,
    Do = fun(C, I) -> perform(Dir, Mut, N, Kind, A, C, I, Bit, Val) end,
    Slow = Keep(helper(Dir, Mut, N, Kind, A, Val)),
    Hit2 = cerl:c_let([Ix], bif('+', [TB2, addr_word(A)]),
                      Done(Do(TA2, Ix), {TP2, TA2, TB2, TP, TA, TB})),
    Growth = cerl:c_let([Sh], field(Mem, ?MEM_SHIFT),
               cerl:c_let([Ci], bif('bsr', [A, Sh]),
                 cerl:c_let([Ck], chunk_at(Mem, Ci),
                   cerl:c_let([Ix], word_index(A, Sh),
                              Refill(Do(Ck, Ix), Ck, Ix))))),
    Image = image_region(Dir, Mut, Mem, A, N, Kind, Bit, Val,
                         Slow, {Keep, Refill}),
    Miss = cerl:c_let([Mem], mem_at(Mut, 0),
             ordinary(Mem, A, N, Bit,
                      cerl:c_case(bif('>=', [A, field(Mem, ?MEM_IMG_BYTES)]),
                                  [cerl:c_clause([cerl:abstract(true)], Growth),
                                   cerl:c_clause([cerl:c_var('_Img')], Image)]),
                      Slow)),
    Vals = case Dir of load -> []; store -> [Val] end,
    {miss_fname(Dir, N, Kind),
     cerl:c_fun([Mut, A | Vals] ++ tuple_to_list(Tlb) ++ [Ts],
       cerl:c_let([Bit], bif('*', [bif('band', [A, cerl:abstract(7)]),
                                   cerl:abstract(8)]),
         cerl:c_let([Pg], bif('bsr', [A, Ts]),
                    all([bif('=:=', [Pg, TP2])], Hit2, Miss))))}.

miss_fname(Dir, N, Kind) ->
    cerl:c_fname(miss_name(Dir, N, Kind),
                 case Dir of load -> 9; store -> 10 end).

%% The name of the function for an access shape: a direction, a width in bytes
%% and a kind, as `wasm_exec:load_spec/1' and `store_spec/1' answer them. Each
%% is written out, so the set is fixed and nothing a guest supplies can add to
%% it.
miss_name(load, 1, i32_s) -> wasm_m_load_1_i32_s;
miss_name(load, 2, i32_s) -> wasm_m_load_2_i32_s;
miss_name(load, 1, u32) -> wasm_m_load_1_u32;
miss_name(load, 2, u32) -> wasm_m_load_2_u32;
miss_name(load, 4, u32) -> wasm_m_load_4_u32;
miss_name(load, 1, i64_s) -> wasm_m_load_1_i64_s;
miss_name(load, 1, i64_u) -> wasm_m_load_1_i64_u;
miss_name(load, 2, i64_s) -> wasm_m_load_2_i64_s;
miss_name(load, 2, i64_u) -> wasm_m_load_2_i64_u;
miss_name(load, 4, i64_s) -> wasm_m_load_4_i64_s;
miss_name(load, 4, i64_u) -> wasm_m_load_4_i64_u;
miss_name(load, 8, i64_u) -> wasm_m_load_8_i64_u;
miss_name(load, 4, f32) -> wasm_m_load_4_f32;
miss_name(load, 8, f64) -> wasm_m_load_8_f64;
miss_name(store, 1, int) -> wasm_m_store_1_int;
miss_name(store, 2, int) -> wasm_m_store_2_int;
miss_name(store, 4, int) -> wasm_m_store_4_int;
miss_name(store, 8, int) -> wasm_m_store_8_int;
miss_name(store, 4, f32) -> wasm_m_store_4_f32;
miss_name(store, 8, f64) -> wasm_m_store_8_f64.

%% Whether a body has an access `instr/4' sends through the cache: a load or
%% store on memory 0, the same match its clause makes.
cached_access(IR) ->
    fold(IR, fun({Op, {_Align, Offset, 0}}, _) when is_atom(Op),
                                                     is_integer(Offset) -> true;
                (_, Acc) -> Acc
             end, false).

%% The block one cache entry covers, bound once at a function's entry.
%%
%% A memory restored from an image keeps its untouched pages in a page table
%% of 4 KiB slots, so an entry there covers 4 KiB, as it always did. Any other
%% memory is only growth chunks, and a chunk is never smaller than 64 KiB
%% (`wasm_memory:chunk_shift/1' and `image_shift/1' never go below 16), so a
%% 64 KiB block always lies inside one chunk and an entry can cover it whole.
%% A memory gets an image only when restore builds it and never loses or gains
%% one afterwards, so the choice made on entry holds for the whole call. The
%% results are literals, so the compiler knows the shift is one of them.
%%
%% This relies on 64 KiB WebAssembly pages: a block that was in bounds stays in
%% bounds because a memory is a whole number of pages and never shrinks.
%% Only the shift is carried: an entry stores the difference between a word's
%% array index and its number from the start of memory (`addr_word/1'), which
%% is the same for every word of a block whatever the block's size.
%%
%% `Single' says what the unit knows ahead of time (`forms/10'). `undefined'
%% emits exactly the two-way choice above. `imported': a memory with no image
%% whose own shift is above 20 is the single chunk of a memory that can never
%% grow (`wasm_memory:single_chunk_shift/2'), and the block is the whole
%% memory: every access in bounds hits after the first, and one past the end
%% is in another block, misses, and meets the bounds test. A shift above 20
%% belongs to no other memory, so a memory 0 that is not one chunk takes
%% 64 KiB as before. The shift is read, and the guard keeps it a small integer
%% the compiler can shift by. A memory the module defines and that is one
%% array for good has no cache at all: `fixed', below.
tag_bindings(undefined, _Mut, _Single, Body) -> Body;
%% Memory 0 is one array for its whole life: the array, and how far it
%% reaches, bound once. Anything but one chunk with no image reaches nothing,
%% so every access takes the helper, which is right for any memory. A memory
%% of no pages has no chunk, which is why the chunk count is tested before
%% the chunk is read.
tag_bindings({fixed, Arr, Lim}, Mut, fixed, Body) ->
    Mz = cerl:c_var('Mz'), Cs = cerl:c_var('Cs'), One = cerl:c_var('One'),
    cerl:c_let([Mz], mem_at(Mut, 0),
      cerl:c_let([Cs], field(Mz, ?MEM_CHUNKS),
        cerl:c_let([One],
                   bif('and', [bif('=:=', [field(Mz, ?MEM_IMG_BYTES),
                                          cerl:abstract(0)]),
                               bif('=:=', [bif(tuple_size, [Cs]),
                                          cerl:abstract(1)])]),
          cerl:c_let([Arr],
                     cerl:c_case(One, [cerl:c_clause([cerl:abstract(true)],
                                                     bif(element,
                                                         [cerl:abstract(1),
                                                          Cs])),
                                       cerl:c_clause([cerl:c_var('_No')],
                                                     cerl:abstract(none))]),
            cerl:c_let([Lim],
                       cerl:c_case(One, [cerl:c_clause(
                                           [cerl:abstract(true)],
                                           bif('*', [field(Mz, ?MEM_PAGES),
                                                     cerl:abstract(65536)])),
                                         cerl:c_clause([cerl:c_var('_No')],
                                                       cerl:abstract(0))]),
                       Body)))));
tag_bindings(Ts, Mut, undefined, Body) ->
    Ib = cerl:c_var('Ib'),
    cerl:c_let([Ib], field(mem_at(Mut, 0), ?MEM_IMG_BYTES),
      cerl:c_let([Ts],
                 cerl:c_case(Ib, [cerl:c_clause([cerl:abstract(0)],
                                                cerl:abstract(16)),
                                  cerl:c_clause([cerl:c_var('_Ib')],
                                                cerl:abstract(12))]),
                 Body));
tag_bindings(Ts, Mut, Single, Body) ->
    Mz = cerl:c_var('Mz'), Ib = cerl:c_var('Ib'), Sm = cerl:c_var('Sm'),
    imported = Single,
    One = cerl:c_clause(
            [Sm],
            conj([bif(is_integer, [Sm]),
                  bif('>', [Sm, cerl:abstract(20)]),
                  bif('=<', [Sm, cerl:abstract(32)])]),
            Sm),
    Whole = cerl:c_case(field(Mz, ?MEM_SHIFT),
                        [One, cerl:c_clause([cerl:c_var('_Sm')],
                                            cerl:abstract(16))]),
    cerl:c_let([Mz], mem_at(Mut, 0),
      cerl:c_let([Ib], field(Mz, ?MEM_IMG_BYTES),
        cerl:c_let([Ts],
                   cerl:c_case(Ib, [cerl:c_clause([cerl:abstract(0)], Whole),
                                    cerl:c_clause([cerl:c_var('_Ib')],
                                                  cerl:abstract(12))]),
                   Body))).

%% Every shape of access to memory 0 in a unit, each once: the functions the
%% module needs and no others. Read off the bodies, as `shape/1' is, so an
%% access `seq/3' never reaches because it follows a `return' still counts; the
%% function it asks for is then unused, and the compiler drops it.
miss_shapes(Unit) ->
    lists:usort(
      fold([IR || {_Pos, _Idx, _F, IR} <- Unit],
           fun({Op, {_Align, Offset, 0}}, Acc)
                 when is_atom(Op), is_integer(Offset) ->
                   case load_spec(Op) of
                       false ->
                           case lists:member(Op, ?STORES) of
                               true -> [wasm_exec:store_spec(Op) | Acc];
                               false -> Acc
                           end;
                       Spec -> [Spec | Acc]
                   end;
              (_, Acc) -> Acc
           end, [])).

%%% ----------------------------------------------- answers and their order ---

%% How an access to memory 0 hands back its result and the cache after it.
%%
%% Seven values, as a Core value list, unless that is not safe. OTP 29 with
%% `no_ssa_opt', which is the `baseline' quality, gives a value of a
%% multi-value `let' that nothing uses a zero-length live interval, so it can
%% be given the register of a value bound alongside it that is used. The values
%% become one parallel copy at the join, and `beam_ssa_codegen' keeps only the
%% *last* copy into a register: an unused value copied after a used one
%% overwrites it, and one copied before it is overwritten. Real guests crashed
%% on that, the instance state replaced by a cache word.
%%
%% So every list is ordered so that a value is used whenever one before it is:
%% then no unused value comes after a used one, and none can clobber one.
%%
%% That holds only as far as `cache_use/3' is right, and it is not always:
%% falling off the end of a block or an `if' counts as a use, for the
%% continuation that would take the cache, and when the `if' ends the function
%% there is none. The load before it then answers `first' with every cache
%% value unused after its result, which they overwrite: an unkernel function
%% called through a cache word instead of the pointer it loaded. So at
%% `baseline', the only quality the hazard exists at, every access answers the
%% tuple, and the orders below are what `full' uses, where the SSA optimiser
%% removes an unused value before registers are given out.
%%
%%   last   the cache, then the result: `<A2, B2, A1, B1, P2, P1, R>', the
%%          second entry's array and base, the first's, then the pages. Within
%%          the cache this order holds by construction:
%%          - Every site that reads the second entry hands on all six values
%%            as well. At `full' the site tests it (`either_entry/4'), and
%%            its hit answers the cache as it found it; the slow path, the
%%            `apply' of `miss_fn/1', a continuation and a trap take all
%%            six. A use of `A2' or `B2' is therefore a use of `A1' and
%%            `B1'.
%%          - A hit uses both its array and its base, and a hand-on both.
%%          - Every use of an array or a base uses its page: a hit compares it
%%            first, a hand-on carries it.
%%          - The second page is compared only after the first and handed on
%%            only with it, so a use of `P2' is a use of `P1'.
%%          - Every site that uses a page uses the instance state: the slow
%%            path and the `apply' both take it.
%%          A store answers the state, so a store is always `last'. A load is
%%          `last' only when `cache_use/3' finds no use of its cache at all,
%%          and then the cache it answers is not handed on, so nothing can
%%          refer to it.
%%   first  the result, then the cache in the same order. For a load whose
%%          cache is used on every path, which leaves the result as the one
%%          value that may be unused, as it is after `drop'.
%%   tuple  `{R, P1, A1, B1, P2, A2, B2}', for a load whose cache is used on
%%          some paths and not others: either the result or the cache may then
%%          be the unused one, and the tuple is one value. It costs eight
%%          words.
answer(tuple, R, Cache) ->
    Vs = [cerl:c_var(V) || V <- ['Tr', 'Tp', 'Ta', 'Tb', 'Tp2', 'Ta2', 'Tb2']],
    lists:foldr(fun({V, E}, Body) -> cerl:c_let([V], E, Body) end,
                cerl:c_tuple(Vs),
                lists:zip(Vs, [R | tuple_to_list(Cache)]));
answer(Form, R, Cache) ->
    cerl:c_values(order(Form, [R | tuple_to_list(Cache)])).

order(first, [R, P, Ar, B, P2, Ar2, B2]) -> [R, Ar2, B2, Ar, B, P2, P];
order(last, [R, P, Ar, B, P2, Ar2, B2]) -> [Ar2, B2, Ar, B, P2, P, R].

%% Binding what `answer/3' builds, in the same order.
join(tuple, Access, Vars, Body) ->
    cerl:c_case(Access, [cerl:c_clause([cerl:c_tuple(Vars)], Body)]);
join(Form, Access, Vars, Body) ->
    cerl:c_let(order(Form, Vars), Access, Body).

%% Whether the cache an access answers is used after it: `must' when every
%% path from the access reaches a use before leaving the function, `none' when
%% none does, `mixed' otherwise. It follows `seq/3': a use is another access to
%% memory 0, a continuation (which is handed the cache by `carried/1'), or an
%% `unreachable' (which passes it to the trap); leaving is a `return' or a
%% branch to the function's own label. A block's `Rest' is not looked at,
%% because it runs in a continuation that takes the cache as a parameter.
%% `Depth' is how many labels are in scope, as `target/2' counts them.
cache_use(Is, Exit, Depth) ->
    case paths(Is, Exit, Depth) of
        {true, false} -> must;
        {false, _} -> none;
        {true, true} -> mixed
    end.

%% `{SomePathUses, SomePathLeaves}'.
paths([], return, _D) -> {false, true};
paths([], _K, _D) -> {true, false};
paths([{block, _, _, Body, _} | _], _Exit, D) -> paths(Body, cont, D + 1);
paths([{loop, _, _, _, _} | _], _Exit, _D) -> {true, false};
paths([{if_, _, _, Then, Else, _} | _], _Exit, D) ->
    either(paths(Then, cont, D + 1), paths(Else, cont, D + 1));
paths([{br, N} | _], _Exit, D) -> branch(N, D);
paths([{br_if, N} | Rest], Exit, D) ->
    either(branch(N, D), paths(Rest, Exit, D));
paths([{br_table, Labels, Default} | _], _Exit, D) ->
    lists:foldl(fun(L, Acc) -> either(branch(L, D), Acc) end,
                branch(Default, D), tuple_to_list(Labels));
paths([return | _], _Exit, _D) -> {false, true};
paths([unreachable | _], _Exit, _D) -> {true, false};
paths([{Op, {_, Offset, 0}} | Rest], Exit, D)
  when is_atom(Op), is_integer(Offset) ->
    case lists:member(Op, ?LOADS) orelse lists:member(Op, ?STORES) of
        true -> {true, false};
        false -> paths(Rest, Exit, D)
    end;
paths([_ | Rest], Exit, D) -> paths(Rest, Exit, D).

branch(N, D) when N < D -> {true, false};
branch(_N, _D) -> {false, true}.

either({U1, L1}, {U2, L2}) -> {U1 orelse U2, L1 orelse L2}.

%%% --------------------------------------------------------- image regions ---

%% Below the image region's end the page table decides. A page no write has
%% reached is read from the image's binary; a private one is a word in an arena
%% chunk, found from the table entry by a shift and a mask exactly as
%% `wasm_memory:slot_word/3' finds it. A store to a page still the image's has
%% to copy it first, and an arena chunk this handle has not seen is looked up
%% in the published cell: both are the helper's.
image_region(Dir, Mut, Mem, A, N, Kind, Bit, Val, Slow) ->
    image_region(Dir, Mut, Mem, A, N, Kind, Bit, Val, Slow,
                 {fun(R) -> R end, fun(R, _C, _I) -> R end}).

%% `Keep' wraps a result that leaves the cache as it was, `Refill' one that ends
%% on an array the cache can take.
image_region(Dir, Mut, Mem, A, N, Kind, Bit, Val, Slow, {Keep, Refill}) ->
    E = cerl:c_var('E'), K = cerl:c_var('K'), Ar = cerl:c_var('Ar'),
    Ck = cerl:c_var('Ck'), Ix = cerl:c_var('Ix'),
    Entry = atomic(get, [field(Mem, ?MEM_TAB),
                         bif('+', [bif('bsr', [A, cerl:abstract(12)]),
                                   cerl:abstract(1)])]),
    Private =
        cerl:c_let([K], bif('bsr', [E, cerl:abstract(16)]),
          cerl:c_let([Ar], field(Mem, ?MEM_ARENA),
            cerl:c_case(
              bif('=<', [K, bif(tuple_size, [Ar])]),
              [cerl:c_clause(
                 [cerl:abstract(true)],
                 cerl:c_let([Ck], bif(element, [K, Ar]),
                   cerl:c_let([Ix], slot_index(E, A),
                     Refill(case Dir of
                                load -> inline_load(N, Kind, A, undefined, Ix,
                                                    Ck, Bit);
                                store -> cerl:c_seq(inline_store(N, Kind, A,
                                                                 undefined, Ix,
                                                                 Ck, Bit, Val),
                                                    Mut)
                            end, Ck, Ix)))),
               cerl:c_clause([cerl:c_var('_Unseen')], Slow)]))),
    Untouched = case Dir of
                    load -> image_load(Mem, A, N, Kind, Slow, Keep);
                    store -> Slow
                end,
    cerl:c_let([E], Entry,
               cerl:c_case(E, [cerl:c_clause([cerl:abstract(0)], Untouched),
                               cerl:c_clause([cerl:c_var('_Slot')], Private)])).

%% A load from a page no write has reached: exactly its `N' bytes, matched out
%% of the image's binary at the page offset, never the word around them.
%%
%% The word was a remote call and, for a word with its top bits set, a bignum,
%% built to be shifted and masked down to the few bytes wanted. The match is
%% the width and the signedness the result is held in, so nothing is left to
%% decode for an integer: signed for a `_s' kind and for a full-width load,
%% whose `wrap/2' is the signed reading, unsigned otherwise. A float is decoded
%% from its bits, as everywhere.
%%
%% The guard before this has already refused an access that straddles a word,
%% so the bytes are inside one page. The last clause cannot be reached and
%% hands an image that broke that to the helper rather than raising.
image_load(Mem, A, N, Kind, Slow, Keep) ->
    Pb = cerl:c_var('Pb'), Po = cerl:c_var('Po'), X = cerl:c_var('Px'),
    Page = bif(element, [bif('+', [bif('bsr', [A, cerl:abstract(16)]),
                                   cerl:abstract(1)]),
                         field(Mem, ?MEM_IMAGE)]),
    Bytes = cerl:c_binary(
              [cerl:c_bitstr(cerl:c_var('_Pre'), Po, cerl:abstract(8),
                             cerl:abstract(binary),
                             cerl:abstract([unsigned, big])),
               cerl:c_bitstr(X, cerl:abstract(N * 8), cerl:abstract(1),
                             cerl:abstract(integer),
                             cerl:abstract([image_sign(Kind, N), little])),
               cerl:c_bitstr(cerl:c_var('_Post'), cerl:c_atom(all),
                             cerl:abstract(8), cerl:abstract(binary),
                             cerl:abstract([unsigned, big]))]),
    cerl:c_let([Pb], Page,
      cerl:c_case(Pb,
        [cerl:c_clause([cerl:abstract(zero)], Keep(image_zero(Kind))),
         cerl:c_clause([cerl:c_var('_Bin')],
           cerl:c_let([Po], bif('band', [A, cerl:abstract(16#FFFF)]),
             cerl:c_case(Pb,
               [cerl:c_clause([Bytes], Keep(image_value(Kind, X))),
                cerl:c_clause([cerl:c_var('_Short')], Slow)])))])).

image_sign(u32, _N) -> unsigned;
image_sign(i32_s, _N) -> signed;
image_sign(i64_s, _N) -> signed;
image_sign(i64_u, 8) -> signed;
image_sign(_Kind, _N) -> unsigned.

image_value(f32, X) -> decode(f32, 4, X);
image_value(f64, X) -> decode(f64, 8, X);
image_value(_Int, X) -> X.

%% What a page of zeros answers, settled here rather than decoded per access.
image_zero(f32) -> cerl:abstract(wasm_num:f32_from_bits(0));
image_zero(f64) -> cerl:abstract(wasm_num:f64_from_bits(0));
image_zero(_Int) -> cerl:abstract(0).

slot_index(E, A) ->
    bif('+', [bif('+', [bif('*', [bif('band', [E, cerl:abstract(16#FFFF)]),
                                  cerl:abstract(512)]),
                        bif('bsr', [bif('band', [A, cerl:abstract(4095)]),
                                    cerl:abstract(3)])]),
              cerl:abstract(1)]).

mem_at(Mut, M) ->
    bif(element, [cerl:abstract(M + 1),
                  bif(element, [cerl:abstract(#mut.mems), Mut])]).

field(Mem, Ix) -> bif(element, [cerl:abstract(Ix), Mem]).

%%% ------------------------------------------------------- words in bounds ---

%% In bounds against this handle's own view, and within one word.
%%
%% It used to also require the memory to be *private*, which meant `pages_ref`
%% and `chunks_ref` both `undefined`. That was the whole optimisation's
%% undoing: `wasm_validate:shared_mems/1` publishes a memory that is imported
%% **or exported**, every toolchain exports its memory so the host can read
%% strings out of it, and so no module a real compiler emits ever took this
%% path. Measured at 125.9 nanoseconds a store-and-load against 59.4 for the
%% same module with the export removed.
%%
%% Dropping those two tests is safe, and for a reason the slow path already
%% relies on. `wasm_memory:chunk/2` prefers the handle's own chunk tuple and
%% consults the published cell only for an index beyond it, because growth only
%% *appends* chunks and never moves or replaces one. So an access in bounds
%% against this handle's own `pages` is covered by this handle's own `chunks`,
%% whoever else may have grown the memory since. Anything past that is not in
%% this tuple, fails the bounds test, and goes to the helper, which reads the
%% published count and either finds it there or traps.
%%
%% The handle is also kept current for the growth this instance does itself:
%% `wasm_memory:grow/2` answers a new record and the instance stores it back.
%% Only another instance's growth leaves this one behind, and that is the case
%% the slow path is for.
%%
%% Short-circuiting, and the cheap test first. This was one `erlang:and/2`
%% chain, which is the strict boolean function: every operand ran even after
%% one had already failed.
ordinary(Mem, A, N, Bit, Fast, Slow) ->
    all([%% Arithmetic on `Bit`, which is already computed.
         bif('=<', [bif('+', [Bit, cerl:abstract(N * 8)]), cerl:abstract(64)]),
         %% One field read and a multiply.
         bif('=<', [bif('+', [A, cerl:abstract(N)]),
                    bif('*', [field(Mem, ?MEM_PAGES), cerl:abstract(65536)])])],
        Fast, Slow).

%% Nested cases, because Core Erlang has no `andalso`: it is sugar the parser
%% expands, and this generator emits Core directly.
all([Test], Fast, Slow) ->
    cerl:c_case(Test, [cerl:c_clause([cerl:abstract(true)], Fast),
                       cerl:c_clause([cerl:c_var('_No')], Slow)]);
all([Test | Rest], Fast, Slow) ->
    cerl:c_case(Test, [cerl:c_clause([cerl:abstract(true)], all(Rest, Fast, Slow)),
                       cerl:c_clause([cerl:c_var('_No')], Slow)]).

chunk_at(Mem, Ci) ->
    bif(element, [bif('+', [Ci, cerl:abstract(1)]), field(Mem, ?MEM_CHUNKS)]).

word_index(A, Sh) ->
    bif('+', [bif('bsr', [bif('band', [A, bif('-', [bif('bsl', [cerl:abstract(1), Sh]),
                                                    cerl:abstract(1)])]),
                          cerl:abstract(3)]),
              cerl:abstract(1)]).

atomic(F, Args) -> cerl:c_call(cerl:c_atom(atomics), cerl:c_atom(F), Args).

%% A full-word load is the word.
%%
%% `ordinary/6` only takes the fast path when the access fits inside one word,
%% so for eight bytes `Bit` is necessarily zero and the shift and the mask are
%% both identities -- but the mask is `2^64-1`, which is past the 60-bit
%% immediate range, so the compiler cannot see that and every `i64.load` did
%% bignum arithmetic on a value that is usually small. `i64.load` measured
%% 39.81 nanoseconds against `i32.load`'s 9.35, which is backwards: an aligned
%% eight-byte load is one `atomics:get` and should be the cheapest of the two.
inline_load(N, Kind, _A, _Sh, Ix, Ck, Bit) ->
    load_word(N, Kind, atomic(get, [Ck, Ix]), Bit).

%% A load given the word it is in, wherever that word came from.
load_word(8, Kind, Word, _Bit) ->
    decode_word(Kind, Word);
load_word(N, Kind, Word, Bit) ->
    Raw = bif('band', [bif('bsr', [Word, Bit]), cerl:abstract(mask(N))]),
    decode(Kind, N, Raw).

%% The word as `atomics` hands it over: unsigned, `[0, 2^64)`.
%%
%% Reinterpreting that as a signed i64 is one comparison, and the first one is
%% against the immediate bound rather than 2^63 for the reason `wrap_sum/2`
%% gives: a literal that large is a bignum and comparing against it is not free.
decode_word(f64, Raw) ->
    cerl:c_call(cerl:c_atom(wasm_num), cerl:c_atom(f64_from_bits), [Raw]);
decode_word(_Int, Raw) ->
    W = cerl:c_var('Rw'),
    cerl:c_case(Raw,
                [cerl:c_clause([W], bif('=<', [W, cerl:abstract(?SMALL)]), W),
                 cerl:c_clause([W], bif('<', [W, cerl:abstract(?S64)]), W),
                 cerl:c_clause([W], cerl:abstract(true),
                               bif('-', [W, cerl:abstract(?P64)]))]).

%%% --------------------------------------------------------- word splicing ---

%% A narrow store is a read, a splice and a write: `atomics' words are 64 bits
%% and there is no narrower write. That is why a store costs twice a load, and
%% it is a property of the representation rather than of this code.
%% A full-word store is the word, so there is nothing to splice into.
%%
%% The general path reads the word, masks the value with `2^64-1` and merges;
%% for eight bytes the read is pointless, the merge is the identity and the mask
%% is the signed-to-unsigned reinterpretation, which one comparison does without
%% touching a bignum literal. That is a read, a bignum `band` and a splice
%% removed from every `i64.store` and `f64.store`.
inline_store(8, Kind, _A, _Sh, Ix, Ck, _Bit, Val) ->
    atomic(put, [Ck, Ix, unsigned_word(Kind, encode(Kind, Val))]);
inline_store(N, Kind, _A, _Sh, Ix, Ck, Bit, Val) ->
    V = cerl:c_var('V'), Old = cerl:c_var('Old'), Vm = cerl:c_var('Vm'),
    cerl:c_let([V], encode(Kind, Val),
      cerl:c_let([Vm], bif('band', [V, cerl:abstract(mask(N))]),
        cerl:c_let([Old], atomic(get, [Ck, Ix]),
          atomic(put, [Ck, Ix, spliced(N, Old, Vm, Bit)])))).

%% The bits `atomics` wants: unsigned, `[0, 2^64)`. Float bits arrive that way
%% already; a signed i64 needs `2^64` added when it is negative.
unsigned_word(f64, Bits) ->
    Bits;
unsigned_word(_Int, V) ->
    W = cerl:c_var('Uw'),
    cerl:c_case(V,
                [cerl:c_clause([W], bif('>=', [W, cerl:abstract(0)]), W),
                 cerl:c_clause([W], cerl:abstract(true),
                               bif('+', [W, cerl:abstract(?P64)]))]).

%% Where in the word the value goes.
%%
%% The general form builds both the keep-mask and the shift at run time, from a
%% `Bit` that is only known then: `bsl`, `bnot`, `bsl` again. For an *aligned*
%% access `Bit` is one of a couple of values and both become literals the
%% compiler folds, which measured 22.1 nanoseconds a store against 15.8.
%%
%% Compiler output is overwhelmingly aligned, and an i32 walking an array
%% alternates between the two offsets below, so both are worth naming. Anything
%% else keeps the general form, which is the one that was always there.
spliced(N, Old, Vm, Bit) ->
    %% Every offset the width can naturally sit at, not just the two an i32
    %% uses. A byte store lands on any of eight and each is a literal splice;
    %% before this they all fell to the dynamic form, which builds the mask and
    %% both shifts at run time.
    Aligned = [B || B <- lists:seq(0, 56, 8),
                    B + N * 8 =< 64, B rem (N * 8) =:= 0],
    cerl:c_case(Bit,
                [cerl:c_clause([cerl:abstract(B)], splice_at(N, Old, Vm, B))
                 || B <- Aligned]
                ++ [cerl:c_clause([cerl:c_var('_Bit')],
                                  splice_dyn(N, Old, Vm, Bit))]).

%% `Bit` is a literal here, so the whole splice is built from literals -- but
%% not from the *keep-mask*, which is where this used to reach for
%% `16#FFFFFFFF00000000` and take a four-byte store off the immediate path for
%% the sake of a constant.
%%
%% The bits above the field are kept by shifting them out and back, and the bits
%% below by a mask that is small because `B` is at most 32. A word whose other
%% half happens to be zero -- which is most of a freshly grown memory, and any
%% value that fits in the half being written -- then stays in immediates from
%% end to end.
splice_at(N, Old, Vm, B) ->
    Top = B + N * 8,
    Above = case Top of
                64 -> none;
                _ -> bif('bsl', [bif('bsr', [Old, cerl:abstract(Top)]),
                                 cerl:abstract(Top)])
            end,
    Below = case B of
                0 -> none;
                _ -> bif('band', [Old, cerl:abstract((1 bsl B) - 1)])
            end,
    Placed = case B of
                 0 -> Vm;
                 _ -> bif('bsl', [Vm, cerl:abstract(B)])
             end,
    lists:foldl(fun(none, Acc) -> Acc;
                   (E, none) -> E;
                   (E, Acc) -> bif('bor', [Acc, E])
                end, none, [Above, Below, Placed]).

splice_dyn(N, Old, Vm, Bit) ->
    Keep = bif('bxor', [cerl:abstract(?W64),
                        bif('bsl', [cerl:abstract(mask(N)), Bit])]),
    bif('bor', [bif('band', [Old, Keep]), bif('bsl', [Vm, Bit])]).

mask(N) -> wasm_memory:mask(N).

%%% -------------------------------------------------------------- widening ---

%% The same widening `wasm_exec:decode_loaded/3` does, generated. The float
%% cases keep calling, because a NaN payload is not arithmetic.
%%
%% **Two implementations of one rule.** They cannot be merged: one builds Core
%% and the other runs. What holds them together is
%% `wasm_core_SUITE:every_memory_access_agrees_with_the_interpreter/1`, which
%% walks every load and store against a spread of byte patterns. Change either
%% of these and change that test's expectations at your peril.
%%
%% A load narrower than its type is in range as it comes: zero-extended it is
%% below 2^32, and sign-extended `sign/2' leaves it between -2^31 and 2^31.
%% Wrapping it to 64 bits as well masked and folded it with two literals past
%% the 60 bits of an immediate, so every `i64.load8_u' and `i64.load32_s' was
%% bignum work on a value that is always small. A full-width `i64.load' does
%% not come here: see `load_word/4'.
decode(u32, _N, Raw) -> Raw;
decode(i64_u, N, Raw) when N < 8 -> Raw;
decode(i32_s, N, Raw) when N =< 4 -> sign(N, Raw);
decode(i64_s, N, Raw) when N < 8 -> sign(N, Raw);
decode(f32, _N, Raw) -> cerl:c_call(cerl:c_atom(wasm_num),
                                    cerl:c_atom(f32_from_bits), [Raw]);
decode(f64, _N, Raw) -> cerl:c_call(cerl:c_atom(wasm_num),
                                    cerl:c_atom(f64_from_bits), [Raw]).

%% Sign-extend an N-byte value held unsigned, without a branch: flip the sign
%% bit and subtract it back.
sign(N, Raw) ->
    S = 1 bsl (N * 8 - 1),
    bif('-', [bif('bxor', [Raw, cerl:abstract(S)]), cerl:abstract(S)]).

encode(int, V) -> V;
encode(f32, V) -> cerl:c_call(cerl:c_atom(wasm_num), cerl:c_atom(f32_to_bits), [V]);
encode(f64, V) -> cerl:c_call(cerl:c_atom(wasm_num), cerl:c_atom(f64_to_bits), [V]).

%%% --------------------------------------- simd, and calls out of the unit ---

%% A pure vector operation: the same `wasm_simd` call the interpreter makes,
%% with its result bound and pushed.
%% A callee this unit does not define.
%%
%% One `Elsewhere' names goes into that unit through `wasm_exec:shard_call/8'.
%% Going out through the interpreter and back in through the head of the chain
%% is what made four units 1.5x slower to run than one. No caller names one
%% since ABI 34: a group's units call each other as `forms/11''s peers, which
%% never reach this function.
%%
%% Anything else is a genuine crossing: a host function, or one the generator
%% refused.
outward(F, Args, #g{elsewhere = Elsewhere} = G0) ->
    Common = [G0#g.inst, G0#g.mut, cerl:abstract(F), cerl:make_list(Args),
              absolute(G0)],
    case maps:find(F, Elsewhere) of
        {ok, Other} ->
            call_op(shard_call, Common ++ [cerl:c_atom(Other),
                                           cerl:c_atom(G0#g.mod),
                                           cerl:abstract(G0#g.gen)]);
        error ->
            call_op(call_out, Common ++ [cerl:c_atom(G0#g.mod),
                                         cerl:abstract(G0#g.gen)])
    end.

simd(F, Args, Rest, G0, Exit) ->
    {V, G} = var(G0),
    cerl:c_let([V], cerl:c_call(cerl:c_atom(wasm_simd), cerl:c_atom(F), Args),
               seq(Rest, push(V, G), Exit)).

