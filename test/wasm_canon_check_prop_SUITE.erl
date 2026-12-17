-module(wasm_canon_check_prop_SUITE).
-moduledoc """
The argument check and the Canonical ABI agree, over generated types.

`wasm_canon_prop_SUITE` round-trips values through the `vectors` guest, one
fixed type per export. This generates the types too: nested records, tuples,
variants, options, results, flags, enums and lists of them, around every
primitive. For each, a generated value must pass `wasm_canon:check/2`, so the
check accepts every shape the descriptor admits, and lowering it into a
memory and lifting it back must give the value again, so the shapes it
accepts are the ones lifting produces. A parameter list long enough spills to
memory, as the specification says, and goes through the store and load path.

Floats are exact in binary32 and binary64, as in `wasm_canon_prop_SUITE`, so
the round trip is `=:=`.
""".

-compile([export_all, nowarn_export_all]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").
-include_lib("proper/include/proper.hrl").

-define(NUMTESTS, 300).

%% A memory and a bump allocator, as `cabi_realloc' is called: lowering a
%% string, a list or a spilled parameter list allocates through it.
-define(ALLOCATOR, ~"""
(module
  (memory (export "memory") 1)
  (global $top (mut i32) (i32.const 16))
  (func (export "cabi_realloc")
        (param $old i32) (param $oldsize i32) (param $align i32)
        (param $size i32) (result i32)
    (local $p i32) (local $need i32)
    (local.set $p
      (i32.and (i32.add (global.get $top)
                        (i32.sub (local.get $align) (i32.const 1)))
               (i32.sub (i32.const 0) (local.get $align))))
    (global.set $top (i32.add (local.get $p) (local.get $size)))
    (local.set $need
      (i32.sub (global.get $top) (i32.mul (memory.size) (i32.const 65536))))
    (if (i32.gt_s (local.get $need) (i32.const 0))
      (then
        (drop (memory.grow
                (i32.add (i32.div_u (local.get $need) (i32.const 65536))
                         (i32.const 1))))))
    (local.get $p)))
""").

all() ->
    [generated_values_pass_the_check, lowering_then_lifting_gives_them_back,
     a_shorter_case_pads_a_float_slot_with_a_float,
     flags_past_32_lower_to_one_word_each].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(wasm),
    Config.

end_per_suite(_Config) -> ok.

init_per_testcase(_Case, Config) ->
    {ok, M} = wasm:compile({wat, ?ALLOCATOR}),
    {ok, Inst} = wasm:instantiate(M, #{}),
    [{inst, Inst} | Config].

end_per_testcase(_Case, Config) ->
    wasm:destroy(?config(inst, Config)).

%%% --------------------------------------------------------------- cases ---

generated_values_pass_the_check(_Config) ->
    run(?FORALL({Descs, Values}, params(),
                wasm_canon:check(Descs, Values) =:= ok)).

lowering_then_lifting_gives_them_back(Config) ->
    Inst = ?config(inst, Config),
    run(?FORALL({Descs, Values}, params(),
                begin
                    Flats = wasm_canon:lower_params(Inst, Descs, Values),
                    {Back, []} = wasm_canon:lift_params(Inst, Descs, Flats),
                    Back =:= Values
                end)).

%% The property found these two. `option<f64>' = `none' padded its `f64'
%% slot with the integer 0, which a core function taking an `f64' refuses;
%% inside another variant the padding could not be reinterpreted as float
%% bits, and lowering raised.
a_shorter_case_pads_a_float_slot_with_a_float(Config) ->
    Inst = ?config(inst, Config),
    ?assertEqual([0, 0.0],
                 wasm_canon:lower_params(Inst, [{option, f64}], [none])),
    {ok, M} = wasm:compile({wat, ~"""
        (module (func (export "is-some") (param i32 f64) (result i32)
          (local.get 0)))
        """}),
    {ok, Core} = wasm:instantiate(M, #{}),
    ?assertEqual({ok, [0]},
                 wasm:call(Core, ~"is-some",
                           wasm_canon:lower_params(Inst, [{option, f64}],
                                                   [none]))),
    ok = wasm:destroy(Core),
    Nested = {variant, [{~"a", {tuple, [u16, string]}},
                        {~"b", {result, u32, {tuple, [u32, f32]}}}]},
    V = {~"b", {ok, 44}},
    Flats = wasm_canon:lower_params(Inst, [Nested], [V]),
    ?assertEqual({[V], []}, wasm_canon:lift_params(Inst, [Nested], Flats)).

%% `flat_types/1' counts one i32 for each 32 flags; lowering passed one
%% integer of all the bits.
flags_past_32_lower_to_one_word_each(Config) ->
    Inst = ?config(inst, Config),
    Names = [integer_to_binary(N) || N <- lists:seq(1, 40)],
    D = {flags, Names},
    V = [~"1", ~"33", ~"40"],
    Flats = wasm_canon:lower_params(Inst, [D], [V]),
    ?assertEqual([1, (1 bsl 0) bor (1 bsl 7)], Flats),
    ?assertEqual({[V], []}, wasm_canon:lift_params(Inst, [D], Flats)).

run(P) ->
    ?assert(proper:quickcheck(P, [{numtests, ?NUMTESTS}, {to_file, user}])).

%%% ---------------------------------------------------------- generators ---

%% One to six parameters: past sixteen flat values they spill to memory.
params() ->
    ?LET(Descs, ?LET(N, integer(1, 6), vector(N, desc())),
         {Descs, [value(D) || D <- Descs]}).

desc() -> ?SIZED(S, desc(min(3, S div 10))).

desc(0) -> primitive();
desc(N) ->
    frequency([{3, primitive()},
               {1, ?LAZY(?LET(D, desc(N - 1), {list, D}))},
               {1, ?LAZY(record(N - 1))},
               {1, ?LAZY(?LET(Ds, short(desc(N - 1)), {tuple, Ds}))},
               {1, ?LAZY(variant(N - 1))},
               {1, ?LAZY(?LET(D, desc(N - 1), {option, D}))},
               {1, ?LAZY(?LET({Ok, Err}, {arm(N - 1), arm(N - 1)},
                              {result, Ok, Err}))},
               {1, ?LAZY(?LET({K, V}, {map_key(), desc(N - 1)},
                              {map, K, V}))},
               {1, ?LET(Names, names(5), {enum, Names})},
               {1, ?LET(Names, names(40), {flags, Names})}]).

primitive() ->
    oneof([u8, u16, u32, u64, s8, s16, s32, s64, f32, f64, bool, char,
           string, {list, u8}, handle, {own, 0}, {borrow, 2}, {stream, u8},
           {future, u32}, error_context]).

map_key() ->
    oneof([bool, u8, u16, u32, u64, s8, s16, s32, s64, char, string]).

record(N) ->
    ?LET(Names, names(4),
         ?LET(Ds, vector(length(Names), desc(N)),
              {record, lists:zip(Names, Ds)})).

variant(N) ->
    ?LET(Names, names(4),
         ?LET(Ps, vector(length(Names), arm(N)),
              {variant, lists:zip(Names, Ps)})).

arm(N) -> oneof([none, desc(N)]).

short(G) -> ?LET(K, integer(1, 4), vector(K, G)).

%% Distinct names, as a type has them.
names(Max) ->
    ?LET(K, integer(1, Max),
         [<<"n", (integer_to_binary(I))/binary>> || I <- lists:seq(1, K)]).

value(u8) -> uint(8);
value(u16) -> uint(16);
value(u32) -> uint(32);
value(u64) -> uint(64);
value(s8) -> sint(8);
value(s16) -> sint(16);
value(s32) -> sint(32);
value(s64) -> sint(64);
value(f32) -> float_value(?LET(N, integer(-100000, 100000), N / 8),
                          16#7FFFFF);
value(f64) -> float_value(?LET(N, integer(-1000000, 1000000), N / 16),
                          16#FFFFFFFFFFFFF);
value(bool) -> boolean();
value(char) -> scalar();
value(string) ->
    ?LET(Cs, short_list(scalar()), unicode:characters_to_binary(Cs));
value({list, u8}) -> binary();
value({list, D}) -> short_list(value(D));
%% Duplicate keys and their order are kept, so any list of pairs.
value({map, K, V}) -> short_list({value(K), value(V)});
value({record, Fields}) ->
    ?LET(Vs, [value(D) || {_, D} <- Fields],
         maps:from_list(lists:zip([N || {N, _} <- Fields], Vs)));
value({tuple, Ds}) -> ?LET(Vs, [value(D) || D <- Ds], list_to_tuple(Vs));
value({variant, Cases}) -> oneof([case_value(N, P) || {N, P} <- Cases]);
value({enum, Names}) -> elements(Names);
value({flags, Names}) ->
    %% A subset in declared order, as lifting gives it back.
    ?LET(Bits, vector(length(Names), boolean()),
         [N || {true, N} <- lists:zip(Bits, Names)]);
value({option, D}) -> oneof([none, ?LET(V, value(D), {some, V})]);
value({result, Ok, Err}) -> oneof([case_value(ok, Ok), case_value(error, Err)]);
value(_Handle) -> uint(32).

case_value(Name, none) -> {Name, undefined};
case_value(Name, D) -> ?LET(V, value(D), {Name, V}).

float_value(Finite, Mantissa) ->
    frequency([{8, Finite}, {1, oneof([infinity, neg_infinity])},
               {1, ?LET({S, P}, {integer(0, 1), integer(1, Mantissa)},
                        {nan, S, P})}]).

short_list(G) -> ?SIZED(S, ?LET(K, integer(0, min(8, S)), vector(K, G))).

uint(Bits) -> integer(0, (1 bsl Bits) - 1).
sint(Bits) -> integer(-(1 bsl (Bits - 1)), (1 bsl (Bits - 1)) - 1).

scalar() -> oneof([integer(0, 16#D7FF), integer(16#E000, 16#10FFFF)]).
