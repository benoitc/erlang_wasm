-module(wasm_vm).
-moduledoc """
Runs an instance's code in the optional native engine.

An instance made with `execution => native` runs here: its module is lowered
once into bytecode (`wasm_vm_lower`), loaded into the engine in the memory
library (`c_src/wasm_vm.c`), and each call runs there until it is done, traps,
or needs Erlang. A call to a host function, to another instance, or to a
function the engine cannot run is made from here through the interpreter, and
interpreted code that calls a function the engine can run comes back in
through `invoke/6`, the protocol the compiled tier uses. So the engine is one
more tier behind the same entry points, not a second runtime.

You do not call this. `wasm_jit:entry/3` hands an outermost call here for an
instance that asked for it, and `available/0` says whether this node has the
engine at all.

## What crosses the boundary

Values cross as their bits: an i32 unsigned in 32, an i64 unsigned in 64.
Globals the engine can hold (a slot, or a value in `#mut.globals`) are read
into it when a call starts and after every return from Erlang, and each one it
writes is written back at every exit, before anything else can read it, with
the checkpoint `wasm_exec` keeps for a trap. A global held in a shared cell is
read and written through Erlang, one exit each. Fuel and the depth travel in
the invocation's budget, as in `wasm_exec`.

## Where things are

| you want | look at |
| --- | --- |
| the entry for an outermost call | `entry/4` |
| a call from interpreted code | `invoke/6` |
| the code object of a module, lowered once | `code/1`, in the `wasm_vm_code` table |
| what the engine answers, one exit at a time | `loop/3` |
| a trap, raised as `wasm_exec` raises it | `trap/4` |
""".

-export([available/0, entry/4, invoke/6]).

-include("wasm.hrl").
-include("wasm_exec.hrl").
-include("wasm_memory.hrl").

