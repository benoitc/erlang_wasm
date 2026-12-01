-module(wasm_component_image_file_SUITE).
-moduledoc """
Component images kept outside the node that captured them: each core's part
read back from what a file held, and the checks that stand between a file
and an instance.

A part is one core of a component. Unlike an image of an instance on its own,
it may import a memory, a table or a global from a sibling core, and its
tables and globals may name a sibling's function as `{sibling, C, F}`, `C`
the sibling's place in the order the component builds its cores.
""".

-compile([export_all, nowarn_export_all]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").
-include_lib("wasm/include/wasm.hrl").

-define(SNAP, #{snapshotable => true}).

suite() -> [{timetrap, {seconds, 60}}].

all() ->
    [every_part_reads_back_as_it_was_captured,
     a_part_may_import_state_where_an_image_may_not,
     a_sibling_mark_names_another_core_and_one_of_its_functions,
     a_part_has_its_modules_counts_of_globals_and_tables,
     a_part_drops_only_segments_its_module_has,
     a_part_is_refused_for_another_module].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(wasm),
    Config.

end_per_suite(_Config) ->
    ok.

%%% -------------------------------------------------------------- parts ---

%% Every core of `forwardref', read back from its plain form, is the part it
%% was: the first core holds a sibling's function in a table and a global, and
%% the second imports a global from the first.
every_part_reads_back_as_it_was_captured(_Config) ->
    with_parts(fun(Parts, Mods) ->
        [begin
             P = wasm_snapshot:to_parts(Part),
             {ok, Read} = wasm_snapshot:part_from_parts(
                            P, wasm_snapshot:module_of(Part),
                            element(K + 1, Mods), Mods, K),
             ?assertEqual(P, wasm_snapshot:to_parts(Read))
         end || {K, Part} <- lists:enumerate(0, Parts)]
    end).

%% The second core imports its counter from the first. An image of an
%% instance on its own refuses that; a part does not.
a_part_may_import_state_where_an_image_may_not(_Config) ->
    with_parts(fun([_, Second], Mods) ->
        P = wasm_snapshot:to_parts(Second),
        H = wasm_snapshot:module_of(Second),
        ?assertMatch({error, #{kind := imported_state_not_snapshottable}},
                     wasm_snapshot:from_parts(P, H, element(2, Mods))),
        ?assertMatch({ok, _}, wasm_snapshot:part_from_parts(
                                P, H, element(2, Mods), Mods, 1))
    end).

a_sibling_mark_names_another_core_and_one_of_its_functions(_Config) ->
    with_parts(fun([First | _], Mods) ->
        #{globals := Gs} = P = wasm_snapshot:to_parts(First),
        [{I, {sibling, 1, F}} | _] =
            [{I, G} || {I, {sibling, _, _} = G} <- lists:enumerate(1, Gs)],
        Mark = fun(V) -> P#{globals := setnth(I, Gs, V)} end,
        H = wasm_snapshot:module_of(First),
        Read = fun(Part) -> wasm_snapshot:part_from_parts(
                              Part, H, element(1, Mods), Mods, 0)
               end,
        ?assertMatch({ok, _}, Read(P)),
        Second = func_count(element(2, Mods)),
        [?assertMatch({error, #{kind := snapshot_invalid_value}},
                      Read(Mark(Bad)))
         || Bad <- [{sibling, 0, F}, {sibling, 2, F}, {sibling, -1, F},
                    {sibling, 1, Second}, {sibling, 1, -1},
                    {sibling, one, F}]],
        ?assert(F < Second)
    end).

a_part_has_its_modules_counts_of_globals_and_tables(_Config) ->
    with_parts(fun([First | _], Mods) ->
        #{globals := Gs, tables := [T | Ts]} = P =
            wasm_snapshot:to_parts(First),
        H = wasm_snapshot:module_of(First),
        Read = fun(Part) -> wasm_snapshot:part_from_parts(
                              Part, H, element(1, Mods), Mods, 0)
               end,
        Smaller = lists:droplast(T),
        [?assertMatch({error, #{kind := snapshot_wrong_shape}}, Read(Bad))
         || Bad <- [P#{globals := Gs ++ [0]}, P#{globals := tl(Gs)},
                    P#{tables := Ts}, P#{tables := [T, T | Ts]},
                    P#{tables := [Smaller | Ts]}]]
    end).

a_part_drops_only_segments_its_module_has(_Config) ->
    with_parts(fun([First | _], Mods) ->
        P = wasm_snapshot:to_parts(First),
        H = wasm_snapshot:module_of(First),
        Read = fun(Part) -> wasm_snapshot:part_from_parts(
                              Part, H, element(1, Mods), Mods, 0)
               end,
        [?assertMatch({error, #{kind := snapshot_corrupt}},
                      Read(P#{dropped := Bad}))
         || Bad <- [{#{99 => true}, #{}}, {#{}, #{99 => true}},
                    {#{0 => false}, #{}}, {#{x => true}, #{}}, {[], #{}}]]
    end).

a_part_is_refused_for_another_module(_Config) ->
    with_parts(fun([First, Second], Mods) ->
        ?assertMatch({error, #{kind := snapshot_wrong_module}},
                     wasm_snapshot:part_from_parts(
                       wasm_snapshot:to_parts(First),
                       wasm_snapshot:module_of(Second), element(2, Mods),
                       Mods, 1))
    end).

%%% ------------------------------------------------------------ helpers ---

%% `forwardref' after its set-up, captured: its parts in build order, and the
%% module of each, as a tuple in the same order.
with_parts(F) ->
    {ok, I} = wasm_component:instantiate(fixture("forwardref"), #{}, ?SNAP),
    {ok, _} = wasm_component:call(I, ~"setup", {[], none}, []),
    {ok, Image} = wasm_component:snapshot(I, #{}),
    ok = wasm_component:destroy(I),
    try
        #{tree := {component, _Recipe, Parts, _Guest}} = Image,
        Mods = [begin
                    {ok, M} = wasm_module_cache:get(
                                wasm_snapshot:module_of(Part)),
                    M
                end || Part <- Parts],
        F(Parts, list_to_tuple(Mods))
    after
        wasm_component:release(Image)
    end.

func_count(#module{imports = Imports, funcs = Funcs}) ->
    length([1 || #import{desc = {func, _}} <- Imports]) + length(Funcs).

setnth(I, L, V) ->
    lists:sublist(L, I - 1) ++ [V] ++ lists:nthtail(I, L).

fixture(Name) ->
    {ok, Bin} = file:read_file(
                  filename:join([code:lib_dir(wasm), "..", "..", "..", "..",
                                 "test", "fixtures", "component",
                                 Name ++ ".component.wasm"])),
    Bin.
