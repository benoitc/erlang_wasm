-module(wasm_instance).
-moduledoc """
Instantiation: turning a validated module into something executable.

You get here through `wasm:instantiate/3`. Read this when you want to know what
instantiating costs, or what a large module defers.

It builds the two halves of an instance. The immutable half (`#inst{}`) holds
everything derived from the module and is shared by every call. The mutable half
(`#mut{}`) holds globals, tables, memories and dropped-segment flags.

The mutable half is threaded functionally through execution and written back
once per call, rather than living in a shared table. A tuple update is a few
nanoseconds; an ETS write is around forty, and `global.get` is on the hot
path. When instances become supervised processes this record becomes the
gen_server's state unchanged, which is why it is already separated.

Building the execution IR happens here too. Blocks carry resolved arities
instead of type indices, so the interpreter never consults the type section, and
the AST's nesting is kept rather than flattened; see `wasm_exec` for why
continuation lists beat a program counter on this VM.

Above 256 functions a module is lowered progressively: a body is turned into IR
the first time it is called, and cached per process, so a large module costs you
what you use of it rather than what it contains. Processes that call one
instance of a module the cache holds share what they lower rather than each
keeping a copy; `body_of/2` explains how.
## Where things are

Instantiation is only the first part. The banners are the map:

| you want | look at |
| --- | --- |
| the whole of instantiation, in order | `new/3`, and `%%% instantiation` |
| whether an instance can run in the native engine | `check_execution/2`, `execution/3`, in `%%% instantiation` |
| resolving an import to what the embedder supplied | `resolve_import/3`, in `%%% funcs` |
| active data and element segments, and their bounds | `init_segments/5`, in `%%% segments` |
| the start function | not here: `wasm` runs it, after `new/3` returns |
| finding an export by name | `export_kind/2`, in `%%% exports` |
| a body lowered on first call, kept per process, shared | `body_of/2`, in `%%% lowering` |
| letting a body go once its function runs compiled | `drop_compiled/2`, in `%%% lowering` |
| the record of what any process ran in a module, and its marks | `ran_table/1`, `executed_in_module/1`, `mark/1`, `executed_since/2`, `mark_moved/2`, in `%%% lowering` |
| turning one body into IR | `ir/2`, in `%%% IR`; a body held as bytes, `{code, Bytes}`, is lowered straight from them by `code/4` |
| the compiler's IR, and the compiled-code slot | `compiler_ir/2`, `code_slot/1`, in `%%% compiled code` |
| a module seen as a compile sees it, with no instance | `compile_view/1`, in `%%% funcs` |
| what is erased when an instance goes | `unshared_ir/1`, `forget_ir/1`, in `%%% instance by name` |
| reading and writing `#mut{}` | `mut/1`, `set_mut/2`, in `%%% mutable-state holder` |
| the lease counters a capture and a destroy use | `enter_call/1`, `begin_capture/1`, in `%%% leases` |

`init_segments/5` takes a `Write` flag. A restore passes `false`: the image
overwrites every byte an active segment would write, so applying them costs a
restore twice. The bounds are still checked, because they trap.
""".

-include("wasm.hrl").
-include("wasm_validate.hrl").
-include("wasm_exec.hrl").
-include("wasm_body.hrl").

-export([new/2, new/3, exports/1, export_kind/2, func_type/2, global_type/2]).
-export([check_execution/2]).
-export([params_of/2, value_matches/2]).
-export([ran_table/1, executed_in_module/1]).
-export([mark/1, executed_since/2, mark_moved/2]).
-export([tag/2, default_value/1]).
-export([mut/1, set_mut/2, memory/2, heap/1]).
-export([root_view/1, mut_of/1, elems_of/1, release/1]).
-export([remember/1, id/1, lookup/1, body_of/2, drop_compiled/2]).
-export([identity/1, module_handle/1, code_slot/1, set_code_slot/2,
         clear_code_slot/2,
         compiler_ir/2]).
-export([ask_compile/1, release_ask/1, asking/1, executed/1]).
-export([snapshot_hooks/1]).
-export([snapshotable/1, enter_call/1, leave_call/1,
         begin_capture/1, end_capture/1, begin_destroy/1]).
-export([publish/2, unpublish/2, published/1]).
-export([commit_inflight/0, refresh_inflight/0]).
-export([get_extra/2, set_extra/3, on_destroy/2, run_cleanups/1]).
-export([note_entry/2, prep/1, shared_prep/1, unshared_ir/1,
         publish_generation/2]).
-export([compile_view/1]).