-define(TABLE, wasm_vm_code).
-define(W32, 16#FFFFFFFF).
-define(W64, 16#FFFFFFFFFFFFFFFF).

%% What a run needs besides the instance: the code object, which functions it
%% holds, and the interpreter's way out of a native frame. It rides along as
%% the `Gen' of `code_module => {wasm_vm, Ctx}' so `invoke/6' gets it back.
-record(vm, {
    code :: reference(),
    kinds :: tuple(),       % native | external, by function index
    call_out :: fun()
}).

%%% ------------------------------------------------------------- the api ---

-doc "Whether this node has the engine: the memory library with it built in.".
-spec available() -> boolean().
available() -> wasm_mem_nif:vm_available().

-doc """
The entry for an outermost call of an instance that runs natively. `Interp`
is the interpreter's `wasm_exec:call/5`, `CallOut` its `call_out/7`: passed
in, so this module sits below them.
""".
-spec entry(#inst{}, map(), fun(), fun()) -> fun().
entry(Inst, _Limits, Interp, CallOut) ->
    case code(Inst) of
        {ok, Code, Kinds} ->
            Vm = #vm{code = Code, kinds = Kinds, call_out = CallOut},
            fun(I, Mut, Idx, Args, Opts) ->
                    case element(Idx + 1, Kinds) of
                        native ->
                            run(I, Mut, Idx, Args, base_depth(Opts), Vm);
                        external ->
                            Interp(I, Mut, Idx, Args,
                                   Opts#{code_module => {?MODULE, Vm}})
                    end
            end;
        refused ->
            Interp
    end.

-doc """
A call from interpreted code into a function of this instance, as
`wasm_exec:do_call/4` makes it of a compiled tier. `{error, external}` for a
function the engine does not hold: the interpreter enters it itself.
""".
-spec invoke(#inst{}, #mut{}, non_neg_integer(), [term()], non_neg_integer(),
             #vm{}) -> {ok, [term()], #mut{}} | {error, external}.
invoke(Inst, Mut, Idx, Args, Depth, #vm{kinds = Kinds} = Vm) ->
    case element(Idx + 1, Kinds) of
        native -> run(Inst, Mut, Idx, Args, Depth, Vm);
        external -> {error, external}
    end.

%%% ----------------------------------------------------------- code objects ---

%% One per module identity, lowered by the first caller and shared by every
%% instance and process after. Two first callers racing both lower; the second
%% insert loses and takes the first. A module that cannot be loaded is
%% remembered as refused and runs as if it had not asked.
code(#inst{identity = undefined}) ->
    refused;
code(#inst{identity = Id} = Inst) ->
    case ets:lookup(?TABLE, Id) of
        [{_, Entry}] -> Entry;
        [] ->
            Entry = build(Inst),
            _ = ets:insert_new(?TABLE, {Id, Entry}),
            [{_, Kept}] = ets:lookup(?TABLE, Id),
            Kept
    end.

%% A lowering that fails, or bytecode the loader refuses, is a defect of the
%% lowering, never of the guest: logged once per module, and the module runs
%% as if it had not asked.
build(Inst) ->
    try wasm_vm_lower:lower(Inst) of
        {ok, Bin, _Info} ->
            case wasm_mem_nif:vm_load(Bin) of
                {ok, Code} -> {ok, Code, kinds(Bin)};
                {error, Why} -> refused(Why)
            end
    catch
        Class:Reason:Stack -> refused({Class, Reason, Stack})
    end.

refused(Why) ->
    logger:error("wasm_vm: the engine refused a module, which runs "
                 "interpreted: ~P", [Why, 20]),
    refused.

%% Each function's kind, read off the headers `wasm_vm_lower' wrote.
kinds(<<_:4/binary, _Abi:32/little, N:32/little, _G:32/little,
        _Len:32/little, Rest/binary>>) ->
    Heads = binary:part(Rest, 0, N * 28),
    list_to_tuple([case K of 0 -> native; 1 -> external end
                   || <<K:32/little, _:24/binary>> <= Heads]).

%%% ----------------------------------------------------------------- a run ---

%% The depth already reached: the budget's, as `wasm_exec:init_state/4' reads
%% it, or the options' when there is no budget.
base_depth(Opts) ->
    case get(?BUDGET) of
        undefined -> maps:get(depth, Opts, 0);
        {_F, _HC, D, _MH, _MD} -> D
    end.

budget() ->
    case get(?BUDGET) of
        undefined -> {infinity, 1024};
        {F, _HC, _D, _MH, MD} -> {F, MD}
    end.

publish_fuel(infinity) -> ok;
publish_fuel(Fuel) ->
    case get(?BUDGET) of
        undefined -> ok;
        B -> put(?BUDGET, setelement(1, B, Fuel)), ok
    end.

run(Inst, Mut, Idx, Args, Depth, #vm{code = Code} = Vm) ->
    #fn{type = T} = element(Idx + 1, Inst#inst.funcs),
    #functype{params = Ps} = functype(T),
    {Fuel, MaxDepth} = budget(),
    Mem = mem0(Mut),
    R = wasm_mem_nif:vm_start(Code, Mem, Idx, to_bits(Args, Ps),
                              globals(Inst, Mut), Fuel, Depth, MaxDepth),
    loop(R, {Inst, Idx, Mem, Vm}, Mut).

loop({done, Bits, Fuel, Dirty}, {Inst, Idx, _Mem, _Vm}, Mut) ->
    Mut1 = write_back(Dirty, Inst, Mut),
    ok = publish_fuel(Fuel),
    #fn{type = T} = element(Idx + 1, Inst#inst.funcs),
    #functype{results = Rs} = functype(T),
    {ok, from_bits(Bits, Rs), Mut1};
loop({trap, Kind, Info, Fuel, Dirty}, {Inst, _Idx, Mem, _Vm}, Mut) ->
    _ = write_back(Dirty, Inst, Mut),
    ok = publish_fuel(Fuel),
    trap(Kind, Info, Mem, Inst);
loop({call, Cont, Callee, ArgBits, Depth, Fuel, Dirty}, {Inst, _, _, Vm} = S,
     Mut) ->
    Mut1 = write_back(Dirty, Inst, Mut),
    ok = publish_fuel(Fuel),
    {Ps, Rs} = signature(element(Callee + 1, Inst#inst.funcs)),
    #vm{call_out = CallOut} = Vm,
    {Results, Mut2} =
        released_on_raise(Cont, fun() ->
            CallOut(Inst, Mut1, Callee, from_bits(ArgBits, Ps), Depth,
                    ?MODULE, Vm)
        end),
    resume(Cont, to_bits(Results, Rs), S, Mut2);
loop({global_get, Cont, G, Fuel, Dirty}, {Inst, _, _, _} = S, Mut) ->
    Mut1 = write_back(Dirty, Inst, Mut),
    ok = publish_fuel(Fuel),
    V = released_on_raise(Cont, fun() ->
            wasm_global:get(element(G + 1, Mut1#mut.globals))
        end),
    resume(Cont, to_bits([V], [global_type(Inst, G)]), S, Mut1);
loop({global_set, Cont, G, Bits, Fuel, Dirty}, {Inst, _, _, _} = S, Mut) ->
    Mut1 = write_back(Dirty, Inst, Mut),
    ok = publish_fuel(Fuel),
    [V] = from_bits([Bits], [global_type(Inst, G)]),
    ok = released_on_raise(Cont, fun() ->
             wasm_global:set(element(G + 1, Mut1#mut.globals), V)
         end),
    resume(Cont, [], S, Mut1);
loop({error, Why}, _S, _Mut) ->
    erlang:error({wasm_vm, Why}).

%% Back into the engine with the globals and the fuel as Erlang left them.
resume(Cont, Reply, {Inst, _, _, _} = S, Mut) ->
    {Fuel, _} = budget(),
    loop(wasm_mem_nif:vm_resume(Cont, Reply, globals(Inst, Mut), Fuel), S,
         Mut).

%% A call out that raises abandons the native frames: their stacks go now,
%% not when the term is collected.
released_on_raise(Cont, Fun) ->
    try Fun()
    catch Class:Reason:Stack ->
        _ = wasm_mem_nif:vm_release(Cont),
        erlang:raise(Class, Reason, Stack)
    end.

%%% ----------------------------------------------------------------- traps ---

%% Each as `wasm_exec' and `wasm_memory' raise it, with the same context. An
%% access out of bounds reports the size the memory has now, as
%% `wasm_memory:native_gone/3' does.
trap(out_of_bounds_memory_access, {Addr, Size}, Mem, _Inst) ->
    Limit = case Mem of
                none -> 0;
                _ -> wasm_mem_nif:size(Mem)
            end,
    wasm_error:trap(out_of_bounds_memory_access,
                    #{addr => Addr, size => Size, limit => Limit});
trap(call_stack_exhausted, Depth, _Mem, _Inst) ->
    wasm_error:exhaustion(call_stack_exhausted, #{depth => Depth});
trap(out_of_fuel, _, _Mem, _Inst) ->
    wasm_error:exhaustion(out_of_fuel);
trap(Kind, _, _Mem, _Inst) when Kind =:= integer_divide_by_zero;
                                Kind =:= integer_overflow;
                                Kind =:= unreachable ->
    wasm_error:trap(Kind).

%%% --------------------------------------------------------------- globals ---

%% What the engine is given: a slot's word, a value's bits, or `cell'. A
%% global of another type is never read by native code (the lowering refuses
%% it), so it travels as 0.
globals(#inst{globaltypes = GTs}, #mut{globals = Gs}) ->
    [global_bits(element(I, Gs), element(I, GTs))
     || I <- lists:seq(1, tuple_size(Gs))].

global_bits({wasm_global, _}, _T) -> cell;
global_bits({wasm_slot, Ref, Ix}, #globaltype{valtype = T}) ->
    bits(atomics:get(Ref, Ix), T);
global_bits(V, #globaltype{valtype = T}) when is_integer(V) -> bits(V, T);
global_bits(_V, _T) -> 0.

%% Every global the engine wrote, back where Erlang reads it: a slot in place,
%% a value into `#mut{}' and the checkpoint a trap is settled from.
write_back([], _Inst, Mut) -> Mut;
write_back(Dirty, #inst{ckpt = Key} = Inst, #mut{globals = Gs0} = Mut) ->
    {Gs, Changed} =
        lists:foldl(
          fun({I, Bits}, {Gs, Ch}) ->
                  [V] = from_bits([Bits], [global_type(Inst, I)]),
                  case element(I + 1, Gs) of
                      {wasm_slot, Ref, Ix} ->
                          ok = atomics:put(Ref, Ix, V),
                          {Gs, Ch};
                      _ ->
                          {setelement(I + 1, Gs, V), true}
                  end
          end, {Gs0, false}, Dirty),
    case Changed of
        false -> Mut;
        true ->
            Mut1 = Mut#mut{globals = Gs},
            put(Key, Mut1),
            Mut1
    end.

global_type(#inst{globaltypes = GTs}, I) ->
    #globaltype{valtype = T} = element(I + 1, GTs),
    T.

%%% ---------------------------------------------------------------- values ---

to_bits(Vs, Ts) -> lists:zipwith(fun bits/2, Vs, Ts).

bits(V, i32) -> V band ?W32;
bits(V, i64) -> V band ?W64.

from_bits(Bs, Ts) -> lists:zipwith(fun value/2, Bs, Ts).

value(B, i32) when B >= 16#80000000 -> B - 16#100000000;
value(B, i32) -> B;
value(B, i64) when B >= 16#8000000000000000 -> B - 16#10000000000000000;
value(B, i64) -> B.

signature(#fn{type = T}) ->
    #functype{params = P, results = R} = functype(T),
    {P, R};
signature(#hostfn{type = T}) ->
    #functype{params = P, results = R} = functype(T),
    {P, R}.

functype({_Canon, #functype{} = T}) -> T;
functype({_Canon, _Group, #functype{} = T}) -> T;
functype(#functype{} = T) -> T;
functype(#subtype{body = #functype{} = T}) -> T.

%% Memory 0's region, when it is a native memory; `none' otherwise, which the
%% engine answers out of bounds for, and the lowering never lets it get there
%% for a module whose memory 0 is not native.
mem0(#mut{mems = {}}) -> none;
mem0(#mut{mems = Ms}) ->
    M = element(1, Ms),
    case wasm_memory:kind(M) of
        native -> element(?MEM_NIF, M);
        _ -> none
    end.
