-module(wasm_component_map_SUITE).
-moduledoc """
The Component Model's `map<K, V>`, which WASI 0.3.1 and later require.

A map is a list of key-value pairs at the ABI, with no promise that keys are
unique, so it lifts to a list of `{Key, Value}` in the order it was sent,
duplicates kept, and lowers from such a list or from an Erlang map. The
fixture is `test/fixtures/component/maptype/maptype.wat`.

A map's key is a primitive type other than a float, and its value holds no
handle, stream, future or error-context. wasm-tools 1.256 accepts both
`badkey` and `badvalue`; the rule is the specification's (Binary.md, and
`test/validation/map.wast` in the Component Model repository).
""".

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

-export([all/0, init_per_suite/1, end_per_suite/1]).
-export([a_map_round_trips_in_order_with_duplicates/1,
         an_erlang_map_is_taken_as_an_argument/1,
         a_map_the_guest_builds_lifts_to_pairs/1,
         a_host_import_answers_a_map/1,
         describe_names_the_map_type/1,
         a_float_key_is_refused/1,
         a_handle_in_the_value_is_refused/1]).

-define(MAP, {map, string, u32}).

all() ->
    [a_map_round_trips_in_order_with_duplicates,
     an_erlang_map_is_taken_as_an_argument,
     a_map_the_guest_builds_lifts_to_pairs,
     a_host_import_answers_a_map,
     describe_names_the_map_type,
     a_float_key_is_refused,
     a_handle_in_the_value_is_refused].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(wasm),
    Config.

end_per_suite(_Config) -> ok.

a_map_round_trips_in_order_with_duplicates(_Config) ->
    Pairs = [{~"b", 2}, {~"a", 1}, {~"b", 3}],
    ?assertEqual({ok, Pairs},
                 wasm_component:call(inst(), ~"echo", {[?MAP], ?MAP}, [Pairs])),
    ?assertEqual({ok, []},
                 wasm_component:call(inst(), ~"echo", {[?MAP], ?MAP}, [[]])).

an_erlang_map_is_taken_as_an_argument(_Config) ->
    ?assertEqual({ok, 6},
                 wasm_component:call(inst(), ~"sum", {[?MAP], u32},
                                     [#{~"x" => 1, ~"y" => 5}])),
    {ok, Echoed} = wasm_component:call(inst(), ~"echo", {[?MAP], ?MAP},
                                       [#{~"x" => 1, ~"y" => 5}]),
    ?assertEqual([{~"x", 1}, {~"y", 5}], lists:sort(Echoed)),
    %% A value of the wrong type in an entry is refused before the call.
    ?assertMatch({error, _},
                 wasm_component:call(inst(), ~"sum", {[?MAP], u32},
                                     [[{~"x", -1}]])).

a_map_the_guest_builds_lifts_to_pairs(_Config) ->
    ?assertEqual({ok, [{1, ~"one"}, {2, ~"two"}]},
                 wasm_component:call(inst(), ~"numbers",
                                     {[], {map, u32, string}}, [])).

a_host_import_answers_a_map(_Config) ->
    Pairs = host(fun([]) -> [{~"p", 5}, {~"q", 7}, {~"p", 1}] end),
    ?assertEqual({ok, 13},
                 wasm_component:call(inst(Pairs), ~"sum-host", {[], u32}, [])),
    AsMap = host(fun([]) -> #{~"p" => 5, ~"q" => 7} end),
    ?assertEqual({ok, 12},
                 wasm_component:call(inst(AsMap), ~"sum-host", {[], u32}, [])).

describe_names_the_map_type(_Config) ->
    {ok, #{exports := Exports}} = wasm_component:describe(fixture("maptype")),
    [Numbers] = [E || #{func := ~"numbers"} = E <- Exports],
    ?assertMatch(#{result := {map, u32, string}}, Numbers).

a_float_key_is_refused(_Config) ->
    ?assertMatch({error, #{class := malformed, kind := unsupported_type}},
                 wasm_component:describe(fixture("maptype_badkey"))).

a_handle_in_the_value_is_refused(_Config) ->
    ?assertMatch({error, #{class := malformed, kind := unsupported_type}},
                 wasm_component:describe(fixture("maptype_badvalue"))).

%%% ---------------------------------------------------------------- helpers ---

inst() ->
    inst(host(fun([]) -> [] end)).

%% `test:map/host' `pairs', answering what `Fun' gives.
host(Fun) ->
    wasm_component:import_fun({[], ?MAP}, Fun).

inst(Pairs) ->
    Imports = #{{~"test:map/host", ~"pairs"} => Pairs},
    {ok, Inst} = wasm_component:instantiate(fixture("maptype"), Imports),
    Inst.

fixture(Name) ->
    Dir = filename:join([code:lib_dir(wasm), "..", "..", "..", "..",
                         "test", "fixtures", "component"]),
    {ok, Bin} = file:read_file(filename:join(Dir, Name ++ ".component.wasm")),
    Bin.
