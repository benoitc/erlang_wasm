-module(wasm_component_types).
-moduledoc """
Decode a component's type section into `wasm_canon` value descriptors.

Composition needs the signature of each function an interface offers: to bridge one
component's import onto another's export, the runtime lifts and lowers the call, and that
needs the parameter and result descriptors. Nothing else derives a signature from the
binary (a direct component call takes the signature from its caller), so this module reads
the component type section (`0x07`) and the import section (`0x0a`) and resolves, for each
imported interface, its functions' signatures.

It decodes the primitives, the aggregates (list, record, tuple, variant, enum,
flags, option, result), resource handles and the async `future`, `stream` and
`error-context`; any other byte is read as an index into the type space.

`wasm_component:describe/1` reads the same types with their names kept:
`func_type/2` for a function type, with its parameter names, and `imports/2`
for the imported interfaces in the order the binary lists them.
""".

-include("wasm_component.hrl").

-export([plain_name/1, label/1, extern_name/1, forwarded_funcs/1]).
-export([import_attributes/1, check_attributes/3]).
-export([import_interfaces/1, type_space/1, func_sig/2,
         value_desc/2, resource_dtors/1]).
-export([func_type/2, imports/2, strict_type_space/1]).

-export_type([sig/0, func_type/0, attributes/0]).

%% What an import or export name may carry beside the name itself:
%% `implements' (the interface an instance with a plain name implements),
%% `version_suffix' and `external_id', each at most once.
-type attributes() :: #{implements => binary(), version_suffix => binary(),
                        external_id => binary()}.

%% The key types a `map' may have.
-define(MAP_KEYS, [bool, s8, u8, s16, u16, s32, u32, s64, u64, char, string]).

%% The component instances the type space has walked, and each imported one's
%% instance type, kept beside the type indices.
-define(INST_COUNT, {'$component_instances'}).
-define(INST(N), {'$component_instance', N}).

-type valdesc() :: wasm_canon:desc().
-type sig() :: {[valdesc()], valdesc() | none}.
%% A function type as `describe/1' gives it: the parameters with their
%% names, the result, and whether the type is `async'. Several named
%% results, which only an older encoding has, are `{named, [{Name, Desc}]}'.
-type func_type() :: #{params := [{binary(), valdesc()}],
                       result := valdesc() | none
                               | {named, [{binary(), valdesc()}]},
                       async := boolean()}.

%% A decoded type: a function, an instance (its exports), or a bare value type. Only what
%% composition consults is modelled; other type forms are kept opaque. A
%% function keeps its parameter names and whether it is `async' for
%% `describe/1'; a signature (`sig()') drops both.
-type typedef() :: {func, [{binary(), valdesc()}],
                    valdesc() | none | {named, [{binary(), valdesc()}]},
                    boolean()}
                 | {instance, [{binary() | {type, binary()}, typedef()}]}
                 | {value, valdesc()}
                 | {resource, non_neg_integer() | none}
                 | other.


