-module(wasm_component_link).
-moduledoc """
Read a component's wiring diagram and build its cores.

A component holds one or more core modules plus a wiring diagram (its
core-instance, alias and canon sections) saying how each core gets its imports
and which functions the component exposes. `wasm_component` runs a program by
picking one core and binding its imports to our WASI host functions by name. That
is enough when the program core asks for WASI directly, which every component we
build ourselves does.

This module adds the missing case: a core whose imports are satisfied by *another
core's exports*, not by a host function. It walks the top-level sections in order,
building the core-instance graph, so a core can be instantiated with the exports
of a core built before it (`wasm:extern/2` carries an export across, and one
shared store via `#{link => ...}` lets a memory or table of one core serve
another).

It covers the preview1-to-preview2 adapter too: the startup cycle a shim table
breaks, and the `canon lower` and `canon lift` functions between the cores,
sync and async (`wasm_async`). A single-core program stays on
`wasm_component`'s direct path.

## Where things are

| you want | look at |
| --- | --- |
| reading the section stream into a graph | `parse/1`, `fold_sections/3` |
| rejecting a bad `canon lift` before any core runs | `validate_lifts/2` |
| building every core in graph order | `link/4`, `fold/2`, `step/2` |
| which core is the entry | `entry/1` |
| one core instance: its imports and its instantiation | `instantiate_core/3`, `imports_for/3`, `host_import/2` |
| aliases into the index spaces | `alias_into/5`, `export_val/3`, `synthetic/2` |
| decoding `canon` functions and their options | `canon/1`, `canonopts/1` |
| a lowered host function, and the realloc it allocates through | `lowered/4`, `bind_realloc/3` |
| which component import a lowered function stands for, and a core's imports from outside the component | `external_side/3`, `lowered_origin/2`, `externals/3` |
| `resource.drop` and destructors | `resource_drop/5`, `resource_dtor/2` |
| what the component exports, and how | `export_map/1`, `export_encodings/1`, `export_bindings/1` |
| the exports with their function types, in binary order, for `wasm_component:describe/1` | `describe_exports/2`, over `export_func_list/1` |
| a core's own imports | `core_imports/1` |
| freeing the cores a failed link built | `destroy_built/1` |

Nothing here raises: a malformed section or an unresolved import is a returned
error value carrying a kind and context, and no name a component supplies becomes
an atom.
""".

-include("wasm_component.hrl").

%% The component sort byte of a function, in an export's sortidx.
-define(SORT_FUNC, 1).

-export([fold_sections/3, skip_export_desc/1, load_core/2]).
-export([parse/1, link/4, core_imports/1, export_map/1, export_encodings/1,
         export_bindings/1, exports_resolve_on_entry/3, starts_off_entry/2,
         validate_lifts/2,
         validate_lifts/3, resource_info/2, resource_info/3, parsed/1,
         describe_exports/2]).

-export_type([async_target/0, graph/0, item/0, parsed/0]).

%% One entry of an index space, in the order the sections define it. The
%% interpreter folds over this list assigning indices per kind.
-type item() ::
        {core_module, binary()}
      | {core_instance, {instantiate, non_neg_integer(),
                         [{binary(), non_neg_integer()}]}}
      | {core_instance, {exports, [{binary(), core_sort(), non_neg_integer()}]}}
      | {core_alias, core_sort(), non_neg_integer(), binary()}
      | {comp_func_alias, non_neg_integer(), binary()}
      | {canon_lower, non_neg_integer(), non_neg_integer() | none,
         string_encoding(), async_mark()}
      | {canon_lift, non_neg_integer(), string_encoding(), async_mark(),
         non_neg_integer() | none, non_neg_integer() | none, non_neg_integer()}
      | {canon_async, atom(), map()}
      | {canon_resource, new | drop | rep, non_neg_integer()}
      | {comp_import_instance, binary()}
      | {comp_import_func, binary()}
      | {comp_export, binary(), byte(), non_neg_integer()}.

-type core_sort() :: func | table | memory | global.

%% The `string-encoding` canon option: UTF-8, UTF-16 or Latin-1+UTF-16, each
%% marshalled as the canon def declares.
-type string_encoding() :: utf8 | utf16 | latin1_utf16.

%% A lift/lower is `sync`, or `{async, Callback}` where Callback is the callback core
%% function index (or `none` for the stackful async lift with no callback).
-type async_mark() :: sync | {async, non_neg_integer() | none}.

-type graph() :: [item()].
%% What `parse/1' answers, which the readers below take in place of the bytes so
%% that `wasm_component:prepare/1' parses a component's graph once, not once a
%% reader.
-type parsed() :: {ok, graph()} | {error, term()}.
%% An async export's lift and callback core functions, as `{Instance, Name}'.
-type async_target() :: #{lift := {wasm:instance(), binary()},
                          callback := {wasm:instance(), binary()} | none}.

%% A resource built-in an entry core imports, and the type it acts on.
-type intrinsic() :: {new | drop | rep, non_neg_integer() | undefined}.

%% The import section id inside a *core* module's own section stream (not a
%% component section).
-define(CORE_SEC_IMPORT, 2).
-define(CORE_SEC_EXPORT, 7).
-define(CORE_SEC_START, 8).

-doc """
`parse/1`, for the readers that take its answer in place of the bytes: a
component this parser cannot read, or one that makes it raise, is
`{error, _}`, which each reader turns into the answer it gives for bytes it
cannot read.
""".
-spec parsed(binary()) -> parsed().
parsed(Sec) ->
    try parse(Sec)
    catch Class:Reason -> {error, {Class, Reason}}
    end.

-doc """
Parse a component's top-level sections into an ordered item list.

The component preamble (`00 61 73 6d 0d 00 01 00`) is already stripped by the
caller; `Bin` is the section stream. A section the linker does not act on, such
as a custom section, is stepped over by its declared size, so parsing always
reaches the next section.
""".
-spec parse(binary()) -> {ok, graph()} | {error, term()}.
parse(Bin) ->
    Step = fun(Id, Content, Items) ->
               {ok, New} = section(Id, Content),
               lists:reverse(New) ++ Items
           end,
    case fold_sections(Step, [], Bin) of
        {ok, Items}     -> {ok, lists:reverse(Items)};
        {truncated, Id} -> {error, {truncated_section, Id}}
    end.

-doc """
Fold `Fun(Id, Content, Acc)` over a component's top-level sections, in order.

Each section is a one-byte id, a u32 size, then that many content bytes. The
one walk `parse/1` and `wasm_component:decode/1` share; each decides what a
section means and what a truncated one is called.
""".
-spec fold_sections(fun((byte(), binary(), Acc) -> Acc), Acc, binary()) ->
          {ok, Acc} | {truncated, byte()}.
fold_sections(_Fun, Acc, <<>>) ->
    {ok, Acc};
fold_sections(Fun, Acc, <<Id, Rest0/binary>>) ->
    {Size, Rest1} = wasm_leb128:u32(Rest0),
    case Rest1 of
        <<Content:Size/binary, Rest2/binary>> ->
            fold_sections(Fun, Fun(Id, Content, Acc), Rest2);
        _ ->
            {truncated, Id}
    end.

%% Each recognised section yields its entries as items, in order. An
%% unrecognised one yields none.
section(?SEC_CORE_MODULE, Content) ->
    {ok, [{core_module, Content}]};
section(?SEC_CORE_INSTANCE, Content) ->
    vec(Content, fun core_instance/1, fun(E) -> {core_instance, E} end);
%% A nested component definition: the content is itself a full component binary
%% (its own `\0asm` preamble and sections), so composition can instantiate it
%% recursively. Component composition (`wac`) produces these.
section(?SEC_COMPONENT, Content) ->
    {ok, [{component_def, Content}]};
section(?SEC_COMP_INSTANCE, Content) ->
    vec(Content, fun comp_instance/1, fun(E) -> E end);
section(?SEC_ALIAS, Content) ->
    vec(Content, fun alias_entry/1, fun(E) -> E end);
section(?SEC_CANON, Content) ->
    vec(Content, fun canon/1, fun(E) -> E end);
section(?SEC_COMP_IMPORT, Content) ->
    vec(Content, fun comp_import/1, fun(E) -> E end);
section(?SEC_EXPORT, Content) ->
    %% Export entries are advisory for linking (see `export_map/1`); an entry shape
    %% this parser does not read must not break the whole parse, so a failure here
    %% yields no export items rather than raising.
    try vec(Content, fun comp_export/1, fun(E) -> E end)
    catch
        _:_ -> {ok, []}
    end;
section(_Other, _Content) ->
    {ok, []}.

%% A component export: a name, a sort byte, an index into that sort's space, and an
%% optional type ascription (`0x00` absent, the toolchain-common case). Consuming the
%% ascription is what keeps a section with more than one export aligned; without it the
%% first export parses and the next reads from the wrong offset.
%% Only func exports (sort 1) are resolved to a core function; the rest are carried so
%% linking can skip them without misreading the section.
comp_export(Bin) ->
    {Name, _Attrs, R2} = wasm_component_types:extern_name(Bin),
    <<Sort, R3/binary>> = R2,
    {Idx, R4} = wasm_leb128:u32(R3),
    {{comp_export, Name, Sort, Idx}, skip_export_desc(R4)}.

