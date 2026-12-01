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
     a_part_is_refused_for_another_module,
     a_component_image_reads_back_as_it_was_written,
     what_a_file_cannot_say_refuses_the_save,
     a_name_outside_its_table_is_refused_and_mints_nothing,
     a_file_with_a_section_wrong_is_refused,
     a_value_or_handle_a_capture_could_not_give_is_refused,
     a_file_from_another_abi_is_refused,
     a_tree_past_the_depth_or_node_budget_is_refused,
     the_imports_choose_the_path_and_the_image_keeps_it,
     a_composition_has_a_path_for_each_component,
     a_restore_on_another_path_is_refused_by_name,
     a_restore_missing_a_grant_names_the_import,
     a_core_that_is_not_its_parts_module_is_refused].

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

%%% --------------------------------------------------------- the file ---

a_component_image_reads_back_as_it_was_written(_Config) ->
    with_contents(fun(C) ->
        {ok, Bin} = wasm_component_image_file:encode(C),
        {ok, Lim} = wasm_snapshot_file:limits(),
        ?assertEqual({ok, kept(C)}, wasm_component_image_file:decode(Bin, Lim))
    end).

what_a_file_cannot_say_refuses_the_save(_Config) ->
    with_contents(fun(#{opts := O, host := Host, key := _} = C) ->
        Leaf = leaf(C),
        {component, Path, {Next, Es}, [P | Ps]} = Leaf,
        Bad = [C#{opts := O#{my_option => 1}},
               C#{opts := O#{fuel => -1}},
               C#{host := [{3, fs_dir, {embedder, x}} | Host]},
               C#{host := [{3, input_stream, {stdio, stdout}} | Host]},
               C#{key := {~"k", exit}},
               C#{counters := #{host_next => 1 bsl 32, async_next => 0}},
               with_leaf(C, {component, Path, {Next, [{1, {weird}, 0} | Es]},
                             [P | Ps]}),
               with_leaf(C, {component, Path, {Next, [{1, 0, 1 bsl 64} | Es]},
                             [P | Ps]}),
               with_leaf(C, {component, other, {Next, Es}, [P | Ps]}),
               with_leaf(C, {component, Path, {Next, Es},
                             [P#{globals := [exit]} | Ps]})],
        [?assertMatch({error, #{kind := snapshot_not_representable}},
                      wasm_component_image_file:encode(B))
         || B <- Bad]
    end).

%% `exit' exists on every node but no table here lists it; `qqqz' exists on
%% none. Each in place of the key's `null', four bytes for four, in a file
%% framed again so its digest is right.
a_name_outside_its_table_is_refused_and_mints_nothing(_Config) ->
    with_contents(fun(C) ->
        {ok, Bin} = wasm_component_image_file:encode(C#{key := {~"k", null}}),
        Atoms = erlang:system_info(atom_count),
        [begin
             Planted = resection(Bin, fun(Ss) ->
                                         [{T, binary:replace(B, ~"null", Name)}
                                          || {T, B} <- Ss, T =:= 4]
                                         ++ [S || {T, _} = S <- Ss, T =/= 4]
                                     end),
             ?assertMatch({error, #{kind := snapshot_unknown_atom}},
                          decode(Planted))
         end || Name <- [~"exit", ~"qqqz"]],
        ?assertEqual(Atoms, erlang:system_info(atom_count))
    end).

a_file_with_a_section_wrong_is_refused(_Config) ->
    with_contents(fun(C) ->
        {ok, Bin} = wasm_component_image_file:encode(C),
        Edits = [fun(Ss) -> Ss ++ [hd(Ss)] end,
                 fun(Ss) -> Ss ++ [{99, <<>>}] end,
                 fun(Ss) -> tl(Ss) end,
                 fun(Ss) -> [{T, <<B/binary, 0>>} || {T, B} <- Ss] end],
        [?assertMatch({error, #{kind := snapshot_corrupt}},
                      decode(resection(Bin, E)))
         || E <- Edits]
    end).

a_value_or_handle_a_capture_could_not_give_is_refused(_Config) ->
    with_contents(fun(#{counters := #{host_next := HN}} = C) ->
        {ok, Fuel0} =
            wasm_component_image_file:encode(C#{opts := #{fuel => 1}}),
        %% The option's value, a zigzag u64 after its code and tag, set to 0.
        Fuel = resection(Fuel0, fun(Ss) ->
                                    [{5, <<1:32, 1, 0, 0:64>>}
                                     | [S || {T, _} = S <- Ss, T =/= 5]]
                                end),
        {component, Path, {Next, Es}, Ps} = leaf(C),
        Past = fun(H) -> with_leaf(C, {component, Path,
                                       {Next, [{H, 0, 1} | Es]}, Ps})
               end,
        {ok, Guest} = wasm_component_image_file:encode(Past(1)),
        GuestPast = resection(Guest, fun(Ss) -> bump_next(Ss, Next) end),
        Stderr = {HN - 1, output_stream, {stdio, stderr}},
        {ok, HostOk} = wasm_component_image_file:encode(C#{host := [Stderr]}),
        HostPast = resection(HostOk, fun(Ss) ->
                                         [{6, <<(HN - 1):32, 0:32>>}
                                          | [S || {T, _} = S <- Ss, T =/= 6]]
                                     end),
        [?assertMatch({error, #{kind := snapshot_invalid_value}}, decode(B))
         || B <- [Fuel, GuestPast, HostPast]]
    end).

a_file_from_another_abi_is_refused(_Config) ->
    with_contents(fun(C) ->
        {ok, Bin} = wasm_component_image_file:encode(C),
        Core = resection(Bin, fun(Ss) ->
                                  [{1, <<999:32>>}
                                   | [S || {T, _} = S <- Ss, T =/= 1]]
                              end),
        {ok, Lim} = wasm_snapshot_file:limits(),
        {ok, Body} = wasm_snapshot_file:unframe(
                       Bin, ~"WASMCIM\0", wasm_component_image_file:abi(), Lim),
        Other = wasm_snapshot_file:frame(
                  ~"WASMCIM\0", wasm_component_image_file:abi() + 1, Body),
        [?assertMatch({error, #{kind := snapshot_abi_mismatch}}, decode(B))
         || B <- [Core, Other]],
        %% A core image file is not a component image file.
        ?assertMatch({error, #{kind := snapshot_not_an_image}},
                     decode(wasm_snapshot_file:frame(
                              ~"WASMIMG\0", wasm_snapshot_file:image_abi(),
                              Body)))
    end).

a_tree_past_the_depth_or_node_budget_is_refused(_Config) ->
    with_contents(fun(C) ->
        Deep = lists:foldl(fun(_, T) -> {composed, #{0 => T}} end,
                           maps:get(tree, C), lists:seq(1, 70)),
        {ok, DeepBin} = wasm_component_image_file:encode(C#{tree := Deep}),
        ?assertMatch({error, #{kind := snapshot_too_deep}}, decode(DeepBin)),
        {ok, Bin} = wasm_component_image_file:encode(C),
        {ok, Lim} = wasm_snapshot_file:limits(),
        ?assertMatch({error, #{kind := snapshot_too_many_nodes}},
                     wasm_component_image_file:decode(Bin, Lim#{nodes := 20}))
    end).

%%% ------------------------------------------------------------ paths ---
%%
%% `choosepath''s entry imports `base': the host may give it, and then the
%% entry core alone is built, or a sibling core exports it, and every core is.

the_imports_choose_the_path_and_the_image_keeps_it(_Config) ->
    Bin = fixture("choosepath"),
    ?assertEqual({ok, single}, wasm_component:instantiation_paths(Bin, base())),
    ?assertEqual({ok, linked}, wasm_component:instantiation_paths(Bin, logs())),
    [begin
         Image = choose(Imports, false),
         ?assertEqual({ok, image_paths(Image)},
                      wasm_component:instantiation_paths(Bin, Imports)),
         ok = wasm_component:release(Image)
     end || Imports <- [base(), logs()]].

%% Each nested component judged with the imports its siblings give it, and
%% the paths a capture records: `composed' has one nested component,
%% `composedfunc' two, built on different paths.
a_composition_has_a_path_for_each_component(_Config) ->
    ?assertEqual({ok, #{0 => single, 1 => linked}},
                 wasm_component:instantiation_paths(fixture("composedfunc"),
                                                    #{})),
    [begin
         Bin = fixture(Name),
         {ok, Paths} = wasm_component:instantiation_paths(Bin, #{}),
         ?assert(is_map(Paths) andalso map_size(Paths) >= 1),
         {ok, I} = wasm_component:instantiate(Bin, #{}, ?SNAP),
         {ok, Image} = wasm_component:snapshot(I, #{}),
         ok = wasm_component:destroy(I),
         ?assertEqual(Paths, image_paths(Image)),
         ok = wasm_component:release(Image)
     end || Name <- ["composed", "composedfunc"]].

%% An image of the single path restored with imports that build every core,
%% and the other way round: refused by name, before any core is laid. The
%% same image restored on its own path answers what it kept.
a_restore_on_another_path_is_refused_by_name(_Config) ->
    Single = choose(base(), false),
    Linked = choose(logs(), true),
    ?assertEqual({ok, 47}, restored(Single, base(), ~"value")),
    ?assertEqual({ok, 140}, restored(Linked, logs(), ~"via-table")),
    ?assertMatch({error, #{kind := snapshot_wrong_shape}},
                 wasm_component:restore(Single, logs(), #{})),
    ?assertMatch({error, #{kind := snapshot_wrong_shape}},
                 wasm_component:restore(Linked, base(), #{})),
    [ok = wasm_component:release(I) || I <- [Single, Linked]].

%% Without the grant `configget' cannot be instantiated, and is refused naming
%% the import it lacks. A restore without it used to fail inside, as
%% `internal'; it fails as instantiating does.
a_restore_missing_a_grant_names_the_import(_Config) ->
    Bin = fixture("configget"),
    {ok, I} = wasm_component:instantiate(
                Bin, wasi_preview2:command(#{config => #{~"hello" => ~"a"}}),
                ?SNAP),
    {ok, Image} = wasm_component:snapshot(
                    I, #{snapshot_hooks => wasi_preview2:snapshot_hooks()}),
    ok = wasm_component:destroy(I),
    Without = wasi_preview2:command(#{}),
    {error, Refused} = wasm_component:instantiate(Bin, Without),
    ?assertMatch({unresolved_import, {~"wasi:config/store@0.2.0-rc.1", _}},
                 Refused),
    ?assertEqual({error, Refused}, wasm_component:restore(Image, Without, #{})),
    ok = wasm_component:release(Image).

%% A part laid on a core of another module, or an image with another number
%% of parts than the path builds, is refused by name and leaves nothing.
a_core_that_is_not_its_parts_module_is_refused(_Config) ->
    Image = choose(logs(), true),
    #{tree := {component, R, [A, B], G}} = Image,
    Tables = live_instance_tables(),
    [?assertMatch({error, #{kind := Kind}},
                  wasm_component:restore(Image#{tree := Tree}, logs(), #{}))
     || {Kind, Tree} <- [{snapshot_wrong_module, {component, R, [B, A], G}},
                         {snapshot_wrong_shape, {component, R, [A], G}},
                         {snapshot_wrong_shape, {component, R, [A, B, B], G}}]],
    ?assertEqual(Tables, live_instance_tables()),
    ok = wasm_component:release(Image).

%%% ------------------------------------------------------------ helpers ---

logs() ->
    #{{~"test:choose/log", ~"log"} =>
          wasm_component:import_fun({[u32], none}, fun([_]) -> ok end)}.

base() ->
    (logs())#{{~"test:choose/dep", ~"base"} => fun(_Ctx, []) -> {ok, [7]} end}.

%% `choosepath' initialised with `Imports', with `base' in its table when
%% `Keep', and captured.
choose(Imports, Keep) ->
    {ok, I} = wasm_component:instantiate(fixture("choosepath"), Imports, ?SNAP),
    {ok, _} = wasm_component:call(I, ~"init", {[], none}, []),
    Keep andalso
        begin
            {ok, _} = wasm_component:call(I, ~"keep", {[], none}, []),
            true
        end,
    {ok, Image} = wasm_component:snapshot(
                    I, #{snapshot_hooks => #{~"test:choose/log" => stateless,
                                             ~"test:choose/dep" => stateless}}),
    ok = wasm_component:destroy(I),
    Image.

restored(Image, Imports, Export) ->
    {ok, R} = wasm_component:restore(Image, Imports, #{}),
    try wasm_component:call(R, Export, {[], u32}, [])
    after wasm_component:destroy(R)
    end.

%% The paths an image's recipes record.
image_paths(#{tree := Tree}) -> tree_paths(Tree).

tree_paths({composed, _R, Trees}) ->
    maps:map(fun(_N, T) -> tree_paths(T) end, Trees);
tree_paths({component, #{path := Path}, _Parts, _Guest}) -> Path.

live_instance_tables() ->
    length([T || T <- ets:all(), ets:info(T, name) =:= wasm_instance_store]).


%% What a file keeps of `forwardref' captured after its set-up: its parts, a
%% guest table with each kind of resource type, two host entries, its options
%% and its counters, under a composition of two children.
with_contents(F) ->
    with_parts(fun(Parts, _Mods) ->
        Leaf = {component, linked,
                {9, [{2, 0, -5}, {4, imported, 1 bsl 40}, {7, undefined, 0}]},
                [wasm_snapshot:to_parts(P) || P <- Parts]},
        F(#{component => crypto:hash(sha256, fixture("forwardref")),
            version => ~"v1", key => {~"k", [1, 2.5, null]},
            opts => #{fuel => infinity, timeout => 5000, compile => false,
                      snapshotable => true, loader => load,
                      snapshot_hooks => #{~"wasi:io/streams" => stateless},
                      compatibility_key => {~"k", [1, 2.5, null]}},
            counters => #{host_next => 5, async_next => 3},
            host => [{1, output_stream, {stdio, stdout}},
                     {3, fs_dir, {preopen, ~"/data"}}],
            tree => {composed, #{1 => Leaf, 3 => Leaf}}})
    end).

%% The contents a file gives back: the options it keeps, and no others.
kept(#{opts := O} = C) ->
    C#{opts := maps:without([snapshotable, loader, snapshot_hooks,
                             compatibility_key], O)}.

leaf(#{tree := {composed, #{1 := Leaf}}}) -> Leaf.

with_leaf(#{tree := {composed, Children}} = C, Leaf) ->
    C#{tree := {composed, Children#{1 := Leaf}}}.

decode(Bin) ->
    {ok, Lim} = wasm_snapshot_file:limits(),
    wasm_component_image_file:decode(Bin, Lim).

%% `Bin' with its body's sections edited by `Edit' and framed again.
resection(Bin, Edit) ->
    {ok, Lim} = wasm_snapshot_file:limits(),
    Abi = wasm_component_image_file:abi(),
    {ok, Body} = wasm_snapshot_file:unframe(Bin, ~"WASMCIM\0", Abi, Lim),
    New = iolist_to_binary([[<<T, (byte_size(B)):32>>, B]
                            || {T, B} <- Edit(split(Body))]),
    wasm_snapshot_file:frame(~"WASMCIM\0", Abi, New).

split(<<>>) -> [];
split(<<T, L:32, B:L/binary, Rest/binary>>) -> [{T, B} | split(Rest)].

%% The tree's first component node, its next handle lowered to 1 so that every
%% handle in it is past it.
bump_next(Ss, Next) ->
    [case T of
         8 -> {8, lower_next(B, Next)};
         _ -> S
     end || {T, B} = S <- Ss].

lower_next(B, Next) ->
    [Pre, Post] = binary:split(B, <<1, 1, Next:32>>),
    <<Pre/binary, 1, 1, 1:32, Post/binary>>.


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
