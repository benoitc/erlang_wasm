-module(wasm_component_attrs_SUITE).
-moduledoc """
The attributes an import or export name may carry, which WASI 0.3.1 and
later require a runtime to read: `implements`, `version-suffix` and
`external-id`.

An import that implements an interface is served by its own name first and
then by the interface, so two imports of one interface can be served apart,
or both by one host. The fixtures are under
`test/fixtures/component/attrs/`: `attrs` is built on the single-core path,
`attrslinked` by the linker.
""".

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

-export([all/0, init_per_suite/1, end_per_suite/1]).
-export([two_imports_of_one_interface_are_served_apart/1,
         one_host_of_the_interface_serves_both/1,
         the_name_is_found_before_the_interface/1,
         the_linker_finds_them_the_same_way/1,
         an_external_id_is_read_and_reported/1,
         describe_reports_the_attributes/1,
         implements_on_a_function_is_refused/1,
         implements_on_an_interface_name_is_refused/1,
         every_attribute_is_read_once/1]).

all() ->
    [two_imports_of_one_interface_are_served_apart,
     one_host_of_the_interface_serves_both,
     the_name_is_found_before_the_interface,
     the_linker_finds_them_the_same_way,
     an_external_id_is_read_and_reported,
     describe_reports_the_attributes,
     implements_on_a_function_is_refused,
     implements_on_an_interface_name_is_refused,
     every_attribute_is_read_once].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(wasm),
    Config.

end_per_suite(_Config) -> ok.

two_imports_of_one_interface_are_served_apart(_Config) ->
    Imports = #{{~"primary", ~"get"} => answers(1),
                {~"secondary", ~"get"} => answers(2)},
    ?assertEqual({ok, 12}, sum("attrs", Imports)).

one_host_of_the_interface_serves_both(_Config) ->
    %% `secondary' implements it at 1.0.0; the host key has no version.
    Imports = #{{~"test:kv/store", ~"get"} => answers(3)},
    ?assertEqual({ok, 33}, sum("attrs", Imports)).

the_name_is_found_before_the_interface(_Config) ->
    Imports = #{{~"primary", ~"get"} => answers(1),
                {~"test:kv/store", ~"get"} => answers(3)},
    ?assertEqual({ok, 13}, sum("attrs", Imports)).

the_linker_finds_them_the_same_way(_Config) ->
    Imports = #{{~"primary", ~"get"} => answers(4),
                {~"test:kv/store", ~"get"} => answers(5)},
    {ok, Inst} = wasm_component:instantiate(fixture("attrslinked"), Imports),
    ?assertEqual({ok, 45}, wasm_component:call(Inst, ~"sum", {[], u32}, [])),
    ?assertEqual({ok, 104}, wasm_component:call(Inst, ~"twin", {[], u32}, [])).

an_external_id_is_read_and_reported(_Config) ->
    Now = wasm_component:import_fun({[], u64}, fun([]) -> 1234 end),
    {ok, Inst} = wasm_component:instantiate(fixture("attrsid"),
                                            #{{~"clock", ~"now"} => Now}),
    ?assertEqual({ok, 1234}, wasm_component:call(Inst, ~"now", {[], u64}, [])),
    {ok, #{imports := [Clock]}} = wasm_component:describe(fixture("attrsid")),
    ?assertMatch(#{name := ~"clock",
                   attributes := #{external_id := ~"vendor-clock-1"}},
                 Clock).

describe_reports_the_attributes(_Config) ->
    {ok, #{imports := Imports}} = wasm_component:describe(fixture("attrs")),
    ?assertEqual([{~"primary", #{implements => ~"test:kv/store"}},
                  {~"secondary", #{implements => ~"test:kv/store@1.0.0"}}],
                 [{N, A} || #{name := N, attributes := A} <- Imports]).

implements_on_a_function_is_refused(_Config) ->
    refused("attrs_badfunc").

implements_on_an_interface_name_is_refused(_Config) ->
    refused("attrs_badiface").

every_attribute_is_read_once(_Config) ->
    Iface = name(~"a:b/c"),
    %% `0x02', the name `a', two attributes: implements, version-suffix.
    Two = <<2, (name(~"a"))/binary, 2, 0, Iface/binary,
            1, (name(~"1.0.0"))/binary, "rest">>,
    ?assertEqual({~"a", #{implements => ~"a:b/c", version_suffix => ~"1.0.0"},
                  ~"rest"},
                 wasm_component_types:extern_name(Two)),
    Twice = <<2, (name(~"a"))/binary, 2, 0, Iface/binary, 0, Iface/binary>>,
    ?assertError({duplicate_attribute, implements},
                 wasm_component_types:extern_name(Twice)),
    %% The two forms of a bare name.
    ?assertEqual({~"a", #{}, <<>>},
                 wasm_component_types:extern_name(<<0, (name(~"a"))/binary>>)),
    ?assertEqual({~"a", #{}, <<>>},
                 wasm_component_types:extern_name(<<1, (name(~"a"))/binary>>)).

%%% ---------------------------------------------------------------- helpers ---

answers(N) ->
    wasm_component:import_fun({[], u32}, fun([]) -> N end).

sum(Fixture, Imports) ->
    {ok, Inst} = wasm_component:instantiate(fixture(Fixture), Imports),
    wasm_component:call(Inst, ~"sum", {[], u32}, []).

refused(Fixture) ->
    ?assertMatch({error, #{class := malformed}},
                 wasm_component:describe(fixture(Fixture))),
    ?assertMatch({error, #{class := link, kind := invalid_attribute}},
                 wasm_component:instantiate(fixture(Fixture), #{})).

name(Bin) -> <<(byte_size(Bin)), Bin/binary>>.

fixture(Name) ->
    Dir = filename:join([code:lib_dir(wasm), "..", "..", "..", "..",
                         "test", "fixtures", "component"]),
    {ok, Bin} = file:read_file(filename:join(Dir, Name ++ ".component.wasm")),
    Bin.
