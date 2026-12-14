-module(wasm).
-moduledoc """
A WebAssembly runtime for Erlang/OTP.

Start here when you are embedding the runtime. You load a module once,
instantiate it as often as you need, call its exports, and destroy the instances
when you are done.

```erlang
{ok, Mod}  = wasm:load(Binary),                  % compiled once, cached
{ok, Inst} = wasm:instantiate(Mod, Imports),     % owned by this process
{ok, [R]}  = wasm:call(Inst, ~"run", [42]),
ok         = wasm:destroy(Inst).
```

## Where things are

The first column is the banner (`%%% name`) the code sits under; the banners
are in this order in the file.

| banner | you want | look at |
| --- | --- | --- |
| lifecycle | a module from bytes or text, cached or not | `load/1`, `load/2`, `load_file/1`, `compile/1`, `compile/2` |
| lifecycle | validation, and dropping a cached module | `validate/1`, `compile_with/4`, `unload/1` |
| lifecycle | a new instance, and the limits it gets | `instantiate/2`, `instantiate/3`, `check_limits/1`, `defaults/1` |
| lifecycle | checking a call's arguments | `check_args/3` |
| lifecycle | the start function | `run_start/3` |
| call protocol | calling an export | `call/3`, `call/4` |
| call protocol | the lease, depth and limits around one invocation | `invoke_with/5`, `leased_invoke/6`, `invoke_at/6` |
| call protocol | a wasm-to-wasm call through a link | `call_nested/3` |
| call protocol | what a trap leaves in the store, and the call depth | `settle/2`, `enter/0`, `leave/1` |
| gc roots | collection after a call, and its roots | `maybe_collect/4`, `roots_of/1` |
| globals, exports and pins | reading a global, listing the exports | `get_global/2`, `exports/1` |
| globals, exports and pins | keeping a reference alive outside the runtime | `pin/2`, `release/2`, `release_all/1` |
| destroy | releasing an instance's claims | `destroy/1`, `do_destroy/1`, `share_ir/1` |
| snapshots | capturing and restoring an image, and holding one | `snapshot/1`, `snapshot/2`, `restore/3`, `acquire/1`, `release/1`, `snapshot_info/1` |
| snapshot files | images on disk, or as bytes for a storage of yours | `save_snapshot/2`, `load_snapshot/2`, `encode_snapshot/1`, `decode_snapshot/2` |
| compiled code ahead of time | a unit file built now and loaded at boot | `precompile/2`, `preload/1`, `preload_app/1` |
| extern and export types | an export in the form another module imports | `extern/2` |
| extern and export types | a function export's type, without instantiating | `func_type_of/2`, `func_types_of/1` |
| host helpers | reading and writing linear memory from the host | `read_memory/3`, `write_memory/3`, `memory_size/1` |
| errors | printing an error value | `format_error/1` |

## You get one execution path

Create an instance, call it, destroy it. That is the *inline* path and there is
no other. The library ships no process wrapper, because process architecture
belongs to your application; `ets`, `counters` and `atomics` do not impose one
either.

Build actors *on* this API rather than beside it. A worker is a process that
calls `instantiate/3` in its `init` and `call/3` in its `handle_call`. See
`docs/worker.md` and `wasm_instance_worker`, which is that worker, including
per-request isolation, timeouts, and killing runaway code.

## You own the instance

An instance belongs to the process that created it and stays valid while that
process lives, like a port or an ETS table. You may pass it to another process,
but do not call the same instance from two processes at once: both
read-modify-write the same mutable state and the last writer wins. Putting the
instance inside a process is what serialises the calls.

Pages are released when the owner exits, however it exits, so forgetting
`destroy/1` is untidy rather than a leak. Destroying an instance releases only
*its* claim on each memory: one it imported stays as long as anybody else holds
it, and destroying the same instance twice releases nothing the second time.

## Every failure is a value

Nothing a guest supplies makes a call here raise, however hostile. A malformed
binary, an ill-typed module, a trap and a resource limit all come back as
`{error, E}`, where `E` carries the class (`malformed`, `invalid`, `link`,
`trap`, `exhaustion`), a machine-readable kind, the specification's message
text, and context to diagnose it. A wrong Erlang type in your own call, such
as an atom for the module bytes, raises as any Erlang function does;
`wasm_error` says how the promise is kept and where its exceptions are listed.
""".


-include("wasm.hrl").
-include("wasm_exec.hrl").

-export([load/1, load/2, load_file/1, unload/1]).
-export([compile/1, compile/2, validate/1, instantiate/2, instantiate/3, destroy/1]).
-export([encode/1]).
-export([call/3, call/4, get_global/2, exports/1, extern/2, func_type_of/2,
         func_types_of/1]).
-export([pin/2, release/2, release_all/1]).
-export([snapshot/1, snapshot/2, restore/3, snapshot_info/1]).
-export([save_snapshot/2, load_snapshot/2]).
-export([encode_snapshot/1, decode_snapshot/2]).
-export([precompile/2, preload/1, preload_app/1]).
-export([acquire/1, release/1]).
-export([read_memory/3, write_memory/3, memory_size/1]).
-export([format_error/1]).
-export([check_module_bytes/1]).
%% Internal: a function by its index, for `thread.new-indirect'; an export
%% handed to a sibling core of the same component, for the component linker.
-export([call_func/3, extern_sibling/2]).

-define(MAX_MODULE_BYTES, 64 * 1024 * 1024).

-export_type([module_/0, instance/0, source/0, extern/0, snapshot/0]).
%% `module_()` is a `#module{}`, so everything its fields are typed with is part
%% of what a reader of that type needs. They are declared in `include/wasm.hrl`
%% and exported here, which is also what stops the documentation build reporting
%% each of them as a reference to something private.
-export_type([typeidx/0, funcidx/0, tableidx/0, memidx/0,
              valtype/0, reftype/0, heaptype/0, numtype/0, vectype/0,
              mut/0, externtype/0, instr/0, annotated/0, body/0]).

