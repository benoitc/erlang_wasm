-module(wasm_canon).
-moduledoc """
The Canonical ABI lift/lower for component-model values.

The Canonical ABI is how a component-model value crosses between the host and a
core module's linear memory. `lower_params/3` turns Erlang terms into the flat
core arguments an exported function takes; `lift_result/3` turns the core result
back into an Erlang term. Small values travel in registers ("flat"); aggregates
and anything a `list`/`string` points at travel through guest memory, placed with
the guest's `cabi_realloc`.

Value types and their Erlang shapes:

| descriptor | Erlang |
| --- | --- |
| `u8`..`u64`, `s8`..`s64`, `char` | integer |
| `f32`, `f64` | float |
| `bool` | `true` / `false` |
| `string`, `{list, u8}` | binary (UTF-8 for a string) |
| `{list, D}` | list of `D` |
| `{record, [{Name, D}]}` | `#{Name => value}` |
| `{tuple, [D]}` | tuple |
| `{enum, [Name]}` | the name binary |
| `{variant, [{Name, D | none}]}` | `{Name, Payload}` (`undefined` when none) |
| `{option, D}` | `none` / `{some, value}` |
| `{result, Ok, Err}` | `{ok, value}` / `{error, value}` |
| `{flags, [Name]}` | list of the set name binaries |
| `{map, K, V}` | list of `{Key, Value}`, in order, duplicates kept; an Erlang map is also taken as an argument |
| `handle` | integer (a resource `own`/`borrow`, an opaque i32) |

Names in records, variants, enums and flags come from the type descriptor the
host holds, not from guest bytes. A resource is an `{own, T}` or `{borrow, T}`
descriptor whose value is the handle `wasm_resources` minted. A parameter list
that flattens past `MAX_FLAT_PARAMS` is stored in memory as one tuple and passed
as a pointer, as the specification says.

Lowering trusts its values: `check/2` runs first, on the arguments of a call,
and `check_host_result/2` on what a host function returns. Each accepts
exactly the shapes above, which are the shapes lifting produces, with an
integer in the range of its width, a char that is a Unicode scalar value and a
string that is valid UTF-8. A case or a result arm with no type takes
`undefined`, or `none`. The check walks a value without building anything; only
a value that fails is walked again, by `locate/3`, to say where.

## Where things are

| you want | look at |
| --- | --- |
| a call's arguments as flat values, and the spill past `MAX_FLAT_PARAMS` | `lower_params/3`, `params_spill/1`, in `%%% params` |
| whether a value fits its descriptor, and where it does not | `check/2`, `check_value/2`, `check_host_result/2`, in `%%% checks`: `valid/2` answers whether, `locate/3` where |
| a call's result | `lift_result/3`, in `%%% results` |
| a host import, the other way round: the guest's arguments in, the host's result out | `lift_params/3`, `lift_async_params/3`, `lower_value/3`, `store_value/4`, `load_value/3`, `result_via_memory/1`, in `%%% host imports (reverse)` |
| the allocator and the string encoding a lowering uses | `with_realloc/2`, `with_string_encoding/2`, in the same banner |
| a value read from memory | `load/3`, in `%%% memory` |
| a value or a string written to memory | `store/4`, in `%%% memory io` |
| a type's size and alignment, and its flat core types | `size_align/1` in `%%% layout`, `flat_types/1` in `%%% flat types` |
| a call that must not leave its instance | `no_leave/1`, `may_leave/0`, in `%%% helpers` |

To add a type, follow "A canonical type" under "Where to add things" in
`docs/component-internals.md`: every layer has to agree on it, and the check
here refuses a descriptor it does not know.
""".

-export([lower_params/3, lift_result/3, size_align/1, flat_types/1]).
-export([lift_params/3, lower_value/3, store_value/4, load_value/3,
         result_via_memory/1]).
-export([params_spill/1, lift_async_params/3]).
-export([with_realloc/2, with_string_encoding/2]).
-export([no_leave/1, may_leave/0]).
-export([check/2, check_value/2, check_host_result/2]).

-export_type([desc/0]).

%% The realloc override for the current host-import call (a multi-core component
%% names its own realloc), installed by `with_realloc/2` for the call's duration.
-define(REALLOC, {?MODULE, realloc}).
%% How many calls that must not leave their instance are running here: a
%% `realloc' and a `post-return' (the specification's `may_leave', cleared).
-define(NO_LEAVE, {?MODULE, no_leave}).
%% The active string encoding for the canon lift/lower in progress, set by
%% `with_string_encoding/2` from a component's canon options. `undefined` is UTF-8.
-define(STRENC, {?MODULE, strenc}).

-type name() :: binary().
-type desc() :: u8 | u16 | u32 | u64 | s8 | s16 | s32 | s64
              | f32 | f64 | bool | char | string
              | {list, desc()}
              | {record, [{name(), desc()}]}
              | {tuple, [desc()]}
              | {enum, [name()]}
              | {variant, [{name(), desc() | none}]}
              | {option, desc()}
              | {result, desc() | none, desc() | none}
              | {flags, [name()]}
              %% A map is a list of key-value pairs at the ABI and here.
              | {map, desc(), desc()}
              | handle
              %% A typed resource handle. `own<rt>`/`borrow<rt>` carry the
              %% resource-type index so the runtime can check and transfer them; at
              %% the ABI level they are the same opaque i32 as a bare `handle`.
              | {own, non_neg_integer()}
              | {borrow, non_neg_integer()}
              %% The async value types: a `future<T>`/`stream<T>` readable or writable
              %% end and an `error-context` are all opaque i32 handles at the ABI level
              %% (the payload descriptor is metadata for the runtime, not the shape).
              | {future, desc()}
              | {stream, desc()}
              | error_context.

-define(MAX_FLAT_RESULTS, 1).
%% Past this many flattened parameters the Canonical ABI passes a single pointer to
%% the parameters stored contiguously in memory, rather than the flats directly.
-define(MAX_FLAT_PARAMS, 16).
%% An async-lowered call passes fewer parameters flat: past this many, they
%% are in memory behind one pointer.
-define(MAX_FLAT_ASYNC_PARAMS, 4).

%%% -------------------------------------------------------------- params ---

-doc "Lower each parameter to the flat core values its function takes.".
-spec lower_params(wasm:instance(), [desc()], [term()]) -> [term()].
lower_params(Inst, Descs, Args) ->
    case params_spill(Descs) of
        false ->
            lists:append(lists:zipwith(fun(D, A) -> lower_flat(Inst, D, A) end,
                                       Descs, Args));
        true ->
            %% Too many flats: store the parameters as one tuple in memory and pass
            %% the pointer.
            {Size, Align} = size_align({tuple, Descs}),
            Ptr = realloc(Inst, Align, Size),
            ok = store(Inst, {tuple, Descs}, Ptr, list_to_tuple(Args)),
            [Ptr]
    end.

%% Whether a parameter list flattens past `?MAX_FLAT_PARAMS` and so spills to memory.
params_spill(Descs) ->
    lists:sum([length(flat_types(D)) || D <- Descs]) > ?MAX_FLAT_PARAMS.

%% Lower one value to its flat core representation. Aggregates concatenate; a
%% `list`/`string` is placed in memory and becomes `(ptr, len)`; a variant is a
%% discriminant followed by its payload coerced into the joined slots.
lower_flat(_Inst, D, V) when D =:= u8; D =:= u16; D =:= u32;
                             D =:= s8; D =:= s16; D =:= s32; D =:= char ->
    [V band 16#FFFFFFFF];
lower_flat(_Inst, D, V) when D =:= u64; D =:= s64 ->
    [V band 16#FFFFFFFFFFFFFFFF];
%% A resource handle (own or borrow) is an i32 the runtime treats as opaque; a
%% future/stream end and an error-context lower the same way.
lower_flat(_Inst, handle, V) -> [V band 16#FFFFFFFF];
lower_flat(_Inst, {future, _}, V) -> [V band 16#FFFFFFFF];
lower_flat(_Inst, {stream, _}, V) -> [V band 16#FFFFFFFF];
lower_flat(_Inst, {own, _}, V) -> [V band 16#FFFFFFFF];
lower_flat(_Inst, {borrow, _}, V) -> [V band 16#FFFFFFFF];
lower_flat(_Inst, error_context, V) -> [V band 16#FFFFFFFF];
lower_flat(_Inst, bool, V) -> [bool_int(V)];
lower_flat(_Inst, f32, V)  -> [V];
lower_flat(_Inst, f64, V)  -> [V];
lower_flat(Inst, string, Bin) ->
    {Ptr, Len} = place_string(Inst, Bin),
    [Ptr, Len];
lower_flat(Inst, {list, u8}, Bin) ->
    {Ptr, Len} = place_bytes(Inst, Bin),
    [Ptr, Len];
lower_flat(Inst, {map, K, V}, M) ->
    lower_flat(Inst, pairs(K, V), entries(M));
lower_flat(Inst, {list, ElemD}, List) ->
    {Ptr, Len} = place_list(Inst, ElemD, List),
    [Ptr, Len];
lower_flat(Inst, {record, Fields}, Map) ->
    lists:append([lower_flat(Inst, FD, maps:get(N, Map)) || {N, FD} <- Fields]);
lower_flat(Inst, {tuple, Ds}, Tuple) ->
    lists:append([lower_flat(Inst, D, element(I, Tuple))
                  || {D, I} <- lists:zip(Ds, lists:seq(1, length(Ds)))]);
lower_flat(_Inst, {enum, Names}, Name) ->
    [index_of(Name, Names)];
%% One i32 for each 32 flags, the first holding flags 0 to 31, as
%% `flat_types/1' counts them.
lower_flat(_Inst, {flags, Names}, Set) ->
    Bits = flags_bits(Names, Set),
    [(Bits bsr (32 * W)) band 16#FFFFFFFF
     || W <- lists:seq(0, (length(Names) + 31) div 32 - 1)];
