-module(wasm_component_check_SUITE).
-moduledoc """
Arguments are checked against their descriptors before anything is lowered.

`call/4` used to mask an integer to the width of its type, so 256 passed as a
`u8` reached the guest as 0 and a negative `u32` wrapped; a char and a
string's UTF-8 went in unchecked; a wrong Erlang type raised inside the call
and came back as `malformed` / `internal`; and a name that is not a case of
the type trapped `unknown_case` after part of the value was in guest memory.
Each case here passes a value that does not fit and expects
`invalid` / `bad_argument`, with the path to the value, before the guest
runs. A host function's result is checked the same way, and a bad one traps
`host_error`.
""".

-compile([export_all, nowarn_export_all]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

all() ->
    [every_integer_bound_is_checked,
     a_masked_integer_is_refused_by_call,
     floats_and_booleans_are_checked,
     a_char_is_a_unicode_scalar_value,
     a_string_is_valid_utf8,
     a_record_has_exactly_its_fields,
     a_tuple_has_its_arity,
     a_variant_names_one_of_its_cases,
     an_enum_and_flags_name_their_cases,
     option_and_result_have_their_shapes,
     lists_are_checked_element_by_element,
     handles_are_integers,
     the_path_leads_to_the_value,
     a_large_value_is_not_copied_into_the_error,
     a_wrong_number_of_arguments_is_refused,
     the_guest_does_not_run_when_a_check_fails,
     an_unknown_case_is_refused_before_lowering,
     an_async_call_checks_its_arguments,
     a_host_function_returning_a_bad_value_traps,
     a_host_function_returning_a_bad_string_traps,
     check_runs_the_check_alone,
     what_lifting_produces_passes].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(wasm),
    Config.

end_per_suite(_Config) -> ok.

%%% --------------------------------------------------------------- cases ---

every_integer_bound_is_checked(_Config) ->
    Widths = [{u8, 0, 16#FF}, {u16, 0, 16#FFFF}, {u32, 0, 16#FFFFFFFF},
              {u64, 0, 16#FFFFFFFFFFFFFFFF},
              {s8, -16#80, 16#7F}, {s16, -16#8000, 16#7FFF},
              {s32, -16#80000000, 16#7FFFFFFF},
              {s64, -16#8000000000000000, 16#7FFFFFFFFFFFFFFF}],
    lists:foreach(
      fun({D, Min, Max}) ->
              ok = check([D], [Min]),
              ok = check([D], [Max]),
              ?assertMatch({D, {error, #{class := invalid, kind := bad_argument,
                                         ctx := #{path := [0], expected := D,
                                                  got := _}}}},
                           {D, check([D], [Min - 1])}),
              ?assertMatch({D, {error, #{ctx := #{got := _}}}},
                           {D, check([D], [Max + 1])}),
              {error, #{ctx := #{got := Below}}} = check([D], [Min - 1]),
              {error, #{ctx := #{got := Above}}} = check([D], [Max + 1]),
              ?assertEqual({Min - 1, Max + 1}, {Below, Above}),
              ?assertMatch({error, #{ctx := #{got := binary}}},
                           check([D], [<<"1">>])),
              ?assertMatch({error, #{ctx := #{got := 1.0}}}, check([D], [1.0]))
      end, Widths).

%% Before, `call/4' masked 256 to the width of a `u8' and the guest echoed 0.
a_masked_integer_is_refused_by_call(_Config) ->
    with_vectors(
      fun(I) ->
              ?assertMatch({error, #{class := invalid, kind := bad_argument,
                                     ctx := #{path := [0], expected := u8,
                                              got := 256}}},
                           wasm_component:call(I, ~"echo-u8", {[u8], u8},
                                               [256])),
              ?assertMatch({error, #{kind := bad_argument,
                                     ctx := #{got := -1}}},
                           wasm_component:call(I, ~"echo-u32", {[u32], u32},
                                               [-1])),
              ?assertEqual({ok, 255},
                           wasm_component:call(I, ~"echo-u8", {[u8], u8},
                                               [255]))
      end).

floats_and_booleans_are_checked(_Config) ->
    [ok = check([F], [V]) || F <- [f32, f64],
                             V <- [0.0, -1.5, infinity, neg_infinity,
                                   {nan, 0, 1}, {nan, 1, 16#400000}]],
    ?assertMatch({error, #{ctx := #{got := 1}}}, check([f64], [1])),
    ?assertMatch({error, #{ctx := #{got := nan}}}, check([f32], [nan])),
    ?assertMatch({error, #{ctx := #{got := tuple}}},
                 check([f32], [{nan, 0, 16#800000}])),
    ?assertMatch({error, #{ctx := #{got := tuple}}},
                 check([f32], [{nan, 0, 0}])),
    ok = check([f64], [{nan, 0, 16#FFFFFFFFFFFFF}]),
    ok = check([bool, bool], [true, false]),
    ?assertMatch({error, #{ctx := #{got := 1}}}, check([bool], [1])),
    ?assertMatch({error, #{ctx := #{got := yes}}}, check([bool], [yes])).

a_char_is_a_unicode_scalar_value(_Config) ->
    [ok = check([char], [C]) || C <- [0, $A, 16#D7FF, 16#E000, 16#10FFFF]],
    [?assertMatch({C, {error, #{kind := bad_argument,
                               ctx := #{expected := char, got := C}}}},
                  {C, check([char], [C])})
     || C <- [-1, 16#D800, 16#DBFF, 16#DC00, 16#DFFF, 16#110000]],
    ?assertMatch({error, #{ctx := #{got := binary}}}, check([char], [~"a"])).

a_string_is_valid_utf8(_Config) ->
    [ok = check([string], [S]) || S <- [<<>>, ~"ascii", ~"héllo", ~"😀"]],
    Bad = [<<16#FF>>, <<"ok", 16#C0, 16#80>>, <<16#ED, 16#A0, 16#80>>,
           <<16#F4, 16#90, 16#80, 16#80>>, <<"cut", 16#E2, 16#82>>],
    [?assertMatch({S, {error, #{kind := bad_argument,
                               ctx := #{expected := string, got := binary}}}},
                  {S, check([string], [S])}) || S <- Bad],
    ?assertMatch({error, #{ctx := #{got := list}}}, check([string], ["abc"])),
    %% A string in a list, and one a record holds.
    ?assertMatch({error, #{ctx := #{path := [0, 1]}}},
                 check([{list, string}], [[~"a", <<16#FF>>]])),
    ok = check([{list, u8}], [<<16#FF, 0>>]),
    ?assertMatch({error, #{ctx := #{expected := {list, u8}, got := list}}},
                 check([{list, u8}], [[1, 2]])).

a_record_has_exactly_its_fields(_Config) ->
    P = point(),
    ok = check([P], [#{~"x" => 1, ~"y" => -1}]),
    ?assertMatch({error, #{kind := bad_argument,
                           ctx := #{path := [0, ~"y"], expected := s32,
                                    got := missing}}},
                 check([P], [#{~"x" => 1}])),
    ?assertMatch({error, #{kind := bad_argument,
                           ctx := #{path := [0], expected := P, got := map,
                                    field := ~"z"}}},
                 check([P], [#{~"x" => 1, ~"y" => 2, ~"z" => 3}])),
    %% Atom keys are not the field names.
    ?assertMatch({error, #{ctx := #{path := [0, ~"x"], got := missing}}},
                 check([P], [#{x => 1, y => 2}])),
    ?assertMatch({error, #{ctx := #{path := [0, ~"x"], got := 1 bsl 31}}},
                 check([P], [#{~"x" => 1 bsl 31, ~"y" => 0}])),
    ?assertMatch({error, #{ctx := #{path := [0], got := list}}},
                 check([P], [[{~"x", 1}, {~"y", 2}]])).

a_tuple_has_its_arity(_Config) ->
    T = {tuple, [u8, string, bool]},
    ok = check([T], [{1, ~"a", true}]),
    ?assertMatch({error, #{ctx := #{path := [0], expected := T, got := tuple}}},
                 check([T], [{1, ~"a"}])),
    ?assertMatch({error, #{ctx := #{path := [0, 2], expected := bool,
                                    got := 1}}},
                 check([T], [{1, ~"a", 1}])),
    ?assertMatch({error, #{ctx := #{path := [0], got := list}}},
                 check([T], [[1, ~"a", true]])).

a_variant_names_one_of_its_cases(_Config) ->
    S = shape(),
    ok = check([S], [{~"circle", 1.5}]),
    ok = check([S], [{~"unit", undefined}]),
    ?assertMatch({error, #{kind := bad_argument,
                           ctx := #{path := [0], expected := S, got := tuple,
                                    name := ~"square"}}},
                 check([S], [{~"square", 1.0}])),
    ?assertMatch({error, #{ctx := #{path := [0, {'case', ~"rect"}, ~"y"],
                                    got := missing}}},
                 check([S], [{~"rect", #{~"x" => 1}}])),
    ?assertMatch({error, #{ctx := #{path := [0, {'case', ~"unit"}],
                                    expected := none, got := 1}}},
                 check([S], [{~"unit", 1}])),
    ?assertMatch({error, #{ctx := #{path := [0], got := circle}}},
                 check([S], [circle])),
    ?assertMatch({error, #{ctx := #{path := [0], got := tuple}}},
                 check([S], [{circle, 1.5}])).

an_enum_and_flags_name_their_cases(_Config) ->
    C = color(),
    ok = check([C], [~"blue"]),
    ?assertMatch({error, #{ctx := #{path := [0], expected := C, got := binary,
                                    name := ~"purple"}}},
                 check([C], [~"purple"])),
    ?assertMatch({error, #{ctx := #{got := blue}}}, check([C], [blue])),
    F = perms(),
    ok = check([F], [[]]),
    ok = check([F], [[~"exec", ~"read"]]),
    ?assertMatch({error, #{ctx := #{path := [0, 1], expected := F,
                                    got := binary, name := ~"run"}}},
                 check([F], [[~"read", ~"run"]])),
    ?assertMatch({error, #{ctx := #{path := [0], got := binary}}},
                 check([F], [~"read"])).

option_and_result_have_their_shapes(_Config) ->
    O = {option, u32},
    ok = check([O, O], [none, {some, 1}]),
    ?assertMatch({error, #{ctx := #{path := [0], expected := O,
                                    got := undefined}}},
                 check([O], [undefined])),
    ?assertMatch({error, #{ctx := #{path := [0], got := 1}}}, check([O], [1])),
    ?assertMatch({error, #{ctx := #{path := [0, some], expected := u32,
                                    got := -1}}},
                 check([O], [{some, -1}])),
    R = {result, u32, string},
    ok = check([R, R], [{ok, 1}, {error, ~"no"}]),
    ?assertMatch({error, #{ctx := #{path := [0, error], expected := string}}},
                 check([R], [{error, 1}])),
    ?assertMatch({error, #{ctx := #{path := [0, ok], got := binary}}},
                 check([R], [{ok, ~"1"}])),
    ?assertMatch({error, #{ctx := #{path := [0], got := ok}}},
                 check([R], [ok])),
    %% An arm with no type takes `undefined', as lifting gives it, or `none'.
    U = {result, none, none},
    ok = check([U, U, U], [{ok, undefined}, {error, undefined}, {ok, none}]),
    ?assertMatch({error, #{ctx := #{path := [0, ok], expected := none}}},
                 check([U], [{ok, 0}])).

lists_are_checked_element_by_element(_Config) ->
    ok = check([{list, u32}], [[0, 16#FFFFFFFF]]),
    ?assertMatch({error, #{ctx := #{path := [0, 2], expected := u32,
                                    got := 16#100000000}}},
                 check([{list, u32}], [[0, 1, 16#100000000]])),
    ?assertMatch({error, #{ctx := #{path := [0], got := list}}},
                 check([{list, u32}], [[1 | 2]])),
    ?assertMatch({error, #{ctx := #{path := [0], got := binary}}},
                 check([{list, u32}], [<<1, 2>>])).

handles_are_integers(_Config) ->
    [ok = check([D], [7]) || D <- [handle, {own, 0}, {borrow, 0},
                                   {stream, u8}, {future, u32},
                                   error_context]],
    [?assertMatch({D, {error, #{ctx := #{expected := D, got := V}}}},
                  {D, check([D], [V])})
     || D <- [{own, 0}, {borrow, 3}, handle], V <- [-1, 1 bsl 32, ref]].

%% The path goes from the parameter down to the value: a field, an index, a
%% case, an option and a result arm.
the_path_leads_to_the_value(_Config) ->
    Inner = {record, [{~"tags", {list, {option, {result, u8, string}}}}]},
    D = {variant, [{~"leaf", none}, {~"node", Inner}]},
    V = {~"node", #{~"tags" => [none, {some, {ok, 1}}, {some, {ok, 300}}]}},
    ?assertMatch({error, #{ctx := #{path := [1, {'case', ~"node"}, ~"tags", 2,
                                             some, ok],
                                    expected := u8, got := 300}}},
                 check([u8, D], [0, V])),
    %% `format/1' shows it.
    {error, E} = check([u8, D], [0, V]),
    Line = iolist_to_binary(wasm_error:format(E)),
    ?assertNotEqual(nomatch, binary:match(Line, ~"path")).

%% A value that is not an integer, a float or an atom is named by its type,
%% so a large binary is not copied into the error.
a_large_value_is_not_copied_into_the_error(_Config) ->
    Big = binary:copy(<<16#FF>>, 1 bsl 20),
    {error, #{ctx := Ctx} = E} = check([string], [Big]),
    ?assertEqual(binary, maps:get(got, Ctx)),
    ?assert(byte_size(term_to_binary(E)) < 2000),
    {error, #{ctx := #{got := list}}} = check([u8],
                                             [lists:seq(1, 100000)]).

a_wrong_number_of_arguments_is_refused(_Config) ->
    ?assertMatch({error, #{class := invalid, kind := bad_argument,
                           ctx := #{path := [], expected := 2, got := 1}}},
                 check([u8, u8], [1])),
    ?assertMatch({error, #{ctx := #{path := [], expected := 0, got := 1}}},
                 check([], [1])),
    ?assertMatch({error, #{ctx := #{path := [], got := map}}},
                 check([u8], #{})).

%% `read-add' calls the host's `add'. A check that fails stops the call
%% before the guest runs, so the host never hears of it.
the_guest_does_not_run_when_a_check_fails(_Config) ->
    Self = self(),
    Add = wasm_component:import_fun({[u32, u32], u32},
                                    fun([A, B]) ->
                                            Self ! {add, A, B},
                                            A + B
                                    end),
    Now = wasm_component:import_fun({[], u64}, fun([]) -> 0 end),
    {ok, I} = wasm_component:instantiate(
                fixture_bytes("hostcall"),
                #{{~"example:host/clock", ~"now"} => Now,
                  {~"example:host/clock", ~"add"} => Add}),
    try
        Sig = {[u32, u32], u32},
        ?assertEqual({ok, 3}, wasm_component:call(I, ~"read-add", Sig, [1, 2])),
        receive {add, 1, 2} -> ok after 1000 -> ct:fail(no_host_call) end,
        ?assertMatch({error, #{kind := bad_argument,
                               ctx := #{path := [1], got := 16#100000000}}},
                     wasm_component:call(I, ~"read-add", Sig,
                                         [1, 16#100000000])),
        ?assertMatch({error, #{kind := bad_argument}},
                     wasm_component:call(I, ~"read-add", Sig, [1, two])),
        receive
            {add, _, _} = Msg -> ct:fail({guest_ran, Msg})
        after 100 -> ok
        end
    after
        wasm_component:destroy(I)
    end.

%% A name that is not a case used to trap `unknown_case' from inside the
%% lowering.
an_unknown_case_is_refused_before_lowering(_Config) ->
    with_vectors(
      fun(I) ->
              ?assertMatch({error, #{class := invalid, kind := bad_argument,
                                     ctx := #{name := ~"purple"}}},
                           wasm_component:call(I, ~"echo-color",
                                               {[color()], color()},
                                               [~"purple"])),
              ?assertMatch({error, #{kind := bad_argument,
                                     ctx := #{name := ~"run"}}},
                           wasm_component:call(I, ~"echo-perms",
                                               {[perms()], perms()},
                                               [[~"run"]])),
              ?assertMatch({error, #{kind := bad_argument,
                                     ctx := #{path := [0, ~"y"]}}},
                           wasm_component:call(I, ~"echo-point",
                                               {[point()], point()},
                                               [#{~"x" => 1}]))
      end).

%% `make-future(x: u8)' echoes `x' through a future; 256 came back as 0.
an_async_call_checks_its_arguments(_Config) ->
    {ok, I} = wasm_component:instantiate(fixture_bytes("asyncval")),
    try
        Sig = {[u8], {future, u8}},
        ?assertEqual({ok, 200}, wasm_component:call_async(I, ~"run#make-future",
                                                          Sig, [200])),
        ?assertMatch({error, #{kind := bad_argument,
                               ctx := #{path := [0], got := 256}}},
                     wasm_component:call_async(I, ~"run#make-future", Sig,
                                               [256])),
        ?assertMatch({error, #{kind := bad_argument}},
                     wasm_component:start_async(I, ~"run#make-future", Sig,
                                                [-1])),
        %% A stream argument takes the forms `call_async/4' documents.
        ?assertEqual({ok, 6},
                     wasm_component:call_async(I, ~"run#sum-stream",
                                               {[{stream, u8}], u32},
                                               [<<1, 2, 3>>]))
    after
        wasm_component:destroy(I)
    end.

%% `now' returns a `u64'. A negative one was masked to 2^64 - 1.
a_host_function_returning_a_bad_value_traps(_Config) ->
    Now = wasm_component:import_fun({[], u64}, fun([]) -> -1 end),
    Add = wasm_component:import_fun({[u32, u32], u32},
                                    fun([_, _]) -> not_a_number end),
    {ok, I} = wasm_component:instantiate(
                fixture_bytes("hostcall"),
                #{{~"example:host/clock", ~"now"} => Now,
                  {~"example:host/clock", ~"add"} => Add}),
    try
        ?assertMatch({error, #{class := trap, kind := host_error,
                               ctx := #{path := [], expected := u64,
                                        got := -1, reason := _}}},
                     wasm_component:call(I, ~"read-now", {[], u64}, [])),
        ?assertMatch({error, #{class := trap, kind := host_error,
                               ctx := #{expected := u32,
                                        got := not_a_number}}},
                     wasm_component:call(I, ~"read-add", {[u32, u32], u32},
                                         [1, 2]))
    after
        wasm_component:destroy(I)
    end.

%% `shout' returns a string, lowered through memory.
a_host_function_returning_a_bad_string_traps(_Config) ->
    Shout = wasm_component:import_fun({[string], string},
                                      fun([_]) -> <<16#FF, 16#FE>> end),
    {ok, I} = wasm_component:instantiate(
                fixture_bytes("hostagg"),
                #{{~"example:agg/host", ~"shout"} => Shout}),
    try
        ?assertMatch({error, #{class := trap, kind := host_error,
                               ctx := #{path := [], expected := string,
                                        got := binary}}},
                     wasm_component:call(I, ~"announce", {[string], string},
                                         [~"hi"]))
    after
        wasm_component:destroy(I)
    end.

check_runs_the_check_alone(_Config) ->
    Sig = {[u8, string], none},
    ?assertEqual(ok, wasm_component:check(Sig, [1, ~"a"])),
    ?assertMatch({error, #{class := invalid, kind := bad_argument,
                           ctx := #{path := [1], expected := string}}},
                 wasm_component:check(Sig, [1, 2])),
    %% A descriptor that is not one.
    ?assertMatch({error, #{kind := bad_argument, ctx := #{expected := u7}}},
                 wasm_component:check({[u7], none}, [1])),
    ?assertMatch({error, _}, wasm_component:check(not_a_sig, [1])).

%% Every value the guest echoes back passes the check: lifting and the
%% check agree on the shapes.
what_lifting_produces_passes(_Config) ->
    with_vectors(
      fun(I) ->
              [begin
                   {ok, Back} = wasm_component:call(I, E, {[D], D}, [V]),
                   ?assertEqual({E, ok}, {E, check([D], [Back])})
               end || {E, D, V} <- samples()]
      end).

%%% -------------------------------------------------------------- helpers ---

check(Descs, Values) -> wasm_component:check({Descs, none}, Values).

with_vectors(Fun) ->
    {ok, I} = wasm_component:instantiate(fixture_bytes("vectors")),
    try Fun(I) after wasm_component:destroy(I) end.

samples() ->
    [{~"echo-u8", u8, 255}, {~"echo-s64", s64, -1},
     {~"echo-f32", f32, -2.25}, {~"echo-char", char, 16#1F600},
     {~"echo-string", string, ~"héllo"},
     {~"echo-list-string", {list, string}, [~"a", ~""]},
     {~"echo-point", point(), #{~"x" => -1, ~"y" => 2}},
     {~"echo-shape", shape(), {~"unit", undefined}},
     {~"echo-shape", shape(), {~"rect", #{~"x" => 1, ~"y" => 2}}},
     {~"echo-color", color(), ~"green"},
     {~"echo-option", {option, u32}, none},
     {~"echo-result", {result, u32, string}, {error, ~"no"}},
     {~"echo-perms", perms(), [~"read", ~"exec"]},
     {~"echo-tuple", {tuple, [u8, string, bool]}, {1, ~"a", false}}].

point() -> {record, [{~"x", s32}, {~"y", s32}]}.
shape() -> {variant, [{~"circle", f64}, {~"rect", point()}, {~"unit", none}]}.
color() -> {enum, [~"red", ~"green", ~"blue"]}.
perms() -> {flags, [~"read", ~"write", ~"exec"]}.

fixture_bytes(Name) ->
    {ok, Bin} = file:read_file(
                  filename:join([code:lib_dir(wasm), "..", "..", "..", "..",
                                 "test", "fixtures", "component",
                                 Name ++ ".component.wasm"])),
    Bin.
