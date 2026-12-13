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

You do not call this, but for `available/0`, which says whether this node
has the engine at all. `wasm_jit:entry/4` hands a call here, at any depth,
for an instance that asked for it.

## What crosses the boundary

Values cross as their bits: an i32 or an f32 unsigned in 32, an i64 or an f64
unsigned in 64, a float through `wasm_num`'s bit conversions so a NaN keeps
its payload.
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
| the code object of a module, lowered once | `code/2`, published by the module cache |
| what the engine answers, one exit at a time | `loop/3` |
| a trap, raised as `wasm_exec` raises it | `trap/4` |
""".

-export([available/0, entry/4, invoke/6]).

-include("wasm.hrl").
-include("wasm_exec.hrl").
-include("wasm_memory.hrl").

-define(W32, 16#FFFFFFFF).
-define(W64, 16#FFFFFFFFFFFFFFFF).
%% The engine counts fuel in a signed 64-bit word and the depth in 32 bits.
-define(FUEL_MAX, 16#7FFFFFFFFFFFFFFF).
-define(FUEL_MIN, -16#8000000000000000).
-define(EXCESS, {?MODULE, fuel_held_back}).

%% What a run needs besides the instance: the code object, which functions it
%% holds, and the interpreter's way out of a native frame. It rides along as
%% the `Gen' of `code_module => {wasm_vm, Ctx}' so `invoke/6' gets it back.
-record(vm, {
    code :: reference(),
    kinds :: tuple(),       % native | external, by function index
    exec :: exec()
}).

%% The interpreter's ways out of a native frame, from `wasm_exec', passed in
%% by `wasm_jit' so this module sits below them: a call, the resolution of a
%% table slot, a call into another instance, and the memory instructions
%% whose work stays in Erlang.
-type exec() :: #{call_out := fun(), indirect := fun(), foreign := fun(),
                  grow := fun(), fill := fun(), copy := fun(),
                  publish := fun()}.
-export_type([exec/0]).

%%% ------------------------------------------------------------- the api ---

-doc "Whether this node has the engine: the memory library with it built in.".
-spec available() -> boolean().
available() -> wasm_mem_nif:vm_available().

-doc """
The entry for an outermost call of an instance that runs natively. `Interp`
is the interpreter's `wasm_exec:call/5`, `Exec` the rest of what a native
frame needs from it: passed in, so this module sits below them.
""".
-spec entry(#inst{}, map(), fun(), exec()) -> fun().
entry(Inst, _Limits, Interp, Exec) ->
    case code(Inst, maps:get(publish, Exec)) of
        {ok, Code, Kinds} ->
            Vm = #vm{code = Code, kinds = Kinds, exec = Exec},
            fun(I, Mut, Idx, Args, Opts) ->
                    case element(Idx + 1, Kinds) of
                        native ->
                            run(I, Mut, Idx, Args, base_depth(Opts), Vm);
                        external ->
                            Interp(I, Mut, Idx, Args,
                                   Opts#{code_module => {?MODULE, Vm}})
                    end
            end;
        _RefusedOrNoRoom ->
            Interp
    end.

-doc """
A call from interpreted code into a function of this instance, as
`wasm_exec`'s `do_call/4` makes it of a compiled tier. `{error, external}` for a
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
%% instance and process after, kept with the module's cache entry, whose byte
%% budget counts it. `Publish' (`wasm_module_cache:vm_code_publish/2') keeps
%% it only while the module is resident and the budget has room. Without
%% room, this call runs interpreted, and the size that did not fit is
%% remembered in this process, so the next call asks whether it fits before
%% lowering again. A module the cache no longer holds keeps nothing either:
%% this call runs on what it built, and drops it after. A module that cannot
%% be loaded is kept as refused and runs as if it had not asked.
code(#inst{identity = {sha256, _} = Id} = Inst, Publish) ->
    case wasm_store:vm_code(Id) of
        none ->
            case get({?MODULE, no_room, Id}) of
                undefined ->
                    publish(Id, Inst, Publish);
                Bytes ->
                    case Publish(Id, {fits, Bytes}) of
                        {error, no_room} -> no_room;
                        _ -> publish(Id, Inst, Publish)
                    end
            end;
        Entry ->
            Entry
    end;
code(#inst{}, _Publish) ->
    refused.

publish(Id, Inst, Publish) ->
    {Entry, Bytes} = build(Inst),
    case Publish(Id, {put, Entry, Bytes}) of
        {ok, Kept} ->
            _ = erase({?MODULE, no_room, Id}),
            Kept;
        {error, no_room} ->
            put({?MODULE, no_room, Id}, Bytes),
            no_room;
        {error, not_resident} ->
            Entry
    end.

%% A lowering that fails, or bytecode the loader refuses, is a defect of the
%% lowering, never of the guest: logged once per module, and the module runs
%% as if it had not asked.
%% The code object's bytes are the bytecode's: the engine holds a copy of it
%% and little else.
build(Inst) ->
    try wasm_vm_lower:lower(Inst) of
        {ok, Bin, _Info} ->
            case wasm_mem_nif:vm_load(Bin) of
                {ok, Code} -> {{ok, Code, kinds(Bin)}, byte_size(Bin)};
                {error, Why} -> {refused(Why), 0}
            end
    catch
        Class:Reason:Stack -> {refused({Class, Reason, Stack}), 0}
    end.

refused(Why) ->
    logger:error("wasm_vm: the engine refused a module, which runs "
                 "interpreted: ~P", [Why, 20]),
    refused.

%% Each function's kind, read off the headers `wasm_vm_lower' wrote.
kinds(<<_:4/binary, _Abi:32/little, N:32/little, _:5/binary-unit:32,
        Rest/binary>>) ->
    Heads = binary:part(Rest, 0, N * 32),
    list_to_tuple([case K of 0 -> native; 1 -> external end
                   || <<K:32/little, _:28/binary>> <= Heads]).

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
publish_fuel(Fuel0) ->
    Fuel = Fuel0 + get_excess(),
    case get(?BUDGET) of
        undefined -> ok;
        B -> put(?BUDGET, setelement(1, B, Fuel)), ok
    end.

%% A budget past what the engine counts goes in clamped, and what was held
%% back is added again to the fuel that comes out, before anything else
%% runs: no guest could spend 2^63 units, so the answer is the same.
nif_fuel(infinity) -> put(?EXCESS, 0), infinity;
nif_fuel(F) when F > ?FUEL_MAX -> put(?EXCESS, F - ?FUEL_MAX), ?FUEL_MAX;
nif_fuel(F) when F < ?FUEL_MIN -> put(?EXCESS, F - ?FUEL_MIN), ?FUEL_MIN;
nif_fuel(F) -> put(?EXCESS, 0), F.

get_excess() ->
    case get(?EXCESS) of
        undefined -> 0;
        E -> E
    end.

nif_depth(D) -> min(D, ?W32).

run(Inst, Mut, Idx, Args, Depth, #vm{code = Code} = Vm) ->
    #fn{type = T} = element(Idx + 1, Inst#inst.funcs),
    #functype{params = Ps} = functype(T),
    {Fuel, MaxDepth} = budget(),
    Mem = mem0(Mut),
    R = wasm_mem_nif:vm_start(Code, Mem, Idx, to_bits(Args, Ps),
                              globals(Inst, Mut), nif_fuel(Fuel),
                              nif_depth(Depth), nif_depth(MaxDepth)),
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
loop({call, Cont, Callee, ArgBits, Depth, Fuel, Dirty}, S, Mut) ->
    call_out(Cont, Callee, ArgBits, Depth, Fuel, Dirty, S, Mut);
loop({tail_call, Cont, Callee, ArgBits, Depth, Fuel, Dirty},
     {Inst, _, _, _} = S, Mut) ->
    call_out(Cont, Callee, ArgBits, tail_depth(Inst, Callee, Depth), Fuel,
             Dirty, S, Mut);
loop({Tag, Cont, Ty, Tab, I, ArgBits, Depth, Fuel, Dirty},
     {Inst, _, _, Vm} = S, Mut) when Tag =:= call_indirect;
                                    Tag =:= tail_call_indirect ->
    Mut1 = write_back(Dirty, Inst, Mut),
    ok = publish_fuel(Fuel),
    #vm{exec = #{indirect := Resolve, foreign := Foreign},
        kinds = Kinds} = Vm,
    #functype{params = Ps, results = Rs} =
        functype(element(Ty + 1, Inst#inst.types)),
    Tail = Tag =:= tail_call_indirect,
    %% The index as the interpreter holds an i32, signed, so a slot out of
    %% range is reported as it reports one.
    Target = released_on_raise(Cont, fun() ->
                 Resolve(Ty, Tab, value(I, i32), Inst, Mut1)
             end),
    case Target of
        F when is_integer(F), element(F + 1, Kinds) =:= native ->
            resume(Cont, {enter, F}, S, Mut1);
        F when is_integer(F) ->
            D = case Tail of
                    true -> tail_depth(Inst, F, Depth);
                    false -> Depth
                end,
            call_out(Cont, F, ArgBits, D, infinity, [], S, Mut1);
        {foreign, _, _} ->
            %% As `wasm_exec:foreign_tail/3' settles one: from the depth of
            %% the frame the call replaces.
            D = case Tail of
                    true -> Depth - 1;
                    false -> Depth
                end,
            {Results, Mut2} =
                released_on_raise(Cont, fun() ->
                    Foreign(Inst, Mut1, Target, from_bits(ArgBits, Ps), D)
                end),
            resume(Cont, to_bits(Results, Rs), S, Mut2)
    end;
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
loop({memory_grow, Cont, Delta, Fuel, Dirty}, {Inst, _, _, Vm} = S, Mut) ->
    Mut1 = write_back(Dirty, Inst, Mut),
    ok = publish_fuel(Fuel),
    #vm{exec = #{grow := Grow}} = Vm,
    {Old, Mut2} = released_on_raise(Cont, fun() ->
                      Grow(Inst, Mut1, 0, Delta, 32)
                  end),
    resume(Cont, [Old band ?W32], S, Mut2);
loop({memory_fill, Cont, D, V, N, Fuel, Dirty}, {Inst, _, _, Vm} = S, Mut) ->
    Mut1 = write_back(Dirty, Inst, Mut),
    ok = publish_fuel(Fuel),
    #vm{exec = #{fill := Fill}} = Vm,
    Mut2 = released_on_raise(Cont, fun() -> Fill(Mut1, 0, D, V, N, 32) end),
    resume(Cont, [], S, Mut2);
loop({memory_copy, Cont, D, Src, N, Fuel, Dirty}, {Inst, _, _, Vm} = S,
     Mut) ->
    Mut1 = write_back(Dirty, Inst, Mut),
    ok = publish_fuel(Fuel),
    #vm{exec = #{copy := Copy}} = Vm,
    Mut2 = released_on_raise(Cont, fun() ->
               Copy(Mut1, 0, 0, D, Src, N, 32, 32)
           end),
    resume(Cont, [], S, Mut2);
loop({error, Why}, _S, _Mut) ->
    erlang:error({wasm_vm, Why}).

%% A call Erlang makes for the engine: into the interpreter, which comes back
%% in through `invoke/6' for anything native. `Fuel' is `infinity' when it was
%% already published.
call_out(Cont, Callee, ArgBits, Depth, Fuel, Dirty, {Inst, _, _, Vm} = S,
         Mut) ->
    Mut1 = write_back(Dirty, Inst, Mut),
    ok = publish_fuel(Fuel),
    {Ps, Rs} = signature(element(Callee + 1, Inst#inst.funcs)),
    #vm{exec = #{call_out := CallOut}} = Vm,
    {Results, Mut2} =
        released_on_raise(Cont, fun() ->
            CallOut(Inst, Mut1, Callee, from_bits(ArgBits, Ps), Depth,
                    ?MODULE, Vm)
        end),
    resume(Cont, to_bits(Results, Rs), S, Mut2).

%% A tail call replaces its caller's frame, so an interpreted callee enters at
%% the depth that frame had. A host function takes no frame in `wasm_exec',
%% tail call or not, and is called from the caller's depth.
tail_depth(Inst, Callee, Depth) ->
    case element(Callee + 1, Inst#inst.funcs) of
        #fn{} -> Depth - 1;
        #hostfn{} -> Depth
    end.

%% Back into the engine with the globals and the fuel as Erlang left them.
resume(Cont, Reply, {Inst, _, _, _} = S, Mut) ->
    {Fuel, _} = budget(),
    loop(wasm_mem_nif:vm_resume(Cont, Reply, globals(Inst, Mut),
                                nif_fuel(Fuel)), S, Mut).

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
trap(integer_overflow, {W, Bits}, _Mem, _Inst) ->
    T = case W of 32 -> f32; 64 -> f64 end,
    wasm_error:trap(integer_overflow, #{value => value(Bits, T)});
trap(Kind, _, _Mem, _Inst) when Kind =:= integer_divide_by_zero;
                                Kind =:= integer_overflow;
                                Kind =:= invalid_conversion_to_integer;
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
global_bits(V, #globaltype{valtype = T})
  when T =:= i32; T =:= i64; T =:= f32; T =:= f64 ->
    bits(V, T);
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
bits(V, i64) -> V band ?W64;
bits(V, f32) -> wasm_num:f32_to_bits(V);
bits(V, f64) -> wasm_num:f64_to_bits(V).

from_bits(Bs, Ts) -> lists:zipwith(fun value/2, Bs, Ts).

value(B, i32) when B >= 16#80000000 -> B - 16#100000000;
value(B, i32) -> B;
value(B, i64) when B >= 16#8000000000000000 -> B - 16#10000000000000000;
value(B, i64) -> B;
value(B, f32) -> wasm_num:f32_from_bits(B);
value(B, f64) -> wasm_num:f64_from_bits(B).

signature(#fn{type = T}) ->
    #functype{params = P, results = R} = functype(T),
    {P, R};
signature(#hostfn{type = T}) ->
    #functype{params = P, results = R} = functype(T),
    {P, R}.

functype({_Canon, #functype{} = T}) -> T;
functype({_Canon, _Supers, #functype{} = T}) -> T;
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
