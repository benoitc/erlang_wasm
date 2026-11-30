-module(wasm_component_describe_SUITE).
-moduledoc """
`wasm_component:describe/1`: every export and import of a component with its
types, read from the binary.

Each case describes a committed fixture, checks the descriptors against the
ones the other component suites write by hand, then calls the export with
the described signature and checks it answers what the hand-written one
does. The world-level types of `vectors` (a record, a variant, an enum and
flags) are imported as equal to a type the component defines; before
`describe/1` they were a bare type index in every signature read from the
binary.
""".

-compile([export_all, nowarn_export_all]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

all() ->
    [every_value_type_is_described,
     a_world_type_is_resolved_where_a_function_names_it,
     described_signatures_call_the_vectors_guest,
     a_resource_constructor_and_method_are_described,
     described_signatures_drive_a_resource,
     interface_exports_carry_their_interface,
     a_composed_component_describes_its_nested_exports,
     async_exports_are_marked_async,
     imports_list_their_functions_with_types,
     a_prepared_component_describes_as_its_bytes,
     describing_runs_no_guest_code,
     several_named_results_are_described_as_named,
     an_async_import_type_is_marked_async,
     what_is_not_a_component_is_an_error].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(wasm),
    Config.

end_per_suite(_Config) -> ok.

%%% --------------------------------------------------------------- cases ---

every_value_type_is_described(_Config) ->
    {ok, #{exports := Exports, imports := []}} = describe("vectors"),
    ?assertEqual(length(vectors()), length(Exports)),
    lists:foreach(
      fun({Name, Desc}) ->
              E = export(Name, Exports),
              ?assertMatch(#{interface := none, kind := func, async := false},
                           E),
              ?assertEqual(Name, maps:get(func, E)),
              ?assertEqual({Name, [{~"v", Desc}], Desc},
                           {Name, maps:get(params, E), maps:get(result, E)})
      end, vectors()),
    %% The binary's order.
    ?assertEqual([N || {N, _} <- vectors()], [N || #{name := N} <- Exports]).

%% `point' is imported as equal to the record the component defines, so a
%% function that takes a point takes that record. The signature the linker
%% reads for the handle checks was `{[{typeref, 1}], {typeref, 1}}'.
a_world_type_is_resolved_where_a_function_names_it(_Config) ->
    {ok, <<_:8/binary, Sec/binary>>} = file:read_file(fixture("vectors")),
    Parsed = wasm_component_link:parsed(Sec),
    Types = wasm_component_types:type_space(Sec),
    #{sigs := Sigs} = wasm_component_link:resource_info(Parsed, 0, Types),
    ?assertEqual({[point()], point()}, maps:get(~"echo-point", Sigs)),
    ?assertEqual({[shape()], shape()}, maps:get(~"echo-shape", Sigs)),
    ?assertEqual({[color()], color()}, maps:get(~"echo-color", Sigs)),
    ?assertEqual({[perms()], perms()}, maps:get(~"echo-perms", Sigs)).

described_signatures_call_the_vectors_guest(_Config) ->
    {ok, Bin} = file:read_file(fixture("vectors")),
    {ok, #{exports := Exports}} = wasm_component:describe(Bin),
    {ok, I} = wasm_component:instantiate(Bin),
    try
        lists:foreach(
          fun({Name, Desc, Value}) ->
                  Described = sig(export(Name, Exports)),
                  ?assertEqual(
                     wasm_component:call(I, Name, {[Desc], Desc}, [Value]),
                     wasm_component:call(I, Name, Described, [Value]))
          end, samples())
    after
        wasm_component:destroy(I)
    end.

a_resource_constructor_and_method_are_described(_Config) ->
    {ok, #{exports := Exports, imports := []}} = describe("counter"),
    Iface = ~"example:counter/counters",
    Q = fun(F) -> <<Iface/binary, "#", F/binary>> end,
    ?assertMatch(#{interface := Iface, func := ~"counter",
                   kind := constructor, resource := ~"counter",
                   params := [{~"init", u32}], result := {own, _}},
                 export(Q(~"[constructor]counter"), Exports)),
    ?assertMatch(#{interface := Iface, func := ~"increment", kind := method,
                   resource := ~"counter",
                   params := [{~"self", {borrow, _}}, {~"by", u32}],
                   result := u32},
                 export(Q(~"[method]counter.increment"), Exports)),
    ?assertMatch(#{func := ~"make-counter", kind := func,
                   params := [{~"init", u32}], result := {own, _}},
                 export(Q(~"make-counter"), Exports)),
    ?assertNot(maps:is_key(resource, export(Q(~"make-counter"), Exports))).

%% The resource suite writes `{[u32], {own, 0}}' and `{[{borrow, 0}, u32],
%% u32}'; the described ones make the same calls.
described_signatures_drive_a_resource(_Config) ->
    {ok, Bin} = file:read_file(fixture("counter")),
    {ok, #{exports := Exports}} = wasm_component:describe(Bin),
    Q = fun(F) -> <<"example:counter/counters#", F/binary>> end,
    New = Q(~"[constructor]counter"),
    Inc = Q(~"[method]counter.increment"),
    Run = fun(NewSig, IncSig) ->
                  {ok, I} = wasm_component:instantiate(Bin),
                  try
                      {ok, H} = wasm_component:call(I, New, NewSig, [41]),
                      wasm_component:call(I, Inc, IncSig, [H, 1])
                  after
                      wasm_component:destroy(I)
                  end
          end,
    ?assertEqual({ok, 42}, Run({[u32], {own, 0}}, {[{borrow, 0}, u32], u32})),
    ?assertEqual({ok, 42}, Run(sig(export(New, Exports)),
                               sig(export(Inc, Exports)))).

interface_exports_carry_their_interface(_Config) ->
    {ok, Bin} = file:read_file(fixture("ifaceexports")),
    {ok, #{exports := Exports}} = wasm_component:describe(Bin),
    ?assertEqual([~"local:t/api#renamed", ~"local:t/api#greet",
                  ~"local:t/api#post-returns", ~"local:t/api#utf16",
                  ~"local:t/api#twin", ~"local:t/wrapped#renamed"],
                 [N || #{name := N} <- Exports]),
    ?assertMatch(#{interface := ~"local:t/wrapped", func := ~"renamed"},
                 export(~"local:t/wrapped#renamed", Exports)),
    %% What `wasm_component_iface_SUITE' answers with `{[], u32}' and
    %% `{[], string}'.
    Expected = #{~"local:t/api#renamed" => {ok, 1},
                 ~"local:t/api#greet" => {ok, ~"hi there"},
                 ~"local:t/api#utf16" => {ok, ~"héllo"},
                 ~"local:t/api#twin" => {ok, 2},
                 ~"local:t/wrapped#renamed" => {ok, 1}},
    {ok, I} = wasm_component:instantiate(Bin, #{}, #{loader => compile}),
    try
        maps:foreach(
          fun(Name, Answer) ->
                  ?assertEqual({Name, Answer},
                               {Name, wasm_component:call(
                                        I, Name, sig(export(Name, Exports)),
                                        [])})
          end, Expected)
    after
        wasm_component:destroy(I)
    end.

%% A composed component has no core of its own: `run' is the nested
%% consumer's, and its imports are what the composition imports, WASI.
a_composed_component_describes_its_nested_exports(_Config) ->
    lists:foreach(
      fun({Fixture, Result, Answer}) ->
              {ok, Bin} = file:read_file(fixture(Fixture)),
              {ok, #{exports := [Run], imports := Imports}} =
                  wasm_component:describe(Bin),
              ?assertMatch(#{name := ~"run", interface := none,
                             params := [], result := Result, async := false},
                           Run),
              ?assert(lists:any(fun(#{name := N}) ->
                                        binary:match(N, ~"wasi:") =/= nomatch
                                end, Imports)),
              {ok, I} = wasm_component:instantiate(
                          Bin, wasi_preview2:command(#{}),
                          #{loader => compile}),
              try
                  ?assertEqual(Answer,
                               wasm_component:call(I, ~"run", sig(Run), []))
              after
                  wasm_component:destroy(I, fun(_) -> ok end)
              end
      end, [{"composed_greet", string, {ok, ~"hello, wasm"}},
            {"composed_counter", u32, {ok, 42}}]).

async_exports_are_marked_async(_Config) ->
    {ok, Bin} = file:read_file(fixture("asyncval")),
    {ok, #{exports := Exports}} = wasm_component:describe(Bin),
    %% The order the interface's wrapper exports them, as the WIT declares.
    ?assertEqual([~"run#read-future", ~"run#sum-stream", ~"run#make-future",
                  ~"run#make-stream"],
                 [N || #{name := N} <- Exports]),
    ?assert(lists:all(fun(#{async := A}) -> A end, Exports)),
    ?assertMatch(#{interface := ~"run", func := ~"sum-stream",
                   params := [{~"s", {stream, u8}}], result := u32},
                 export(~"run#sum-stream", Exports)),
    {ok, I} = wasm_component:instantiate(Bin),
    try
        Sum = export(~"run#sum-stream", Exports),
        ?assertEqual(
           wasm_component:call_async(I, ~"run#sum-stream",
                                     {[{stream, u8}], u32}, [<<1, 2, 3>>]),
           wasm_component:call_async(I, ~"run#sum-stream", sig(Sum),
                                     [<<1, 2, 3>>])),
        Make = export(~"run#make-future", Exports),
        ?assertEqual({ok, 42},
                     wasm_component:call_async(I, ~"run#make-future",
                                               sig(Make), [42]))
    after
        wasm_component:destroy(I)
    end,
    %% Lifted async, with a callback and stackful, whatever the type says.
    {ok, #{exports := Lifts}} = describe("asynclifts"),
    ?assertMatch([#{name := ~"callback-none", async := true, result := none},
                  #{name := ~"stackful-u32", async := true, result := u32}],
                 Lifts).

imports_list_their_functions_with_types(_Config) ->
    {ok, #{imports := [Clock], exports := Exports}} = describe("hostcall"),
    ?assertEqual(
       #{name => ~"example:host/clock", kind => interface,
         funcs => [#{func => ~"now", params => [], result => u64,
                     async => false},
                   #{func => ~"add", params => [{~"a", u32}, {~"b", u32}],
                     result => u32, async => false}]},
       Clock),
    ?assertMatch(#{params := [{~"a", u32}, {~"b", u32}], result := u32},
                 export(~"read-add", Exports)),
    {ok, #{imports := [Host]}} = describe("hostagg"),
    ?assertMatch(#{name := ~"example:agg/host", kind := interface,
                   funcs := [#{func := ~"shout", params := [{~"s", string}],
                               result := string}]},
                 Host),
    %% The described import signature builds a host function the guest
    %% calls, as the hand-written one in `wasm_component_import_SUITE' does.
    [#{params := Ps, result := R}] = maps:get(funcs, Host),
    Shout = wasm_component:import_fun({[D || {_, D} <- Ps], R},
                                      fun([S]) -> string:uppercase(S) end),
    {ok, Bin} = file:read_file(fixture("hostagg")),
    {ok, I} = wasm_component:instantiate(
                Bin, #{{~"example:agg/host", ~"shout"} => Shout}),
    try
        ?assertEqual({ok, ~"<<HI>>"},
                     wasm_component:call(I, ~"announce", {[string], string},
                                         [~"hi"]))
    after
        wasm_component:destroy(I)
    end.

a_prepared_component_describes_as_its_bytes(_Config) ->
    [begin
         {ok, Bin} = file:read_file(fixture(F)),
         {ok, P} = wasm_component:prepare(Bin),
         ?assertEqual(wasm_component:describe(Bin),
                      wasm_component:describe(P))
     end || F <- ["vectors", "counter", "composed_greet"]].

%% No core module is compiled, loaded or instantiated, and no WebAssembly
%% runs. `twocore_trap''s entry core traps in its start function, so it never
%% instantiates, and it describes all the same.
describing_runs_no_guest_code(_Config) ->
    MFAs = [{wasm, compile, 1}, {wasm, load, 1}, {wasm, instantiate, 3},
            {wasm, call, 3}, {wasm_instance, new, 3}, {wasm_exec, call, 5}],
    lists:foreach(
      fun(F) ->
              {ok, Bin} = file:read_file(fixture(F)),
              {Result, Calls} = calls_during(
                                  fun() -> wasm_component:describe(Bin) end,
                                  MFAs),
              ?assertMatch({F, {ok, #{exports := _}}, []}, {F, Result, Calls})
      end, ["vectors", "counter", "composed_greet", "twocore_trap"]),
    {ok, Trap} = file:read_file(fixture("twocore_trap")),
    ?assertMatch({error, _}, wasm_component:instantiate(Trap)),
    %% The trace sees a call when there is one.
    {ok, Vec} = file:read_file(fixture("vectors")),
    {_, Seen} = calls_during(fun() -> wasm_component:instantiate(Vec) end,
                             MFAs),
    ?assertNotEqual([], Seen).

%% The encoding the toolchain writes today has no named results, so the
%% component is written by hand: one import of `func(x: u32) -> (a: u32,
%% b: string)'.
several_named_results_are_described_as_named(_Config) ->
    Type = <<1, 16#40, 1, 1, $x, 16#79, 1, 2, 1, $a, 16#79, 1, $b, 16#73>>,
    Import = <<1, 0, 1, $f, 1, 0>>,
    Bin = component([{7, Type}, {10, Import}]),
    ?assertEqual({ok, #{exports => [],
                        imports => [#{name => ~"f", kind => func,
                                      funcs => [#{func => ~"f",
                                                  params => [{~"x", u32}],
                                                  result => {named,
                                                             [{~"a", u32},
                                                              {~"b", string}]},
                                                  async => false}]}]}},
                 wasm_component:describe(Bin)).

%% `(type (func async (param "x" u32) (result u32)))', imported.
an_async_import_type_is_marked_async(_Config) ->
    Type = <<1, 16#43, 1, 1, $x, 16#79, 0, 16#79>>,
    Import = <<1, 0, 1, $g, 1, 0>>,
    ?assertMatch({ok, #{imports := [#{funcs := [#{async := true,
                                                 params := [{~"x", u32}],
                                                 result := u32}]}]}},
                 wasm_component:describe(component([{7, Type},
                                                    {10, Import}]))).

what_is_not_a_component_is_an_error(_Config) ->
    {ok, Core} = wasm:encode({wat, ~"(module)"}),
    ?assertMatch({error, #{class := malformed, kind := not_a_component}},
                 wasm_component:describe(Core)),
    ?assertMatch({error, #{class := malformed, kind := not_wasm}},
                 wasm_component:describe(~"hello")),
    {ok, Bin} = file:read_file(fixture("vectors")),
    ?assertMatch({error, #{class := malformed}},
                 wasm_component:describe(binary:part(Bin, 0, 200))),
    ?assertMatch({error, #{class := malformed}},
                 wasm_component:describe(not_a_binary)),
    %% A type this runtime does not decode, in place of the record.
    Bad = component([{7, <<1, 16#41, 1, 16#00, 16#50>>}]),
    ?assertMatch({error, #{class := malformed, kind := unsupported_type}},
                 wasm_component:describe(Bad)).

%%% -------------------------------------------------------------- helpers ---

%% What `F' returns, and the calls to `MFAs' made in this process meanwhile.
calls_during(F, MFAs) ->
    Self = self(),
    Tracer = spawn_link(fun() -> collect(Self, []) end),
    _ = [erlang:trace_pattern(MFA, true, [global]) || MFA <- MFAs],
    _ = erlang:trace(self(), true, [call, {tracer, Tracer}]),
    Result = try F()
             after
                 _ = erlang:trace(self(), false, [call]),
                 _ = [erlang:trace_pattern(MFA, false, [global])
                      || MFA <- MFAs]
             end,
    Ref = erlang:trace_delivered(self()),
    receive {trace_delivered, _, Ref} -> ok end,
    Tracer ! {done, Self},
    receive {calls, Tracer, Calls} -> {Result, Calls} end.

collect(Owner, Acc) ->
    receive
        {trace, _, call, {M, F, Args}} ->
            collect(Owner, [{M, F, length(Args)} | Acc]);
        {done, Owner} ->
            Owner ! {calls, self(), lists:reverse(Acc)}
    end.

describe(Fixture) ->
    {ok, Bin} = file:read_file(fixture(Fixture)),
    wasm_component:describe(Bin).

export(Name, Exports) ->
    case [E || #{name := N} = E <- Exports, N =:= Name] of
        [E] -> E;
        Other -> ct:fail({export, Name, Other})
    end.

sig(#{params := Params, result := Result}) ->
    {[D || {_, D} <- Params], Result}.

%% A component of the given sections, each `{Id, Content}'.
component(Sections) ->
    iolist_to_binary([<<0, "asm", 16#0d, 0, 1, 0>>
                      | [[Id, leb(byte_size(C)), C] || {Id, C} <- Sections]]).

leb(N) when N < 128 -> <<N>>;
leb(N) -> <<1:1, (N band 127):7, (leb(N bsr 7))/binary>>.

vectors() ->
    [{~"echo-u8", u8}, {~"echo-u16", u16}, {~"echo-u32", u32},
     {~"echo-u64", u64}, {~"echo-s8", s8}, {~"echo-s16", s16},
     {~"echo-s32", s32}, {~"echo-s64", s64}, {~"echo-f32", f32},
     {~"echo-f64", f64}, {~"echo-bool", bool}, {~"echo-char", char},
     {~"echo-string", string}, {~"echo-list-u32", {list, u32}},
     {~"echo-list-string", {list, string}}, {~"echo-point", point()},
     {~"echo-shape", shape()}, {~"echo-color", color()},
     {~"echo-option", {option, u32}}, {~"echo-result", {result, u32, string}},
     {~"echo-perms", perms()}, {~"echo-tuple", {tuple, [u8, string, bool]}}].

samples() ->
    [{~"echo-u8", u8, 255}, {~"echo-s16", s16, -32768},
     {~"echo-u64", u64, 18446744073709551615}, {~"echo-f64", f64, -2.5},
     {~"echo-char", char, 16#1F600}, {~"echo-string", string, ~"héllo"},
     {~"echo-list-u32", {list, u32}, [1, 2, 4294967295]},
     {~"echo-list-string", {list, string}, [~"a", ~""]},
     {~"echo-point", point(), #{~"x" => -1, ~"y" => 2}},
     {~"echo-shape", shape(), {~"rect", #{~"x" => 1, ~"y" => -2}}},
     {~"echo-shape", shape(), {~"unit", undefined}},
     {~"echo-color", color(), ~"blue"},
     {~"echo-option", {option, u32}, {some, 7}},
     {~"echo-result", {result, u32, string}, {error, ~"bad"}},
     {~"echo-perms", perms(), [~"read", ~"exec"]},
     {~"echo-tuple", {tuple, [u8, string, bool]}, {200, ~"hi", true}}].

point() -> {record, [{~"x", s32}, {~"y", s32}]}.
shape() -> {variant, [{~"circle", f64}, {~"rect", point()}, {~"unit", none}]}.
color() -> {enum, [~"red", ~"green", ~"blue"]}.
perms() -> {flags, [~"read", ~"write", ~"exec"]}.

fixture(Name) ->
    filename:join([code:lib_dir(wasm), "..", "..", "..", "..", "test",
                   "fixtures", "component", Name ++ ".component.wasm"]).