-doc """
The imported interfaces of a component and each of their functions' signatures.

`Sec` is the component's section stream (the bytes after the 8-byte preamble). Returns
`#{InterfaceName => #{FuncName => sig()}}` for every import whose extern is an instance
(an interface). An import that is a bare function is returned under the interface name
with a single `FuncName` equal to the import name.
""".
-spec import_interfaces(binary()) ->
          {ok, #{binary() => #{binary() => sig()}}} | {error, term()}.
import_interfaces(Sec) ->
    wasm_error:capture(
      fun() ->
          %% Types and imports can each come in several sections, a type an
          %% import names in a later one: every section counts its own
          %% entries, and the type space numbers them all in order.
          Types = type_space(Sec),
          {ok, lists:foldl(fun(Imports, Acc) ->
                                   maps:merge(Acc, resolve_imports(Imports, Types))
                           end, #{}, sections(?SEC_COMP_IMPORT, Sec))}
      end).

-doc """
For a component of only types, imports and exports, as wit-component writes to
export an interface: each exported function that is a function it imports,
`[{ExportName, ImportName}]` in the order it exports them. A component with
anything else gives `[]`.
""".
-spec forwarded_funcs(binary()) -> [{binary(), binary()}].
forwarded_funcs(Sec) ->
    try forwarded(Sec, 0, #{}, [])
    catch _:_ -> []
    end.

forwarded(<<>>, _N, _Imported, Acc) ->
    lists:reverse(Acc);
forwarded(<<SecId, Rest0/binary>>, N, Imported, Acc) ->
    {Size, Rest1} = wasm_leb128:u32(Rest0),
    <<Content:Size/binary, Rest2/binary>> = Rest1,
    case SecId of
        Id when Id =:= 0; Id =:= ?SEC_TYPE ->
            forwarded(Rest2, N, Imported, Acc);
        ?SEC_COMP_IMPORT ->
            {Count, R} = wasm_leb128:u32(Content),
            {N1, Imported1} = import_funcs(Count, R, N, Imported),
            forwarded(Rest2, N1, Imported1, Acc);
        ?SEC_EXPORT ->
            {Count, R} = wasm_leb128:u32(Content),
            {N1, Acc1} = export_funcs(Count, R, N, Imported, Acc),
            forwarded(Rest2, N1, Imported, Acc1);
        _ ->
            []
    end.

import_funcs(0, _Bin, N, Imported) ->
    {N, Imported};
import_funcs(K, Bin, N, Imported) ->
    {Name, R0} = label(Bin),
    case externdesc(R0) of
        {{func, _}, R1} -> import_funcs(K - 1, R1, N + 1, Imported#{N => Name});
        {_, R1} -> import_funcs(K - 1, R1, N, Imported)
    end.

%% A function export also takes the next function index.
export_funcs(0, _Bin, N, _Imported, Acc) ->
    {N, Acc};
export_funcs(K, Bin, N, Imported, Acc) ->
    {Name, R0} = label(Bin),
    {Sort, R1} = sort(R0),
    {Idx, R2} = wasm_leb128:u32(R1),
    R3 = skip_ascription(R2),
    case {Sort, R0} of
        {other, <<16#01, _/binary>>} ->
            Acc1 = case maps:find(Idx, Imported) of
                       {ok, Imp} -> [{Name, Imp} | Acc];
                       error -> Acc
                   end,
            export_funcs(K - 1, R3, N + 1, Imported, Acc1);
        _ ->
            export_funcs(K - 1, R3, N, Imported, Acc)
    end.

%% The content of every section with id `Id', each on its own.
sections(Id, Sec) ->
    sections(Id, Sec, []).

sections(_Id, <<>>, Acc) ->
    lists:reverse(Acc);
sections(Id, <<SecId, Rest0/binary>>, Acc) ->
    {Size, Rest1} = wasm_leb128:u32(Rest0),
    <<Content:Size/binary, Rest2/binary>> = Rest1,
    case SecId of
        Id -> sections(Id, Rest2, [Content | Acc]);
        _  -> sections(Id, Rest2, Acc)
    end.

-doc """
The component's whole type index space, every type section included.

A component's type indices are assigned, in section order, by every type
definition, every type imported, every type aliased and every type exported (an
export of a type introduces a new index for it). The signature of a lifted
function, and the resource type an `own`/`borrow` in it names, are indices into
this space, so a caller that checks resource handles against an export's real
signature needs all of it. An entry that is not a definition (an import, alias
or export) is `other`, but for a type imported or exported as equal to a value
type, which is that value type. Tolerant: a section this decoder cannot read
yields `#{}`, never a partial space whose indices would be wrong.
""".
-spec type_space(binary()) -> #{non_neg_integer() => typedef()}.
type_space(Sec) ->
    try
        type_sections(Sec, 0, #{})
    catch
        _:_ -> #{}
    end.

-doc """
As `type_space/1`, for a reader that must not guess: a section this decoder
cannot read throws a `malformed` error with kind `unsupported_type`, which
`wasm_error:capture/1` turns into a value.
""".
-spec strict_type_space(binary()) -> #{non_neg_integer() => typedef()}.
strict_type_space(Sec) ->
    try
        type_sections(Sec, 0, #{})
    catch
        _:_ ->
            wasm_error:malformed(unsupported_type,
                                 <<"a type this runtime cannot read">>, #{})
    end.

type_sections(<<>>, _Idx, Acc) ->
    Acc;
type_sections(<<SecId, Rest0/binary>>, Idx, Acc) ->
    {Size, Rest1} = wasm_leb128:u32(Rest0),
    <<Content:Size/binary, Rest2/binary>> = Rest1,
    {Idx1, Acc1} = type_section(SecId, Content, Idx, Acc),
    type_sections(Rest2, Idx1, Acc1).

type_section(?SEC_TYPE, Content, Idx, Acc) ->
    {Count, Rest} = wasm_leb128:u32(Content),
    each(Count, Rest, {Idx, Acc},
         fun(Bin, {I, A}) ->
             {Def, R} = deftype(Bin, A),
             ok = check_maps(Def, A),
             {R, {I + 1, A#{I => Def}}}
         end);
type_section(?SEC_ALIAS, Content, Idx, Acc) ->
    {Count, Rest} = wasm_leb128:u32(Content),
    each(Count, Rest, {Idx, Acc},
         fun(Bin, {I, A} = IA) ->
             case alias_export_type(Bin) of
                 {ok, Inst, Name, R} ->
                     {R, {I + 1, A#{I => instance_type_export(Inst, Name, A)}}};
                 error ->
                     {Sort, R} = alias_decl(Bin),
                     {R, other_if_type(Sort, IA)}
             end
         end);
%% Component instances are numbered as the type space walks them, so an alias
%% of an instance's exported type can find that instance's type.
type_section(?SEC_COMP_INSTANCE, Content, Idx, Acc) ->
    {Count, _} = wasm_leb128:u32(Content),
    {Idx, Acc#{?INST_COUNT => instances(Acc) + Count}};
%% A type imported or exported as equal to a value type the component has
%% (`(import "point" (type (eq 0)))', what a world's own record gets from
%% `wasm-tools component new') is that value type at its new index, so a
%% function that names it lays it out. A resource stays `other': its handles
%% are checked by the index the component defines it at.
type_section(?SEC_COMP_IMPORT, Content, Idx, Acc) ->
    {Count, Rest} = wasm_leb128:u32(Content),
    each(Count, Rest, {Idx, Acc},
         fun(Bin, {I, A} = IA) ->
             {Name, Attrs, R0} = extern_name(Bin),
             {Extern, R1} = externdesc(R0),
             ok = check_attributes(Name, Attrs,
                                   element(1, Extern) =:= instance),
             case Extern of
                 {instance, TypeIdx} ->
                     N = instances(A),
                     {R1, {I, A#{?INST_COUNT => N + 1, ?INST(N) => TypeIdx}}};
                 {type, {eq, Eq}} ->
                     {R1, {I + 1, A#{I => same_value(Eq, A)}}};
                 _ ->
                     {R1, other_if_type(extern_sort(Extern), IA)}
             end
         end);
type_section(?SEC_EXPORT, Content, Idx, Acc) ->
    {Count, Rest} = wasm_leb128:u32(Content),
    each(Count, Rest, {Idx, Acc},
         fun(Bin, {I, A} = IA) ->
             {Name, Attrs, R0} = extern_name(Bin),
             %% An instance's sort byte, which `sort/1' does not tell apart.
             ok = check_attributes(Name, Attrs, binary:first(R0) =:= 16#05),
             {Sort, R1} = sort(R0),
             {SortIdx, R2} = wasm_leb128:u32(R1),
             case Sort of
                 type -> {skip_ascription(R2),
                          {I + 1, A#{I => same_value(SortIdx, A)}}};
                 _ -> {skip_ascription(R2), IA}
             end
         end);
type_section(_Other, _Content, Idx, Acc) ->
    {Idx, Acc}.

-doc """
The signature of function type `Idx` in a type space from `type_space/1`, every
type reference in it resolved, or `error` when `Idx` is not a function type.
""".
-spec func_sig(non_neg_integer(), #{non_neg_integer() => typedef()}) ->
          {ok, sig()} | error.
func_sig(Idx, Types) ->
    case maps:get(Idx, Types, undefined) of
        {func, _Params, _Result, _Async} = F -> {ok, global_sig(F, Types)};
        _                                    -> error
    end.

-doc """
As `func_sig/2`, with the parameter names, the whole result and whether the
type is `async`, for `wasm_component:describe/1`.
""".
-spec func_type(non_neg_integer(), #{non_neg_integer() => typedef()}) ->
          {ok, func_type()} | error.
func_type(Idx, Types) ->
    case maps:get(Idx, Types, undefined) of
        {func, _, _, _} = F -> {ok, func_type_of(resolve_def(F, Types))};
        _                   -> error
    end.

func_type_of({func, Params, Result, Async}) ->
    #{params => Params, result => Result, async => Async}.

%% Every type reference in a function type replaced by what it names.
resolve_def({func, Params, Result, Async}, Types) ->
    {func, [{N, resolve(D, Types)} || {N, D} <- Params],
     resolve_result(Result, Types), Async}.

resolve_result({named, Named}, Types) ->
    {named, [{N, resolve(D, Types)} || {N, D} <- Named]};
resolve_result(Result, Types) ->
    resolve(Result, Types).

-doc """
The value descriptor at type index `Idx` of a `type_space/1` table, with every
type reference in it resolved; `error` when the index holds no value type.
""".
-spec value_desc(non_neg_integer(), #{non_neg_integer() => typedef()}) ->
          {ok, valdesc()} | error.
value_desc(Idx, Types) ->
    case resolve({typeref, Idx}, Types) of
        {typeref, _} -> error;
        Desc         -> {ok, Desc}
    end.

%% Fold `Fun(Bin, Acc) -> {Rest, Acc}` over a vector of `Count` entries.
each(0, _Bin, Acc, _Fun) ->
    Acc;
each(N, Bin, Acc, Fun) ->
    {Rest, Acc1} = Fun(Bin, Acc),
    each(N - 1, Rest, Acc1, Fun).

instances(A) -> maps:get(?INST_COUNT, A, 0).

%% `alias export <instance> <name>` of sort type: the instance and the name.
alias_export_type(<<16#03, 16#00, Rest0/binary>>) ->
    {Inst, Rest1} = wasm_leb128:u32(Rest0),
    {Name, Rest2} = plain_name(Rest1),
    {ok, Inst, Name, Rest2};
alias_export_type(_) ->
    error.

%% The definition an imported instance's type gives the type it exports as
%% `Name`, or `other` when it is a resource or the instance's type is unknown.
instance_type_export(Inst, Name, A) ->
    case maps:find(?INST(Inst), A) of
        {ok, TypeIdx} ->
            case maps:get(TypeIdx, A, other) of
                {instance, Exports} ->
                    proplists:get_value({type, Name}, Exports, other);
                _ -> other
            end;
        error -> other
    end.

other_if_type(type, {I, A}) -> {I + 1, A#{I => other}};
other_if_type(_Sort, IA)    -> IA.

%% The value type at `Idx', for a type that is declared equal to it.
same_value(Idx, A) ->
    case maps:get(Idx, A, other) of
        {value, _} = V -> V;
        _ -> other
    end.

extern_sort({type, _})   -> type;
extern_sort(_Other)      -> other.

%% An export's optional type ascription: `0x00` none, `0x01 externdesc`.
skip_ascription(<<16#00, Rest/binary>>) -> Rest;
skip_ascription(<<16#01, Rest0/binary>>) ->
    {_Extern, Rest1} = externdesc(Rest0),
    Rest1.

%% A sort: `0x00 coresort` for a core sort, else one byte. Only the type sort
%% (`0x03`) matters to the type space.
sort(<<16#00, _CoreSort, Rest/binary>>) -> {core, Rest};
sort(<<16#03, Rest/binary>>)            -> {type, Rest};
sort(<<_Sort, Rest/binary>>)            -> {other, Rest}.

%% An alias: a sort and a target, `0x00 inst name` (an instance export), `0x01
%% coreinst name` (a core instance export) or `0x02 ct idx` (an outer
%% definition).
alias_decl(Bin) ->
    {Sort, Rest0} = sort(Bin),
    {Sort, alias_target(Rest0)}.

alias_target(<<16#02, Rest0/binary>>) ->
    {_Ct, Rest1} = wasm_leb128:u32(Rest0),
    {_Idx, Rest2} = wasm_leb128:u32(Rest1),
    Rest2;
alias_target(<<Kind, Rest0/binary>>) when Kind =:= 16#00; Kind =:= 16#01 ->
    {_Inst, Rest1} = wasm_leb128:u32(Rest0),
    {_Name, Rest2} = plain_name(Rest1),
    Rest2.

%%% ---------------------------------------------------------------- types ---

%% A `deftype`: `0x40` functype, `0x42` instancetype, or a value type (a primitive byte
%% or an aggregate). Component/resource type forms are consumed only enough to model them
%% as `other` where composition does not need their shape.
deftype(Bin) ->
    deftype(Bin, #{}).

%% `Outer' is the enclosing component's type space so far, which an instance
%% type's `alias outer' declarations name.
%% An async function type (`0x43') has the same parameters and result: whether
%% a call suspends is the lowering's to say, not the signature's. The flag is
%% kept for `describe/1', which has no lowering to ask for an import.
deftype(<<Tag, Rest0/binary>>, _Outer) when Tag =:= 16#40; Tag =:= 16#43 ->
    {Params, Rest1} = func_params(Rest0),
    {Result, Rest2} = func_result(Rest1),
    {{func, Params, Result, Tag =:= 16#43}, Rest2};
deftype(<<16#42, Rest0/binary>>, Outer) ->
    {Decls, Rest1} = instance_decls(Rest0, Outer),
    {{instance, Decls}, Rest1};
deftype(Bin, _Outer) ->
    deftype_1(Bin).
%% A component type: the same declarations as an instance type, plus imports.
%% Only its extent matters here (a component type is not a value or function
%% type).
deftype_1(<<16#41, Rest0/binary>>) ->
    {_Decls, Rest1} = instance_decls(Rest0),
    {other, Rest1};
%% A resource type: `0x3f`, a one-byte core rep valtype, then `0x00` (no
%% destructor) or `0x01` and the destructor's core-func index. The index lets the
%% runtime run the destructor when an owned handle of this type is dropped.
deftype_1(<<16#3f, _Rep, 16#00, Rest/binary>>) ->
    {{resource, none}, Rest};
deftype_1(<<16#3f, _Rep, 16#01, Rest0/binary>>) ->
    {Dtor, Rest1} = wasm_leb128:u32(Rest0),
    {{resource, Dtor}, Rest1};
deftype_1(Bin) ->
    {Desc, Rest} = valtype(Bin),
    {{value, Desc}, Rest}.

-doc """
Each defined resource type's destructor, as `#{TypeIndex => CoreFuncIndex}`,
from the component's section bytes or from a type space `type_space/1`
already built.

A resource type may name a core function the runtime runs when an owned handle of
that type is dropped. The indices are those of `type_space/1`, the whole type
space, so a resource defined in a later type section is found under its real
index; reading only the first section missed it, and its destructor never ran.
A resource with no destructor, or a type that is not a resource, is omitted.
Never raises.
""".
-spec resource_dtors(binary() | #{non_neg_integer() => typedef()}) ->
          #{non_neg_integer() => non_neg_integer()}.
resource_dtors(Sec) when is_binary(Sec) ->
    resource_dtors(type_space(Sec));
resource_dtors(Types) when is_map(Types) ->
    maps:filtermap(fun(_Idx, {resource, Dtor}) when is_integer(Dtor) -> {true, Dtor};
                      (_Idx, _Def) -> false
                   end, Types).

%% Function parameters: a vector of `(name, valtype)`, the names kept.
func_params(Bin) ->
    named_types(Bin).

%% The result: `0x00 valtype` (one unnamed result) or `0x01 vec<(name,
%% valtype)>`. The current encoding writes the vector only empty, for no
%% result; an older one allowed names. One named result is that result's
%% type, and several are `{named, Results}', which a signature reads as its
%% first (`plain/1').
func_result(<<16#00, Rest0/binary>>) ->
    valtype(Rest0);
func_result(<<16#01, Rest0/binary>>) ->
    case named_types(Rest0) of
        {[], Rest1} -> {none, Rest1};
        {[{_Name, Desc}], Rest1} -> {Desc, Rest1};
        {Named, Rest1} -> {{named, Named}, Rest1}
    end.

%% The single result a signature carries: what composition, the lift check
%% and the handle checks have always used, the first of several named ones.
plain({named, [{_Name, Desc} | _]}) -> Desc;
plain(Result) -> Result.

%% Instance declarations: a vector of `type` (0x01, a nested deftype), `export`
%% (0x04, a name and an externdesc), or a form consumed and ignored. A local type index
%% space accrues so an export's `func <idx>` resolves against the types declared here.
instance_decls(Bin) ->
    instance_decls(Bin, #{}).

instance_decls(Bin, Outer) ->
    {Count, Rest} = wasm_leb128:u32(Bin),
    instance_decls(Count, Rest, 0, #{}, [], Outer).

instance_decls(0, Rest, _Idx, _Local, Exports, _Outer) ->
    {lists:reverse(Exports), Rest};
instance_decls(N, <<16#01, Rest0/binary>>, Idx, Local, Exports, Outer) ->
    {Def, Rest1} = deftype(Rest0),
    ok = check_maps(Def, Local),
    instance_decls(N - 1, Rest1, Idx + 1, Local#{Idx => Def}, Exports, Outer);
%% `alias outer 1 I' of a type: the enclosing component's type I, which an
%% interface uses for a type it takes from another (`error-code' from
%% `wasi:http/types'). Resolved in the enclosing space, so its own references
%% do not read as this instance's.
instance_decls(N, <<16#02, 16#03, 16#02, Rest0/binary>>, Idx, Local, Exports, Outer) ->
    {Ct, Rest1} = wasm_leb128:u32(Rest0),
    {OuterIdx, Rest2} = wasm_leb128:u32(Rest1),
    Def = case {Ct, maps:get(OuterIdx, Outer, other)} of
              {1, {value, D}} -> {value, resolve(D, Outer)};
              {1, Other} -> Other;
              _ -> other
          end,
    instance_decls(N - 1, Rest2, Idx + 1, Local#{Idx => Def}, Exports, Outer);
instance_decls(N, <<16#04, Rest0/binary>>, Idx, Local, Exports, Outer) ->
    {_Name0, Rest1} = label(Rest0),
    {Extern, Rest2} = externdesc(Rest1),
    case Extern of
        {func, TypeIdx} ->
            %% A function export: its type lives in the instance's own (local) type
            %% space and its parameter/result types reference other local types, so
            %% resolve it against `Local`; a func export does not add a type index.
            Sig = resolve_func(TypeIdx, Local),
            instance_decls(N - 1, Rest2, Idx, Local, [{_Name0, Sig} | Exports],
                           Outer);
        {type, Bound} ->
            %% A type export introduces a type into the instance's type index space,
            %% so later `own`/`borrow` and function types line up. An `eq` export
            %% (a record, variant or alias the interface names) keeps its
            %% definition, resolved against the instance's own types, so a
            %% component that aliases it can lay it out; a resource stays opaque
            %% (own/borrow lower to an i32 handle).
            Def = case Bound of
                      {eq, I} -> maps:get(I, Local, resource);
                      _ -> resource
                  end,
            Export = case Def of
                         {value, D} -> [{{type, _Name0}, {value, resolve(D, Local)}}];
                         _ -> []
                     end,
            instance_decls(N - 1, Rest2, Idx + 1, Local#{Idx => Def},
                           Export ++ Exports, Outer);
        _ ->
            instance_decls(N - 1, Rest2, Idx, Local, Exports, Outer)
    end;
%% An alias declaration (`alias outer` to a type of the enclosing component, as
%% the toolchain emits for a type one interface takes from another) takes a type
%% index when its sort is a type, so the declarations after it stay aligned.
instance_decls(N, <<16#02, Rest0/binary>>, Idx, Local, Exports, Outer) ->
    {Sort, Rest1} = alias_decl(Rest0),
    {Idx1, Local1} = other_if_type(Sort, {Idx, Local}),
    instance_decls(N - 1, Rest1, Idx1, Local1, Exports, Outer);
%% An import declaration, which only a component type holds.
instance_decls(N, <<16#03, Rest0/binary>>, Idx, Local, Exports, Outer) ->
    {_Name, Rest1} = label(Rest0),
    {Extern, Rest2} = externdesc(Rest1),
    {Idx1, Local1} = other_if_type(extern_sort(Extern), {Idx, Local}),
    instance_decls(N - 1, Rest2, Idx1, Local1, Exports, Outer);
instance_decls(_N, <<Tag, _/binary>>, _Idx, _Local, _Exports, _Outer) ->
    %% A core type declaration: not decoded, so the walk stops here rather than
    %% misread what follows (every caller is tolerant).
    error({unsupported_instance_decl, Tag}).

%% Resolve a local func type to a concrete one, `{func, Params, Result, Async}'.
resolve_func(TypeIdx, Local) ->
    case maps:get(TypeIdx, Local, undefined) of
        {func, _, _, _} = F -> resolve_def(F, Local);
        _                   -> {func, [], none, false}
    end.

%% An externdesc: the sort byte then a type index. `0x01` func, `0x05` instance are the
%% ones composition reads; the rest are kept as their sort so a caller can ignore them.
externdesc(<<16#01, Rest0/binary>>) ->
    {Idx, Rest1} = wasm_leb128:u32(Rest0),
    {{func, Idx}, Rest1};
externdesc(<<16#05, Rest0/binary>>) ->
    {Idx, Rest1} = wasm_leb128:u32(Rest0),
    {{instance, Idx}, Rest1};
%% A type extern (`0x03`) carries a type bound, not a plain index: `0x00 <typeidx>` (eq
%% that type) or `0x01` (a subtype of resource). Consuming it exactly keeps the following
%% declarations aligned - getting this wrong is what shifted the resource type index.
externdesc(<<16#03, 16#00, Rest0/binary>>) ->
    {Idx, Rest1} = wasm_leb128:u32(Rest0),
    {{type, {eq, Idx}}, Rest1};
externdesc(<<16#03, 16#01, Rest/binary>>) ->
    {{type, sub_resource}, Rest};
%% A core module (`0x00 0x11 typeidx`) and a value (`0x02` bound: `0x00 idx` or
%% `0x01 valtype`) carry more than a sort and an index.
externdesc(<<16#00, 16#11, Rest0/binary>>) ->
    {Idx, Rest1} = wasm_leb128:u32(Rest0),
    {{core_module, Idx}, Rest1};
externdesc(<<16#02, 16#00, Rest0/binary>>) ->
    {Idx, Rest1} = wasm_leb128:u32(Rest0),
    {{value, Idx}, Rest1};
externdesc(<<16#02, 16#01, Rest0/binary>>) ->
    {Desc, Rest1} = valtype(Rest0),
    {{value, Desc}, Rest1};
externdesc(<<Sort, Rest0/binary>>) ->
    {Idx, Rest1} = wasm_leb128:u32(Rest0),
    {{Sort, Idx}, Rest1}.

%% A component-model value type: a Canonical ABI primitive (0x73..0x7f), an inline
%% type constructor (0x68..0x72), or a reference to a defined type by index (any other
%% leading byte, read as a u32). A reference is kept as `{typeref, Idx}` and resolved to a
%% concrete descriptor once the whole type table is built (`resolve/2`), since a type may
%% be referenced before this decoder has recorded it.
valtype(<<16#7f, R/binary>>) -> {bool, R};
valtype(<<16#7e, R/binary>>) -> {s8, R};
valtype(<<16#7d, R/binary>>) -> {u8, R};
valtype(<<16#7c, R/binary>>) -> {s16, R};
valtype(<<16#7b, R/binary>>) -> {u16, R};
valtype(<<16#7a, R/binary>>) -> {s32, R};
valtype(<<16#79, R/binary>>) -> {u32, R};
valtype(<<16#78, R/binary>>) -> {s64, R};
valtype(<<16#77, R/binary>>) -> {u64, R};
valtype(<<16#76, R/binary>>) -> {f32, R};
valtype(<<16#75, R/binary>>) -> {f64, R};
valtype(<<16#74, R/binary>>) -> {char, R};
valtype(<<16#73, R/binary>>) -> {string, R};
%% list<T>
valtype(<<16#70, R0/binary>>) ->
    {Elem, R1} = valtype(R0),
    {{list, Elem}, R1};
%% record { field: type, ... }
valtype(<<16#72, R0/binary>>) ->
    {Fields, R1} = named_types(R0),
    {{record, Fields}, R1};
%% tuple<T, ...>
valtype(<<16#6f, R0/binary>>) ->
    {Elems, R1} = valtype_vec(R0),
    {{tuple, Elems}, R1};
%% variant { case(name, type?), ... }
valtype(<<16#71, R0/binary>>) ->
    {Cases, R1} = variant_cases(R0),
    {{variant, Cases}, R1};
%% enum (names only)
valtype(<<16#6d, R0/binary>>) ->
    {Names, R1} = label_vec(R0),
    {{enum, Names}, R1};
%% flags (names only)
valtype(<<16#6e, R0/binary>>) ->
    {Names, R1} = label_vec(R0),
    {{flags, Names}, R1};
%% option<T>
valtype(<<16#6b, R0/binary>>) ->
    {Elem, R1} = valtype(R0),
    {{option, Elem}, R1};
%% result<ok?, err?>
valtype(<<16#6a, R0/binary>>) ->
    {Ok, R1} = opt_valtype(R0),
    {Err, R2} = opt_valtype(R1),
    {{result, Ok, Err}, R2};
%% own<rt> / borrow<rt>: a resource handle, opaque to the ABI as an i32. The
%% resource-type index is kept so the runtime can type-check and transfer the
%% handle; marshalling treats both as a bare i32 (see wasm_canon).
valtype(<<16#69, R0/binary>>) ->
    {Rt, R1} = wasm_leb128:u32(R0),
    {{own, Rt}, R1};
valtype(<<16#68, R0/binary>>) ->
    {Rt, R1} = wasm_leb128:u32(R0),
    {{borrow, Rt}, R1};
%% future<T?>, stream<T?> and error-context: async handles, each an i32 at the
%% ABI.
valtype(<<16#66, R0/binary>>) ->
    {Elem, R1} = opt_valtype(R0),
    {{stream, Elem}, R1};
valtype(<<16#65, R0/binary>>) ->
    {Elem, R1} = opt_valtype(R0),
    {{future, Elem}, R1};
valtype(<<16#64, R/binary>>) ->
    {error_context, R};
%% map<K, V>: a list of key-value pairs at the ABI. `check_maps/2' holds it to
%% its rules once the types it names are known.
valtype(<<16#63, R0/binary>>) ->
    {K, R1} = valtype(R0),
    {V, R2} = valtype(R1),
    {{map, K, V}, R2};
valtype(Bin) ->
    {Idx, R} = wasm_leb128:u32(Bin),
    {{typeref, Idx}, R}.

%% A vector of value types.
valtype_vec(Bin) ->
    {Count, Rest} = wasm_leb128:u32(Bin),
    valtype_vec(Count, Rest, []).

valtype_vec(0, Rest, Acc) -> {lists:reverse(Acc), Rest};
valtype_vec(N, Bin, Acc) ->
    {D, Rest} = valtype(Bin),
    valtype_vec(N - 1, Rest, [D | Acc]).

%% A vector of (label, valtype), for record fields.
named_types(Bin) ->
    {Count, Rest} = wasm_leb128:u32(Bin),
    named_types(Count, Rest, []).

named_types(0, Rest, Acc) -> {lists:reverse(Acc), Rest};
named_types(N, Bin, Acc) ->
    {Name, R0} = plain_name(Bin),
    {D, R1} = valtype(R0),
    named_types(N - 1, R1, [{Name, D} | Acc]).

%% A vector of labels, for enum and flags.
label_vec(Bin) ->
    {Count, Rest} = wasm_leb128:u32(Bin),
    label_vec(Count, Rest, []).

label_vec(0, Rest, Acc) -> {lists:reverse(Acc), Rest};
label_vec(N, Bin, Acc) ->
    {Name, Rest} = plain_name(Bin),
    label_vec(N - 1, Rest, [Name | Acc]).

%% Variant cases: each is a label, an optional payload type, and an optional refinement
%% index (which this decoder does not need and steps over).
variant_cases(Bin) ->
    {Count, Rest} = wasm_leb128:u32(Bin),
    variant_cases(Count, Rest, []).

variant_cases(0, Rest, Acc) -> {lists:reverse(Acc), Rest};
variant_cases(N, Bin, Acc) ->
    {Name, R0} = plain_name(Bin),
    {Payload, R1} = opt_valtype(R0),
    R2 = skip_refinement(R1),
    variant_cases(N - 1, R2, [{Name, Payload} | Acc]).

skip_refinement(<<16#00, R/binary>>) -> R;
skip_refinement(<<16#01, R0/binary>>) ->
    {_Idx, R1} = wasm_leb128:u32(R0),
    R1.

%% An optional value type: `0x00` none, `0x01 valtype` some. `none` for an absent type
%% (an empty variant case payload, or a missing ok/err in a result).
opt_valtype(<<16#00, R/binary>>) ->
    {none, R};
opt_valtype(<<16#01, R0/binary>>) ->
    valtype(R0).

-doc "An import, export or instance-export name, without its attributes.".
-spec label(binary()) -> {binary(), binary()}.
label(Bin) ->
    {Name, _Attrs, Rest} = extern_name(Bin),
    {Name, Rest}.

-doc """
An import, export or instance-export name and its attributes. The forms
`0x00` and `0x01` are a name alone; `0x02` is a name and a vector of
attributes, `0x00` implements, `0x01` version-suffix, `0x02` external-id.
An attribute given twice, or of another kind, raises.
""".
-spec extern_name(binary()) -> {binary(), attributes(), binary()}.
extern_name(<<Kind, Rest0/binary>>) when Kind =:= 16#00; Kind =:= 16#01 ->
    {Name, Rest1} = plain_name(Rest0),
    {Name, #{}, Rest1};
extern_name(<<16#02, Rest0/binary>>) ->
    {Name, Rest1} = plain_name(Rest0),
    {Count, Rest2} = wasm_leb128:u32(Rest1),
    {Attrs, Rest3} = attributes(Count, Rest2, #{}),
    {Name, Attrs, Rest3}.

attributes(0, Rest, Attrs) ->
    {Attrs, Rest};
attributes(N, <<Kind, Rest0/binary>>, Attrs) ->
    Key = case Kind of
              16#00 -> implements;
              16#01 -> version_suffix;
              16#02 -> external_id
          end,
    is_map_key(Key, Attrs) andalso error({duplicate_attribute, Key}),
    {Value, Rest1} = plain_name(Rest0),
    attributes(N - 1, Rest1, Attrs#{Key => Value}).

-doc """
Refuse `implements` where the specification does not allow it: on an import
or export that is not an instance, or whose name is an interface name
(`ns:pkg/iface`) rather than a plain one. `IsInstance` says whether the
import or export is an instance.
""".
-spec check_attributes(binary(), attributes(), boolean()) -> ok.
check_attributes(Name, #{implements := _}, IsInstance) ->
    IsInstance orelse error({implements_not_on_instance, Name}),
    binary:match(Name, <<":">>) =:= nomatch
        orelse error({implements_on_interface_name, Name}),
    ok;
check_attributes(_Name, _Attrs, _IsInstance) ->
    ok.

-doc """
Each top-level import that implements an interface, by its name:
`#{Name => Interface}`. A host serves such an import by its name, or else by
the interface. Tolerant: a section this reader cannot read gives `#{}`.
""".
-spec import_attributes(binary()) -> #{binary() => binary()}.
import_attributes(Sec) ->
    try
        maps:from_list(
          [{Name, Iface}
           || C <- sections(?SEC_COMP_IMPORT, Sec),
              {Name, #{implements := Iface}} <- import_names(C)])
    catch
        _:_ -> #{}
    end.

import_names(Content) ->
    {Count, Rest} = wasm_leb128:u32(Content),
    {_, Names} =
        each(Count, Rest, {ok, []},
             fun(Bin, {ok, Acc}) ->
                 {Name, Attrs, R0} = extern_name(Bin),
                 {_Extern, R1} = externdesc(R0),
                 {R1, {ok, [{Name, Attrs} | Acc]}}
             end),
    lists:reverse(Names).

-doc "A name with no kind byte: a u32 length, then the bytes.".
-spec plain_name(binary()) -> {binary(), binary()}.
plain_name(Bin) ->
    {Len, Rest0} = wasm_leb128:u32(Bin),
    <<Name:Len/binary, Rest1/binary>> = Rest0,
    {Name, Rest1}.

%%% -------------------------------------------------------------- imports ---

-doc """
The component's imports in the order its import sections list them, each
with its functions, for `wasm_component:describe/1`. An interface lists its
functions in the order its type declares them, each under the name a host
map keys it by (`[method]descriptor.read`); a function imported on its own
is listed alone, under its import name. `Types` is the component's type
space. A type import names no function and is left out.
""".
-spec imports(binary(), #{non_neg_integer() => typedef()}) ->
          [#{name := binary(), kind := interface | func,
             funcs := [#{func := binary(),
                         params := [{binary(), valdesc()}],
                         result := valdesc() | none
                                 | {named, [{binary(), valdesc()}]},
                         async := boolean()}]}].
imports(Sec, Types) ->
    lists:append([import_entries(C, Types)
                  || C <- sections(?SEC_COMP_IMPORT, Sec)]).

import_entries(Content, Types) ->
    {Count, Rest} = wasm_leb128:u32(Content),
    {_, Entries} =
        each(Count, Rest, {ok, []},
             fun(Bin, {ok, Acc}) ->
                 {Name, Attrs, R0} = extern_name(Bin),
                 {Extern, R1} = externdesc(R0),
                 Entries = [with_attributes(E, Attrs)
                            || E <- import_entry(Name, Extern, Types)],
                 {R1, {ok, Entries ++ Acc}}
             end),
    lists:reverse(Entries).

import_entry(Name, {instance, TypeIdx}, Types) ->
    Funcs = case maps:get(TypeIdx, Types, other) of
                {instance, Exports} ->
                    [import_func(F, Def) || {F, Def} <- Exports, is_binary(F)];
                _ ->
                    []
            end,
    [#{name => Name, kind => interface, funcs => Funcs}];
import_entry(Name, {func, TypeIdx}, Types) ->
    case maps:get(TypeIdx, Types, other) of
        {func, _, _, _} = F ->
            [#{name => Name, kind => func,
               funcs => [import_func(Name, resolve_def(F, Types))]}];
        _ ->
            []
    end;
import_entry(_Name, _Extern, _Types) ->
    [].

%% An import's attributes, under `attributes', only when it has any.
with_attributes(Entry, Attrs) when map_size(Attrs) =:= 0 -> Entry;
with_attributes(Entry, Attrs) -> Entry#{attributes => Attrs}.

import_func(Name, Def) ->
    (func_type_of(Def))#{func => Name}.

%% Each import is a name and an externdesc; an instance extern is an interface, whose
%% type lists the functions. A func extern is a single function under its own name.
resolve_imports(Content, Types) ->
    {Count, Rest} = wasm_leb128:u32(Content),
    resolve_imports(Count, Rest, Types, #{}).

resolve_imports(0, _Rest, _Types, Acc) ->
    Acc;
resolve_imports(N, Bin, Types, Acc) ->
    {Name, Rest0} = label(Bin),
    {Extern, Rest1} = externdesc(Rest0),
    Acc1 = case Extern of
               {instance, TypeIdx} ->
                   Acc#{Name => interface_sigs(maps:get(TypeIdx, Types, other), Types)};
               {func, TypeIdx} ->
                   Acc#{Name => #{Name => global_sig(maps:get(TypeIdx, Types, other), Types)}};
               _ ->
                   Acc
           end,
    resolve_imports(N - 1, Rest1, Types, Acc1).

%% For an instance type, the signature of each function it exports. The exports already
%% carry concrete signatures (resolved against the instance's local types).
interface_sigs({instance, Exports}, _Types) ->
    maps:from_list([{Name, sig_of(F)} || {Name, F} <- Exports, is_binary(Name)]);
interface_sigs(_Other, _Types) ->
    #{}.

sig_of({func, Params, Result, _Async}) ->
    {[D || {_, D} <- Params], plain(Result)};
sig_of(_Other) ->
    {[], none}.

%% A bare (non-interface) func import references a type in the component's global type
%% space; resolve it there.
global_sig({func, _, _, _} = F, Types) ->
    sig_of(resolve_def(F, Types));
global_sig(_Other, _Types) ->
    {[], none}.

%% A `map' has a key of a primitive type other than a float, and a value that
%% holds no handle, stream, future or error-context (Binary.md, the map
%% type), checked against `Types', the types defined so far: a type may only
%% name an earlier one. A map that breaks either rule raises, which the type
%% space readers turn into "a type this runtime cannot read".
check_maps(Def, Types) ->
    maps_in(Def, Types),
    ok.

maps_in({map, K, V}, Types) ->
    lists:member(resolve(K, Types), ?MAP_KEYS)
        orelse error({bad_map, key, K}),
    holds_resource(resolve(V, Types)) andalso error({bad_map, value, V}),
    maps_in(V, Types);
maps_in(T, Types) when is_tuple(T) ->
    [maps_in(E, Types) || E <- tuple_to_list(T)];
maps_in(L, Types) when is_list(L) ->
    [maps_in(E, Types) || E <- L];
maps_in(_, _Types) ->
    ok.

holds_resource({Kind, _}) when Kind =:= own; Kind =:= borrow;
                               Kind =:= future; Kind =:= stream -> true;
holds_resource(error_context) -> true;
holds_resource(T) when is_tuple(T) ->
    lists:any(fun holds_resource/1, tuple_to_list(T));
holds_resource(L) when is_list(L) ->
    lists:any(fun holds_resource/1, L);
holds_resource(_) ->
    false.

%% Replace every `{typeref, Idx}` in a descriptor with the concrete descriptor the type
%% table holds at that index, recursively through aggregates. Component type indices
%% reference earlier definitions, so this terminates; a reference the table does not hold
%% is left as the typeref (an unresolved type is better surfaced than silently dropped).
resolve({typeref, Idx}, Types) ->
    case maps:get(Idx, Types, undefined) of
        {value, Desc} -> resolve(Desc, Types);
        _             -> {typeref, Idx}
    end;
resolve({list, D}, Types)      -> {list, resolve(D, Types)};
resolve({option, D}, Types)    -> {option, resolve(D, Types)};
resolve({tuple, Ds}, Types)    -> {tuple, [resolve(D, Types) || D <- Ds]};
resolve({record, Fs}, Types)   -> {record, [{N, resolve(D, Types)} || {N, D} <- Fs]};
resolve({variant, Cs}, Types)  -> {variant, [{N, resolve(D, Types)} || {N, D} <- Cs]};
resolve({result, Ok, Err}, Types) -> {result, resolve(Ok, Types), resolve(Err, Types)};
resolve({future, D}, Types)    -> {future, resolve(D, Types)};
resolve({stream, D}, Types)    -> {stream, resolve(D, Types)};
resolve({map, K, V}, Types)    -> {map, resolve(K, Types), resolve(V, Types)};
resolve(Desc, _Types)          -> Desc.