-doc "A module: compiled inline, or a handle to a cached one.".
-nominal module_() :: #module{} | wasm_module_cache:handle().
-doc "An instance, owned by the process that created it.".
-nominal instance() :: #inst{}.
-doc "What `compile/1` and `load/1` take: the binary format, or the text format.".
-nominal source() :: binary() | {wat, binary()}.
-doc """
An export taken in the form another module imports it, as `extern/2` hands it
back.

Named because an import map is built out of these, so anything describing one
has to be able to spell the value. A function carries its type so a mismatched
signature is a link error; a memory, table or mutable global is the handle
itself, so the importer shares the thing rather than a copy of it.
""".
-nominal extern() :: {wasm_func, fun((term(), [term()]) -> {ok, [term()]}), term()}
                   | {wasm_global, wasm_global:global(), #globaltype{}}
                   | {wasm_global_const, term(), #globaltype{}}
                   | {wasm_tag, reference(), term(), term()}
                   | wasm_memory:mem()
                   | wasm_table:table().
-doc "An immutable image of an initialised instance. See `wasm_snapshot`.".
-nominal snapshot() :: wasm_snapshot:snapshot().

%%% ------------------------------------------------------------- lifecycle ---

-doc """
Decode, validate and cache a module, returning a handle.

Use this rather than `compile/1`. Compiling is the expensive step, roughly 20 ms
for a 100 KB Rust binary against 15 us to instantiate one, and loading the same
bytes twice hands you the cached artefact instead of repeating the work.

Takes the binary format, or `{wat, Source}` for the text format. Text is
encoded first, as `encode/1` does, and the bytes are loaded: a module loaded
from text and the same module loaded from its `.wasm` share one cache entry
and one handle, named by the SHA-256 of those bytes.
""".
-spec load(source()) -> {ok, module_()} | {error, term()}.
load(Source) -> load(Source, #{}).

-spec load(source(), map()) -> {ok, module_()} | {error, term()}.
load({wat, _} = Text, Opts) ->
    case encode(Text) of
        {ok, Binary} -> wasm_module_cache:load(Binary, Opts);
        {error, _} = E -> E
    end;
load(Binary, Opts) -> wasm_module_cache:load(Binary, Opts).

-doc """
Read a module file and load it.

A path ending in `.wat` is the text format, loaded as `{wat, Source}` is by
`load/1`: encoded first, so it gets the same handle as its `.wasm`. Any other
path is the binary format. The extension decides, not the contents, so a
damaged `.wasm` is still reported as one.
""".
-spec load_file(file:filename_all()) -> {ok, module_()} | {error, term()}.
load_file(Path) ->
    case file:read_file(Path) of
        {ok, Bytes} ->
            case is_text_path(Path) of
                true -> load({wat, Bytes});
                false -> load(Bytes)
            end;
        {error, Reason} ->
            {error, err(link, file_error, ~"cannot read module file",
                        #{path => Path, reason => Reason})}
    end.

is_text_path(Path) ->
    string:equal(filename:extension(Path), ".wat", true).

-doc """
Drop your claim on a cached module.

The module stays resident until every holder has released it, so you can call
this safely even when another part of the system loaded the same bytes.
""".
-spec unload(module_()) -> ok.
unload({wasm_module, _} = Handle) -> wasm_module_cache:unload(Handle);
unload(#module{}) -> ok.       % compiled inline; nothing cached to release

-doc """
Decode and validate a module without caching it.

Takes the binary format, or `{wat, Source}` for the text format:

```erlang
{ok, M} = wasm:compile({wat, ~"(module (func (export \"f\") (result i32) i32.const 7))"}).
```

Use it for one-shot work. If you instantiate more than once, use `load/1`,
which takes text too. A module compiled from text here has no bytes, so it
takes a fresh identity every time and shares nothing; `load/1` encodes the
text and names it by its bytes.
""".
-spec compile(source()) -> {ok, module_()} | {error, wasm_error:error()}.
compile(Src) -> compile(Src, #{}).

-doc """
As `compile/1`, with an `identity` for the module.

Pass one when you already know what names these bytes -- `wasm_module_cache`
passes the content hash it has just computed -- so that anything caching work
derived from the module shares it between two loads of the same bytes. Without
one the module gets a fresh reference, which is correct and simply does not
share. Nothing hashes on this path: five milliseconds on the 1.8 MB QuickJS
module is not worth paying to buy sharing the inline API does not promise.
""".
-spec compile(source(), map()) -> {ok, module_()} | {error, wasm_error:error()}.
compile({wat, Source}, Opts) ->
    compile_with(Source, Opts, byte_size(Source) * 2, fun wasm_wat:module/1);
compile(Bin, Opts) ->
    Words = min(byte_size(Bin) * 2, 1_048_576),
    compile_with(Bin, Opts, Words, fun wasm_decode:for_validation/1).

%% Both front ends answer a `#module{}` or an error value -- `wasm_wat:module/1`
%% through `wasm_error:capture/1` -- so validation and the identity are the same
%% two lines either way and neither path raises.
compile_with(Src, Opts, Words, Front) ->
    Identity = maps:get(identity, Opts, undefined),
    Bytes = byte_size(Src),
    case check_module_bytes(Bytes) of
        {error, _} = Refused ->
            Refused;
        ok ->
            with_room(Words, fun() ->
                case Front(Src) of
                    {error, _} = E -> E;
                    {ok, M} -> wasm_validate:module(M#module{identity = Identity})
                end
            end)
    end.

%% Refused before any work: decoding, validating and, in the module cache,
%% hashing all cost memory and time in proportion to the input, and nothing
%% bounded it. `max_module_bytes', 64 MiB unless set, is twice the largest
%% real module this project runs (the CPython reactor, 31 MB).
-doc false.
-spec check_module_bytes(non_neg_integer()) -> ok | {error, wasm_error:error()}.
check_module_bytes(Bytes) ->
    Max = application:get_env(wasm, max_module_bytes, ?MAX_MODULE_BYTES),
    case Bytes > Max of
        false -> ok;
        true -> {error, err(exhaustion, module_too_large, ~"module too large",
                            #{bytes => Bytes, limit => Max})}
    end.

%% Pre-size the caller's heap before decoding and validating. Small heaps
%% repeatedly copied the growing QuickJS module. Binary loads can now drop
%% a large module's decoded bodies as they go, and custom sections can be
%% most of the input, so cap their floor. Text keeps its instruction trees.
%% See test/audit/PERF.md, "Peak memory during a binary module load".
with_room(Words, F) when Words < 32768 -> F();
with_room(Words, F) ->
    Old = erlang:process_flag(min_heap_size, Words),
    %% The new floor takes effect on collection.
    erlang:garbage_collect(),
    try F()
    after erlang:process_flag(min_heap_size, Old)
    end.

-doc """
Encode a module to the binary format.

Takes a `#module{}`, as `compile/1` or `wasm_decode:module/1` gives it, a
handle from `load/1`, or `{wat, Source}`. Turn a text module into a `.wasm`
file:

```erlang
{ok, Bin} = wasm:encode({wat, ~"(module (func (export \"f\") (result i32) i32.const 7))"}).
```

The bytes are the same for the same module every time, and they are what
`load/1` names the module by. The rules that make them so are in
`wasm_encode`. Encoding does not validate: an invalid module encodes, and
`load/1` or `validate/1` refuses it.

A module with no binary form, such as one built by hand with an index out of
range, is `{error, #{kind := unencodable}}`. Bytes larger than
`max_module_bytes` are `{error, #{kind := module_too_large}}`, as they would be
on the way in. A handle the node no longer holds is `module_not_loaded`.
""".
-spec encode(module_() | {wat, binary()}) ->
          {ok, binary()} | {error, wasm_error:error()}.
encode({wat, Source}) when is_binary(Source) ->
    case check_module_bytes(byte_size(Source)) of
        ok ->
            case wasm_wat:module(Source) of
                {ok, M} -> encode_module(M);
                {error, _} = E -> E
            end;
        {error, _} = Refused ->
            Refused
    end;
encode({wasm_module, _} = Handle) ->
    case wasm_module_cache:get(Handle) of
        {ok, M} -> encode_module(M);
        {error, not_loaded} ->
            {error, err(link, module_not_loaded, ~"module is not loaded",
                        #{handle => Handle})}
    end;
encode(M) ->
    encode_module(M).

encode_module(M) ->
    case wasm_encode:module(M) of
        {ok, Bin} ->
            case check_module_bytes(byte_size(Bin)) of
                ok -> {ok, Bin};
                {error, _} = Refused -> Refused
            end;
        {error, _} = E ->
            E
    end.

-doc """
Validate a module, as `wasm:load/1` or `wasm_decode:module/1` gives it.

A decoded module answers `{ok, Module}` when it is valid. A handle from
`wasm:load/1` names the cache's copy, which is validated and answered as
`{ok, Handle}`; a handle the node no longer holds answers
`module_not_loaded`, as `instantiate/3` does. Otherwise `{error, Why}`, the
reason the module is invalid.
""".
-spec validate(module_()) -> {ok, module_()} | {error, wasm_error:error()}.
validate({wasm_module, _} = Handle) ->
    case wasm_module_cache:get(Handle) of
        {ok, M} ->
            case wasm_validate:module(M) of
                {ok, _} -> {ok, Handle};
                {error, _} = E -> E
            end;
        {error, not_loaded} ->
            {error, err(link, module_not_loaded, ~"module is not loaded",
                        #{handle => Handle})}
    end;
validate(#module{} = M) ->
    wasm_validate:module(M).

-spec instantiate(module_(), map()) -> {ok, instance()} | {error, wasm_error:error()}.
instantiate(M, Imports) -> instantiate(M, Imports, #{}).

-doc """
Instantiate, resolving imports and running the start function.

`Opts` is one flat map: the limits (`fuel`, `max_depth`, `max_memory_pages`,
`max_host_calls`, the keys `wasm_limits` lists) sit in it beside the other
options, such as `link` or `compile`. A `limits => #{...}` key is not read
here, so the limits inside it are not applied; that nested form is what
`wasm_instance_worker` and `wasm_script_worker` take. Pass
`wasm_limits:untrusted()` itself as `Opts`, or merge your options into it.

The limits default to permissive values, so a trusted embedder does not have
to opt out of them. Set them yourself when the module is untrusted.

`memory_opts => #{0 => #{kind => native}}` holds the instance's memory 0
in the optional memory library; `docs/configuration.md` lists every option.

**To link modules that exchange garbage-collected references**, name the
instance to share an object store with:

```erlang
{ok, A} = wasm:instantiate(ModA, #{}),
{ok, T} = wasm:extern(A, ~"table"),
{ok, B} = wasm:instantiate(ModB, #{{~"env", ~"t"} => T}, #{link => A}).
```

A reference is an id into a store, so an id from another store means nothing
here and reading one traps with `foreign_reference`. Link this way whenever two
modules pass structs or arrays between them, through a shared table, a shared
global or each other's exports. You do not need it for modules that exchange
only numbers, memories and functions.

You say it explicitly rather than having it inferred from `Imports`, because an
import is a bare handle that does not say which instance produced it: `extern/2`
hands out a table, a memory or a cell, none of which names its origin. Inferring
it would work for some import kinds and not others, which is worse than one rule
that always holds.

**The instance you get back is scoped to your process.** Its mutable state lives
in an ETS table this process owns, so the handle stops working when this process
exits, like a port or an ETS table would. Passing the handle to another process
works while the creator is alive. To give an instance a lifetime of its own, put
a process in charge of it; see `docs/worker.md`.
""".
-spec instantiate(module_(), map(), map()) ->
          {ok, instance()} | {error, wasm_error:error()}.
instantiate({wasm_module, _} = Handle, Imports, Opts) ->
    case wasm_module_cache:get(Handle) of
        %% The handle is carried into the instance, because this is the only
        %% place that knows one was used. A module named by `identity' alone
        %% cannot prove where it came from.
        {ok, M} -> instantiate(M, Imports, Opts#{module_handle => Handle});
        {error, not_loaded} ->
            {error, err(link, module_not_loaded, ~"module is not loaded",
                        #{handle => Handle})}
    end;
instantiate(#module{} = M, Imports, Opts0) ->
    case profile(Opts0) of
        {error, _} = E ->
            E;
        {ok, Opts} ->
            case check_limits(Opts) of
                {error, _} = E -> E;
                ok ->
                    case wasm_instance:new(M, Imports, Opts) of
                        {error, _} = E -> E;
                        {ok, Inst} -> started(run_start(M, Inst, Opts))
                    end
            end
    end.

%% A limits map that cannot mean what it says is refused rather than ignored.
%%
%% `wasm_limits:validate/1` has always been able to answer this and nothing
%% called it, so a bad value was simply not enforced. `#{max_depth => lots}` was
%% the sharp one: the guard is `Depth >= MaxDepth`, every integer sorts before
%% every atom, so the test was never true and a guest could recurse a million
%% frames under a limit the embedder thought they had set. It failed open, which
%% is the one direction a limit must not fail.
%% Arguments are checked here, at the one boundary both engines are behind.
%%
%% `wasm_exec:check_arity/2` guards the interpreter and the compiled tier never
%% reaches it: `wasm_jit` enters the generated module directly. So the same
%% mistake answered `{link, argument_arity}` interpreted and `{malformed,
%% internal}` compiled, and which one an embedder saw depended on whether the
%% function happened to be hot yet.
%%
%% Types were not checked on either path. The interpreter blew up on a float
%% where an i32 belonged and the error value was a captured crash; the compiled
%% tier ran `i32.add` on the float and answered `{ok, [-2.5]}`, a wrong-typed
%% result with nothing to say it was wrong. Checking once here makes the two
%% agree by construction rather than by keeping two checks in step.
check_args(Inst, Name, Args) ->
    case wasm_instance:params_of(Inst, Name) of
        undefined ->
            ok;
        Params when length(Params) =/= length(Args) ->
            {error, err(link, argument_arity, ~"wrong number of arguments",
                        #{expected => length(Params), got => length(Args)})};
        Params ->
            check_arg_types(Params, Args, 0)
    end.

%% Numbers and vectors only.
%%
%% Those are the types the engines disagreed about, because they are the ones
%% generated code computes on: an `i32.add` handed a float answered with a
%% float. A reference is an opaque term with several shapes -- `{objref, N}` for
%% a struct or array, a funcref carrying its defining instance, `null` -- and
%% both engines pass them through the same way, so a partial predicate over them
%% would reject working programs to no purpose. `wasm_instance:value_matches/2`
%% is written for imported globals and is exactly that partial predicate; the
%% first version of this used it for every parameter and refused every GC
%% reference the collection suite passes.
check_arg_types([], [], _N) ->
    ok;
check_arg_types([T | Ts], [A | As], N) when T =:= i32; T =:= i64;
                                            T =:= f32; T =:= f64;
                                            T =:= v128 ->
    case wasm_instance:value_matches(T, A) of
        true ->
            check_arg_types(Ts, As, N + 1);
        false ->
            {error, err(link, argument_type,
                        ~"argument is not a value of the declared type",
                        #{index => N, expected => T, got => A})}
    end;
check_arg_types([_Ref | Ts], [_A | As], N) ->
    check_arg_types(Ts, As, N + 1).

check_limits(Opts) ->
    case wasm_limits:validate(Opts) of
        ok ->
            ok;
        {error, {invalid_limits, Bad}} ->
            {error, err(link, invalid_limits,
                        ~"limit is not a value that limit can take",
                        #{keys => Bad})}
    end.

%% `profile` names a workload; everything it sets is an option you could have
%% set yourself, and any you did set wins.
%%
%% It exists because the right answers genuinely differ and every one of them is
%% measured. See `docs/compiled-tier.md` and `test/audit/PERF.md`.
profile(#{profile := P} = Opts) ->
    case defaults(P) of
        undefined ->
            {error, err(link, unknown_profile,
                        ~"profile must be plugin or script", #{profile => P})};
        D ->
            {ok, maps:merge(D, Opts)}
    end;
profile(Opts) ->
    {ok, Opts}.

%% A module called many times through a long-lived instance. Run time is what
%% there is to win, and the compile is paid once and amortised over everything
%% after it, so it is worth 2.2x more of it: `full` is 75.0 to 76.8 ms on
%% QuickJS against 86.1 to 87.7 at `baseline`.
defaults(plugin) ->
    #{compile => true, compile_quality => full};
%% A program run end to end, which is usually an interpreter with a script to
%% run. Two things follow. It may be a *single* call, so the default threshold
%% of 32 would never reach it and nothing would ever compile. And the compile
%% is a large share of the whole thing -- 58.1 seconds at `baseline` against
%% 129.3 at `full` for QuickJS's hot set -- so the cheaper one wins unless the
%% same module is run a great many times.
%%
%% Set `code_cache_dir` as well if you run the same module more than once per
%% node: without it that compile is paid at every start. See
%% `wasm_code_cache`.
defaults(script) ->
    #{compile => true, compile_quality => baseline, compile_after => 1};
defaults(_) ->
    undefined.

%% `compile_after => 0` asks for a small module's compile here, once it is
%% started; see `wasm_jit:instantiated/1`.
started({ok, Inst} = Started) ->
    ok = wasm_jit:instantiated(Inst),
    Started;
started(Other) ->
    Other.

run_start(#module{start = undefined}, Inst, _Opts) ->
    {ok, Inst};
%% A start function that traps does *not* roll the instance back, and this is
%% not an oversight. The specification says the store keeps what instantiation
%% wrote: `linking.wast' instantiates a module that fills an imported memory,
%% writes a reference to one of its own functions into an imported table and
%% then traps, and requires both the bytes and a call through that reference to
%% work afterwards. Destroying the instance made the second one a
%% `foreign_reference' trap.
%%
%% So the instance stays, reachable through whatever it wrote, and what it
%% holds is released when the process that built it exits.
%%
%% It is *handed over* now, in the error's context under `instance`. It used to
%% be dropped on the floor, and "the builder exits" is not a bound in a process
%% that builds many: every trapping instantiation left its memories, tables and
%% globals held for the life of that process, with no handle anywhere to release
%% them through. A caller that knows nothing escaped can now `destroy/1` it, and
%% one that does not can ignore the field and get exactly the old behaviour.
run_start(#module{start = F}, Inst, Opts) ->
    case invoke(Inst, F, [], Opts) of
        {ok, _} -> {ok, Inst};
        {error, Err} -> {error, abandoned(Err, Inst)}
    end.

%% Only where there is somewhere to put it. An error from a host function is
%% whatever that function returned and is not this module's to reshape.
abandoned(#{ctx := Ctx} = Err, Inst) when is_map(Ctx) ->
    Err#{ctx := Ctx#{instance => Inst}};
abandoned(Err, _Inst) ->
    Err.

%%% --------------------------------------------------------- call protocol ---

-spec call(instance(), binary(), [term()]) ->
          {ok, [term()]} | {error, wasm_error:error()}.
call(Inst, Name, Args) -> call_1(Inst, Name, Args, #{}).

-spec call(instance(), binary(), [term()], map()) ->
          {ok, [term()]} | {error, wasm_error:error()}.
%% Per-call limits are checked here and not in `invoke_at/6`, which nested and
%% re-entrant calls also reach. An empty map is the common case -- `call/3` is
%% this with `#{}` -- so the check is a clause head rather than work on the path
%% every QuickJS call takes.
call(Inst, Name, Args, Opts) when map_size(Opts) =:= 0 ->
    call_1(Inst, Name, Args, Opts);
call(Inst, Name, Args, Opts) ->
    case check_limits(Opts) of
        {error, _} = E -> E;
        ok -> call_1(Inst, Name, Args, Opts)
    end.

call_1(Inst, Name, Args, Opts) ->
    case wasm_instance:export_kind(Inst, Name) of
        {ok, {func, Idx}} ->
            case check_args(Inst, Name, Args) of
                {error, _} = E -> E;
                ok -> invoke(Inst, Idx, Args, Opts)
            end;
        {ok, Other} ->
            {error, err(link, not_a_function, <<"export is not a function">>,
                        #{name => Name, kind => Other})};
        error ->
            {error, err(link, unknown_export, <<"unknown export">>,
                        #{name => Name})}
    end.

-doc false.
%% A function by its index in `Inst', as `call/3' calls an export: the same
%% lease, depth, budget and write-back. `thread.new-indirect' starts a thread
%% on a function a table names, which need not be exported.
-spec call_func(instance(), non_neg_integer(), [term()]) ->
          {ok, [term()]} | {error, wasm_error:error()}.
call_func(Inst, Idx, Args) -> invoke(Inst, Idx, Args, #{}).

%% As `call/3', but lets a wasm exception escape as a throw instead of turning
%% it into a trap. Used only for wasm-to-wasm links.
call_nested(Inst, Name, Args) ->
    case wasm_instance:export_kind(Inst, Name) of
        {ok, {func, Idx}} -> invoke_nested(Inst, Idx, Args, #{});
        _ -> {error, err(link, unknown_export, <<"unknown export">>,
                         #{name => Name})}
    end.

%% Reads the mutable state once, executes, and writes it back once. Writing
%% back only on success is deliberate: a trap leaves the instance's memory in
%% whatever state the module put it in (the specification says so), but globals
%% and tables mutated on a path that then trapped are not committed, which is
%% the behaviour an embedder can actually reason about.
invoke(Inst, Idx, Args, Opts) ->
    invoke_with(outermost, Inst, Idx, Args, Opts).

%% The nested form differs only in what an exception that nothing caught does:
%% here it goes on as a throw, into the instance that called, where a
%% `try_table' may catch it; from `invoke/4' it becomes the error the embedder
%% receives (`invoke_at/6').
invoke_nested(Inst, Idx, Args, Opts) ->
    invoke_with(nested, Inst, Idx, Args, Opts).

invoke_with(Mode, Inst, Idx, Args, Opts) ->
    %% Depth is counted per process, not per instance. A host import may call
    %% back into the instance that called it, or into another one, and either
    %% way the outer interpreter's locals, operand stack and frames hold
    %% references no root can see. Collecting there would free them.
    Depth = enter(),
    %% **The lease is the outermost invocation's, not every frame's.** A nested
    %% call is already inside one, and taking a second would be two atomic
    %% operations per re-entry for nothing. On an ordinary instance this is a
    %% comparison against `undefined` and no atomics at all.
    case Depth =:= 0 andalso Inst#inst.leases =/= undefined of
        false ->
            invoke_at(Mode, Inst, Idx, Args, Opts, Depth);
        true ->
            leased_invoke(Mode, Inst, Idx, Args, Opts, Depth)
    end.

leased_invoke(Mode, Inst, Idx, Args, Opts, Depth) ->
    case wasm_instance:enter_call(Inst) of
        {error, Why} ->
            %% The depth was already taken, and refusing here leaves without
            %% running the invocation.
            leave(Depth),
            {error, err(link, instance_busy,
                        ~"the instance is being captured or destroyed",
                        #{state => Why})};
        ok ->
            try invoke_at(Mode, Inst, Idx, Args, Opts, Depth)
            after
                ok = wasm_instance:leave_call(Inst)
            end
    end.

invoke_at(Mode, Inst, Idx, Args, Opts, Depth) ->
    Limits = maps:merge(Inst#inst.limits, Opts),
    %% Held for the whole outermost execution, so a collection running in
    %% another process cannot free what this one is holding in an operand stack
    %% or a local, where no root can see it. Nested calls are already inside
    %% this process's lease.
    Heap = Inst#inst.heap,
    Leased = Depth =:= 0 andalso wasm_heap:lease(Heap),
    %% The outermost invocation opens the budget every nested and re-entrant
    %% call then shares. Nested ones inherit it, which is the whole point.
    Budget = case Depth of
                 0 -> wasm_exec:open_budget(Limits);
                 _ -> keep
             end,
    %% Brought up to date with what was written since the state was stored,
    %% by `write_memory/3' or another holder, and stored back below if that
    %% changed it.
    Stored = wasm_instance:mut(Inst),
    Mut = wasm_exec:fresh_mems(Stored),
    %% The tier is chosen *here*, once, at the outermost invocation: the entry
    %% runs compiled code when the module has a unit, and otherwise interprets
    %% with that unit in hand, so that `wasm_exec:do_call/4' runs a callee the
    %% unit holds as compiled code. The interpreter's dispatch path is not
    %% touched at all: three separate changes to `run/3', `branch/3' or what
    %% they call have cost about 70% on QuickJS while the synthetic loop
    %% measured nothing. `do_call/4' pays one comparison per call for it, and
    %% its comment says why that one is worth it. See `test/audit/PERF.md'.
    %% A module the cache keeps a record of what ran for is the only one with
    %% a `ran' table, so for any other this is one comparison. With the tier
    %% on, what runs compiled is not lowered and so never recorded anyway.
    ok = case Inst#inst.ran of
             undefined ->
                 ok;
             Ran when Depth =:= 0 ->
                 case maps:get(compile, Limits, false) of
                     true -> ok;
                     _ -> wasm_instance:mark_moved(Inst, Ran)
                 end;
             _ ->
                 ok
         end,
    Entry = case Depth of
                0 -> wasm_jit:entry(Inst, Limits, fun wasm_exec:call/5);
                _ -> fun wasm_exec:call/5
            end,
    try
        settle(Inst, memory_limit(Depth, wasm_error:capture(
          fun() ->
              {ok, Results, Mut0} = Entry(Inst, Mut, Idx, Args, Limits),
              %% At depth zero the call has returned and the operand stack is
              %% empty, so the roots are exactly the globals, the tables, the
              %% passive element segments, the results about to be handed back,
              %% and whatever the embedder is still holding. That is the whole
              %% reason collection can happen here and precisely nowhere else.
              Mut1 = maybe_collect(Inst, Results, Mut0, Depth),
              %% Skip the write-back when nothing was mutated. A function that
              %% only reads (which is most compute) threads the same term
              %% straight through, so `=:=' is a pointer comparison and the
              %% write vanishes. Measured, that write was 177 ns of a 386 ns
              %% call: nearly half the cost of a short invocation was
              %% persisting state that had not changed.
              case Mut1 =:= Stored of
                  true -> ok;
                  false -> ok = wasm_instance:set_mut(Inst, Mut1)
              end,
              {ok, Results}
          end,
          #{func => Idx})))
    catch
        %% No handler caught it, and this is the embedder's own call, so it
        %% becomes the error the embedder receives. Here and not in either
        %% tier, because both let it through and only this frame knows the
        %% call came from the embedder rather than from another instance. The
        %% state at the throw is in the checkpoint, and settling stores it, as
        %% it stores what a trapped call wrote.
        throw:{wasm_exception, Exn} when Mode =:= outermost ->
            settle(Inst, uncaught(Inst, Idx, Exn));
        %% A wasm exception on its way to an enclosing `try_table' escapes
        %% rather than returning, and leaves the store just as a trap does.
        Class:Reason:Stack ->
            _ = settle(Inst, {error, escaped}),
            erlang:raise(Class, Reason, Stack)
    after
        %% After the invocation, not before it: what the tier compiles is chosen
        %% from what this process has actually run, and at the start of a call
        %% that record is empty. See `wasm_jit:after_call/2`.
        Depth =:= 0 andalso wasm_jit:after_call(Inst, Limits),
        Budget =:= keep orelse wasm_exec:close_budget(Budget),
        leave(Depth),
        %% The last reader out performs a collection somebody else asked for
        %% and could not do. Safe here even on the way out of a trap: the
        %% interpreter has fully unwound, so nothing in this process holds a
        %% reference that is not a root.
        case wasm_heap:unlease(Heap, Leased) of
            ok -> ok;
            collect_now -> collect_committed(Heap)
        end
    end.

%% An exception no handler caught, as the error value `call/3' answers. Its
%% values are pinned: they leave the runtime's sight in the error, exactly as a
%% call's results would, and nothing else would keep them alive.
uncaught(#inst{heap = Heap}, Idx, #exn{values = Vs}) ->
    wasm_error:capture(
      fun() ->
          [ok = wasm_heap:pin(Heap, V) || V <- Vs],
          wasm_error:trap(uncaught_exception, #{values => Vs})
      end,
      #{func => Idx}).

%% A trap or error that ends the outermost invocation, after `max_memory_pages'
%% refused a `memory.grow' in it, says so: a guest whose allocator gives up
%% traps as any panic does, and nothing else would tell the two apart. The
%% class and kind stay the guest's.
memory_limit(0, {error, #{ctx := Ctx} = E}) when is_map(Ctx) ->
    case wasm_exec:memory_limit() of
        undefined -> {error, E};
        Limit -> {error, wasm_error:add_context(E, #{memory_limit => Limit})}
    end;
memory_limit(_Depth, Result) ->
    Result.

%% Collecting with the store to ourselves, from committed state. Every
%% instance's `#mut{}` has been written back by now, so there is nothing in
%% hand to prefer over what the registry says.
collect_committed(Heap) ->
    try
        Roots = wasm_heap:pins(Heap) ++
                    lists:append([roots_of(V) || V <- wasm_heap:instances(Heap)]),
        ok = wasm_heap:collect(Heap, Roots)
    after
        ok = wasm_heap:release_exclusive(Heap)
    end.

%% What a trapped computation leaves behind.
%%
%% The store keeps whatever the computation did to it before it trapped, which
%% the specification requires and `linking.wast` asserts. Writes that go
%% straight to a shared structure are there already; the ones threaded through
%% the interpreter's own state are not, and the stack that held them has just
%% unwound. `wasm_exec' records each of those as it happens and this is where
%% one is committed.
%%
%% On success there is nothing to do but forget it: the write-back above has
%% already committed a state at least as new.
settle(#inst{ckpt = Key} = Inst, Result) ->
    case erase(Key) of
        undefined ->
            Result;
        Mut ->
            case Result of
                {error, _} ->
                    %% The instance may itself be gone, which is a value rather
                    %% than a reason to lose the original error.
                    _ = wasm_error:capture(
                          fun() -> {ok, wasm_instance:set_mut(Inst, Mut)} end);
                _ ->
                    ok
            end,
            Result
    end.

%% Nesting depth of `invoke_with/5' in this process. Kept in the process
%% dictionary because it belongs to the call stack, not to any instance: two
%% instances calling each other share one Erlang stack and one answer to
%% "is anything above me still running?".
%%
%% Re-entrancy is legitimate and the specification requires it. Two modules may
%% call each other, and `linking.wast` has one call back into a module that is
%% still running. Refusing it fails three of its assertions.
%%
%% It does cost something, and the price is paid elsewhere: a nested call reads
%% the state as of the last write-back, so it cannot see what the outer call has
%% done, and the outer call's own write-back then discards whatever the inner
%% one did. Measured: a host import calling back into its own instance allocated
%% four objects, and the outer call's return dropped the store from four to one.
%% Fixing that means publishing state across a host call rather than snapshotting
%% it per call, which is affordable only once the object store stops living
%% inside `#mut{}'.
enter() ->
    Depth = case get(wasm_call_depth) of
                undefined -> 0;
                N -> N
            end,
    put(wasm_call_depth, Depth + 1),
    Depth.

leave(0) -> erase(wasm_call_depth), ok;
leave(Depth) -> put(wasm_call_depth, Depth), ok.

%%% -------------------------------------------------------------- gc roots ---

%% Collection runs only when enough has been allocated since the last one, so a
%% call that allocates nothing pays a single integer comparison.
%%
%% Any reference among the results is pinned: it is about to leave the runtime's
%% sight, and nothing else would keep it alive.
maybe_collect(#inst{heap = Heap} = Inst, Results, Mut, Depth) ->
    %% A reference among the results is about to leave the runtime's sight and
    %% nothing else would keep it alive, so it is pinned before anything else
    %% happens. The embedder releases it with `release/2'.
    ok = pin_all(Heap, Results),
    case Depth =:= 0 andalso wasm_heap:should_collect(Heap) of
        false ->
            %% Nested, or nothing worth tracing. Something above a nested call
            %% holds live references in interpreter state that no root sees.
            Mut;
        true ->
            %% Nobody else may be executing against this store while it is
            %% traced. An upgrade from the lease already held succeeds only if
            %% that lease is the only one, so there is nobody to wait for and
            %% no way to deadlock.
            case wasm_heap:try_exclusive(Heap) of
                false ->
                    %% Another process is inside the store, holding references
                    %% in interpreter state that no root can see. Ask, and
                    %% return: a request blocks nobody, and whoever is last out
                    %% will do it.
                    ok = wasm_heap:request_collect(Heap),
                    Mut;
                true ->
                    collect_in_hand(Heap, Inst, Mut),
                    Mut
            end
    end.

%% Every instance sharing this store is traced, not just the one being called.
%% Linked instances exchange references, so an object this instance can no
%% longer reach may still be reachable from a global or a table belonging to
%% one of the others. The instance doing the collecting uses the state it has
%% in hand rather than the committed copy, which is not written back yet.
collect_in_hand(Heap, Inst, Mut) ->
    try
        Others = [V || V <- wasm_heap:instances(Heap),
                       element(1, V) =/= Inst#inst.id],
        Roots = wasm_heap:pins(Heap) ++ roots_of(Inst#inst.elems, Mut)
                    ++ lists:append([roots_of(V) || V <- Others]),
        ok = wasm_heap:collect(Heap, Roots)
    after
        ok = wasm_heap:release_exclusive(Heap)
    end.

pin_all(_Heap, []) -> ok;
pin_all(Heap, [V | Rest]) -> ok = wasm_heap:pin(Heap, V), pin_all(Heap, Rest).

roots_of(View) ->
    try roots_of(wasm_instance:elems_of(View), wasm_instance:mut_of(View))
    catch
        %% The instance is gone but its registration outlived it. Nothing it
        %% held can be reachable, so it contributes no roots.
        throw:{wasm_error, _} -> []
    end.

roots_of(Elems, Mut) ->
    global_roots(Mut) ++ table_roots(Mut) ++ elem_roots(Elems, Mut).

%% A mutable global may hold its value in a shared cell, so the reference has
%% to be read through it rather than taken from the tuple slot. A slot holds
%% an integer, never a reference, and is read the same way.
global_roots(#mut{globals = Globals}) ->
    [wasm_global:value(G) || G <- tuple_to_list(Globals)].

table_roots(#mut{tables = Tables}) ->
    lists:append([wasm_table:to_list(T) || T <- tuple_to_list(Tables)]).

%% Passive element segments are roots.
%%
%% A segment's elements come from constant expressions, and `struct.new' is a
%% constant expression, so a segment can be the only thing referring to an
%% object. It lives in the *immutable* half of the instance, which is why it was
%% missed: the collector reads its roots from `#mut{}'. A segment that has been
%% dropped can never be read again, so it is not a root.
elem_roots(Elems, #mut{dropped_elems = Dropped}) ->
    lists:append([element(I + 1, Elems)
                  || I <- lists:seq(0, tuple_size(Elems) - 1), not maps:is_key(I, Dropped)]).

%%% --------------------------------------------- globals, exports and pins ---

-spec get_global(instance(), binary()) ->
          {ok, [term()]} | {error, wasm_error:error()}.
get_global(Inst, Name) ->
    case wasm_instance:export_kind(Inst, Name) of
        {ok, {global, Idx}} ->
            #mut{globals = Gs} = wasm_instance:mut(Inst),
            %% A mutable global is held in a shared cell, so this reads through
            %% it. `extern/2' deliberately does not: an importer needs the cell.
            V = case element(Idx + 1, Gs) of
                    Cell when is_tuple(Cell), element(1, Cell) =:= wasm_global ->
                        wasm_global:get(Cell);
                    Value -> Value
                end,
            %% Same rule as a call result: it is leaving, so it is pinned.
            ok = wasm_heap:pin(Inst#inst.heap, V),
            {ok, [V]};
        _ ->
            {error, err(link, unknown_export, <<"unknown global export">>,
                        #{name => Name})}
    end.

-spec exports(instance()) -> #{binary() => term()}.
exports(Inst) -> wasm_instance:exports(Inst).

-doc """
Keep a garbage-collected reference alive until you release it.

References that leave the runtime are pinned for you: call results,
`get_global/2` results, and the values carried by an uncaught exception. The
runtime cannot see what you are holding, so without a pin the next collection
frees it.

Pin by hand in one case: **your host function keeps a reference it was passed**.
Its arguments are safe for the duration of the call, because collection does not
run below a live frame, and not afterwards.

```erlang
Fun = fun(_Ctx, [Ref]) ->
          ok = wasm:pin(Inst, Ref),          % keeping it past this call
          ets:insert(mine, {last, Ref}),
          {ok, []}
      end.
```

Reference counted, so a reference pinned twice needs releasing twice.
""".
-spec pin(instance(), term()) -> ok.
pin(Inst, Ref) -> wasm_heap:pin(Inst#inst.heap, Ref).

-doc """
Release a reference, letting it be collected once nothing else holds it.

Releasing something that was never pinned is not an error, so you can release
everything you have seen without tracking which ones counted.
""".
-spec release(instance(), term()) -> ok.
release(Inst, Ref) -> wasm_heap:unpin(Inst#inst.heap, Ref).

-doc """
Release every pinned reference.

Use this when you scope references to a request: run the request, take what you
need out of the results, then drop the lot. Without it, pins accumulate for the
life of the instance.
""".
-spec release_all(instance()) -> ok.
release_all(Inst) -> wasm_heap:unpin_all(Inst#inst.heap).

%%% --------------------------------------------------------------- destroy ---

-doc """
Release an instance's memory pages and state.

Idempotent, and optional: pages are released anyway when the owning process
exits. Calling it returns them sooner, which matters when one process creates
and discards many instances.
""".
-spec destroy(instance()) -> ok.
destroy(Inst) ->
    %% Keeps its published contract, `ok`, whatever the state: a destroy
    %% during a capture **marks and returns**, and the destruction happens when
    %% the capture finishes. Adding a busy return would break every existing
    %% caller to serve a case only the capture path meets, and the image can
    %% still never be taken from a half-destroyed instance, which was the
    %% actual requirement.
    case wasm_instance:begin_destroy(Inst) of
        deferred -> ok;
        now      -> do_destroy(Inst)
    end.

do_destroy(Inst) ->
    %% Anything the guest opened and did not close goes first, while the
    %% instance is still readable.
    _ = wasm_error:capture(fun() -> wasm_instance:run_cleanups(Inst) end),
    %% This instance's *claim* on each memory, not the memory itself. An
    %% imported one belongs to whoever else still holds it and is very likely
    %% still in use; freeing it outright released pages twice and took the node
    %% counter below zero, where it wrapped to 2^64-1 and refused every
    %% allocation on the node afterwards.
    _ = wasm_error:capture(
          fun() ->
              #mut{mems = Mems, tables = Tables, globals = Globals} =
                  wasm_instance:mut(Inst),
              Token = {instance, Inst#inst.id},
              %% One keeper call for all of them rather than one each: a
              %% worker destroys an instance per request.
              Ids = [wasm_memory:resource(Mem) || Mem <- tuple_to_list(Mems)]
                  ++ [wasm_table:forget_local(T) || T <- tuple_to_list(Tables)]
                  %% Only the mutable ones are cells. An immutable global is a
                  %% value in the tuple, with no lifetime to release.
                  ++ [wasm_global:resource(G) || G <- tuple_to_list(Globals),
                                                 wasm_global:is_global(G)],
              wasm_keeper:release_all([{Id, Token} || Id <- Ids])
          end),
    %% The compiled code this instance may have claimed. Same argument as the
    %% memories above: the lease names the instance, so it goes when the
    %% instance does, and until this line it went only when the owning process
    %% died. A process serving many distinct modules pinned the sixteen slots
    %% one at a time and then interpreted for ever.
    _ = wasm_error:capture(fun() -> wasm_jit:release(Inst) end),
    %% The object store goes when the last instance sharing it goes, not with
    %% the first: linked instances hold references into one store.
    ok = wasm_heap:delete(Inst#inst.heap, Inst#inst.id),
    ok = share_ir(Inst),
    %% Releasing the state table last makes this idempotent: a second call finds
    %% it gone, `mut/1' reports a dead instance, and `capture/1' turns that into
    %% a value rather than releasing the same pages twice.
    ok = wasm_instance:release(Inst),
    ok.

%% What this instance lowered, published once for every later instance of its
%% module before the release below erases it. Here and not in `wasm_instance',
%% because publishing asks the module cache, which `wasm_instance' must not
%% call.
share_ir(Inst) ->
    case wasm_instance:unshared_ir(Inst) of
        none -> ok;
        {generation, IRs} -> wasm_instance:publish_generation(Inst, IRs);
        {Key, IRs} -> wasm_module_cache:publish_ir(Key, IRs)
    end.

%%% ------------------------------------------------------------- snapshots ---

-doc """
Capture an initialised instance, so a later one can start where it left off.

```erlang
{ok, M} = wasm:load(Bytes),
{ok, Init} = wasm:instantiate(M, Imports, #{}),
{ok, _} = wasm:call(Init, ~"init", []),
{ok, Image} = wasm:snapshot(Init),
ok = wasm:destroy(Init),

{ok, Fresh} = wasm:restore(Image, FreshImports, #{}),
{ok, _} = wasm:call(Fresh, ~"handle", []).
```

The instance must have been built through `load/1`, must import no memory,
table or global, must have no shared memory and no live objects, and must hold
no reference to another instance. `wasm_snapshot` says why each of those is a
refusal rather than a special case.

**An image is an in-memory optimisation and not durable state.** It is a term:
it lives as long as something holds it and it does not survive the node.
""".
-spec snapshot(instance()) -> {ok, snapshot()} | {error, wasm_error:error()}.
snapshot(Inst) -> snapshot(Inst, #{}).

-doc "As `snapshot/1`, with a `version` and a `compatibility_key`.".
-spec snapshot(instance(), map()) -> {ok, snapshot()} | {error, wasm_error:error()}.
snapshot(Inst, Opts) ->
    %% An instance that did not ask to be snapshotable has no lease counters,
    %% so there is no way to prove no call is running on it. Refused by
    %% construction rather than by checking.
    case wasm_instance:begin_capture(Inst) of
        {error, not_snapshotable} ->
            {error, err(invalid, not_snapshotable,
                        ~"instantiate with `snapshotable => true` to capture",
                        #{})};
        {error, Why} ->
            %% Refuses rather than waiting: waiting invites a deadlock against
            %% the call it is waiting for, and the caller can retry.
            {error, err(link, busy, ~"the instance is in use", #{state => Why})};
        ok ->
            try
                with_module(wasm_instance:module_handle(Inst),
                            fun(Handle, M) ->
                                captured(Inst, Handle, Opts#{module => M})
                            end)
            after
                %% A `destroy/1` that arrived during the capture marked the
                %% instance and returned `ok`; `end_capture/1` is what says so,
                %% rather than this asking and marking a destroy nobody wanted.
                case wasm_instance:end_capture(Inst) of
                    ok          -> ok;
                    destroy_now -> ok = do_destroy(Inst)
                end
            end
    end.

-doc """
Build a fresh instance at a captured point.

**`restore/3`, not an option to `instantiate/3`**, and the difference is a
security property rather than a spelling: the module comes from the image
rather than from the caller, so there is no module argument left to forge.

The imports are **reconstructed, never restored**. You build the WASI config
and every host binding for this request; the image carries only guest-visible
state.

It does **not** run the module's start function. Ordinary instantiation always
does, and repeating arbitrary guest code against fresh imports would redo work
the image already contains.

`profile` in `Opts` expands exactly as it does for `instantiate/3`, and
`memory_opts` is read as it is there.
""".
-spec restore(snapshot(), map(), map()) ->
          {ok, instance()} | {error, wasm_error:error()}.
restore(Snapshot, Bindings, Opts0) ->
    %% An image whose last holder has gone has given its module claim back, so
    %% the module may be evicted and the image is no longer restorable. Said
    %% plainly rather than surfacing as a confusing `module_not_loaded`.
    case wasm_snapshot_owner:holders(wasm_snapshot:owner(Snapshot)) of
        gone ->
            {error, err(invalid, snapshot_invalidated,
                        ~"this image has been released", #{})};
        _ ->
            %% Expanded exactly as `instantiate/3' expands it. It was not, so
            %% a restored instance under `profile => script' kept the default
            %% threshold of 32 and a worker restoring one per request never
            %% reached it.
            case profile(Opts0) of
                {error, _} = E -> E;
                {ok, Opts}     -> restore_1(Snapshot, Bindings, Opts)
            end
    end.

restore_1(Snapshot, Bindings, Opts) ->
    with_module(wasm_snapshot:module_of(Snapshot),
                fun(_Handle, M) ->
                    restored(wasm_snapshot:restore(Snapshot, M, Bindings, Opts))
                end).

%% A restore that failed after building an instance hands it back rather than
%% releasing it, because releasing the state table alone would leave that
%% instance's claims on its memories, tables and globals held. The full
%% teardown is here, and reaching it from `wasm_snapshot` would put the
%% mechanism in this module's cycle with the cache.
restored({error, E, Inst}) ->
    ok = do_destroy(Inst),
    {error, E};
restored(Other) ->
    Other.

%% An instance built inline has no handle at all, and a module that has been
%% evicted no longer resolves. Both are refusals rather than guesses.
with_module(undefined, _F) ->
    {error, err(invalid, module_not_loaded,
                ~"this instance was not built through the module cache", #{})};
with_module(Handle, F) ->
    case wasm_module_cache:get(Handle) of
        {ok, M} -> F(Handle, M);
        {error, not_loaded} ->
            {error, err(invalid, module_not_loaded, ~"module is not loaded",
                        #{handle => Handle})}
    end.

%% The image's claim on its module and its share of the byte budget are held by
%% a process of the image's own, because a term cannot say when it is gone.
%% Attached here rather than inside `wasm_snapshot`, which keeps the mechanism
%% out of this module's cycle with the cache.
captured(Inst, Handle, Opts) ->
    case wasm_snapshot:capture(Inst, Handle, Opts) of
        {error, _} = E ->
            E;
        {ok, Snapshot} ->
            start_owner(Snapshot, Handle)
    end.

%% The owner charges the image and registers its pages with the keeper before
%% any page is built. This process then builds them, which for an image read
%% from a file is the expensive half; a build that fails here ends the owner,
%% and one that dies with this process is ended by the owner's monitor.
start_owner(Snapshot, Handle) ->
    case wasm_snapshot_owner:start(Handle, wasm_snapshot:bytes(Snapshot),
                                   self()) of
        {ok, Owner, Img} ->
            case wasm_error:capture(
                   fun() -> {ok, wasm_snapshot:build(Snapshot, Img)} end) of
                {ok, Built} ->
                    {ok, wasm_snapshot:with_owner(Built, Owner)};
                {error, _} = E ->
                    ok = wasm_snapshot_owner:abandon(Owner),
                    E
            end;
        {error, not_loaded} ->
            {error, err(invalid, module_not_loaded, ~"module is not loaded",
                        #{handle => Handle})};
        {error, _} = E ->
            E
    end.

-doc """
Keep an image alive past the process that captured it.

A holder is dropped when its process dies, so "the capturing process exits and
the image survives" is only true if **another process acquired first**. Do it
in that order: the reverse is a race that would pass most of the time.

Not to be confused with `release/2`, which drops a pin on a garbage-collected
reference. Different subject, adjacent name; this pair is about images.
""".
-spec acquire(snapshot()) -> ok | {error, wasm_error:error()}.
acquire(Snapshot) ->
    case wasm_snapshot_owner:acquire(wasm_snapshot:owner(Snapshot), self()) of
        ok   -> ok;
        gone -> {error, err(invalid, snapshot_invalidated,
                            ~"this image has been released", #{})}
    end.

-doc """
Drop this process's hold on an image. Always `ok`, and never blocks.
""".
-spec release(snapshot()) -> ok.
release(Snapshot) ->
    wasm_snapshot_owner:release(wasm_snapshot:owner(Snapshot), self()).

-doc "What an image holds: its size in bytes, its module and its version.".
-spec snapshot_info(snapshot()) -> map().
snapshot_info(Snapshot) -> wasm_snapshot:info(Snapshot).

%%% -------------------------------------------------------- snapshot files ---

-doc """
Write an image to a file, so a later node need not run `init()` again.

```erlang
ok = wasm:save_snapshot(Image, "/var/cache/wasm/py.img").
```

Written to a temporary file created for this write alone and renamed, so a
reader never sees a half-written file, and readable by this node's user only
(mode `0600`), since an image holds what the guest read. That is BEAM-crash
durability and not host-crash durability: there is no `fsync`, and a machine
that loses power mid-write leaves no file, which is a miss.

**The directory is as trusted as your release.** The same words
`wasm_code_cache` uses, and here they carry more weight: an image is not code
but guest state laid into a live runtime, so anyone who can write the file can
choose what a restored instance believes. Every field is validated on the way
back in and a table slot may name only a function the module has, but that is
containment rather than authentication.
""".
-spec save_snapshot(snapshot(), file:filename_all()) -> ok | {error, wasm_error:error()}.
save_snapshot(Snapshot, Path) ->
    case encode_snapshot(Snapshot) of
        {error, _} = E -> E;
        {ok, Bin}      -> save_write(Bin, Path)
    end.

-doc """
The bytes `save_snapshot/2` would write, for a storage of your own.

```erlang
{ok, Bin} = wasm:encode_snapshot(Image),
{ok, Image2} = wasm:decode_snapshot(Bin, Handle).
```

Checked as a save is, on the ceilings and representability rules a load
enforces, so the runtime never hands out bytes it would then refuse to read.
""".
-spec encode_snapshot(snapshot()) ->
          {ok, binary()} | {error, wasm_error:error()}.
encode_snapshot(Snapshot) ->
    save_encode(wasm_snapshot:to_parts(Snapshot)).

-doc """
An image from the bytes `encode_snapshot/1` gave, for a module the caller
names, checked as `load_snapshot/2` checks a file.
""".
-spec decode_snapshot(binary(), module_()) ->
          {ok, snapshot()} | {error, wasm_error:error()}.
decode_snapshot(Bin, Handle) when is_binary(Bin) ->
    with_module(Handle, fun(_H, M) -> from_file(Bin, Handle, M) end).

%% Validate before writing, on the same ceilings and the same representability
%% rules `load_snapshot/2' enforces, so the runtime never files an image it
%% would then refuse to read.
save_encode(Parts) ->
    case wasm_snapshot_file:limits() of
        {error, _} = E -> E;
        {ok, Lim} ->
            case wasm_snapshot_file:representable(Parts, Lim) of
                {error, _} = E -> E;
                ok             -> {ok, wasm_snapshot_file:encode(Parts)}
            end
    end.

save_write(Bin, Path) ->
    case wasm_file_cache:write_atomic(Path, Bin) of
        ok ->
            ok;
        {error, {rename, Why}} ->
            {error, err(invalid, snapshot_not_written,
                        ~"the image could not be renamed into place",
                        #{reason => Why})};
        {error, {write, Why}} ->
            {error, err(invalid, snapshot_not_written,
                        ~"the image could not be written", #{reason => Why})}
    end.

-doc """
Read an image back, for a module the **caller** names.

```erlang
{ok, Handle} = wasm:load(Bytes),
{ok, Image} = wasm:load_snapshot("/var/cache/wasm/py.img", Handle).
```

The module is an argument rather than something the file chooses, which is the
opposite of `restore/3` and is the same protection from the other side: on the live
path taking the module from the image is what closes the forgery, and off disk
a file that picked its own module would open it again. An image whose recorded
hash is not this handle's is refused.

Everything else a file could lie about is bounded by the module too: the
decompressed size is checked against what its memories may hold before a byte
is allocated.
""".
-spec load_snapshot(file:filename_all(), module_()) ->
          {ok, snapshot()} | {error, wasm_error:error()}.
load_snapshot(Path, Handle) ->
    case file:read_file(Path) of
        {error, Why} ->
            {error, err(invalid, snapshot_not_read, ~"the image could not be read",
                        #{reason => Why})};
        {ok, Bin} ->
            decode_snapshot(Bin, Handle)
    end.

from_file(Bin, Handle, M) ->
    case wasm_snapshot_file:limits() of
        {error, _} = E -> E;
        {ok, Lim} ->
            %% Defence in depth: a validation refusal below is a named value,
            %% but a planted image reaching an unguarded raise anywhere on the
            %% decode path is still turned into one rather than escaping.
            wasm_error:capture(fun() ->
                case wasm_snapshot_file:decode(Bin, Lim) of
                    {error, _} = E ->
                        E;
                    {ok, Parts} ->
                        case wasm_snapshot:from_parts(Parts, Handle, M) of
                            {error, _} = E -> E;
                            {ok, Image}    -> adopt(Image, Handle)
                        end
                end
            end)
    end.

%% An image off disk gets an owner exactly as a captured one does: it holds the
%% module claim and the byte charge, and a term cannot say when it is gone.
adopt(Image, Handle) ->
    start_owner(Image, Handle).

%%% --------------------------------------------- compiled code ahead of time ---

-doc """
Compile a module's functions now, into the bytes of a unit file, so a node can
load compiled code before its first call instead of compiling it in the
background.

Write the bytes to a file you ship in your release and give it to `preload/1`
at boot. Takes a handle from `load/1`, because the file names the module by its
content hash. `Opts`:

- `functions`: `all`, the default, or a list of function indexes, at most
  4,096. A list is what a large guest needs: `wasm_jit:compiled_functions/1`
  gives what the tier compiled, and `wasm_jit:executed_functions/1` what any
  process ran, threads of a component included.
- `quality`: `full`, the default, or `baseline`.
- `memory`: the kind of memory the code is for, `words64`, the default, or
  `native` (`t:wasm_memory:kind/0`). Compiled code reads the module's first
  memory directly, so a unit is built for one kind, and an instance only
  runs the unit built for the kind of its own. Name the file with
  `wasm_unit_file:name/2`. The unit for a `native` memory can be built on a
  node without the memory library, and only loads on one that has it.

A function the compiler refuses is left out, and `Info` says how many:
`#{compiled := N, left_out := M}`.

A large request is compiled in parts at once, up to eight and no more than
the node has schedulers, which is faster and takes less memory than one
part: CPython's request set built in a sixth of the time with about half
the peak memory. The file holds every part, and `preload/1` loads them
together, each into a slot of its own. Requests run about 4% slower on
parts than on one unit, at most 4.6%, because the parts call each other by
module.
""".
-spec precompile(module_(), #{functions => all | [non_neg_integer()],
                              quality => full | baseline,
                              memory => wasm_memory:kind()}) ->
          {ok, binary(), #{compiled := non_neg_integer(),
                           left_out := non_neg_integer()}}
          | {error, wasm_error:error()}.
precompile({wasm_module, _} = Handle, Opts) when is_map(Opts) ->
    with_module(Handle, fun(_H, M) ->
        Slot = wasm_jit:home_slot(M, maps:get(memory, Opts, words64)),
        case wasm_jit:precompile(M, Opts, Slot) of
            {ok, _, _} = Ok -> Ok;
            {error, Kind, Ctx} -> {error, err(invalid, Kind, precompile_msg(Kind), Ctx)}
        end
    end);
precompile(_Module, _Opts) ->
    {error, err(invalid, not_a_handle,
                ~"precompile/2 takes a handle from load/1", #{})}.

precompile_msg(bad_function) -> ~"not a function of this module that can be compiled";
precompile_msg(bad_quality) -> ~"quality is full or baseline";
precompile_msg(bad_memory) -> ~"memory is words64 or native";
precompile_msg(too_many_functions) -> ~"more functions than one unit holds";
precompile_msg(nothing_to_compile) -> ~"none of these functions can be compiled";
precompile_msg(compile_budget) -> ~"the node's compile budget is in use";
precompile_msg(_) -> ~"the compile failed".

-doc """
Load a unit file `precompile/2` wrote, before the module's first call.

Call it from your application's `start/2` or your top supervisor's `init/1`:
the calling process holds the compiled code while it lives. An instance of the
module then runs compiled code from its first call when the tier is on for it
(`compile => true`), including a call that never returns. A miss is never an
error: the module interprets and the tier compiles it as it would have.

| answer | when |
| --- | --- |
| `ok` | loaded, or already loaded |
| `{miss, not_started}` | the `wasm` application is not running |
| `{miss, not_read}` | the file could not be read |
| `{miss, corrupt}` | the file is damaged, or larger than any unit |
| `{miss, format}` | a unit-file format this runtime does not know |
| `{miss, abi}`, `{miss, otp_release}`, `{miss, emulator}` | built for another runtime |
| `{miss, architecture}` | built for another word size or byte order, or by an earlier build that recorded the platform's name |
| `{miss, no_memory_library}` | built for a `native` memory, on a node whose memory library is not built |
| `{miss, loading}` | the tier is compiling this module now |
| `{miss, slot_busy}` | another module holds one of the slots it was built for |
| `{miss, load_failed}` | the code server refused it |

Loading holds up other module loads on the node for as long as it takes, up to
a few seconds for a large guest, so call it before taking traffic.
""".
-spec preload(file:filename_all()) -> ok | {miss, atom()}.
preload(File) ->
    case whereis(wasm_code_slots) of
        undefined ->
            {miss, not_started};
        _ ->
            case filelib:file_size(File) > wasm_unit_file:max_bytes() of
                true ->
                    {miss, corrupt};
                false ->
                    case file:read_file(File) of
                        {ok, Bin} -> preload_bytes(Bin);
                        {error, _} -> {miss, not_read}
                    end
            end
    end.

preload_bytes(Bin) ->
    try wasm_jit:preload_unit(Bin, self())
    catch exit:_ -> {miss, not_started}
    end.

-doc """
`preload/1` for every module your application declares, as
`{env, [{wasm_modules, [#{file => "priv/x.wasm"}, ...]}]}` in its `.app` file.

Each unit file is the module's file with `.unit` added, in your application's
directory, where `scripts/wasm-units.escript` writes it at build time.
""".
-spec preload_app(atom()) -> [{string(), ok | {miss, atom()}}].
preload_app(App) ->
    case code:lib_dir(App) of
        {error, _} ->
            [];
        Dir ->
            [{F, preload(filename:join(
                           Dir, wasm_unit_file:name(F, maps:get(memory, E, words64))))}
             || #{file := F} = E <- application:get_env(App, wasm_modules, []),
                is_list(F)]
    end.

%%% ----------------------------------------------- extern and export types ---

-doc """
Take an instance's export in the form another module can import it.

Functions come back as host functions, so wasm-to-wasm linking reuses the same
import mechanism as Erlang-implemented imports rather than needing a second path
through the interpreter.
""".
-spec extern(instance(), binary()) -> {ok, extern()} | {error, wasm_error:error()}.
extern(Inst, Name) ->
    case wasm_instance:snapshotable(Inst) of
        true ->
            %% A lease on `call/4' alone does not cover this: `extern/2` hands
            %% out **mutable** memory, table and global handles, and a capture
            %% could then read a torn image while the state machine reported
            %% the instance quiescent. Refusing costs nothing worth mourning:
            %% an initialisation instance exists to be captured once and
            %% destroyed, and nothing needs to export a handle out of it.
            {error, err(link, instance_snapshotable,
                        ~"a snapshotable instance does not hand out handles",
                        #{name => Name})};
        false ->
            extern_1(Inst, Name)
    end.

-doc false.
%% As `extern/2', for the component linker only: the handle goes to a sibling
%% core of the same component, which is built, captured and restored with this
%% one and under the same leases, so a snapshotable core may hand it over.
-spec extern_sibling(instance(), binary()) -> {ok, extern()} | {error, wasm_error:error()}.
%%
%% A function goes by the instance's id, as a `funcref' does, and not by the
%% record: the closure sits in the importing core's function table, which a
%% component's thread process copies when it starts, and a copy keeps no
%% sharing, so every closure holding the record copied all of it again. The
%% owner and its threads remember every core of the component.
extern_sibling(Inst, Name) ->
    case extern_1(Inst, Name) of
        {ok, {wasm_func, _, Type}} ->
            Id = wasm_instance:id(Inst),
            {ok, {wasm_func,
                  fun(_Ctx, Args) ->
                          case wasm_instance:lookup(Id) of
                              {ok, I} ->
                                  nested_result(call_nested(I, Name, Args));
                              error ->
                                  wasm_error:trap(foreign_reference,
                                                  #{instance => Id})
                          end
                  end, Type}};
        Other ->
            Other
    end.

nested_result({ok, Results}) -> {ok, Results};
nested_result({error, Err}) -> erlang:throw({wasm_error, Err}).

extern_1(Inst, Name) ->
    case wasm_instance:export_kind(Inst, Name) of
        {ok, {func, _}} ->
            %% A host function must answer `{ok, Results}' or `{trap, Reason}'.
            %% `call/3' answers `{ok, _}' or `{error, _}', so handing it over
            %% directly meant a trap in an imported function arrived as a shape
            %% the interpreter could not match, and surfaced as an internal
            %% `try_clause' error instead of the trap it actually was.
            %%
            %% Re-throwing preserves the callee's class, kind and context, so a
            %% trap crossing a module boundary reads the same as one that did
            %% not cross it.
            %% Tagged with its type, so an importer declaring a different
            %% signature is a link error. An embedder's own function stays a
            %% bare fun and is taken on trust, since it has no type to carry.
            %% Calls through `call_nested/3', not `call/3': an exception must
            %% keep unwinding into the *caller's* instance, where a `try_table'
            %% may catch it. Converting it to an error here would lose it.
            Fun = fun(_Ctx, Args) ->
                          nested_result(call_nested(Inst, Name, Args))
                  end,
            {ok, {wasm_func, Fun, wasm_instance:func_type(Inst, Name)}};
        {ok, {global, Idx}} ->
            #mut{globals = Gs} = wasm_instance:mut(Inst),
            %% Tagged with its declared type, for the same reason a function
            %% export is: a bare value cannot say whether it is `funcref',
            %% `(ref func)' or `(ref $t)', and the importer has to check that.
            %% A mutable global hands over its cell so the importer shares it;
            %% an immutable one hands over the value.
            #globaltype{mut = Mut} = GT = wasm_instance:global_type(Inst, Idx),
            case Mut of
                var -> {ok, {wasm_global, element(Idx + 1, Gs), GT}};
                const -> {ok, {wasm_global_const, element(Idx + 1, Gs), GT}}
            end;
        {ok, {tag, Idx}} ->
            %% A tag is an identity: the importer must receive the very same
            %% one, so that a `throw' here is caught by a `catch' there.
            {ok, wasm_instance:tag(Inst, Idx)};
        {ok, {mem, Idx}} ->
            #mut{mems = Ms} = wasm_instance:mut(Inst),
            {ok, element(Idx + 1, Ms)};
        {ok, {table, Idx}} ->
            #mut{tables = Ts} = wasm_instance:mut(Inst),
            %% A table handle is a reference, so the importer shares the table
            %% rather than receiving a snapshot of it.
            {ok, element(Idx + 1, Ts)};
        error ->
            {error, err(link, unknown_export, <<"unknown export">>,
                        #{name => Name})}
    end.

-doc """
The type of a core function a module exports, read from the module bytes without
instantiating it. Only the sections that type it are decoded: a module whose
code is malformed still answers.

For a static check that must run before any core start function does, e.g. the
Component Model verifying a `canon lift`'s core function has the signature the
Canonical ABI derives from the declared component type. Returns the core
function's `{Params, Results}` value-type lists, or a named error if the module is
undecodable, the export is missing, or it is not a function export.
""".
-spec func_type_of(binary(), binary()) ->
          {ok, {[valtype()], [valtype()]}} | {error, term()}.
func_type_of(Bytes, Name) ->
    case func_types_of(Bytes) of
        {ok, Types} ->
            case maps:find(Name, Types) of
                {ok, Type} -> Type;
                error -> {error, {not_a_func_export, Name}}
            end;
        {error, _} = E ->
            E
    end.

-doc """
The type of every function a module exports, from one read of its bytes,
without instantiating it. Only the type, import, function and export sections
are decoded; the code is not, nor checked.

`#{Name => {ok, {Params, Results}} | {error, Why}}`, one entry per function
export: a caller checking several exports of one module, such as every
`canon lift` of a component naming the same core, decodes it once rather
than once per export. `{error, {undecodable_core, _}}` when the bytes do not
decode.
""".
-spec func_types_of(binary()) ->
          {ok, #{binary() => {ok, {[valtype()], [valtype()]}} | {error, term()}}}
          | {error, term()}.
func_types_of(Bytes) ->
    %% Only the sections an export is typed by: decoding the code as well cost
    %% 2.2 ms a prepare on `realupper', 13 times what the rest of it costs.
    try wasm_decode:interface_unchecked(Bytes) of
        #module{types = Types, imports = Imports, funcs = Funcs, exports = Exports} ->
            Imported = [T || #import{desc = {func, T}} <- Imports],
            Space = list_to_tuple(Imported ++ [T || #func{type = T} <- Funcs]),
            {ok, maps:from_list(
                   [{N, export_functype(Types, Space, Idx)}
                    || #export{name = N, desc = {func, Idx}} <- lists:reverse(Exports)])}
    catch
        _:Reason -> {error, {undecodable_core, Reason}}
    end.

%% `lists:reverse/1' above so that, for a name exported twice, the first export
%% wins, as `func_type_of/2' always answered.
export_functype(Types, Space, FuncIdx) when FuncIdx < tuple_size(Space) ->
    functype_at(Types, element(FuncIdx + 1, Space));
export_functype(_Types, _Space, FuncIdx) ->
    {error, {func_index_out_of_range, FuncIdx}}.

functype_at(Types, TypeIdx) when is_integer(TypeIdx), TypeIdx < length(Types) ->
    case lists:nth(TypeIdx + 1, Types) of
        #subtype{body = #functype{params = P, results = R}} -> {ok, {P, R}};
        _                                                   -> {error, {not_a_functype, TypeIdx}}
    end;
functype_at(_Types, TypeIdx) ->
    {error, {type_index_out_of_range, TypeIdx}}.

%%% ---------------------------------------------------------- host helpers ---

-doc """
Read a byte range from a host function's instance.

Accepts either an instance or the context map a host function receives, so
imports can be written without unpacking anything.
""".
-spec read_memory(instance() | map(), non_neg_integer(), non_neg_integer()) ->
          {ok, binary()} | {error, wasm_error:error()}.
read_memory(Ctx, Addr, Len) ->
    with_memory(Ctx, fun(Mem) -> {ok, wasm_memory:load_bytes(Mem, Addr, Len)} end).

-spec write_memory(instance() | map(), non_neg_integer(), binary()) ->
          ok | {error, wasm_error:error()}.
write_memory(#inst{leases = L} = Inst, Addr, Bin) when L =/= undefined ->
    %% The other route into an instance's state that a call lease does not
    %% cover. It goes straight to `wasm_memory:store_bytes/3`, so without this
    %% a capture could read half of a write.
    case wasm_instance:enter_call(Inst) of
        {error, Why} ->
            {error, err(link, instance_busy,
                        ~"the instance is being captured or destroyed",
                        #{state => Why})};
        ok ->
            try with_memory(Inst, fun(M) -> wasm_memory:store_bytes(M, Addr, Bin) end)
            after
                ok = wasm_instance:leave_call(Inst)
            end
    end;
write_memory(Ctx, Addr, Bin) ->
    with_memory(Ctx, fun(Mem) -> wasm_memory:store_bytes(Mem, Addr, Bin) end).

-spec memory_size(instance() | map()) -> {ok, non_neg_integer()} | {error, term()}.
memory_size(Ctx) ->
    with_memory(Ctx, fun(Mem) -> {ok, wasm_memory:size_pages(Mem)} end).

with_memory(Ctx, Fun) ->
    wasm_error:capture(
      fun() ->
          Mut = case Ctx of
                    #{mut := M} -> M;
                    #inst{} -> wasm_instance:mut(Ctx)
                end,
          case Mut#mut.mems of
              {} -> wasm_error:link_error(no_memory, <<"instance has no memory">>, #{});
              Mems -> Fun(element(1, Mems))
          end
      end).

%%% --------------------------------------------------------------- errors ---

-spec format_error(wasm_error:error()) -> iolist().
format_error(E) -> wasm_error:format(E).

err(Class, Kind, Msg, Ctx) ->
    #{class => Class, kind => Kind, msg => Msg, ctx => Ctx}.