-define(DEFAULT_LIMITS, #{fuel => infinity, max_depth => 1024}).

%% How many instances may be noted before the registry is swept for dead ones.
-define(SWEEP_FLOOR, 128).

%% Lowering a body kept as bytes (`code/4') answers these literals rather
%% than building the instructions. An immediate under 128 is one byte, and
%% `element/2' picks its instruction from a tuple the compiler folds into one
%% literal per opcode. The names of the instructions with no immediate,
%% 0x45 to 0xC4, and of the loads and stores, 0x28 to 0x3E, are what
%% `wasm_decode_code' decodes them to, which `wasm_body_SUITE' checks.
-define(R8(T, B), {T, B}, {T, B + 1}, {T, B + 2}, {T, B + 3}, {T, B + 4},
        {T, B + 5}, {T, B + 6}, {T, B + 7}).
-define(R128(T, B),
        {?R8(T, B), ?R8(T, B + 8), ?R8(T, B + 16), ?R8(T, B + 24),
         ?R8(T, B + 32), ?R8(T, B + 40), ?R8(T, B + 48), ?R8(T, B + 56),
         ?R8(T, B + 64), ?R8(T, B + 72), ?R8(T, B + 80), ?R8(T, B + 88),
         ?R8(T, B + 96), ?R8(T, B + 104), ?R8(T, B + 112), ?R8(T, B + 120)}).
-define(LOCAL_GET, ?R128(local_get, 0)).
-define(LOCAL_SET, ?R128(local_set, 0)).
-define(LOCAL_TEE, ?R128(local_tee, 0)).
-define(BR, ?R128(br, 0)).
-define(BR_IF, ?R128(br_if, 0)).
-define(CALL, ?R128(call, 0)).
%% The opening of a `block', a `loop' and an `if' of no type, then of each
%% number type, as `wasm_decode_code:next/1' answers it: bytes 0x40, then
%% 0x7F to 0x7C.
-define(OPENING(K), {{K, empty}, {K, {valtype, i32}}, {K, {valtype, i64}},
                     {K, {valtype, f32}}, {K, {valtype, f64}}}).
-define(OPENINGS, {?OPENING('$block'), ?OPENING('$loop'), ?OPENING('$if')}).
-define(GLOBAL_GET, ?R128(global_get, 0)).
-define(GLOBAL_SET, ?R128(global_set, 0)).
%% A signed immediate in one byte is -64 to 63.
-define(I32_CONST, ?R128(i32_const, -64)).
-define(I64_CONST, ?R128(i64_const, -64)).
-define(NUMERIC,
        {i32_eqz, i32_eq, i32_ne, i32_lt_s, i32_lt_u, i32_gt_s, i32_gt_u,
         i32_le_s, i32_le_u, i32_ge_s, i32_ge_u, i64_eqz, i64_eq, i64_ne,
         i64_lt_s, i64_lt_u, i64_gt_s, i64_gt_u, i64_le_s, i64_le_u, i64_ge_s,
         i64_ge_u, f32_eq, f32_ne, f32_lt, f32_gt, f32_le, f32_ge, f64_eq,
         f64_ne, f64_lt, f64_gt, f64_le, f64_ge, i32_clz, i32_ctz, i32_popcnt,
         i32_add, i32_sub, i32_mul, i32_div_s, i32_div_u, i32_rem_s, i32_rem_u,
         i32_and, i32_or, i32_xor, i32_shl, i32_shr_s, i32_shr_u, i32_rotl,
         i32_rotr, i64_clz, i64_ctz, i64_popcnt, i64_add, i64_sub, i64_mul,
         i64_div_s, i64_div_u, i64_rem_s, i64_rem_u, i64_and, i64_or, i64_xor,
         i64_shl, i64_shr_s, i64_shr_u, i64_rotl, i64_rotr, f32_abs, f32_neg,
         f32_ceil, f32_floor, f32_trunc, f32_nearest, f32_sqrt, f32_add,
         f32_sub, f32_mul, f32_div, f32_min, f32_max, f32_copysign, f64_abs,
         f64_neg, f64_ceil, f64_floor, f64_trunc, f64_nearest, f64_sqrt,
         f64_add, f64_sub, f64_mul, f64_div, f64_min, f64_max, f64_copysign,
         i32_wrap_i64, i32_trunc_f32_s, i32_trunc_f32_u, i32_trunc_f64_s,
         i32_trunc_f64_u, i64_extend_i32_s, i64_extend_i32_u, i64_trunc_f32_s,
         i64_trunc_f32_u, i64_trunc_f64_s, i64_trunc_f64_u, f32_convert_i32_s,
         f32_convert_i32_u, f32_convert_i64_s, f32_convert_i64_u,
         f32_demote_f64, f64_convert_i32_s, f64_convert_i32_u,
         f64_convert_i64_s, f64_convert_i64_u, f64_promote_f32,
         i32_reinterpret_f32, i64_reinterpret_f64, f32_reinterpret_i32,
         f64_reinterpret_i64, i32_extend8_s, i32_extend16_s, i64_extend8_s,
         i64_extend16_s, i64_extend32_s}).
-define(MEMORY,
        {i32_load, i64_load, f32_load, f64_load, i32_load8_s, i32_load8_u,
         i32_load16_s, i32_load16_u, i64_load8_s, i64_load8_u, i64_load16_s,
         i64_load16_u, i64_load32_s, i64_load32_u, i32_store, i64_store,
         f32_store, f64_store, i32_store8, i32_store16, i64_store8,
         i64_store16, i64_store32}).
%% Each load's and store's natural alignment, in the order of `?MEMORY', and
%% each with that alignment on memory 0, at each offset under 128.
-define(NATURAL, {2, 3, 2, 3, 0, 0, 1, 1, 0, 0, 1, 1, 2, 2, 2, 3, 2, 3, 0, 1, 0,
                  1, 2}).
-define(M8(Op, A, B), {Op, {A, B, 0}}, {Op, {A, B + 1, 0}},
        {Op, {A, B + 2, 0}}, {Op, {A, B + 3, 0}}, {Op, {A, B + 4, 0}},
        {Op, {A, B + 5, 0}}, {Op, {A, B + 6, 0}}, {Op, {A, B + 7, 0}}).
-define(M128(Op, A),
        {?M8(Op, A, 0), ?M8(Op, A, 8), ?M8(Op, A, 16), ?M8(Op, A, 24),
         ?M8(Op, A, 32), ?M8(Op, A, 40), ?M8(Op, A, 48), ?M8(Op, A, 56),
         ?M8(Op, A, 64), ?M8(Op, A, 72), ?M8(Op, A, 80), ?M8(Op, A, 88),
         ?M8(Op, A, 96), ?M8(Op, A, 104), ?M8(Op, A, 112), ?M8(Op, A, 120)}).
-define(MEM_LITERALS,
        {?M128(i32_load, 2), ?M128(i64_load, 3), ?M128(f32_load, 2),
         ?M128(f64_load, 3), ?M128(i32_load8_s, 0), ?M128(i32_load8_u, 0),
         ?M128(i32_load16_s, 1), ?M128(i32_load16_u, 1),
         ?M128(i64_load8_s, 0), ?M128(i64_load8_u, 0),
         ?M128(i64_load16_s, 1), ?M128(i64_load16_u, 1),
         ?M128(i64_load32_s, 2), ?M128(i64_load32_u, 2), ?M128(i32_store, 2),
         ?M128(i64_store, 3), ?M128(f32_store, 2), ?M128(f64_store, 3),
         ?M128(i32_store8, 0), ?M128(i32_store16, 1), ?M128(i64_store8, 0),
         ?M128(i64_store16, 1), ?M128(i64_store32, 2)}).

%% Functions in a module, above which bodies are lowered on first call rather
%% than at instantiation.

%%% --------------------------------------------------------- instantiation ---

-spec new(#module{}, map()) -> {ok, #inst{}} | {error, wasm_error:error()}.
new(M, Imports) -> new(M, Imports, #{}).

-spec new(#module{}, map(), map()) -> {ok, #inst{}} | {error, wasm_error:error()}.
new(M, Imports, Opts0) ->
    case execution(M, Imports, Opts0) of
        {ok, Opts} -> new_0(M, Imports, Opts);
        {error, _} = Refused -> Refused
    end.

new_0(M, Imports, Opts) ->
    %% The heap is created before anything is evaluated, because a constant
    %% expression may allocate: `struct.new' is admitted in a global's
    %% initialiser. It is created here rather than inside `build/3' so that an
    %% instantiation which fails part way still releases its tables.
    %% Everything the build acquires is held under this token until the build
    %% succeeds. A ledger threaded through `build/5' was lost the moment the
    %% build threw, because the exception carries the error and not the newest
    %% value from the abandoned stack, so a failed instantiation left its
    %% memories charged until the building process itself exited.
    Build = {build, make_ref()},
    %% The ceiling belongs to the holder, and the holder during a build is the
    %% build. It moves to the instance with everything else when the build
    %% succeeds. Registered before anything is acquired, so the very first
    %% memory is already bounded.
    ok = wasm_keeper:build_limit(
           Build, maps:get(max_memory_pages,
                           maps:merge(?DEFAULT_LIMITS, Opts), infinity)),
    %% After the ceiling and under the build token, so the heap is bounded by
    %% the same `max_memory_pages` as everything else this instance reaches and
    %% moves to the instance with the rest on success.
    case heap_for(M, Opts, Build) of
        {error, _} = HeapError ->
            ok = wasm_keeper:discard(Build),
            HeapError;
        {ok, Heap, Owned} ->
            new_1(M, Imports, Opts, Build, Heap, Owned)
    end.

%% `execution => native' asks for the optional engine (`wasm_vm'). It is a
%% statement of trust, the same trade as a native memory and a larger one:
%% native code then runs in this guest's path, and a defect in it can stop the
%% node. It needs the engine on this node and a memory 0 it can read: a memory
%% the module defines is made native, one it imports must already be. It
%% replaces the compiled tier, so `compile' is stored off. Anything it cannot
%% have is refused here, before anything is built, never ignored.
execution(M, Provided, Opts) ->
    wasm_error:capture(
      fun() ->
              case execution_of(Opts) of
                  erlang -> {ok, Opts};
                  native -> {ok, native_opts(M, Provided, Opts)}
              end
      end).

-doc """
Whether the `execution` in `Opts` can be had, checked before anything is
built: the value is `erlang` or `native`, and for `native` the memory kind
asked for memory 0 is native or none, the engine is on this node, and
`Module` comes from the module cache (`none` when it is not known yet).
`wasm:instantiate/3` checks the same, and what only the module's own
memories can say, when it builds; a caller that builds later, such as a WASI
runner or `wasm_instance_worker`, calls this to refuse first.
""".
-spec check_execution(wasm:module_() | none, map()) ->
          ok | {error, wasm_error:error()}.
check_execution(Module, Opts) ->
    wasm_error:capture(
      fun() ->
              case execution_of(Opts) of
                  erlang -> ok;
                  native -> native_before(Module, Opts)
              end
      end).

execution_of(Opts) ->
    case maps:get(execution, Opts, erlang) of
        erlang -> erlang;
        native -> native;
        Other ->
            wasm_error:invalid(native_execution,
                               ~"execution is erlang or native",
                               #{execution => Other})
    end.

%% What `native' needs that is known before the module's memories are: in
%% this order, so a contradiction in the options is refused alike on every
%% node, and only then whether this node can run it.
native_before(Module, Opts) ->
    case Opts of
        #{memory_opts := #{0 := #{kind := Kind}}} when Kind =/= native ->
            wasm_error:invalid(native_execution,
                               ~"a native instance runs on a native memory 0",
                               #{reason => memory_kind, memory => Kind});
        _ ->
            ok
    end,
    wasm_mem_nif:vm_available() orelse
        wasm_error:invalid(native_unavailable,
                           ~"the native engine is not built on this node",
                           #{}),
    %% The engine's code for a module lives as long as the module's cache
    %% entry, and is counted in its budget: a module the cache does not name
    %% would hold it for ever.
    case Module of
        none -> ok;
        {wasm_module, _} -> ok;
        #module{identity = {sha256, _}} -> ok;
        _ -> wasm_error:invalid(native_execution,
                                ~"a native module must come from wasm:load/1",
                                #{reason => uncached_module})
    end.

native_opts(#module{imports = Imports, mems = Mems} = M, Provided, Opts) ->
    ok = native_before(M, Opts),
    Opts1 = Opts#{compile => false},
    case {[I || #import{desc = {mem, _}} = I <- Imports], Mems} of
        {[#import{module = Mod, name = Name} | _], _} ->
            Mem = maps:get({Mod, Name}, Provided, undefined),
            case wasm_memory:is_mem(Mem) andalso wasm_memory:kind(Mem) of
                native -> Opts1;
                _ -> refuse_memory(imported_memory)
            end;
        {[], [#memtype{limits = #limits{shared = true}} | _]} ->
            refuse_memory(shared_memory);
        {[], [#memtype{limits = #limits{index_type = i64}} | _]} ->
            refuse_memory(memory64);
        {[], [_ | _]} ->
            MemOpts = maps:get(memory_opts, Opts1, #{}),
            Mem0 = maps:get(0, MemOpts, #{}),
            Opts1#{memory_opts => MemOpts#{0 => Mem0#{kind => native}}};
        {[], []} ->
            Opts1
    end.

refuse_memory(Why) ->
    wasm_error:invalid(native_execution,
                       ~"memory 0 cannot be read by the native engine",
                       #{reason => Why}).

new_1(M, Imports, Opts, Build, Heap, Owned) ->
    %% Made here rather than inside the build, so a build that fails before
    %% anything can refer to the instance deletes it: nothing else would.
    Store = holder_new(#mut{globals = {}, tables = {}, mems = {}}),
    case wasm_error:capture(fun() -> {ok, build(M, Imports, Opts, Heap, Build, Store)} end) of
        {ok, Inst} ->
            %% One step, so there is no window in which the resources belong to
            %% neither the build nor the instance.
            ok = wasm_keeper:transfer(Build, {instance, Inst#inst.id}, self()),
            %% Registered only once the instance exists, because collection
            %% traces every registered instance's roots and a half-built one
            %% has none worth reading.
            ok = wasm_heap:register(Heap, Inst#inst.id, root_view(Inst)),
            %% So a `funcref' naming this instance can be resolved back to it
            %% in this process without the reference having to carry it.
            ok = remember(Inst),
            %% Stashed here rather than by the caller, so a restore -- which
            %% builds an instance through this function and not through
            %% `wasm:instantiate/3` -- gets them on the same path.
            case maps:get(snapshot_hooks, Opts, #{}) of
                Empty when map_size(Empty) =:= 0 -> ok;
                Hooks -> ok = set_extra(Inst, snapshot_hooks, Hooks)
            end,
            {ok, Inst};
        {error, Err} = Error ->
            %% A trap is a segment failing to initialise, after earlier ones
            %% may already have put this instance's functions into an imported
            %% table: those stay callable, as the specification has it
            %% (`linking.wast'), so the state they read stays too. Any other
            %% failure, a limit or a link error, comes before anything could
            %% refer to the instance.
            _ = case Err of
                    #{class := trap} -> ok;
                    _ -> ets:delete(Store)
                end,
            ok = wasm_keeper:discard(Build),
            %% Release only a heap this instantiation made. One adopted from a
            %% linked instance belongs to that instance and is still in use.
            %% Nothing was registered, so any key drops the last reference.
            Owned andalso wasm_heap:delete(Heap, undefined),
            Error
    end.

%% Which object store this instance uses.
%%
%% `link' names an instance to share a store with. Instances that can exchange
%% references must share one, because a reference is an id into a store and an
%% id from somewhere else means nothing here. The WebAssembly store is one store
%% shared by every instance in an embedding; this runtime gives each instance
%% its own unless told they are linked.
%%
%% It is explicit rather than inferred from the imports, because an import is a
%% bare handle that does not say which instance produced it. `wasm:extern/2'
%% hands out a table, a memory or a cell, none of which names its origin.
%% Guessing would work for some import kinds and not others, which is worse
%% than one rule that always holds.
heap_for(M, Opts, Token) ->
    case maps:get(link, Opts, undefined) of
        undefined ->
            {ok, case allocates(M) of
                     false -> undefined;
                     true -> wasm_heap:new(Token, self())
                 end, true};
        #inst{heap = Shared} ->
            %% A holder, not an owner. The heap belongs to whoever made it and
            %% goes when the last of them lets go, which is the same rule an
            %% imported memory follows -- including that a ceiling can refuse
            %% it. Linking to a store already larger than this instance is
            %% allowed to reach is a link failure, not a silent admission.
            case wasm_heap:acquire(Shared, Token, self()) of
                ok ->
                    {ok, Shared, false};
                {error, Why} ->
                    %% `link_error/3` throws, which is the idiom everywhere
                    %% else in this module; here the answer has to be a value,
                    %% because this runs before the capture that `build/5` is
                    %% wrapped in.
                    wasm_error:capture(
                      fun() ->
                          wasm_error:link_error(
                            shared_heap_refused,
                            <<"linked object store is past this instance's "
                              "ceiling">>,
                            #{reason => Why})
                      end)
            end
    end.

%% Whether the module can allocate at all. One declaring no struct and no array
%% type never does, so it gets no heap and pays none of its cost: two ETS tables
%% against an instantiation of under three microseconds.
allocates(#module{types = Types}) ->
    lists:any(fun(#subtype{body = #structtype{}}) -> true;
                 (#subtype{body = #arraytype{}}) -> true;
                 (_) -> false
              end, Types).

build(#module{} = M, Imports, Opts, Heap, Build, Store) ->
    %% Fusion can be disabled to compare against the unfused interpreter, which
    %% is how the superinstruction set was measured and how a suspected fusion
    %% bug would be isolated. Bodies lowered later read it from the instance
    %% instead; see `lower/2'.
    Fuse = maps:get(fuse, Opts, true),
    case Fuse of
        false -> put(wasm_no_fuse, true);
        true -> erase(wasm_no_fuse)
    end,
    %% The context is rebuilt per instance, and canonicalising interns every
    %% recursive group, which is an ETS lookup each. Modules are immutable and
    %% cached, so the result is cached with them rather than recomputed: it cost
    %% a third of instantiation time on a module with thirty type groups.
    %%
    %% A module the cache holds carries both already, built once when it was
    %% loaded, so a request in a fresh process builds neither. Anything else
    %% keeps the per-process caches.
    {Ctx, SharedOwn, SharedIR} =
        case shared_prep(M) of
            {ok, {C, Own}, Hash} ->
                %% `Fuse' is what `lower/2' reads back off the limits.
                {C, prepared_own(Own, Fuse), ?SHARED_IR_KEY(Hash, Fuse)};
            error ->
                {wasm_validate:cached_context(M), undefined, undefined}
        end,
    Funcs = build_funcs(M, Ctx, Imports, Fuse, SharedOwn),
    %% The store and version are created before anything is evaluated, because
    %% `ref.func' produces a reference that carries its defining instance, and
    %% that reference has to remain usable after it is written into a table
    %% another module imports.
    Inst0 = #inst{
        execution = maps:get(execution, Opts, erlang),
        id = make_ref(),
        ckpt = make_ref(),
        entry_key = make_ref(),
        types = Ctx#ctx.types,
        funcs = Funcs,
        exports = build_exports(M),
        elems = {},
        datas = list_to_tuple([D#data.init || D <- M#module.datas]), globaltypes = Ctx#ctx.globals,
        canon = Ctx#ctx.canon,
        fields = Ctx#ctx.fields,
        kinds = Ctx#ctx.kinds,
        supers = Ctx#ctx.supers,
        tags = build_tags(M, Imports, Ctx),
        heap = Heap,
        %% Without `memory_opts': it can carry a whole chunk tuple, and the
        %% limits map is copied wherever the instance goes.
        limits = with_memory_kind(
                   maps:merge(?DEFAULT_LIMITS, maps:remove(memory_opts, Opts)),
                   M, Imports, maps:get(memory_opts, Opts, #{})),
        ctx = Ctx,
        store = Store,
        identity = M#module.identity,
        module_handle = maps:get(module_handle, Opts, undefined),
        leases = case maps:get(snapshotable, Opts, false) of
                     true  -> atomics:new(3, []);
                     false -> undefined
                 end,
        version = atomics:new(?IX_GLOBALS - 1
                              + map_size(Ctx#ctx.slot_globals), []),
        shared_ir = SharedIR,
        ran = ran_of(SharedIR)
    },
    Holder = {Build, self()},
    Globals = build_globals(M, Imports, Inst0, Ctx, Holder),
    %% Constant expressions read globals as values. Dereferencing once here
    %% keeps `eval_const' unaware that a global may be a cell or a slot.
    GlobalVals = deref(Globals),
    Mems = build_mems(M, Imports, Ctx, Holder, maps:get(memory_opts, Opts, #{})),
    Tables = build_tables(M, Imports, GlobalVals, Inst0, Holder),
    Segments = maps:get(segments, Opts, true),
    ElemVals = [elem_values(E, GlobalVals, Inst0, Segments)
                || E <- M#module.elems],
    Mut0 = #mut{globals = Globals, tables = Tables, mems = Mems},
    Inst = Inst0#inst{elems = list_to_tuple(ElemVals)},
    %% `segments => false' is the restore path saying an image will overwrite
    %% every active segment. Nothing else may pass it: an instance built without
    %% its segments and without an image laid over it is a module whose data is
    %% simply missing.
    Mut1 = init_segments(M, Inst, Mut0, ElemVals, Segments),
    ok = set_mut(Inst, Mut1),
    Inst.

%%% ----------------------------------------------------------------- funcs ---

%% Imported functions occupy the low indices, matching the validator's context.
build_funcs(#module{imports = Imports, funcs = Funcs} = M, Ctx, Provided,
            Fuse, Shared) ->
    Host = [resolve_import(I, Ctx, Provided)
            || #import{desc = {func, _}} = I <- Imports],
    Own = case Shared of
              undefined -> cached_own(M, Ctx, Funcs, length(Host), Fuse);
              _ -> Shared
          end,
    list_to_tuple(Host ++ Own).

%% The module's own functions, built once per module rather than per instance.
%%
%% `compile_fn/4' reads a `#func{}', the validation context and an index, and
%% all three belong to the module: the index counts *declared* function
%% imports, not the imports an embedder actually supplied. So nothing in the
%% resulting `#fn{}' can differ between two instances of one module, and
%% rebuilding it per instantiation was lowering every body again. For a module
%% at or below `?LAZY_THRESHOLD' that is the bulk of what instantiation does.
%%
%% One entry, compared with `=:=' against the last module seen, which is the
%% same cache `wasm_validate:cached_context/1' keeps and for the same reason:
%% the common shape is a pool of workers instantiating one module, which hits
%% every time, and hashing a module to key a map costs more than it saves
%% because `phash2' walks all of one.
%%
%% The imported half stays per instance. A `#hostfn{}' closes over the function
%% the embedder provided, and two embedders may provide different ones.
%%
%% Keyed on `fuse' as well. A module small enough to be lowered here holds
%% fused or unfused bodies, and without it an instance built with
%% `fuse => false' handed its bodies to the next one built with fusion on.
cached_own(M, Ctx, Funcs, NHost, Fuse) ->
    case get(wasm_funcs_cache) of
        {M, NHost, Fuse, Own} -> Own;
        _ ->
            Own = own_funcs(Funcs, Ctx, NHost, worth_deferring(Funcs)),
            put(wasm_funcs_cache, {M, NHost, Fuse, Own}),
            Own
    end.

%% Releases before small function tables were shared stored undefined.
-type prepared_functions() :: undefined | {fused, [#fn{}]} | [#fn{}].

-doc """
What the module cache derived from this module when it loaded it, if it is the
module the cache holds: `{ok, {Ctx, Own}, Hash}`, else `error`.

**The module itself is compared, not its name.** `identity` is something a
caller can set, so a module compiled with another's hash must not be handed
that one's context or bodies. The comparison costs nothing in the case it
exists for: a module read from the cache is the very term published, and
`=:=` answers on the pointer before walking anything.
""".
-spec shared_prep(#module{}) ->
          {ok, {term(), prepared_functions()}, binary()} | error.
shared_prep(#module{identity = {sha256, Hash}} = M) ->
    case persistent_term:get(?CACHED_MODULE_KEY(Hash), undefined) of
        {M, {_, _} = Prep, _Ran} -> {ok, Prep, Hash};
        _ -> error
    end;
shared_prep(#module{}) ->
    error.

%% Deferred functions carry source bytes and work in either mode.
prepared_own({fused, Own}, true) -> Own;
prepared_own({fused, _}, false) -> undefined;
prepared_own(Own, _) -> Own.

own_funcs(Funcs, Ctx, NHost, Lazy) ->
    [compile_fn(F, Ctx, Idx, Lazy)
     || {Idx, F} <- lists:enumerate(NHost, Funcs)].

-doc """
An instance of `M` that only a compile reads.

A build of compiled code ahead of time has no host functions to instantiate
with, and a compile reads none of what they would give: it reads the
functions, the validation context, the types, their canonical ids and the
module's identity (`wasm_jit:precompile/3`). This answers exactly those, with
the module's own functions deferred and each import a host function that
traps, since nothing is ever called on it. It has no memory, table, global or
state, and is never registered, so it cannot be called or found.
""".
-spec compile_view(#module{}) -> #inst{}.
compile_view(#module{imports = Imports, funcs = Funcs, identity = Id} = M) ->
    {Ctx, Shared} = case shared_prep(M) of
                        {ok, {C, Fs}, _} when is_list(Fs) -> {C, Fs};
                        {ok, {C, _}, _} -> {C, undefined};
                        error -> {wasm_validate:context(M), undefined}
                    end,
    Host = [view_import(I, Ctx) || #import{desc = {func, _}} = I <- Imports],
    Own = case Shared of
              undefined -> own_funcs(Funcs, Ctx, length(Host), true);
              _ -> Shared
          end,
    #inst{id = make_ref(), ckpt = make_ref(), types = Ctx#ctx.types,
          funcs = list_to_tuple(Host ++ Own), exports = #{}, elems = {},
          datas = {}, canon = Ctx#ctx.canon, identity = Id, limits = #{},
          ctx = Ctx}.

view_import(#import{module = Mod, name = Name, desc = {func, TypeIdx}}, Ctx) ->
    #functype{params = P, results = R} = Ft = functype_at(TypeIdx, Ctx),
    #hostfn{nparams = length(P), nresults = length(R),
            fun_ = fun(_, _) -> wasm_error:trap(unreachable) end,
            name = {Mod, Name},
            type = {canon_at(TypeIdx, Ctx), canon_supers(TypeIdx, Ctx), Ft}}.

-doc """
What instantiating a module derives from it alone, for the module cache to
publish with it: `{Ctx, Own}`, the validation context and the module's own
functions. A deferred table holds raw bodies for either fusion setting.
A small module has a table tagged `{fused, Own}` for default instances.
An unfused instance of that module builds its own table in the caller.
""".
-spec prep(#module{}) -> {term(), prepared_functions()}.
prep(#module{imports = Imports, funcs = Funcs} = M) ->
    Ctx = wasm_validate:context(M),
    NHost = length([1 || #import{desc = {func, _}} <- Imports]),
    case worth_deferring(Funcs) of
        true -> {Ctx, own_funcs(Funcs, Ctx, NHost, true)};
        false ->
            %% Loading can follow an unfused instantiation in this process.
            Prev = erase(wasm_no_fuse),
            try {Ctx, {fused, own_funcs(Funcs, Ctx, NHost, false)}}
            after
                case Prev of
                    undefined -> ok;
                    _ -> put(wasm_no_fuse, Prev)
                end
            end
    end.

%% Small modules run directly from a table of lowered functions. A cached
%% module shares its default table across request processes. Larger modules
%% defer each body so loading one does not lower functions never called.
%% On QuickJS deferral cut instantiation from 78 ms to 12 ms. Counting the
%% functions decides this without walking their bodies.
worth_deferring(Funcs) -> length(Funcs) > ?LAZY_THRESHOLD.

resolve_import(#import{module = Mod, name = Name, desc = {func, TypeIdx}},
               Ctx, Provided) ->
    #functype{params = P, results = R} = Ft = functype_at(TypeIdx, Ctx),
    FT = {canon_at(TypeIdx, Ctx), canon_supers(TypeIdx, Ctx), Ft},
    case maps:get({Mod, Name}, Provided, undefined) of
        undefined ->
            wasm_error:link_error(unknown_import, <<"unknown import">>,
                                  #{module => Mod, name => Name});
        Fun when is_function(Fun, 2) ->
            %% A bare fun from an embedder carries no type, so it is taken on
            %% trust and adopts the signature the importer declared.
            #hostfn{nparams = length(P), nresults = length(R),
                    fun_ = Fun, name = {Mod, Name}, type = FT};
        {wasm_func, Fun, Actual} when is_function(Fun, 2) ->
            %% An export from another instance does carry its type, so a
            %% mismatched signature is a link error rather than a call that
            %% goes wrong later.
            case same_signature(Actual, FT) of
                true -> ok;
                false ->
                    wasm_error:link_error(incompatible_import_type,
                                          <<"incompatible import type">>,
                                          #{where => {func, Mod, Name},
                                            declared => FT, provided => Actual})
            end,
            #hostfn{nparams = length(P), nresults = length(R),
                    fun_ = Fun, name = {Mod, Name}, type = FT};
        {Module, Function} when is_atom(Module), is_atom(Function) ->
            #hostfn{nparams = length(P), nresults = length(R),
                    fun_ = fun(Ctx1, Args) -> Module:Function(Ctx1, Args) end,
                    name = {Mod, Name}, type = FT};
        Other ->
            wasm_error:link_error(bad_import, <<"import is not callable">>,
                                  #{module => Mod, name => Name, got => Other})
    end.

%% The metadata is cheap and is built now; the body is not, and is left until
%% the function is first called. A real 1.8 MB module has 1666 functions, and
%% lowering all of them cost 21.7 MB per instance for code that is mostly never
%% reached.
compile_fn(#func{type = TypeIdx, locals = Locals, body = Body}, Ctx, Idx, Lazy) ->
    #functype{params = P, results = R} = Ft = functype_at(TypeIdx, Ctx),
    FT = {canon_at(TypeIdx, Ctx), canon_supers(TypeIdx, Ctx), Ft},
    #fn{nparams = length(P),
        nresults = length(R),
        defaults = [default_value(T) || T <- Locals],
        locals = Locals,
        body = case Lazy of true -> {lazy, Body}; false -> ir(Body, Ctx) end,
        raw = Body,
        idx = Idx,
        type = FT,
        frame = {func, length(R)}}.

%%% ------------------------------------------------------------- leases ---
%%
%% Capture must prove no call is running, and checking that the *calling*
%% process is not inside one is not enough: depth is counted per process, and
%% an instance handle works in another process while its creator is alive.
%%
%% Making every `wasm:call/4` take a shared lease would put synchronisation on
%% the hot path, which is the change this project has measured at about 70% on
%% QuickJS three times. So it is **opt-in**: `snapshotable => true` at
%% instantiation allocates the counters, and an instance without it costs one
%% comparison against `undefined`.

-doc """
The import-module hooks this instance was built with.

Empty is not the same as absent, and the difference is the whole rule: a module
in `bindings` with no entry here **refuses** the snapshot, because silence means
unknown and unknown means no. A module that holds nothing says `stateless` and
means it.
""".
-spec snapshot_hooks(#inst{}) -> map().
snapshot_hooks(Inst) ->
    case get_extra(Inst, snapshot_hooks) of
        {ok, Hooks} -> Hooks;
        error       -> #{}
    end.

-doc "Whether this instance can be captured at all.".
-spec snapshotable(#inst{}) -> boolean().
snapshotable(#inst{leases = undefined}) -> false;
snapshotable(#inst{}) -> true.

-doc """
Take a read lease, or say why not.

**A leaked lease makes capture refuse; it never lets a torn image through.**
`exit(Pid, kill)` does not run an `after`, so a killed caller leaves the count
raised and `begin_capture/1` answers `busy` from then on. That is the same
exposure `wasm_code_slots` records at `:92-97` and the same reasoning: it costs
a retry on an instance that exists to be captured once and destroyed, and never
safety. Monitoring every leaseholder would need an owner process per instance,
which is a larger thing than the hole it closes.
""".
-spec enter_call(#inst{}) -> ok | {error, atom()}.
enter_call(#inst{leases = undefined}) ->
    ok;
enter_call(#inst{leases = L}) ->
    _ = atomics:add_get(L, ?IX_SNAP_READERS, 1),
    case atomics:get(L, ?IX_SNAP_STATE) of
        ?SNAP_OPEN ->
            ok;
        State ->
            %% Ordered the other way round from `begin_capture/1`: one of the
            %% two always sees the other, so exclusivity actually excludes.
            _ = atomics:sub_get(L, ?IX_SNAP_READERS, 1),
            {error, case State of
                        ?SNAP_CAPTURING -> capturing;
                        ?SNAP_DESTROYING -> destroying
                    end}
    end.

-spec leave_call(#inst{}) -> ok.
leave_call(#inst{leases = undefined}) -> ok;
leave_call(#inst{leases = L}) ->
    _ = atomics:sub_get(L, ?IX_SNAP_READERS, 1),
    ok.

-doc """
Take the instance exclusively, or refuse.

**Refuses rather than waits.** Waiting invites a deadlock against the very call
it is waiting for, and the caller is an initialisation step that can retry.
""".
-spec begin_capture(#inst{}) -> ok | {error, atom()}.
begin_capture(#inst{leases = undefined}) ->
    {error, not_snapshotable};
begin_capture(#inst{leases = L}) ->
    case atomics:compare_exchange(L, ?IX_SNAP_STATE, ?SNAP_OPEN,
                                  ?SNAP_CAPTURING) of
        ok ->
            case atomics:get(L, ?IX_SNAP_READERS) of
                0 ->
                    ok;
                _ ->
                    atomics:put(L, ?IX_SNAP_STATE, ?SNAP_OPEN),
                    {error, busy}
            end;
        ?SNAP_DESTROYING ->
            {error, destroying};
        _ ->
            {error, busy}
    end.

-doc """
Give the instance back, and say whether a destroy was waiting for it.

Answering that is the point: the first version marked **every** captured
instance destroying on the way out, because it asked `begin_destroy/1` whether
to destroy instead of being told.
""".
-spec end_capture(#inst{}) -> ok | destroy_now.
end_capture(#inst{leases = undefined}) ->
    ok;
end_capture(#inst{leases = L}) ->
    _ = atomics:compare_exchange(L, ?IX_SNAP_STATE, ?SNAP_CAPTURING, ?SNAP_OPEN),
    case atomics:get(L, ?IX_SNAP_DESTROY_WANTED) of
        0 ->
            ok;
        _ ->
            case atomics:compare_exchange(L, ?IX_SNAP_STATE, ?SNAP_OPEN,
                                          ?SNAP_DESTROYING) of
                ok -> destroy_now;
                _  -> ok
            end
    end.

-doc """
Mark an instance destroyed, and say whether the destruction may proceed now.

`wasm:destroy/1` keeps its published contract, `-spec destroy(instance()) ->
ok`, so a destroy during a capture **marks and returns `ok`** rather than
refusing. Adding a busy return would break every existing caller to serve a
case only the capture path meets, and the image can still never be taken from a
half-destroyed instance, which was the actual requirement.
""".
-spec begin_destroy(#inst{}) -> now | deferred.
begin_destroy(#inst{leases = undefined}) ->
    now;
begin_destroy(#inst{leases = L}) ->
    case atomics:compare_exchange(L, ?IX_SNAP_STATE, ?SNAP_OPEN,
                                  ?SNAP_DESTROYING) of
        ok ->
            now;
        _ ->
            %% Recorded, so the end of the capture knows one is waiting.
            atomics:put(L, ?IX_SNAP_DESTROY_WANTED, 1),
            deferred
    end.


%%% --------------------------------------------------------- compiled code ---

-doc """
The unfused IR of a function, for the compiler.

Fusion exists to save the interpreter a dispatch and there is no dispatch here
to save, so a superinstruction would only mean a second spelling of a sequence
the generator already handles. This ignores the instance's `fuse` option, which
defaults to on, and reads `#fn.raw` rather than `#fn.body` so that a module
small enough to have been lowered up front still has a source.

Deliberately not cached. It is an intermediate the generator walks once per
function, and caching it would hold a module's worth of IR for nothing.
""".
-spec compiler_ir(#fn{}, #inst{}) -> [term()].
%% Unfused, and with each block, loop and `if` carrying its parameter and
%% result types as a last element: the compiler holds an i32 differently from
%% an i64, and a frame's counts alone cannot say which is which.
compiler_ir(#fn{raw = Raw}, #inst{ctx = Ctx}) ->
    Prev = get(wasm_no_fuse),
    put(wasm_no_fuse, true),
    put(wasm_typed_frames, true),
    try ir(Raw, Ctx)
    after
        erase(wasm_typed_frames),
        case Prev of
            undefined -> erase(wasm_no_fuse);
            _ -> put(wasm_no_fuse, Prev)
        end
    end.

-doc """
Which code slot this instance's compiled module lives in, or `undefined`.

Read on the outermost call, so it is an `atomics:get/2` and not a lookup. Zero
means the module has not been compiled, which is every instance until a hot
call compiles one and every instance of a module the compiler refused.
""".
-spec identity(#inst{}) -> undefined | {sha256, binary()} | reference().
identity(#inst{identity = Id}) -> Id.

-doc """
The cache handle this instance was built through, if it was built through one.

Retained rather than inferred. `identity/1` is a name a caller may supply, so
it says what the module is called and not where it came from; this says which
door was used, and nothing a caller passes can set it.
""".
-spec module_handle(#inst{}) -> undefined | wasm_module_cache:handle().
module_handle(#inst{module_handle = H}) -> H.

-spec code_slot(#inst{}) -> undefined | pos_integer().
code_slot(#inst{version = V}) ->
    case atomics:get(V, ?IX_CODE) of
        0 -> undefined;
        N -> N
    end.

-doc """
Record the slot, once compilation has published into it.

Answers whether this call was the one that set it. Two processes may reach a
hot call at the same moment and both be told the module is resident, and only
one of them should take the instance lease that keeps the slot alive.
""".
-spec set_code_slot(#inst{}, pos_integer()) -> boolean().
set_code_slot(#inst{version = V}, Slot) when Slot > 0 ->
    atomics:compare_exchange(V, ?IX_CODE, 0, Slot) =:= ok.

-doc """
Forget the slot, when it no longer holds this instance's code.

A slot whose code nobody is running can be given to another module, and the
instance then finds it stale. Forgetting it lets the next call adopt the code
again or count toward a new compile, where keeping it interpreted every call
from then on. Only `Slot` is forgotten: a slot set since by another caller
stays.
""".
-spec clear_code_slot(#inst{}, pos_integer()) -> ok.
clear_code_slot(#inst{version = V}, Slot) ->
    _ = atomics:compare_exchange(V, ?IX_CODE, Slot, 0),
    ok.

-doc """
Claim the right to ask for this instance's module to be compiled.

Answers `true` to one caller and then to nobody else for `?ASK_RETRY_SECONDS`.
Compiling a real module takes tens of seconds and happens off the calling
process, so without this every hot call during those seconds would ask again,
and each ask copies the instance to the process that will do the work.

**It records a time rather than setting a flag**, and that is the whole point.
The process doing the work can be killed untrappably, which is what shutdown
does to it, and no `after` covers that. A flag would stay set and this instance
would never be compiled again for the life of the node, with nothing to see. A
time expires, so every way of losing a compiler costs a minute rather than
everything.
""".
-spec ask_compile(#inst{}) -> boolean().
ask_compile(#inst{version = V}) ->
    Now = uptime_seconds(),
    Last = atomics:get(V, ?IX_ASKED),
    case Last =:= 0 orelse Now - Last >= ask_retry_seconds() of
        false -> false;
        true -> atomics:compare_exchange(V, ?IX_ASKED, Last, Now) =:= ok
    end.

%% How long an ask stands. Configurable because it is the only way to observe
%% that it expires at all: a test cannot wait a minute, and an embedder that
%% wants a lost compile retried sooner has no other lever.
ask_retry_seconds() ->
    application:get_env(wasm, compile_retry_seconds, ?ASK_RETRY_SECONDS).

%% Seconds since this node started, always at least one.
%%
%% `erlang:monotonic_time/1` begins at an unspecified point and is routinely
%% negative, so it cannot be compared against a zero meaning "never asked";
%% measuring from `start_time` gives a number that is positive and still
%% immune to the wall clock moving. The `+ 1` keeps zero free for the sentinel.
uptime_seconds() ->
    Elapsed = erlang:monotonic_time() - erlang:system_info(start_time),
    erlang:convert_time_unit(Elapsed, native, second) + 1.

-doc """
Whether an ask this instance made still stands: made, not given back, and not
yet expired.
""".
-spec asking(#inst{}) -> boolean().
asking(#inst{version = V}) ->
    case atomics:get(V, ?IX_ASKED) of
        0 -> false;
        Last -> uptime_seconds() - Last < ask_retry_seconds()
    end.

-doc """
Give an ask back, for one that came to nothing.

No slot free, or another process got there first. Those should be retried at
the next hot call rather than after the retry interval, which is the only
reason this exists: the interval alone would already be correct.
""".
-spec release_ask(#inst{}) -> ok.
release_ask(#inst{version = V}) ->
    atomics:put(V, ?IX_ASKED, 0),
    ok.


%%% -------------------------------------------------------------- lowering ---

-doc """
The execution IR of a function, building it the first time it is asked for.

Cached in this process's dictionary, which is where it has to be: a dictionary
read is 9 ns and copies nothing, where reading the IR out of a table would copy
the whole function body on every call.

A body somebody already lowered and published is taken instead of lowered. A
process that keeps what it lowered keeps it on its heap, where every full
collection copies it again: a guest that is the only user of its instance for
the node's life, a database for example, and an instance of a module the
cache holds called from several processes, as a kernel's tasks or a
component's threads are, each with its own copy. So what a process lowers for
an instance of a module the cache holds, not built to be captured, is
published as it goes under generations (`?SHARED_IR_GEN_KEY`): a
`persistent_term` literal, which taking copies nothing and collecting skips.
A process publishes once it has `?SHARED_IR_FLOOR_BYTES` of bodies, then only
once it has as much again as it already published, so a request that lowers
less publishes nothing until its destroy; and a module has at most
`?SHARED_IR_GENERATIONS`: a new key starts no node-wide scan, but erasing
each one does, at eviction.
""".
-spec body_of(#fn{}, #inst{}) -> [term()].
body_of(#fn{body = {lazy, Raw}, idx = Idx}, #inst{id = Id} = Inst) ->
    Key = {wasm_ir, Id, Idx},
    case get(Key) of
        undefined ->
            case erase({wasm_ir_held, Id, Idx}) of
                undefined -> take_body(Raw, Idx, Key, Inst);
                IR -> put(Key, IR), ok = ran(Inst, Idx), IR
            end;
        IR ->
            IR
    end;
body_of(#fn{body = IR}, _Inst) ->
    IR.

%% A body this process does not hold: published by another, or lowered here.
take_body(Raw, Idx, Key, #inst{id = Id} = Inst) ->
    %% Before the keys below are first written: that is what makes this
    %% process's first miss count it.
    Shared = shared(Inst),
    {IR, Lowered} = take(Raw, Idx, Inst, Shared),
    put(Key, IR),
    %% Remembering which indices were lowered, so releasing an instance
    %% erases exactly those. Scanning the whole dictionary instead cost
    %% more than instantiation did. A body `drop_compiled/2' let go of
    %% is recorded already.
    case get({wasm_ir_dropped, Id}) of
        #{Idx := _} -> ok;
        _ -> put({wasm_ir_keys, Id}, [Idx | ir_keys(Id)])
    end,
    %% And noting the instance, so that a process which calls without
    %% instantiating still gets swept. A module's worth of lowered
    %% bodies is megabytes to leak otherwise.
    ok = note(Id, Inst#inst.store),
    ok = ran(Inst, Idx),
    ok = case Lowered andalso publishable(Inst) of
             true -> pend(Idx, IR, Inst);
             false -> ok
         end,
    IR.

%% Marks `Idx' as run in the module's record, the first time this process
%% lowers it or since the last mark: the slot holds the newest mark it ran
%% under. Read before written: a function many processes run is set once per
%% mark and then only read, so its slot's cache line is not written from every
%% scheduler.
ran(#inst{shared_ir = ?SHARED_IR_KEY(Hash, _)}, Idx) ->
    case persistent_term:get(?CACHED_MODULE_KEY(Hash), undefined) of
        {_, _, Ran} when Ran =/= undefined ->
            Mark = atomics:get(Ran, 1),
            case atomics:get(Ran, Idx + 2) < Mark of
                true -> atomics:put(Ran, Idx + 2, Mark);
                false -> ok
            end;
        _ ->
            ok
    end;
ran(#inst{}, _Idx) ->
    ok.

-doc false.
%% The record a module the cache holds keeps of which of its functions any
%% process has lowered: the current mark, starting at 1, then one slot per
%% function, imports included, so slot `I + 2' is function index `I' as
%% `wasm:precompile/2' takes it, holding the newest mark it ran under or 0.
%% Only for a module whose functions are lowered on first call; a smaller one
%% lowers them all at load and there is nothing to record.
-spec ran_table(#module{}) -> atomics:atomics_ref() | undefined.
ran_table(#module{imports = Imports, funcs = Funcs}) ->
    case worth_deferring(Funcs) of
        true ->
            NHost = length([1 || #import{desc = {func, _}} <- Imports]),
            Ran = atomics:new(1 + NHost + length(Funcs), [{signed, false}]),
            ok = atomics:put(Ran, 1, 1),
            Ran;
        false ->
            undefined
    end.

-doc false.
%% The functions any process has lowered in the module the cache holds under
%% `Hash', for `wasm_jit:executed_functions/1'.
-spec executed_in_module(binary()) -> {ok, [non_neg_integer()]} | error.
executed_in_module(Hash) ->
    case persistent_term:get(?CACHED_MODULE_KEY(Hash), undefined) of
        undefined ->
            error;
        {_, _, undefined} ->
            {ok, []};
        {_, _, Ran} ->
            {ok, ran_since(Ran, 1)}
    end.

-doc false.
%% Moves the mark of the module the cache holds under `Hash', for
%% `wasm_jit:mark/1': what runs from now on is recorded under the new one.
-spec mark(binary()) ->
          {ok, pos_integer()} | {error, not_loaded | not_recorded}.
mark(Hash) ->
    case persistent_term:get(?CACHED_MODULE_KEY(Hash), undefined) of
        undefined -> {error, not_loaded};
        {_, _, undefined} -> {error, not_recorded};
        {_, _, Ran} -> {ok, atomics:add_get(Ran, 1, 1)}
    end.

-doc false.
%% The functions any process has lowered, or run again, since `Mark', for
%% `wasm_jit:executed_functions/2'.
-spec executed_since(binary(), pos_integer()) ->
          {ok, [non_neg_integer()]} | error.
executed_since(Hash, Mark) ->
    case persistent_term:get(?CACHED_MODULE_KEY(Hash), undefined) of
        undefined -> error;
        {_, _, undefined} -> {ok, []};
        {_, _, Ran} -> {ok, ran_since(Ran, Mark)}
    end.

ran_since(Ran, Mark) ->
    #{size := N} = atomics:info(Ran),
    [I - 2 || I <- lists:seq(2, N), atomics:get(Ran, I) >= Mark].

ran_of(?SHARED_IR_KEY(Hash, _)) ->
    case persistent_term:get(?CACHED_MODULE_KEY(Hash), undefined) of
        {_, _, Ran} -> Ran;
        _ -> undefined
    end;
ran_of(_) ->
    undefined.

-doc false.
%% At an outermost interpreted call, `wasm:call/3' and its kin: if the
%% module's mark moved since this process last looked, the bodies it holds for
%% the instance are set aside, so that its next call of each takes it back and
%% records it under the new mark. Nothing is lowered or published again: the
%% body comes back as it was, and the keys that say what this process holds
%% stay as they were. A worker that keeps one instance has called its request
%% functions already during setup; without this, nothing it runs after a mark
%% would be recorded.
-spec mark_moved(#inst{}, atomics:atomics_ref()) -> ok.
mark_moved(#inst{id = Id}, Ran) ->
    Mark = atomics:get(Ran, 1),
    case get({wasm_ir_mark, Id}) of
        Mark ->
            ok;
        undefined ->
            put({wasm_ir_mark, Id}, Mark),
            ok;
        _ ->
            put({wasm_ir_mark, Id}, Mark),
            _ = [put({wasm_ir_held, Id, I}, IR)
                 || I <- ir_keys(Id), IR <- [erase({wasm_ir, Id, I})],
                    IR =/= undefined],
            ok
    end.

%% A body this process holds for the instance, set aside by a mark or not.
held(Id, I) ->
    case get({wasm_ir, Id, I}) of
        undefined -> get({wasm_ir_held, Id, I});
        IR -> IR
    end.

%% A body this process holds, replaced by the literal somebody published: a
%% body a mark set aside stays aside, so its next call is still recorded.
replace(Id, I, Lit) ->
    case get({wasm_ir_held, Id, I}) of
        undefined -> put({wasm_ir, Id, I}, Lit);
        _ -> put({wasm_ir_held, Id, I}, Lit)
    end.

%% Whether what this process lowers for the instance may be published: an
%% instance of the module the cache holds, not one built to be captured.
publishable(#inst{shared_ir = undefined}) -> false;
publishable(#inst{leases = L}) when L =/= undefined -> false;
publishable(#inst{}) -> true.

%% Whether two or more processes take bodies from this instance. Each counts
%% itself on its first miss, which is the only time this touches the counter;
%% after that it is one read. Only an instance of the module the cache holds
%% can share, and not one built to be captured.
shared(#inst{shared_ir = undefined}) ->
    false;
shared(#inst{leases = L}) when L =/= undefined ->
    false;
shared(#inst{version = V, id = Id}) ->
    Takers = case get({wasm_ir_keys, Id}) of
                 undefined -> atomics:add_get(V, ?IX_TAKERS, 1);
                 _ -> atomics:get(V, ?IX_TAKERS)
             end,
    Takers >= 2.

%% The first call of a function in this instance, in this process. A body some
%% earlier instance published at its destroy, or a process sharing this one
%% published as it went, is a `persistent_term' literal, so taking it and
%% putting it in the dictionary copies nothing; everything after is as if it
%% had been lowered here, including the record `executed/1' reads. The second
%% element says whether this process lowered it itself.
take(Raw, _Idx, #inst{shared_ir = undefined} = Inst, _Shared) ->
    {lower(Raw, Inst), true};
take(Raw, Idx, Inst, _Shared) ->
    case published(Inst, Idx) of
        {ok, IR} -> {IR, false};
        error -> {lower(Raw, Inst), true}
    end.

%% The destroy-time set first, then each generation in order, up to the first
%% one nobody published yet: generations are taken in order, so none is
%% published after an absent one, short of a publish racing an eviction. Any
%% instance of the module looks in the generations, whoever published them: a
%% lone process publishes as it goes too.
published(#inst{shared_ir = Key} = Inst, Idx) ->
    case persistent_term:get(Key, undefined) of
        #{Idx := IR} -> {ok, IR};
        _ -> generation(Inst, Idx, 1)
    end.

generation(_Inst, _Idx, N) when N > ?SHARED_IR_GENERATIONS ->
    error;
generation(#inst{shared_ir = ?SHARED_IR_KEY(Hash, Fuse)} = Inst, Idx, N) ->
    case persistent_term:get(?SHARED_IR_GEN_KEY(Hash, Fuse, N), undefined) of
        #{Idx := IR} -> {ok, IR};
        #{} -> generation(Inst, Idx, N + 1);
        undefined -> error
    end.

%% What this process lowered for a shared instance and has not published yet,
%% how big it is, how much it published, and the next generation it tries.
-record(pend, {bodies = [] :: [{non_neg_integer(), [term()]}],
               bytes = 0 :: non_neg_integer(),
               mine = 0 :: non_neg_integer(),
               next = 1 :: pos_integer(),
               stop = false :: boolean()}).

pend(Idx, IR, #inst{id = Id} = Inst) ->
    P0 = case get({wasm_ir_pend, Id}) of
             undefined -> seed(Inst, Idx);
             P -> P
         end,
    case P0 of
        #pend{stop = true} ->
            ok;
        #pend{bodies = Bs, bytes = B} ->
            P1 = P0#pend{bodies = [{Idx, IR} | Bs],
                         bytes = B + erlang:external_size(IR)},
            put({wasm_ir_pend, Id}, maybe_publish(P1, Inst)),
            ok
    end.

%% The first time this process sees the instance shared, what it lowered
%% before then joins what it publishes: it may be the one that lowered most,
%% before anybody else came. What somebody published meanwhile is taken from
%% there instead, which also lets this process's own copy go.
seed(#inst{id = Id} = Inst, Except) ->
    lists:foldl(
      fun(I, #pend{bodies = Bs, bytes = B} = P) ->
              case published(Inst, I) of
                  {ok, Lit} ->
                      _ = replace(Id, I, Lit),
                      P;
                  error ->
                      case held(Id, I) of
                          undefined ->
                              P;
                          IR ->
                              P#pend{bodies = [{I, IR} | Bs],
                                     bytes = B + erlang:external_size(IR)}
                      end
              end
      end, #pend{}, [I || I <- ir_keys(Id), I =/= Except]).

maybe_publish(#pend{bytes = B, mine = M} = P, Inst)
  when B >= max(?SHARED_IR_FLOOR_BYTES, M) ->
    publish_bodies(P, Inst);
maybe_publish(P, _Inst) ->
    P.

%% Publish what is pending as the next free generation, check the module is
%% still the cache's, and point this process's dictionary at the literals so
%% its own copies become garbage. Anything that goes wrong leaves the bodies
%% private, as they always were, and this process stops publishing for this
%% instance.
publish_bodies(#pend{bodies = Bs0} = P, #inst{id = Id} = Inst) ->
    Bs = [B || {I, _} = B <- Bs0, not taken(Inst, Id, I)],
    Done = P#pend{bodies = [], bytes = 0},
    case Bs of
        [] ->
            Done;
        _ ->
            Mine = P#pend.mine + P#pend.bytes,
            %% Not when the literal area cannot take it, which would abort the
            %% node; see `wasm_literal_area'.
            try wasm_literal_area:fits(P#pend.bytes) andalso
                    claim(Inst, P#pend.next, maps:from_list(Bs)) of
                false -> Done#pend{stop = true};
                stop -> Done#pend{stop = true};
                N -> adopt(Inst, N, Bs, Done#pend{mine = Mine, next = N + 1})
            catch
                _:_ -> Done#pend{stop = true}
            end
    end.

%% A body somebody published since this process lowered it.
taken(Inst, Id, I) ->
    case published(Inst, I) of
        {ok, Lit} -> _ = replace(Id, I, Lit), true;
        error -> false
    end.

%% `put_new/2' fails on a key another process took first, so each generation
%% has one publisher; an equal value is a no-op, and that is still the same
%% bodies.
claim(_Inst, N, _Batch) when N > ?SHARED_IR_GENERATIONS ->
    stop;
claim(#inst{shared_ir = ?SHARED_IR_KEY(Hash, Fuse)} = Inst, N, Batch) ->
    try persistent_term:put_new(?SHARED_IR_GEN_KEY(Hash, Fuse, N), Batch) of
        ok -> N
    catch
        error:badarg -> claim(Inst, N + 1, Batch)
    end.

%% The module may have been evicted while this was published: the cache
%% erased what it knew of, and this key is ours to take back.
adopt(#inst{id = Id, shared_ir = ?SHARED_IR_KEY(Hash, Fuse)}, N, Bs, P) ->
    Key = ?SHARED_IR_GEN_KEY(Hash, Fuse, N),
    case persistent_term:get(?CACHED_MODULE_KEY(Hash), undefined) of
        undefined ->
            _ = persistent_term:erase(Key),
            P#pend{stop = true};
        _ ->
            G = persistent_term:get(Key),
            _ = [replace(Id, I, maps:get(I, G)) || {I, _} <- Bs],
            P
    end.

-doc """
Let go of the bodies this process lowered for functions that now run compiled
in this instance.

`wasm_jit` calls it the first time this process caches its entry into the
instance's compiled code, once per process and slot. From then on those
functions run as generated code and their lowered bodies are only weight: on a
long-lived guest that is the only user of its instance, they stay on its heap
and every collection copies them. A function that runs interpreted again, as
when a compiled entry answers `{error, _}` and the call falls back, misses here
and is lowered again, so this costs speed in that rare case and never
correctness. The record of what ran, `executed/1`, is kept, and so is what this
process has not published yet, less the bodies it let go of.
""".
-spec drop_compiled(#inst{}, [non_neg_integer()]) -> ok.
drop_compiled(#inst{id = Id}, Idxs) ->
    %% A body is held in one place or the other, never both.
    case [I || I <- Idxs, erase({wasm_ir, Id, I}) =/= undefined orelse
                              erase({wasm_ir_held, Id, I}) =/= undefined] of
        [] ->
            ok;
        Gone ->
            Was = case get({wasm_ir_dropped, Id}) of
                      undefined -> #{};
                      D -> D
                  end,
            put({wasm_ir_dropped, Id}, maps:merge(Was, maps:from_keys(Gone, []))),
            case get({wasm_ir_pend, Id}) of
                #pend{bodies = [_ | _] = Bs} = P ->
                    Set = maps:from_keys(Gone, []),
                    Keep = [B || {I, _} = B <- Bs, not is_map_key(I, Set)],
                    _ = put({wasm_ir_pend, Id},
                            P#pend{bodies = Keep,
                                   bytes = lists:sum([erlang:external_size(IR)
                                                      || {_, IR} <- Keep])}),
                    ok;
                _ ->
                    ok
            end
    end.

%% Lowering reads the fusion decision from the process dictionary, and nested
%% blocks lower recursively, so the flag is set around the whole call rather
%% than threaded through it. It comes off the instance, not from whatever the
%% calling process happens to have set: the decision belongs to the instance
%% that was built with `fuse => false', and deferring the lowering would
%% otherwise hand it to whichever process called first.
lower(Raw, #inst{limits = L, ctx = Ctx}) ->
    Prev = get(wasm_no_fuse),
    case maps:get(fuse, L, true) of
        false -> put(wasm_no_fuse, true);
        true -> erase(wasm_no_fuse)
    end,
    try ir(Raw, Ctx)
    after
        case Prev of
            undefined -> erase(wasm_no_fuse);
            _ -> put(wasm_no_fuse, Prev)
        end
    end.

%% Locals are zero-initialised, and references start null. Doing this once at
%% instantiation means frame setup is a single `list_to_tuple'.
default_value(i32) -> 0;
default_value(i64) -> 0;
default_value(f32) -> 0.0;
default_value(f64) -> 0.0;
default_value(v128) -> wasm_simd:zero();
%% References start null. A non-nullable local has no default at all, but the
%% validator has already proved it is assigned before it is read, so the value
%% put here is a placeholder that is never observable. A non-nullable table or
%% global does not reach this: both must carry an initialiser expression, which
%% `wasm_validate' enforces.
default_value({ref, _, _}) -> null.

%%% -------------------------------------------------------------------- IR ---

%% Resolve block signatures to plain arities. The interpreter then never needs
%% the type section, and `br' can slice the operand stack by counting alone.
%% A peephole pass then fuses the most common adjacent sequences.
ir({validated, Ann}, Ctx) -> ir(Ann, Ctx);
%% A body kept as bytes is lowered from them, on its first call, in one pass:
%% each instruction straight to its lowered form as it is read, so neither
%% the decoded body nor an unfused one is built, and only the lowered body is
%% kept. See `#func{}'. Unfused, for `fuse => false' and for the compiler, it
%% is decoded first and lowered as instructions are.
ir({code, Bytes} = Body, Ctx) ->
    case get(wasm_no_fuse) of
        true -> ir(wasm_validate_code:strip(Body), Ctx);
        _ -> code(Bytes, [], [], Ctx)
    end;
ir({decoded, _Bytes, Instrs}, Ctx) -> ir(Instrs, Ctx);
ir(Instrs, Ctx) ->
    Lowered = [ir_instr(unann(I), Ctx) || I <- Instrs],
    case get(wasm_no_fuse) of
        true -> Lowered;      % `fuse => false': benchmarking and bug isolation
        _ -> fuse(Lowered)
    end.

%% What `ir/2' answers for the decoded body, read straight from its bytes.
%% `Acc' is the open frame's body lowered so far, newest first, and `Fs' the
%% frames around it, innermost first, each as its opening followed by the
%% body it interrupted. An instruction is lowered and pushed with `push/2',
%% which fuses it as `fuse/1' would; an `end' turns the frame's body around
%% and builds the frame with the functions `ir_instr/2' uses.
%%
%% The instructions bodies are mostly made of are read in the clauses below,
%% each lowered to what `ir_instr/2' answers for it, and an immediate under
%% 128 answers a literal from a table, as a decoded body held literals of the
%% module cache: building them cost more time in collections than reading
%% the bytes did. The other instructions are read by
%% `wasm_decode_code:next/1' and lowered by `ir_instr/2'. `wasm_body_SUITE'
%% checks every clause against the decoder and against lowering what it
%% decodes to.
%%
%% A `local.get' that does not fuse with one before it starts a rule of
%% `fuse/1'. These clauses read as much of the rule as is one byte each and
%% build the fused instruction once, where pushing its instructions one by
%% one builds each shorter one on the way. What they leave unread, `push/2'
%% fuses as it comes, so each may stop short of the longest rule.
code(<<16#20, 0:1, I:7, R/binary>>, [{local_get, _} | _] = Acc, Fs, Ctx) ->
    code(R, push(element(I + 1, ?LOCAL_GET), Acc), Fs, Ctx);
code(<<16#20, 0:1, I:7, 16#41, 0:1, C:7/signed, 16#6A, 16#21, 0:1, T:7,
       R/binary>>, Acc, Fs, Ctx) ->
    code(R, [{lg_const_add_set, I + 1, C, T + 1} | Acc], Fs, Ctx);
code(<<16#20, 0:1, I:7, 16#41, 0:1, C:7/signed, 16#6A, 16#22, 0:1, T:7,
       R/binary>>, Acc, Fs, Ctx) ->
    code(R, [{lg_const_add_tee, I + 1, C, T + 1} | Acc], Fs, Ctx);
code(<<16#20, 0:1, I:7, 16#41, 0:1, C:7/signed, 16#6A, R/binary>>, Acc, Fs,
     Ctx) ->
    code(R, [{lg_const_add, I + 1, C} | Acc], Fs, Ctx);
code(<<16#20, 0:1, I:7, 16#41, 0:1, C:7/signed, R/binary>>, Acc, Fs, Ctx) ->
    code(R, [{lg_const, I + 1, C} | Acc], Fs, Ctx);
%% The `i32.load' and `i32.store' a compiler writes, aligned to four bytes,
%% fused only on a 32-bit memory: `fuse/1' leaves a 64-bit one's alone.
code(<<16#20, 0:1, I:7, 16#20, 0:1, J:7, 16#36, 2, 0:1, O:7, R/binary>>, Acc,
     Fs, Ctx) ->
    Fused = case mem_ir(element(O + 1, element(15, ?MEM_LITERALS)), Ctx) of
                {i32_store, {_, _, _} = MA} ->
                    [{lg_lg_store, I + 1, J + 1, MA} | Acc];
                Store ->
                    [Store, {lg_lg, I + 1, J + 1} | Acc]
            end,
    code(R, Fused, Fs, Ctx);
code(<<16#20, 0:1, I:7, 16#20, 0:1, J:7, R/binary>>, Acc, Fs, Ctx) ->
    code(R, [{lg_lg, I + 1, J + 1} | Acc], Fs, Ctx);
code(<<16#20, 0:1, I:7, 16#28, 2, 0:1, O:7, 16#22, 0:1, T:7, R/binary>>, Acc,
     Fs, Ctx) ->
    Fused = case mem_ir(element(O + 1, element(1, ?MEM_LITERALS)), Ctx) of
                {i32_load, {_, _, _} = MA} ->
                    [{lg_load_tee, I + 1, MA, T + 1} | Acc];
                Load ->
                    [element(T + 1, ?LOCAL_TEE), Load,
                     element(I + 1, ?LOCAL_GET) | Acc]
            end,
    code(R, Fused, Fs, Ctx);
code(<<16#20, 0:1, I:7, R/binary>>, Acc, Fs, Ctx) ->
    code(R, [element(I + 1, ?LOCAL_GET) | Acc], Fs, Ctx);
code(<<16#21, 0:1, I:7, R/binary>>, Acc, Fs, Ctx) ->
    code(R, push(element(I + 1, ?LOCAL_SET), Acc), Fs, Ctx);
code(<<16#22, 0:1, I:7, R/binary>>, Acc, Fs, Ctx) ->
    code(R, push(element(I + 1, ?LOCAL_TEE), Acc), Fs, Ctx);
code(<<16#41, 0:1, C:7/signed, R/binary>>, Acc, Fs, Ctx) ->
    code(R, push(element(C + 65, ?I32_CONST), Acc), Fs, Ctx);
code(<<16#42, 0:1, C:7/signed, R/binary>>, Acc, Fs, Ctx) ->
    code(R, [element(C + 65, ?I64_CONST) | Acc], Fs, Ctx);
code(<<16#0C, 0:1, L:7, R/binary>>, Acc, Fs, Ctx) ->
    code(R, [element(L + 1, ?BR) | Acc], Fs, Ctx);
code(<<16#0D, 0:1, L:7, R/binary>>, Acc, Fs, Ctx) ->
    code(R, push(element(L + 1, ?BR_IF), Acc), Fs, Ctx);
code(<<16#45, 16#0D, 0:1, L:7, R/binary>>, Acc, Fs, Ctx) ->
    code(R, [{eqz_br_if, L} | Acc], Fs, Ctx);
code(<<16#10, 0:1, F:7, R/binary>>, Acc, Fs, Ctx) ->
    code(R, [element(F + 1, ?CALL) | Acc], Fs, Ctx);
%% Two bytes: a function of a large module is called by one, its locals past
%% 127 are read by one, and so is many an address.
code(<<16#10, 1:1, Lo:7, 0:1, Hi:7, R/binary>>, Acc, Fs, Ctx) ->
    code(R, [{call, Lo bor (Hi bsl 7)} | Acc], Fs, Ctx);
code(<<16#20, 1:1, Lo:7, 0:1, Hi:7, R/binary>>, Acc, Fs, Ctx) ->
    code(R, push({local_get, Lo bor (Hi bsl 7)}, Acc), Fs, Ctx);
code(<<16#21, 1:1, Lo:7, 0:1, Hi:7, R/binary>>, Acc, Fs, Ctx) ->
    code(R, push({local_set, Lo bor (Hi bsl 7)}, Acc), Fs, Ctx);
code(<<16#22, 1:1, Lo:7, 0:1, Hi:7, R/binary>>, Acc, Fs, Ctx) ->
    code(R, push({local_tee, Lo bor (Hi bsl 7)}, Acc), Fs, Ctx);
code(<<16#41, 1:1, Lo:7, 0:1, Hi:7/signed, R/binary>>, Acc, Fs, Ctx) ->
    code(R, push({i32_const, Lo bor (Hi bsl 7)}, Acc), Fs, Ctx);
code(<<16#42, 1:1, Lo:7, 0:1, Hi:7/signed, R/binary>>, Acc, Fs, Ctx) ->
    code(R, [{i64_const, Lo bor (Hi bsl 7)} | Acc], Fs, Ctx);
%% Three bytes and more: an address, a constant a compiler folded, or a tag
%% a guest boxes its values with. A body that validated holds no longer
%% encoding, and its last byte's unused bits repeat its sign.
code(<<16#41, 1:1, B0:7, 1:1, B1:7, 0:1, B2:7/signed, R/binary>>, Acc, Fs,
     Ctx) ->
    code(R, push({i32_const, B0 bor (B1 bsl 7) bor (B2 bsl 14)}, Acc), Fs,
         Ctx);
code(<<16#41, 1:1, B0:7, 1:1, B1:7, 1:1, B2:7, 0:1, B3:7/signed, R/binary>>,
     Acc, Fs, Ctx) ->
    C = B0 bor (B1 bsl 7) bor (B2 bsl 14) bor (B3 bsl 21),
    code(R, push({i32_const, C}, Acc), Fs, Ctx);
code(<<16#42, 1:1, B0:7, 1:1, B1:7, 0:1, B2:7/signed, R/binary>>, Acc, Fs,
     Ctx) ->
    code(R, [{i64_const, B0 bor (B1 bsl 7) bor (B2 bsl 14)} | Acc], Fs, Ctx);
code(<<16#42, 1:1, B0:7, 1:1, B1:7, 1:1, B2:7, 0:1, B3:7/signed, R/binary>>,
     Acc, Fs, Ctx) ->
    C = B0 bor (B1 bsl 7) bor (B2 bsl 14) bor (B3 bsl 21),
    code(R, [{i64_const, C} | Acc], Fs, Ctx);
code(<<16#41, 1:1, B0:7, 1:1, B1:7, 1:1, B2:7, 1:1, B3:7,
     0:1, B4:7/signed, R/binary>>, Acc, Fs, Ctx) ->
    C = B0 bor (B1 bsl 7) bor (B2 bsl 14) bor (B3 bsl 21) bor (B4 bsl 28),
    code(R, push({i32_const, C}, Acc), Fs, Ctx);
code(<<16#42, 1:1, B0:7, 1:1, B1:7, 1:1, B2:7, 1:1, B3:7,
     0:1, B4:7/signed, R/binary>>, Acc, Fs, Ctx) ->
    C = B0 bor (B1 bsl 7) bor (B2 bsl 14) bor (B3 bsl 21) bor (B4 bsl 28),
    code(R, [{i64_const, C} | Acc], Fs, Ctx);
code(<<16#42, 1:1, B0:7, 1:1, B1:7, 1:1, B2:7, 1:1, B3:7, 1:1, B4:7,
     0:1, B5:7/signed, R/binary>>, Acc, Fs, Ctx) ->
    C = B0 bor (B1 bsl 7) bor (B2 bsl 14) bor (B3 bsl 21) bor (B4 bsl 28) bor
        (B5 bsl 35),
    code(R, [{i64_const, C} | Acc], Fs, Ctx);
code(<<16#42, 1:1, B0:7, 1:1, B1:7, 1:1, B2:7, 1:1, B3:7, 1:1, B4:7,
     1:1, B5:7, 0:1, B6:7/signed, R/binary>>, Acc, Fs, Ctx) ->
    C = B0 bor (B1 bsl 7) bor (B2 bsl 14) bor (B3 bsl 21) bor (B4 bsl 28) bor
        (B5 bsl 35) bor (B6 bsl 42),
    code(R, [{i64_const, C} | Acc], Fs, Ctx);
code(<<16#42, 1:1, B0:7, 1:1, B1:7, 1:1, B2:7, 1:1, B3:7, 1:1, B4:7,
     1:1, B5:7, 1:1, B6:7, 0:1, B7:7/signed, R/binary>>, Acc, Fs, Ctx) ->
    C = B0 bor (B1 bsl 7) bor (B2 bsl 14) bor (B3 bsl 21) bor (B4 bsl 28) bor
        (B5 bsl 35) bor (B6 bsl 42) bor (B7 bsl 49),
    code(R, [{i64_const, C} | Acc], Fs, Ctx);
code(<<16#42, 1:1, B0:7, 1:1, B1:7, 1:1, B2:7, 1:1, B3:7, 1:1, B4:7,
     1:1, B5:7, 1:1, B6:7, 1:1, B7:7, 0:1, B8:7/signed, R/binary>>,
     Acc, Fs, Ctx) ->
    C = B0 bor (B1 bsl 7) bor (B2 bsl 14) bor (B3 bsl 21) bor (B4 bsl 28) bor
        (B5 bsl 35) bor (B6 bsl 42) bor (B7 bsl 49) bor (B8 bsl 56),
    code(R, [{i64_const, C} | Acc], Fs, Ctx);
code(<<16#42, 1:1, B0:7, 1:1, B1:7, 1:1, B2:7, 1:1, B3:7, 1:1, B4:7,
     1:1, B5:7, 1:1, B6:7, 1:1, B7:7, 1:1, B8:7, 0:1, B9:7/signed, R/binary>>,
     Acc, Fs, Ctx) ->
    C = B0 bor (B1 bsl 7) bor (B2 bsl 14) bor (B3 bsl 21) bor (B4 bsl 28) bor
        (B5 bsl 35) bor (B6 bsl 42) bor (B7 bsl 49) bor (B8 bsl 56) bor
        (B9 bsl 63),
    code(R, [{i64_const, C} | Acc], Fs, Ctx);
code(<<16#0C, 1:1, Lo:7, 0:1, Hi:7, R/binary>>, Acc, Fs, Ctx) ->
    code(R, [{br, Lo bor (Hi bsl 7)} | Acc], Fs, Ctx);
code(<<16#0D, 1:1, Lo:7, 0:1, Hi:7, R/binary>>, Acc, Fs, Ctx) ->
    code(R, push({br_if, Lo bor (Hi bsl 7)}, Acc), Fs, Ctx);
%% A global is lowered as `ir_instr/2' lowers it, from the instruction's
%% literal.
code(<<16#23, 0:1, I:7, R/binary>>, Acc, Fs, Ctx) ->
    code(R, [ir_instr(element(I + 1, ?GLOBAL_GET), Ctx) | Acc], Fs, Ctx);
code(<<16#24, 0:1, I:7, R/binary>>, Acc, Fs, Ctx) ->
    code(R, [ir_instr(element(I + 1, ?GLOBAL_SET), Ctx) | Acc], Fs, Ctx);
code(<<16#6A, R/binary>>, Acc, Fs, Ctx) ->
    code(R, push(i32_add, Acc), Fs, Ctx);
code(<<16#00, R/binary>>, Acc, Fs, Ctx) ->
    code(R, [unreachable | Acc], Fs, Ctx);
code(<<16#01, R/binary>>, Acc, Fs, Ctx) ->
    code(R, [nop | Acc], Fs, Ctx);
code(<<16#0F, R/binary>>, Acc, Fs, Ctx) ->
    code(R, [return | Acc], Fs, Ctx);
code(<<16#1A, R/binary>>, Acc, Fs, Ctx) ->
    code(R, [drop | Acc], Fs, Ctx);
%% `select' with no type, as the decoder answers it.
code(<<16#1B, R/binary>>, Acc, Fs, Ctx) ->
    code(R, [{select, undefined} | Acc], Fs, Ctx);
%% Read here rather than through the decoder, which would build the rest of
%% the body as a new binary and two tuples for each of these.
code(<<16#11, 0:1, T:7, 0:1, Tab:7, R/binary>>, Acc, Fs, Ctx) ->
    code(R, [ir_instr({call_indirect, T, Tab}, Ctx) | Acc], Fs, Ctx);
%% A float constant Erlang can hold is matched as one; an infinity or a NaN
%% is not, and is read as its bits, as the decoder reads it.
code(<<16#43, F:32/little-float, R/binary>>, Acc, Fs, Ctx) ->
    code(R, [ir_instr({f32_const, F}, Ctx) | Acc], Fs, Ctx);
code(<<16#44, F:64/little-float, R/binary>>, Acc, Fs, Ctx) ->
    code(R, [ir_instr({f64_const, F}, Ctx) | Acc], Fs, Ctx);
code(<<16#43, Bits:32/little, R/binary>>, Acc, Fs, Ctx) ->
    I = {f32_const, wasm_num:f32_from_bits(Bits)},
    code(R, [ir_instr(I, Ctx) | Acc], Fs, Ctx);
code(<<16#44, Bits:64/little, R/binary>>, Acc, Fs, Ctx) ->
    I = {f64_const, wasm_num:f64_from_bits(Bits)},
    code(R, [ir_instr(I, Ctx) | Acc], Fs, Ctx);
%% A `block', `loop' or `if' whose type is one byte: none or a number type,
%% whose opening is a literal, or a type index under 64. The others are read
%% by `wasm_decode_code:next/1'.
code(<<Op, 16#40, R/binary>>, Acc, Fs, Ctx) when Op >= 16#02, Op =< 16#04 ->
    code(R, [], [element(1, element(Op - 1, ?OPENINGS)), Acc | Fs], Ctx);
code(<<Op, B, R/binary>>, Acc, Fs, Ctx)
  when Op >= 16#02, Op =< 16#04, B >= 16#7C, B =< 16#7F ->
    code(R, [], [element(16#81 - B, element(Op - 1, ?OPENINGS)), Acc | Fs],
         Ctx);
code(<<Op, 0:2, T:6, R/binary>>, Acc, Fs, Ctx) when Op >= 16#02, Op =< 16#04 ->
    Open = {element(Op - 1, {'$block', '$loop', '$if'}), {typeidx, T}},
    code(R, [], [Open, Acc | Fs], Ctx);
code(<<16#05, R/binary>>, Then, [{'$if', BT}, Acc | Fs], Ctx) ->
    code(R, [], [{'$else', BT, lists:reverse(Then)}, Acc | Fs], Ctx);
code(<<16#0B, R/binary>>, Body, [Open, Acc | Fs], Ctx) ->
    code(R, [closed(Open, lists:reverse(Body), Ctx) | Acc], Fs, Ctx);
code(<<16#0B, _/binary>>, Body, [], _Ctx) ->
    lists:reverse(Body);
%% No immediate and no rule of `fuse/1' starts or extends with one of these,
%% but `i32.eqz', which is pushed as it is and fused with the `br_if' after.
code(<<Op, R/binary>>, Acc, Fs, Ctx) when Op >= 16#45, Op =< 16#C4 ->
    code(R, [element(Op - 16#44, ?NUMERIC) | Acc], Fs, Ctx);
%% A load or store on memory 0 with an offset in one byte, the literal when
%% its alignment is the natural one, as compilers write it, and with an
%% offset in two.
code(<<Op, 0:2, A:6, 0:1, O:7, R/binary>>, Acc, Fs, Ctx)
  when Op >= 16#28, Op =< 16#3E ->
    K = Op - 16#27,
    I = case element(K, ?NATURAL) of
            A -> element(O + 1, element(K, ?MEM_LITERALS));
            _ -> {element(K, ?MEMORY), {A, O, 0}}
        end,
    code(R, push(mem_ir(I, Ctx), Acc), Fs, Ctx);
code(<<Op, 0:2, A:6, 1:1, Lo:7, 0:1, Hi:7, R/binary>>, Acc, Fs, Ctx)
  when Op >= 16#28, Op =< 16#3E ->
    I = {element(Op - 16#27, ?MEMORY), {A, Lo bor (Hi bsl 7), 0}},
    code(R, push(mem_ir(I, Ctx), Acc), Fs, Ctx);
code(Bin, Acc, Fs, Ctx) ->
    case wasm_decode_code:next(Bin) of
        {{'$block', _} = Open, R} -> code(R, [], [Open, Acc | Fs], Ctx);
        {{'$loop', _} = Open, R} -> code(R, [], [Open, Acc | Fs], Ctx);
        {{'$if', _} = Open, R} -> code(R, [], [Open, Acc | Fs], Ctx);
        {{'$try_table', _, _} = Open, R} ->
            code(R, [], [Open, Acc | Fs], Ctx);
        {I, R} -> code(R, push(ir_instr(I, Ctx), Acc), Fs, Ctx)
    end.

%% A frame closed by its `end', from its body lowered.
closed({'$block', BT}, Body, Ctx) -> frame_ir(block, BT, Body, Ctx);
closed({'$loop', BT}, Body, Ctx) -> frame_ir(loop, BT, Body, Ctx);
closed({'$if', BT}, Then, Ctx) -> if_ir(BT, Then, [], Ctx);
closed({'$else', BT, Then}, Else, Ctx) -> if_ir(BT, Then, Else, Ctx);
closed({'$try_table', BT, Catches}, Body, Ctx) ->
    try_ir(BT, Catches, Body, Ctx).

%% `fuse/1', one instruction at a time: an instruction is pushed onto the
%% body lowered so far, newest first, and fused with the newest entry where
%% `fuse/1' would fuse the two. Every longer rule of `fuse/1' extends a
%% shorter one, so growing the newest entry as instructions come gives the
%% longest match from the left, as `fuse/1' finds it. The rules are those of
%% `fuse/1', in the same order.
push(i32_add, [{lg_const, I, C} | Acc]) ->
    [{lg_const_add, I, C} | Acc];
push({local_set, T}, [{lg_const_add, I, C} | Acc]) ->
    [{lg_const_add_set, I, C, T + 1} | Acc];
push({local_tee, T}, [{lg_const_add, I, C} | Acc]) ->
    [{lg_const_add_tee, I, C, T + 1} | Acc];
push({i32_store, {_, _, _} = MA}, [{lg_lg, I, J} | Acc]) ->
    [{lg_lg_store, I, J, MA} | Acc];
push({local_tee, T}, [{lg_load, I, MA} | Acc]) ->
    [{lg_load_tee, I, MA, T + 1} | Acc];
push({i32_load, {_, _, _} = MA}, [{local_get, I} | Acc]) ->
    [{lg_load, I + 1, MA} | Acc];
push({local_get, J}, [{local_get, I} | Acc]) ->
    [{lg_lg, I + 1, J + 1} | Acc];
push({i32_const, C}, [{local_get, I} | Acc]) ->
    [{lg_const, I + 1, C} | Acc];
push({br_if, N}, [i32_eqz | Acc]) ->
    [{eqz_br_if, N} | Acc];
push(I, Acc) ->
    [I | Acc].

%% The validator's annotation, dropped here. The heights it carries are for a
%% compiler assigning operands to slots; this interpreter reads its operands off
%% `#st.stack` and has no use for them yet.
%%
%% Told apart from an instruction by the integer at the head: an annotated
%% instruction is `{Height, Instr}` or `{Height, Base, Instr}`, and no
%% instruction is a tuple whose first element is a number. So a body that was
%% never validated passes through unchanged rather than being misread, which
%% matters because `wasm_wat` builds modules the validator has not seen.
unann({H, _Base, I}) when is_integer(H) -> I;
unann({H, I}) when is_integer(H) -> I;
unann(I) -> I.

%% Superinstructions.
%%
%% Chosen from measured frequencies over ~25000 instructions of real Rust and
%% clang output, not from guesswork. In that sample `local.get' alone is 28.3%
%% of the stream and `i32.const' another 17.6%, and the pairs and triples below
%% are the most common adjacencies:
%%
%% ```
%%   local.get, i32.const              2069   8.3% of pairs
%%   local.get, local.get              1860   7.4%
%%   local.get, i32.const, i32.add      887   3.6% of triples  (address maths)
%%   local.get, i32.load                768   3.1%
%%   i32.eqz, br_if                     383   1.5%
%% ```
%%
%% Rebuilt over 45,810 instructions of the same kind of output before the
%% longer rules below were chosen, because guessing at them from one benchmark
%% loop produced a different and wrong set. What that showed is that the
%% valuable extensions are not new pairs but the *consumers* of the rules
%% already here, which the greedy left-to-right match leaves stranded:
%%
%% ```
%%   after local.get local.get      i32.store   667   the top successor by far
%%   after local.get i32.load       local.tee   542   the only common one
%%   after local.get i32.const i32.add
%%                                  local.set   304
%%                                  local.tee   253
%% ```
%%
%% A new *pair* would mostly steal instructions the existing rules already
%% fuse, which is why the frequency of a pair on its own says little: what
%% matters is whether the instruction it consumes had anywhere else to go.
%%
%% Only straight-line sequences are fused. A sequence like `br_if, local.get'
%% is a frequent adjacency but must never be merged: the `local.get' runs only
%% when the branch is not taken. Every fusion here has both instructions always
%% executing, in the same order, with the same traps.
%%
%% Longest match first, so triples are not stolen by the pair rules and quads
%% are not stolen by the triples.
fuse([{local_get, I}, {i32_const, C}, i32_add, {local_set, T} | R]) ->
    [{lg_const_add_set, I + 1, C, T + 1} | fuse(R)];
fuse([{local_get, I}, {i32_const, C}, i32_add, {local_tee, T} | R]) ->
    [{lg_const_add_tee, I + 1, C, T + 1} | fuse(R)];
fuse([{local_get, I}, {i32_const, C}, i32_add | R]) ->
    [{lg_const_add, I + 1, C} | fuse(R)];
%% The address is the first local, the value the second: `i32.store' pops the
%% value it was given last.
fuse([{local_get, I}, {local_get, J}, {i32_store, {_, _, _} = MA} | R]) ->
    [{lg_lg_store, I + 1, J + 1, MA} | fuse(R)];
fuse([{local_get, I}, {i32_load, {_, _, _} = MA}, {local_tee, T} | R]) ->
    [{lg_load_tee, I + 1, MA, T + 1} | fuse(R)];
%% Only the 32-bit memarg fuses. A 64-bit memory tags its memarg with a fourth
%% element, and the fused form has no room for the width; leaving those two
%% instructions unfused costs one extra dispatch on a path memory64 modules
%% take anyway.
fuse([{local_get, I}, {i32_load, {_, _, _} = MA} | R]) ->
    [{lg_load, I + 1, MA} | fuse(R)];
fuse([{local_get, I}, {local_get, J} | R]) ->
    [{lg_lg, I + 1, J + 1} | fuse(R)];
fuse([{local_get, I}, {i32_const, C} | R]) ->
    [{lg_const, I + 1, C} | fuse(R)];
fuse([i32_eqz, {br_if, N} | R]) ->
    [{eqz_br_if, N} | fuse(R)];
fuse([I | R]) -> [I | fuse(R)];
fuse([]) -> [].

ir_instr({block, BT, Body}, Ctx) ->
    frame_ir(block, BT, ir(Body, Ctx), Ctx);
ir_instr({loop, BT, Body}, Ctx) ->
    frame_ir(loop, BT, ir(Body, Ctx), Ctx);
ir_instr({try_table, BT, Catches, Body}, Ctx) ->
    try_ir(BT, Catches, ir(Body, Ctx), Ctx);
ir_instr({if_, BT, Then, Else}, Ctx) ->
    if_ir(BT, ir(Then, Ctx), ir(Else, Ctx), Ctx);
%% Memory instructions carry their memory's address width, resolved here
%% because the interpreter must not pay a lookup per access. `i32' memories
%% keep the three-element memarg they already had, so nothing changes for them.
%%
%% A vector load or store shares this shape but not this handling: its result
%% is a lane pattern rather than a scalar, so it is tagged with the number of
%% bytes it touches and handed to `wasm_simd'.
ir_instr({Op, {_Align, Offset, M}} = I, Ctx) when is_atom(Op) ->
    case wasm_validate_simd:mem_op(Op) of
        {load, Natural} ->
            {simd_load, Op, Offset, M, addr_width(M, Ctx), 1 bsl Natural};
        {store, _} ->
            {simd_store, Offset, M, addr_width(M, Ctx)};
        false ->
            case wasm_validate_atomic:mem_op(Op) of
                %% Tagged with its kind and width so the interpreter never
                %% parses an instruction name, and never has to tell an atomic
                %% memory argument from an ordinary one at run time.
                {Kind, T, Width} ->
                    {atomic, Kind, Width, T, Offset, M, addr_width(M, Ctx)};
                false ->
                    mem_ir(I, Ctx)
            end
    end;
ir_instr({memory_grow, M} = I, Ctx) -> width_tagged(I, M, Ctx);
ir_instr({memory_fill, M} = I, Ctx) -> width_tagged(I, M, Ctx);
%% `memory.copy' is the one bulk operation that names two memories, and under
%% multiple memories they may have different index types. Both widths are
%% resolved here so the interpreter does not have to look either of them up.
ir_instr({memory_copy, D, S}, Ctx) ->
    case {addr_width(D, Ctx), addr_width(S, Ctx)} of
        {32, 32} -> {memory_copy, D, S};
        {DW, SW} -> {memory_copy, D, S, DW, SW}
    end;
ir_instr({memory_init, _, M} = I, Ctx) -> width_tagged(I, M, Ctx);
%% - vectors ---------------------------------------------------------------
%% Vector instructions are tagged by *shape* here so the interpreter dispatches
%% on the shape rather than testing 240 atoms. The shape comes from the same
%% type table the validator uses, so the two cannot drift apart.
%% A global that another module can observe is a cell. An immutable global, and
%% a mutable one that is neither shared nor an integer, stays an inline value,
%% a tuple read. Deciding it here keeps the cost of a cell off every other
%% global.
ir_instr({global_get, I}, #ctx{shared_globals = Sh}) when is_map_key(I, Sh) ->
    {global_get_ref, I};
ir_instr({global_set, I}, #ctx{shared_globals = Sh}) when is_map_key(I, Sh) ->
    {global_set_ref, I};
%% A mutable integer global nothing else can see is a slot of the counter
%% array, so neither tier rebuilds `#mut{}' to write it. Both tiers are given
%% the word's index and read and write it without a call: the interpreter
%% through the instance its state holds, generated code through the one it
%% was entered with. Reached through the handle in `#mut.globals' as a cell
%% is, a read cost an interpreted Rust guest, which reads its stack pointer in
%% most functions, about 4% (`test/audit/PERF.md').
ir_instr({global_get, I}, #ctx{slot_globals = Sl}) when is_map_key(I, Sl) ->
    {global_get_slot, ?IX_GLOBALS + map_get(I, Sl)};
ir_instr({global_set, I}, #ctx{slot_globals = Sl}) when is_map_key(I, Sl) ->
    {global_set_slot, ?IX_GLOBALS + map_get(I, Sl)};
%% The label list becomes a tuple. Selecting one was `length/1' and then
%% `lists:nth/2', two walks of the list on every dispatch, where a tuple makes
%% it `tuple_size/1' and `element/2' and neither depends on how many labels
%% there are. A jump table with one entry pays the same as one with a hundred,
%% which is the shape a `switch' compiles to.
ir_instr({br_table, Labels, Default}, _Ctx) ->
    {br_table, list_to_tuple(Labels), Default};
ir_instr({v128_const, _} = I, _Ctx) -> I;
ir_instr({i8x16_shuffle, _} = I, _Ctx) -> I;
ir_instr({Op, {_Align, Offset, M}, Lane}, Ctx) when is_atom(Op) ->
    {Dir, Natural, _} = wasm_validate_simd:lane_mem_op(Op),
    simd_mem(Dir, Op, Offset, M, Natural, Lane, Ctx);
ir_instr({Op, Lane}, Ctx) when is_atom(Op), is_integer(Lane) ->
    case wasm_validate_simd:lane_op(Op) of
        {_, [v128], _} -> {simd_lane, Op, Lane};
        {_, [v128, _], _} -> {simd_replace, Op, Lane};
        false -> ir_default({Op, Lane}, Ctx)
    end;
ir_instr(Op, _Ctx) when is_atom(Op) ->
    case wasm_validate_simd:type_of(Op) of
        {[v128, v128], _} -> {simd_binary, Op};
        {[v128, i32], [v128]} -> {simd_shift, Op};
        {[v128, v128, v128], _} -> {simd_ternary, Op};
        {[v128], _} -> {simd_unary, Op};
        {[_], [v128]} -> {simd_splat, Op};
        false -> Op
    end;
ir_instr(I, Ctx) -> ir_default(I, Ctx).

ir_default(I, _Ctx) -> I.

%% Vector loads and stores read or write exactly `1 bsl Natural' bytes, which
%% is why the natural alignment doubles as the access width: `v128.load32_splat'
%% has natural alignment 2 and reads four bytes.
simd_mem(load, Op, Offset, M, Natural, Lane, Ctx) ->
    {simd_load_lane, Op, Offset, M, addr_width(M, Ctx), 1 bsl Natural, Lane};
simd_mem(store, Op, Offset, M, _Natural, Lane, Ctx) ->
    {simd_store_lane, Op, Offset, M, addr_width(M, Ctx), Lane}.

width_tagged(I, M, Ctx) ->
    case addr_width(M, Ctx) of
        32 -> I;
        64 -> erlang:append_element(I, 64)
    end.

%% A scalar load or store: as it is on a 32-bit memory, which builds nothing,
%% and with its memory argument tagged with the width on a 64-bit one.
mem_ir({Op, {Align, Offset, M}} = I, Ctx) ->
    case addr_width(M, Ctx) of
        32 -> I;
        64 -> {Op, {Align, Offset, M, 64}}
    end.

addr_width(M, #ctx{mems = Ms}) when M < tuple_size(Ms) ->
    #memtype{limits = #limits{index_type = T}} = element(M + 1, Ms),
    case T of i32 -> 32; i64 -> 64 end;
addr_width(_, _) -> 32.

%% For the compiler only (`compiler_ir/2'), the frame with its types appended.
%% The four instructions that hold a body, from bodies already lowered.
frame_ir(Kind, BT, Body, Ctx) ->
    {NPar, NRes} = arity(BT, Ctx),
    typed({Kind, NPar, NRes, Body}, BT, Ctx).

try_ir(BT, Catches, Body, Ctx) ->
    {NPar, NRes} = arity(BT, Ctx),
    {try_table, NPar, NRes, Catches, Body}.

if_ir(BT, Then, Else, Ctx) ->
    {NPar, NRes} = arity(BT, Ctx),
    typed({if_, NPar, NRes, Then, Else}, BT, Ctx).

typed(Frame, BT, Ctx) ->
    case get(wasm_typed_frames) of
        true -> erlang:append_element(Frame, frame_types(BT, Ctx));
        _ -> Frame
    end.

frame_types(empty, _Ctx) -> {[], []};
frame_types({valtype, T}, _Ctx) -> {[], [T]};
frame_types({typeidx, I}, #ctx{types = Ts}) ->
    #functype{params = P, results = R} = unwrap_func(element(I + 1, Ts)),
    {P, R}.

arity(empty, _Ctx) -> {0, 0};
arity({valtype, _}, _Ctx) -> {0, 1};
arity({typeidx, I}, #ctx{types = Ts}) ->
    #functype{params = P, results = R} = unwrap_func(element(I + 1, Ts)),
    {length(P), length(R)}.

%%% -------------------------------------------------------------- segments ---

%% A tag is an identity, not a value: two modules that import the same tag must
%% agree that a `throw' from one is caught by a `catch' in the other, and two
%% distinct tags with identical types must stay distinct. A bare reference is
%% all that takes, since a tag has no mutable content.
build_tags(#module{imports = Imports, tags = Tags}, Provided, Ctx) ->
    Imported = [import_tag(I, Provided, Ctx)
                || #import{desc = {tag, _}} = I <- Imports],
    Own = [{wasm_tag, make_ref(), tag_canon(T, Ctx), tag_type(T, Ctx)}
           || T <- Tags],
    list_to_tuple(Imported ++ Own).

tag_type(#tagtype{type = T}, Ctx) -> functype_at(T, Ctx).

%% A tag is identified by the *canonical* identity of its type, not by the
%% type's shape. Two structurally identical types in one recursive group are
%% different types, so a tag declared with one must not link against a tag
%% declared with the other.
tag_canon(#tagtype{type = T}, #ctx{canon = C}) -> element(T + 1, C).

functype_at(Idx, #ctx{types = Ts}) -> unwrap_func(element(Idx + 1, Ts)).

canon_at(Idx, #ctx{canon = C}) -> element(Idx + 1, C).

%% Every type this one is a subtype of, canonically.
%%
%% Carried with the function because `call_indirect' requires the callee's type
%% to be a *subtype* of the declared one, and the callee may live in another
%% module whose supertype indices mean nothing here.
canon_supers(Idx, #ctx{types = Ts, canon = C}) ->
    wasm_types:canon_supers(Idx, Ts, C).

%% Compared on canonical identity. A `#functype{}' naming `{type, 3}' means
%% whatever type index 3 is *in its own module*, so comparing the records
%% directly makes two modules disagree about types they both got from a third.
same_signature(undefined, _Want) -> true;
same_signature({_, Supers, _}, {Want, _, _}) -> lists:member(Want, Supers);
same_signature(_, _) -> false.

unwrap_func(#subtype{body = #functype{} = F}) -> F.

import_tag(#import{module = Mod, name = Name, desc = {tag, TT}}, Provided, Ctx) ->
    Want = tag_canon(TT, Ctx),
    case maps:get({Mod, Name}, Provided, undefined) of
        undefined -> link_missing(Mod, Name);
        {wasm_tag, _Id, Want, _FT} = Tag -> Tag;
        Other ->
            wasm_error:link_error(incompatible_import_type,
                                  <<"incompatible import type">>,
                                  #{where => {tag, Mod, Name},
                                    declared => Want, provided => Other})
    end.

build_globals(#module{imports = Imports, globals = Globals}, Provided, Inst,
              #ctx{shared_globals = Shared, slot_globals = Slots}, Holder) ->
    Imported = [hold_global(import_global(I, Provided), Holder)
                || #import{desc = {global, _}} = I <- Imports],
    NImported = length(Imported),
    %% Each initialiser sees the globals evaluated before it, which is exactly
    %% the scope the validator enforced. An initialiser reading an imported
    %% global reads through its cell, so `eval_const' is given values: a map
    %% of them, which each global adds its own to, and the globals themselves
    %% newest first, turned round once. Dereferencing and appending to a tuple
    %% of all of them for each one made a module of n globals cost n squared.
    Values0 = maps:from_list(lists:enumerate(0, [wasm_global:value(G)
                                                 || G <- Imported])),
    {Gs, _} = lists:foldl(
      fun({Offset, #global{init = Init}}, {Acc, Values}) ->
          V = eval_const(Init, Values, Inst),
          Idx = NImported + Offset,
          %% A global this module exports has to be a cell from the start:
          %% `wasm:extern/2' cannot hand out a reference to a tuple slot.
          %% One nothing else can see, if it is an integer, is a slot of the
          %% counter array, written in place from here on.
          G = case {maps:is_key(Idx, Shared), maps:find(Idx, Slots)} of
                  {true, _} -> wasm_global:new(V, #{holder => Holder});
                  {false, {ok, N}} -> slot(Inst, N, V);
                  {false, error} -> V
              end,
          {[G | Acc], Values#{Idx => V}}
      end, {lists:reverse(Imported), Values0}, lists:enumerate(0, Globals)),
    list_to_tuple(lists:reverse(Gs)).

slot(#inst{version = Ref}, N, V) ->
    ok = atomics:put(Ref, ?IX_GLOBALS + N, V),
    wasm_global:slot(Ref, ?IX_GLOBALS + N).

%% Only a mutable global crosses the boundary as a cell; an immutable one is a
%% value with no lifetime of its own to hold.
hold_global(G, {Token, Owner}) ->
    case wasm_global:is_global(G) of
        false -> G;
        true ->
            case wasm_global:acquire(G, Token, Owner) of
                ok -> G;
                {error, _} ->
                    wasm_error:link_error(incompatible_import_type,
                                          <<"global has been released">>,
                                          #{where => global})
            end
    end.

%% Globals as plain values, for the constant-expression evaluator.
deref(Globals) ->
    list_to_tuple([wasm_global:value(G) || G <- tuple_to_list(Globals)]).

%% An imported global must match in both value type and mutability. Mutability
%% matters in both directions: importing a mutable global as immutable would
%% let the module observe changes it believes cannot happen, and the reverse
%% would let it write where the provider expects a constant.
%% An import may arrive in one of three shapes, and the shape is part of the
%% check.
%%
%% `wasm:extern/2' tags a global with its declared type, because a bare value
%% cannot say whether it is `funcref', `(ref func)' or `(ref $t)'. A mutable
%% global additionally hands over its cell rather than a snapshot. An embedder
%% passing a bare term gets the older, weaker check: the value's shape, and
%% immutable by construction, since there was never a way to write to it.
import_global(#import{module = Mod, name = Name,
                      desc = {global, #globaltype{valtype = VT, mut = Mut}}},
              Provided) ->
    case maps:get({Mod, Name}, Provided, undefined) of
        undefined -> link_missing(Mod, Name);
        {wasm_global, Cell, #globaltype{valtype = Actual, mut = var}} ->
            check_mutability(Mut, var, Mod, Name),
            %% A mutable global is invariant: the importer may write to it, so
            %% a subtype would let it store a value the exporter's type forbids.
            check_global_type(Actual =:= VT, Mod, Name, Actual, VT),
            Cell;
        {wasm_global_const, Value, #globaltype{valtype = Actual, mut = const}} ->
            check_mutability(Mut, const, Mod, Name),
            check_global_type(subtype(Actual, VT), Mod, Name, Actual, VT),
            Value;
        V ->
            check_mutability(Mut, const, Mod, Name),
            check_global_type(value_matches(VT, V), Mod, Name, unknown, VT),
            V
    end.

check_mutability(var, var, _Mod, _Name) -> ok;
check_mutability(const, const, _Mod, _Name) -> ok;
check_mutability(Declared, _Got, Mod, Name) ->
    wasm_error:link_error(incompatible_import_type,
                          <<"incompatible import type">>,
                          #{where => {global, Mod, Name},
                            reason => mutability_mismatch, declared => Declared}).

check_global_type(true, _Mod, _Name, _Actual, _Declared) -> ok;
check_global_type(false, Mod, Name, Actual, Declared) ->
    wasm_error:link_error(incompatible_import_type,
                          <<"incompatible import type">>,
                          #{where => {global, Mod, Name},
                            declared => Declared, provided => Actual}).

%% Subtyping outside the validator's operand stack. Reference types are the
%% only ones with a non-trivial relation, so everything else is equality.
subtype(T, T) -> true;
subtype({ref, N1, H1}, {ref, N2, H2}) ->
    (N1 =:= N2 orelse N2 =:= null) andalso heap_subtype(H1, H2);
subtype(_, _) -> false.

heap_subtype(H, H) -> true;
heap_subtype(nofunc, H) -> is_func_heap(H);
heap_subtype(noextern, extern) -> true;
heap_subtype({type, _}, func) -> true;
heap_subtype(_, _) -> false.


-doc """
Does this Erlang term satisfy that WebAssembly value type?

The embedder hands over a bare term, for an imported global or for a call
argument, so the check is on the value's shape rather than on a declared type it
does not carry.
""".
-spec value_matches(term(), term()) -> boolean().
value_matches(i32, V) -> is_integer(V);
value_matches(i64, V) -> is_integer(V);
value_matches(f32, V) -> is_float(V) orelse is_float_special(V);
value_matches(f64, V) -> is_float(V) orelse is_float_special(V);
value_matches(v128, V) -> wasm_simd:is_v128(V);
%% Only a nullable reference may be satisfied by null.
value_matches({ref, null, _}, null) -> true;
value_matches({ref, _, H}, {funcref, _}) -> is_func_heap(H);
%% A `funcref' carries its defining instance since 0.2.0. Matching only the
%% bare two-element form rejected every reference an instance actually produces.
value_matches({ref, _, H}, {funcref, _, _}) -> is_func_heap(H);
value_matches({ref, _, extern}, _) -> true;
value_matches(_, _) -> false.

is_func_heap(func) -> true;
is_func_heap({type, _}) -> true;
is_func_heap(nofunc) -> true;
is_func_heap(_) -> false.

is_float_special(infinity) -> true;
is_float_special(neg_infinity) -> true;
is_float_special({nan, _, _}) -> true;
is_float_special(_) -> false.

%% Every memory this instance can reach gets a holder token in its name,
%% whether the instance made it or imported it. During the build that token is
%% the build's; it becomes the instance's when the build succeeds. That is what makes destroying
%% one importer harmless to the others: the token goes, the memory stays as
%% long as anybody else holds it, and destroying the same instance twice
%% removes a token that is already absent.
%%
%% Importing the same memory through two slots takes one token, not two,
%% because the token is the same value both times.
%%
%% `MemOpts' is what a caller asks of each memory the module defines, by memory
%% index. Empty for everything else, which gets the memory the module
%% declares.
%% The kind of memory 0, which names the compiled unit the instance may run
%% (`wasm_jit:key/1'), in the limits before anything keeps the record: a
%% function reference carries it as it is here. Read off the memory handed in
%% when memory 0 is imported, and off its options when the module defines it.
%% `words64' is not written, so nothing changes for an instance on one. A
%% missing or wrong import is `build_mems/5''s to report.
with_memory_kind(Limits, #module{imports = Imports}, Provided, MemOpts) ->
    Kind = case [I || #import{desc = {mem, _}} = I <- Imports] of
               [#import{module = Mod, name = Name} | _] ->
                   Mem = maps:get({Mod, Name}, Provided, undefined),
                   case wasm_memory:is_mem(Mem) of
                       true -> wasm_memory:kind(Mem);
                       false -> words64
                   end;
               [] ->
                   maps:get(kind, maps:get(0, MemOpts, #{}), words64)
           end,
    case Kind of
        words64 -> Limits;
        _ -> Limits#{memory_kind => Kind}
    end.

build_mems(#module{imports = Imports, mems = Mems}, Provided,
           #ctx{shared_mems = Shared}, Holder, MemOpts) ->
    Imported = [hold(import_memory(I, Provided), Holder)
                || #import{desc = {mem, _}} = I <- Imports],
    N = length(Imported),
    Own = [new_memory(MT, maps:is_key(N + I, Shared), Holder,
                      maps:get(N + I, MemOpts, #{}))
           || {I, MT} <- lists:enumerate(0, Mems)],
    list_to_tuple(Imported ++ Own).

%% A memory whose last holder released it between the embedder reading it out
%% and this instance importing it is not a memory to link against.
hold(Mem, {Token, Owner}) ->
    case wasm_memory:acquire(Mem, Token, Owner) of
        ok ->
            Mem;
        {error, instance_limit} ->
            %% An imported memory never passes through `new_memory/2', so this
            %% is the only place a limit can see it. It is exhaustion, not a
            %% link error: the module and the import match, there is just not
            %% enough allowance to hold it.
            wasm_error:exhaustion(memory_limit,
                                  #{requested => wasm_memory:size_pages(Mem)});
        {error, _} ->
            wasm_error:link_error(incompatible_import_type,
                                  <<"memory has been released">>,
                                  #{where => memory})
    end.

%% An imported memory must satisfy the limits the module declared: at least the
%% minimum it expects, and no larger a maximum than it allows. Skipping this is
%% the classic embedding hole. A module compiled against `(memory 2)' indexes
%% freely below 128 KiB; hand it a one-page memory and every access past the
%% first page traps at best, and at worst the module's own bounds reasoning is
%% simply wrong.
import_memory(#import{module = Mod, name = Name,
                      desc = {mem, #memtype{limits = Want}}}, Provided) ->
    case maps:get({Mod, Name}, Provided, undefined) of
        undefined ->
            link_missing(Mod, Name);
        Mem ->
            check_kind(wasm_memory:is_mem(Mem), memory, Mod, Name, Mem),
            Got = wasm_memory:limits(Mem),
            check_shared_match(Want, Got, {memory, Mod, Name}),
            check_limits_match(Want, Got, {memory, Mod, Name}),
            Mem
    end.

%% Sharing has to match exactly, in both directions. A module that imports a
%% memory as shared will use atomics and `wait' on it, and a module that imports
%% one as unshared may assume nothing else can write it. Neither is safe to
%% satisfy with the other kind, so this is not a "at least as permissive"
%% comparison like the limits below it.
check_shared_match(#limits{shared = Want}, #limits{shared = Want}, _What) -> ok;
check_shared_match(#limits{shared = Want}, _Got, What) ->
    wasm_error:link_error(incompatible_import_type,
                          <<"incompatible import type">>,
                          #{what => What, wanted_shared => Want}).

%% The provided entity must be *at least as permissive* as the import declares:
%% its minimum no smaller, and its maximum no larger (an absent maximum being
%% unbounded, and so acceptable only if the import is unbounded too).
check_limits_match(#limits{min = WantMin, max = WantMax, index_type = WantIdx},
                   #limits{min = GotMin, max = GotMax, index_type = GotIdx},
                   Where) ->
    %% The index type has to be identical, not merely compatible: a 32-bit
    %% memory handed to a module expecting a 64-bit one would silently truncate
    %% every address the module computes.
    case WantIdx =:= GotIdx of
        true -> ok;
        false ->
            wasm_error:link_error(incompatible_import_type,
                                  <<"incompatible import type">>,
                                  #{where => Where, reason => index_type_mismatch,
                                    declared => WantIdx, provided => GotIdx})
    end,
    case GotMin >= WantMin of
        true -> ok;
        false ->
            wasm_error:link_error(incompatible_import_type,
                                  <<"incompatible import type">>,
                                  #{where => Where, reason => minimum_too_small,
                                    declared => WantMin, provided => GotMin})
    end,
    case {WantMax, GotMax} of
        {undefined, _} -> ok;
        {_, undefined} ->
            wasm_error:link_error(incompatible_import_type,
                                  <<"incompatible import type">>,
                                  #{where => Where, reason => unbounded_maximum,
                                    declared => WantMax});
        {W, G} when G =< W -> ok;
        {W, G} ->
            wasm_error:link_error(incompatible_import_type,
                                  <<"incompatible import type">>,
                                  #{where => Where, reason => maximum_too_large,
                                    declared => W, provided => G})
    end.

%% The embedder hands over a bare Erlang term, so an import may be satisfied
%% with something of entirely the wrong kind. That is a link error, not an
%% internal one: nothing the embedder passes may raise out of the runtime.
check_kind(true, _Kind, _Mod, _Name, _V) -> ok;
check_kind(false, Kind, Mod, Name, V) ->
    wasm_error:link_error(incompatible_import_type,
                          <<"incompatible import type">>,
                          #{where => {Kind, Mod, Name}, reason => wrong_kind,
                            provided => V}).

link_missing(Mod, Name) ->
    wasm_error:link_error(unknown_import, <<"unknown import">>,
                          #{module => Mod, name => Name}).

new_memory(#memtype{limits = #limits{min = Min} = Limits}, Observable,
           {Token, Owner}, Extra) ->
    Asked = memory_extra(Extra),
    case wasm_memory:create(Limits, Asked#{observable => Observable,
                                           holder => {Token, Owner}}) of
        {ok, Mem} -> Mem;
        %% The image the memory was to be laid over was released before the
        %% restore reached it.
        {error, gone} ->
            wasm_error:invalid(snapshot_invalidated,
                               ~"this image has been released", #{});
        {error, _Why} ->
            wasm_error:exhaustion(memory_limit, #{requested => Min})
    end.

%% An image is laid under a memory only when the keeper holds a record of it,
%% which a restore's always is. A test build may lay one without, to test the
%% representation alone.
-ifdef(TEST).
memory_extra(Extra) -> Extra.
-else.
memory_extra(#{image_res := Img} = Extra) when Img =/= undefined -> Extra;
memory_extra(Extra) -> maps:without([image, image_res], Extra).
-endif.

build_tables(#module{imports = Imports, tables = Tables}, Provided, Globals,
             Inst, Holder) ->
    Imported = [hold_table(import_table(I, Provided), Holder)
                || #import{desc = {table, _}} = I <- Imports],
    Own = [new_table(T, Globals, Inst, Holder) || T <- Tables],
    list_to_tuple(Imported ++ Own).

hold_table(Table, {Token, Owner}) ->
    case wasm_table:acquire(Table, Token, Owner) of
        ok -> Table;
        {error, _} ->
            wasm_error:link_error(incompatible_import_type,
                                  <<"table has been released">>,
                                  #{where => table})
    end.

%% Tables are represented as plain tuples, so only the size is observable from
%% the value itself. The element type is checked against the declaration where
%% the provider is another instance, which is where a mismatch could actually
%% arise; a bare tuple from an embedder is taken on trust and documented as such.
import_table(#import{module = Mod, name = Name,
                     desc = {table, #tabletype{limits = Want,
                                               elemtype = WantET}}}, Provided) ->
    case maps:get({Mod, Name}, Provided, undefined) of
        undefined -> link_missing(Mod, Name);
        Table ->
            check_kind(wasm_table:is_table(Table), table, Mod, Name, Table),
            %% The table carries the limits it was declared with, so the same
            %% check applies as for a memory. Its *current* size is what the
            %% minimum is checked against, since a table that has already grown
            %% past its declared minimum still satisfies an importer asking for
            %% no more than that.
            #limits{max = Max, index_type = IdxType} = wasm_table:limits(Table),
            Got = #limits{min = wasm_table:size(Table), max = Max,
                          index_type = IdxType},
            check_limits_match(Want, Got, {table, Mod, Name}),
            %% A table is read *and* written through, so its element type is
            %% invariant: a subtype would let the importer read out something
            %% the exporter's type forbids, and a supertype would let it write
            %% one in.
            check_global_type(wasm_table:elemtype(Table) =:= WantET, Mod, Name,
                              wasm_table:elemtype(Table), WantET),
            Table
    end.

%% Tables are `array', not a flat tuple.
%%
%% A tuple gives O(1) reads, which looks right because `call_indirect' reads on
%% every dynamic call. But it makes every write copy the whole table: measured
%% on 10000 elements, 1000 scattered `table.set' calls cost 3779 us against 17
%% us for `array', and a bulk fill built from sequential `setelement' is O(n^2).
%% For untrusted code that is a denial-of-service vector, not just a slow path.
%%
%% `array' reads cost 5.3 ns against 1.9 ns for `element/2', but an indirect
%% call also does a type check, a fuel charge and frame setup, so the 3.4 ns
%% difference is a few percent of the operation rather than its cost. Luerl
%% reaches the same conclusion for Lua's integer-keyed table part.
new_table(#tabletype{elemtype = ET, init = Init} = TT, Globals, Inst, Holder) ->
    Fill = case Init of
               undefined -> default_value(ET);
               Expr -> eval_const(Expr, Globals, Inst)
           end,
    %% The declaration goes into the table, so `table.grow' refuses past the
    %% maximum wherever the table ends up being used, including in a module
    %% that imported it and cannot see the declaration.
    %%
    %% A table is a reference, not a value: exporting one and importing it
    %% elsewhere must give both instances the same table, not two copies.
    wasm_table:new(TT, Fill, #{holder => Holder}).

elem_values(#elem{init = Inits}, Globals, Inst, true) ->
    [eval_const(Expr, Globals, Inst) || Expr <- Inits];
%% A restore: an active or declarative segment is dropped once instantiation is
%% done, so nothing can read its values, and the image supplies the tables they
%% would have filled. Only the count is needed, for the bounds decision
%% `init_table/5' still makes. CPython's are six thousand function references,
%% each resolved and remembered for nothing on every restore.
elem_values(#elem{mode = passive} = E, Globals, Inst, false) ->
    elem_values(E, Globals, Inst, true);
elem_values(#elem{init = Inits}, _Globals, _Inst, false) ->
    [null || _ <- Inits].

%% Active segments are copied into memory and tables at instantiation. The
%% specification requires bounds to be checked here, so a module whose data
%% segment does not fit fails to instantiate rather than trapping later.
%%
%% `Write` is `false` when a snapshot is about to be laid over this instance.
%% Every byte an active segment would write is then overwritten by the image,
%% and the memory underneath is already zero, so writing it costs a restore
%% twice: once to write it and once to fill it back to zero. What is *not*
%% skipped is the bounds decision. It is part of instantiation and it traps, so
%% a module whose segment does not fit has to fail the same way whether or not
%% an image follows; skipping it would make the refusal depend on every image
%% having come from a live capture of a module that had already passed it.
%%
%% Passive segments are untouched either way: `memory.init` can name one at any
%% point after a restore, and the image carries only which ones were dropped.
init_segments(#module{elems = Elems, datas = Datas}, _Inst, Mut0, ElemVals,
              Write) ->
    %% An offset reads only immutable globals, which writing a segment does
    %% not change, so their values are read once here, not once a segment:
    %% that made a module of n globals and n segments cost n squared.
    Values = deref(Mut0#mut.globals),
    Mut1 = lists:foldl(
             fun({#elem{mode = {active, TableIdx, Offset}}, Vals}, M) ->
                     Base = eval_const_addr(Offset, Values),
                     init_table(M, TableIdx, Base, Vals, Write);
                ({#elem{}, _}, M) -> M
             end, Mut0, lists:zip(Elems, ElemVals)),
    %% Active element segments are dropped after initialisation, and so are
    %% declarative ones: those exist only to make functions referenceable and
    %% have no contents at run time, so a `table.init' naming one must trap
    %% rather than quietly copying from it.
    Dropped = maps:from_keys(
                [I || {I, #elem{mode = Mode}} <- lists:enumerate(0, Elems), Mode =:= declarative orelse element(1, Mode) =:= active],
                true),
    Mut2 = lists:foldl(
             fun(#data{mode = {active, MemIdx, Offset}, init = Bytes}, M) ->
                     Base = eval_const_addr(Offset, Values),
                     Mem = element(MemIdx + 1, M#mut.mems),
                     init_mem(Mem, Base, Bytes, Write),
                     M;
                (#data{}, M) -> M
             end, Mut1#mut{dropped_elems = Dropped}, Datas),
    DroppedD = maps:from_keys(
                 [I || {I, #data{mode = {active, _, _}}}
                           <- lists:enumerate(0, Datas)], true),
    Mut2#mut{dropped_datas = DroppedD}.

%% `store_bytes/3` makes the same decision on its way in, so the skipping path
%% has to make it here or lose it.
init_mem(Mem, Base, Bytes, true) ->
    wasm_memory:store_bytes(Mem, Base, Bytes);
init_mem(Mem, Base, Bytes, false) ->
    case wasm_memory:fits(Mem, Base, byte_size(Bytes)) of
        true  -> ok;
        false -> wasm_error:trap(out_of_bounds_memory_access,
                                 #{addr => Base, size => byte_size(Bytes),
                                   limit => wasm_memory:size_bytes(Mem)})
    end.

init_table(M, TableIdx, Base, Vals, Write) ->
    Table = element(TableIdx + 1, M#mut.tables),
    case Base + length(Vals) =< wasm_table:size(Table) of
        false ->
            %% A trap, not a link error. Linking is name and type resolution
            %% and happens before anything runs; an active segment whose offset
            %% does not fit is discovered while *initialising*, which the
            %% specification classes as a trap during instantiation. The suite
            %% checks this with `assert_uninstantiable', which is why getting
            %% the class wrong here failed a dozen cases that were otherwise
            %% behaving correctly.
            wasm_error:trap(out_of_bounds_table_access,
                            #{offset => Base, count => length(Vals),
                              size => wasm_table:size(Table)});
        true when Write ->
            %% Mutates the shared table in place, so `#mut{}' is unchanged: the
            %% table handle it holds already points at the new contents.
            ok = wasm_table:init(Table, Base, Vals),
            M;
        true ->
            M
    end.

%%% ----------------------------------------------- constant expression eval ---

%% Constant expressions were already type-checked, so evaluation only needs the
%% cases the validator admits.
%% Constant expressions may allocate: `struct.new' and friends are permitted in
%% a global's initialiser, so evaluating one can create objects that the
%% instance's heap must then contain. It allocates straight into the instance's
%% heap, which is why `#inst.heap' is filled in before any of this runs.
%%
%% This used to thread a store through the process dictionary, because the
%% store was a term that every allocation replaced. It is a handle now, so
%% there is nothing to thread and nothing to leave behind on a failure.
eval_const(Expr, Globals, Inst) -> hd(eval_const_stack(Expr, Globals, Inst, [])).

const_heap(#inst{heap = H}) -> H.

%% Segment offsets are addresses, so they are reinterpreted as unsigned. A
%% 64-bit memory's offset is an i64 and must not be truncated to 32 bits.
eval_const_addr(Expr, Globals) ->
    wasm_num:to_u64(eval_const(Expr, Globals, undefined)).

%% A function reference carries the instance that defines it, not just an
%% index. Without that, a reference written into a shared table by one module
%% would be read by another as an index into *its own* function space, and
%% silently call the wrong function.
resolve_funcref(F, undefined) -> {funcref, F};
%% Names the instance rather than carrying it, and notes it here rather than
%% relying on `new/3'.
%%
%% That looks redundant, because `new/3' notes the instance too, and it is not:
%% a reference can escape an instantiation that then *fails*. A module whose
%% element segment writes into an imported table and whose next segment is out
%% of bounds traps, and the specification requires the writes already made to
%% persist. The table then holds a reference to an instance that never finished
%% being built, and `linking.wast' calls through it and expects an answer.
%% Removing this passed every other test and failed exactly those two.
resolve_funcref(F, #inst{id = Id} = Inst) ->
    ok = remember(Inst),
    {funcref, Id, F}.

eval_const_stack([], _G, _I, Stack) -> Stack;
eval_const_stack([Op | Rest], G, I, Stack) ->
    eval_const_stack(Rest, G, I, const_step(Op, G, I, Stack)).

const_step({i32_const, V}, _G, _I, S) -> [V | S];
const_step({i64_const, V}, _G, _I, S) -> [V | S];
const_step({f32_const, V}, _G, _I, S) -> [V | S];
const_step({f64_const, V}, _G, _I, S) -> [V | S];
const_step({v128_const, Bytes}, _G, _I, S) -> [Bytes | S];
const_step({struct_new, T}, _G, I, S) ->
    N = length(struct_fields_of(T, I)),
    {RevFs, Rest} = lists:split(N, S),
    [wasm_heap:new_struct(const_heap(I), T, lists:reverse(RevFs)) | Rest];
const_step({struct_new_default, T}, _G, I, S) ->
    Fs = [const_field_default(F) || F <- struct_fields_of(T, I)],
    [wasm_heap:new_struct(const_heap(I), T, Fs) | S];
const_step({array_new, T}, _G, I, [N, V | S]) ->
    Traced = const_traced(array_field_of(T, I)),
    [wasm_heap:new_array(const_heap(I), T, wasm_num:to_u32(N), V, Traced) | S];
const_step({array_new_default, T}, _G, I, [N | S]) ->
    Field = array_field_of(T, I),
    D = const_field_default(Field),
    [wasm_heap:new_array(const_heap(I), T, wasm_num:to_u32(N), D,
                         const_traced(Field)) | S];
const_step({array_new_fixed, T, N}, _G, I, S) ->
    {RevVs, Rest} = lists:split(N, S),
    H = const_heap(I),
    Ref = wasm_heap:new_array(H, T, N, undefined,
                              const_traced(array_field_of(T, I))),
    lists:foreach(fun({Idx, V}) -> wasm_heap:array_set(H, Ref, Idx, V) end,
                  lists:enumerate(0, lists:reverse(RevVs))),
    [Ref | Rest];
const_step(ref_i31, _G, _I, [V | S]) -> [{i31, V band 16#7FFFFFFF} | S];
const_step(Op, _G, _I, S) when Op =:= any_convert_extern;
                               Op =:= extern_convert_any -> S;
const_step({ref_null, _}, _G, _I, S) -> [null | S];
const_step({ref_func, F}, _G, I, S) -> [resolve_funcref(F, I) | S];
const_step({global_get, Idx}, G, _I, S) when is_map(G) -> [map_get(Idx, G) | S];
const_step({global_get, Idx}, G, _I, S) -> [element(Idx + 1, G) | S];
const_step(i32_add, _G, _I, [B, A | S]) -> [wasm_num:wrap_s32(A + B) | S];
const_step(i32_sub, _G, _I, [B, A | S]) -> [wasm_num:wrap_s32(A - B) | S];
const_step(i32_mul, _G, _I, [B, A | S]) -> [wasm_num:wrap_s32(A * B) | S];
const_step(i64_add, _G, _I, [B, A | S]) -> [wasm_num:wrap_s64(A + B) | S];
const_step(i64_sub, _G, _I, [B, A | S]) -> [wasm_num:wrap_s64(A - B) | S];
const_step(i64_mul, _G, _I, [B, A | S]) -> [wasm_num:wrap_s64(A * B) | S].

%% Whether an array's elements can hold references. An array of numbers is a
%% leaf and the collector never walks it.
const_traced(#fieldtype{type = {ref, _, _}}) -> true;
const_traced(#fieldtype{}) -> false.

struct_fields_of(T, #inst{types = Ts}) ->
    #structtype{fields = Fs} = (element(T + 1, Ts))#subtype.body,
    Fs;
struct_fields_of(_T, undefined) -> [].

array_field_of(T, #inst{types = Ts}) ->
    #arraytype{field = F} = (element(T + 1, Ts))#subtype.body,
    F.

const_field_default(#fieldtype{type = i8}) -> 0;
const_field_default(#fieldtype{type = i16}) -> 0;
const_field_default(#fieldtype{type = T}) -> default_value(T).

%%% --------------------------------------------------------------- exports ---

build_exports(#module{exports = Exports}) ->
    maps:from_list([{Name, Desc} || #export{name = Name, desc = Desc} <- Exports]).

-spec exports(#inst{}) -> #{binary() => term()}.
exports(#inst{exports = E}) -> E.

-spec export_kind(#inst{}, binary()) -> {ok, term()} | error.
export_kind(#inst{exports = E}, Name) -> maps:find(Name, E).

-doc "A tag's identity, in the form another module can import it.".
-spec tag(#inst{}, non_neg_integer()) -> term().
tag(#inst{tags = Ts}, Idx) -> element(Idx + 1, Ts).

-doc "The declared type of a global by index.".
-spec global_type(#inst{}, non_neg_integer()) -> #globaltype{}.
global_type(#inst{globaltypes = Gs}, Idx) -> element(Idx + 1, Gs).

-doc "The declared type of an exported function.".
-spec func_type(#inst{}, binary()) -> term() | undefined.
func_type(#inst{exports = E, funcs = Fs}, Name) ->
    case maps:find(Name, E) of
        {ok, {func, Idx}} ->
            case element(Idx + 1, Fs) of
                #fn{type = T} -> T;
                #hostfn{type = T} -> T
            end;
        _ -> undefined
    end.

-doc """
The parameter types of an exported function, or `undefined`.

`func_type/2` answers what the function carries, which is a canonical id, its
supertypes and the `#functype{}`. A caller checking arguments wants only the
last part, and unwrapping it at each call site is how the two shapes get
confused.
""".
-spec params_of(#inst{}, binary()) -> [valtype()] | undefined.
params_of(Inst, Name) ->
    case func_type(Inst, Name) of
        {_Canon, _Supers, #functype{params = P}} -> P;
        #functype{params = P} -> P;
        undefined -> undefined
    end.

-spec memory(#inst{}, non_neg_integer()) -> wasm_memory:mem().
memory(Inst, Idx) ->
    #mut{mems = Mems} = mut(Inst),
    element(Idx + 1, Mems).

%%% ------------------------------------------------------ mutable-state holder ---
%%
%% A one-row ETS table standing in for the process that will own this state at
%% milestone M6. It is read once and written once per call, never per
%% instruction, so its cost does not appear on any hot path.

%% The holder is an ETS table owned by whichever process called
%% `wasm:instantiate/2'. That makes a bare instance handle *process-scoped*:
%% it stays valid for as long as its creator lives, exactly like a port or an
%% ETS table, and dies with it.
%%
%% This is a deliberate semantic rather than an oversight. Sharing an instance
%% across processes without a lifetime owner would mean either a global
%% registry that leaks, or reference counting that Erlang does not provide for
%% ETS. Embedders that need a shareable instance own it in a process; see
%% `docs/worker.md', which is exactly this pattern.
holder_new(Mut) ->
    T = ets:new(wasm_instance_store, [set, public, {read_concurrency, true}]),
    ets:insert(T, {state, Mut}),
    T.

-doc """
The instance's current mutable state.

Reading it out of ETS copies the whole `#mut{}` term, which measured 105 ns
against 30 ns for the same lookup returning an atom: the cost is the copy,
not the table. On a short call that was more than half the total.

So each process caches the last state it saw, alongside the version counter
it was current at. A cache hit is an `atomics:get` plus a process dictionary
lookup, neither of which copies anything. The counter is what keeps this
honest across processes: a write by anyone bumps it, and every other
process's cache is invalidated the next time it looks.
""".
-spec mut(#inst{}) -> #mut{}.
mut(#inst{store = T, version = V, id = Id}) ->
    %% A call in flight in this process publishes its state before handing
    %% control to a host function, so a nested call into the same instance sees
    %% what the outer call has done rather than the last committed copy.
    case get({wasm_inflight, Id}) of
        undefined -> mut_at(T, V, Id);
        Mut -> Mut
    end.

mut_at(T, V, Id) ->
    Now = atomics:get(V, ?IX_VERSION),
    case get({wasm_mut_cache, Id}) of
        {Now, Cached} -> Cached;
        _ -> cache_fill(T, Id, Now)
    end.

cache_fill(T, Id, Version) ->
    Mut = load_mut(T),
    put({wasm_mut_cache, Id}, {Version, Mut}),
    %% Noted here, not only at instantiation, because a process that only
    %% *calls* instances created elsewhere fills this cache and used to have
    %% nothing that would ever empty it again. Off the hot path: a cache hit
    %% never reaches here.
    %%
    %% Taking the id and the table rather than the instance is what lets
    %% `mut_of/1' come through here too: a root view carries those two and no
    %% `#inst{}', and requiring one crashed every collection whose cache was
    %% cold.
    ok = note(Id, T),
    Mut.

load_mut(T) ->
    try ets:lookup_element(T, state, 2) of
        Mut -> Mut
    catch
        %% The owning process is gone, taking the table with it. Reporting this
        %% as a structured error beats surfacing a bare `ets:lookup' badarg
        %% from three layers down, which says nothing about the actual mistake.
        error:badarg -> dead_instance()
    end.

dead_instance() ->
    wasm_error:link_error(
      instance_not_owned,
      <<"instance state is gone: its owning process has exited">>,
      #{hint => <<"a bare instance is scoped to the process that created it; "
                  "own it in a process to share it; see docs/worker.md">>}).

-doc "The instance's object store, or `undefined` if it can never allocate.".
-spec heap(#inst{}) -> undefined | wasm_heap:heap().
heap(#inst{heap = H}) -> H.

-doc """
The four fields a garbage collection root scan reads from an instance.

Registered with the heap so that a collection triggered by one instance can
trace every instance sharing the store. Not the whole `#inst{}`: ETS copies on
insert, and an instance carries its type table, its compiled functions and its
exports, which measured 1.9 us of a 5.7 us instantiation.
""".
-spec root_view(#inst{}) -> term().
root_view(#inst{id = Id, store = Store, version = Version, elems = Elems}) ->
    {Id, Store, Version, Elems}.

-doc """
Release an instance's state table and this process's cache of it.

Two things kept a destroyed instance's state alive. The table holding it is
owned by the creating process and was reclaimed only when that process exited,
so a process creating and discarding many instances accumulated one table each.
And `mut/1` caches the whole `#mut{}` in the process dictionary of every process
that has ever called the instance, keyed by instance id, which was never erased.

Only the calling process's cache can be erased from here. Another process that
called this instance keeps its copy until it next looks, which is the same
bounded staleness the version counter already handles.
""".
-spec release(#inst{}) -> ok.
release(#inst{store = T, id = Id, entry_key = EK}) ->
    %% Belt as well as braces: `forget/1' now reaches the entry from the id,
    %% and this line is what makes the destroying process pay nothing to wait
    %% for a sweep.
    _ = EK =:= undefined orelse erase(EK),
    ok = forget(Id),
    try ets:delete(T) catch error:badarg -> true end,
    ok.

%%% ----------------------------------------------------- instance by name ---
%%
%% A `funcref' names its defining instance by id rather than carrying it. It has
%% to: an instance record holds the module's compiled functions, and `ets:insert'
%% copies a term without preserving sharing, so a table of N references to one
%% instance became N copies of it. A real 1.8 MB module with a 1036-entry table
%% turned into a 19.8 GB write and aborted the emulator.
%%
%% Names are resolved through this process's own dictionary. An instance record
%% is immutable, so a cached one can never be stale and there is no version to
%% check. Remembering costs a pointer, not a copy.

-doc """
Note this instance, so a `funcref` naming it can be resolved here later.

Idempotent and cheap. Called wherever an instance record is in hand and a
reference to it might escape.
""".
-spec remember(#inst{}) -> ok.
remember(#inst{id = Id} = Inst) ->
    case get({wasm_inst, Id}) of
        undefined ->
            ok = note(Id, Inst#inst.store),
            put({wasm_inst, Id}, Inst),
            ok;
        _Already ->
            ok
    end.

-doc """
Note the compiled entry this process has cached for an instance.

`wasm_jit` keys it by a bare `reference()` the instance record carries, which
is what makes a hit one dictionary read with no tuple to build, and also what
stops anything else recognising the entry as belonging to an instance. So
the sweep could not reach it and `release/1` only ever ran in the process that
destroyed the instance: a worker calling instances somebody else destroys kept
one closure for each of them, for as long as it lived.

Recorded against the id, where the sweep already looks.
""".
-spec note_entry(term(), reference()) -> ok.
note_entry(Id, Key) ->
    put({wasm_entry, Id}, Key),
    ok.

-doc """
Note that this process has cached something belonging to this instance.

Enough for the sweep to find it later and no more: the state table, which is
gone when the instance is, against its id. The caches are filled by any process
that *calls* an instance, not only by the one that created it, and a process
that never instantiates anything has no `remember/1` to trigger the sweep and
nothing to test liveness against. Keeping the whole record here instead would
mean retaining a module's worth of compiled functions per instance until the
next sweep.
""".
-spec note(term(), ets:table()) -> ok.
note(Id, T) ->
    case get({wasm_live, Id}) of
        undefined ->
            ok = maybe_sweep(),
            put({wasm_live, Id}, T),
            ok;
        _Already ->
            ok
    end.

%% Without this the dictionary would keep every instance this process ever
%% created, which is a leak the benchmark makes visible immediately: twenty
%% thousand instantiations left fifty thousand entries behind.
%%
%% An entry is dead once its state table is gone, which is exactly what
%% `destroy/1' does, so a sweep drops the instances nobody can use again and
%% keeps the rest. The budget until the next sweep is the number that survived
%% it, never below a floor, so the total cost stays proportional to the
%% instances created rather than quadratic in the ones still alive.
maybe_sweep() ->
    case get(wasm_inst_budget) of
        undefined -> put(wasm_inst_budget, ?SWEEP_FLOOR), ok;
        B when B > 0 -> put(wasm_inst_budget, B - 1), ok;
        _Spent -> put(wasm_inst_budget, erlang:max(?SWEEP_FLOOR, sweep())), ok
    end.

%% Answers how many entries survived. Lowered function bodies go with the
%% instance they belong to: a module has hundreds of them, so leaving them
%% behind would leak far more than the instance record itself.
sweep() ->
    Dead = [Id || {{wasm_live, Id}, T} <- get(), ets:info(T, size) =:= undefined],
    _ = [forget(Id) || Id <- Dead],
    length([K || {{wasm_live, _} = K, _} <- get()]).

forget(Id) ->
    erase({wasm_live, Id}),
    erase({wasm_inst, Id}),
    erase({wasm_mut_cache, Id}),
    case erase({wasm_entry, Id}) of
        undefined -> ok;
        Key -> erase(Key)
    end,
    forget_ir(Id).

-doc """
What this instance lowered and nobody published yet, for `wasm:destroy/1` to
publish before the release erases it: `{Key, #{Idx => IR}}` for the first
set, `{generation, #{Idx => IR}}` for a later one, or `none`.

The first set is published once per module, fuse setting and node: a key
already there means somebody published, and replacing it would start the
global scan a new key does not. It is the one a request reaches, and it is
stable from one request to the next. What a later instance reaches beyond it
becomes a generation of its own, once it is past `?SHARED_IR_FLOOR_BYTES`,
which `publish_generation/2` publishes; under the floor it stays this
process's, as it always did.

Not from an instance built to be captured. That one ran initialisation, not a
request, and publishing what it lowered would take the slot the request's set
belongs in: a worker destroys its capture instance before its first request.

An instance that more than one process took bodies from adds no first set:
what they lowered is in its generations, and that set stays what one request
reaches. Never a body a set or a generation holds already, which this process
may have published itself as it went, nor one it let go of.
""".
-spec unshared_ir(#inst{}) ->
          none | {{wasm_ir_shared, binary(), term()}, map()}
          | {generation, map()}.
unshared_ir(#inst{shared_ir = undefined}) ->
    none;
unshared_ir(#inst{leases = L}) when L =/= undefined ->
    none;
unshared_ir(#inst{shared_ir = Key, id = Id, version = V} = Inst) ->
    %% What this process holds that no set or generation has yet: not a body
    %% it let go of, nor one it took or published itself as it went.
    Missing = [{I, IR} || I <- lists:usort(ir_keys(Id)),
                          IR <- [held(Id, I)],
                          IR =/= undefined,
                          published(Inst, I) =:= error],
    Shared = atomics:get(V, ?IX_TAKERS) >= 2,
    case Missing of
        [] ->
            none;
        _ when not Shared ->
            case persistent_term:get(Key, undefined) of
                undefined -> {Key, maps:from_list(Missing)};
                _Published -> later(Missing)
            end;
        _ ->
            later(Missing)
    end.

%% After the first set, what a destroy adds is a generation, and only past the
%% floor, as a process publishing as it goes does: many short requests each
%% reaching a few more bodies would otherwise use the module's generations up
%% on crumbs.
later(Missing) ->
    case lists:sum([erlang:external_size(IR) || {_, IR} <- Missing])
             >= ?SHARED_IR_FLOOR_BYTES of
        true -> {generation, maps:from_list(Missing)};
        false -> none
    end.

-doc """
Publish what `unshared_ir/1` answered as a generation, from the destroying
process: the next free one, under the cap, taken back if the module was
evicted meanwhile, as a process publishing as it goes does.
""".
-spec publish_generation(#inst{}, map()) -> ok.
publish_generation(#inst{shared_ir = ?SHARED_IR_KEY(Hash, Fuse)} = Inst, Batch) ->
    try claim(Inst, 1, Batch) of
        stop ->
            ok;
        N ->
            case persistent_term:get(?CACHED_MODULE_KEY(Hash), undefined) of
                undefined ->
                    _ = persistent_term:erase(?SHARED_IR_GEN_KEY(Hash, Fuse, N)),
                    ok;
                _ ->
                    ok
            end
    catch
        _:_ -> ok
    end.

forget_ir(Id) ->
    _ = [erase({wasm_ir, Id, Idx}) || Idx <- ir_keys(Id)],
    _ = [erase({wasm_ir_held, Id, Idx}) || Idx <- ir_keys(Id)],
    erase({wasm_ir_keys, Id}),
    erase({wasm_ir_mark, Id}),
    erase({wasm_ir_pend, Id}),
    erase({wasm_ir_dropped, Id}),
    ok.

-doc """
The functions this process has actually called, by index.

A body is lowered on first call and the indices are recorded so that releasing
the instance erases exactly those. That record is also the cheapest possible
answer to "which functions does this workload run": it is kept for a different
reason already, so asking it costs the call path nothing, where counting calls
per function would cost it on every call.

Empty for a module small enough that lowering was not deferred, which records
nothing because there was nothing to record. Read `[]` as "no information"
rather than as "nothing ran".
""".
-spec executed(#inst{}) -> [non_neg_integer()].
executed(#inst{id = Id}) -> ir_keys(Id).

ir_keys(Id) ->
    case get({wasm_ir_keys, Id}) of
        undefined -> [];
        Keys -> Keys
    end.

-doc "The id an instance is known by, as `lookup/1` takes it.".
-spec id(#inst{}) -> term().
id(#inst{id = Id}) -> Id.

-doc """
The instance a `funcref` names, if this process can reach it.

`error` means a reference arrived from an instance this process has never seen
or has destroyed. That is the same situation `foreign_reference` already
describes for objects, and the caller reports it the same way rather than
guessing at an instance.
""".
-spec lookup(term()) -> {ok, #inst{}} | error.
lookup(Id) ->
    case get({wasm_inst, Id}) of
        undefined -> error;
        Inst -> {ok, Inst}
    end.

-doc "The mutable state behind a `root_view/1`, without rebuilding an instance.".
-spec mut_of(term()) -> #mut{}.
mut_of({Id, Store, Version, _Elems}) -> mut_at(Store, Version, Id).

-doc "The passive element segments in a `root_view/1`.".
-spec elems_of(term()) -> tuple().
elems_of({_Id, _Store, _Version, Elems}) -> Elems.

-doc """
Make a call's in-flight state visible to nested calls in this process.

A call reads the state once, threads it through execution and writes it back at
the end, which is what keeps a tuple update at a few nanoseconds where an ETS
write is forty. The cost is that a nested call could not see it: it read the
last committed copy, did its work, committed, and then the outer call's own
write-back discarded everything it did. Measured: a host import calling back
into its own instance allocated four objects and the outer call's return dropped
the store from four to one.

Publishing is process-local and costs nothing to a call that never re-enters:
one process-dictionary write before a host call and one after.
""".
-spec publish(#inst{}, #mut{}) -> term().
publish(#inst{id = Id}, Mut) -> put({wasm_inflight, Id}, Mut).

-doc "Undo `publish/2`, restoring whatever an enclosing call had published.".
-spec unpublish(#inst{}, term()) -> ok.
unpublish(#inst{id = Id}, undefined) -> erase({wasm_inflight, Id}), ok;
unpublish(#inst{id = Id}, Prev) -> put({wasm_inflight, Id}, Prev), ok.

-doc """
Whatever is published for this instance in this process.

The same term that was published if nothing nested wrote, and a newer one if
something did, because `set_mut/2` refreshes it. Comparing the answer with what
was published is therefore a pointer comparison that says whether a nested call
happened, which is cheaper than reading the version counter twice.
""".
-spec published(#inst{}) -> #mut{}.
published(#inst{id = Id}) -> get({wasm_inflight, Id}).

-doc """
Commit the state every call in flight in this process has published, so
another process that runs the same instances next sees it. A cooperative
thread switch does this before the next thread runs.
""".
-spec commit_inflight() -> ok.
commit_inflight() ->
    lists:foreach(fun({Id, Mut}) ->
                          case lookup(Id) of
                              {ok, Inst} -> set_mut(Inst, Mut);
                              error -> ok
                          end
                  end, inflight()).

-doc """
Replace what each call in flight in this process has published with the
newest committed state, which another process may have written while this one
waited. The call adopts it when its host function returns.
""".
-spec refresh_inflight() -> ok.
refresh_inflight() ->
    lists:foreach(fun({Id, _Mut}) ->
                          case lookup(Id) of
                              {ok, #inst{store = T, version = V}} ->
                                  put({wasm_inflight, Id}, mut_at(T, V, Id));
                              error -> ok
                          end
                  end, inflight()).

inflight() -> [{Id, Mut} || {{wasm_inflight, Id}, Mut} <- get()].

-spec set_mut(#inst{}, #mut{}) -> ok.
set_mut(#inst{store = T, version = V, id = Id}, Mut) ->
    true = ets:insert(T, {state, Mut}),
    %% If a call in this process has published its state, this commit is newer
    %% than what it published and every later nested read must see it. Without
    %% this, two nested calls in one host function would each read the outer
    %% call's snapshot and the second would lose the first's writes.
    case get({wasm_inflight, Id}) of
        undefined -> ok;
        _ -> put({wasm_inflight, Id}, Mut)
    end,
    %% Bump first, then cache at the new version: this process's own write
    %% leaves its cache valid, while any other process sees a version it does
    %% not have and reloads.
    Version = atomics:add_get(V, ?IX_VERSION, 1),
    put({wasm_mut_cache, Id}, {Version, Mut}),
    ok.

-doc """
Auxiliary per-instance state for host interfaces.

WASI needs somewhere to keep its file descriptor table that shares the
instance's lifetime. Putting it here rather than in a table of its own means
it is created and reclaimed with the instance, with no separate ownership to
get wrong.
""".
-spec get_extra(#inst{}, atom()) -> {ok, term()} | error.
get_extra(#inst{store = T}, Key) ->
    case ets:lookup(T, {extra, Key}) of
        [{_, V}] -> {ok, V};
        [] -> error
    end.

-spec set_extra(#inst{}, atom(), term()) -> ok.
set_extra(#inst{store = T}, Key, Value) ->
    true = ets:insert(T, {{extra, Key}, Value}),
    ok.

-doc """
Register something to run when this instance is destroyed.

For resources the runtime hands out but does not own: a WASI file handle or
socket is closed by whoever opened it, and dropping the reference is not the
same as closing it. Without this, an instance destroyed while the guest still
held a socket left that socket open until the owning process exited, which in a
worker resetting per request is a descriptor leaked per request.

Nothing here knows what WASI is; `wasi_preview1` registers its own.
""".
-spec on_destroy(#inst{}, fun((#inst{}) -> any())) -> ok.
on_destroy(Inst, Fun) when is_function(Fun, 1) ->
    Existing = case get_extra(Inst, cleanups) of
                   {ok, Fs} -> Fs;
                   error -> []
               end,
    set_extra(Inst, cleanups, [Fun | Existing]).

-doc "Run the registered cleanups. Called by `wasm:destroy/1`, once.".
-spec run_cleanups(#inst{}) -> ok.
run_cleanups(Inst) ->
    case get_extra(Inst, cleanups) of
        error -> ok;
        {ok, Funs} ->
            %% Cleared first, so a cleanup that calls back in cannot run twice.
            set_extra(Inst, cleanups, []),
            %% One failure must not stop the others, nor stop the pages being
            %% released: this runs on the teardown path.
            _ = [wasm_error:capture(fun() -> F(Inst) end) || F <- Funs],
            ok
    end.