lower_flat(Inst, {option, D}, Opt) ->
    lower_variant(Inst, opt_cases(D), opt_to_variant(Opt));
lower_flat(Inst, {result, OkD, ErrD}, R) ->
    lower_variant(Inst, [{ok, OkD}, {error, ErrD}], result_to_variant(R));
lower_flat(Inst, {variant, Cases}, {Name, Payload}) ->
    lower_variant(Inst, Cases, {Name, Payload}).

%% Discriminant, then the selected case's payload coerced into the joined slots.
lower_variant(Inst, Cases, {Name, Payload}) ->
    Disc = index_of(Name, [N || {N, _} <- Cases]),
    {_, CaseD} = lists:nth(Disc + 1, Cases),
    Joined = join_cases(Cases),
    {PayFlat, PayTypes} =
        case CaseD of
            none -> {[], []};
            _    -> {lower_flat(Inst, CaseD, Payload), flat_types(CaseD)}
        end,
    [Disc | coerce_join(PayFlat, PayTypes, Joined)].

%% Widen each payload value into its joined slot (a wider or reinterpreted core
%% type), and pad the slots the shorter cases do not fill with zero. The zero
%% has the slot's type: an integer 0 in a float slot is refused as a core
%% argument, and an enclosing variant cannot reinterpret it as float bits.
coerce_join(_Vals, _Types, []) -> [];
coerce_join([], [], [Slot | Slots]) ->
    [zero(Slot) | coerce_join([], [], Slots)];
coerce_join([V | Vs], [T | Ts], [Slot | Slots]) ->
    [coerce(V, T, Slot) | coerce_join(Vs, Ts, Slots)].

zero(F) when F =:= f32; F =:= f64 -> 0.0;
zero(_I) -> 0.

%% A float is reinterpreted to its integer bits through `wasm_num`, which handles
%% infinities and NaN (the runtime carries them as `infinity`/`neg_infinity`/`{nan, _, _}`,
%% not as Erlang floats, so an `<<V:32/float>>` match would crash on them).
coerce(V, T, T)     -> V;
coerce(V, f32, i32) -> wasm_num:f32_to_bits(V);
coerce(V, f64, i64) -> wasm_num:f64_to_bits(V);
coerce(V, f32, i64) -> wasm_num:f32_to_bits(V);
coerce(V, i32, i64) -> V band 16#FFFFFFFF;
coerce(V, f64, _)   -> wasm_num:f64_to_bits(V);
coerce(V, _T, _S)   -> V.

%%% -------------------------------------------------------------- checks ---

-doc """
Check each of `Values` against its descriptor in `Descs`, before anything is
lowered: `ok`, or `{error, Error}` for the first value that does not fit,
with class `invalid` and kind `bad_argument`.

`ctx` holds:

- `path`: where the value is, the parameter's position first (from 0), then a
  record field's name, a list or tuple index (from 0), `{'case', Name}` for a
  variant's payload, and `some`, `ok` or `error`;
- `expected`: the descriptor the value should fit;
- `got`: the value when it is an integer, a float or an atom, else its type
  (`binary`, `list`, `map`, `tuple` and so on), so a large value is never
  copied into the error, and `missing` for a record field that is not there.

A name that is not one of the type's (a variant case, an enum case, a flag, a
record field) is in `ctx` under `name`, or `field` for a record. A list of
values of the wrong length has `path => []`, and the two lengths as
`expected` and `got`.
""".
-spec check([desc()], [term()]) -> ok | {error, wasm_error:error()}.
check(Descs, Values) ->
    case valid_params(Descs, Values) of
        true -> ok;
        false -> {error, bad_argument(locate_params(Descs, Values))}
    end.

-doc """
As `check/2`, for one value, with a path from the value itself: `[]` when the
value is what does not fit.
""".
-spec check_value(desc(), term()) -> ok | {error, wasm_error:error()}.
check_value(Desc, Value) ->
    case valid(Desc, Value) of
        true -> ok;
        false -> {error, bad_argument(locate(Desc, Value, []))}
    end.

-doc """
Check what a host function returns before it is lowered into the guest. A
value that does not fit is the host's fault, not the guest's: it traps with
kind `host_error`, the `ctx` of `check_value/2` and its message as `reason`.
""".
-spec check_host_result(desc() | none, term()) -> ok.
check_host_result(none, _Value) ->
    ok;
