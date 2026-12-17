-module(wasm_component).
-moduledoc """
Decode and run a WebAssembly **component**: the Component Model's entry point.
`docs/components.md` is the guide; this is the reference.

A component binary shares the core preamble magic but a different version/layer
(`00 61 73 6d 0d 00 01 00`, layer 1) where a core module is layer 0
(`... 01 00 00 00`). `decode/1` walks the top-level sections, extracts the
embedded core modules (section id 1) and the exported names (section id 11).
`instantiate/1` loads and instantiates that core module through the existing
runtime, providing the resource intrinsics its imports declare; `call/4` lowers
Erlang terms into the guest, calls the export, lifts the result and runs the
post-return.

**Resources.** A component that exports a resource imports the resource
built-ins `[resource-new]`/`[resource-rep]`/`[resource-drop]` from its own
canon, and the host provides them: they are the instance's handle table
(`wasm_resources`). A handle is a small index the table mints, not the guest's
representation. `call/4` checks and translates handles by the export's real
signature, read from the component's type space: an `own` result passes to the
host, a `borrow` argument is lent and the guest gets the representation, an
`own` argument passes back to the guest. `drop_resource/3` checks a host-held
handle and runs the guest destructor with its representation.

A component whose entry core imports only WASI (every program we build) stays on
this single-core path. When the entry core imports from *another* core,
`wasm_component_link` reads the core-instance graph and wires those imports from
the other cores' exports; `instantiate/3` keeps every built core in `cores` so
`destroy/1` frees them all. It builds every core too when another core has a
start function, as the one that calls a reactor's `_initialize` does.

A component with no top-level core, such as one `wac` composed from nested
components, is instantiated component by component and its exports dispatched
to the one that provides each. `call_async/4` drives an `async func` export
through `wasm_async`.

| To | Use |
|---|---|
| decode a binary | `decode/1` |
| decode and check once, for many instantiations | `prepare/1`, and `source/1` for the bytes it was made from |
| keep the core modules loaded while instances come and go | `hold/1` |
| instantiate, with host imports and options | `instantiate/1`, `instantiate/2`, `instantiate/3` |
| list the exports | `exports/1` |
| describe every export and import with its types, without running it | `describe/1` |
| read the custom sections, such as `producers` | `custom_sections/1` |
| call an export, sync or async | `call/4`, `call_async/4`, `call_async/5` |
| check arguments against a signature, as a call does first | `check/2` |
| return when an async export resolves, and run what it left | `start_async/4`, `start_async/5`, `pump/2` |
| drop a resource the host holds | `drop_resource/3` |
| free the instance | `destroy/1`, `destroy/2` |
| capture an initialised instance, and start a new one from it | `snapshot/2`, `restore/3` |
| keep an image alive past the process that captured it | `acquire/1`, `release/1` |
| keep an image in a file, or as bytes for a storage of yours | `save_snapshot/2`, `load_snapshot/2`, `encode_snapshot/1`, `decode_snapshot/2` |
| say which cores a set of imports builds, and which an image was built on | `instantiation_paths/2`, `image_paths/1` |
| write a host import | `import_fun/2` |
| keep host-side state behind a handle | `host_new/2`, `host_get/1`, `host_update/2`, `host_drop/1` |
| a host entry an image can keep, because it says where it came from | `host_new/3` |
| the live host handles, for tests and teardown checks | `host_live/0` |

The wiring of several cores is `wasm_component_link`; lifting and lowering
values is `wasm_canon`; the handle tables are `wasm_resources`.

## Where things are

The banners divide the file in this order.

| banner | what is there |
| --- | --- |
| `%%% holding cores` | `hold/1` |
| `%%% decode` | `decode/1`: the section walk, the core modules and the export names |
| `%%% prepare` | `prepare/1`, `source/1`, and `derive/3`, what instantiation reads from the bytes alone |
| `%%% describe` | `describe/1`, and `composed_exports/1` for a composed component; `custom_sections/1` |
| `%%% instantiate` | `instantiate/3`; `instantiate_valid/4` builds on the path `entry_path/2` picks, the single core or `link_in/3`, which hands linked cores to `wasm_component_link` |
| `%%% composition` | a component with no top-level core: `instantiate_composed/3` folds `compose_step/2` over its graph |
| `%%% bridges between components` | one nested component calling another, sync (`bridge/3`) or async (`bridge_async/3`), and how a handle crosses (`to_provider/3`, `from_provider/4`) |
| `%%% drops and the entry core` | `drop_fun/1`, which reads `resource_closer` and `resource_predrop`; `start/6`, which builds the single core |
| `%%% build paths` | `instantiation_paths/2` and `image_paths/1`, from names alone; `build_order/2`, the cores a path builds in the order it builds them |
| `%%% snapshots` | `snapshot/2`, `acquire/1`, `release/1`, `restore/3`, and the restore's checks that the imports build what the image holds (`path_kept/3`, `restore_core/6`) |
| `%%% images in files` | `encode_snapshot/1`, `decode_snapshot/2`, `save_snapshot/2`, `load_snapshot/2`: an image to and from `wasm_component_image_file`'s form, and the load's checks against the component |
| `%%% destroy and calls` | `destroy/1`, `destroy/2`, `exports/1`, `call/4`, `check/2` |
| `%%% host boundary` | checking and translating handles on a call: `handle_sig/4`, `lower_handles/3`, `lift_handles/3`, `with_loans/2` |
| `%%% async calls` | `call_async/5`, `start_async/5`, `pump/2`, and the callback loop, `drive/5` |
| `%%% host imports and drops` | `import_fun/2`, `drop_resource/3` |
| `%%% import resolution` | `resolve_imports/4`, which finds an import by its name and then by the interface it implements, and `host_key/1`, which strips an interface version |
| `%%% resource table` | the resource built-ins a single core imports, bound to `wasm_resources` by `resource_imports/2` |
| `%%% host resource table` | `host_new/2`, `host_new/3`, `host_get/1`, `host_update/2`, `host_drop/1`, `host_live/0` |
| `%%% helpers` | `run_post_return/3` |
""".

-include("wasm_component.hrl").

-export([decode/1, prepare/1, instantiate/1, instantiate/2, instantiate/3, call/4,
         call_async/4, call_async/5, start_async/4, start_async/5, pump/2,
         destroy/1, destroy/2, drop_resource/3]).
-export([import_fun/2, exports/1, hold/1, source/1, describe/1, check/2,
         custom_sections/1]).
-export([snapshot/2, restore/3, acquire/1, release/1]).
-export([instantiation_paths/2, image_paths/1]).
-export([encode_snapshot/1, decode_snapshot/2, save_snapshot/2,
         load_snapshot/2]).
-export([host_new/2, host_new/3, host_get/1, host_update/2, host_drop/1, host_live/0]).

-export_type([component/0, prepared/0, instance/0, image/0, paths/0]).
-export_type([description/0, export_desc/0, import_desc/0]).

%% What `describe/1' answers.
-type description() :: #{exports := [export_desc()],
                         imports := [import_desc()]}.
-type export_desc() ::
        #{name := binary(), interface := binary() | none, func := binary(),
          kind := func | constructor | method | static,
          resource => binary(),
          params := [{binary(), wasm_canon:desc()}],
          result := wasm_canon:desc() | none
                  | {named, [{binary(), wasm_canon:desc()}]},
          async := boolean()}.
-type import_desc() ::
        #{name := binary(), kind := interface | func,
          funcs := [#{func := binary(),
                      params := [{binary(), wasm_canon:desc()}],
                      result := wasm_canon:desc() | none
                              | {named, [{binary(), wasm_canon:desc()}]},
                      async := boolean()}]}.

%% What `snapshot/2' captures: an Erlang term, held through `acquire/1'.
-type image() :: #{component_image := ?MODULE, owner := pid(), atom() => term()}.
%% What a component's cores are built on: its entry core alone, or every core
%% through the linker; for a composition, the same for each nested component,
%% by its place in the composition.
-type paths() :: single | linked | #{non_neg_integer() => paths()}.

-opaque component() :: #{core := binary(), cores := [binary()],
                         sec := binary(), entry_idx := non_neg_integer(),
                         exports := [binary()]}
                      | #{composed := true, sec := binary(),
                          exports := [binary()]}.
%% A component decoded, checked and parsed once by prepare/1, and what its
%% instantiation derives from the bytes alone.
-opaque prepared() :: {prepared, #{bin := binary(), decoded := component(),
                                   pre := #{atom() => term()}}}.
-opaque instance() :: #{core := wasm:instance(), exports := [binary()],
                        cores := [wasm:instance()],
                        export_map => #{binary() => binary()},
                        str_enc => #{binary() => utf16 | latin1_utf16},
                        res_id => wasm_resources:id(),
                        res_sigs => #{binary() =>
                                          wasm_component_types:sig() | no_handles},
                        res_defined => [non_neg_integer()],
                        res_dtors => #{binary() => non_neg_integer()}}
                     | #{composed := true, exports := [binary()],
                         insts := #{non_neg_integer() =>
                                        {instance, instance()} |
                                        {iface_ref, non_neg_integer(), binary()} |
                                        {import_iface, binary()}},
                         cores := [wasm:instance()],
                         dispatch := #{binary() => {non_neg_integer(), binary()}}}.

-define(HOST, {?MODULE, host_resources}).
-define(HOST_NEXT, {?MODULE, host_next}).
%% Where a host entry came from, when the host said so, and its state then:
%% `{Origin, State}'. Only such an entry, still in that state, can be kept
%% by an image and made again by the next instance's host.
-define(HOST_ORIGIN(H), {?MODULE, host_origin, H}).
%% An optional cap on how many host resources may be live at once, so a guest that
%% creates and never drops (forgets) them cannot exhaust host memory. `infinity`
%% (the default) is no cap; a caller sets it through `instantiate` opts.
-define(HOST_LIMIT, {?MODULE, host_limit}).
%% The handles a call has lent to the guest as borrows, given back when it ends.
-define(LOANS, {?MODULE, loans}).

%% Max total callback turns `call_async` drives before giving up (a runaway guard, not
%% a progress check): a legitimate stream takes one turn per read round.
-define(ASYNC_BUDGET, 1000000).

%%% --------------------------------------------------------- holding cores ---

-doc """
Keep a component's core modules loaded while the calling process lives.

Instantiating loads each core module through the module cache, and a module
nobody holds is evicted when its last instance's process exits. A server that
instantiates per request, each in its own process, so loads every core again
on every request, and every one of those loads counts against
`max_module_loads_per_second`. Call `hold/1` from a process that lives as long
as the server: each instantiation then finds the modules already loaded.

`ok` once every core module is loaded, or the first error. Does nothing when
the `wasm` application is not started, since instantiation then compiles in
the caller and never uses the cache.
""".
-spec hold(binary() | prepared()) -> ok | {error, term()}.
hold({prepared, #{decoded := Decoded}}) ->
    case default_loader() of
        compile -> ok;
        load -> hold_cores(maps:get(cores, Decoded, []))
    end;
hold(Bin) ->
    case {default_loader(), decode(Bin)} of
        {compile, _} -> ok;
        {load, {ok, #{cores := Cores}}} -> hold_cores(Cores);
        {load, {error, _} = E} -> E
    end.

hold_cores([]) -> ok;
hold_cores([Core | Rest]) ->
    case wasm:load(Core) of
        {ok, _Handle} -> hold_cores(Rest);
        {error, _} = E -> E
    end.

%%% ---------------------------------------------------------------- decode ---

-doc """
Decode a component binary into its embedded core module and export names.

`{error, not_a_component}` if the bytes are a core module or not wasm at all.
""".
-spec decode(binary()) -> {ok, component()} | {error, term()}.
decode(<<16#00, 16#61, 16#73, 16#6d, 16#0d, 16#00, 16#01, 16#00, Rest/binary>>) ->
    case sections(Rest, #{exports => [], cores => []}) of
        {ok, #{cores := [], exports := Exports}} ->
            %% No top-level core module: a composed component whose cores live inside
            %% nested components (e.g. from `wac`), or an import-only / re-export / empty
            %% component, which is legal. Composition resolves the whole graph
            %% (`instantiate_composed`); an empty graph yields an instance with no exports.
            {ok, #{composed => true, sec => Rest, exports => Exports}};
        {ok, #{cores := RevCores, exports := Exports}} ->
            %% The entry core is the guest: the largest module (a resource or
            %% WASI component embeds smaller shim/adapter cores beside it). Its
            %% index in the module space lets the linker, if the entry has a
            %% cross-core import, find how the graph wires it. Section 11 gives
            %% the names in the same cheap walk; the fuller graph is parsed only
            %% when linking (`sec` keeps the section stream for that).
            Cores = lists:reverse(RevCores),
            {EntryIdx, Core} = largest(Cores),
            {ok, #{core => Core, cores => Cores, sec => Rest,
                   entry_idx => EntryIdx, exports => Exports}};
        {error, _} = E ->
            E
    end;
decode(<<16#00, 16#61, 16#73, 16#6d, _/binary>>) ->
    {error, not_a_component};
decode(_) ->
    {error, not_wasm}.

%% The largest core module and its 0-based index in the module space. A strict
%% `>` keeps the earliest on a tie, so the pick is stable.
largest([First | _] = Cores) ->
    Indexed = lists:zip(lists:seq(0, length(Cores) - 1), Cores),
    lists:foldl(fun({I, B}, {_BI, Best} = Acc) ->
                    case byte_size(B) > byte_size(Best) of
                        true  -> {I, B};
                        false -> Acc
                    end
                end, {0, First}, Indexed).

%% Walk the top-level sections: each is a one-byte id, a u32 size, then that many
%% content bytes. Only the core module and export sections matter here; the
%% instance/alias/canon graph is parsed later (`wasm_component_link`) and only
%% when the entry core has a cross-core import, so the common path skips it.
sections(Bin, Acc) ->
    case wasm_component_link:fold_sections(fun section/3, Acc, Bin) of
        {ok, _} = Ok   -> Ok;
        {truncated, _} -> {error, truncated_section}
    end.

section(?SEC_CORE_MODULE, Content, #{cores := Cs} = Acc) ->
    Acc#{cores => [Content | Cs]};
section(?SEC_EXPORT, Content, #{exports := Es} = Acc) ->
    %% A component may split its exports across several export sections (one per
    %% export is what the standard toolchain emits), so accumulate rather than
    %% replace: overwriting kept only the last section and dropped, for a proxy
    %% component, `wasi:http/incoming-handler` in favour of `wasi:cli/run`.
    Acc#{exports => Es ++ export_names(Content)};
section(_Other, _Content, Acc) ->
    Acc.

%% Read the exported names, tolerantly: a component export is a name string
%% (a leading kind byte then a u32 length and the bytes) followed by a sort and
%% index we do not need here.
export_names(<<>>) ->
    [];
export_names(Bin) ->
    {Count, Rest} = wasm_leb128:u32(Bin),
    export_names(Count, Rest, []).

export_names(0, _Rest, Acc) ->
    lists:reverse(Acc);
export_names(N, Bin, Acc) when byte_size(Bin) > 0 ->
    try wasm_component_types:extern_name(Bin) of
        {Name, _Attrs, Rest2} ->
            export_names(N - 1,
                         wasm_component_link:skip_export_desc(
                           skip_sortidx(Rest2)),
                         [Name | Acc])
    catch
        _:_ -> lists:reverse(Acc)
    end;
export_names(_N, _Bin, Acc) ->
    lists:reverse(Acc).

skip_sortidx(<<_Sort, Rest0/binary>>) ->
    {_Idx, Rest1} = wasm_leb128:u32(Rest0),
    Rest1;
skip_sortidx(Bin) ->
    Bin.

%%% --------------------------------------------------------------- prepare ---

-doc """
Decode, check and parse component `Bin` once, for many instantiations.

Every instantiation from bytes decodes the component, checks its lifts and
parses its sections again. A server that instantiates per request prepares
the component once and passes what `prepare/1` returns wherever it would pass
the bytes: `instantiate/2,3`, `hold/1`, and the WASI runners.

```erlang
{ok, Prepared} = wasm_component:prepare(Bin),
{ok, I} = wasm_component:instantiate(Prepared, #{}).
```
""".
-spec prepare(binary() | prepared()) -> {ok, prepared()} | {error, term()}.
prepare({prepared, _} = P) ->
    {ok, P};
prepare(Bin) ->
    wasm_error:capture(
      fun() ->
          case decode(Bin) of
              {ok, #{composed := true} = Decoded} ->
                  {ok, {prepared, #{bin => Bin, decoded => Decoded, pre => #{}}}};
              {ok, #{core := Core, sec := Sec} = Decoded} ->
                  Cores = maps:get(cores, Decoded, [Core]),
                  %% One graph and one type space, for the lift check and for
                  %% everything derived: each reader used to parse the bytes
                  %% again, six or seven times a prepare. `parse/1' raising, on
                  %% a built-in it does not know, still fails the prepare.
                  Parsed = wasm_component_link:parse(Sec),
                  Types = wasm_component_types:type_space(Sec),
                  case wasm_component_link:validate_lifts(Parsed, Cores, Types) of
                      {error, _} = Invalid ->
                          Invalid;
                      ok ->
                          {ok, {prepared, #{bin => Bin, decoded => Decoded,
                                            pre => derive(Decoded, Parsed,
                                                          Types)}}}
                  end;
              {error, _} = E ->
                  E
          end
      end).