-doc """
Skip the optional type ascription after an export's sortidx.

`0x00` is absent, which is all the standard toolchain emits. A present one
(`0x01 ...`) is left for the next entry rather than misparsed; that shape has
not been observed.
""".
-spec skip_export_desc(binary()) -> binary().
skip_export_desc(<<16#00, Rest/binary>>) -> Rest;
skip_export_desc(Rest)                   -> Rest.

-doc """
Map each component func export name to the core function that implements it.

Resolves the export section (name -> component-func index) through the graph
(component-func index -> `canon lift` of a core-func index -> the core alias'
export name), so an export renamed from its core function is callable by its
component name. A function an exported interface holds is keyed
`<interface>#<function>`. An export that does not resolve to a lifted core
function (an imported function) is omitted, and the caller falls back to the
name it was given.
""".
-spec export_map(binary() | parsed()) -> #{binary() => binary()}.
export_map(Sec) when is_binary(Sec) ->
    export_map(parsed(Sec));
export_map(Parsed) ->
    %% Never fail: an export section this parser cannot read yields an empty map, and
    %% the caller falls back to calling the export by its own name.
    try
        case Parsed of
            {ok, Graph} ->
                {CompFuncs, CoreNames} = index_spaces(Graph),
                maps:from_list(
                  [{Name, CoreName}
                   || {Name, Idx} <- maps:to_list(export_funcs(Graph)),
                      {lift, CFI} <- [maps:get(Idx, CompFuncs, undefined)],
                      CoreName <- [maps:get(CFI, CoreNames, undefined)],
                      is_binary(CoreName)]);
            {error, _} ->
                #{}
        end
    catch
        _:_ -> #{}
    end.

-doc """
Whether the largest-core fast path resolves every exported function correctly.

`true` only when every exported function's lift that names a core-func alias
targets a core instance of the entry module `EntryModIdx`, except an interface
function's lift on another core whose name the entry core (`EntryBytes`) does not
export: called by name it is not found, rather than found in the wrong core. When
it is `false`, the caller must interpret the full graph (build every core,
dispatch each export to the instance its lift names) rather than call the largest
core by export name. Tolerant: a graph it cannot read, or a lift it cannot pin to
an alias, yields `true` (the fast path, unchanged).
""".
-spec exports_resolve_on_entry(binary() | parsed(), non_neg_integer(), binary()) ->
          boolean().
exports_resolve_on_entry(Sec, EntryModIdx, EntryBytes) when is_binary(Sec) ->
    exports_resolve_on_entry(parsed(Sec), EntryModIdx, EntryBytes);
exports_resolve_on_entry(Parsed, EntryModIdx, EntryBytes) ->
    try
        case Parsed of
            {ok, Graph} ->
                {CompFuncs, AliasInst} = alias_spaces(Graph),
                InstMods = inst_modules(Graph),
                OnEntry = fun(Idx) ->
                                  export_on_entry(Idx, CompFuncs, AliasInst, InstMods,
                                                  EntryModIdx)
                          end,
                %% An interface function lifted from another core needs that
                %% core built only when the entry core exports a function of
                %% the same name: a call by name would reach the wrong one.
                %% Otherwise a call by name finds nothing, as before, and
                %% every request of a proxy component (`run' in a shim core,
                %% `handle' in the main one) would build all its cores.
                Top = [Idx || {comp_export, _, 1, Idx} <- Graph],
                Iface = [Idx || {Name, Idx} <- maps:to_list(export_funcs(Graph)),
                                binary:match(Name, <<"#">>) =/= nomatch],
                Off = [Idx || Idx <- Iface, not OnEntry(Idx)],
                lists:all(OnEntry, Top) andalso
                    (Off =:= [] orelse no_collision(Off, CompFuncs, Graph, EntryBytes));
            {error, _} ->
                true
        end
    catch
        _:_ -> true
    end.

-doc """
Whether building a core other than the entry runs guest code: the graph
instantiates another module that has a start function.

`wasm-tools component new` calls a reactor's `_initialize` that way, from the
start function of a small core it adds, and TinyGo sets up its runtime there.
When it is `true`, the caller must build every core, or the start function
never runs. Tolerant: a graph it cannot read yields `false`, which leaves the
path as `exports_resolve_on_entry/3` chose it.
""".
-spec starts_off_entry(binary() | parsed(), non_neg_integer()) -> boolean().
starts_off_entry(Sec, EntryModIdx) when is_binary(Sec) ->
    starts_off_entry(parsed(Sec), EntryModIdx);
starts_off_entry(Parsed, EntryModIdx) ->
    try
        case Parsed of
            {ok, Graph} ->
                Mods = list_to_tuple([B || {core_module, B} <- Graph]),
                lists:any(fun(ModIdx) ->
                                  ModIdx =/= EntryModIdx andalso
                                      has_start(element(ModIdx + 1, Mods))
                          end, lists:usort(maps:values(inst_modules(Graph))));
            {error, _} ->
                false
        end
    catch
        _:_ -> false
    end.

has_start(<<16#00, 16#61, 16#73, 16#6d, _:4/binary, Rest/binary>>) ->
    has_start_section(Rest).

has_start_section(<<>>) ->
    false;
has_start_section(<<?CORE_SEC_START, _/binary>>) ->
    true;
has_start_section(<<_Id, Rest0/binary>>) ->
    {Size, Rest1} = wasm_leb128:u32(Rest0),
    <<_:Size/binary, Rest2/binary>> = Rest1,
    has_start_section(Rest2).

-doc """
Statically check every `canon lift` against its declared component function type.

For each lift the Canonical ABI derives a core signature from the component
function type it declares (params flatten and, past 16 slots, spill to one
pointer; a result of more than one core value returns through a pointer). That
derived signature must equal the core function's own type, read from the module
bytes without instantiating anything. `{error, {invalid_lift_type, _}}` when a
lift declares a type its core function cannot have (e.g. lifting a core `f64` as a
component `u32`), so the component is rejected before any core runs. Tolerant: a
graph, type or core it cannot read yields `ok`, leaving instantiation to fail (or
succeed) as before rather than block on an unreadable input.

`CoreMods` is the component's core module bytes in module-index order.
""".
-spec validate_lifts(binary(), [binary()]) -> ok | {error, term()}.
validate_lifts(Sec, CoreMods) ->
    validate_lifts(Sec, CoreMods, wasm_component_types:type_space(Sec)).

-doc """
As `validate_lifts/2`, with the type space `Types` already built, and the
graph as `parsed/1` gives it in place of the bytes.
""".
-spec validate_lifts(binary() | parsed(), [binary()], map()) -> ok | {error, term()}.
validate_lifts(Sec, CoreMods, Types) when is_binary(Sec) ->
    validate_lifts(parsed(Sec), CoreMods, Types);
validate_lifts(Parsed, CoreMods, Types) ->
    try
        case Parsed of
            {ok, Graph} ->
                {_CompF, CoreNames} = index_spaces(Graph),
                {_CompF2, AliasInst} = alias_spaces(Graph),
                InstMods = inst_modules(Graph),
                %% The whole type space: a lift's type index counts every type
                %% defined, imported, aliased or exported before it, in every
                %% type section. Reading only the first section checked 9 of the
                %% 112 lifts in the committed fixtures.
                Sigs = core_sigs(Graph, AliasInst, InstMods, CoreMods),
                check_lifts(Graph, CoreNames, AliasInst, InstMods, Types, Sigs);
            {error, _} ->
                ok
        end
    catch
        _:_ -> ok
    end.

check_lifts([], _CoreNames, _AliasInst, _InstMods, _Types, _Sigs) ->
    ok;
check_lifts([{canon_lift, CFI, _Enc, Async, _Rl, _P, Ft} | Rest],
            CoreNames, AliasInst, InstMods, Types, Sigs) ->
    case lift_signatures(CFI, Ft, Async, CoreNames, AliasInst, InstMods, Types,
                         Sigs) of
        skip ->
            check_lifts(Rest, CoreNames, AliasInst, InstMods, Types, Sigs);
        {Expected, Expected} ->
            check_lifts(Rest, CoreNames, AliasInst, InstMods, Types, Sigs);
        {Expected, Actual} ->
            {error, {invalid_lift_type,
                     #{core_func => maps:get(CFI, CoreNames, CFI),
                       expected => Expected, actual => Actual}}}
    end;
check_lifts([_Other | Rest], CoreNames, AliasInst, InstMods, Types, Sigs) ->
    check_lifts(Rest, CoreNames, AliasInst, InstMods, Types, Sigs).

%% The declared (expected) and actual core signatures of one lift, or `skip` when
%% any piece is missing (a non-alias core func, an unresolvable module, a component
%% type that is not a function type): the lift is then left unchecked.
lift_signatures(CFI, Ft, Async, CoreNames, AliasInst, InstMods, Types, Sigs) ->
    case {maps:get(CFI, CoreNames, undefined), maps:get(CFI, AliasInst, undefined),
          wasm_component_types:func_sig(Ft, Types)} of
        {Name, InstIdx, {ok, {Params, Result}}}
          when is_binary(Name), is_integer(InstIdx) ->
            ModIdx = maps:get(InstIdx, InstMods, undefined),
            case maps:get(ModIdx, Sigs, undefined) of
                #{Name := {ok, Actual}} ->
                    {derive_lift_sig(Params, Result, Async), Actual};
                _ ->
                    skip
            end;
        _ ->
            skip
    end.

%% Every function export's type of each core module a lift names, one decode a
%% module: a core lifted from many times is decoded once, not once a lift.
core_sigs(Graph, AliasInst, InstMods, CoreMods) ->
    Mods = list_to_tuple(CoreMods),
    ModIdxs = lists:usort(
                [maps:get(I, InstMods, undefined)
                 || {canon_lift, CFI, _, _, _, _, _} <- Graph,
                    I <- [maps:get(CFI, AliasInst, undefined)], is_integer(I)]),
    maps:from_list(
      [{M, Types} || M <- ModIdxs, {ok, Bytes} <- [module_bytes(M, Mods)],
                     {ok, Types} <- [wasm:func_types_of(Bytes)]]).

module_bytes(ModIdx, Mods)
  when is_integer(ModIdx), ModIdx >= 0, ModIdx < tuple_size(Mods) ->
    {ok, element(ModIdx + 1, Mods)};
module_bytes(_ModIdx, _Mods) ->
    error.

%% The core signature the Canonical ABI derives from a lift's component params and
%% result: params flatten, spilling to one i32 pointer past MAX_FLAT_PARAMS; a
%% result of more than one core value returns through an i32 pointer. An async
%% lift returns its callback status, or nothing without a callback: its result
%% goes through task.return.
derive_lift_sig(Params, Result, sync) ->
    ExpParams = case wasm_canon:params_spill(Params) of
                    true  -> [i32];
                    false -> lists:append([wasm_canon:flat_types(P) || P <- Params])
                end,
    ExpResults = case Result of
                     none -> [];
                     _    -> case wasm_canon:result_via_memory(Result) of
                                 true  -> [i32];
                                 false -> wasm_canon:flat_types(Result)
                             end
                 end,
    {ExpParams, ExpResults};
derive_lift_sig(Params, _Result, {async, Callback}) ->
    {ExpParams, _} = derive_lift_sig(Params, none, sync),
    {ExpParams, case Callback of none -> []; _ -> [i32] end}.

%% No interface function lifted from another core shares its core name with a
%% function the entry core exports.
no_collision(Off, CompFuncs, Graph, EntryBytes) ->
    {_, CoreNames} = index_spaces(Graph),
    Entry = core_exports(EntryBytes),
    not lists:any(fun(Idx) ->
                          case maps:get(Idx, CompFuncs, undefined) of
                              {lift, CFI} -> lists:member(maps:get(CFI, CoreNames, none),
                                                          Entry);
                              _ -> false
                          end
                  end, Off).

export_on_entry(Idx, CompFuncs, AliasInst, InstMods, EntryModIdx) ->
    case maps:get(Idx, CompFuncs, undefined) of
        {lift, CFI} ->
            case maps:get(CFI, AliasInst, undefined) of
                undefined -> true;  %% not an alias-backed lift; the entry core covers it
                InstIdx   -> maps:get(InstIdx, InstMods, EntryModIdx) =:= EntryModIdx
            end;
        _ ->
            true
    end.

%% The component-func index space and, for each core-func alias, the core instance
%% it aliases, in the same order `index_step`/`step` assign indices.
alias_spaces(Graph) ->
    {CompF, AliasInst, _PF, _CF} =
        lists:foldl(fun alias_step/2, {#{}, #{}, 0, 0}, Graph),
    {CompF, AliasInst}.

alias_step({comp_import_func, _}, {CF, AI, PF, C}) -> {CF#{PF => import}, AI, PF + 1, C};
alias_step({comp_func_alias, _, _}, {CF, AI, PF, C}) -> {CF#{PF => alias}, AI, PF + 1, C};
alias_step({canon_lift, CFI, _, _, _, _, _}, {CF, AI, PF, C}) -> {CF#{PF => {lift, CFI}}, AI, PF + 1, C};
alias_step({canon_lower, _, _, _, _}, {CF, AI, PF, C}) -> {CF, AI, PF, C + 1};
alias_step({canon_async, _, _}, {CF, AI, PF, C}) -> {CF, AI, PF, C + 1};
alias_step({canon_resource, _, _}, {CF, AI, PF, C}) -> {CF, AI, PF, C + 1};
alias_step({core_alias, func, InstIdx, _Name}, {CF, AI, PF, C}) -> {CF, AI#{C => InstIdx}, PF, C + 1};
alias_step({comp_export, _, ?SORT_FUNC, Idx}, {CF, AI, PF, C}) ->
    {exported(Idx, PF, CF), AI, PF + 1, C};
alias_step(_Other, Acc) -> Acc.

%% Core-instance index -> the module it instantiates, in `step`'s core-instance
%% order (both `instantiate` and `exports` instances take an index; a synthetic
%% `exports` instance names no single module and is omitted).
inst_modules(Graph) ->
    {_N, Map} = lists:foldl(fun inst_mod_step/2, {0, #{}}, Graph),
    Map.

inst_mod_step({core_instance, {instantiate, ModIdx, _Args}}, {N, Map}) ->
    {N + 1, Map#{N => ModIdx}};
inst_mod_step({core_instance, {exports, _Entries}}, {N, Map}) ->
    {N + 1, Map};
inst_mod_step(_Other, Acc) ->
    Acc.

-doc """
Each exported function's string encoding, when it is not the default UTF-8.

A component's `canon lift` carries a `string-encoding` option; `call/4` marshals that
export's strings with it. Returns `#{ExportName => utf16 | latin1_utf16}`, omitting UTF-8
exports (the default), so the common component adds nothing.
""".
-spec export_encodings(binary() | parsed()) -> #{binary() => string_encoding()}.
export_encodings(Sec) when is_binary(Sec) ->
    export_encodings(parsed(Sec));
export_encodings(Parsed) ->
    try
        case Parsed of
            {ok, Graph} ->
                Encs = comp_func_encodings(Graph),
                maps:from_list(
                  [{Name, Enc}
                   || {Name, Idx} <- maps:to_list(export_funcs(Graph)),
                      Enc <- [maps:get(Idx, Encs, utf8)],
                      Enc =/= utf8]);
            {error, _} ->
                #{}
        end
    catch
        _:_ -> #{}
    end.

%% The component-func index space mapped to each lift's string encoding, in the order
%% `step/2` assigns func indices (import-func, func-alias and lift each take one).
comp_func_encodings(Graph) ->
    {_PF, Encs} = lists:foldl(fun cfe_step/2, {0, #{}}, Graph),
    Encs.

cfe_step({comp_import_func, _}, {PF, E})        -> {PF + 1, E};
cfe_step({comp_func_alias, _, _}, {PF, E})      -> {PF + 1, E};
cfe_step({canon_lift, _CFI, Enc, _Async, _Rl, _P, _Ft}, {PF, E}) -> {PF + 1, E#{PF => Enc}};
cfe_step({comp_export, _, ?SORT_FUNC, Idx}, {PF, E}) -> {PF + 1, exported(Idx, PF, E)};
cfe_step(_Other, Acc)                           -> Acc.

-doc """
Each exported function's declared realloc and post-return, as core export names.

A `canon lift` names the allocator and cleanup the runtime must use; `call/4` allocates
through that realloc and runs that post-return rather than guessing `cabi_realloc`/
`cabi_post_<export>`. Returns `#{ExportName => #{realloc => Name | none, post_return =>
Name | none}}`, omitting exports whose lift declares neither.
""".
-spec export_bindings(binary() | parsed()) ->
          #{binary() => #{realloc => binary() | none, post_return => binary() | none}}.
export_bindings(Sec) when is_binary(Sec) ->
    export_bindings(parsed(Sec));
export_bindings(Parsed) ->
    try
        case Parsed of
            {ok, Graph} ->
                {_CompFuncs, CoreNames} = index_spaces(Graph),
                Lifts = lift_bindings(Graph),
                maps:from_list(
                  [{Name, binding_of(maps:get(Idx, Lifts), CoreNames)}
                   || {Name, Idx} <- maps:to_list(export_funcs(Graph)),
                      maps:is_key(Idx, Lifts),
                      binding_of(maps:get(Idx, Lifts), CoreNames) =/=
                          #{realloc => none, post_return => none}]);
            {error, _} ->
                #{}
        end
    catch
        _:_ -> #{}
    end.

%% The component-func index space mapped to each lift's {realloc, post-return} core-func
%% indices, in the same order `step/2` assigns func indices.
lift_bindings(Graph) ->
    {_PF, M} = lists:foldl(fun lb_step/2, {0, #{}}, Graph),
    M.

lb_step({comp_import_func, _}, {PF, M})   -> {PF + 1, M};
lb_step({comp_func_alias, _, _}, {PF, M}) -> {PF + 1, M};
lb_step({canon_lift, _CFI, _Enc, _Async, Rl, P, _Ft}, {PF, M}) -> {PF + 1, M#{PF => {Rl, P}}};
lb_step({comp_export, _, ?SORT_FUNC, Idx}, {PF, M}) -> {PF + 1, exported(Idx, PF, M)};
lb_step(_Other, Acc)                      -> Acc.

binding_of({RlIdx, PIdx}, CoreNames) ->
    #{realloc => name_of(RlIdx, CoreNames), post_return => name_of(PIdx, CoreNames)}.

name_of(none, _CoreNames) -> none;
name_of(Idx, CoreNames)   -> maps:get(Idx, CoreNames, none).

-doc """
What the host boundary needs to check resource handles, read from the graph.

- `sigs`: each lifted function's real signature, from the component's type
  space, keyed by its component export name and by the core function name it
  lifts (the name `call/4` reaches it by). A handle crosses the boundary by
  these, whatever descriptor a caller passed.
- `defined`: the resource types this component defines: those its type space
  defines, and those a `canon resource.new` or `resource.rep` names. Only their
  handles are this component's to check; an imported resource (a WASI stream)
  passes through as before.
- `intrinsics`: for each resource built-in the entry core imports,
  `{new | drop | rep, Rt}`, with `Rt` `undefined` for a type defined elsewhere.
- `dtors`: each destructor's export name (`<prefix>[dtor]<res>`) to its type,
  from the constructors and methods named after the same resource.

Tolerant: what it cannot read is left out, never raised.
""".
-spec resource_info(binary(), non_neg_integer()) ->
          #{sigs := #{binary() => wasm_component_types:sig()},
            defined := [non_neg_integer()],
            intrinsics := #{{binary(), binary()} => intrinsic()},
            dtors := #{binary() => non_neg_integer()}}.
resource_info(Sec, EntryModIdx) ->
    resource_info(Sec, EntryModIdx, wasm_component_types:type_space(Sec)).

-doc """
As `resource_info/2`, with the type space `Types` already built, and the
graph as `parsed/1` gives it in place of the bytes.
""".
-spec resource_info(binary() | parsed(), non_neg_integer(), map()) -> map().
resource_info(Sec, EntryModIdx, Types) when is_binary(Sec) ->
    resource_info(parsed(Sec), EntryModIdx, Types);
resource_info(Parsed, EntryModIdx, Types) ->
    Empty = #{sigs => #{}, defined => [], intrinsics => #{}, dtors => #{}},
    try Parsed of
        {ok, Graph} ->
            Defined = lists:usort(
                        [Rt || {canon_resource, K, Rt} <- Graph, K =/= drop] ++
                        [Rt || {Rt, {resource, _}} <- maps:to_list(Types)]),
            Sigs = lift_sigs(Graph, Types),
            #{sigs => Sigs, defined => Defined,
              intrinsics => intrinsic_types(Graph, EntryModIdx, Defined),
              dtors => dtor_types(Sigs, Defined)};
        {error, _} ->
            Empty
    catch
        _:_ -> Empty
    end.

-doc """
Each function the component lifts and exports, in the order the binary
exports it, for `wasm_component:describe/1`: `[{Name, FuncType}]`, `Name` as
`wasm_component:call/4` takes it and `FuncType` as
`wasm_component_types:func_type/2` gives it, with `async` taken from the
lift, which is what decides between `call/4` and `call_async/4`. A function
the component exports without lifting it, one it imports and exports again,
is left out. A lift whose type is not a function type throws a `malformed`
error with kind `unsupported_type`.
""".
-spec describe_exports(graph(), map()) ->
          [{binary(), wasm_component_types:func_type()}].
describe_exports(Graph, Types) ->
    Lifts = maps:from_list(lift_types(Graph)),
    [{Name, export_type(Name, Ft, Async, Types)}
     || {Name, Idx} <- last_of_each(export_func_list(Graph)),
        {Ft, Async} <- [maps:get(Idx, Lifts, none)]].

export_type(Name, Ft, Async, Types) ->
    case wasm_component_types:func_type(Ft, Types) of
        {ok, FT} ->
            FT#{async => Async};
        error ->
            wasm_error:malformed(unsupported_type,
                                 <<"an export whose type is not a function">>,
                                 #{export => Name})
    end.

%% A name exported twice keeps its later meaning, as `export_funcs/1' does.
last_of_each(Pairs) ->
    {_, Rev} = lists:foldl(fun({Name, _} = P, {Seen, Acc}) ->
                               case maps:is_key(Name, Seen) of
                                   true -> {Seen, Acc};
                                   false -> {Seen#{Name => true}, [P | Acc]}
                               end
                           end, {#{}, []}, lists:reverse(Pairs)),
    Rev.

%% Each lift's resolved signature under its export name and its core name.
lift_sigs(Graph, Types) ->
    {CompFuncs, CoreNames} = index_spaces(Graph),
    Fts = maps:from_list([{PF, Ft}
                          || {PF, {Ft, _Async}} <- lift_types(Graph)]),
    ByCore = [{CoreName, Sig}
              || {PF, {lift, CFI}} <- maps:to_list(CompFuncs),
                 CoreName <- [maps:get(CFI, CoreNames, undefined)],
                 is_binary(CoreName),
                 {ok, Sig} <- [wasm_component_types:func_sig(
                                 maps:get(PF, Fts), Types)]],
    ByExport = [{Name, Sig}
                || {Name, Idx} <- maps:to_list(export_funcs(Graph)),
                   maps:is_key(Idx, Fts),
                   {ok, Sig} <- [wasm_component_types:func_sig(
                                   maps:get(Idx, Fts), Types)]],
    maps:from_list(ByCore ++ ByExport).

%% Component-func index -> the function type its lift declares, and whether
%% the lift is async.
lift_types(Graph) ->
    {_PF, Acc} = lists:foldl(
                   fun({comp_import_func, _}, {PF, A})   -> {PF + 1, A};
                      ({comp_func_alias, _, _}, {PF, A}) -> {PF + 1, A};
                      ({canon_lift, _, _, Async, _, _, Ft}, {PF, A}) ->
                           {PF + 1, A#{PF => {Ft, Async =/= sync}}};
                      ({comp_export, _, ?SORT_FUNC, Idx}, {PF, A}) ->
                           {PF + 1, exported(Idx, PF, A)};
                      (_Other, Acc0) -> Acc0
                   end, {0, #{}}, Graph),
    maps:to_list(Acc).

%% The resource built-ins the entry core imports: the entry module's instantiate
%% args name a core instance per import namespace, whose exports name core
%% functions, some of which are `canon resource.*`.
intrinsic_types(Graph, EntryModIdx, Defined) ->
    {Canon, Insts} = core_spaces(Graph),
    case [Args || {core_instance, {instantiate, M, Args}} <- Graph,
                  M =:= EntryModIdx] of
        [Args | _] ->
            maps:from_list(
              [{{NS, Name}, {Kind, intrinsic_rt(Kind, Rt, Defined)}}
               || {NS, InstIdx} <- Args,
                  {exports, Entries} <- [maps:get(InstIdx, Insts, none)],
                  {Name, func, CFI} <- Entries,
                  {Kind, Rt} <- [maps:get(CFI, Canon, none)]]);
        [] ->
            #{}
    end.

%% `new` and `rep` always name a type defined here; a `drop` may name an
%% imported one, whose handles this component's table does not type.
intrinsic_rt(drop, Rt, Defined) ->
    case lists:member(Rt, Defined) of
        true  -> Rt;
        false -> undefined
    end;
intrinsic_rt(_Kind, Rt, _Defined) ->
    Rt.

%% The core-func index space's resource built-ins, and the core-instance space.
core_spaces(Graph) ->
    {_CF, Canon, _CI, Insts} =
        lists:foldl(fun core_space_step/2, {0, #{}, 0, #{}}, Graph),
    {Canon, Insts}.

core_space_step({canon_resource, Kind, Rt}, {CF, Canon, CI, Insts}) ->
    {CF + 1, Canon#{CF => {Kind, Rt}}, CI, Insts};
core_space_step({canon_lower, _, _, _, _}, {CF, Canon, CI, Insts}) ->
    {CF + 1, Canon, CI, Insts};
core_space_step({canon_async, _, _}, {CF, Canon, CI, Insts}) ->
    {CF + 1, Canon, CI, Insts};
core_space_step({core_alias, func, _, _}, {CF, Canon, CI, Insts}) ->
    {CF + 1, Canon, CI, Insts};
core_space_step({core_instance, Inst}, {CF, Canon, CI, Insts}) ->
    {CF, Canon, CI + 1, Insts#{CI => Inst}};
core_space_step(_Other, Acc) ->
    Acc.

%% `<prefix>[dtor]<res>` for every resource a constructor or method names,
%% mapped to the defined type its handle has in that function's signature.
dtor_types(Sigs, Defined) ->
    maps:from_list(
      [{<<Prefix/binary, "[dtor]", Res/binary>>, Rt}
       || {Name, Sig} <- maps:to_list(Sigs),
          {Prefix, Res, Rt} <- [named_resource(Name, Sig)],
          lists:member(Rt, Defined)]).

named_resource(Name, {Params, Result}) ->
    case binary:split(Name, [<<"[constructor]">>, <<"[method]">>]) of
        [Prefix, Rest] ->
            case {Rest, Params, Result} of
                {_, _, {own, Rt}} when binary_part(Name, byte_size(Prefix), 13)
                                       =:= <<"[constructor]">> ->
                    {Prefix, Rest, Rt};
                {_, [{borrow, Rt} | _], _} ->
                    [Res | _] = binary:split(Rest, <<".">>),
                    {Prefix, Res, Rt};
                _ ->
                    none
            end;
        _ ->
            none
    end.

%% Fold the graph into the component-func index space (index -> what implements it)
%% and the core-func index space (index -> the core export name it aliases), in the
%% same order `step/2` assigns them.
index_spaces(Graph) ->
    {CompF, CoreN, _PF, _CF} =
        lists:foldl(fun index_step/2, {#{}, #{}, 0, 0}, Graph),
    {CompF, CoreN}.

index_step({comp_import_func, _}, {CompF, CoreN, PF, CF}) ->
    {CompF#{PF => import}, CoreN, PF + 1, CF};
index_step({comp_func_alias, _, _}, {CompF, CoreN, PF, CF}) ->
    {CompF#{PF => alias}, CoreN, PF + 1, CF};
index_step({canon_lift, CFI, _Enc, _Async, _Rl, _P, _Ft}, {CompF, CoreN, PF, CF}) ->
    {CompF#{PF => {lift, CFI}}, CoreN, PF + 1, CF};
index_step({canon_lower, _, _, _, _}, {CompF, CoreN, PF, CF}) ->
    {CompF, CoreN, PF, CF + 1};
index_step({canon_async, _, _}, {CompF, CoreN, PF, CF}) ->
    {CompF, CoreN, PF, CF + 1};
index_step({canon_resource, _, _}, {CompF, CoreN, PF, CF}) ->
    {CompF, CoreN, PF, CF + 1};
index_step({core_alias, func, _InstIdx, Name}, {CompF, CoreN, PF, CF}) ->
    {CompF, CoreN#{CF => Name}, PF, CF + 1};
index_step({comp_export, _, ?SORT_FUNC, Idx}, {CompF, CoreN, PF, CF}) ->
    {exported(Idx, PF, CompF), CoreN, PF + 1, CF};
index_step(_Other, Acc) ->
    Acc.

%% Read a vec(count, entries), applying Parse to each and Wrap to the result.
%% Parse returns `{Entry, Rest}` or `skip` (an entry that defines no item, e.g. a
%% type alias); Wrap turns an Entry into an item.
vec(Bin, Parse, Wrap) ->
    {Count, Rest} = wasm_leb128:u32(Bin),
    vec(Count, Rest, Parse, Wrap, []).

vec(0, _Rest, _Parse, _Wrap, Acc) ->
    {ok, lists:reverse(Acc)};
vec(N, Bin, Parse, Wrap, Acc) ->
    case Parse(Bin) of
        {skip, Rest}          -> vec(N - 1, Rest, Parse, Wrap, Acc);
        {Entry, Rest}         -> vec(N - 1, Rest, Parse, Wrap, [Wrap(Entry) | Acc])
    end.

%%% ------------------------------------------------------------------ the linker ---

-doc """
Instantiate a component by interpreting its whole core-instance graph.

`Graph` is the parsed items; `EntryModIdx` the largest core's index (the entry
for a program whose exports the caller calls directly, e.g. a reactor);
`HostResolve` maps a core's `[{Mod, Field}]` imports to the host functions that
satisfy them (version-normalised); `Opts` the loader and limits.

Every core instance is built in graph order: a core's imports come from the cores
named in its `with` args (an `extern()` carried across a shared store) or, for a
namespace of lowered host functions, from `HostResolve`. The entry is the core
that exports `wasi:cli/run...#run` (a command) or, failing that, the largest core
(a reactor). Returns `{ok, #{core, cores}}` -- `core` is the entry instance,
`cores` every built instance for teardown -- or a named `{error, _}`.
""".
-spec link(graph(), non_neg_integer(),
           fun(([{binary(), binary()}]) -> map()), map()) ->
          {ok, #{core := wasm:instance(), cores := [wasm:instance()],
                 export_targets := #{binary() => {wasm:instance(), binary()}},
                 async_targets := #{binary() => async_target()},
                 externals := [[{{binary(), binary()}, {binary(), binary()}}]]}}
          | {error, term()}.
link(Graph, EntryModIdx, HostResolve, Opts) ->
    S0 = #{mods => list_to_tuple([B || {core_module, B} <- Graph]),
           resolve => HostResolve, opts => Opts, anchor => undefined,
           core_insts => #{}, n_ci => 0, core_funcs => #{}, n_cf => 0,
           core_mems => #{}, n_cm => 0, core_tables => #{}, n_ct => 0,
           core_globals => #{}, n_cg => 0, comp_insts => #{}, n_pi => 0,
           comp_funcs => #{}, n_pf => 0, built => [], entry_mod => EntryModIdx,
           entry_by_mod => undefined, run_inst => undefined,
           core_func_target => #{}, lift_async => #{},
           %% Where each lowered host function came from, by the value the
           %% core index space holds: `[{Value, {Interface, Func}}]' of the
           %% component import. A value absent from it is internal to the
           %% component. A list, not a map: the value is a closure over the
           %% host function and the guest instance, and a map of more than
           %% 32 keys hashes its keys, which walks all of that on every insert
           %% and lookup, in a BIF that does not yield. For an interpreter's
           %% guest that took minutes. `lists:keyfind/3' finds a closure by
           %% identity first, and two different ones differ early.
           lowered => [],
           %% Per built core, newest first: its function imports that come
           %% from outside the component, `[{CoreKey, {Interface, Func}}]'.
           externals => [],
           %% The resource types this component DEFINES (a `resource.new` names
           %% only a defined type). Liveness is enforced on drop/rep of these; an
           %% imported or host resource (a WASI stream) is not a defined type and
           %% its drop passes straight through, as before.
           defined_rts => [Rt || {canon_resource, new, Rt} <- Graph]},
    case fold(Graph, S0) of
        {ok, S} ->
            Built = lists:reverse(maps:get(built, S)),
            case entry(S) of
                {ok, Core}     -> {ok, #{core => Core, cores => Built,
                                         externals => lists:reverse(maps:get(externals, S)),
                                         export_targets => export_targets(Graph, S),
                                         async_targets => async_targets(Graph, S)}};
                {error, _} = E -> destroy_built(S), E
            end;
        {error, Reason, S} ->
            destroy_built(S),
            {error, Reason}
    end.

%% The element type of the `stream<T>' or `future<T>' a built-in names. A type
%% the table cannot resolve keeps the byte stream the runtime always assumed.
%% `task.return' names its result by type index when it is a compound type;
%% resolve it, except a stream or future, which crosses as its handle.
async_elem(#{result := {type, Ty}} = Meta, S) ->
    Types = maps:get(types, maps:get(opts, S), #{}),
    case wasm_component_types:value_desc(Ty, Types) of
        {ok, {stream, _}} -> Meta;
        {ok, {future, _}} -> Meta;
        {ok, Desc} -> Meta#{result => Desc};
        error -> Meta
    end;
async_elem(#{type := Ty} = Meta, S) ->
    Types = maps:get(types, maps:get(opts, S), #{}),
    case wasm_component_types:value_desc(Ty, Types) of
        {ok, {stream, Elem}} -> Meta#{elem => Elem};
        {ok, {future, Elem}} -> Meta#{elem => Elem};
        _                    -> Meta
    end;
%% `thread.new-indirect' names a core table: the built-in reads that table.
async_elem(#{table := Idx} = Meta, S) ->
    Meta#{table := maps:get(Idx, maps:get(core_tables, S))};
async_elem(Meta, _S) ->
    Meta.

%% Record which real core instance a core-func alias resolved to, keyed by the
%% core-func index it takes. A synthetic or as-yet-unbuilt source records nothing;
%% the export then falls back to name resolution, as before.
record_func_target(S, CFI, InstIdx, Name) ->
    case maps:get(InstIdx, maps:get(core_insts, S), undefined) of
        {real, Inst} ->
            T = maps:get(core_func_target, S),
            S#{core_func_target => T#{CFI => {Inst, Name}}};
        _ ->
            S
    end.

%% Resolve each exported function to the `{Inst, CoreName}` its declared lift names,
%% authoritative over export-name matching (two cores can export the same name). An
%% export whose lift the linker could not pin to a real instance is omitted, so the
%% caller keeps its name-based fallback for it.
export_targets(Graph, S) ->
    CompFuncs = maps:get(comp_funcs, S),
    Targets = maps:get(core_func_target, S),
    maps:from_list(
      [{Name, Target}
       || {Name, Idx} <- maps:to_list(export_funcs(Graph)),
          {lift, CFI} <- [maps:get(Idx, CompFuncs, undefined)],
          Target <- [maps:get(CFI, Targets, undefined)],
          Target =/= undefined]).

%% Each async export, a function or an exported interface's (`<iface>#<fn>'),
%% resolved to the core function its lift declares and to the callback that
%% lift names, or `none' for a stackful lift. An export either one could not
%% be pinned to a real instance for is omitted: the caller finds it by name.
async_targets(Graph, S) ->
    CompFuncs = maps:get(comp_funcs, S),
    LiftAsync = maps:get(lift_async, S),
    Targets = maps:get(core_func_target, S),
    maps:from_list(
      [{Name, #{lift => Lift, callback => Cb}}
       || {Name, Idx} <- maps:to_list(export_funcs(Graph)),
          {lift, CFI} <- [maps:get(Idx, CompFuncs, undefined)],
          {async, CbIdx} <- [maps:get(Idx, LiftAsync, undefined)],
          Lift <- [maps:get(CFI, Targets, undefined)],
          Cb <- [case CbIdx of
                     none -> none;
                     _ -> maps:get(CbIdx, Targets, undefined)
                 end],
          Lift =/= undefined, Cb =/= undefined]).

%% The component function each export is: a function export under its name,
%% and each function of an exported inline instance as `<iface>#<fn>'.
%% Component instances are numbered in section order, as the index space has
%% them.
%% An exported instance is an inline one, or, as wit-component writes it, a
%% nested component instantiated with the lifted functions as arguments, which
%% it exports again under the interface's names.
export_funcs(Graph) ->
    maps:from_list(export_func_list(Graph)).

%% The same, as `[{Name, CompFuncIdx}]' in the order the binary exports them:
%% `describe/2' lists exports in that order. A name exported twice is in the
%% list twice, and the map keeps the later one.
export_func_list(Graph) ->
    {_, _, _, Rev} = lists:foldl(fun export_funcs_step/2, {[], 0, #{}, []},
                                 Graph),
    lists:reverse(Rev).

export_funcs_step({component_def, Bytes}, {Comps, N, Insts, Funcs}) ->
    {Comps ++ [Bytes], N, Insts, Funcs};
export_funcs_step({comp_inst_exports, Exports}, {Comps, N, Insts, Funcs}) ->
    {Comps, N + 1, Insts#{N => [{F, Idx} || {F, 1, Idx} <- Exports]}, Funcs};
export_funcs_step({comp_instantiate, CompIdx, Args}, {Comps, N, Insts, Funcs}) ->
    Passed = case CompIdx < length(Comps) of
                 true -> passed_funcs(lists:nth(CompIdx + 1, Comps), Args);
                 false -> []
             end,
    {Comps, N + 1, Insts#{N => Passed}, Funcs};
export_funcs_step({comp_import_instance, _}, {Comps, N, Insts, Funcs}) ->
    {Comps, N + 1, Insts, Funcs};
export_funcs_step({comp_instance_alias, _, _}, {Comps, N, Insts, Funcs}) ->
    {Comps, N + 1, Insts, Funcs};
export_funcs_step({comp_export, Name, 1, Idx}, {Comps, N, Insts, Funcs}) ->
    {Comps, N, Insts, [{Name, Idx} | Funcs]};
%% An export introduces a new index in its sort's space.
export_funcs_step({comp_export, Name, 5, Idx}, {Comps, N, Insts, Funcs}) ->
    Fs = [{<<Name/binary, "#", F/binary>>, FIdx}
          || {F, FIdx} <- maps:get(Idx, Insts, [])],
    {Comps, N + 1, Insts, lists:reverse(Fs, Funcs)};
export_funcs_step(_Other, Acc) ->
    Acc.

%% The functions a nested component exports that are functions it was given:
%% `[{ExportName, OuterFuncIdx}]'. Anything it cannot read gives nothing.
passed_funcs(<<_:8/binary, Sec/binary>>, Args) ->
    [{F, OuterIdx}
     || {F, ImpName} <- wasm_component_types:forwarded_funcs(Sec),
        {ArgName, 1, OuterIdx} <- Args, ArgName =:= ImpName];
passed_funcs(_, _Args) ->
    [].

%% A partial link that failed still built some cores; free them so a mid-graph
%% error leaks nothing.
destroy_built(S) ->
    lists:foreach(fun wasm:destroy/1, maps:get(built, S)).

%% The entry instance: the core that exports the run function, else the largest.
entry(#{run_inst := Idx, core_insts := CI}) when Idx =/= undefined ->
    {real, Inst} = maps:get(Idx, CI),
    {ok, Inst};
entry(#{entry_by_mod := Inst}) when Inst =/= undefined ->
    {ok, Inst};
entry(_S) ->
    {error, no_entry_core}.

fold([], S) ->
    {ok, S};
fold([Item | Rest], S) ->
    %% A malformed graph can make `step` raise (a bad index, a strict match); carry
    %% the state out so `link/4` frees the cores already built rather than leaking
    %% them on the exception path.
    try step(Item, S) of
        {ok, S1}        -> fold(Rest, S1);
        {error, Reason} -> {error, Reason, S}
    catch
        Class:Reason -> {error, {link_crashed, {Class, Reason}}, S}
    end.

step({core_module, _}, S) ->
    {ok, S};
%% Composition items (a nested component definition, its instantiation, a synthetic
%% instance) are handled by `wasm_component:instantiate_composed`, not the core linker.
%% A core-linked component that reaches `link/4` carries them only incidentally and they
%% wire nothing here; skipping them without indexing keeps this exactly as it was when
%% these sections were dropped before parsing recognised them (the component-instance
%% index space the aliases here reference is the imported instances, declared first).
step({component_def, _}, S) ->
    {ok, S};
step({comp_instantiate, _CompIdx, _Args}, S) ->
    {ok, S};
step({comp_inst_exports, _Exports}, S) ->
    {ok, S};
step({comp_instance_alias, _InstIdx, _Name}, S) ->
    {ok, S};
step({comp_export, _Name, ?SORT_FUNC, Idx}, S) ->
    %% Exporting a function gives it a new index as well, which later items may
    %% name: the same function again.
    Funcs = maps:get(comp_funcs, S),
    {ok, bump(S, n_pf, comp_funcs, maps:get(Idx, Funcs, {export, Idx}))};
step({comp_export, _Name, _Sort, _Idx}, S) ->
    %% Export entries name what the component offers; they do not wire anything, so
    %% linking skips them (`export_map/1` reads them instead).
    {ok, S};
step({comp_import_instance, Name}, S) ->
    {ok, bump(S, n_pi, comp_insts, Name)};
step({comp_import_func, Name}, S) ->
    {ok, bump(S, n_pf, comp_funcs, {import_func, Name})};
step({comp_func_alias, InstIdx, Field}, S) ->
    Iface = maps:get(InstIdx, maps:get(comp_insts, S)),
    {ok, bump(S, n_pf, comp_funcs, {host, Iface, Field})};
step({canon_lift, CoreFuncIdx, Enc, Async, _Rl, _P, _Ft}, S) ->
    case supported_encoding(Enc) of
        ok ->
            %% Its async form, `{async, Callback}', says which core function
            %% resumes the task: the runtime calls that one, whatever its name.
            LA = maps:put(maps:get(n_pf, S), Async, maps:get(lift_async, S)),
            {ok, bump(S#{lift_async => LA}, n_pf, comp_funcs, {lift, CoreFuncIdx})};
        {error, _} = E -> E
    end;
step({canon_lower, CompFuncIdx, ReallocIdx, Enc, Async}, S) ->
    CompFunc = maps:get(CompFuncIdx, maps:get(comp_funcs, S)),
    Origin = origin(CompFunc),
    case supported_encoding(Enc) of
        {error, _} = E ->
            E;
        ok ->
            case host_fun(CompFunc, S) of
                %% A synchronous lower of an async import: the call blocks
                %% until the host function has resolved.
                {ok, {async_import, Sig, Fun, {producer, PFun}}} when Async =:= sync ->
                    Realloc = realloc_callable(ReallocIdx, S),
                    Sync = wasm_async:sync_lower(Sig, Fun, PFun),
                    {ok, external_side(S, lowered(Sync, Realloc, Enc, S), Origin)};
                {ok, {async_import, Sig, Fun}} when Async =:= sync ->
                    Realloc = realloc_callable(ReallocIdx, S),
                    Sync = wasm_async:sync_lower(Sig, Fun, none),
                    {ok, external_side(S, lowered(Sync, Realloc, Enc, S), Origin)};
                {ok, {async_import, Sig, Fun, {producer, PFun}}} ->
                    %% A suspending async import: completes later via a subtask event.
                    {ok, external_side(S, wasm_async:async_lower(Sig, Fun, PFun), Origin)};
                {ok, {async_import, Sig, Fun}} ->
                    %% An async import: the guest calls it expecting a subtask status.
                    {ok, external_side(S, wasm_async:async_lower(Sig, Fun), Origin)};
                {ok, Fun} when Async =:= sync ->
                    Realloc = realloc_callable(ReallocIdx, S),
                    {ok, external_side(S, lowered(Fun, Realloc, Enc, S), Origin)};
                {ok, _Fun} ->
                    {error, {async_import_not_registered, CompFuncIdx}};
                {error, _} = E ->
                    E
            end
    end;
step({canon_async, Which, Meta}, S) ->
    %% Each async built-in is a core function the guest imports; bind it to the
    %% `wasm_async` runtime (a task is a BEAM process, a wait a selective receive).
    %% A stream or future built-in names its type: its element type is what the
    %% built-in copies.
    Fun = wasm_async:builtin(Which, async_elem(Meta, S)),
    %% One that lowers a string (`error-context.debug-message') allocates through
    %% its own realloc option, in its own encoding.
    Bound = case Meta of
                #{realloc := Rl, enc := Enc} when Rl =/= none ->
                    Realloc = realloc_callable(Rl, S),
                    fun(Ctx, Flats) ->
                        wasm_canon:with_realloc(
                          Realloc,
                          fun() ->
                              wasm_canon:with_string_encoding(
                                Enc, fun() -> Fun(Ctx, Flats) end)
                          end)
                    end;
                _ ->
                    Fun
            end,
    case Which of
        context_get -> {ok, thread_side(S, Bound)};
        context_set -> {ok, thread_side(S, Bound)};
        _ -> {ok, host_side(S, Bound)}
    end;
step({canon_resource, drop, Rt}, S) ->
    %% For a resource this component DEFINES, `canon resource.drop` removes the
    %% handle from the instance's table (a double drop, or a handle never minted
    %% or not the guest's, traps) and runs the type's destructor with the
    %% representation. A handle of a type defined elsewhere (a WASI stream or
    %% file) is not in this table: its drop runs the drop function the caller
    %% supplied, which closes the host resource at once instead of leaking it
    %% until destroy.
    Drop = maps:get(drop_fun, maps:get(opts, S), fun(_H) -> ok end),
    Defined = lists:member(Rt, maps:get(defined_rts, S, [])),
    %% The resource type's destructor (a core function already built, since it is
    %% aliased before the drop in graph order), run when an owned handle is dropped.
    Dtor = resource_dtor(Rt, S),
    Fun = fun(_Ctx, [H]) -> resource_drop(Defined, Rt, Dtor, H, Drop) end,
    {ok, host_side(S, Fun)};
step({canon_resource, new, Rt}, S) ->
    %% A defined resource: mint a handle for the representation in the current
    %% instance's table; the guest gets the handle, never its own
    %% representation.
    Fun = fun(_Ctx, [Rep]) -> {ok, [wasm_resources:new(Rt, Rep)]} end,
    {ok, host_side(S, Fun)};
step({canon_resource, rep, Rt}, S) ->
    %% `canon resource.rep Rt` is always on a type this component defines, so the
    %% handle must be live, the guest's and of that type: a dropped or bogus
    %% handle, or one of a different resource type, traps.
    Fun = fun(_Ctx, [H]) -> {ok, [wasm_resources:rep(Rt, H)]} end,
    {ok, host_side(S, Fun)};
step({core_alias, func, InstIdx, Name}, S) ->
    case export_val(S, InstIdx, Name) of
        {ok, Val} ->
            %% Remember which real instance this core-func index resolved to, keyed
            %% by the core-func index `bump` is about to assign, so an exported lift
            %% of it dispatches to that exact instance.
            S1 = record_func_target(S, maps:get(n_cf, S), InstIdx, Name),
            {ok, note_run(Name, InstIdx, bump(S1, n_cf, core_funcs, Val))};
        {error, _} = E ->
            E
    end;
step({core_alias, memory, InstIdx, Name}, S) ->
    alias_into(S, n_cm, core_mems, InstIdx, Name);
step({core_alias, table, InstIdx, Name}, S) ->
    alias_into(S, n_ct, core_tables, InstIdx, Name);
step({core_alias, global, InstIdx, Name}, S) ->
    alias_into(S, n_cg, core_globals, InstIdx, Name);
step({core_instance, {exports, Entries}}, S) ->
    case synthetic(Entries, S) of
        {ok, Map}      -> {ok, add_inst(S, {synthetic, Map})};
        {error, _} = E -> E
    end;
step({core_instance, {instantiate, ModIdx, Args}}, S) ->
    instantiate_core(ModIdx, Args, S).

alias_into(S, Counter, Space, InstIdx, Name) ->
    case export_val(S, InstIdx, Name) of
        {ok, Val}      -> {ok, bump(S, Counter, Space, Val)};
        {error, _} = E -> E
    end.

%% Append Val at the next index of Space, advancing its counter.
%% A function export is a new index for the function it exports: in every
%% index-keyed map, the new index gets what the exported one has.
exported(Idx, New, Map) ->
    case maps:find(Idx, Map) of
        {ok, V} -> Map#{New => V};
        error -> Map
    end.

bump(S, Counter, Space, Val) ->
    N = maps:get(Counter, S),
    S#{Counter => N + 1, Space => maps:put(N, Val, maps:get(Space, S))}.

%% Record the entry when an alias pulls the run export out of a core instance.
note_run(Name, InstIdx, S) ->
    case is_run(Name) of
        true  -> S#{run_inst => InstIdx};
        false -> S
    end.

is_run(Name) ->
    binary:match(Name, <<"wasi:cli/run">>) =/= nomatch
        andalso binary:longest_common_suffix([Name, <<"#run">>]) =:= 4.

%% A component func resolved to a host function: a `{host, Iface, Field}` alias is
%% our WASI implementation for that interface and method (version-normalised by
%% `HostResolve`); unresolved otherwise.
host_fun({host, Iface, Field}, S) ->
    Resolve = maps:get(resolve, S),
    case maps:get({Iface, Field}, Resolve([{Iface, Field}]), undefined) of
        undefined -> missing({Iface, Field}, S);
        Fun       -> {ok, Fun}
    end;
%% A bare function import is keyed by its name twice, as
%% `wasm_component_types:import_interfaces/1' gives its signature.
host_fun({import_func, Name}, S) ->
    host_fun({host, Name, Name}, S);
host_fun({lift, _CoreFuncIdx}, _S) ->
    {error, {unsupported, lower_of_lift}}.

%% A lowered host function runs with the guest instance as its context (for its
%% shared memory: the adapter's lowering memory is the guest's, and both cores
%% share it) and, for a result that allocates, with the realloc the lower's
%% options name (the adapter's own, reached indirectly through the shim table, not
%% by name on any single instance). Before any core is built (a single-core
%% component) there is no guest to bind, so the function keeps its own context.
lowered(Fun, Realloc, Enc, S) ->
    Bound = bind_realloc(Fun, Realloc, S),
    %% Strings this import lifts and lowers use the lower's string encoding; utf8 installs
    %% no context, so the common case is exactly the realloc-bound function above.
    case Enc of
        utf8 -> Bound;
        _    -> fun(Ctx, Flats) ->
                    wasm_canon:with_string_encoding(
                      Enc, fun() -> Bound(Ctx, Flats) end)
                end
    end.

bind_realloc(Fun, _Realloc, #{entry_by_mod := undefined}) ->
    Fun;
bind_realloc(Fun, Realloc, #{entry_by_mod := Guest}) ->
    %% The guest by its id, as a `funcref' names it, and not the record: this
    %% closure is in every core's function table that imports it, and a
    %% thread process copies those tables when it starts. A copy keeps no
    %% sharing, so each closure holding the record copied all of it again:
    %% beam.wasm's threads started at 137 million words.
    Id = wasm_instance:id(Guest),
    fun(Ctx, Flats) ->
        case wasm_instance:lookup(Id) of
            {ok, G} ->
                wasm_canon:with_realloc(
                  Realloc, fun() -> Fun(Ctx#{instance => G}, Flats) end);
            error ->
                wasm_error:trap(foreign_reference, #{instance => Id})
        end
    end.

%% The realloc function a lower names, as a callable, or `undefined` when the
%% lower has no realloc (its result does not allocate).
realloc_callable(none, _S) ->
    undefined;
realloc_callable(Idx, S) ->
    case maps:get(Idx, maps:get(core_funcs, S), undefined) of
        {wasm_func, Fun, _Type}    -> guest_side(fresh_context(Fun));
        Fun when is_function(Fun)  -> guest_side(fresh_context(Fun));
        _                          -> undefined
    end.

%% A core function the host provides, which a fiber has the owner run
%% (`wasm_async:owner_side/1').
host_side(S, Fun) ->
    bump(S, n_cf, core_funcs, wasm_async:owner_side(Fun)).

%% A built-in that acts on the calling thread alone
%% (`wasm_async:thread_side/1').
thread_side(S, Fun) ->
    bump(S, n_cf, core_funcs, wasm_async:thread_side(Fun)).

%% A lowered component import, recorded as coming from outside the component.
external_side(S, Fun, Origin) ->
    N = maps:get(n_cf, S),
    S1 = host_side(S, Fun),
    Val = maps:get(N, maps:get(core_funcs, S1)),
    S1#{lowered => [{Val, Origin} | maps:get(lowered, S1)]}.

%% The component import a lowered function stands for: an interface's
%% function, or a bare function import, keyed as the host map keys it.
origin({host, Iface, Field}) -> {Iface, Field};
origin({import_func, Name}) -> {Name, Name};
origin(_) -> internal.

%% A `realloc' runs with context slots of its own
%% (`wasm_async:fresh_context/1').
fresh_context(Fun) ->
    fun(Ctx, Args) -> wasm_async:fresh_context(fun() -> Fun(Ctx, Args) end) end.

%% A call back into the guest from the host, which runs where the guest's
%% call is: in the fiber the owner is serving, if any.
guest_side(Fun) ->
    fun(Ctx, Args) -> wasm_async:reenter(fun() -> Fun(Ctx, Args) end) end.

%% An import the host set does not cover is a link-time error naming the interface
%% and function, so an unresolved import is a clean value at link time rather than a
%% trap when the guest first calls it. The whole WASI 0.2 surface is implemented, so
%% a real program links without any placeholder imports.
missing(Key, _S) ->
    {error, {unresolved_import, Key}}.

%% `canon resource.drop`. A defined resource's handle leaves the current
%% instance's table (a trap if it is not the guest's to drop) and its destructor
%% runs with the representation. A handle that stands for another component's
%% resource is released there instead. A type defined elsewhere passes straight
%% to the host drop, as before.
resource_drop(true, Rt, Dtor, H, _Drop) ->
    case wasm_resources:drop(Rt, H) of
        remote -> {ok, []};
        Rep    -> apply_resource_dtor(Dtor, Rep), {ok, []}
    end;
resource_drop(false, _Rt, _Dtor, H, Drop) ->
    host_drop_result(Drop, H).

host_drop_result(Drop, H) ->
    case Drop(H) of
        {trap, _} = Trap -> Trap;
        _                -> {ok, []}
    end.

%% The destructor core function for resource type `Rt`, or `none`. It is resolved
%% from the core-func space built so far; the alias that defines it precedes the
%% `canon resource.drop` in graph order, so it is present by the time this runs.
resource_dtor(Rt, S) ->
    Dtors = maps:get(resource_dtors, maps:get(opts, S), #{}),
    case maps:get(Rt, Dtors, none) of
        none    -> none;
        DtorIdx -> maps:get(DtorIdx, maps:get(core_funcs, S), none)
    end.

%% Run a resource's destructor with its representation. The destructor is a core
%% function (an extern `{wasm_func, Fun, _}` or a bare host fun); its result is
%% ignored, and a trap in it unwinds the drop.
apply_resource_dtor(none, _Rep) ->
    ok;
apply_resource_dtor({wasm_func, Fun, _Type}, Rep) ->
    _ = (guest_side(Fun))(#{}, [Rep]), ok;
apply_resource_dtor(Fun, Rep) when is_function(Fun, 2) ->
    _ = Fun(#{}, [Rep]), ok;
apply_resource_dtor(_Other, _Rep) ->
    ok.

%% The value of core instance `InstIdx`'s export `Name`: an `extern()` from a real
%% instance, or the stored value of a synthetic one.
export_val(S, InstIdx, Name) ->
    case maps:get(InstIdx, maps:get(core_insts, S), undefined) of
        {real, Inst} ->
            %% A sibling core of this component: it may be snapshotable.
            wasm:extern_sibling(Inst, Name);
        {synthetic, Map} ->
            case maps:find(Name, Map) of
                {ok, Val} -> {ok, Val};
                error     -> {error, {unknown_export, InstIdx, Name}}
            end;
        undefined ->
            {error, {unknown_core_instance, InstIdx}}
    end.

%% A synthetic instance groups already-built index-space items under names.
synthetic(Entries, S) ->
    synthetic(Entries, S, #{}).

synthetic([], _S, Map) ->
    {ok, Map};
synthetic([{Name, Sort, Idx} | Rest], S, Map) ->
    Space = space_of(Sort),
    case maps:get(Idx, maps:get(Space, S), undefined) of
        undefined -> {error, {unknown_index, Sort, Idx}};
        Val       -> synthetic(Rest, S, Map#{Name => Val})
    end.

space_of(func)   -> core_funcs;
space_of(memory) -> core_mems;
space_of(table)  -> core_tables;
space_of(global) -> core_globals.

%% Build a core instance's imports from its `with` args and instantiate it,
%% sharing one store across the component's cores.
instantiate_core(ModIdx, Args, S) ->
    Bytes = element(ModIdx + 1, maps:get(mods, S)),
    case imports_for(core_imports(Bytes), maps:from_list(Args), S) of
        {ok, ImportMap} ->
            Opts = maps:get(opts, S),
            Loader = maps:get(loader, Opts, load),
            Limits = link_to(maps:get(anchor, S), maps:without([loader], Opts)),
            Externals = externals(ImportMap, maps:from_list(Args), S),
            %% `core_builder' builds the core otherwise, as a restore does:
            %% given which core this is, in build order.
            Build = maps:get(core_builder, Opts, fun(_N, M, I, L) -> wasm:instantiate(M, I, L) end),
            Ordinal = length(maps:get(built, S)),
            case load_core(Loader, Bytes) of
                {ok, Mod} ->
                    case Build(Ordinal, Mod, ImportMap, maps:without([core_builder], Limits)) of
                        {ok, Inst} ->
                            S1 = record_inst(S, ModIdx, Inst),
                            {ok, S1#{externals => [Externals | maps:get(externals, S1)]}};
                        {error, _} = E -> E
                    end;
                {error, _} = E ->
                    E
            end;
        {error, _} = E ->
            E
    end.

%% A core's function imports that come from outside the component: one the host
%% set answers directly, or one a `with' argument names whose value is a
%% lowered component import.
externals(ImportMap, ArgsMap, S) ->
    Lowered = maps:get(lowered, S),
    lists:sort(
      [{Key, Origin}
       || {{NS, _} = Key, Val} <- maps:to_list(ImportMap),
          Origin <- [case maps:is_key(NS, ArgsMap) of
                         false -> Key;
                         true -> lowered_origin(Val, Lowered)
                     end],
          Origin =/= internal]).

lowered_origin(Val, Lowered) ->
    case lists:keyfind(Val, 1, Lowered) of
        {_, Origin} -> Origin;
        false -> internal
    end.

%% One import at a time: from the source core instance the args name for its
%% namespace, or, for a namespace with no arg, straight from the host set.
imports_for(CoreImports, ArgsMap, S) ->
    imports_for(CoreImports, ArgsMap, S, #{}).

imports_for([], _ArgsMap, _S, Acc) ->
    {ok, Acc};
imports_for([{NS, Name} = Key | Rest], ArgsMap, S, Acc) ->
    Result = case maps:get(NS, ArgsMap, undefined) of
                 undefined -> host_import(Key, S);
                 SrcIdx    -> export_val(S, SrcIdx, Name)
             end,
    case Result of
        {ok, Val}      -> imports_for(Rest, ArgsMap, S, Acc#{Key => Val});
        {error, _} = E -> E
    end.

host_import(Key, S) ->
    Resolve = maps:get(resolve, S),
    case maps:get(Key, Resolve([Key]), undefined) of
        undefined -> missing(Key, S);
        Val       -> {ok, Val}
    end.

%% Add a real instance to the index space; the first starts the shared store, and
%% the instance built from the entry module is the reactor fallback entry.
record_inst(S, ModIdx, Inst) ->
    S1 = add_inst(S, {real, Inst}),
    S2 = S1#{built => [Inst | maps:get(built, S1)]},
    S3 = case maps:get(anchor, S2) of
             undefined -> S2#{anchor => Inst};
             _         -> S2
         end,
    case ModIdx =:= maps:get(entry_mod, S3) andalso
         maps:get(entry_by_mod, S3) =:= undefined of
        true  -> S3#{entry_by_mod => Inst};
        false -> S3
    end.

add_inst(S, Entry) ->
    N = maps:get(n_ci, S),
    S#{n_ci => N + 1, core_insts => maps:put(N, Entry, maps:get(core_insts, S))}.

link_to(undefined, Limits) -> Limits;
link_to(Anchor, Limits)    -> Limits#{link => Anchor}.

-doc "Compile or load a core module's bytes, as the instantiate options ask.".
-spec load_core(atom(), binary()) -> {ok, wasm:module_()} | {error, term()}.
load_core(compile, Bytes) -> wasm:compile(Bytes);
load_core(_Load, Bytes)   -> wasm:load(Bytes).

%%% ------------------------------------------------------------ core instance ---

%% `0x00 m:u32 args:vec(name, 0x12, inst:u32)` instantiate;
%% `0x01 exports:vec(name, coresort:byte, idx:u32)` inline exports.
core_instance(<<16#00, Rest0/binary>>) ->
    {ModIdx, Rest1} = wasm_leb128:u32(Rest0),
    {Args, Rest2} = args(Rest1),
    {{instantiate, ModIdx, Args}, Rest2};
core_instance(<<16#01, Rest0/binary>>) ->
    {Exports, Rest1} = inline_exports(Rest0),
    {{exports, Exports}, Rest1};
core_instance(<<Tag, _/binary>>) ->
    wasm_error:link_error(unsupported_core_instance,
                          <<"unsupported core instance form">>, #{tag => Tag}).

%% A component instance is either the instantiation of a component (`0x00 compidx args`)
%% or a synthetic instance collecting named exports (`0x01 exports`). Each `arg` is a
%% `name` and a sort-indexed reference (its bytes are consumed so parsing reaches the
%% next); argument wiring beyond consuming them is composition's job.
comp_instance(<<16#00, Rest0/binary>>) ->
    {CompIdx, Rest1} = wasm_leb128:u32(Rest0),
    {Args, Rest2} = comp_inst_args(Rest1),
    {{comp_instantiate, CompIdx, Args}, Rest2};
comp_instance(<<16#01, Rest0/binary>>) ->
    {Exports, Rest1} = comp_inline_exports(Rest0),
    {{comp_inst_exports, Exports}, Rest1};
comp_instance(<<Tag, _/binary>>) ->
    wasm_error:link_error(unsupported_component_instance,
                          <<"unsupported component instance form">>, #{tag => Tag}).

comp_inst_args(Bin) ->
    {Count, Rest} = wasm_leb128:u32(Bin),
    comp_inst_args(Count, Rest, []).

comp_inst_args(0, Rest, Acc) ->
    {lists:reverse(Acc), Rest};
comp_inst_args(N, Bin, Acc) ->
    {Name, Rest0} = name(Bin),
    %% `sort:byte idx:u32` reference; keep the name and the (sort, idx) pair.
    <<Sort, Rest1/binary>> = Rest0,
    {Idx, Rest2} = wasm_leb128:u32(Rest1),
    comp_inst_args(N - 1, Rest2, [{Name, Sort, Idx} | Acc]).

comp_inline_exports(Bin) ->
    {Count, Rest} = wasm_leb128:u32(Bin),
    comp_inline_exports(Count, Rest, []).

comp_inline_exports(0, Rest, Acc) ->
    {lists:reverse(Acc), Rest};
%% Each is an export name, which starts with its kind byte like any export
%% name, then a sort-indexed reference. Read as a plain name, the kind byte
%% was taken for an empty name and the next export was misread.
comp_inline_exports(N, Bin, Acc) ->
    {Name, Rest0} = wasm_component_types:label(Bin),
    <<Sort, Rest1/binary>> = Rest0,
    {Idx, Rest2} = wasm_leb128:u32(Rest1),
    comp_inline_exports(N - 1, Rest2, [{Name, Sort, Idx} | Acc]).

args(Bin) ->
    {Count, Rest} = wasm_leb128:u32(Bin),
    args(Count, Rest, []).

args(0, Rest, Acc) ->
    {lists:reverse(Acc), Rest};
args(N, Bin, Acc) ->
    {Name, Rest0} = name(Bin),
    %% Each arg is `name 0x12 inst`; 0x12 is the core-instance sort.
    <<16#12, Rest1/binary>> = Rest0,
    {InstIdx, Rest2} = wasm_leb128:u32(Rest1),
    args(N - 1, Rest2, [{Name, InstIdx} | Acc]).

inline_exports(Bin) ->
    {Count, Rest} = wasm_leb128:u32(Bin),
    inline_exports(Count, Rest, []).

inline_exports(0, Rest, Acc) ->
    {lists:reverse(Acc), Rest};
inline_exports(N, Bin, Acc) ->
    {Name, Rest0} = name(Bin),
    <<Sort, Rest1/binary>> = Rest0,
    {Idx, Rest2} = wasm_leb128:u32(Rest1),
    inline_exports(N - 1, Rest2, [{Name, core_sort(Sort), Idx} | Acc]).

%%% -------------------------------------------------------------------- alias ---

%% Core export: `0x00 coresort:byte 0x01 inst:u32 name` (a core func is
%% `00 00 01 <inst> <name>`). Component-instance func export: `0x01 0x00 inst name`.
%% A type alias (`0x03 ...`) defines nothing we run, so it is skipped.
alias_entry(<<16#00, Sort, 16#01, Rest0/binary>>) ->
    {InstIdx, Rest1} = wasm_leb128:u32(Rest0),
    {Name, Rest2} = name(Rest1),
    {{core_alias, core_sort(Sort), InstIdx, Name}, Rest2};
alias_entry(<<16#01, 16#00, Rest0/binary>>) ->
    {InstIdx, Rest1} = wasm_leb128:u32(Rest0),
    {Name, Rest2} = name(Rest1),
    {{comp_func_alias, InstIdx, Name}, Rest2};
%% Instance export from a component instance: `0x05 0x00 inst name`. A composed
%% component aliases one instance's interface export (e.g. the provider's
%% `host:math/ops`) to feed another instance's import; composition reads these.
alias_entry(<<16#05, 16#00, Rest0/binary>>) ->
    {InstIdx, Rest1} = wasm_leb128:u32(Rest0),
    {Name, Rest2} = name(Rest1),
    {{comp_instance_alias, InstIdx, Name}, Rest2};
alias_entry(<<16#03, 16#00, Rest0/binary>>) ->
    %% Type alias from a component instance export: skip inst + name.
    {_InstIdx, Rest1} = wasm_leb128:u32(Rest0),
    {_Name, Rest2} = name(Rest1),
    {skip, Rest2};
alias_entry(<<16#03, 16#01, Rest0/binary>>) ->
    %% Type alias from a core instance export: skip inst + name.
    {_InstIdx, Rest1} = wasm_leb128:u32(Rest0),
    {_Name, Rest2} = name(Rest1),
    {skip, Rest2};
alias_entry(<<_Sort, 16#02, Rest0/binary>>) ->
    %% Outer alias: `sort 0x02 ct:u32 idx:u32` (nested components only). Skip.
    {_Ct, Rest1} = wasm_leb128:u32(Rest0),
    {_Idx, Rest2} = wasm_leb128:u32(Rest1),
    {skip, Rest2};
alias_entry(Bin) ->
    %% An alias whose sort/target this linker does not recognise: rather than run off
    %% the end of the strict matches (a function_clause the fold would only report as a
    %% generic crash), name it so a malformed or unsupported component links to a value.
    wasm_error:link_error(unsupported_alias, <<"unsupported component alias">>,
                          #{bytes => binary:part(Bin, 0, min(4, byte_size(Bin)))}).

%%% --------------------------------------------------------------------- canon ---

%% `0x00 0x00 f opts ft` lift (a component func over core func `f`);
%% `0x01 0x00 f opts` lower (a core func over component func `f`);
%% `0x02/03/04 rt` resource new/drop/rep (a core func). Of the ABI options the
%% linker reads only the two it must act on: a lower's realloc index (a result that
%% crosses by memory allocates through it) and the string encoding, checked in
%% `step/2`; the rest are stepped over, since the linker binds host functions by
%% name.
canon(<<16#00, 16#00, R0/binary>>) ->
    {F, R1} = wasm_leb128:u32(R0),
    %% A lift keeps its realloc and post-return function indices (not just the string
    %% encoding): the runtime allocates through the declared realloc and runs the declared
    %% post-return, rather than guessing `cabi_realloc`/`cabi_post_<export>` by name.
    {Realloc, Post, Enc, Async, R2} = lift_opts(R1),
    %% The declared component function-type index, kept so a static pass can check the
    %% lift's core function has the signature the Canonical ABI derives from this type.
    {Ft, R3} = wasm_leb128:u32(R2),
    {{canon_lift, F, Enc, Async, Realloc, Post, Ft}, R3};
canon(<<16#01, 16#00, R0/binary>>) ->
    {F, R1} = wasm_leb128:u32(R0),
    {Realloc, Enc, Async, R2} = lower_opts(R1),
    {{canon_lower, F, Realloc, Enc, Async}, R2};
canon(<<16#02, R0/binary>>) ->
    {Rt, R1} = wasm_leb128:u32(R0),
    {{canon_resource, new, Rt}, R1};
canon(<<16#03, R0/binary>>) ->
    {Rt, R1} = wasm_leb128:u32(R0),
    {{canon_resource, drop, Rt}, R1};
canon(<<16#04, R0/binary>>) ->
    {Rt, R1} = wasm_leb128:u32(R0),
    {{canon_resource, rep, Rt}, R1};
%% The async Canonical ABI built-ins. Each is a core function the guest imports; the
%% linker binds it to a `wasm_async` builtin in `step/2`. Operands are parsed so the
%% section is consumed exactly; the type/slot/encoding a built-in needs is carried in
%% its item.
canon(<<16#05, R0/binary>>) -> {{canon_async, task_cancel, #{}}, R0};
canon(<<16#06, _Async, R1/binary>>) ->
    {{canon_async, subtask_cancel, #{}}, R1};
canon(<<16#09, R0/binary>>) ->
    {Result, R1} = result_list(R0),
    {Enc, _Async, R2} = canonopts(R1),
    {{canon_async, task_return, #{result => Result, enc => Enc}}, R2};
canon(<<16#0A, R0/binary>>) ->
    {Vt, R1} = val_type(R0),
    {Slot, R2} = wasm_leb128:u32(R1),
    {{canon_async, context_get, #{type => Vt, slot => Slot}}, R2};
canon(<<16#0B, R0/binary>>) ->
    {Vt, R1} = val_type(R0),
    {Slot, R2} = wasm_leb128:u32(R1),
    {{canon_async, context_set, #{type => Vt, slot => Slot}}, R2};
canon(<<16#0C, R0/binary>>) -> cancellable(yield, R0);
canon(<<16#0D, R0/binary>>) -> {{canon_async, subtask_drop, #{}}, R0};
canon(<<16#0E, R0/binary>>) -> async_ty(stream_new, R0);
canon(<<16#0F, R0/binary>>) -> async_ty_opts(stream_read, R0);
canon(<<16#10, R0/binary>>) -> async_ty_opts(stream_write, R0);
canon(<<16#11, R0/binary>>) -> async_ty_flag(stream_cancel_read, R0);
canon(<<16#12, R0/binary>>) -> async_ty_flag(stream_cancel_write, R0);
canon(<<16#13, R0/binary>>) -> async_ty(stream_drop_readable, R0);
canon(<<16#14, R0/binary>>) -> async_ty(stream_drop_writable, R0);
canon(<<16#15, R0/binary>>) -> async_ty(future_new, R0);
canon(<<16#16, R0/binary>>) -> async_ty_opts(future_read, R0);
canon(<<16#17, R0/binary>>) -> async_ty_opts(future_write, R0);
canon(<<16#18, R0/binary>>) -> async_ty_flag(future_cancel_read, R0);
canon(<<16#19, R0/binary>>) -> async_ty_flag(future_cancel_write, R0);
canon(<<16#1A, R0/binary>>) -> async_ty(future_drop_readable, R0);
canon(<<16#1B, R0/binary>>) -> async_ty(future_drop_writable, R0);
canon(<<16#1C, R0/binary>>) -> async_opts(error_context_new, #{}, R0);
canon(<<16#1D, R0/binary>>) -> async_opts(error_context_debug_message, #{}, R0);
canon(<<16#1E, R0/binary>>) -> {{canon_async, error_context_drop, #{}}, R0};
canon(<<16#1F, R0/binary>>) -> {{canon_async, waitable_set_new, #{}}, R0};
canon(<<16#20, _Cancellable, R1/binary>>) ->
    {_Mem, R2} = wasm_leb128:u32(R1),
    {{canon_async, waitable_set_wait, #{}}, R2};
canon(<<16#21, _Cancellable, R1/binary>>) ->
    {_Mem, R2} = wasm_leb128:u32(R1),
    {{canon_async, waitable_set_poll, #{}}, R2};
canon(<<16#22, R0/binary>>) -> {{canon_async, waitable_set_drop, #{}}, R0};
canon(<<16#23, R0/binary>>) -> {{canon_async, waitable_join, #{}}, R0};
canon(<<16#24, R0/binary>>) -> {{canon_async, backpressure_inc, #{}}, R0};
canon(<<16#25, R0/binary>>) -> {{canon_async, backpressure_dec, #{}}, R0};
%% The cooperative thread built-ins. `new-indirect` names a core function type
%% and a core table; the suspending and yielding ones carry a cancellable flag.
canon(<<16#26, R0/binary>>) -> {{canon_async, thread_index, #{}}, R0};
canon(<<16#27, R0/binary>>) ->
    {Ft, R1} = wasm_leb128:u32(R0),
    {Table, R2} = wasm_leb128:u32(R1),
    {{canon_async, thread_new_indirect, #{core_type => Ft, table => Table}}, R2};
canon(<<16#28, R0/binary>>) -> {{canon_async, thread_resume_later, #{}}, R0};
canon(<<16#29, R0/binary>>) -> cancellable(thread_suspend, R0);
canon(<<16#2A, R0/binary>>) -> cancellable(thread_suspend_then_resume, R0);
canon(<<16#2B, R0/binary>>) -> cancellable(thread_yield_then_resume, R0);
canon(<<16#2C, R0/binary>>) -> cancellable(thread_suspend_then_promote, R0);
canon(<<16#2D, R0/binary>>) -> cancellable(thread_yield_then_promote, R0);
canon(<<16#2E, R0/binary>>) -> async_ty(stream_forward, R0);
canon(<<16#2F, R0/binary>>) -> async_ty(future_forward, R0);
%% Anything else is a built-in this runtime does not implement. The
%% shared-everything thread built-ins (0x40 to 0x42) are named in the error:
%% no engine runs them yet, and the specification and wasm-tools do not agree
%% on their bytes (see docs/features.md, "Shared-everything threads").
canon(<<Op, _/binary>>) ->
    wasm_error:link_error(unsupported_canon_builtin,
                          <<"unsupported canonical built-in">>, builtin_ctx(Op)).

builtin_ctx(16#40) -> #{opcode => 16#40, builtin => <<"thread.spawn-ref">>};
builtin_ctx(16#41) ->
    #{opcode => 16#41, builtin => <<"thread.spawn-indirect">>};
builtin_ctx(16#42) ->
    #{opcode => 16#42, builtin => <<"thread.available-parallelism">>};
builtin_ctx(Op) -> #{opcode => Op}.

cancellable(Which, <<Flag, R/binary>>) ->
    {{canon_async, Which, #{cancellable => Flag =:= 1}}, R}.

%% Async built-in operand shapes: a bare type index; a type index plus a canonopts
%% vec; a type index plus an async bool flag. The options a built-in acts on are
%% kept: whether it is `async' (a copy may return BLOCKED instead of waiting), its
%% realloc and its string encoding.
async_ty(Which, R0) ->
    {Ty, R1} = wasm_leb128:u32(R0),
    {{canon_async, Which, #{type => Ty}}, R1}.

async_ty_opts(Which, R0) ->
    {Ty, R1} = wasm_leb128:u32(R0),
    async_opts(Which, #{type => Ty}, R1).

async_opts(Which, Meta, R0) ->
    {Realloc, Enc, Async, R1} = lower_opts(R0),
    {{canon_async, Which, Meta#{async => Async =/= sync, realloc => Realloc,
                                enc => Enc}}, R1}.

async_ty_flag(Which, R0) ->
    {Ty, R1} = wasm_leb128:u32(R0),
    <<Flag, R2/binary>> = R1,
    {{canon_async, Which, #{type => Ty, async => Flag =:= 1}}, R2}.

%% A canon `task.return` result list: `0x00 valtype` (one result) or `0x01 0x00`
%% (none). The result type is kept so the built-in lifts the returned value.
result_list(<<16#00, R0/binary>>) ->
    {Vt, R1} = val_type(R0),
    {Vt, R1};
result_list(<<16#01, 16#00, R0/binary>>) ->
    {none, R0}.

%% A component `valtype`: a primitive (one byte 0x73..0x7f) mapped to its value
%% descriptor, else a type index kept as `{type, Idx}` (resolved when a built-in
%% that reads a compound type is implemented).
val_type(<<B, R/binary>>) when B >= 16#73, B =< 16#7f ->
    {primitive_desc(B), R};
val_type(R0) ->
    {Idx, R1} = wasm_leb128:u32(R0),
    {{type, Idx}, R1}.

primitive_desc(16#7F) -> bool;
primitive_desc(16#7E) -> s8;
primitive_desc(16#7D) -> u8;
primitive_desc(16#7C) -> s16;
primitive_desc(16#7B) -> u16;
primitive_desc(16#7A) -> s32;
primitive_desc(16#79) -> u32;
primitive_desc(16#78) -> s64;
primitive_desc(16#77) -> u64;
primitive_desc(16#76) -> f32;
primitive_desc(16#75) -> f64;
primitive_desc(16#74) -> char;
primitive_desc(16#73) -> string.

%% A vec of canonopt, returning the string encoding (default UTF-8) and the async
%% marking (`sync`, or `{async, Callback|none}` for an async lift/lower). Codes:
%% `0x00/01/02` string-encoding (bare), `0x06` async (bare), `0x03 m`/`0x04 f`/
%% `0x05 f`/`0x07 f`/`0x08 t` carry an index (memory, realloc, post-return,
%% callback, core-type). The callback index is kept; the rest are stepped over,
%% since the linker binds host functions by name.
canonopts(Bin) ->
    {Count, Rest} = wasm_leb128:u32(Bin),
    canonopts(Count, Rest, utf8, sync).

canonopts(0, Rest, Enc, Async) ->
    {Enc, Async, Rest};
canonopts(N, <<16#00, Rest0/binary>>, _Enc, Async) ->
    canonopts(N - 1, Rest0, utf8, Async);
canonopts(N, <<16#01, Rest0/binary>>, _Enc, Async) ->
    canonopts(N - 1, Rest0, utf16, Async);
canonopts(N, <<16#02, Rest0/binary>>, _Enc, Async) ->
    canonopts(N - 1, Rest0, latin1_utf16, Async);
canonopts(N, <<16#06, Rest0/binary>>, Enc, sync) ->
    canonopts(N - 1, Rest0, Enc, {async, none});
canonopts(N, <<16#06, Rest0/binary>>, Enc, Async) ->
    canonopts(N - 1, Rest0, Enc, Async);
canonopts(N, <<16#07, Rest0/binary>>, Enc, _Async) ->
    {Cb, Rest1} = wasm_leb128:u32(Rest0),
    canonopts(N - 1, Rest1, Enc, {async, Cb});
canonopts(N, <<Op, Rest0/binary>>, Enc, Async) when Op =:= 16#03; Op =:= 16#04;
                                                    Op =:= 16#05; Op =:= 16#08 ->
    {_Idx, Rest1} = wasm_leb128:u32(Rest0),
    canonopts(N - 1, Rest1, Enc, Async);
canonopts(N, <<_Op, Rest0/binary>>, Enc, Async) ->
    canonopts(N - 1, Rest0, Enc, Async).

%% Only UTF-8 is marshalled; another declared encoding is a link-time refusal.
supported_encoding(utf8)         -> ok;
supported_encoding(utf16)        -> ok;
supported_encoding(latin1_utf16) -> ok;
supported_encoding(Enc)          -> {error, {unsupported_string_encoding, Enc}}.

%% A lower's options, keeping the realloc function index (`0x04 f`) and the string
%% encoding. A result that crosses by memory (a string or list) allocates through
%% realloc, and the adapter names its own, not one reachable on the instance calling
%% the import; the encoding is checked in `step/2`.
%% A lift's options, keeping the realloc (`0x04`) and post-return (`0x05`) function
%% indices and the string encoding. Memory (`0x03`) and core-type (`0x08`) carry an index
%% that is consumed but not yet acted on (all fixtures use the default memory).
lift_opts(Bin) ->
    {Count, Rest} = wasm_leb128:u32(Bin),
    lift_opts(Count, Rest, none, none, utf8, sync).

lift_opts(0, Rest, Realloc, Post, Enc, Async) ->
    {Realloc, Post, Enc, Async, Rest};
lift_opts(N, <<16#00, R/binary>>, Rl, P, _E, A) -> lift_opts(N - 1, R, Rl, P, utf8, A);
lift_opts(N, <<16#01, R/binary>>, Rl, P, _E, A) -> lift_opts(N - 1, R, Rl, P, utf16, A);
lift_opts(N, <<16#02, R/binary>>, Rl, P, _E, A) ->
    lift_opts(N - 1, R, Rl, P, latin1_utf16, A);
lift_opts(N, <<16#06, R/binary>>, Rl, P, E, sync) ->
    lift_opts(N - 1, R, Rl, P, E, {async, none});
lift_opts(N, <<16#06, R/binary>>, Rl, P, E, A) -> lift_opts(N - 1, R, Rl, P, E, A);
lift_opts(N, <<16#07, R0/binary>>, Rl, P, E, _A) ->
    {Cb, R1} = wasm_leb128:u32(R0),
    lift_opts(N - 1, R1, Rl, P, E, {async, Cb});
lift_opts(N, <<16#04, R0/binary>>, _Rl, P, E, A) ->
    {Idx, R1} = wasm_leb128:u32(R0),
    lift_opts(N - 1, R1, Idx, P, E, A);
lift_opts(N, <<16#05, R0/binary>>, Rl, _P, E, A) ->
    {Idx, R1} = wasm_leb128:u32(R0),
    lift_opts(N - 1, R1, Rl, Idx, E, A);
lift_opts(N, <<Op, R0/binary>>, Rl, P, E, A) when Op =:= 16#03; Op =:= 16#08 ->
    {_Idx, R1} = wasm_leb128:u32(R0),
    lift_opts(N - 1, R1, Rl, P, E, A);
lift_opts(N, <<_Op, R0/binary>>, Rl, P, E, A) ->
    lift_opts(N - 1, R0, Rl, P, E, A).

lower_opts(Bin) ->
    {Count, Rest} = wasm_leb128:u32(Bin),
    lower_opts(Count, Rest, none, utf8, sync).

lower_opts(0, Rest, Realloc, Enc, Async) ->
    {Realloc, Enc, Async, Rest};
lower_opts(N, <<16#00, Rest0/binary>>, Realloc, _Enc, Async) ->
    lower_opts(N - 1, Rest0, Realloc, utf8, Async);
lower_opts(N, <<16#01, Rest0/binary>>, Realloc, _Enc, Async) ->
    lower_opts(N - 1, Rest0, Realloc, utf16, Async);
lower_opts(N, <<16#02, Rest0/binary>>, Realloc, _Enc, Async) ->
    lower_opts(N - 1, Rest0, Realloc, latin1_utf16, Async);
lower_opts(N, <<16#06, Rest0/binary>>, Realloc, Enc, sync) ->
    lower_opts(N - 1, Rest0, Realloc, Enc, {async, none});
lower_opts(N, <<16#06, Rest0/binary>>, Realloc, Enc, Async) ->
    lower_opts(N - 1, Rest0, Realloc, Enc, Async);
lower_opts(N, <<16#04, Rest0/binary>>, _Realloc, Enc, Async) ->
    {Idx, Rest1} = wasm_leb128:u32(Rest0),
    lower_opts(N - 1, Rest1, Idx, Enc, Async);
lower_opts(N, <<Op, Rest0/binary>>, Realloc, Enc, Async) when Op =:= 16#03;
                                                              Op =:= 16#05;
                                                              Op =:= 16#07;
                                                              Op =:= 16#08 ->
    {_Idx, Rest1} = wasm_leb128:u32(Rest0),
    lower_opts(N - 1, Rest1, Realloc, Enc, Async);
lower_opts(N, <<_Op, Rest0/binary>>, Realloc, Enc, Async) ->
    lower_opts(N - 1, Rest0, Realloc, Enc, Async).

%%% ---------------------------------------------------------- component import ---

%% `nameattributes externdesc`. Only the instance and function forms are wired
%% (the adapter imports WASI interfaces as instances); each names the interface
%% or field its index later binds to a host function. An instance that
%% `implements' an interface is still found by its own name first; the host
%% lookup falls back to the interface (`wasm_component:find_provider/5').
comp_import(<<Tag, _/binary>> = Bin) when Tag =< 16#02 ->
    try wasm_component_types:extern_name(Bin) of
        {Name, Attrs, R1} ->
            try wasm_component_types:check_attributes(
                  Name, Attrs, binary:first(R1) =:= 16#05) of
                ok -> externdesc(Name, R1)
            catch
                error:Why ->
                    wasm_error:link_error(invalid_attribute,
                                          <<"an attribute where none may be">>,
                                          #{name => Name, why => Why})
            end
    catch
        error:{duplicate_attribute, Key} ->
            wasm_error:link_error(invalid_attribute,
                                  <<"an attribute given twice">>,
                                  #{attribute => Key})
    end;
comp_import(<<Tag, _/binary>>) ->
    wasm_error:link_error(unsupported_component_import,
                          <<"unsupported component import form">>, #{tag => Tag}).

externdesc(Name, <<16#05, R0/binary>>) ->
    {_TypeIdx, R1} = wasm_leb128:u32(R0),
    {{comp_import_instance, Name}, R1};
externdesc(Name, <<16#01, R0/binary>>) ->
    {_TypeIdx, R1} = wasm_leb128:u32(R0),
    {{comp_import_func, Name}, R1};
%% A type imported as equal to one the component already has: what a world
%% that `use's types from an interface gets from `wasm-tools component new'.
%% The host supplies nothing for it and it takes no slot in the index spaces
%% this linker counts, so, like a type alias, it is no item.
externdesc(_Name, <<16#03, 16#00, R0/binary>>) ->
    {_TypeIdx, R1} = wasm_leb128:u32(R0),
    {skip, R1};
externdesc(_Name, <<Tag, _/binary>>) ->
    %% Value, type, component or core-module import extern: not something this linker
    %% resolves, so name it rather than running off the strict matches.
    wasm_error:link_error(unsupported_externdesc,
                          <<"unsupported import extern">>, #{tag => Tag}).

%%% -------------------------------------------------------------- core imports ---

-doc """
The `{Module, Field}` of every import in a core module.

`Bin` is the core module's own bytes (a core preamble, not the component). The
importing core names each import by module and field; resolution binds those
names to host functions or, through the graph above, to another core's exports.
Non-function imports are stepped over by their type so parsing reaches the next.
""".
-spec core_imports(binary()) -> [{binary(), binary()}].
core_imports(<<16#00, 16#61, 16#73, 16#6d, _:4/binary, Rest/binary>>) ->
    core_import_sections(Rest).

core_import_sections(<<>>) ->
    [];
core_import_sections(<<Id, Rest0/binary>>) ->
    {Size, Rest1} = wasm_leb128:u32(Rest0),
    <<Content:Size/binary, Rest2/binary>> = Rest1,
    case Id of
        ?CORE_SEC_IMPORT -> import_entries(Content);
        _                -> core_import_sections(Rest2)
    end.

import_entries(Bin) ->
    {Count, Rest} = wasm_leb128:u32(Bin),
    import_entries(Count, Rest, []).

import_entries(0, _Rest, Acc) ->
    lists:reverse(Acc);
import_entries(N, Bin, Acc) ->
    {Mod, Rest1} = name(Bin),
    {Field, Rest2} = name(Rest1),
    Rest3 = skip_importdesc(Rest2),
    import_entries(N - 1, Rest3, [{Mod, Field} | Acc]).

%% Skip one import descriptor: a kind byte then its type, so parsing reaches the
%% next import. Every import's `{Mod, Field}` is kept regardless of kind.
skip_importdesc(<<16#00, Rest/binary>>) -> {_T, R} = wasm_leb128:u32(Rest), R;
skip_importdesc(<<16#01, _Reftype, Rest/binary>>) -> skip_limits(Rest);
skip_importdesc(<<16#02, Rest/binary>>) -> skip_limits(Rest);
skip_importdesc(<<16#03, _Valtype, _Mut, Rest/binary>>) -> Rest.

skip_limits(<<0, Rest/binary>>) -> {_Min, R} = wasm_leb128:u32(Rest), R;
skip_limits(<<1, Rest/binary>>) ->
    {_Min, R1} = wasm_leb128:u32(Rest),
    {_Max, R2} = wasm_leb128:u32(R1),
    R2.

%% The names of the functions a core module exports.
core_exports(<<16#00, 16#61, 16#73, 16#6d, _:4/binary, Rest/binary>>) ->
    core_export_sections(Rest);
core_exports(_) ->
    [].

core_export_sections(<<>>) ->
    [];
core_export_sections(<<Id, Rest0/binary>>) ->
    {Size, Rest1} = wasm_leb128:u32(Rest0),
    <<Content:Size/binary, Rest2/binary>> = Rest1,
    case Id of
        ?CORE_SEC_EXPORT ->
            {Count, R} = wasm_leb128:u32(Content),
            export_names(Count, R, []);
        _ -> core_export_sections(Rest2)
    end.

export_names(0, _Bin, Acc) ->
    Acc;
export_names(N, Bin, Acc) ->
    {Name, <<Kind, R0/binary>>} = name(Bin),
    {_Idx, R1} = wasm_leb128:u32(R0),
    export_names(N - 1, R1, case Kind of 16#00 -> [Name | Acc]; _ -> Acc end).

%%% ------------------------------------------------------------------ helpers ---

name(Bin) -> wasm_component_types:plain_name(Bin).

core_sort(16#00) -> func;
core_sort(16#01) -> table;
core_sort(16#02) -> memory;
core_sort(16#03) -> global.