check_host_result(Desc, Value) ->
    case valid(Desc, Value) of
        true ->
            ok;
        false ->
            #{msg := Msg, ctx := Ctx} = bad_argument(locate(Desc, Value, [])),
            wasm_error:trap({host_error, bad_result}, Ctx#{reason => Msg})
    end.

valid_params([D | Ds], [V | Vs]) -> valid(D, V) andalso valid_params(Ds, Vs);
valid_params([], []) -> true;
valid_params(_, _) -> false.

%% Whether `V' fits `D'. It allocates nothing, so a call whose arguments fit
%% pays one walk of them.
valid(u8, V) -> is_integer(V) andalso V >= 0 andalso V =< 16#FF;
valid(u16, V) -> is_integer(V) andalso V >= 0 andalso V =< 16#FFFF;
valid(u32, V) -> is_integer(V) andalso V >= 0 andalso V =< 16#FFFFFFFF;
valid(u64, V) ->
    is_integer(V) andalso V >= 0 andalso V =< 16#FFFFFFFFFFFFFFFF;
valid(s8, V) -> is_integer(V) andalso V >= -16#80 andalso V =< 16#7F;
valid(s16, V) -> is_integer(V) andalso V >= -16#8000 andalso V =< 16#7FFF;
valid(s32, V) ->
    is_integer(V) andalso V >= -16#80000000 andalso V =< 16#7FFFFFFF;
valid(s64, V) ->
    is_integer(V) andalso V >= -16#8000000000000000
        andalso V =< 16#7FFFFFFFFFFFFFFF;
valid(f32, V) -> valid_float(V, 16#7FFFFF);
valid(f64, V) -> valid_float(V, 16#FFFFFFFFFFFFF);
valid(bool, V) -> is_boolean(V);
valid(char, V) -> is_integer(V) andalso scalar(V);
valid(string, V) ->
    is_binary(V) andalso is_binary(unicode:characters_to_binary(V, utf8, utf8));
valid({list, u8}, V) -> is_binary(V);
valid({list, D}, V) -> is_list(V) andalso valid_elems(D, V);
valid({map, K, D}, V) -> valid(pairs(K, D), entries(V));
valid({record, Fields}, V) ->
    is_map(V) andalso map_size(V) =:= length(Fields)
        andalso valid_fields(Fields, V);
valid({tuple, Ds}, V) ->
    is_tuple(V) andalso tuple_size(V) =:= length(Ds)
        andalso valid_elements(Ds, V, 1);
valid({enum, Names}, V) -> is_binary(V) andalso lists:member(V, Names);
valid({flags, Names}, V) -> is_list(V) andalso valid_flags(Names, V);
valid({variant, Cases}, {Name, P}) when is_binary(Name) ->
    case lists:keyfind(Name, 1, Cases) of
        {_, CaseD} -> valid_arm(CaseD, P);
        false -> false
    end;
valid({option, _}, none) -> true;
valid({option, D}, {some, V}) -> valid(D, V);
valid({result, Ok, _}, {ok, V}) -> valid_arm(Ok, V);
valid({result, _, Err}, {error, V}) -> valid_arm(Err, V);
valid(D, V) when D =:= handle; D =:= error_context -> handle(V);
valid({K, _}, V) when K =:= own; K =:= borrow; K =:= stream; K =:= future ->
    handle(V);
valid(_D, _V) -> false.

%% A case or a result arm with no type takes `undefined', which lifting
%% gives, or `none', which the WASI hosts and their transports write.
valid_arm(none, V) -> V =:= undefined orelse V =:= none;
valid_arm(D, V) -> valid(D, V).

valid_float(V, _Mantissa) when is_float(V) -> true;
valid_float(infinity, _Mantissa) -> true;
valid_float(neg_infinity, _Mantissa) -> true;
valid_float({nan, S, P}, Mantissa) ->
    (S =:= 0 orelse S =:= 1) andalso is_integer(P) andalso P > 0
        andalso P =< Mantissa;
valid_float(_V, _Mantissa) -> false.

scalar(V) ->
    (V >= 0 andalso V =< 16#D7FF) orelse (V >= 16#E000 andalso V =< 16#10FFFF).

handle(V) -> is_integer(V) andalso V >= 0 andalso V =< 16#FFFFFFFF.

valid_elems(D, [V | Vs]) -> valid(D, V) andalso valid_elems(D, Vs);
valid_elems(_D, []) -> true;
valid_elems(_D, _Tail) -> false.

valid_fields([{N, D} | Fs], M) ->
    case M of
        #{N := V} -> valid(D, V) andalso valid_fields(Fs, M);
        _ -> false
    end;
valid_fields([], _M) -> true.

valid_elements([D | Ds], T, I) ->
    valid(D, element(I, T)) andalso valid_elements(Ds, T, I + 1);
valid_elements([], _T, _I) -> true.

valid_flags(Names, [F | Fs]) ->
    is_binary(F) andalso lists:member(F, Names) andalso valid_flags(Names, Fs);
valid_flags(_Names, []) -> true;
valid_flags(_Names, _Tail) -> false.

%% Where a list of values does not fit: `{Path, Expected, Value, Msg,
%% Extra}', the path reversed.
locate_params(Descs, Values) ->
    case {proper_length(Descs), proper_length(Values)} of
        {N, N} when is_integer(N) ->
            first_bad(Descs, Values, 0);
        {N, M} when is_integer(N), is_integer(M) ->
            {[], N, M, <<"wrong number of arguments">>, #{}};
        {N, _} when is_integer(N) ->
            {[], N, Values, <<"the arguments are not a list">>, #{}};
        {_, _} ->
            {[], Descs, Values, <<"not a list of value descriptors">>, #{}}
    end.

first_bad([D | Ds], [V | Vs], I) ->
    case valid(D, V) of
        true -> first_bad(Ds, Vs, I + 1);
        false -> locate(D, V, [I])
    end.

proper_length(L) when is_list(L) ->
    try length(L) catch error:badarg -> improper end;
proper_length(_) ->
    not_a_list.

%% Why `V' does not fit `D', and where, as `locate_params/2' answers it. It
%% runs only for a value `valid/2' refused.
locate(D, V, Path) when D =:= u8; D =:= u16; D =:= u32; D =:= u64;
                        D =:= s8; D =:= s16; D =:= s32; D =:= s64 ->
    bad(Path, D, V, case is_integer(V) of
                        true -> <<"integer out of range">>;
                        false -> <<"not an integer">>
                    end);
locate(D, V, Path) when D =:= f32; D =:= f64 ->
    bad(Path, D, V, <<"not a float">>);
locate(bool, V, Path) ->
    bad(Path, bool, V, <<"not a boolean">>);
locate(char, V, Path) ->
    bad(Path, char, V, case is_integer(V) of
                           true -> <<"not a Unicode scalar value">>;
                           false -> <<"not an integer">>
                       end);
locate(string, V, Path) ->
    bad(Path, string, V, case is_binary(V) of
                             true -> <<"not valid UTF-8">>;
                             false -> <<"not a binary">>
                         end);
locate({list, u8} = D, V, Path) ->
    bad(Path, D, V, <<"not a binary">>);
locate({map, K, D}, V, Path) ->
    locate(pairs(K, D), entries(V), Path);
locate({list, E} = D, V, Path) when is_list(V) ->
    first_bad_elem(E, V, 0, Path, D);
locate({record, Fields} = D, V, Path) when is_map(V) ->
    case [F || {N, _} = F <- Fields, not maps:is_key(N, V)] of
        [{N, FD} | _] ->
            {[N | Path], FD, '$missing', <<"missing record field">>, #{}};
        [] ->
            case [{N, FD} || {N, FD} <- Fields,
                             not valid(FD, maps:get(N, V))] of
                [{N, FD} | _] ->
                    locate(FD, maps:get(N, V), [N | Path]);
                [] ->
                    case maps:keys(V) -- [N || {N, _} <- Fields] of
                        [Extra | _] ->
                            {Path, D, V,
                             <<"a field the record does not declare">>,
                             name_ctx(field, Extra)};
                        [] ->
                            bad(Path, D, V, <<"a record type that names a "
                                              "field twice">>)
                    end
            end
    end;
locate({tuple, Ds}, V, Path) when is_tuple(V), tuple_size(V) =:= length(Ds) ->
    first_bad_element(Ds, V, 1, Path);
locate({tuple, _} = D, V, Path) when is_tuple(V) ->
    bad(Path, D, V, <<"a tuple of another size">>);
locate({enum, _} = D, V, Path) ->
    {Path, D, V, <<"not a case of the enum">>, name_ctx(name, V)};
locate({flags, Names} = D, V, Path) when is_list(V) ->
    first_bad_flag(Names, V, 0, Path, D);
locate({variant, Cases} = D, {Name, P} = V, Path) when is_binary(Name) ->
    case lists:keyfind(Name, 1, Cases) of
        {_, CaseD} -> arm(CaseD, P, [{'case', Name} | Path]);
        false -> {Path, D, V, <<"not a case of the variant">>,
                  name_ctx(name, Name)}
    end;
locate({variant, _} = D, V, Path) ->
    bad(Path, D, V, <<"not {Case, Payload}">>);
locate({option, Inner}, {some, X}, Path) ->
    locate(Inner, X, [some | Path]);
locate({option, _} = D, V, Path) ->
    bad(Path, D, V, <<"not none or {some, Value}">>);
locate({result, Ok, _}, {ok, X}, Path) ->
    arm(Ok, X, [ok | Path]);
locate({result, _, Err}, {error, X}, Path) ->
    arm(Err, X, [error | Path]);
locate({result, _, _} = D, V, Path) ->
    bad(Path, D, V, <<"not {ok, Value} or {error, Value}">>);
locate(D, V, Path) when D =:= handle; D =:= error_context ->
    bad(Path, D, V, <<"not a handle">>);
locate({K, _} = D, V, Path) when K =:= own; K =:= borrow; K =:= stream;
                                 K =:= future ->
    bad(Path, D, V, <<"not a handle">>);
locate({K, _} = D, V, Path) when K =:= list; K =:= flags ->
    bad(Path, D, V, <<"not a list">>);
locate({record, _} = D, V, Path) ->
    bad(Path, D, V, <<"not a map">>);
locate({tuple, _} = D, V, Path) ->
    bad(Path, D, V, <<"not a tuple">>);
locate(D, V, Path) ->
    bad(Path, D, V, <<"not a value descriptor">>).

arm(none, V, Path) ->
    bad(Path, none, V, <<"a case with no type takes undefined">>);
arm(D, V, Path) ->
    locate(D, V, Path).

first_bad_elem(D, [V | Vs], I, Path, LD) ->
    case valid(D, V) of
        true -> first_bad_elem(D, Vs, I + 1, Path, LD);
        false -> locate(D, V, [I | Path])
    end;
first_bad_elem(_D, _Tail, _I, Path, LD) ->
    bad(Path, LD, [], <<"not a proper list">>).

first_bad_element([D | Ds], T, I, Path) ->
    case valid(D, element(I, T)) of
        true -> first_bad_element(Ds, T, I + 1, Path);
        false -> locate(D, element(I, T), [I - 1 | Path])
    end.

first_bad_flag(Names, [F | Fs], I, Path, D) ->
    case is_binary(F) andalso lists:member(F, Names) of
        true -> first_bad_flag(Names, Fs, I + 1, Path, D);
        false -> {[I | Path], D, F, <<"not a flag of the type">>,
                  name_ctx(name, F)}
    end;
first_bad_flag(_Names, _Tail, _I, Path, D) ->
    bad(Path, D, [], <<"not a proper list">>).

bad(Path, D, V, Msg) -> {Path, D, V, Msg, #{}}.

%% A name the caller wrote, kept when it is short enough to read.
name_ctx(Key, V) when is_binary(V), byte_size(V) =< 255 -> #{Key => V};
name_ctx(Key, V) when is_atom(V); is_integer(V) -> #{Key => V};
name_ctx(_Key, _V) -> #{}.

bad_argument({RevPath, Expected, Value, Msg, Extra}) ->
    #{class => invalid, kind => bad_argument, msg => Msg,
      ctx => Extra#{path => lists:reverse(RevPath), expected => Expected,
                    got => got(Value)}}.

%% What an error says it got: the value when it is small by construction,
%% else its type.
got('$missing') -> missing;
got(V) when is_integer(V); is_float(V); is_atom(V) -> V;
got(V) when is_binary(V) -> binary;
got(V) when is_bitstring(V) -> bitstring;
got(V) when is_list(V) -> list;
got(V) when is_map(V) -> map;
got(V) when is_tuple(V) -> tuple;
got(V) when is_function(V) -> function;
got(V) when is_pid(V) -> pid;
got(V) when is_port(V) -> port;
got(V) when is_reference(V) -> reference.

%%% ------------------------------------------------------------- results ---

-doc """
Lift the core result of a call by its descriptor.

A result that fits flat comes straight from `CoreResults`; a wider one is a single
pointer to a guest-allocated area, read from memory.
""".
-spec lift_result(wasm:instance(), desc(), [term()]) -> term().
lift_result(Inst, Desc, CoreResults) ->
    case length(flat_types(Desc)) =< ?MAX_FLAT_RESULTS of
        %% lift_value decodes any descriptor from flats, including a single-flat
        %% aggregate such as `result<_, _>` (just a discriminant), which lift_flat
        %% alone does not.
        true  -> {Value, _Rest} = lift_value(Inst, Desc, CoreResults), Value;
        false ->
            [Ptr] = CoreResults,
            {_Size, Align} = size_align(Desc),
            ok = check_aligned(Ptr, Align),
            load(Inst, Desc, Ptr)
    end.

%% Only single-flat values are lifted from registers: the primitives and an enum
%% (just a discriminant). Everything wider came back through memory.
lift_flat(_Inst, handle, [V]) -> V band 16#FFFFFFFF;
%% An unsigned value under 64 bits arrives in an i32 flat that may be signed (a
%% guest that returns u32::MAX hands back -1), so mask to the type width.
lift_flat(_Inst, u8, [V])  -> V band 16#FF;
lift_flat(_Inst, u16, [V]) -> V band 16#FFFF;
lift_flat(_Inst, u32, [V]) -> V band 16#FFFFFFFF;
%% A signed value under 32 bits is a full sign-extended i32 flat, so interpret the
%% 32-bit value (it then already sits in the narrower range); `V' may arrive
%% signed or unsigned, so mask first.
lift_flat(_Inst, D, [V]) when D =:= s8; D =:= s16; D =:= s32 ->
    from_signed(V band 16#FFFFFFFF, 32);
lift_flat(_Inst, u64, [V]) -> V band 16#FFFFFFFFFFFFFFFF;
lift_flat(_Inst, s64, [V]) -> from_signed(V band 16#FFFFFFFFFFFFFFFF, 64);
lift_flat(_Inst, char, [V]) -> valid_char(V);
lift_flat(_Inst, bool, [V]) -> V =/= 0;
lift_flat(_Inst, f32, [V]) -> V;
lift_flat(_Inst, f64, [V]) -> V.

%%% -------------------------------------------------- host imports (reverse) ---

-doc """
Lift the flat core arguments a guest passed into an imported function.

The inverse of `lower_params/3`: for each parameter descriptor it consumes the
flat values the guest lowered and returns the Erlang term. Any flat values left
over -- a return-area pointer the guest passes for a by-memory result -- are
returned as the second element.
""".
-spec lift_params(wasm:instance(), [desc()], [term()]) -> {[term()], [term()]}.
lift_params(Inst, Descs, Flats) ->
    lift_params(Inst, Descs, Flats, ?MAX_FLAT_PARAMS).

-doc """
As `lift_params/3`, for an async-lowered call: its parameters are in memory
behind one pointer once they flatten past four values.
""".
-spec lift_async_params(wasm:instance(), [desc()], [term()]) -> {[term()], [term()]}.
lift_async_params(Inst, Descs, Flats) ->
    lift_params(Inst, Descs, Flats, ?MAX_FLAT_ASYNC_PARAMS).

lift_params(Inst, Descs, Flats, Max) ->
    case lists:sum([length(flat_types(D)) || D <- Descs]) > Max of
        false ->
            {Rev, Rest} = lists:foldl(
                            fun(D, {Acc, F0}) ->
                                {V, F1} = lift_value(Inst, D, F0),
                                {[V | Acc], F1}
                            end, {[], Flats}, Descs),
            {lists:reverse(Rev), Rest};
        true ->
            %% The parameters were spilled to memory: one pointer, then any
            %% remaining flats (a by-memory result's return-area pointer).
            [Ptr | Rest] = Flats,
            {_Size, Align} = size_align({tuple, Descs}),
            ok = check_aligned(Ptr, Align),
            Tuple = load(Inst, {tuple, Descs}, Ptr),
            {tuple_to_list(Tuple), Rest}
    end.

-doc "Lower one value to its flat core representation (`lower_flat`, exported).".
-spec lower_value(wasm:instance(), desc(), term()) -> [term()].
lower_value(Inst, Desc, Term) -> lower_flat(Inst, Desc, Term).

-doc "Read a value of `Desc` from linear memory at `Ptr` (`load`, exported).".
-spec load_value(wasm:instance(), desc(), non_neg_integer()) -> term().
load_value(Inst, Desc, Ptr) -> load(Inst, Desc, Ptr).

-doc "Write a value into linear memory at `Ptr` (`store`, exported).".
-spec store_value(wasm:instance(), desc(), non_neg_integer(), term()) -> ok.
store_value(Inst, Desc, Ptr, Term) -> store(Inst, Desc, Ptr, Term).

-doc """
Run `Body` with `Realloc` as the allocator for any result it lowers by memory.

`Realloc` is a `fun(Ctx, [0, 0, Align, Size]) -> {ok, [Ptr]}` (a core function),
or `undefined` to keep the default (the guest's `cabi_realloc` export). A
multi-core component names a realloc that is not reachable by that name on the
instance calling the import, so the linker installs it here around the host
function; the override is scoped to `Body` and restored after.
""".
-spec with_realloc(fun((map(), [integer()]) -> {ok, [integer()]}) | undefined,
                   fun(() -> T)) -> T.
with_realloc(undefined, Body) ->
    Body();
with_realloc(Realloc, Body) ->
    Prev = get(?REALLOC),
    put(?REALLOC, Realloc),
    try Body()
    after
        case Prev of
            undefined -> erase(?REALLOC);
            _         -> put(?REALLOC, Prev)
        end
    end.

-doc """
Run `Body` with a string encoding in effect for the strings it lifts and lowers.

The Canonical ABI lets a component choose how it stores strings: `utf8` (the default),
`utf16`, or `latin1+utf16` (latin1 when every code point fits, otherwise utf16, with the
high bit of the length disambiguating). The encoding is a canon option, so the caller sets
it around the lift/lower for the component whose option it is. `utf8` installs no context,
so the common path is unchanged.
""".
-spec with_string_encoding(utf8 | utf16 | latin1_utf16, fun(() -> T)) -> T.
with_string_encoding(utf8, Body) ->
    Body();
with_string_encoding(Enc, Body) ->
    Prev = get(?STRENC),
    put(?STRENC, Enc),
    try Body()
    after
        case Prev of
            undefined -> erase(?STRENC);
            _         -> put(?STRENC, Prev)
        end
    end.

string_encoding() ->
    case get(?STRENC) of
        undefined -> utf8;
        Enc       -> Enc
    end.

-doc "Whether a result is returned through memory rather than flat.".
-spec result_via_memory(desc()) -> boolean().
result_via_memory(Desc) -> length(flat_types(Desc)) > ?MAX_FLAT_RESULTS.

%% Lift one value from the head of the flat list, returning it and the rest.
lift_value(Inst, D, [V | R]) when D =:= u8; D =:= u16; D =:= u32;
                                  D =:= s8; D =:= s16; D =:= s32;
                                  D =:= u64; D =:= s64; D =:= char; D =:= bool;
                                  D =:= f32; D =:= f64; D =:= handle ->
    {lift_flat(Inst, D, [V]), R};
lift_value(_Inst, D, [V | R]) when element(1, D) =:= future;
                                   element(1, D) =:= stream;
                                   element(1, D) =:= own;
                                   element(1, D) =:= borrow ->
    {V band 16#FFFFFFFF, R};
lift_value(_Inst, error_context, [V | R]) ->
    {V band 16#FFFFFFFF, R};
lift_value(Inst, string, [Ptr, Len | R]) ->
    {read_string(Inst, Ptr, Len), R};
lift_value(Inst, {list, u8}, [Ptr, Len | R]) ->
    {ok, Bin} = wasm:read_memory(Inst, Ptr, Len),
    {Bin, R};
lift_value(Inst, {map, K, V}, Flat) ->
    lift_value(Inst, pairs(K, V), Flat);
lift_value(Inst, {list, ElemD}, [Ptr, Len | R]) ->
    {ESize, EAlign} = size_align(ElemD),
    ok = check_aligned(Ptr, EAlign),
    ok = ensure_list_fits(Inst, Ptr, Len, ESize),
    {load_elems(Inst, ElemD, Ptr, Len, ESize), R};
lift_value(Inst, {record, Fields}, Flats) ->
    {Map, Rest} = lists:foldl(
                    fun({N, FD}, {Acc, F0}) ->
                        {V, F1} = lift_value(Inst, FD, F0),
                        {Acc#{N => V}, F1}
                    end, {#{}, Flats}, Fields),
    {Map, Rest};
lift_value(Inst, {tuple, Ds}, Flats) ->
    {Vals, Rest} = lists:foldl(
                     fun(FD, {Acc, F0}) ->
                         {V, F1} = lift_value(Inst, FD, F0),
                         {[V | Acc], F1}
                     end, {[], Flats}, Ds),
    {list_to_tuple(lists:reverse(Vals)), Rest};
lift_value(_Inst, {enum, Names}, [Disc | R]) ->
    {nth_case(Disc, Names), R};
lift_value(_Inst, {flags, Names}, Flats) ->
    {Words, R} = lists:split((length(Names) + 31) div 32, Flats),
    Bits = lists:foldl(fun(W, {Acc, Shift}) -> {Acc bor (W bsl Shift), Shift + 32} end,
                       {0, 0}, Words),
    {bits_flags(Names, element(1, Bits)), R};
lift_value(Inst, {option, D}, Flats) ->
    case lift_variant(Inst, opt_cases(D), Flats) of
        {0, _, R} -> {none, R};
        {1, V, R} -> {{some, V}, R}
    end;
lift_value(Inst, {result, OkD, ErrD}, Flats) ->
    case lift_variant(Inst, [{ok, OkD}, {error, ErrD}], Flats) of
        {0, V, R} -> {{ok, V}, R};
        {1, V, R} -> {{error, V}, R}
    end;
lift_value(Inst, {variant, Cases}, Flats) ->
    {Disc, V, R} = lift_variant(Inst, Cases, Flats),
    {Name, _} = nth_case(Disc, Cases),
    {{Name, V}, R}.

%% A discriminant, then the payload read out of the joined slots and un-coerced
%% back from the wider slot type. The slots the shorter cases did not use are
%% padding and skipped.
lift_variant(Inst, Cases, [Disc | Rest0]) ->
    Joined = join_cases(Cases),
    {SlotVals, Rest1} = lists:split(length(Joined), Rest0),
    {_, CaseD} = nth_case(Disc, Cases),
    V = case CaseD of
            none -> undefined;
            _ ->
                PayTypes = flat_types(CaseD),
                Flats = uncoerce(PayTypes, Joined, SlotVals),
                element(1, lift_value(Inst, CaseD, Flats))
        end,
    {Disc, V, Rest1}.

uncoerce([], _Joined, _Slots) -> [];
uncoerce([T | Ts], [S | Ss], [V | Vs]) ->
    [uncoerce_one(V, S, T) | uncoerce(Ts, Ss, Vs)].

%% The inverse of `coerce`, through `wasm_num` so a NaN/infinity bit pattern lifts to
%% the runtime's representation rather than failing an `<<F:32/float>>` match.
uncoerce_one(V, T, T)     -> V;
uncoerce_one(V, i32, f32) -> wasm_num:f32_from_bits(V band 16#FFFFFFFF);
uncoerce_one(V, i64, f64) -> wasm_num:f64_from_bits(V band 16#FFFFFFFFFFFFFFFF);
uncoerce_one(V, i64, f32) -> wasm_num:f32_from_bits(V band 16#FFFFFFFF);
uncoerce_one(V, i64, i32) -> V band 16#FFFFFFFF;
uncoerce_one(V, _S, _T)   -> V.

%%% -------------------------------------------------------------- memory ---

%% Read a value of `Desc` from linear memory at `Ptr`.
load(Inst, u8, Ptr)  -> read_int(Inst, Ptr, 1, unsigned);
load(Inst, u16, Ptr) -> read_int(Inst, Ptr, 2, unsigned);
load(Inst, u32, Ptr) -> read_int(Inst, Ptr, 4, unsigned);
load(Inst, handle, Ptr) -> read_int(Inst, Ptr, 4, unsigned);
load(Inst, {future, _}, Ptr) -> read_int(Inst, Ptr, 4, unsigned);
load(Inst, {stream, _}, Ptr) -> read_int(Inst, Ptr, 4, unsigned);
load(Inst, {own, _}, Ptr) -> read_int(Inst, Ptr, 4, unsigned);
load(Inst, {borrow, _}, Ptr) -> read_int(Inst, Ptr, 4, unsigned);
load(Inst, error_context, Ptr) -> read_int(Inst, Ptr, 4, unsigned);
load(Inst, u64, Ptr) -> read_int(Inst, Ptr, 8, unsigned);
load(Inst, s8, Ptr)  -> read_int(Inst, Ptr, 1, signed);
load(Inst, s16, Ptr) -> read_int(Inst, Ptr, 2, signed);
load(Inst, s32, Ptr) -> read_int(Inst, Ptr, 4, signed);
load(Inst, s64, Ptr) -> read_int(Inst, Ptr, 8, signed);
load(Inst, char, Ptr) -> valid_char(read_int(Inst, Ptr, 4, unsigned));
load(Inst, bool, Ptr) -> read_int(Inst, Ptr, 1, unsigned) =/= 0;
load(Inst, f32, Ptr) ->
    {ok, <<Bits:32/little>>} = wasm:read_memory(Inst, Ptr, 4),
    wasm_num:f32_from_bits(Bits);
load(Inst, f64, Ptr) ->
    {ok, <<Bits:64/little>>} = wasm:read_memory(Inst, Ptr, 8),
    wasm_num:f64_from_bits(Bits);
load(Inst, string, Ptr) ->
    {P, Len} = read_ptr_len(Inst, Ptr),
    read_string(Inst, P, Len);
load(Inst, {list, u8}, Ptr) ->
    {P, Len} = read_ptr_len(Inst, Ptr),
    {ok, Bin} = wasm:read_memory(Inst, P, Len),
    Bin;
load(Inst, {map, K, V}, Ptr) ->
    load(Inst, pairs(K, V), Ptr);
load(Inst, {list, ElemD}, Ptr) ->
    {P, Len} = read_ptr_len(Inst, Ptr),
    {ESize, EAlign} = size_align(ElemD),
    ok = check_aligned(P, EAlign),
    ok = ensure_list_fits(Inst, P, Len, ESize),
    load_elems(Inst, ElemD, P, Len, ESize);
load(Inst, {record, Fields}, Ptr) ->
    {Map, _} = lists:foldl(
                 fun({N, FD}, {Acc, Off0}) ->
                     {FSize, FAlign} = size_align(FD),
                     Off = align_up(Off0, FAlign),
                     {Acc#{N => load(Inst, FD, Ptr + Off)}, Off + FSize}
                 end, {#{}, 0}, Fields),
    Map;
load(Inst, {tuple, Ds}, Ptr) ->
    {Vals, _} = lists:foldl(
                  fun(FD, {Acc, Off0}) ->
                      {FSize, FAlign} = size_align(FD),
                      Off = align_up(Off0, FAlign),
                      {[load(Inst, FD, Ptr + Off) | Acc], Off + FSize}
                  end, {[], 0}, Ds),
    list_to_tuple(lists:reverse(Vals));
load(Inst, {enum, Names}, Ptr) ->
    nth_case(read_int(Inst, Ptr, disc_size(length(Names)), unsigned), Names);
load(Inst, {flags, Names}, Ptr) ->
    {Size, _} = size_align({flags, Names}),
    bits_flags(Names, read_int(Inst, Ptr, Size, unsigned));
load(Inst, {option, D}, Ptr) ->
    case load_variant(Inst, opt_cases(D), Ptr) of
        {0, _} -> none;
        {1, V} -> {some, V}
    end;
load(Inst, {result, OkD, ErrD}, Ptr) ->
    case load_variant(Inst, [{ok, OkD}, {error, ErrD}], Ptr) of
        {0, V} -> {ok, V};
        {1, V} -> {error, V}
    end;
load(Inst, {variant, Cases}, Ptr) ->
    {Idx, V} = load_variant(Inst, Cases, Ptr),
    {Name, _} = nth_case(Idx, Cases),
    {Name, V}.

load_variant(Inst, Cases, Ptr) ->
    Disc = read_int(Inst, Ptr, disc_size(length(Cases)), unsigned),
    {_, PayAlign} = payload_size_align(Cases),
    Off = align_up(disc_size(length(Cases)), PayAlign),
    {_Name, CaseD} = nth_case(Disc, Cases),
    V = case CaseD of
            none -> undefined;
            _    -> load(Inst, CaseD, Ptr + Off)
        end,
    {Disc, V}.

%%% --------------------------------------------------------------- layout ---

-doc "The size and alignment, in bytes, of a value laid out in memory.".
-spec size_align(desc() | none) -> {non_neg_integer(), pos_integer()}.
size_align(none)                                  -> {0, 1};
size_align(D) when D =:= u8; D =:= s8; D =:= bool -> {1, 1};
size_align(D) when D =:= u16; D =:= s16           -> {2, 2};
size_align(D) when D =:= u32; D =:= s32; D =:= f32; D =:= char -> {4, 4};
size_align(handle) -> {4, 4};
size_align({future, _}) -> {4, 4};
size_align({stream, _}) -> {4, 4};
size_align({own, _}) -> {4, 4};
size_align({borrow, _}) -> {4, 4};
size_align(error_context) -> {4, 4};
size_align(D) when D =:= u64; D =:= s64; D =:= f64 -> {8, 8};
size_align(string)    -> {8, 4};
size_align({list, _}) -> {8, 4};
size_align({map, _, _}) -> {8, 4};
size_align({record, Fields}) -> aggregate([D || {_, D} <- Fields]);
size_align({tuple, Ds})      -> aggregate(Ds);
size_align({enum, Names})    -> {disc_size(length(Names)), disc_size(length(Names))};
size_align({flags, Names})   -> flags_size_align(length(Names));
size_align({option, D})      -> variant_size_align(opt_cases(D));
size_align({result, Ok, Err}) -> variant_size_align([{ok, Ok}, {error, Err}]);
size_align({variant, Cases}) -> variant_size_align(Cases).

aggregate(Ds) ->
    {Size, Align} =
        lists:foldl(fun(D, {Off, A}) ->
                        {S, DA} = size_align(D),
                        {align_up(Off, DA) + S, max(A, DA)}
                    end, {0, 1}, Ds),
    {align_up(Size, Align), Align}.

variant_size_align(Cases) ->
    DiscS = disc_size(length(Cases)),
    {PaySize, PayAlign} = payload_size_align(Cases),
    Align = max(DiscS, PayAlign),
    {align_up(align_up(DiscS, PayAlign) + PaySize, Align), Align}.

payload_size_align(Cases) ->
    lists:foldl(fun({_, none}, Acc) -> Acc;
                   ({_, D}, {S, A}) ->
                        {DS, DA} = size_align(D),
                        {max(S, DS), max(A, DA)}
                end, {0, 1}, Cases).

flags_size_align(N) when N =< 8  -> {1, 1};
flags_size_align(N) when N =< 16 -> {2, 2};
flags_size_align(N) when N =< 32 -> {4, 4};
flags_size_align(N)              -> {4 * ((N + 31) div 32), 4}.

disc_size(N) when N =< 256   -> 1;
disc_size(N) when N =< 65536 -> 2;
disc_size(_)                 -> 4.

%%% ---------------------------------------------------------- flat types ---

-doc "The flat core value types a descriptor lowers to (`i32|i64|f32|f64`).".
-spec flat_types(desc()) -> [i32 | i64 | f32 | f64].
flat_types(D) when D =:= u8; D =:= u16; D =:= u32;
                   D =:= s8; D =:= s16; D =:= s32; D =:= char; D =:= bool -> [i32];
flat_types(handle) -> [i32];
flat_types({future, _}) -> [i32];
flat_types({stream, _}) -> [i32];
flat_types({own, _}) -> [i32];
flat_types({borrow, _}) -> [i32];
flat_types(error_context) -> [i32];
flat_types(D) when D =:= u64; D =:= s64 -> [i64];
flat_types(f32) -> [f32];
flat_types(f64) -> [f64];
flat_types(string)    -> [i32, i32];
flat_types({list, _}) -> [i32, i32];
flat_types({map, _, _}) -> [i32, i32];
flat_types({record, Fields}) -> lists:append([flat_types(D) || {_, D} <- Fields]);
flat_types({tuple, Ds})      -> lists:append([flat_types(D) || D <- Ds]);
flat_types({enum, _})        -> [i32];
flat_types({flags, Names})   -> lists:duplicate((length(Names) + 31) div 32, i32);
flat_types({option, D})      -> [i32 | join_cases(opt_cases(D))];
flat_types({result, Ok, Err}) -> [i32 | join_cases([{ok, Ok}, {error, Err}])];
flat_types({variant, Cases}) -> [i32 | join_cases(Cases)].

%% The payload slots of a variant: the per-slot join of the cases' flat types.
join_cases(Cases) ->
    lists:foldl(fun({_, none}, Acc) -> Acc;
                   ({_, D}, Acc) -> join_lists(Acc, flat_types(D))
                end, [], Cases).

join_lists(A, B) -> join_lists(A, B, []).
join_lists([], [], Acc)          -> lists:reverse(Acc);
join_lists([X | Xs], [], Acc)    -> join_lists(Xs, [], [X | Acc]);
join_lists([], [Y | Ys], Acc)    -> join_lists([], Ys, [Y | Acc]);
join_lists([X | Xs], [Y | Ys], Acc) -> join_lists(Xs, Ys, [join(X, Y) | Acc]).

join(T, T)     -> T;
join(i32, f32) -> i32;
join(f32, i32) -> i32;
join(_, _)     -> i64.

%%% -------------------------------------------------------------- memory io ---

place_bytes(Inst, Bin) ->
    Len = byte_size(Bin),
    Ptr = realloc(Inst, 1, Len),
    ok = wasm:write_memory(Inst, Ptr, Bin),
    {Ptr, Len}.

%% Encode a string (a UTF-8 Erlang binary) into guest memory per the active encoding, and
%% return `(ptr, len)` where `len` is in the encoding's units: bytes for utf8/latin1,
%% 16-bit code units for utf16. For latin1+utf16 the high bit of `len` marks utf16.
place_string(Inst, Bin) ->
    case string_encoding() of
        utf8 ->
            place_bytes(Inst, Bin);
        utf16 ->
            {Ptr, Bytes} = place_bytes(Inst, to_utf16le(Bin)),
            {Ptr, Bytes div 2};
        latin1_utf16 ->
            case to_latin1(Bin) of
                {ok, Latin1} ->
                    place_bytes(Inst, Latin1);
                error ->
                    {Ptr, Bytes} = place_bytes(Inst, to_utf16le(Bin)),
                    {Ptr, (Bytes div 2) bor 16#80000000}
            end
    end.

%% Read a string of `Len` units at `Ptr` per the active encoding and return it as a UTF-8
%% Erlang binary. Invalid bytes for the encoding are a guest error, which traps.
read_string(Inst, Ptr, Len) ->
    case string_encoding() of
        utf8 ->
            {ok, Bin} = wasm:read_memory(Inst, Ptr, Len),
            valid_utf8(Bin);
        utf16 ->
            ok = check_aligned(Ptr, 2),
            {ok, Bin} = wasm:read_memory(Inst, Ptr, Len * 2),
            from_utf16le(Bin);
        latin1_utf16 ->
            case Len band 16#80000000 of
                0 ->
                    {ok, Bin} = wasm:read_memory(Inst, Ptr, Len),
                    from_latin1(Bin);
                _ ->
                    ok = check_aligned(Ptr, 2),
                    Units = Len band 16#7FFFFFFF,
                    {ok, Bin} = wasm:read_memory(Inst, Ptr, Units * 2),
                    from_utf16le(Bin)
            end
    end.

to_utf16le(Bin) ->
    case unicode:characters_to_binary(Bin, utf8, {utf16, little}) of
        Out when is_binary(Out) -> Out;
        _                       -> wasm_error:trap(invalid_utf8, #{})
    end.

from_utf16le(Bin) ->
    case unicode:characters_to_binary(Bin, {utf16, little}, utf8) of
        Out when is_binary(Out) -> Out;
        _                       -> wasm_error:trap(invalid_utf16, #{})
    end.

%% latin1 holds only code points below 256; `error` when the string needs utf16.
to_latin1(Bin) ->
    case unicode:characters_to_binary(Bin, utf8, latin1) of
        Out when is_binary(Out) -> {ok, Out};
        _                       -> error
    end.

from_latin1(Bin) ->
    %% Every byte is a code point 0..255, always valid; widen to UTF-8.
    unicode:characters_to_binary(Bin, latin1, utf8).

place_list(Inst, ElemD, List) ->
    Len = length(List),
    {ESize, EAlign} = size_align(ElemD),
    Ptr = realloc(Inst, EAlign, Len * ESize),
    ok = store_elems(Inst, ElemD, Ptr, List, ESize),
    {Ptr, Len}.

%% A list of u32 crosses guest memory a block at a time, one read or write of
%% at most 64 KiB each, instead of one call per element: a 4,096-element echo
%% made 4,097 reads and 4,096 writes. Bounds and alignment are checked by the
%% caller before anything is read, so the errors are the ones the per-element
%% path gave. Every other element type still goes one element at a time.
-define(LIST_BLOCK, 16384).

load_elems(Inst, u32, Ptr, Len, _ESize) ->
    lists:append(
      [begin
           {ok, Bin} = wasm:read_memory(Inst, Ptr + First * 4, N * 4),
           [V || <<V:32/little>> <= Bin]
       end || {First, N} <- blocks(Len)]);
load_elems(Inst, ElemD, Ptr, Len, ESize) ->
    [load(Inst, ElemD, Ptr + I * ESize) || I <- lists:seq(0, Len - 1)].

store_elems(Inst, u32, Ptr, List, _ESize) ->
    store_blocks(Inst, Ptr, List);
store_elems(Inst, ElemD, Ptr, List, ESize) ->
    _ = [store(Inst, ElemD, Ptr + I * ESize, V)
         || {V, I} <- lists:zip(List, lists:seq(0, length(List) - 1))],
    ok.

%% The same encoding `store/4' writes for one u32, a block at a time.
store_blocks(_Inst, _Ptr, []) -> ok;
store_blocks(Inst, Ptr, List) ->
    {Block, Rest} = take(?LIST_BLOCK, List, []),
    Bin = << <<(V band 16#FFFFFFFF):32/little>> || V <- Block >>,
    ok = wasm:write_memory(Inst, Ptr, Bin),
    store_blocks(Inst, Ptr + byte_size(Bin), Rest).

take(0, Rest, Acc) -> {lists:reverse(Acc), Rest};
take(_, [], Acc) -> {lists:reverse(Acc), []};
take(N, [V | Rest], Acc) -> take(N - 1, Rest, [V | Acc]).

%% `{First, Count}' for each block of a list of `Len' elements.
blocks(Len) ->
    [{First, min(?LIST_BLOCK, Len - First)}
     || First <- lists:seq(0, Len - 1, ?LIST_BLOCK)].

%% Write a value of `Desc` into linear memory at `Ptr`.
store(Inst, D, Ptr, V) when D =:= u8; D =:= s8 ->
    ok = wasm:write_memory(Inst, Ptr, <<(V band 16#FF):8>>);
store(Inst, bool, Ptr, V) ->
    ok = wasm:write_memory(Inst, Ptr, <<(bool_int(V)):8>>);
store(Inst, D, Ptr, V) when D =:= u16; D =:= s16 ->
    ok = wasm:write_memory(Inst, Ptr, <<(V band 16#FFFF):16/little>>);
store(Inst, {future, _}, Ptr, V) -> store(Inst, handle, Ptr, V);
store(Inst, {stream, _}, Ptr, V) -> store(Inst, handle, Ptr, V);
store(Inst, {own, _}, Ptr, V) -> store(Inst, handle, Ptr, V);
store(Inst, {borrow, _}, Ptr, V) -> store(Inst, handle, Ptr, V);
store(Inst, error_context, Ptr, V) -> store(Inst, handle, Ptr, V);
store(Inst, D, Ptr, V) when D =:= u32; D =:= s32; D =:= char; D =:= handle ->
    ok = wasm:write_memory(Inst, Ptr, <<(V band 16#FFFFFFFF):32/little>>);
store(Inst, D, Ptr, V) when D =:= u64; D =:= s64 ->
    ok = wasm:write_memory(Inst, Ptr, <<(V band 16#FFFFFFFFFFFFFFFF):64/little>>);
store(Inst, f32, Ptr, V) ->
    ok = wasm:write_memory(Inst, Ptr, <<(wasm_num:f32_to_bits(V)):32/little>>);
store(Inst, f64, Ptr, V) ->
    ok = wasm:write_memory(Inst, Ptr, <<(wasm_num:f64_to_bits(V)):64/little>>);
store(Inst, string, Ptr, Bin) ->
    {P, Len} = place_string(Inst, Bin),
    write_ptr_len(Inst, Ptr, P, Len);
store(Inst, {list, u8}, Ptr, Bin) ->
    {P, Len} = place_bytes(Inst, Bin),
    write_ptr_len(Inst, Ptr, P, Len);
store(Inst, {map, K, V}, Ptr, M) ->
    store(Inst, pairs(K, V), Ptr, entries(M));
store(Inst, {list, ElemD}, Ptr, List) ->
    {P, Len} = place_list(Inst, ElemD, List),
    write_ptr_len(Inst, Ptr, P, Len);
store(Inst, {record, Fields}, Ptr, Map) ->
    _ = lists:foldl(fun({N, FD}, Off0) ->
                        {FS, FA} = size_align(FD),
                        Off = align_up(Off0, FA),
                        ok = store(Inst, FD, Ptr + Off, maps:get(N, Map)),
                        Off + FS
                    end, 0, Fields),
    ok;
store(Inst, {tuple, Ds}, Ptr, Tuple) ->
    _ = lists:foldl(fun({FD, I}, Off0) ->
                        {FS, FA} = size_align(FD),
                        Off = align_up(Off0, FA),
                        ok = store(Inst, FD, Ptr + Off, element(I, Tuple)),
                        Off + FS
                    end, 0, lists:zip(Ds, lists:seq(1, length(Ds)))),
    ok;
store(Inst, {enum, Names}, Ptr, Name) ->
    store_int(Inst, Ptr, disc_size(length(Names)), index_of(Name, Names));
store(Inst, {flags, Names}, Ptr, Set) ->
    {Size, _} = size_align({flags, Names}),
    store_int(Inst, Ptr, Size, flags_bits(Names, Set));
store(Inst, {option, D}, Ptr, Opt) ->
    store_variant(Inst, opt_cases(D), Ptr, opt_to_variant(Opt));
store(Inst, {result, OkD, ErrD}, Ptr, R) ->
    store_variant(Inst, [{ok, OkD}, {error, ErrD}], Ptr, result_to_variant(R));
store(Inst, {variant, Cases}, Ptr, {Name, Payload}) ->
    store_variant(Inst, Cases, Ptr, {Name, Payload}).

store_variant(Inst, Cases, Ptr, {Name, Payload}) ->
    Idx = index_of(Name, [N || {N, _} <- Cases]),
    ok = store_int(Inst, Ptr, disc_size(length(Cases)), Idx),
    {_, CaseD} = lists:nth(Idx + 1, Cases),
    case CaseD of
        none -> ok;
        _ ->
            {_, PayAlign} = payload_size_align(Cases),
            Off = align_up(disc_size(length(Cases)), PayAlign),
            store(Inst, CaseD, Ptr + Off, Payload)
    end.

%%% --------------------------------------------------------------- helpers ---

bool_int(true)  -> 1;
bool_int(false) -> 0.

from_signed(V, Bits) ->
    case (V bsr (Bits - 1)) band 1 of
        1 -> V - (1 bsl Bits);
        0 -> V
    end.

%% A lifted char must be a Unicode scalar value: in range and not a surrogate. An
%% out-of-range or surrogate code point is a guest error, which traps.
valid_char(V) when V >= 0, V =< 16#D7FF -> V;
valid_char(V) when V >= 16#E000, V =< 16#10FFFF -> V;
valid_char(V) -> wasm_error:trap(invalid_char, #{value => V}).

%% A lifted string must be valid UTF-8; invalid bytes are a guest error, which
%% traps. `characters_to_binary` returns the binary unchanged when it is valid.
valid_utf8(Bin) ->
    case unicode:characters_to_binary(Bin, utf8, utf8) of
        Out when is_binary(Out) -> Out;
        _                       -> wasm_error:trap(invalid_utf8, #{})
    end.

opt_cases(D) -> [{<<"none">>, none}, {<<"some">>, D}].

opt_to_variant(none)      -> {<<"none">>, undefined};
opt_to_variant({some, V}) -> {<<"some">>, V}.

result_to_variant({ok, V})    -> {ok, V};
result_to_variant({error, V}) -> {error, V}.

%% `lists:nth(Disc + 1, Cases)` guarded: a discriminant the guest wrote that is
%% negative or past the last case is malformed data. It traps with a named reason
%% rather than raising a `function_clause` out of `lists:nth`.
nth_case(Disc, Cases) ->
    case Disc >= 0 andalso Disc < length(Cases) of
        true  -> lists:nth(Disc + 1, Cases);
        false -> wasm_error:trap(invalid_discriminant,
                                 #{disc => Disc, count => length(Cases)})
    end.

index_of(X, L) -> index_of(X, L, 0).
index_of(X, [X | _], I) -> I;
index_of(X, [_ | T], I) -> index_of(X, T, I + 1);
%% A variant/enum/flags name the caller lowered that is not one of the type's cases
%% is malformed input; it traps rather than running off the end into a function_clause.
index_of(X, [], _I)     -> wasm_error:trap(unknown_case, #{name => X}).

flags_bits(Names, Set) ->
    %% A supplied flag that is not one of the type's declared names is malformed
    %% input. The fold iterates the declared names, so an unknown one would be
    %% silently dropped; reject it instead.
    case Set -- Names of
        []        -> ok;
        [Bad | _] -> wasm_error:trap(unknown_case, #{name => Bad})
    end,
    lists:foldl(fun(N, Acc) ->
                    case lists:member(N, Set) of
                        true  -> Acc bor (1 bsl index_of(N, Names));
                        false -> Acc
                    end
                end, 0, Names).

bits_flags(Names, Bits) ->
    [N || N <- Names, ((Bits bsr index_of(N, Names)) band 1) =:= 1].

%% A list of `Len` elements of `ESize` bytes occupies `[Ptr, Ptr + Len * ESize)`. Bound
%% that span against linear memory before building the element index list, so a hostile
%% `(ptr, len)` a guest wrote cannot drive an unbounded allocation ahead of the
%% per-element reads that would otherwise be what finally fails. One wasm page is 64 KiB.
ensure_list_fits(Inst, Ptr, Len, ESize) ->
    Fits = Len >= 0 andalso Ptr >= 0 andalso
           case wasm:memory_size(Inst) of
               {ok, Pages} -> Ptr + Len * ESize =< Pages * 65536;
               {error, _}  -> false
           end,
    case Fits of
        true  -> ok;
        false -> wasm_error:trap(out_of_bounds_memory_access,
                                 #{ptr => Ptr, len => Len, elem_size => ESize})
    end.

align_up(N, A) -> ((N + A - 1) div A) * A.

%% A pointer into linear memory must be aligned to its type; the Canonical ABI traps a
%% by-memory value (result, spilled parameters, list data, a UTF-16 string) whose pointer
%% is not, rather than reading a misaligned value. `Align` is a power of two, so a bitmask
%% tests it; byte alignment (1) is always satisfied.
check_aligned(_Ptr, 1) -> ok;
check_aligned(Ptr, Align) when Ptr band (Align - 1) =:= 0 -> ok;
check_aligned(Ptr, Align) ->
    wasm_error:trap(unaligned, #{ptr => Ptr, alignment => Align}).

%% Allocate `Size` bytes aligned to `Align` in the guest and return the pointer.
%% A component whose realloc is not a `cabi_realloc` export reachable on this
%% instance (a multi-core component, where the lowering names its own realloc)
%% installs that function with `with_realloc/2`; otherwise the guest's
%% `cabi_realloc` export is called, as a single-core component has always done.
%% A realloc that traps fails the call with its trap.
realloc(Inst, Align, Size) ->
    Answer = no_leave(
               fun() ->
                   case get(?REALLOC) of
                       undefined ->
                           wasm:call(Inst, <<"cabi_realloc">>, [0, 0, Align, Size]);
                       Fun ->
                           Fun(#{}, [0, 0, Align, Size])
                   end
               end),
    case Answer of
        {ok, [Ptr]} -> Ptr;
        {error, E} -> throw({wasm_error, E})
    end.

-doc """
Run `Fun`, a call that must not leave its component instance: a `realloc` or
a `post-return`. While it runs, `may_leave/0` is false, and every async and
thread built-in traps.
""".
-spec no_leave(fun(() -> T)) -> T.
no_leave(Fun) ->
    N = case get(?NO_LEAVE) of undefined -> 0; M -> M end,
    put(?NO_LEAVE, N + 1),
    try Fun()
    after
        case N of
            0 -> erase(?NO_LEAVE);
            _ -> put(?NO_LEAVE, N)
        end
    end.

-doc "Whether the running call may leave its component instance.".
-spec may_leave() -> boolean().
may_leave() -> get(?NO_LEAVE) =:= undefined.

read_int(Inst, Ptr, Bytes, Sign) ->
    {ok, Bin} = wasm:read_memory(Inst, Ptr, Bytes),
    case Sign of
        unsigned -> binary:decode_unsigned(Bin, little);
        signed   -> from_signed(binary:decode_unsigned(Bin, little), Bytes * 8)
    end.

store_int(Inst, Ptr, Bytes, V) ->
    ok = wasm:write_memory(Inst, Ptr, <<V:(Bytes * 8)/little>>).

read_ptr_len(Inst, Ptr) ->
    {ok, <<P:32/little, Len:32/little>>} = wasm:read_memory(Inst, Ptr, 8),
    {P, Len}.

write_ptr_len(Inst, Ptr, P, Len) ->
    ok = wasm:write_memory(Inst, Ptr, <<P:32/little, Len:32/little>>).

%% What a map is at the ABI, `list<tuple<K, V>>', so that every list and
%% tuple path serves it; and its entries, from an Erlang map as well.
pairs(K, V) -> {list, {tuple, [K, V]}}.

entries(M) when is_map(M) -> maps:to_list(M);
entries(L) -> L.