-doc "The bytes a component was prepared from, or the bytes themselves.".
-spec source(binary() | prepared()) -> binary().
source({prepared, #{bin := Bin}}) -> Bin;
source(Bin) when is_binary(Bin) -> Bin.

%% What instantiation reads from the bytes alone: everything but the cores
%% themselves, which the module cache or the loader builds.
derive(#{core := Core} = Decoded, Parsed, Types) ->
    EntryIdx = maps:get(entry_idx, Decoded, 0),
    Pre = #{valid => ok,
            res => wasm_component_link:resource_info(Parsed, EntryIdx, Types),
            entry_imports => wasm_component_link:core_imports(Core),
            export_map => wasm_component_link:export_map(Parsed),
            str_enc => wasm_component_link:export_encodings(Parsed),
            bindings => wasm_component_link:export_bindings(Parsed),
            dtors => wasm_component_types:resource_dtors(Types),
            on_entry => on_entry(Decoded, Parsed)},
    case Parsed of
        {ok, Graph} ->
            Pre#{graph => Graph, types => link_types(Graph, Types),
                 async_builtins => lists:keymember(canon_async, 1, Graph)};
        {error, _} ->
            %% Linking reports it, if the component ever needs the linker.
            Pre
    end.

%% Whether the entry core alone is built: every export resolves on it, and no
%% other core runs a start function when it is built, as the one that calls a
%% reactor's `_initialize' does. Read from the bytes, so a prepared component
%% reads it once.
on_entry(#{sec := Sec} = Decoded) ->
    on_entry(Decoded, wasm_component_link:parsed(Sec)).

on_entry(#{core := Core} = Decoded, Parsed) ->
    EntryIdx = maps:get(entry_idx, Decoded, 0),
    length(maps:get(cores, Decoded, [Core])) =:= 1
        orelse (wasm_component_link:exports_resolve_on_entry(Parsed, EntryIdx,
                                                             Core)
                andalso not wasm_component_link:starts_off_entry(Parsed,
                                                                 EntryIdx)).

%% Only the async built-ins read the type space (an element or result type by
%% index), and walking it is not free: a component with none skips it.
link_types(Graph, SecOrTypes) ->
    case lists:keymember(canon_async, 1, Graph) of
        true when is_binary(SecOrTypes) -> wasm_component_types:type_space(SecOrTypes);
        true -> SecOrTypes;
        false -> none
    end.

%% A value `prepare/1` derived, or the same computed now.
pre(Key, #{pre := Pre}, Fun) ->
    case Pre of
        #{Key := V} -> V;
        _ -> Fun()
    end;
pre(_Key, _Decoded, Fun) ->
    Fun().

%%% -------------------------------------------------------------- describe ---

-doc """
What a component exports and imports, with the type of every function, read
from the binary without instantiating it and without running guest code.

```erlang
{ok, #{exports := Exports, imports := Imports}} = wasm_component:describe(Bin).
```

Each export is a map:

- `name`: what `call/4` and `call_async/4` take, such as
  `example:calc/ops@1.0.0#add` or
  `example:counter/counters#[method]counter.increment`;
- `interface`: the exported interface, with its version, or `none` for a
  function of the world;
- `func`: the function's WIT name: `add`, `increment`, and for a constructor
  the resource's name;
- `kind`: `func`, `constructor`, `method` or `static`, and `resource`, the
  resource's name, for the last three;
- `params`: `[{Name, Desc}]`, each parameter's WIT name and descriptor;
- `result`: the descriptor of the result, or `none`;
- `async`: `true` when the export is lifted async, and called with
  `call_async/4`.

Each import is `#{name, kind, funcs}`: `name` is the interface or function
as the component imports it, with its version; `kind` is `interface` or
`func`; `funcs` lists `#{func, params, result, async}`, with `func` the name
your imports map keys the function by. For an import, `async` says the type
is `async`.

Every descriptor is one `call/4` takes, with every type reference resolved:
a record, variant, enum or flags type the world names is written out. A
resource is `{own, T}` or `{borrow, T}`, `T` its index in the component's
type space. Both lists keep the order of the binary. A composed component
describes the exports of the nested components it re-exports.

A function with several named results, which only an older encoding of the
Component Model can declare, has `result => {named, [{Name, Desc}]}`. No
descriptor stands for it, so `call/4` cannot call such a function.

A binary that is not a component, or holds a type this runtime cannot read,
is `{error, Error}` with class `malformed`.
""".
-spec describe(binary() | prepared()) ->
          {ok, description()} | {error, wasm_error:error()}.
describe(Comp) ->
    wasm_error:capture(fun() -> {ok, describe_bytes(source(Comp))} end).

describe_bytes(Bin) ->
    case decode(Bin) of
        {ok, #{sec := Sec} = Decoded} ->
            Types = wasm_component_types:strict_type_space(Sec),
            Graph = describe_graph(Sec),
            Exports = case Decoded of
                          #{composed := true} -> composed_exports(Graph);
                          _ -> [export_entry(Name, FT)
                                || {Name, FT} <- wasm_component_link:
                                                     describe_exports(Graph,
                                                                      Types)]
                      end,
            Imports = wasm_component_types:imports(Sec, Types),
            ok = all_resolved(Exports, Imports),
            #{exports => Exports, imports => Imports};
        {error, Why} ->
            wasm_error:malformed(Why, decode_msg(Why), #{})
    end.

describe_graph(Sec) ->
    case wasm_component_link:parse(Sec) of
        {ok, Graph} -> Graph;
        {error, {truncated_section, Id}} ->
            wasm_error:malformed(truncated_section,
                                 decode_msg(truncated_section),
                                 #{section => Id})
    end.

decode_msg(not_wasm) -> <<"not a WebAssembly binary">>;
decode_msg(not_a_component) -> <<"a core module, not a component">>;
decode_msg(_) -> <<"a section is truncated">>.

-doc """
The component's top-level custom sections, in the order of the binary, as
`{Name, Payload}`, with each payload as the bytes hold it. Nothing is
instantiated and no section is interpreted.

```erlang
{ok, Sections} = wasm_component:custom_sections(Bin),
Producers = proplists:get_value(~"producers", Sections).
```

Which sections a component has depends on its toolchain. Checked with
wasm-tools 1.256.0: `wasm-tools component new` writes `producers` (the
tools that built it) and `component-name` (the names of its items), and no
`package-docs`. `package-docs`, the WIT doc comments, is written into an
encoded WIT package (`wasm-tools component wit wit/ --wasm`); its format is
`wit-component`'s, so read it with that. Only the top level is listed: a
custom section of a nested component or of a core module is part of that
component's or module's bytes.

Bytes that are not a component, a truncated section, or a section name that
is not valid UTF-8 give `{error, #{class := malformed}}`.
""".
-spec custom_sections(binary() | prepared()) ->
          {ok, [{binary(), binary()}]} | {error, wasm_error:error()}.
custom_sections(Comp) ->
    wasm_error:capture(
      fun() -> {ok, custom_sections_of(source(Comp))} end).

custom_sections_of(<<16#00, 16#61, 16#73, 16#6d, 16#0d, 16#00, 16#01, 16#00,
                     Rest/binary>>) ->
    case wasm_component_link:fold_sections(fun custom_section/3, [], Rest) of
        {ok, Rev} ->
            lists:reverse(Rev);
        {truncated, Id} ->
            wasm_error:malformed(truncated_section,
                                 decode_msg(truncated_section),
                                 #{section => Id})
    end;
custom_sections_of(<<16#00, 16#61, 16#73, 16#6d, _/binary>>) ->
    wasm_error:malformed(not_a_component, decode_msg(not_a_component), #{});
custom_sections_of(_) ->
    wasm_error:malformed(not_wasm, decode_msg(not_wasm), #{}).

%% A custom section is section 0: a name, then the payload up to its end.
custom_section(0, Content, Acc) ->
    [custom_name(Content) | Acc];
custom_section(_Id, _Content, Acc) ->
    Acc.

custom_name(Content) ->
    try wasm_component_types:plain_name(Content) of
        {Name, Payload} ->
            case unicode:characters_to_binary(Name, utf8, utf8) of
                Name -> {Name, Payload};
                _ -> bad_custom_section()
            end
    catch
        error:_ -> bad_custom_section()
    end.

bad_custom_section() ->
    wasm_error:malformed(malformed_custom_section,
                         <<"a custom section's name is malformed">>, #{}).

%% An export's name split into what it names. A resource's functions carry
%% the prefix the Component Model gives them.
export_entry(Name, #{params := Params, result := Result, async := Async}) ->
    {Iface, Item} = case binary:split(Name, <<"#">>) of
                        [I, F] -> {I, F};
                        [F] -> {none, F}
                    end,
    maps:merge(#{name => Name, interface => Iface, params => Params,
                 result => Result, async => Async},
               item_kind(Item)).

item_kind(<<"[constructor]", Res/binary>>) ->
    #{func => Res, kind => constructor, resource => Res};
item_kind(<<"[method]", Rest/binary>>) -> member(method, Rest);
item_kind(<<"[static]", Rest/binary>>) -> member(static, Rest);
item_kind(<<"[async method]", Rest/binary>>) -> member(method, Rest);
item_kind(<<"[async static]", Rest/binary>>) -> member(static, Rest);
item_kind(<<"[async]", Func/binary>>) -> #{func => Func, kind => func};
item_kind(Item) -> #{func => Item, kind => func}.

member(Kind, Rest) ->
    case binary:split(Rest, <<".">>) of
        [Res, Func] -> #{func => Func, kind => Kind, resource => Res};
        [_] -> #{func => Rest, kind => func}
    end.

%% A composed component exports functions and interfaces of the components
%% nested in it. The fold numbers instances and functions as
%% `compose_step/2' does, so each export names the nested component that
%% `call/4' dispatches it to, and that component describes it.
composed_exports(Graph) ->
    S0 = #{comps => #{}, n_comp => 0, insts => #{}, n_inst => 0,
           funcs => #{}, n_func => 0, out => []},
    #{out := Out} = S = lists:foldl(fun shape_step/2, S0, Graph),
    {Exports, _} = lists:foldl(fun(E, {Acc, Memo}) ->
                                       {Es, Memo1} = nested_exports(E, S, Memo),
                                       {[Es | Acc], Memo1}
                               end, {[], #{}}, lists:reverse(Out)),
    lists:append(lists:reverse(Exports)).

shape_step({component_def, Bytes}, #{comps := Comps, n_comp := N} = S) ->
    S#{comps => Comps#{N => Bytes}, n_comp => N + 1};
shape_step({comp_import_instance, _}, #{n_inst := N} = S) ->
    S#{n_inst => N + 1};
shape_step({comp_import_func, _}, #{n_func := N} = S) ->
    S#{n_func => N + 1};
shape_step({comp_instance_alias, Src, Name},
           #{insts := Insts, n_inst := N} = S) ->
    S#{insts => Insts#{N => {iface_ref, Src, Name}}, n_inst => N + 1};
shape_step({comp_instantiate, CompIdx, _Args},
           #{insts := Insts, n_inst := N} = S) ->
    S#{insts => Insts#{N => {comp, CompIdx}}, n_inst => N + 1};
shape_step({comp_func_alias, InstIdx, Name},
           #{funcs := Funcs, n_func := N} = S) ->
    S#{funcs => Funcs#{N => {InstIdx, Name}}, n_func => N + 1};
shape_step({comp_export, Name, 1, Idx},
           #{funcs := Funcs, n_func := N, out := Out} = S) ->
    case maps:find(Idx, Funcs) of
        {ok, Target} -> S#{out => [{func, Name, Target} | Out],
                           funcs => Funcs#{N => Target}, n_func => N + 1};
        error -> S#{n_func => N + 1}
    end;
shape_step({comp_export, Name, 5, Idx}, #{insts := Insts, out := Out} = S) ->
    case maps:find(Idx, Insts) of
        {ok, {iface_ref, Src, Prov}} ->
            S#{out => [{iface, Name, Src, Prov} | Out]};
        _ -> S
    end;
shape_step(_Other, S) ->
    S.

%% The described exports of the nested component `InstIdx' instantiates,
%% each nested component described once.
nested_exports({func, Name, {InstIdx, Func}}, S, Memo) ->
    {Sub, Memo1} = nested(InstIdx, S, Memo),
    {[export_entry(Name, E) || #{name := N} = E <- Sub, N =:= Func], Memo1};
nested_exports({iface, Name, InstIdx, Prov}, S, Memo) ->
    {Sub, Memo1} = nested(InstIdx, S, Memo),
    {[export_entry(<<Name/binary, "#", Item/binary>>, E)
      || #{interface := I, name := N} = E <- Sub, I =:= Prov,
         [_, Item] <- [binary:split(N, <<"#">>)]], Memo1};
nested_exports(_Other, _S, Memo) ->
    {[], Memo}.

nested(InstIdx, #{insts := Insts, comps := Comps}, Memo) ->
    case maps:get(InstIdx, Insts, undefined) of
        {comp, CompIdx} ->
            case Memo of
                #{CompIdx := Exports} ->
                    {Exports, Memo};
                _ ->
                    #{exports := Exports} =
                        describe_bytes(maps:get(CompIdx, Comps)),
                    {Exports, Memo#{CompIdx => Exports}}
            end;
        _ ->
            %% An export an imported interface backs: nothing here runs it.
            {[], Memo}
    end.

%% Every descriptor `describe/1' answers is one `call/4' takes: a type
%% reference left unresolved is a type this runtime did not read.
all_resolved(Exports, Imports) ->
    Named = [{export, N, P, R} || #{name := N, params := P, result := R}
                                      <- Exports]
        ++ [{import, N, P, R} || #{name := N, funcs := Fs} <- Imports,
                                 #{params := P, result := R} <- Fs],
    case [{Where, N} || {Where, N, P, R} <- Named,
                        lists:any(fun has_typeref/1,
                                  [R | [D || {_, D} <- P]])] of
        [] -> ok;
        [{Where, N} | _] ->
            wasm_error:malformed(unsupported_type,
                                 <<"a type this runtime cannot read">>,
                                 #{Where => N})
    end.

has_typeref({typeref, _}) -> true;
has_typeref({named, Named}) -> any_typeref(Named);
has_typeref({record, Fs}) -> any_typeref(Fs);
has_typeref({variant, Cs}) -> any_typeref(Cs);
has_typeref({tuple, Ds}) -> lists:any(fun has_typeref/1, Ds);
has_typeref({result, Ok, Err}) -> has_typeref(Ok) orelse has_typeref(Err);
has_typeref({map, K, V}) -> has_typeref(K) orelse has_typeref(V);
has_typeref({Wrap, D}) when Wrap =:= list; Wrap =:= option; Wrap =:= stream;
                            Wrap =:= future -> has_typeref(D);
has_typeref(_) -> false.

any_typeref(Named) -> lists:any(fun({_, D}) -> has_typeref(D) end, Named).

%%% ----------------------------------------------------------- instantiate ---

-doc "Decode and instantiate a component, wiring any resource intrinsics.".
-spec instantiate(binary()) -> {ok, instance()} | {error, term()}.
instantiate(Bin) ->
    instantiate(Bin, #{}).

-doc """
Instantiate a component, providing host functions for the interfaces it imports.

`Imports` is a map keyed `{InterfaceName, FieldName}` (e.g.
`{~"example:host/clock", ~"now"}`) to a `fun(Ctx, Args)` host function, the way
the host supplies a WASI 0.2 world. It is merged over the resource intrinsics the
component needs, so a component that both imports an interface and exports a
resource gets both.

You do not need the `wasm` application started. When it runs, each core module
is loaded through its module cache, so the same bytes compile once per node and
are shared; when it does not, they are compiled inline, as `wasm:compile/1`
does.
""".
-spec instantiate(binary() | prepared(), #{{binary(), binary()} => function()}) ->
          {ok, instance()} | {error, term()}.
instantiate(Bin, Imports) ->
    instantiate(Bin, Imports, #{}).

-doc """
As `instantiate/2`, passing `Limits` (memory and fuel bounds) to the inner core
instance, so a component honours the same limits a core module does. This is what
the worker uses per request.

`loader` picks how core modules are built: `load` through the module cache
(rate-limited, and it needs the `wasm` application), or `compile` inline. Left
out, it is `load` while the cache runs and `compile` when it does not.

Three more keys are read here and not passed to the cores:

- `resource_limit`: how many host resource handles may be live at once in
  the calling process, and how many subtasks an async task of this instance
  may have waiting. Past it, `host_new/2` traps with
  `resource_limit_reached`. `infinity` when left out; each instantiation
  sets it again for the whole process.
- `resource_closer`: a `fun(Resource)` that closes the host resource behind
  a handle the guest drops, at the drop rather than at `destroy/2`.
- `resource_predrop`: a `fun(Handle)` called before that drop; answering
  `{trap, Reason}` refuses it.

`resource_closer` and `resource_predrop` are used when the cores are wired
by `wasm_component_link`: a guest's `canon resource.drop` of a resource type
the component does not define calls them. On the single-core path that drop
is the host import of the same name. Everything else in the map goes to each
core as its options, flat, as `wasm:instantiate/3` takes them.
""".
-spec instantiate(binary() | prepared(), #{{binary(), binary()} => function()}, map()) ->
          {ok, instance()} | {error, term()}.
instantiate(Bin, Imports, Opts0) ->
    %% `loader => compile` builds an inline module with `wasm:compile` instead of
    %% `wasm:load`, whose node cache is rate-limited to 50/s; a runner that
    %% instantiates many single-use components (the wasi-testsuite) needs it to
    %% avoid `load_rate_exceeded`. With no loader given, the cache is used while
    %% it runs and the module is compiled inline when it does not (the `wasm`
    %% application is not started), as `wasm:compile/1` needs no application. An
    %% unresolved import is a link-time error, never a trap-if-called
    %% placeholder. Everything else in Opts is instance limits.
    Opts = Opts0#{loader => maps:get(loader, Opts0, default_loader())},
    Limits = maps:without([loader, resource_closer, resource_predrop,
                           resource_limit], Opts),
    %% Cap the live host resources for this run, if the caller set one.
    put(?HOST_LIMIT, maps:get(resource_limit, Opts, infinity)),
    %% Decode and the graph parsers match bytes strictly and signal by throwing;
    %% capture turns a malformed component into a value here, the same boundary the
    %% core decoder uses, while letting an in-flight guest exception pass through.
    wasm_error:capture(
      fun() ->
          case Bin of
              {prepared, #{decoded := Decoded, pre := Pre}} ->
                  instantiate_decoded(Decoded#{pre => Pre}, Imports, Opts, Limits);
              _ ->
                  case decode(Bin) of
                      {ok, Decoded} ->
                          instantiate_decoded(Decoded, Imports, Opts, Limits);
                      {error, _} = E ->
                          E
                  end
          end
      end).

%% The node module cache when it runs, inline compilation otherwise.
default_loader() ->
    case whereis(wasm_module_cache) of
        undefined -> compile;
        _Pid      -> load
    end.

instantiate_decoded(#{composed := true} = Decoded, Imports, Opts, _Limits) ->
    with_recipe(instantiate_composed(Decoded, Imports, Opts), Decoded, Opts);
instantiate_decoded(#{core := Core, sec := Sec} = Decoded, Imports, Opts, Limits) ->
    %% Reject a component whose `canon lift` declares a type its core function cannot
    %% have (the Canonical ABI derives the core signature from the declared component
    %% type) before any core is built or its start function runs.
    case pre(valid, Decoded,
             fun() -> wasm_component_link:validate_lifts(Sec, maps:get(cores, Decoded, [Core])) end) of
        {error, _} = Invalid -> Invalid;
        ok -> instantiate_valid(Decoded, Imports, Opts, Limits)
    end.

instantiate_valid(#{core := Core, exports := Exports, sec := Sec} = Decoded,
                  Imports, Opts, Limits) ->
    Loader = maps:get(loader, Opts, load),
    #{simple := UseSimple, host := Resolved, entry_imports := EntryImports,
      intrinsics := Intrinsics, res := Res} = entry_path(Decoded, Imports),
    %% An async host import is bound here as the linker binds it, so a
    %% component that never reaches the linker can call one too.
    Host = maps:map(fun(_Key, P) -> provider(P) end, Resolved),
    %% The export map lets `call/4` reach a core function whose name differs from the
    %% component export name; where they coincide it is the identity and the same-name
    %% fallback in `call/4` covers exports it does not resolve.
    ExportMap = pre(export_map, Decoded, fun() -> wasm_component_link:export_map(Sec) end),
    %% This instance's own resource handle table (see wasm_resources). It is
    %% current while the cores are built, so a start function that mints a
    %% handle mints it here; guest calls run with it current, and destroy frees
    %% it.
    ResId = wasm_resources:new_instance(),
    Result = wasm_resources:with_instance(
               ResId,
               fun() ->
                   case UseSimple of
                       true  -> start(Loader, Core, Host, Limits, Exports, []);
                       false -> link_in(Decoded, Imports, Opts)
                   end
               end),
    %% Each export's string encoding (only the non-UTF-8 ones are recorded) and its
    %% declared realloc/post-return, so `call/4` marshals strings and allocates/cleans up
    %% the way the component's canon lift asks, rather than by name.
    StrEnc = pre(str_enc, Decoded, fun() -> wasm_component_link:export_encodings(Sec) end),
    Bindings = pre(bindings, Decoded, fun() -> wasm_component_link:export_bindings(Sec) end),
    Async = pre(async_builtins, Decoded, fun() -> async_builtins(Sec) end),
    %% On the single-core path every import the host set answers comes from
    %% outside the component, but for the resource intrinsics it defines.
    Result1 = case {UseSimple, Result} of
                  {true, {ok, I}} ->
                      {ok, I#{externals => [[{K, K} || K <- EntryImports,
                                                      not maps:is_key(K, Intrinsics)]]}};
                  _ -> Result
              end,
    with_recipe(with_export_map(Result1, ExportMap, StrEnc, Bindings, ResId, Res, Async),
                Decoded, Opts, #{path => path(UseSimple)}).

%% Which cores a component builds for these imports: the entry core alone, or
%% every core through the linker. Imports the host set does not cover are wired
%% from other cores of this component (the linker). A multi-core component
%% whose entry is self-sufficient still takes the linker when an exported lift
%% names a core other than the largest, so every core is built and the export
%% reaches the core its lift names rather than the largest by size. A lone
%% core, or one whose exports all resolve on the entry, stays on the
%% single-core path unchanged.
%%
%% Names only: nothing is built and no import is called, so an image's path can
%% be compared with the one a set of imports would choose.
entry_path(#{core := Core, sec := Sec} = Decoded, Imports) ->
    EntryIdx = maps:get(entry_idx, Decoded, 0),
    %% What the resource built-ins and the host boundary check handles by: each
    %% export's real signature, the types this component defines, and the type
    %% of each built-in the entry core imports.
    Res = pre(res, Decoded,
              fun() -> wasm_component_link:resource_info(Sec, EntryIdx) end),
    EntryImports = pre(entry_imports, Decoded,
                       fun() -> wasm_component_link:core_imports(Core) end),
    Intrinsics = resource_imports(EntryImports, Res),
    Host = resolve_imports(EntryImports, Imports, Intrinsics,
                           implemented(Decoded)),
    Leftovers = [K || K <- EntryImports, not maps:is_key(K, Host)],
    Simple = Leftovers =:= []
        andalso pre(on_entry, Decoded, fun() -> on_entry(Decoded) end),
    #{simple => Simple, host => Host, entry_imports => EntryImports,
      intrinsics => Intrinsics, res => Res, leftovers => Leftovers}.

path(true) -> single;
path(false) -> linked.

%% A snapshotable instance keeps what it was built from, so that an image of it
%% can build it again: the decoded component, with what `prepare/1' derived,
%% the options that are not functions (a closer is given again), and for a
%% component, the path its cores were built on.
with_recipe(Result, Decoded, Opts) ->
    with_recipe(Result, Decoded, Opts, #{}).

with_recipe({ok, #{} = Inst}, Decoded, #{snapshotable := true} = Opts, More) ->
    {ok, Inst#{recipe => More#{decoded => Decoded,
                               opts => maps:filter(
                                         fun(_K, V) -> not is_function(V) end,
                                         Opts)}}};
with_recipe(Result, _Decoded, _Opts, _More) ->
    Result.

%% Whether the component binds any async built-in: only then does a
%% synchronous call set up what those built-ins read. A section the linker
%% cannot read, which a component on the single-core path may have, counts as
%% yes.
async_builtins(Sec) ->
    case wasm_error:capture(fun() -> wasm_component_link:parse(Sec) end) of
        {ok, Graph} -> lists:keymember(canon_async, 1, Graph);
        {error, _} -> true
    end.

with_export_map({ok, Inst}, ExportMap, StrEnc, Bindings, ResId, Res, Async) ->
    #{sigs := Sigs, defined := Defined, dtors := Dtors} = Res,
    {ok, Inst#{export_map => ExportMap, str_enc => StrEnc, async_builtins => Async,
               export_bindings => Bindings, res_id => ResId,
               res_sigs => maps:map(fun(_Name, S) -> handles_only(S) end, Sigs),
               res_defined => Defined, res_dtors => Dtors}};
with_export_map(Other, _ExportMap, _StrEnc, _Bindings, ResId, _Res, _Async) ->
    wasm_resources:destroy_instance(ResId),
    Other.

%% The core function that implements a component export. A core export of the same
%% name is used directly, so a working component is never affected; only when the
%% export name is not a core export is the export map consulted for the renamed core
%% function, with the same name as the last fallback.
resolve_export(#{core := Inst} = I, Export) ->
    case maps:is_key(Export, wasm:exports(Inst)) of
        true  -> Export;
        false -> maps:get(Export, maps:get(export_map, I, #{}), Export)
    end.

%% The entry core imports something the host set does not cover (another core's
%% export). Interpret the whole core-instance graph: `wasm_component_link:link/4`
%% builds every core, wiring core-to-core imports and binding lowered WASI imports
%% to the host set, and returns the entry instance plus every built core.
link_in(#{sec := Sec, entry_idx := EntryIdx, exports := Exports} = Decoded, Imports, Opts) ->
    Implemented = implemented(Decoded),
    Resolve = fun(Imps) ->
                  resolve_imports(Imps, Imports, resource_imports(Imps, #{}),
                                  Implemented)
              end,
    LinkOpts0 = Opts#{drop_fun => drop_fun(Opts),
                      resource_dtors => pre(dtors, Decoded,
                                            fun() -> wasm_component_types:resource_dtors(Sec) end)},
    case pre(graph, Decoded, fun() -> wasm_component_link:parse(Sec) end) of
        {error, _} = E ->
            E;
        Parsed ->
            Graph = case Parsed of {ok, G} -> G; G -> G end,
            LinkOpts = case pre(types, Decoded, fun() -> link_types(Graph, Sec) end) of
                           none -> LinkOpts0;
                           Types -> LinkOpts0#{types => Types}
                       end,
            _ = wasm_async:take_owner_keys(),
            Linked = wasm_component_link:link(Graph, EntryIdx, Resolve, LinkOpts),
            %% The host functions kept for the instance's threads go when it
            %% does (`destroy/2').
            OwnerKeys = wasm_async:take_owner_keys(),
            case Linked of
                {ok, #{core := Inst, cores := Cores, export_targets := Targets,
                       async_targets := Async, externals := Externals}} ->
                    {ok, #{core => Inst, exports => Exports, cores => Cores,
                           externals => Externals, owner_keys => OwnerKeys,
                           export_targets => Targets, async_targets => Async}};
                {error, _} = E ->
                    ok = wasm_async:forget_owner_funs(OwnerKeys),
                    E
            end
    end.

%%% ----------------------------------------------------------- composition ---

%% A composed component (nested component definitions instantiated and their exports
%% wired together, as `wac` produces) has no top-level core. Instantiate each nested
%% component recursively and build an instance whose exports dispatch to the
%% sub-instance that provides them. A nested component's `comp_instantiate`
%% arguments wire a sibling's export into its imports (`bridge_imports/3`).
instantiate_composed(#{sec := Sec, exports := Exports}, Imports, Opts) ->
    case wasm_component_link:parse(Sec) of
        {ok, Graph} ->
            S0 = #{comps => #{}, n_comp => 0, insts => #{}, n_inst => 0,
                   funcs => #{}, n_func => 0, dispatch => #{}, bridged => #{},
                   imports => Imports, opts => Opts},
            #{insts := Insts, dispatch := Dispatch, bridged := Bridged} =
                lists:foldl(fun compose_step/2, S0, Graph),
            Cores = lists:append([cores_of(Sub)
                                  || {instance, Sub} <- maps:values(Insts)]),
            {ok, #{composed => true, exports => Exports, insts => Insts,
                   dispatch => Dispatch, cores => Cores, bridged => Bridged}};
        {error, _} = E ->
            E
    end.

%% Fold one graph item into the composition state. The component-instance index space
%% (`insts`) holds either a real instantiated sub-instance (`{instance, Sub}`) or a
%% reference to another instance's interface export (`{iface_ref, Src, Name}`, from an
%% instance-sort alias), the way the linker maintains the core index spaces.
compose_step({component_def, Bytes}, #{comps := Comps, n_comp := N} = S) ->
    S#{comps => Comps#{N => Bytes}, n_comp => N + 1};
%% An imported instance (an interface the composed component itself imports, e.g. WASI)
%% occupies a slot in the component-instance index space, so the indices that
%% instantiate/alias arguments reference stay aligned. It is host-provided, not a sibling
%% to bridge, so it is recorded as an import reference and otherwise left alone.
compose_step({comp_import_instance, Name}, #{insts := Insts, n_inst := N} = S) ->
    S#{insts => Insts#{N => {import_iface, Name}}, n_inst => N + 1};
%% An imported function likewise takes its slot in the function index space.
compose_step({comp_import_func, Name}, #{funcs := Funcs, n_func := N} = S) ->
    S#{funcs => Funcs#{N => {import_func, Name}}, n_func => N + 1};
compose_step({comp_instance_alias, SrcInst, Name},
             #{insts := Insts, n_inst := N} = S) ->
    S#{insts => Insts#{N => {iface_ref, SrcInst, Name}}, n_inst => N + 1};
compose_step({comp_instantiate, CompIdx, Args},
             #{comps := Comps, insts := Insts, n_inst := N, funcs := Funcs,
               imports := Imports, opts := Opts} = S) ->
    Bytes = maps:get(CompIdx, Comps),
    %% Wire the arguments (a sibling instance's interface or function feeding
    %% this one's import) as host bridges, over any host imports the
    %% composition itself was given.
    Bridges = bridge_imports(Args, Bytes, Insts, Funcs),
    Bridged = maps:merge(Imports, Bridges),
    %% `sub_builder' builds a nested component otherwise, as a restore does.
    Build = maps:get(sub_builder, Opts, fun(_N, B, I, O) -> instantiate(B, I, O) end),
    case Build(N, Bytes, Bridged, maps:without([sub_builder], Opts)) of
        {ok, Sub} ->
            %% Which of its imports a sibling provides: those are internal to
            %% the composition, as a snapshot of it needs to know.
            Within = [host_key(Iface) || {Iface, _} <- maps:keys(Bridges)],
            S#{insts => Insts#{N => {instance, Sub}}, n_inst => N + 1,
               bridged => (maps:get(bridged, S))#{N => Within}};
        {error, E} ->
            wasm_error:link_error(nested_component_failed,
                                  <<"a nested component did not instantiate">>,
                                  #{component => CompIdx, error => E})
    end;
compose_step({comp_func_alias, InstIdx, Name}, #{funcs := Funcs, n_func := N} = S) ->
    S#{funcs => Funcs#{N => {InstIdx, Name}}, n_func => N + 1};
%% A func export (component sort 1) names a component func; map the export name to the
%% instance export that func resolves to.
compose_step({comp_export, Name, 1, Idx},
             #{funcs := Funcs, n_func := N, dispatch := D} = S) ->
    %% The export is also a new func index, for the same function.
    case maps:find(Idx, Funcs) of
        {ok, Target} -> S#{dispatch => D#{Name => Target},
                           funcs => Funcs#{N => Target}, n_func => N + 1};
        error        -> S#{n_func => N + 1}
    end;
%% An instance export (sort 5) re-exports a nested component's interface: its
%% functions, named `<interface>#<func>', dispatch to that component's own.
compose_step({comp_export, Name, 5, Idx}, #{insts := Insts, dispatch := D} = S) ->
    case maps:find(Idx, Insts) of
        {ok, {iface_ref, SrcInst, ProvExport}} ->
            S#{dispatch => D#{{iface, Name} => {SrcInst, ProvExport}}};
        _ -> S
    end;
compose_step(_Other, S) ->
    S.

%%% -------------------------------------------- bridges between components ---

%% The host imports a nested component needs from its instantiate arguments. For each
%% argument that binds one of the component's imported interfaces to another instance's
%% interface export, build a bridge for every function that interface declares: a host
%% function that lifts the caller's arguments to terms, calls the providing sub-instance's
%% export, and lowers the result. Values cross as Erlang terms and each side uses its own
%% memory, so a cross-component call is two ordinary component calls back to back. The
%% function signatures come from the component's own type section (`wasm_component_types`).
%% An argument that binds an imported function to a sibling's exported function
%% is one such bridge, keyed as a bare function import is.
bridge_imports(Args, Bytes, Insts, CompFuncs) ->
    <<_:8/binary, Sec/binary>> = Bytes,
    Ifaces = case wasm_component_types:import_interfaces(Sec) of
                 {ok, Map}  -> Map;
                 {error, _} -> #{}
             end,
    lists:foldl(
      fun({ArgName, 1, Idx}, Acc) ->  % sort 1, a function
              case {maps:get(Idx, CompFuncs, undefined), Ifaces} of
                  {{SrcInst, ExportName}, #{ArgName := #{ArgName := Sig}}}
                    when is_integer(SrcInst) ->
                      {instance, Provider} = maps:get(SrcInst, Insts),
                      Acc#{{ArgName, ArgName} =>
                               bridge_any(Provider, ExportName, Sig)};
                  _ ->
                      Acc
              end;
         ({ArgName, _Sort, Idx}, Acc) ->
          case maps:get(Idx, Insts, undefined) of
              {iface_ref, SrcInst, ProvExport} ->
                  {instance, Provider} = maps:get(SrcInst, Insts),
                  Funcs = maps:get(ArgName, Ifaces, #{}),
                  maps:fold(
                    fun(FuncName, Sig, A) ->
                        %% The provider exposes an interface function under the
                        %% interface-qualified core export name `<interface>#<func>`.
                        Target = <<ProvExport/binary, "#", FuncName/binary>>,
                        %% Keyed as the host map is, so a versioned
                        %% interface finds it as a host import would.
                        A#{{host_key(ArgName), FuncName} =>
                               bridge_any(Provider, Target, Sig)}
                    end, Acc, Funcs);
              _ ->
                  Acc
          end
      end, #{}, Args).

%% One cross-component call, as a host function the consumer's core imports. This
%% function runs in the consumer's instance context; `call/4` switches to the
%% provider for the call and back. Each instance keeps its own handle table, so
%% a handle is translated as it crosses. An own the provider returns stays in
%% the provider's table, held from outside it, and the consumer gets a handle of
%% its own that stands for it. Passing that handle back (a borrow, or an own)
%% gives the provider its own handle, which `call/4` checks against the
%% provider's table like any host-held one. The consumer dropping it releases it
%% in the provider and runs the provider's destructor. So a resource is usable
%% only by the side that holds it, and using it after it was handed away or
%% dropped traps.
bridge(Provider, FuncName, {Params, Result} = Sig) ->
    ProviderId = maps:get(res_id, Provider, undefined),
    import_fun(Sig,
               fun(Terms) ->
                   Args = to_provider(Params, Terms, ProviderId),
                   case call(Provider, FuncName, Sig, Args) of
                       {ok, Value} ->
                           from_provider(Result, Value, Provider, ProviderId);
                       {error, _} = E ->
                           throw({wasm_bridge_failed, FuncName, E})
                   end
               end).

%% A provider export lifted async is called as one: the consumer lowers its
%% import async, and the call is a subtask.
bridge_any(Provider, FuncName, Sig) ->
    case async_entry(Provider, FuncName) of
        {ok, _, _, _} -> bridge_async(Provider, FuncName, Sig);
        error -> bridge(Provider, FuncName, Sig)
    end.

%% One cross-component async call. The provider's task starts in the caller's
%% frame (`wasm_async:nested/1'), so the streams and futures the two pass each
%% other are the same ends, and runs until it resolves: a handler returns its
%% response, then writes the body as a task of the frame, which the caller's
%% reads run. The call completes with what it resolved to. A provider that
%% waits before it resolves waits inside the caller's call.
bridge_async(Provider, FuncName, {Params, Result} = Sig) ->
    ProviderId = maps:get(res_id, Provider, undefined),
    {async_import, Sig,
     fun(Terms) ->
             Args = [as_end(P, A)
                     || {P, A} <- lists:zip(Params,
                                            to_provider(Params, Terms, ProviderId))],
             Finish = fun(Value) ->
                              from_provider(Result, Value, Provider, ProviderId)
                      end,
             case wasm_async:nested(
                    fun() -> start_nested(Provider, FuncName, Sig, Args) end) of
                 {ok, Value} ->
                     {returned, from_provider(Result, Value, Provider, ProviderId)};
                 {pending_task, Id} ->
                     {pending_task, Id, Finish};
                 {busy, Comp} ->
                     {pending_start, Comp,
                      fun() ->
                              wasm_async:nested(
                                fun() -> start_nested(Provider, FuncName, Sig, Args) end)
                      end, Finish};
                 {error, _} = E ->
                     throw({wasm_bridge_failed, FuncName, E})
             end
     end}.

%% A stream or future the caller passes is its end, handed over as it is.
as_end({Kind, _}, H) when Kind =:= stream; Kind =:= future -> {'end', H};
as_end(_Desc, Term) -> Term.

start_nested(#{composed := true} = I, Export, Sig, Args) ->
    composed(I, Export,
             fun(Sub, SubExport) -> start_nested(Sub, SubExport, Sig, Args) end);
start_nested(I, Export, Sig, Args) ->
    wasm_error:capture(
      fun() -> do_call_async(I, Export, Sig, Args, #{mode => nested}, nested) end).

%% A consumer handle that stands for one of this provider's resources becomes
%% the provider's handle; an own leaves the consumer's table as it goes.
%% Anything else passes through.
to_provider(_Params, Terms, undefined) ->
    Terms;
to_provider(Params, Terms, ProviderId) when length(Params) =:= length(Terms) ->
    Fun = fun(Kind, _Rt, H) ->
              case wasm_resources:lookup(H) of
                  {ok, {imported, {remote, ProviderId, Hp, _Release}}} ->
                      ok = moved(Kind, H),
                      Hp;
                  _ ->
                      H
              end
          end,
    [walk(P, T, Fun) || {P, T} <- lists:zip(Params, Terms)];
to_provider(_Params, Terms, _ProviderId) ->
    Terms.

%% An own goes with the call: the consumer no longer holds it. A borrow stays.
moved(own, H)     -> wasm_resources:take(H);
moved(borrow, _H) -> ok.

%% An own the provider returned, held there from outside, gets a consumer handle
%% that stands for it.
from_provider(none, Value, _Provider, _ProviderId) ->
    Value;
from_provider(_Result, Value, _Provider, undefined) ->
    Value;
from_provider(Result, Value, Provider, ProviderId) ->
    Fun = fun(own, _Rt, Hp) ->
                  case wasm_resources:host_lookup(ProviderId, Hp) of
                      {ok, _} ->
                          Release = fun() -> release(Provider, Hp) end,
                          wasm_resources:new(imported,
                                             {remote, ProviderId, Hp, Release});
                      error ->
                          Hp
                  end;
             (borrow, _Rt, H) ->
                  H
          end,
    walk(Result, Value, Fun).

%% The consumer dropped its handle: drop the provider's, running the provider's
%% destructor for it when one is known. Never raises into the consumer's drop.
release(#{res_id := Id} = Provider, Hp) ->
    Dtors = maps:get(res_dtors, Provider, #{}),
    case wasm_resources:host_lookup(Id, Hp) of
        {ok, {Rt, _Rep}} ->
            case [D || {D, T} <- maps:to_list(Dtors), T =:= Rt] of
                [Dtor | _] ->
                    _ = drop_resource(Provider, Dtor, Hp);
                [] ->
                    _ = wasm_error:capture(
                          fun() -> wasm_resources:host_drop(Id, Rt, Hp) end)
            end,
            ok;
        error ->
            ok
    end.

%%% ---------------------------------------------- drops and the entry core ---

%% The drop function `canon resource.drop` runs, returning `ok` or `{trap, Reason}`.
%% A caller that owns OS resources supplies `resource_closer` (the same closer
%% `destroy/2` uses); a dropped host resource is closed and its handle forgotten at
%% once, so it does not leak until destroy. `resource_predrop` may veto a drop with a
%% trap (a resource that still has a live borrow may not be dropped). A handle that is
%% not a host resource (a guest identity handle) is left alone; with no closer, drop
%% stays a no-op.
drop_fun(Opts) ->
    Closer = maps:get(resource_closer, Opts, fun(_R) -> ok end),
    PreDrop = maps:get(resource_predrop, Opts, fun(_H) -> ok end),
    fun(Handle) ->
        case PreDrop(Handle) of
            {trap, _} = Trap ->
                Trap;
            _ ->
                case host_get(Handle) of
                    {ok, Resource} -> _ = Closer(Resource), _ = host_drop(Handle), ok;
                    error          -> ok
                end
        end
    end.

start(Loader, Core, Imports, Limits0, Exports, Extra) ->
    Build = maps:get(core_builder, Limits0, fun(_N, M, I, L) -> wasm:instantiate(M, I, L) end),
    Limits = maps:without([core_builder], Limits0),
    case wasm_component_link:load_core(Loader, Core) of
        {ok, Mod} ->
            case Build(0, Mod, Imports, Limits) of
                {ok, Inst} ->
                    {ok, #{core => Inst, exports => Exports,
                           cores => [Inst | Extra]}};
                {error, _} = E ->
                    E
            end;
        {error, _} = E ->
            E
    end.

%%% ----------------------------------------------------------- build paths ---

-doc """
What `instantiate/3` would build `Component` on with `Imports`: `single` when
the entry core alone is built, `linked` when every core is, and for a
composition, the same for each nested component by its place in the
composition, judged with the imports its siblings give it.

Reads names only: no core is built and no import is called. An image records
the paths it was captured on, so this says whether a set of imports would
build what the image holds.
""".
-spec instantiation_paths(binary() | prepared(), map()) ->
          {ok, paths()} | {error, term()}.
instantiation_paths(Component, Imports) ->
    wasm_error:capture(
      fun() ->
              case prepare(Component) of
                  {ok, {prepared, #{decoded := Decoded, pre := Pre}}} ->
                      paths_of(Decoded#{pre => Pre}, Imports);
                  {error, _} = E ->
                      E
              end
      end).

%% A composition is walked as `instantiate_composed/3' walks it, each nested
%% component standing in for itself by its paths, so its siblings are judged
%% with the names it would give them.
paths_of(#{composed := true} = Decoded, Imports) ->
    Judge = fun(_N, Bytes, Bridged, _O) ->
                    case decode(Bytes) of
                        {ok, D} ->
                            case paths_of(D, Bridged) of
                                {ok, P} -> {ok, #{composed => true, cores => [],
                                                  paths => P}};
                                {error, _} = E -> E
                            end;
                        {error, _} = E ->
                            E
                    end
            end,
    case instantiate_composed(Decoded, Imports, #{sub_builder => Judge}) of
        {ok, #{insts := Insts}} ->
            {ok, maps:from_list([{N, P} || N := {instance, #{paths := P}}
                                               <- Insts])};
        {error, _} = E ->
            E
    end;
paths_of(Decoded, Imports) ->
    {ok, path(maps:get(simple, entry_path(Decoded, Imports)))}.

-doc """
The paths an image's cores were built on, in the shape `instantiation_paths/2`
answers, so the two can be compared.
""".
-spec image_paths(image()) -> paths().
image_paths(#{component_image := ?MODULE, tree := Tree}) ->
    tree_paths(Tree).

tree_paths({composed, _R, Trees}) ->
    maps:map(fun(_N, T) -> tree_paths(T) end, Trees);
tree_paths({component, #{path := Path}, _Parts, _Guest}) ->
    Path.

%% The module index of each core a path builds, in the order it builds them,
%% which is the order an image's parts are in: the entry core alone, or each
%% core the graph instantiates, a synthetic instance of exports skipped.
build_order(Decoded, single) ->
    {ok, [maps:get(entry_idx, Decoded, 0)]};
build_order(Decoded, linked) ->
    case graph(Decoded) of
        {ok, Graph} ->
            {ok, [M || {core_instance, {instantiate, M, _Args}} <- Graph]};
        {error, _} = E ->
            E
    end.

graph(#{sec := Sec} = Decoded) ->
    case pre(graph, Decoded, fun() -> wasm_component_link:parse(Sec) end) of
        {ok, G} -> {ok, G};
        {error, _} = E -> E;
        G -> {ok, G}
    end.

%%% ------------------------------------------------------------ snapshots ---

-doc """
Capture a component instance made with `snapshotable => true`, after it is
initialised, so that each later instance can start from that point with
`restore/3` instead of being instantiated and initialised again.

Every core is captured, together and under their leases: what each defines,
not what it imports from a sibling, which the link wires again at restore.
The image keeps what the component was built from, so a restore replays the
same link.

`Opts`:

- `snapshot_hooks`: `#{Interface => stateless}`, one entry for each
  interface the component imports from outside itself. **Silence means no**,
  as for a core snapshot: an import nobody declared refuses the capture,
  because only its author knows whether it keeps state of its own.
- `version`, `compatibility_key`: as `wasm:snapshot/2`.

Refused when the instance holds what an image cannot: a task frame with work
in it, a thread, a host resource, a resource of its own.
""".
-spec snapshot(instance(), map()) -> {ok, image()} | {error, term()}.
snapshot(#{recipe := _} = I, Opts) ->
    wasm_error:capture(fun() -> snapshot_1(I, Opts) end);
snapshot(_I, _Opts) ->
    snapshot_refused(not_snapshotable,
                     ~"instantiate with `snapshotable => true` to capture", #{}).

snapshot_1(I, Opts) ->
    Hooks = maps:from_list([{host_key(K), V}
                            || {K, V} <- maps:to_list(maps:get(snapshot_hooks, Opts, #{}))]),
    Checks = [fun() -> lists:foldl(fun(Id, ok) -> quiet(Id); (_, E) -> E end, ok, res_ids(I)) end,
              fun() -> imports_declared(I, Hooks) end],
    case lists:foldl(fun(_C, {error, _} = E) -> E; (C, ok) -> C() end, ok, Checks) of
        {error, _} = E -> E;
        ok ->
            case host_entries() of
                {error, _} = E -> E;
                {ok, HostEntries} ->
                    %% The counters as they are, not rebuilt from what is live:
                    %% a handle dropped before the capture is never given again.
                    Counters = #{host => HostEntries, host_next => host_next(),
                                 async_next => wasm_async:handle_counter()},
                    with_leases(cores_of(I), [],
                                fun() -> captured_tree(I, Counters, Opts) end)
            end
    end.

host_next() -> case get(?HOST_NEXT) of undefined -> 1; N -> N end.

quiet(ResId) ->
    case wasm_async:quiet(ResId) of
        ok -> ok;
        {error, Kind} -> snapshot_refused(Kind, ~"the instance is not quiet", #{})
    end.

%% The host entries an image keeps: each with an origin, in the state it was
%% made in. A file, a socket, an opened subdirectory has no origin; a stream
%% a permit was granted on, or that was read or closed, has changed.
host_entries() ->
    host_entries(lists:sort(maps:to_list(host_table())), []).

host_entries([], Acc) ->
    {ok, lists:reverse(Acc)};
host_entries([{H, {Tag, State}} | Rest], Acc) ->
    case get(?HOST_ORIGIN(H)) of
        {Origin, State} -> host_entries(Rest, [{H, Tag, Origin} | Acc]);
        undefined ->
            snapshot_refused(host_resource_not_snapshottable,
                             ~"a host resource cannot be captured",
                             #{tag => Tag, reason => no_origin});
        {_Origin, _Then} ->
            snapshot_refused(host_resource_not_snapshottable,
                             ~"a host resource changed since it was made",
                             #{tag => Tag, reason => changed})
    end.

%% Every function a core imports from outside the component names an interface
%% `Hooks' declares. Matched as the host map keys are, by interface without
%% its version. In a composition, what a sibling provides through a bridge is
%% inside it.
imports_declared(I, Hooks) ->
    imports_declared(I, Hooks, []).

imports_declared(#{composed := true, insts := Insts, bridged := Bridged}, Hooks, _Within) ->
    lists:foldl(fun({N, {instance, Sub}}, ok) ->
                        imports_declared(Sub, Hooks, maps:get(N, Bridged, []));
                   (_, Acc) -> Acc
                end, ok, lists:sort(maps:to_list(Insts)));
imports_declared(#{externals := Externals}, Hooks, Within) ->
    case [Iface || PerCore <- Externals, {_Key, {Iface, _Func}} <- PerCore,
                   not lists:member(host_key(Iface), Within),
                   not maps:is_key(host_key(Iface), Hooks)] of
        [] -> ok;
        [Iface | _] ->
            snapshot_refused(import_not_snapshottable,
                             ~"this import declares no snapshot hook", #{import => Iface})
    end.

%% Each core's lease, in build order; one busy releases those taken.
with_leases([], Taken, Fun) ->
    try Fun()
    after end_leases(Taken)
    end;
with_leases([Core | Rest], Taken, Fun) ->
    case wasm_instance:begin_capture(Core) of
        ok -> with_leases(Rest, [Core | Taken], Fun);
        {error, not_snapshotable} ->
            end_leases(Taken),
            snapshot_refused(not_snapshotable, ~"a core is not snapshotable", #{});
        {error, Why} ->
            end_leases(Taken),
            {error, #{class => link, kind => busy, msg => ~"the instance is in use",
                      ctx => #{state => Why}}}
    end.

end_leases(Cores) ->
    lists:foreach(fun(C) ->
                          case wasm_instance:end_capture(C) of
                              ok -> ok;
                              destroy_now -> ok = wasm:destroy(C)
                          end
                  end, Cores).

%% The whole tree captured, then one owner for all of it.
captured_tree(I, Counters, Opts) ->
    case tree(I) of
        {error, _} = E -> E;
        {ok, Tree, Handles, Parts} ->
            Bytes = lists:sum([wasm_snapshot:bytes(P) || P <- Parts]),
            owned(Tree, Handles, Bytes, Counters, Opts)
    end.

%% What an image keeps of an instance: for a component, its recipe, each
%% core's part and its own resources; for a composition, its recipe and each
%% nested component's tree, by its place in the composition.
tree(#{composed := true, recipe := Recipe, insts := Insts}) ->
    Subs = [{N, Sub} || {N, {instance, Sub}} <- lists:sort(maps:to_list(Insts))],
    lists:foldl(fun(_, {error, _} = E) -> E;
                   ({N, Sub}, {ok, {composed, R, Trees}, Hs, Ps}) ->
                        case tree(Sub) of
                            {ok, T, H1, P1} ->
                                {ok, {composed, R, Trees#{N => T}}, Hs ++ H1, Ps ++ P1};
                            {error, _} = E -> E
                        end
                end, {ok, {composed, Recipe, #{}}, [], []}, Subs);
tree(#{cores := Cores, recipe := Recipe, res_id := ResId}) ->
    case wasm_resources:capture(ResId) of
        {error, Kind} -> snapshot_refused(Kind, ~"a resource cannot be captured", #{});
        {ok, Guest} ->
            case modules_of(Cores, []) of
                {error, _} = E -> E;
                {ok, Mods} ->
                    case parts(Cores, Mods, Cores, []) of
                        {error, _} = E -> E;
                        {ok, Parts} ->
                            {ok, {component, Recipe, Parts, Guest},
                             [H || {H, _M} <- Mods], Parts}
                    end
            end
    end.

modules_of([], Acc) ->
    {ok, lists:reverse(Acc)};
modules_of([Core | Rest], Acc) ->
    case wasm_instance:module_handle(Core) of
        undefined ->
            snapshot_refused(module_not_loaded,
                             ~"a core was not built through the module cache", #{});
        Handle ->
            case wasm_module_cache:get(Handle) of
                {ok, M} -> modules_of(Rest, [{Handle, M} | Acc]);
                {error, not_loaded} ->
                    snapshot_refused(module_not_loaded, ~"module is not loaded",
                                     #{handle => Handle})
            end
    end.

parts([], [], _All, Acc) ->
    {ok, lists:reverse(Acc)};
parts([Core | Rest], [{Handle, M} | Ms], All, Acc) ->
    case wasm_snapshot:capture_part(Core, Handle, #{module => M, cores => All}) of
        {ok, Part} -> parts(Rest, Ms, All, [Part | Acc]);
        {error, _} = E -> E
    end.

%% One owner for every core of the tree: it claims their modules and charges
%% their pages once, under one keeper record each part is built with.
owned(Tree, Handles, Bytes, Counters, Opts) ->
    case wasm_snapshot_owner:start(Handles, Bytes, self()) of
        {ok, Owner, Img} ->
            case wasm_error:capture(fun() -> {built, built_tree(Tree, Img)} end) of
                {built, Built} ->
                    {ok, #{component_image => ?MODULE, tree => Built,
                           counters => Counters, owner => Owner, bytes => Bytes,
                           version => maps:get(version, Opts, ~"1"),
                           key => maps:get(compatibility_key, Opts, undefined)}};
                {error, _} = E ->
                    ok = wasm_snapshot_owner:abandon(Owner),
                    E
            end;
        {error, not_loaded} ->
            snapshot_refused(module_not_loaded, ~"a module is not loaded", #{});
        {error, _} = E ->
            E
    end.

built_tree({composed, R, Trees}, Img) ->
    {composed, R, maps:map(fun(_N, T) -> built_tree(T, Img) end, Trees)};
built_tree({component, R, Parts, Guest}, Img) ->
    {component, R, [wasm_snapshot:build(P, Img) || P <- Parts], Guest}.

snapshot_refused(Kind, Msg, Ctx) ->
    {error, #{class => invalid, kind => Kind, msg => Msg, ctx => Ctx}}.

-doc """
Keep a component image alive past the process that captured it, as
`wasm:acquire/1` does for a core image.
""".
-spec acquire(image()) -> ok | {error, term()}.
acquire(#{component_image := ?MODULE, owner := Owner}) ->
    case wasm_snapshot_owner:acquire(Owner, self()) of
        ok -> ok;
        gone -> snapshot_refused(snapshot_invalidated, ~"this image has been released", #{})
    end.

-doc "Stop holding a component image.".
-spec release(image()) -> ok.
release(#{component_image := ?MODULE, owner := Owner}) ->
    wasm_snapshot_owner:release(Owner, self()).

-doc """
A component instance at the point an image was captured: the same link,
replayed over `Imports` given for this instance, each core laid from its part
of the image instead of instantiated, so no start function runs and nothing
is initialised again. A composition is replayed the same way, each nested
component restored in its place and its bridges built again.

`Opts` as `instantiate/3`, plus:

- `compatibility_key`: must match the image's.
- `host_remake`: the fun that makes again, from its origin, each host entry
  the image kept, such as `wasi_preview2:host_remake/1` gives. Needed only
  when the image keeps any.
""".
-spec restore(image(), #{{binary(), binary()} => term()}, map()) ->
          {ok, instance()} | {error, term()}.
restore(#{component_image := ?MODULE, owner := Owner, key := Key} = Image, Imports, Opts) ->
    case {wasm_snapshot_owner:holders(Owner), maps:get(compatibility_key, Opts, undefined)} of
        {gone, _} ->
            snapshot_refused(snapshot_invalidated, ~"this image has been released", #{});
        {_, Key} ->
            wasm_error:capture(
              fun() -> restore_1(Image, Imports, maps:without([compatibility_key], Opts)) end);
        {_, Other} ->
            snapshot_refused(snapshot_incompatible,
                             ~"the compatibility key does not match the image",
                             #{expected => Key, got => Other})
    end.

restore_1(#{tree := Tree, counters := Counters}, Imports, Opts) ->
    Remake = maps:get(host_remake, Opts, undefined),
    case restore_tree(Tree, Imports, maps:without([host_remake], Opts)) of
        {ok, Inst} ->
            ok = raise_counters(Counters),
            case remake_host(maps:get(host, Counters), Remake) of
                ok -> {ok, Inst};
                {error, _} = E -> ok = destroy(Inst), E
            end;
        {error, _} = E ->
            E
    end.

%% A composition replays its graph, each nested component restored from its
%% own tree where the graph instantiates it.
restore_tree({composed, #{decoded := Decoded, opts := ROpts}, Trees}, Imports, Opts) ->
    SubBuild = fun(N, _Bytes, Bridged, O) ->
                       restore_tree(maps:get(N, Trees), Bridged, O)
               end,
    Opts1 = (maps:merge(maps:without([snapshotable], ROpts), Opts))#{sub_builder => SubBuild},
    case instantiate_composed(Decoded, Imports, Opts1) of
        {ok, Inst} -> {ok, Inst};
        {error, _} = E -> E
    end;
restore_tree({component, #{} = R, Parts, Guest}, Imports, Opts) ->
    case path_kept(R, Imports, length(Parts)) of
        ok -> restore_component(R, Parts, Guest, Imports, Opts);
        {error, _} = E -> E
    end.

restore_component(#{decoded := Decoded, opts := ROpts}, Parts, Guest, Imports,
                  Opts) ->
    Laid = make_ref(),
    Parts1 = list_to_tuple(Parts),
    Builder = fun(N, Mod, ImportMap, Limits) ->
                      restore_core(Parts1, Mod, ImportMap, Limits, N, Laid)
              end,
    Opts1 = (maps:merge(maps:without([snapshotable], ROpts), Opts))#{core_builder => Builder},
    Pre = maps:get(pre, Decoded, #{}),
    Prepared = {prepared, #{bin => <<>>, decoded => maps:remove(pre, Decoded), pre => Pre}},
    try
        case instantiate(Prepared, Imports, Opts1) of
            {ok, Inst} ->
                laid_every_part(Inst, get({?MODULE, Laid}), Parts1, Guest);
            {error, _} = E ->
                E
        end
    after
        erase({?MODULE, Laid})
    end.

%% Every part laid on a core, or the image does not describe what was built.
laid_every_part(Inst, Restored, Parts, Guest) ->
    case Restored of
        #{} when map_size(Restored) =:= tuple_size(Parts) ->
            ok = wasm_resources:restore(maps:get(res_id, Inst), Guest),
            lay_later(Inst, Restored);
        _ ->
            ok = destroy(Inst),
            wrong_shape(<<"the instance built fewer cores than the image has "
                          "parts">>,
                        #{parts => tuple_size(Parts)})
    end.

%% The parts were captured on one path, and a restore whose imports would build
%% the component on the other cannot lay them. When the imports leave an entry
%% import that neither the host nor a sibling core answers, the restore fails as
%% instantiating with them fails: on that import, by name.
path_kept(#{decoded := Decoded, path := Path}, Imports, NParts) ->
    #{simple := Simple, leftovers := Leftovers} = entry_path(Decoded, Imports),
    case {Path, path(Simple)} of
        {Same, Same} ->
            case build_order(Decoded, Path) of
                {ok, Order} when length(Order) =:= NParts -> ok;
                {ok, Order} ->
                    wrong_shape(<<"the component builds another number of "
                                  "cores than the image has parts">>,
                                #{parts => NParts, cores => length(Order)});
                {error, _} = E -> E
            end;
        {single, linked} ->
            unresolved_or_wrong_path(Decoded, Leftovers);
        {linked, single} ->
            wrong_path(linked, single)
    end.

unresolved_or_wrong_path(Decoded, Leftovers) ->
    case graph(Decoded) of
        {ok, Graph} ->
            Insts = list_to_tuple([I || {core_instance, I} <- Graph]),
            Entry = maps:get(entry_idx, Decoded, 0),
            Args = case [A || {instantiate, M, A} <- tuple_to_list(Insts),
                              M =:= Entry] of
                       [A | _] -> A;
                       [] -> []
                   end,
            Sibling = fun(NS) ->
                              case lists:keyfind(NS, 1, Args) of
                                  {NS, I} when I < tuple_size(Insts) ->
                                      element(1, element(I + 1, Insts))
                                          =:= instantiate;
                                  _ -> false
                              end
                      end,
            case [K || {NS, _} = K <- Leftovers, not Sibling(NS)] of
                [K | _] -> {error, {unresolved_import, K}};
                [] -> wrong_path(single, linked)
            end;
        {error, _} = E ->
            E
    end.

wrong_path(Image, Imports) ->
    wrong_shape(<<"these imports build the component on another path "
                  "than the image was captured on">>,
                #{image => Image, imports => Imports}).

wrong_shape(Msg, Ctx) ->
    snapshot_refused(snapshot_wrong_shape, Msg, Ctx).

%% The references to later cores, now that every core exists.
lay_later(Inst, Restored) ->
    Cores = maps:from_list([{N, C} || {N, {C, _}} <- maps:to_list(Restored)]),
    case wasm_error:capture(
           fun() ->
                   [ok = wasm_snapshot:lay_siblings(C, P, Cores)
                    || {C, P} <- maps:values(Restored)],
                   ok
           end) of
        ok -> {ok, maps:remove(recipe, Inst)};
        {error, _} = E -> ok = destroy(Inst), E
    end.

%% No counter of this process left below the captured one.
raise_counters(#{host_next := HostNext, async_next := AsyncNext}) ->
    put(?HOST_NEXT, max(host_next(), HostNext)),
    wasm_async:raise_handle_counter(AsyncNext).

%% Each host entry the image kept, made again by this instance's host from
%% its origin, under the handle the guest holds.
remake_host([], _Remake) ->
    ok;
remake_host([_ | _], undefined) ->
    snapshot_refused(host_remake_missing,
                     ~"the image keeps host resources and no host_remake was given", #{});
remake_host([{H, Tag, Origin} | Rest], Remake) ->
    case Remake(Origin) of
        {ok, Tag, State} ->
            put(?HOST, maps:put(H, {Tag, State}, host_table())),
            put(?HOST_ORIGIN(H), {Origin, State}),
            remake_host(Rest, Remake);
        {error, Kind} ->
            snapshot_refused(Kind, ~"a host resource could not be made again",
                             #{origin => Origin})
    end.

%% One core laid from its part: the module the link loaded, the imports it
%% built. What it could not lay yet (a reference to a later core) is kept.
restore_core(Parts, _Mod, _ImportMap, _Limits, N, _Laid)
  when N >= tuple_size(Parts) ->
    wrong_shape(~"the instance builds more cores than the image has parts",
                #{parts => tuple_size(Parts)});
restore_core(Parts, Mod, ImportMap, Limits, N, Laid) ->
    Part = element(N + 1, Parts),
    case part_module(Part, Mod) of
        {error, _} = E -> E;
        {ok, M} ->
            case wasm_snapshot:restore_part(Part, M, ImportMap, Limits) of
                {ok, Inst, Pending} ->
                    Restored = case get({?MODULE, Laid}) of undefined -> #{}; R -> R end,
                    put({?MODULE, Laid}, Restored#{N => {Inst, Pending}}),
                    {ok, Inst};
                {error, E, Inst} ->
                    ok = wasm:destroy(Inst),
                    {error, E};
                {error, _} = E ->
                    E
            end
    end.

%% The module a core was built from, if it is the one its part was captured
%% from: a restore whose link builds another core in this place would lay one
%% core's state over another's layout. A restore builds through the module
%% cache, as its capture did, so the core comes as a handle.
part_module(Part, {wasm_module, _} = Mod) ->
    case wasm_snapshot:module_of(Part) of
        Mod -> module_record(Mod);
        _ -> snapshot_refused(snapshot_wrong_module,
                              <<"a core is not the module its part was "
                                "captured from">>,
                              #{})
    end;
part_module(_Part, Mod) ->
    module_record(Mod).

module_record({wasm_module, _} = Handle) ->
    case wasm_module_cache:get(Handle) of
        {ok, M} -> {ok, M};
        {error, not_loaded} ->
            snapshot_refused(module_not_loaded, ~"module is not loaded", #{handle => Handle})
    end;
module_record(M) ->
    {ok, M}.

%%% ----------------------------------------------------- images in files ---

-doc """
The bytes `save_snapshot/2` would write, for a storage of your own.

```erlang
{ok, Bin} = wasm_component:encode_snapshot(Image),
{ok, Image2} = wasm_component:decode_snapshot(Bin, Component).
```

Refused with `snapshot_not_representable`, and nothing written, when the image
holds what a file cannot say: an option a component image does not keep, a
host entry whose origin is not a WASI stdio stream or preopen, or a
compatibility key holding an atom other than `true`, `false`, `undefined` and
the names the runtime's own values use.
""".
-spec encode_snapshot(image()) -> {ok, binary()} | {error, term()}.
encode_snapshot(#{component_image := ?MODULE, tree := Tree,
                  counters := #{host := Host, host_next := HostNext,
                                async_next := AsyncNext},
                  version := Version, key := Key}) ->
    wasm_error:capture(
      fun() ->
              #{decoded := Decoded, opts := Opts} = element(2, Tree),
              wasm_component_image_file:encode(
                #{component => component_id(Decoded), version => Version,
                  key => Key, opts => Opts,
                  counters => #{host_next => HostNext, async_next => AsyncNext},
                  host => Host, tree => file_tree(Tree)})
      end).

file_tree({composed, _R, Trees}) ->
    {composed, maps:map(fun(_N, T) -> file_tree(T) end, Trees)};
file_tree({component, #{path := Path}, Parts, Guest}) ->
    {component, Path, Guest, [wasm_snapshot:to_parts(P) || P <- Parts]}.

%% What names a component in its image: its bytes past the header, which is
%% what its decoded form keeps.
component_id(#{sec := Sec}) -> crypto:hash(sha256, Sec).

-doc """
Write a component image to `Path`, for a later `load_snapshot/2`.

The file is written to a temporary file of its own and renamed, readable by
its owner only. It holds what an image is: guest state a restore lays into a
live runtime. Anyone who can write it can choose what a restored instance
believes.
""".
-spec save_snapshot(image(), file:filename_all()) -> ok | {error, term()}.
save_snapshot(Image, Path) ->
    case encode_snapshot(Image) of
        {ok, Bin} ->
            case wasm_file_cache:write_atomic(Path, Bin) of
                ok -> ok;
                {error, {_, Why}} ->
                    snapshot_refused(snapshot_not_written,
                                     ~"the image could not be written",
                                     #{reason => Why})
            end;
        {error, _} = E ->
            E
    end.

-doc """
An image from the bytes `encode_snapshot/1` gave, for a component the caller
names: its bytes, or what `prepare/1` gave.

The file never names its component, so another component's image is refused
(`snapshot_wrong_module`). Each core its image was captured from is loaded
through the module cache, and every part is checked against its core before
any page is built: the parts the path builds, in the order it builds them,
each the module that order puts in its place, each value one a capture could
have written, each resource type one the component defines. The image's pages
are charged against `max_snapshot_bytes` as a captured image's are.
""".
-spec decode_snapshot(binary(), binary() | prepared()) ->
          {ok, image()} | {error, term()}.
decode_snapshot(Bin, Component) when is_binary(Bin) ->
    case {wasm_snapshot_file:limits(), whereis(wasm_module_cache)} of
        {{error, _} = E, _} ->
            E;
        {_, undefined} ->
            snapshot_refused(module_not_loaded,
                             ~"the module cache is not running", #{});
        {{ok, Lim}, _} ->
            wasm_error:capture(fun() -> decode_image(Bin, Component, Lim) end)
    end.

-doc "As `decode_snapshot/2`, from the file `save_snapshot/2` wrote.".
-spec load_snapshot(file:filename_all(), binary() | prepared()) ->
          {ok, image()} | {error, term()}.
load_snapshot(Path, Component) ->
    case file:read_file(Path) of
        {ok, Bin} -> decode_snapshot(Bin, Component);
        {error, Why} -> snapshot_refused(snapshot_not_read,
                                         ~"the image could not be read",
                                         #{reason => Why})
    end.

decode_image(Bin, Component, Lim) ->
    case prepare(Component) of
        {ok, {prepared, #{decoded := D, pre := Pre}}} ->
            case wasm_component_image_file:decode(Bin, Lim) of
                {ok, Contents} -> from_contents(Contents, D#{pre => Pre});
                {error, _} = E -> E
            end;
        {error, _} = E ->
            E
    end.

from_contents(#{component := Id} = Contents, Decoded) ->
    case component_id(Decoded) of
        Id -> with_loaded(fun(Load) -> image_from(Contents, Decoded, Load) end);
        _ -> snapshot_refused(snapshot_wrong_module,
                              ~"this image was captured from another component",
                              #{})
    end.

%% Every module this load takes a claim on, given back when it ends: the
%% owner of a built image has claimed them for itself by then, and a load that
%% failed must not leave one behind. One entry per `wasm:load/1', so a core
%% used twice is given back twice.
with_loaded(F) ->
    Key = {?MODULE, loaded, make_ref()},
    put(Key, []),
    Load = fun(Bytes) ->
                   case wasm:load(Bytes) of
                       {ok, H} -> put(Key, [H | get(Key)]), {ok, H};
                       {error, _} = E -> E
                   end
           end,
    try
        F(Load)
    after
        lists:foreach(fun(H) -> ok = wasm:unload(H) end, erase(Key))
    end.

image_from(#{tree := FileTree, opts := Kept, version := Version, key := Key,
             counters := #{host_next := HostNext, async_next := AsyncNext},
             host := Host}, Decoded, Load) ->
    Opts = Kept#{snapshotable => true, loader => load},
    case node_from(FileTree, Decoded, Opts, Load) of
        {ok, Tree, Parts} ->
            owned(Tree, [wasm_snapshot:module_of(P) || P <- Parts],
                  lists:sum([wasm_snapshot:bytes(P) || P <- Parts]),
                  #{host => Host, host_next => HostNext,
                    async_next => AsyncNext},
                  #{version => Version, compatibility_key => Key});
        {error, _} = E ->
            E
    end.

%% One node of the image's tree, rebuilt against the component in its place:
%% a composition's children by the place each nested component takes in it,
%% a component's parts against the cores its path builds.
node_from({composed, Children}, #{composed := true} = Decoded, Opts, Load) ->
    Nested = nested_components(Decoded),
    case lists:sort(maps:keys(Children)) =:= lists:sort(maps:keys(Nested)) of
        true ->
            lists:foldl(
              fun(_, {error, _} = E) -> E;
                 ({N, Child}, {ok, {composed, R, Trees}, Ps}) ->
                      {ok, Sub} = decode(maps:get(N, Nested)),
                      case node_from(Child, Sub, Opts, Load) of
                          {ok, T, P1} ->
                              {ok, {composed, R, Trees#{N => T}}, Ps ++ P1};
                          {error, _} = E -> E
                      end
              end,
              {ok, {composed, #{decoded => Decoded, opts => Opts}, #{}}, []},
              lists:sort(maps:to_list(Children)));
        false ->
            wrong_shape(~"the image's composition is not this component's", #{})
    end;
node_from({component, Path, Guest, Data}, #{core := _} = Decoded, Opts, Load) ->
    case build_order(Decoded, Path) of
        {ok, Order} when length(Order) =:= length(Data) ->
            Bytes = list_to_tuple(maps:get(cores, Decoded)),
            case loaded([element(I + 1, Bytes) || I <- Order], Load, []) of
                {ok, Loaded} ->
                    component_from(Path, Guest, Data, Loaded, Decoded, Opts);
                {error, _} = E ->
                    E
            end;
        {ok, Order} ->
            wrong_shape(<<"the image has another number of parts than its "
                          "path builds cores">>,
                        #{parts => length(Data), cores => length(Order)});
        {error, _} = E ->
            E
    end;
node_from(_Node, _Decoded, _Opts, _Load) ->
    wrong_shape(~"the image's tree is not this component's", #{}).

%% Each core loaded, before any part is checked: a part's sibling marks are
%% checked against the modules of every core.
loaded([], _Load, Acc) ->
    {ok, lists:reverse(Acc)};
loaded([Bytes | Rest], Load, Acc) ->
    case Load(Bytes) of
        {ok, H} ->
            {ok, M} = wasm_module_cache:get(H),
            loaded(Rest, Load, [{H, M} | Acc]);
        {error, _} = E ->
            E
    end.

component_from(Path, Guest, Data, Loaded, Decoded, Opts) ->
    Modules = list_to_tuple([M || {_H, M} <- Loaded]),
    Built = [wasm_snapshot:part_from_parts(P, H, M, Modules, K)
             || {K, {P, {H, M}}} <- lists:enumerate(0,
                                                    lists:zip(Data, Loaded))],
    case [E || {error, _} = E <- Built] of
        [E | _] ->
            E;
        [] ->
            case guest_types_ok(Guest, Decoded) of
                ok ->
                    Parts = [P || {ok, P} <- Built],
                    {ok, {component, #{decoded => Decoded, opts => Opts,
                                       path => Path}, Parts, Guest}, Parts};
                {error, _} = E ->
                    E
            end
    end.

%% A guest resource of a type this component defines, or one it imports.
guest_types_ok({_Next, Entries}, #{sec := Sec} = Decoded) ->
    EntryIdx = maps:get(entry_idx, Decoded, 0),
    #{defined := Defined} =
        pre(res, Decoded,
            fun() -> wasm_component_link:resource_info(Sec, EntryIdx) end),
    case [Rt || {_H, Rt, _Rep} <- Entries, is_integer(Rt),
                not lists:member(Rt, Defined)] of
        [] -> ok;
        [Rt | _] -> snapshot_refused(snapshot_invalid_value,
                                     <<"a guest resource has a type this "
                                       "component does not define">>,
                                     #{type => Rt})
    end.

%% Each nested component a composition instantiates, by the place it takes
%% in the component-instance index space, as `compose_step/2' counts it.
nested_components(Decoded) ->
    {ok, Graph} = graph(Decoded),
    {_, _, Nested} = lists:foldl(fun nested_step/2, {#{}, 0, #{}}, Graph),
    Nested.

nested_step({component_def, B}, {Comps, NI, M}) ->
    {Comps#{map_size(Comps) => B}, NI, M};
nested_step({comp_import_instance, _}, {Comps, NI, M}) ->
    {Comps, NI + 1, M};
nested_step({comp_instance_alias, _, _}, {Comps, NI, M}) ->
    {Comps, NI + 1, M};
nested_step({comp_instantiate, CI, _}, {Comps, NI, M}) ->
    {Comps, NI + 1, M#{NI => maps:get(CI, Comps)}};
nested_step(_Item, Acc) ->
    Acc.

%%% ----------------------------------------------------- destroy and calls ---

-doc """
Destroy a component instance, freeing every core it built and sweeping the host
resource tables. A resource may own an OS handle (a file descriptor, a socket)
that GC does not reclaim, so `destroy/2` takes a closer the host layer supplies to
close each one; `destroy/1` closes nothing, for pure components with no OS state.

The instance's resource handle table goes with it: every handle still live is
discarded and no guest destructor runs, since the guest memory the
representations point into is freed with the instance. A handle used afterwards
answers what the destroyed instance answers.

The host resource tables are per-process, not per-instance, so `destroy` sweeps
every live host resource in the calling process. The contract is therefore one
live instance per process, destroyed from that same process: the worker runs one
instance per request and destroys it in its runner, and the inline API instantiates
and destroys in order in one process. Running two instances concurrently in one
process and destroying one would free the other's handles; do not.

The core modules stay loaded. Instantiating, or restoring an image, loads each
core through the module cache, which keeps it for the calling process until
that process exits, so the next instance the process builds finds the cores
loaded instead of decoding them again. To keep them loaded across processes,
call `hold/1` from one that lives as long as your server.
""".
-spec destroy(instance()) -> ok.
destroy(Inst) ->
    destroy(Inst, fun(_Resource) -> ok end).

-doc "As `destroy/1`, closing each live host resource with `Closer` first.".
-spec destroy(instance(), fun(({atom(), term()}) -> ok)) -> ok.
destroy(Inst, Closer) ->
    %% Tasks still running from `start_async/5' and the ends the host holds go
    %% first: their producers stop, so nothing writes into what is freed next.
    ok = wasm_async:close_frame(),
    %% Its threads too: a thread a synchronous call left suspended has a
    %% process, and no frame stops it.
    lists:foreach(fun wasm_async:drop_threads/1, res_ids(Inst)),
    ok = wasm_async:forget_owner_funs(owner_keys(Inst)),
    lists:foreach(fun wasm:destroy/1, cores_of(Inst)),
    lists:foreach(fun wasm_resources:destroy_instance/1, res_ids(Inst)),
    sweep_host(Closer),
    ok.

%% The resource-table ids an instance holds: its own, plus every sub-instance's
%% for a composed instance, so destroying it frees each nested table and leaves
%% any other instance's table in the process untouched.
owner_keys(#{insts := Insts}) ->
    lists:append([owner_keys(Sub) || {instance, Sub} <- maps:values(Insts)]);
owner_keys(#{owner_keys := Keys}) -> Keys;
owner_keys(_) -> [].

res_ids(#{insts := Insts}) ->
    [Id || {instance, Sub} <- maps:values(Insts),
           Id <- res_ids(Sub)];
res_ids(#{res_id := Id}) -> [Id];
res_ids(_) -> [].

cores_of(#{cores := Insts}) -> Insts;
cores_of(#{core := Inst})   -> [Inst].

%% Close and drop every live host resource so no OS handle outlives the instance,
%% and clear the identity table. The handle counter is left advancing rather than
%% reset, so a fresh handle never collides with one still held elsewhere in a
%% process that runs more than one instance in sequence.
sweep_host(Closer) ->
    lists:foreach(
      fun(H) ->
          case host_get(H) of
              {ok, Resource} -> _ = Closer(Resource);
              error          -> ok
          end,
          host_drop(H)
      end, host_live()),
    ok.

-doc "The export names a decoded component instance offers.".
-spec exports(instance()) -> [binary()].
exports(#{exports := Exports}) ->
    Exports.

-doc """
Call a lifted export, lowering `Args` and lifting the result by `Sig`.

`Sig` is `{Params, Result}` of Canonical ABI value descriptors (see `wasm_canon`).
The post-return function the export's lift declares runs after the result is
lifted.

Each argument is checked against its descriptor first, as `check/2` does. One
that does not fit, an integer out of its range for instance, is
`{error, #{class := invalid, kind := bad_argument}}`, and the guest does not
run. A value a host function returns to the guest is checked the same way,
and one that does not fit traps the call with kind `host_error`.
""".
-spec call(instance(), binary(),
           {[wasm_canon:desc()], wasm_canon:desc() | none}, [term()]) ->
          {ok, term()} | {error, term()}.
call(#{composed := true} = I, Export, Sig, Args) ->
    composed(I, Export, fun(Sub, SubExport) -> call(Sub, SubExport, Sig, Args) end);
call(#{} = I, Export, {Params, Result}, Args) ->
    %% Lifting the result and lowering the arguments cross the Canonical ABI, where
    %% malformed guest output (a bad char, invalid UTF-8, an out-of-range discriminant)
    %% or a malformed argument would otherwise raise. `capture/1` turns any such throw
    %% or raw crash into an `{error, _}` value, so nothing raises to the caller (a guest
    %% exception in flight still passes through, to unwind to an outer handler).
    %% The arguments are checked first, so lowering never masks, wraps or
    %% half-writes a value that does not fit, and the guest does not run.
    Enc = maps:get(Export, maps:get(str_enc, I, #{}), utf8),
    wasm_error:capture(
      fun() ->
          case wasm_canon:check(Params, Args) of
              ok ->
                  wasm_canon:with_string_encoding(
                    Enc,
                    fun() -> do_call(I, Export, {Params, Result}, Args) end);
              {error, _} = Bad ->
                  Bad
          end
      end).

-doc """
Check `Args` against the parameters of `Sig` as `call/4` checks them before it
lowers anything: `ok`, or the error `call/4` would answer, with class `invalid`
and kind `bad_argument`. No component is needed, so you can check a request
before you spawn or queue the call that will make it.

```erlang
ok = wasm_component:check({[u8, string], none}, [255, ~"ok"]),
{error, #{kind := bad_argument, ctx := #{path := [0], got := 256}}} =
    wasm_component:check({[u8, string], none}, [256, ~"ok"]).
```

`ctx` says where the value is and what was expected; "When an argument does
not fit" in `docs/components.md` has the keys and what each holds. A `Sig`
that is not `{Params, Result}` is an error too.
""".
-spec check({[wasm_canon:desc()], wasm_canon:desc() | none}, [term()]) ->
          ok | {error, wasm_error:error()}.
check(Sig, Args) ->
    wasm_error:capture(fun() ->
                               {Params, _Result} = Sig,
                               wasm_canon:check(Params, Args)
                       end).

%% A composed component has no core of its own: an export is provided by one of
%% the instantiated nested components, so the call goes to that sub-instance's
%% export, found by its name or, for a function of a re-exported interface, by
%% the interface. An export backed only by an imported interface, or an
%% unresolved index, is a value, not a crash.
composed(#{dispatch := Dispatch, insts := Insts}, Export, Fun) ->
    Target = case maps:find(Export, Dispatch) of
                 {ok, T} -> {ok, T};
                 error -> iface_target(Export, Dispatch)
             end,
    case Target of
        {ok, {InstIdx, SubExport}} ->
            case maps:get(InstIdx, Insts, undefined) of
                {instance, Sub} -> Fun(Sub, SubExport);
                _               -> {error, {unresolved_export, Export}}
            end;
        error ->
            {error, {unknown_export, Export}}
    end.

iface_target(Export, Dispatch) ->
    case binary:split(Export, <<"#">>) of
        [Iface, Fn] ->
            case maps:find({iface, Iface}, Dispatch) of
                {ok, {InstIdx, ProvExport}} ->
                    {ok, {InstIdx, <<ProvExport/binary, "#", Fn/binary>>}};
                error -> error
            end;
        _ -> error
    end.

do_call(I, Export, Sig, Args) ->
    %% Run with this component instance's resource handle table current, so the
    %% resource intrinsics (and a cross-component bridge) act on the right table.
    wasm_resources:with_instance(
      maps:get(res_id, I),
      fun() -> do_call_1(I, Export, Sig, Args) end).

do_call_1(I, Export, {Params, Result}, Args) ->
    %% A multi-core component lifts different exports from different cores (a proxy
    %% component lifts `wasi:cli/run#run` from a command shim and
    %% `wasi:http/incoming-handler#handle` from the main module), and two cores can
    %% export the same name. The linker resolves each export to the instance its
    %% declared lift names; only when it has no such target does the entry-core
    %% export map / same-name fallback decide.
    {Inst, CoreName} = target_for(I, Export),
    Binding = maps:get(Export, maps:get(export_bindings, I, #{}), #{}),
    %% Resource handles cross by the export's real signature: checked against
    %% the instance's table before the guest runs, the guest given the
    %% representation for a borrow and the handle for an own, and an own result
    %% handed to the host.
    HSig = handle_sig(I, Export, CoreName, {Params, Result}),
    %% Allocate the arguments through the allocator the lift declares (not `cabi_realloc`
    %% by name); `undefined` keeps the default `cabi_realloc` path for a lift that names
    %% none. The override only affects the by-memory lowering `wasm_canon:realloc` reads.
    Realloc = realloc_fun(Inst, maps:get(realloc, Binding, none)),
    with_loans(
      I,
      fun() ->
          Args1 = lower_handles(I, HSig, Args),
          wasm_canon:with_realloc(
            Realloc,
            fun() ->
                CoreArgs = wasm_canon:lower_params(Inst, Params, Args1),
                Call = fun() -> wasm:call(Inst, CoreName, CoreArgs) end,
                Answer = case maps:get(async_builtins, I, true) of
                             true -> wasm_async:sync_call(memory_core(I, Inst),
                                                          maps:get(res_id, I),
                                                          Call);
                             false -> Call()
                         end,
                case Answer of
                    {ok, CoreResults} ->
                        Value = lift_call_result(Inst, Result, CoreResults),
                        %% Run the declared post-return; a trap in cleanup fails
                        %% the call rather than being swallowed.
                        PostReturn = maps:get(post_return, Binding, none),
                        ok = run_post_return(Inst, PostReturn, CoreResults),
                        {ok, lift_handles(I, HSig, Value)};
                    {error, _} = E ->
                        E
                end
            end)
      end).

%% The core the built-ins of a synchronous task read and write: the lift's
%% own, unless that one has no memory, as the module wit-component adds around
%% a lift has none. Then it is the entry core.
memory_core(#{core := Entry}, Inst) ->
    case maps:is_key(~"memory", wasm:exports(Inst)) of
        true -> Inst;
        false -> Entry
    end.

%%% ------------------------------------------------------- host boundary ---

%% The signature a call's handles cross by. The export's real signature, from
%% the component's type space, is authoritative, so `{[u32], u32}` for a method
%% is checked exactly like `{[{borrow, 0}], u32}`. Only when the type space does
%% not give it are the caller's descriptors used, and then only for a component
%% that defines a resource, typed loosely (liveness, not type).
handle_sig(#{res_id := Id} = I, Export, CoreName, CallerSig) ->
    case wasm_resources:exists(Id) of
        true  -> handle_sig_1(I, Export, CoreName, CallerSig);
        %% A destroyed instance (or one this process does not own) has no table;
        %% the call answers what such an instance answers.
        false -> none
    end;
handle_sig(_I, _Export, _CoreName, _CallerSig) ->
    none.

handle_sig_1(I, Export, CoreName, CallerSig) ->
    Sigs = maps:get(res_sigs, I, #{}),
    Defined = maps:get(res_defined, I, []),
    case maps:find(Export, Sigs) of
        {ok, no_handles} -> none;
        {ok, Sig} -> {strict, Sig, Defined};
        error ->
            case maps:find(CoreName, Sigs) of
                {ok, no_handles}          -> none;
                {ok, Sig}                 -> {strict, Sig, Defined};
                error when Defined =:= [] -> none;
                error                     -> {loose, CallerSig, Defined}
            end
    end.

%% A signature with no `own' or `borrow' in it has nothing for `walk/3' to
%% act on, and walking it would only rebuild every record it holds, on the
%% arguments and again on the result. Since the signatures read from the
%% binary have their types resolved, a record is walked into rather than
%% passed over as a type index, so such a signature is marked once, at
%% instantiation, and a call to it skips the walk. It is still found, so a
%% component that defines resources does not fall back to the loose walk.
handles_only({Params, Result} = Sig) ->
    case lists:any(fun holds_handles/1, [Result | Params]) of
        true  -> Sig;
        false -> no_handles
    end.

%% Whether a descriptor has a handle `walk/3' acts on, anywhere inside it.
holds_handles({own, _}) -> true;
holds_handles({borrow, _}) -> true;
holds_handles({option, D}) -> holds_handles(D);
holds_handles({list, D}) -> holds_handles(D);
holds_handles({result, Ok, Err}) -> holds_handles(Ok) orelse holds_handles(Err);
holds_handles({tuple, Ds}) -> lists:any(fun holds_handles/1, Ds);
holds_handles({record, Fields}) ->
    lists:any(fun({_Name, D}) -> holds_handles(D) end, Fields);
holds_handles({variant, Cases}) ->
    lists:any(fun({_Name, D}) -> holds_handles(D) end, Cases);
holds_handles(_D) -> false.

%% Arguments from the host: an own passes from the host to the guest, which gets
%% the handle; a borrow is lent for the call, and the guest gets the
%% representation. A handle the host does not hold, or of another type, traps.
lower_handles(_I, none, Args) ->
    Args;
lower_handles(#{res_id := Id}, {_Mode, {Params, _Res}, _Def} = HSig, Args)
  when length(Params) =:= length(Args) ->
    Fun = fun(own, Rt, H)    -> wasm_resources:host_give(Id, Rt, H);
             (borrow, Rt, H) -> lend(Id, Rt, H)
          end,
    [walk(P, A, handle_fun(HSig, Fun)) || {P, A} <- lists:zip(Params, Args)];
lower_handles(_I, _HSig, Args) ->
    Args.

%% A result to the host: an own the guest returns passes to the host.
lift_handles(_I, none, Value) ->
    Value;
lift_handles(_I, {_Mode, {_Params, none}, _Defined}, Value) ->
    Value;
lift_handles(#{res_id := Id}, {_Mode, {_Params, Result}, _Def} = HSig, Value) ->
    Fun = fun(own, Rt, H)     -> wasm_resources:host_receive(Id, Rt, H);
             (borrow, _Rt, H) -> H
          end,
    walk(Result, Value, handle_fun(HSig, Fun));
lift_handles(_I, _HSig, Value) ->
    Value.

%% Apply `Fun` to the handles of a type this component defines (strict), or to
%% every handle untyped (loose); another component's handles pass through.
handle_fun({strict, _Sig, Defined}, Fun) ->
    fun(Kind, Rt, H) ->
        case lists:member(Rt, Defined) of
            true  -> Fun(Kind, Rt, H);
            false -> H
        end
    end;
handle_fun({loose, _Sig, _Defined}, Fun) ->
    fun(Kind, _Rt, H) -> Fun(Kind, undefined, H) end.

%% The loans a call takes are given back when it returns, traps or fails a check
%% part way through lowering.
with_loans(#{res_id := Id}, Fun) ->
    Prev = get(?LOANS),
    put(?LOANS, []),
    try Fun()
    after
        Loans = get(?LOANS),
        case Prev of
            undefined -> erase(?LOANS);
            _         -> put(?LOANS, Prev)
        end,
        lists:foreach(fun(H) -> wasm_resources:host_unlend(Id, H) end, Loans)
    end;
with_loans(_I, Fun) ->
    Fun().

lend(Id, Rt, H) ->
    Rep = wasm_resources:host_lend(Id, Rt, H),
    put(?LOANS, [H | get(?LOANS)]),
    Rep.

%% Walk a value by its descriptor, applying `Fun(own | borrow, Rt, Handle)` at
%% each resource handle. A value whose shape does not match its descriptor is
%% left alone (marshalling reports it).
walk({own, Rt}, H, Fun) when is_integer(H) -> Fun(own, Rt, H);
walk({borrow, Rt}, H, Fun) when is_integer(H) -> Fun(borrow, Rt, H);
walk({option, D}, {some, V}, Fun) -> {some, walk(D, V, Fun)};
walk({result, Ok, _Err}, {ok, V}, Fun) when Ok =/= none ->
    {ok, walk(Ok, V, Fun)};
walk({result, _Ok, Err}, {error, V}, Fun) when Err =/= none ->
    {error, walk(Err, V, Fun)};
walk({list, D}, L, Fun) when is_list(L) -> [walk(D, V, Fun) || V <- L];
walk({tuple, Ds}, T, Fun) when is_tuple(T), tuple_size(T) =:= length(Ds) ->
    Pairs = lists:zip(Ds, tuple_to_list(T)),
    list_to_tuple([walk(D, V, Fun) || {D, V} <- Pairs]);
walk({record, Fields}, M, Fun) when is_map(M) ->
    lists:foldl(fun({Name, D}, Acc) ->
                    case maps:find(Name, Acc) of
                        {ok, V} -> Acc#{Name => walk(D, V, Fun)};
                        error   -> Acc
                    end
                end, M, Fields);
walk({variant, Cases}, {Name, V}, Fun) ->
    case lists:keyfind(Name, 1, Cases) of
        {Name, D} when D =/= none -> {Name, walk(D, V, Fun)};
        _                         -> {Name, V}
    end;
walk(_Desc, V, _Fun) ->
    V.

%% The instance and core-function name implementing a component export. The linker's
%% declared-lift target wins when present (authoritative across cores sharing a
%% name); otherwise the export map / same-name fallback against the entry core.
target_for(I, Export) ->
    case maps:get(Export, maps:get(export_targets, I, #{}), undefined) of
        {Inst, CoreName} ->
            {Inst, CoreName};
        undefined ->
            CoreName = resolve_export(I, Export),
            {core_with_export(I, CoreName), CoreName}
    end.

%% A host function that calls the named core allocator, for `wasm_canon:with_realloc`.
realloc_fun(_Inst, none) ->
    undefined;
realloc_fun(Inst, Name) ->
    fun(_Ctx, Args) ->
        wasm_async:reenter(
          fun() ->
              wasm_async:fresh_context(fun() -> wasm:call(Inst, Name, Args) end)
          end)
    end.

%%% ----------------------------------------------------------- async calls ---

-doc """
Call an async-lifted export, lowering `Args` and lifting the result by `Sig`.

The async counterpart of `call/4`, for an export lifted with the async Canonical ABI
(`async func`). It calls the `[async-lift]<export>` core function and then drives the
Component Model callback loop: on EXIT it lifts the value the guest handed back through
`task.return`; on WAIT it waits on the named waitable-set (`wasm_async:wait_on_set/1`)
for a completion from a producer and re-enters the guest through its callback with the
`(event, waitable, code)` triple; on YIELD it re-enters with a NONE event. It loops
until EXIT (or an execution budget is exhausted).

A `future<T>`/`stream<T>` parameter's argument selects how the readable end is fed: a
bare value/binary is EAGER (read completes at once); `{ready_before, V}` queues the
completion before the guest runs (found at WAIT without blocking); `{producer, PFun}`
spawns a monitored producer that supplies the value/bytes later. `Opts` may carry
`wait_hook => Pid`, notified each time the task blocks in `wait_on_set` (for tests to
release a producer only after the owner is provably waiting).
""".
-spec call_async(instance(), binary(),
                 {[wasm_canon:desc()], wasm_canon:desc() | none}, [term()]) ->
          {ok, term()} | {error, term()}.
call_async(I, Export, Sig, Args) ->
    call_async(I, Export, Sig, Args, #{}).

-spec call_async(instance(), binary(),
                 {[wasm_canon:desc()], wasm_canon:desc() | none}, [term()], map()) ->
          {ok, term()} | {error, term()}.
call_async(#{composed := true} = I, Export, Sig, Args, Opts) ->
    composed(I, Export,
             fun(Sub, SubExport) -> call_async(Sub, SubExport, Sig, Args, Opts) end);
call_async(#{} = I, Export, {Params, Result}, Args, Opts) ->
    %% Same boundary as `call/4`: the async lift/lower is captured so a malformed
    %% value returns `{error, _}` rather than raising (see `call/4`).
    wasm_error:capture(
      fun() -> do_call_async(I, Export, {Params, Result}, Args, Opts, finish) end).

-doc """
Call an async-lifted export and return as soon as it resolves.

`call_async/5` runs the task until it finishes. A task can hand back its result
(`task.return`) and keep running: a `wasi:http` handler returns its response,
then writes the body. `start_async/5` returns `{ok, Result}` at that point and
leaves the task running in the instance. Run it with `pump/2`, or with the
`wasm_async` host-end calls, which run it until they can answer.

A `stream<T>` or `future<T>` result is the host's end of it: read it with
`wasm_async:host_read/3` or `wasm_async:host_future_await/2` while the task
writes. Arguments and `Opts` are as for `call_async/5`.
""".
-spec start_async(instance(), binary(),
                  {[wasm_canon:desc()], wasm_canon:desc() | none}, [term()]) ->
          {ok, term()} | {error, term()}.
start_async(I, Export, Sig, Args) ->
    start_async(I, Export, Sig, Args, #{}).

-spec start_async(instance(), binary(),
                  {[wasm_canon:desc()], wasm_canon:desc() | none}, [term()], map()) ->
          {ok, term()} | {error, term()}.
start_async(#{composed := true} = I, Export, Sig, Args, Opts) ->
    composed(I, Export,
             fun(Sub, SubExport) -> start_async(Sub, SubExport, Sig, Args, Opts) end);
start_async(#{} = I, Export, Sig, Args, Opts) ->
    wasm_error:capture(
      fun() -> do_call_async(I, Export, Sig, Args, Opts#{mode => start}, start) end).

-doc """
Run the tasks still pending in the instance (from `start_async/5`) until all
have finished, none can progress, or `Timeout` milliseconds pass: `{finished,
0}`, `{idle, Pending}` (each waits for the host, such as for it to read a
stream), `{timeout, Pending}`, or `{error, Reason}` when a task traps.
""".
-spec pump(instance(), timeout()) ->
          {finished | idle | timeout, non_neg_integer()} | {error, term()}.
pump(#{}, Timeout) ->
    wasm_error:capture(fun() -> wasm_async:pump(Timeout) end).

do_call_async(I, Export, {Params, _Result} = Sig, Args, Opts, Mode) ->
    case check_async_args(Params, Args) of
        ok -> do_call_async_1(I, Export, Sig, Args, Opts, Mode);
        {error, _} = Bad -> Bad
    end.

%% The arguments of an async call, checked as `call/4' checks them, but for
%% a `future' or `stream' parameter, which takes the forms `call_async/5'
%% documents (`prepare_async_param/2').
check_async_args(Params, Args) when is_list(Params), is_list(Args),
                                    length(Params) =:= length(Args) ->
    check_each(Params, Args, 0);
check_async_args(Params, Args) ->
    wasm_canon:check(Params, Args).

check_each([{K, _} | Ps], [_ | As], I) when K =:= stream; K =:= future ->
    check_each(Ps, As, I + 1);
check_each([P | Ps], [A | As], I) ->
    case wasm_canon:check_value(P, A) of
        ok ->
            check_each(Ps, As, I + 1);
        {error, #{ctx := #{path := Path} = Ctx} = E} ->
            {error, E#{ctx := Ctx#{path := [I | Path]}}}
    end;
check_each([], [], _I) ->
    ok.

do_call_async_1(I, Export, {Params, Result}, Args, Opts, Mode) ->
    case async_entry(I, Export) of
        {ok, Inst, LiftName, Callback} ->
            Comp = maps:get(res_id, I, undefined),
            case {wasm_async:backpressure(Inst), wasm_async:fiber_waiting(Comp)} of
                %% The instance's stackful task waits in the middle of its call:
                %% another component's call starts once it has returned.
                {0, true} when Mode =:= nested -> {busy, Comp};
                {0, true} -> {error, async_backpressure};
                {0, false} ->
                    run_async(Inst, LiftName, Callback, {Params, Result}, Args,
                              Opts#{component => Comp}, Mode);
                %% Only a task of this instance can lower it, and a task runs in
                %% its caller's process: waiting here would wait for ever.
                _ -> {error, async_backpressure}
            end;
        error ->
            {error, {no_async_export, Export}}
    end.

run_async(Inst, LiftName, Callback, {Params, Result}, Args, Opts, Mode) ->
    %% The instance's `resource_limit' bounds the subtasks its tasks start, as
    %% it bounds host resources.
    Limit = case get(?HOST_LIMIT) of undefined -> infinity; L -> L end,
    ok = wasm_async:begin_task(Inst, Opts#{resource_limit => Limit}),
    Outcome =
        try
            {Descs, Lowered} = prepare_async_params(Params, Args),
            CoreArgs = wasm_canon:lower_params(Inst, Descs, Lowered),
            case {call_lift(Inst, LiftName, CoreArgs, Callback, Mode), Callback} of
                %% A stackful task called from another component, run in a
                %% fiber, that waits: it stays in the frame, and the caller
                %% goes on, with its result if it has resolved, else with a
                %% subtask for it.
                {{waiting, Fiber}, none} ->
                    case wasm_async:resolved() of
                        {ok, _} ->
                            Res = deliver(Mode, Result, returned()),
                            _ = wasm_async:suspend_fiber(Fiber),
                            {pending, Res};
                        undefined ->
                            {pending, {pending_task, wasm_async:suspend_fiber(Fiber)}}
                    end;
                %% A stackful lift: the core function ran the whole task,
                %% waiting inside `waitable-set.wait' or a synchronous copy,
                %% and handed its result to `task.return'.
                {{ok, []}, none} -> {done, deliver(Mode, Result, returned())};
                {{ok, [Status]}, _} ->
                    drive(Mode, Result, Callback, Status, ?ASYNC_BUDGET);
                {{ok, _}, _}          -> {error, {async_bad_status, LiftName}};
                {{error, _} = Err, _} -> Err
            end
        catch
            Class:Reason:Stack ->
                wasm_async:end_task(),
                erlang:raise(Class, Reason, Stack)
        end,
    case Outcome of
        %% The task runs on in the frame, which stays open.
        {pending, Value} -> Value;
        %% A started call's result may hold what the host reads next (a
        %% response's body); the frame stays until `pump/2' or `destroy/1'.
        {done, Value} when Mode =/= finish -> ok = wasm_async:leave_call(), Value;
        {done, Value}    -> wasm_async:end_task(), Value;
        {error, _} = Failed -> wasm_async:end_task(), Failed
    end.

%% A stackful lift runs its whole task in one core call. Called from another
%% component it gets a stack of its own, a fiber, so that it can wait for what
%% its caller does next; any other call runs here.
call_lift(Inst, LiftName, CoreArgs, none, nested) ->
    case wasm_async:start_fiber(fun() -> wasm:call(Inst, LiftName, CoreArgs) end) of
        {done, Result} -> Result;
        Other -> Other
    end;
call_lift(Inst, LiftName, CoreArgs, _Callback, _Mode) ->
    wasm_async:guest_call(fun() -> wasm:call(Inst, LiftName, CoreArgs) end).

returned() ->
    case wasm_async:take_return() of
        {ok, Value} -> {ok, Value};
        undefined   -> {ok, undefined}
    end.

%% A finished call reads a returned future or stream to its end before the
%% frame goes. A started one hands the host its end instead.
deliver(finish, Result, Res) -> finish_async(Result, Res);
deliver(start, Result, {ok, H} = Res) when element(1, Result) =:= stream;
                                           element(1, Result) =:= future ->
    ok = wasm_async:host_reader(H),
    Res;
deliver(start, _Result, Res) -> Res;
%% A call from another component: what it returns is the caller's.
deliver(nested, _Result, Res) -> Res.

%% When the result is itself a `future<T>`/`stream<T>` the guest produced and returned,
%% `task.return` handed back its readable handle; read the value the guest wrote before
%% the task frame is torn down. Any other result passes straight through.
finish_async({future, _}, {ok, Handle}) -> produced(Handle);
finish_async({stream, _}, {ok, Handle}) -> produced(Handle);
finish_async(_Result, Res)              -> Res.

produced(Handle) ->
    case wasm_async:take_produced(Handle) of
        {ok, Value} -> {ok, Value};
        error       -> {ok, undefined}
    end.

%% Drive the callback loop from a callee status. The status is an unsigned i32 packing
%% `code | (waitable_set << 4)`; mask before extracting so a set index with the top bit
%% set does not read as negative. The budget bounds total turns (a runaway guard, not a
%% progress check - a stream legitimately takes many turns). Started, a task that has
%% resolved and asks to wait or yield is left running in the frame.
drive(_Mode, _Result, _Callback, _Status, 0) ->
    {error, async_budget_exhausted};
drive(Mode, Result, Callback, Status, Budget) ->
    Bits = Status band 16#FFFFFFFF,
    case {Bits band 16#F, Bits bsr 4} of
        {0, _} ->
            {done, deliver(Mode, Result, returned())};
        {Code, Set} when Mode =/= finish, Code =:= 1 orelse Code =:= 2 ->
            case wasm_async:resolved() of
                {ok, _} ->
                    Res = deliver(Mode, Result, returned()),
                    _ = wasm_async:suspend_task(Callback, Code, Set, Budget),
                    {pending, Res};
                %% Called by another component and not resolved: the task
                %% waits in the frame, and the call is a subtask for it.
                undefined when Mode =:= nested ->
                    Id = wasm_async:suspend_task(Callback, Code, Set, Budget),
                    {pending, {pending_task, Id}};
                undefined ->
                    turn(Mode, Result, Callback, Code, Set, Budget)
            end;
        {Code, Set} when Code =:= 1; Code =:= 2 ->
            turn(Mode, Result, Callback, Code, Set, Budget);
        {Other, _} ->
            {error, {async_bad_status, Other}}
    end.

turn(Mode, Result, Callback, 1, _Set, Budget) ->
    resume(Mode, Result, Callback, [0, 0, 0], Budget);
turn(Mode, Result, Callback, 2, Set, Budget) ->
    case wasm_async:wait_on_set(Set) of
        {event, EC, W, P} -> resume(Mode, Result, Callback, [EC, W, P], Budget);
        {error, _} = Err  -> Err
    end.

%% Re-enter the guest through its callback with an event triple. A stackful lift
%% has no callback and returns no status, so it never reaches here.
resume(Mode, Result, {CbInst, CbName}, Args, Budget) ->
    case wasm_async:guest_call(fun() -> wasm:call(CbInst, CbName, Args) end) of
        {ok, [Status]} -> drive(Mode, Result, {CbInst, CbName}, Status, Budget - 1);
        {ok, _}        -> {error, async_bad_result};
        {error, _} = E -> E
    end.

%% Lower an async call's parameters: a `future<T>`/`stream<T>` argument becomes the
%% readable end of a waitable (an i32 handle the guest reads from), fed eagerly, queued
%% before-WAIT, or by a spawned producer; any other parameter lowers by its descriptor.
prepare_async_params(Params, Args) ->
    lists:unzip([prepare_async_param(P, A) || {P, A} <- lists:zip(Params, Args)]).

%% An end that already exists, passed from one component to another.
prepare_async_param({Kind, _}, {'end', H}) when Kind =:= future; Kind =:= stream ->
    {handle, H};
prepare_async_param({future, Desc}, {producer, PFun}) ->
    H = wasm_async:new_future_channel(Desc),
    ok = wasm_async:register_producer(H, PFun),
    {handle, H};
prepare_async_param({future, Desc}, {ready_before, Value}) ->
    H = wasm_async:new_future_channel(Desc),
    ok = wasm_async:deliver_before(H, {value, Value}),
    {handle, H};
prepare_async_param({future, Desc}, Value) ->
    {handle, wasm_async:new_future_readable(Desc, Value)};
prepare_async_param({stream, Desc}, {producer, PFun}) ->
    H = wasm_async:new_stream_channel(Desc),
    ok = wasm_async:register_producer(H, PFun),
    {handle, H};
prepare_async_param({stream, Desc}, {ready_before, Bin}) ->
    H = wasm_async:new_stream_channel(Desc),
    ok = wasm_async:deliver_before(H, {data, Bin}),
    ok = wasm_async:deliver_before(H, close),
    {handle, H};
prepare_async_param({stream, Desc}, Elements) ->
    {handle, wasm_async:new_stream_readable(Desc, Elements)};
prepare_async_param(Desc, Value) ->
    {Desc, Value}.

%% The core function an async export lifts and the callback that resumes its
%% task (`none' for a stackful lift): the ones its `canon lift' declares, as
%% the linker resolved them, else found by the names toolchains give them.
async_entry(#{composed := true}, _Export) ->
    error;
async_entry(I, Export) ->
    case maps:find(Export, maps:get(async_targets, I, #{})) of
        {ok, #{lift := {Inst, LiftName}, callback := Cb}} ->
            {ok, Inst, LiftName, Cb};
        error ->
            case async_lift_name(I, Export) of
                {ok, LiftName} ->
                    {ok, core_with_export(I, LiftName), LiftName,
                     async_callback(I, LiftName)};
                error -> error
            end
    end.

%% The `[callback]<lift>` core function that resumes the async task, on whichever core
%% carries it; `none` when the lift has no callback (the stackful form).
async_callback(I, LiftName) ->
    CbName = <<"[callback]", LiftName/binary>>,
    case [C || C <- cores_of(I), maps:is_key(CbName, wasm:exports(C))] of
        [CbInst | _] -> {CbInst, CbName};
        []           -> none
    end.

%% The `[async-lift]<iface>#<fn>` (or `[async-lift]<fn>`) core function a component's
%% async export lifts from, found across the built cores (the lift often lives on a
%% core other than the entry). The component export names the interface or function;
%% the lift core export prefixes it with `[async-lift]`.
async_lift_name(I, Export) ->
    Prefix = <<"[async-lift]", Export/binary>>,
    Names = lists:append([maps:keys(wasm:exports(C)) || C <- cores_of(I)]),
    case [N || N <- Names, is_async_lift(N, Prefix)] of
        [Name | _] -> {ok, Name};
        []         -> error
    end.

%% A core export is this export's async lift when it is exactly `[async-lift]Export`
%% or `[async-lift]Export#<fn>` (an interface export names the function after `#`).
is_async_lift(Name, Prefix) ->
    Name =:= Prefix orelse
        case Name of
            <<Prefix:(byte_size(Prefix))/binary, $#, _/binary>> -> true;
            _                                                   -> false
        end.

%% The core instance that exports `CoreName`: the entry core when it carries it
%% (the common single-core path), else the first other core that does, falling back
%% to the entry so the existing `unknown_export` value is what surfaces.
core_with_export(#{core := Entry} = I, CoreName) ->
    case maps:is_key(CoreName, wasm:exports(Entry)) of
        true  -> Entry;
        false ->
            case [C || C <- cores_of(I), maps:is_key(CoreName, wasm:exports(C))] of
                [C | _] -> C;
                []      -> Entry
            end
    end.

%% A `none` result (an export that returns nothing) lifts to `undefined`.
lift_call_result(_Inst, none, _CoreResults) -> undefined;
lift_call_result(Inst, Result, CoreResults) ->
    wasm_canon:lift_result(Inst, Result, CoreResults).

%%% ------------------------------------------------ host imports and drops ---

-doc """
Wrap a typed host function as an import, handling the Canonical ABI both ways.

`Sig` is `{Params, Result}` of value descriptors. The returned raw import lifts
the guest's flat arguments to Erlang terms, calls `Fun(Terms)`, and lowers the
result -- into the guest's return area for a by-memory result (a `string`, a
`list`, a `record`), or flat for a small one. `Result` may be `none` for a
function that returns nothing.
""".
-spec import_fun({[wasm_canon:desc()], wasm_canon:desc() | none},
                 fun(([term()]) -> term())) -> function().
import_fun({Params, Result}, Fun) ->
    fun(Ctx, Flats) ->
        Inst = maps:get(instance, Ctx),
        {Terms, Rest} = wasm_canon:lift_params(Inst, Params, Flats),
        Value = Fun(Terms),
        ok = wasm_canon:check_host_result(Result, Value),
        lower_import_result(Inst, Result, Rest, Value)
    end.

lower_import_result(_Inst, none, _Rest, _Value) ->
    {ok, []};
lower_import_result(Inst, Result, Rest, Value) ->
    case wasm_canon:result_via_memory(Result) of
        true ->
            [RetPtr] = Rest,
            ok = wasm_canon:store_value(Inst, Result, RetPtr, Value),
            {ok, []};
        false ->
            {ok, wasm_canon:lower_value(Inst, Result, Value)}
    end.

-doc """
Drop a resource handle the host holds, running the resource's destructor.

`DtorExport` is the destructor's export, the resource's interface-qualified
prefix followed by `[dtor]<res>`, e.g. `example:counter/counters#[dtor]counter`.
The handle must be live, held by the host, and of the type that destructor
destroys; otherwise the answer is a `resource_not_live` or `resource_wrong_type`
trap and the destructor is not called. On success the handle is removed from
the instance's table, the destructor runs with the guest's representation, and
its result is answered: `ok`, or the trap it raised.
""".
-spec drop_resource(instance(), binary(), non_neg_integer()) ->
          ok | {error, term()}.
drop_resource(#{composed := true, insts := Insts}, DtorExport, Handle) ->
    case [Sub || {instance, Sub} <- maps:values(Insts),
                 provides(Sub, DtorExport)] of
        [Sub | _] -> drop_resource(Sub, DtorExport, Handle);
        []        -> {error, {unknown_export, DtorExport}}
    end;
drop_resource(#{core := _} = I, DtorExport, Handle) ->
    wasm_error:capture(
      fun() ->
          case provides(I, DtorExport) of
              true  -> drop_checked(I, DtorExport, Handle);
              false -> {error, {unknown_export, DtorExport}}
          end
      end).

drop_checked(#{res_id := Id} = I, DtorExport, Handle) ->
    {Inst, CoreName} = target_for(I, DtorExport),
    Rt = maps:get(DtorExport, maps:get(res_dtors, I, #{}), undefined),
    case wasm_resources:exists(Id) of
        true  -> drop_live(Id, Rt, Inst, CoreName, Handle);
        %% No table: answer what the destroyed (or unowned) instance answers.
        false -> call_guest_dtor(Inst, CoreName, Handle)
    end.

drop_live(Id, Rt, Inst, CoreName, Handle) ->
    wasm_resources:with_instance(
      Id,
      fun() ->
          call_guest_dtor(Inst, CoreName,
                          wasm_resources:host_drop(Id, Rt, Handle))
      end).

call_guest_dtor(Inst, CoreName, Rep) ->
    case wasm:call(Inst, CoreName, [Rep]) of
        {ok, _}        -> ok;
        {error, _} = E -> E
    end.

%% Whether an instance has a core function for `Export`.
provides(#{composed := true, insts := Insts}, Export) ->
    lists:any(fun({instance, Sub}) -> provides(Sub, Export);
                 (_Other)          -> false
              end, maps:values(Insts));
provides(#{core := _} = I, Export) ->
    {Inst, CoreName} = target_for(I, Export),
    maps:is_key(CoreName, wasm:exports(Inst)).

%%% ------------------------------------------------------ import resolution ---

%% Key each core import to a provider. A real component imports versioned ids
%% (`wasi:io/streams@0.2.0`) while the host is keyed bare (`wasi:io/streams`), so
%% resolution strips the version. WASI 0.3 is the exception: its interfaces have
%% the names of 0.2's and other functions, and one component imports both (the
%% wasip1 adapter brings 0.2), so a `0.3.x' import is keyed `Interface@0.3' and
%% never falls back to the bare 0.2 key. An explicit provider wins over an auto
%% resource intrinsic, so a host-owned resource's `[resource-drop]` reaches the
%% host table rather than the guest's identity table. A core import with no
%% provider is left out, and instantiation refuses it, as before.
resolve_imports(CoreImports, Explicit, Auto, Implemented) ->
    maps:from_list(
      lists:filtermap(
        fun({Mod, Field} = Key) ->
            case find_provider(Mod, Field, Explicit, Auto, Implemented) of
                undefined -> false;
                Provider  -> {true, {Key, Provider}}
            end
        end, CoreImports)).

%% An import is found by its own name first. One that implements an interface
%% (`(import "primary" (implements "wasi:keyvalue/store") ...)') is then found
%% by that interface, so a host can serve two such imports apart or both alike.
find_provider(Mod, Field, Explicit, Auto, Implemented) ->
    case maps:find({host_key(Mod), Field}, Explicit) of
        {ok, Provider} ->
            Provider;
        error ->
            case Implemented of
                #{Mod := Iface} ->
                    case maps:find({host_key(Iface), Field}, Explicit) of
                        {ok, Provider} -> Provider;
                        error -> maps:get({Mod, Field}, Auto, undefined)
                    end;
                #{} ->
                    maps:get({Mod, Field}, Auto, undefined)
            end
    end.

%% The interface each import implements, by its name (`implements').
implemented(#{sec := Sec} = Decoded) ->
    pre(implemented, Decoded,
        fun() -> wasm_component_types:import_attributes(Sec) end).

%% The core function an async host import binds to (`wasm_component_link`
%% does the same for the cores it builds).
provider({async_import, Sig, Fun}) -> wasm_async:async_lower(Sig, Fun);
provider({async_import, Sig, Fun, {producer, PFun}}) ->
    wasm_async:async_lower(Sig, Fun, PFun);
provider(Provider) -> Provider.

%% The host-map interface key an imported interface id resolves to:
%% `namespace:package/interface` with its version removed, except a 0.3
%% version, which keeps `@0.3`.
host_key(Id) ->
    case binary:split(Id, <<"@">>) of
        [Base, <<"0.3", Rest/binary>>] when Rest =:= <<>>;
                                            binary_part(Rest, 0, 1) =:= <<".">> ->
            <<Base/binary, "@0.3">>;
        [Base, _Version] -> Base;
        _                -> Id
    end.

%%% -------------------------------------------------------- resource table ---

%% For each resource built-in the core module imports, a host function backed by
%% the instance's handle table (see wasm_resources). `[resource-new]` mints a
%% handle for the representation the guest gives it, `[resource-rep]` answers
%% the representation behind a live handle of its type, and `[resource-drop]`
%% removes the handle and runs the destructor. `Res` gives each built-in's
%% resource type, read from the graph; one it does not cover is checked for
%% liveness only.
resource_imports(Imports, Res) ->
    Types = maps:get(intrinsics, Res, #{}),
    maps:from_list([{Key, intrinsic(Key, maps:get(Key, Types, none))}
                    || {_Mod, Field} = Key <- Imports, is_intrinsic(Field)]).

is_intrinsic(Field) ->
    lists:any(fun(P) -> binary:match(Field, P) =/= nomatch end,
              [<<"[resource-new]">>, <<"[resource-drop]">>,
               <<"[resource-rep]">>]).

intrinsic({_Mod, Field} = Key, Typed) ->
    Rt = case Typed of
             {_Kind, T} -> T;
             none       -> undefined
         end,
    case intrinsic_kind(Field) of
        new  -> fun(_Ctx, [Rep]) -> {ok, [wasm_resources:new(Rt, Rep)]} end;
        rep  -> fun(_Ctx, [H])   -> {ok, [wasm_resources:rep(Rt, H)]} end;
        drop -> Dtor = dtor_name(Key, Rt),
                fun(Ctx, [H]) -> intrinsic_drop(Ctx, Rt, Dtor, H) end
    end.

%% A guest drop of a handle it holds: a double drop, a use-after-drop or a
%% never-minted handle traps. The destructor of a resource defined here runs
%% with the representation; one that stands for another component's resource is
%% released there.
intrinsic_drop(Ctx, Rt, Dtor, H) ->
    case wasm_resources:drop(Rt, H) of
        remote -> {ok, []};
        Rep    -> run_named_dtor(Ctx, Dtor, Rep), {ok, []}
    end.

%% The destructor the toolchain exports for a resource the component defines:
%% `[resource-drop]<res>` imported from `[export]<iface>` is destroyed by the
%% core export `<iface>#[dtor]<res>`. `none` for a type defined elsewhere.
dtor_name(_Key, undefined) ->
    none;
dtor_name({<<"[export]", Iface/binary>>, <<"[resource-drop]", Res/binary>>},
          _Rt) ->
    <<Iface/binary, "#[dtor]", Res/binary>>;
dtor_name(_Key, _Rt) ->
    none.

run_named_dtor(_Ctx, none, _Rep) ->
    ok;
run_named_dtor(#{instance := Inst}, Dtor, Rep) ->
    case maps:is_key(Dtor, wasm:exports(Inst)) of
        true  -> _ = wasm:call(Inst, Dtor, [Rep]), ok;
        false -> ok
    end;
run_named_dtor(_Ctx, _Dtor, _Rep) ->
    ok.

intrinsic_kind(Field) ->
    case binary:match(Field, <<"[resource-new]">>) of
        nomatch ->
            case binary:match(Field, <<"[resource-drop]">>) of
                nomatch -> rep;
                _       -> drop
            end;
        _ -> new
    end.

%%% -------------------------------------------------- host resource table ---

%% A resource the host owns, kept in the instance-owning process (host imports
%% run there, like the identity table above). A WASI 0.2 world mints a handle
%% here when it returns an `own`, dispatches methods by looking the handle up,
%% and drops it on `[resource-drop]`. Separate from the identity table: a
%% host-owned resource has state and its own handle space.

-doc """
Mint a fresh host-owned resource handle carrying `State`, tagged `Tag`.

The table is per-process, shared by every instance in the process; `destroy`
sweeps all of it, so the contract is one live instance per process (see `destroy/2`).
""".
-spec host_new(atom(), term()) -> pos_integer().
host_new(Tag, State) ->
    Table = host_table(),
    case get(?HOST_LIMIT) of
        Limit when is_integer(Limit), map_size(Table) >= Limit ->
            %% Over the cap: refuse rather than grow without bound. It surfaces as a
            %% resource-limit trap (a guest cannot recover host memory it exhausted),
            %% the same boundary wasmtime enforces.
            wasm_error:trap(resource_limit_reached, #{limit => Limit});
        _ ->
            Handle = case get(?HOST_NEXT) of undefined -> 1; N -> N end,
            put(?HOST_NEXT, Handle + 1),
            put(?HOST, maps:put(Handle, {Tag, State}, Table)),
            Handle
    end.

-doc "The tag and state behind a host handle, or `error` if it is not live.".
-spec host_get(pos_integer()) -> {ok, {atom(), term()}} | error.
host_get(Handle) ->
    maps:find(Handle, host_table()).

-doc "Replace the state behind a live host handle, keeping its tag.".
-spec host_update(pos_integer(), term()) -> ok.
host_update(Handle, State) ->
    case maps:find(Handle, host_table()) of
        {ok, {Tag, _Old}} ->
            put(?HOST, maps:put(Handle, {Tag, State}, host_table())),
            ok;
        error ->
            ok
    end.

-doc "Drop a host handle. A miss (double drop, unknown handle) is a no-op.".
-spec host_drop(pos_integer()) -> ok.
host_drop(Handle) ->
    _ = erase(?HOST_ORIGIN(Handle)),
    put(?HOST, maps:remove(Handle, host_table())),
    ok.

-doc """
As `host_new/2`, saying where the entry came from: an origin the host can make
the entry again from, for another instance, as a restore does. WASI's stdio
streams and preopened directories have one; nothing else does.
""".
-spec host_new(atom(), term(), term()) -> pos_integer().
host_new(Tag, State, Origin) ->
    H = host_new(Tag, State),
    put(?HOST_ORIGIN(H), {Origin, State}),
    H.

-doc "The live host handles in this process, for tests and teardown checks.".
-spec host_live() -> [pos_integer()].
host_live() ->
    lists:sort(maps:keys(host_table())).

host_table() ->
    case get(?HOST) of
        undefined -> #{};
        Map       -> Map
    end.

%%% --------------------------------------------------------------- helpers ---

%% Post-return frees the guest memory the result was lifted from. It runs the function the
%% lift DECLARED (not `cabi_post_<export>` by name), passing the core result the same way
%% the lift consumed it; a lift that declares none has no cleanup. A trap during cleanup
%% is a defined failure of the call, not swallowed (the Canonical ABI traps it).
run_post_return(_Inst, none, _CoreResults) ->
    ok;
run_post_return(Inst, Name, CoreResults) ->
    case wasm_canon:no_leave(fun() -> wasm:call(Inst, Name, CoreResults) end) of
        {ok, _}    -> ok;
        %% The call fails with the trap itself, naming the post-return.
        {error, #{ctx := Ctx} = E} when is_map(Ctx) ->
            throw({wasm_error, E#{ctx := Ctx#{post_return => Name}}});
        {error, E} ->
            wasm_error:trap({host_error, {post_return_failed, Name, E}}, #{})
    end.
