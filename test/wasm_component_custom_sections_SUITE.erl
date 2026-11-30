-module(wasm_component_custom_sections_SUITE).
-moduledoc """
`wasm_component:custom_sections/1`: a component's top-level custom sections,
in order, as the bytes hold them.

The committed fixtures carry what `wasm-tools component new` writes,
`component-name` and `producers`. None carries `package-docs`, the WIT doc
comments, which the toolchain writes into an encoded WIT package, so the
cases add one to an existing component: a custom section may stand anywhere
among the sections, and the component runs as before.
""".

-compile([export_all, nowarn_export_all]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

all() ->
    [the_toolchain_sections_are_listed_in_order,
     an_added_package_docs_section_is_listed,
     a_custom_section_changes_nothing_else,
     a_prepared_component_lists_the_same,
     only_the_top_level_is_listed,
     malformed_bytes_are_an_error].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(wasm),
    Config.

end_per_suite(_Config) -> ok.

%%% --------------------------------------------------------------- cases ---

the_toolchain_sections_are_listed_in_order(_Config) ->
    [begin
         {ok, Sections} = wasm_component:custom_sections(fixture(F)),
         ?assertEqual({F, [~"component-name", ~"producers"]},
                      {F, [N || {N, _} <- Sections]}),
         Producers = proplists:get_value(~"producers", Sections),
         ?assertNotEqual(nomatch, binary:match(Producers, ~"processed-by"))
     end || F <- ["vectors", "counter", "hostcall", "httpsget"]].

an_added_package_docs_section_is_listed(_Config) ->
    Docs = <<1, "{\"interfaces\":{\"clock\":{\"docs\":\"The time.\"}}}">>,
    Section = custom(~"package-docs", Docs),
    <<Preamble:8/binary, Sections/binary>> = Bin = fixture("hostcall"),
    {ok, Last} = wasm_component:custom_sections(<<Bin/binary, Section/binary>>),
    ?assertMatch([{~"component-name", _}, {~"producers", _},
                  {~"package-docs", Docs}], Last),
    {ok, First} = wasm_component:custom_sections(
                    <<Preamble/binary, Section/binary, Sections/binary>>),
    ?assertMatch([{~"package-docs", Docs}, {~"component-name", _},
                  {~"producers", _}], First),
    %% An empty name and an empty payload are a section too.
    {ok, Empty} = wasm_component:custom_sections(
                    <<Bin/binary, (custom(<<>>, <<>>))/binary>>),
    ?assertEqual({<<>>, <<>>}, lists:last(Empty)).

a_custom_section_changes_nothing_else(_Config) ->
    Bin = fixture("vectors"),
    <<Preamble:8/binary, Sections/binary>> = Bin,
    With = <<Preamble/binary, (custom(~"package-docs", <<1, "{}">>))/binary,
             Sections/binary>>,
    ?assertEqual(wasm_component:describe(Bin), wasm_component:describe(With)),
    {ok, I} = wasm_component:instantiate(With),
    try
        ?assertEqual({ok, 200},
                     wasm_component:call(I, ~"echo-u8", {[u8], u8}, [200]))
    after
        wasm_component:destroy(I)
    end.

a_prepared_component_lists_the_same(_Config) ->
    Bin = fixture("counter"),
    {ok, P} = wasm_component:prepare(Bin),
    ?assertEqual(wasm_component:custom_sections(Bin),
                 wasm_component:custom_sections(P)).

%% The nested components of a composed one carry their own `producers',
%% inside their bytes; the composition's top level has none.
only_the_top_level_is_listed(_Config) ->
    Bin = fixture("composed_greet"),
    ?assertNotEqual(nomatch, binary:match(Bin, ~"producers")),
    ?assertEqual({ok, []}, wasm_component:custom_sections(Bin)).

malformed_bytes_are_an_error(_Config) ->
    {ok, Core} = wasm:encode({wat, ~"(module)"}),
    ?assertMatch({error, #{class := malformed, kind := not_a_component}},
                 wasm_component:custom_sections(Core)),
    ?assertMatch({error, #{class := malformed, kind := not_wasm}},
                 wasm_component:custom_sections(~"hello")),
    Bin = fixture("vectors"),
    ?assertMatch({error, #{class := malformed, kind := truncated_section}},
                 wasm_component:custom_sections(
                   binary:part(Bin, 0, byte_size(Bin) - 3))),
    Preamble = binary:part(Bin, 0, 8),
    %% A name that is not UTF-8, and a name longer than its section.
    ?assertMatch({error, #{class := malformed,
                           kind := malformed_custom_section}},
                 wasm_component:custom_sections(
                   <<Preamble/binary, 0, 3, 2, 16#FF, 16#FE>>)),
    ?assertMatch({error, #{class := malformed,
                           kind := malformed_custom_section}},
                 wasm_component:custom_sections(
                   <<Preamble/binary, 0, 3, 9, $a, $b>>)),
    ?assertMatch({error, #{class := malformed}},
                 wasm_component:custom_sections(not_a_binary)).

%%% -------------------------------------------------------------- helpers ---

%% A custom section: id 0, its size, then the name and the payload.
custom(Name, Payload) ->
    Content = <<(leb(byte_size(Name)))/binary, Name/binary, Payload/binary>>,
    <<0, (leb(byte_size(Content)))/binary, Content/binary>>.

leb(N) when N < 128 -> <<N>>;
leb(N) -> <<1:1, (N band 127):7, (leb(N bsr 7))/binary>>.

fixture(Name) ->
    {ok, Bin} = file:read_file(
                  filename:join([code:lib_dir(wasm), "..", "..", "..", "..",
                                 "test", "fixtures", "component",
                                 Name ++ ".component.wasm"])),
    Bin.
