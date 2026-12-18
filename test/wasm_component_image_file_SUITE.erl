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
     a_core_that_is_not_its_parts_module_is_refused,
     every_image_reads_back_and_restores_as_captured,
     a_second_vm_restores_what_the_first_saved,
     two_resource_types_keep_their_types,
     a_load_gives_back_every_claim_it_takes,
     an_image_for_another_component_or_shape_is_refused,
     what_a_file_cannot_say_is_never_stored,
     a_damaged_file_restores_or_is_refused_by_name,
     a_worker_restarts_from_the_component_image_it_filed,
     a_stale_image_is_replaced_before_any_request,
     one_child_of_a_composition_changes_path,
     a_refused_restore_keeps_the_image,
     what_initialisation_read_is_in_the_key].

%% Every load of an image loads each of its cores again, and the cases here
%% load hundreds: past the cache's default of 50 a second, which has its own
%% test (`wasm_wasi2_serve_SUITE'). The cache reads it when it starts, and
%% loading the application would reset it, so it is loaded first, as
%% `wasm_component_worker_SUITE' does.
init_per_suite(Config) ->
    _ = application:load(wasm),
    Old = application:get_env(wasm, max_module_loads_per_second),
    _ = application:stop(wasm),
    ok = application:set_env(wasm, max_module_loads_per_second, 1000000),
    {ok, _} = application:ensure_all_started(wasm),
    [{load_rate, Old} | Config].

end_per_suite(Config) ->
    ok = application:stop(wasm),
    case ?config(load_rate, Config) of
        {ok, V} -> application:set_env(wasm, max_module_loads_per_second, V);
        undefined -> application:unset_env(wasm, max_module_loads_per_second)
    end,
    {ok, _} = application:ensure_all_started(wasm),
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

%%% --------------------------------------------------- images in files ---
%%
%% Each image read back four ways: from a file, from the bytes, against a
%% prepared component, and from a storage. Restored, it answers what the image
%% it was written from answers.

every_image_reads_back_and_restores_as_captured(Config) ->
    {Dir1, Dir2} = dirs(Config),
    ok = file:write_file(filename:join(Dir2, "here"), ~"2"),
    [begin
         {Image, Imports, Opts, Check} = Case(),
         Bin = fixture(Name),
         [begin
              {ok, Read} = through(Way, Image, Bin, Config),
              {ok, R} = wasm_component:restore(Read, Imports, Opts),
              try Check(R, Read) after destroy(R) end,
              ok = wasm_component:release(Read)
          end || Way <- [file, bytes, prepared, storage]],
         ok = wasm_component:release(Image)
     end || {Name, Case} <- cases(Dir1, Dir2)].

%% What each fixture is captured after, what it is restored with, and what
%% the restored instance answers.
cases(Dir1, Dir2) ->
    Answers = fun(Pairs) ->
                      fun(R, _Image) ->
                              [?assertEqual({ok, V}, u32(R, E))
                               || {E, V} <- Pairs]
                      end
              end,
    Plain = fun(Name, Calls, Pairs) ->
                    {Name, fun() -> {snap(Name, #{}, Calls), #{}, #{},
                                     Answers(Pairs)}
                           end}
            end,
    Pre = fun(Dir) -> #{preopens => [{~"/data", Dir, true}]} end,
    [Plain("statecore", [~"bump", ~"bump"], [{~"bump", 3}]),
     Plain("twocore", [], [{~"run", 42}]),
     Plain("forwardref", [~"setup"],
           [{~"via-table", 7}, {~"via-global", 7}, {~"count", 2}]),
     Plain("resinit", [~"init"], [{~"held-rep", 20}]),
     Plain("composed", [], [{~"run", 42}]),
     {"composedfunc",
      fun() ->
              {snap("composedfunc", #{}, []), #{}, #{},
               fun(R, _) ->
                       ?assertEqual({ok, 42}, wasm_component:call(
                                                R, ~"run", {[u32], u32}, [21]))
               end}
      end},
     {"choosepath",
      fun() ->
              {choose(logs(), true), logs(), #{},
               Answers([{~"via-table", 140}])}
      end},
     {"realupper",
      fun() ->
              O1 = wasi(o1, e1, ~"init"),
              I = snap("realupper", wasi_preview2:command(O1), [],
                       wasi_hooks()),
              O2 = wasi(o2, e2, ~"hello"),
              {I, wasi_preview2:command(O2),
               #{host_remake => wasi_preview2:host_remake(O2)},
               fun(R, _) ->
                       ?assertEqual({ok, {ok, undefined}},
                                    wasm_component:call(
                                      R, ~"wasi:cli/run@0.2.0#run",
                                      {[], {result, none, none}}, [])),
                       ?assertEqual(~"HELLO", receive {o2, Out} -> Out
                                              after 5000 -> none
                                              end)
               end}
      end},
     {"stdioinit",
      fun() ->
              I = preopen_image(Dir1),
              {I, wasi_preview2:command(Pre(Dir2)),
               #{host_remake => wasi_preview2:host_remake(Pre(Dir2))},
               fun(_R, #{counters := #{host := Host}}) ->
                       [H] = [H || {H, fs_dir, {preopen, ~"/data"}} <- Host],
                       {ok, {fs_dir, {Root, true, _}}} =
                           wasm_component:host_get(H),
                       ?assertMatch({ok, _}, wasi_fs:stat(Root, ~"here"))
               end}
      end}].

%% An image of `forwardref' saved by one emulator is restored by another,
%% which never had it in memory.
a_second_vm_restores_what_the_first_saved(Config) ->
    Path = filename:join(?config(priv_dir, Config), "forwardref.cimg"),
    Home = filename:join(?config(priv_dir, Config), "vm-home"),
    ok = fresh_vm:call(Home, ?MODULE, save_in_this_vm, [Path]),
    ?assertEqual({ok, 7}, fresh_vm:call(Home, ?MODULE, restore_in_this_vm,
                                        [Path])).

save_in_this_vm(Path) ->
    {ok, _} = application:ensure_all_started(wasm),
    Image = snap("forwardref", #{}, [~"setup"]),
    ok = wasm_component:save_snapshot(Image, Path).

restore_in_this_vm(Path) ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, Image} = wasm_component:load_snapshot(Path, fixture("forwardref")),
    {ok, R} = wasm_component:restore(Image, #{}, #{}),
    u32(R, ~"via-table").

%% Read back through a file, a handle of each type still has its type: a
%% representation is read only as the type the handle was made with.
two_resource_types_keep_their_types(Config) ->
    Image = snap("tworesinit", #{}, [~"init"]),
    {ok, Read} = through(file, Image, fixture("tworesinit"), Config),
    {ok, R} = wasm_component:restore(Read, #{}, #{}),
    {ok, A} = u32(R, ~"held-a"),
    {ok, B} = u32(R, ~"held-b"),
    Rep = fun(F, H) -> wasm_component:call(R, F, {[u32], u32}, [H]) end,
    ?assertEqual({ok, 10}, Rep(~"rep-a", A)),
    ?assertEqual({ok, 20}, Rep(~"rep-b", B)),
    ?assertMatch({error, _}, Rep(~"rep-a", B)),
    ?assertMatch({error, _}, Rep(~"rep-b", A)),
    ok = wasm_component:destroy(R),
    [ok = wasm_component:release(I) || I <- [Read, Image]].

%% The claims this process holds, the same before a load and after the image
%% is released: for a load that worked, for one refused at a later part, and
%% for `samecore', whose one core is loaded twice.
a_load_gives_back_every_claim_it_takes(_Config) ->
    [begin
         Image = snap(Name, #{}, []),
         {ok, Bin} = wasm_component:encode_snapshot(Image),
         Before = claims(),
         {ok, Read} = wasm_component:decode_snapshot(Bin, fixture(Name)),
         ok = wasm_component:release(Read),
         ?assertEqual(Before, claims()),
         Late = with_contents_of(Bin, fun(C) -> late_part_refused(C) end),
         ?assertMatch({error, #{kind := snapshot_corrupt}},
                      wasm_component:decode_snapshot(Late, fixture(Name))),
         ?assertEqual(Before, claims()),
         ok = wasm_component:release(Image)
     end || Name <- ["samecore", "twocore", "forwardref"]].

late_part_refused(#{tree := {component, P, G, Parts}} = C) ->
    Last = lists:last(Parts),
    C#{tree := {component, P, G,
                lists:droplast(Parts)
                ++ [Last#{dropped := {#{99 => true}, #{}}}]}}.

an_image_for_another_component_or_shape_is_refused(_Config) ->
    Image = snap("forwardref", #{}, [~"setup"]),
    {ok, Bin} = wasm_component:encode_snapshot(Image),
    Fwd = fixture("forwardref"),
    ?assertMatch({error, #{kind := snapshot_wrong_module}},
                 wasm_component:decode_snapshot(Bin, fixture("twocore"))),
    Tampered =
        [{snapshot_wrong_module,
          fun(#{tree := {component, P, G, [A, B]}} = C) ->
                  C#{tree := {component, P, G, [B, A]}}
          end},
         {snapshot_wrong_shape,
          fun(#{tree := {component, P, G, [A, _]}} = C) ->
                  C#{tree := {component, P, G, [A]}}
          end},
         {snapshot_wrong_shape,
          fun(#{tree := {component, _P, G, Ps}} = C) ->
                  C#{tree := {component, single, G, Ps}}
          end},
         {snapshot_wrong_shape,
          fun(#{tree := T} = C) -> C#{tree := {composed, #{0 => T}}} end},
         {snapshot_invalid_value,
          fun(#{tree := {component, P, {_Next, Es}, Ps}} = C) ->
                  C#{tree := {component, P, {9, [{3, 5, 0} | Es]}, Ps}}
          end}],
    [?assertMatch({error, #{kind := Kind}},
                  wasm_component:decode_snapshot(with_contents_of(Bin, Edit),
                                                 Fwd))
     || {Kind, Edit} <- Tampered],
    ok = wasm_component:release(Image).

%% A file that could not be read back is never written: not by
%% `save_snapshot/2', and not by the storage a worker files through.
what_a_file_cannot_say_is_never_stored(Config) ->
    Bad = [snap("statecore", #{}, [], #{compatibility_key => {~"k", exit}}),
           snap("statecore", #{}, [], #{},
                #{snapshotable => true, my_option => 1}),
           host_origin_image()],
    T = recording_image_store:new(),
    Path = filename:join(?config(priv_dir, Config), "never.cimg"),
    [begin
         ?assertMatch({error, #{kind := snapshot_not_representable}},
                      wasm_component:save_snapshot(Image, Path)),
         ?assertNot(filelib:is_file(Path)),
         application:set_env(wasm, snapshot_storage,
                             {recording_image_store, #{table => T}}),
         try ok = wasm_snapshot_store:store(~"key", Image, undefined)
         after application:set_env(wasm, snapshot_storage, none)
         end,
         ok = wasm_component:release(Image)
     end || Image <- Bad],
    ?assertEqual([], recording_image_store:calls(T)).

%% `stdioinit' with its preopen made before the capture, so the image keeps a
%% host entry for it.
preopen_image(Dir) ->
    Pre = [{~"/data", Dir, true}],
    {ok, I} = wasm_component:instantiate(
                fixture("stdioinit"), wasi_preview2:command(#{preopens => Pre}),
                ?SNAP),
    [{_H, ~"/data"}] = wasi_p2_filesystem:get_directories(Pre),
    {ok, Image} = wasm_component:snapshot(I, wasi_hooks()),
    ok = destroy(I),
    Image.

%% A host entry made with an origin only its own host can make again.
host_origin_image() ->
    {ok, I} = wasm_component:instantiate(fixture("statecore"), #{}, ?SNAP),
    _ = wasm_component:host_new(thing, state, {embedder, ~"x"}),
    {ok, Image} = wasm_component:snapshot(I, #{}),
    ok = wasm_component:destroy(I),
    Image.

%% Every length short of the whole file, and bytes flipped, half of them
%% behind a digest made right again: each is an image that restores, or a
%% refusal that names its reason. Atoms, claims and the snapshot budget end
%% where they began.
a_damaged_file_restores_or_is_refused_by_name(_Config) ->
    Image = snap("forwardref", #{}, [~"setup"]),
    {ok, Bin} = wasm_component:encode_snapshot(Image),
    ok = wasm_component:release(Image),
    Fwd = fixture("forwardref"),
    rand:seed(exsss, {7, 11, 13}),
    Atoms = erlang:system_info(atom_count),
    Claims = claims(),
    Charged = wasm_snapshot_owner:charged(),
    Cut = [binary:part(Bin, 0, N)
           || N <- lists:usort([rand:uniform(byte_size(Bin)) - 1
                                || _ <- lists:seq(1, 300)])],
    Raw = [flip(Bin, rand:uniform(byte_size(Bin)) - 1)
           || _ <- lists:seq(1, 400)],
    Body = body_of(Bin),
    Behind = [reframe(flip(Body, rand:uniform(byte_size(Body)) - 1))
              || _ <- lists:seq(1, 400)],
    Outcomes = [outcome(wasm_component:decode_snapshot(B, Fwd))
                || B <- Cut ++ Raw ++ Behind],
    ?assertEqual([], [O || O <- Outcomes, O =:= internal]),
    ?assert(lists:member(restored, Outcomes)),
    ?assertEqual(Atoms, erlang:system_info(atom_count)),
    ?assertEqual(Claims, claims()),
    ?assertEqual(Charged, wasm_snapshot_owner:charged()).

%% Restored in a process of its own, as a worker restores in its runner: a
%% restore claims each core it builds for the process that restores it.
outcome({ok, Image}) ->
    R = in_process(fun() ->
                           case wasm_component:restore(Image, #{}, #{}) of
                               {ok, I} ->
                                   ok = wasm_component:destroy(I),
                                   restored;
                               {error, E} -> named(E)
                           end
                   end),
    ok = wasm_component:release(Image),
    R;
outcome({error, E}) ->
    named(E).

in_process(F) ->
    {Pid, Mon} = spawn_monitor(fun() -> exit({done, F()}) end),
    receive {'DOWN', Mon, process, Pid, {done, R}} -> R;
            {'DOWN', Mon, process, Pid, _} -> internal
    end.

named(#{kind := internal}) -> internal;
named(#{kind := Kind}) -> Kind;
named({Kind, _}) when is_atom(Kind) -> Kind;
named(_) -> internal.

%%% ------------------------------------------------------------ workers ---
%%
%% Workers file component images through the storage and read them back. The
%% storage here records every call it answers.

%% The first worker captures and files; once its image has gone from memory, a
%% second reads it from the storage and captures nothing. Its second request
%% is served from the image it holds, not from the storage again.
a_worker_restarts_from_the_component_image_it_filed(_Config) ->
    with_recording(fun(T) ->
        Opts = worker_opts(#{}),
        ok = fake_component_image_adapter:reset_captures(),
        {ok, W1} = start(Opts),
        ?assertEqual({ok, #{value => 140}}, wasm_script_worker:run(W1, #{})),
        ok = stop_and_forget(W1),
        ?assertMatch([_], recording_image_store:images(T)),
        {ok, W2} = start(Opts),
        [?assertEqual({ok, #{value => 140}}, wasm_script_worker:run(W2, #{}))
         || _ <- [1, 2]],
        ?assertEqual(1, fake_component_image_adapter:captures()),
        ?assertMatch([{get, miss}, {put, ok}, {get, {ok, _}}],
                     recording_image_store:calls(T)),
        ok = wasm_script_worker:stop(W2)
    end).

%% The first worker's capture bindings build the linked path. The second's,
%% under the same key, build the single one: the image its storage holds would
%% still restore for requests that choose the linked path, and is stale. It is
%% deleted and replaced, once, before any request.
a_stale_image_is_replaced_before_any_request(_Config) ->
    with_recording(fun(T) ->
        {ok, W1} = start(worker_opts(#{capture => logs})),
        ok = stop_and_forget(W1),
        ok = fake_component_image_adapter:reset_captures(),
        {ok, W2} = start(worker_opts(#{capture => base})),
        ?assertEqual(single, wasm_component:image_paths(worker_image(W2))),
        ?assertEqual(1, fake_component_image_adapter:captures()),
        ?assertMatch([{get, miss}, {put, ok}, {get, {ok, _}}, {delete, ok},
                      {put, ok}],
                     recording_image_store:calls(T)),
        ?assertMatch([_], recording_image_store:images(T)),
        ok = wasm_script_worker:stop(W2)
    end).

%% Of `composedpaths'' two components, only the second's capture bindings
%% change: they now give it its `base'. The trees differ in that child alone,
%% and the image is replaced once.
one_child_of_a_composition_changes_path(_Config) ->
    with_recording(fun(T) ->
        Opts = fun(Bases) ->
                       #{root => scratch, fixture => "composedpaths",
                         capture => {bases, Bases}, request => {bases, Bases},
                         init => [~"init-a", ~"init-b"], invoke => ~"value-b",
                         case_tag => erlang:unique_integer([positive])}
               end,
        {ok, W1} = start(Opts([])),
        ?assertEqual(#{1 => linked, 2 => linked},
                     wasm_component:image_paths(worker_image(W1))),
        ok = stop_and_forget(W1),
        ok = fake_component_image_adapter:reset_captures(),
        {ok, W2} = start(Opts([~"b"])),
        ?assertEqual(#{1 => linked, 2 => single},
                     wasm_component:image_paths(worker_image(W2))),
        ?assertEqual({ok, #{value => 57}}, wasm_script_worker:run(W2, #{})),
        ?assertEqual(1, fake_component_image_adapter:captures()),
        ?assertEqual(1, length([D || {delete, _} = D
                                         <- recording_image_store:calls(T)])),
        ok = wasm_script_worker:stop(W2)
    end).

%% A request whose restore is refused gets its error, and the image stays:
%% nothing is deleted, nothing is captured, and the next request with the
%% right imports is served from it. Bindings that choose another path, a
%% missing grant, and no `host_remake' for an image that keeps stdio.
a_refused_restore_keeps_the_image(_Config) ->
    Cases = [{worker_opts(#{}), #{bindings => base}, #{},
              snapshot_wrong_shape},
             {#{root => scratch, fixture => "configget",
                capture => {config, #{~"hello" => ~"a"}},
                request => {config, #{~"hello" => ~"a"}}, invoke => ~"present",
                case_tag => erlang:unique_integer([positive])},
              #{bindings => stdio}, #{}, unresolved_import},
             {#{root => scratch, fixture => "stdioinit", capture => stdio,
                request => stdio, init => [~"init"], invoke => ~"out",
                case_tag => erlang:unique_integer([positive])},
              #{}, #{remake => true}, host_remake_missing}],
    with_recording(fun(T) ->
        [begin
             {ok, W} = start(Opts),
             Before = recording_image_store:calls(T),
             ok = fake_component_image_adapter:reset_captures(),
             {error, E} = wasm_script_worker:run(W, Refused),
             ?assertEqual(Why, cause(E)),
             ?assertMatch({ok, #{value := _}},
                          wasm_script_worker:run(W, Right)),
             ?assertEqual(0, fake_component_image_adapter:captures()),
             ?assertEqual(Before, recording_image_store:calls(T)),
             ok = wasm_script_worker:stop(W)
         end || {Opts, Refused, Right, Why} <- Cases],
        ?assertEqual(3, length(recording_image_store:images(T)))
    end).

%% `configget''s `init' reads `hello' and keeps it: the image holds what the
%% grant gave. With the grant's digest in the key, two grants file two images,
%% each restoring what its own grant gave. Without a key nothing is filed.
what_initialisation_read_is_in_the_key(_Config) ->
    with_recording(fun(T) ->
        Opts = fun(Value, Key) ->
                       Grant = #{~"hello" => Value},
                       #{root => scratch, fixture => "configget",
                         capture => {config, Grant}, request => {config, Grant},
                         init => [~"init"], invoke => ~"retained", key => Key}
               end,
        Kept = fun(O) ->
                       {ok, W} = start(O),
                       try wasm_script_worker:run(W, #{})
                       after ok = stop_and_forget(W)
                       end
               end,
        ?assertEqual({ok, #{value => 1}}, Kept(Opts(~"a", grant))),
        ?assertEqual({ok, #{value => 4}}, Kept(Opts(~"abcd", grant))),
        ?assertEqual(2, length(recording_image_store:images(T))),
        ok = fake_component_image_adapter:reset_captures(),
        ?assertEqual({ok, #{value => 1}}, Kept(Opts(~"a", grant))),
        ?assertEqual({ok, #{value => 4}}, Kept(Opts(~"abcd", grant))),
        ?assertEqual(0, fake_component_image_adapter:captures()),
        Calls = recording_image_store:calls(T),
        ?assertEqual({ok, #{value => 1}}, Kept(Opts(~"a", undefined))),
        ?assertEqual(Calls, recording_image_store:calls(T))
    end).

%% The runtime's reason inside a worker's error: a refusal's kind, or the
%% tuple's tag of one instantiation answers with.
cause(#{ctx := #{error := Inner}}) -> cause(Inner);
cause(#{kind := Kind}) -> Kind;
cause({Kind, _}) when is_atom(Kind) -> Kind.

with_recording(F) ->
    T = recording_image_store:new(),
    ok = application:set_env(wasm, snapshot_storage,
                             {recording_image_store, #{table => T}}),
    try F(T)
    after application:set_env(wasm, snapshot_storage, none)
    end.

%% `choosepath' captured after `init' and `keep', and a request that reads
%% through its table, with options of the case's own.
worker_opts(More) ->
    maps:merge(#{root => scratch, fixture => "choosepath", capture => logs,
                 request => logs, init => [~"init", ~"keep"],
                 invoke => ~"via-table",
                 case_tag => erlang:unique_integer([positive])}, More).

start(Opts) ->
    wasm_script_worker:start_link(fake_component_image_adapter, Opts).

%% Stopped, and its image gone from memory, so the next start can only have
%% it from the storage.
stop_and_forget(W) ->
    #{owner := Owner} = worker_image(W),
    ok = wasm_script_worker:stop(W),
    gone(Owner, 200).

gone(Owner, 0) -> ct:fail({still_held, wasm_snapshot_owner:holders(Owner)});
gone(Owner, N) ->
    case wasm_snapshot_owner:holders(Owner) of
        gone -> ok;
        _ -> timer:sleep(10), gone(Owner, N - 1)
    end.

%% The image a worker holds, read from its state by position, as
%% `wasm_worker_kernel_SUITE' reads it.
worker_image(W) -> element(10, sys:get_state(W)).

%%% ------------------------------------------------------------ helpers ---

%% An image read back one of four ways.
through(file, Image, Bin, Config) ->
    Path = filename:join(?config(priv_dir, Config),
                         "image-" ++ integer_to_list(
                                      erlang:unique_integer([positive]))),
    ok = wasm_component:save_snapshot(Image, Path),
    wasm_component:load_snapshot(Path, Bin);
through(bytes, Image, Bin, _Config) ->
    {ok, Enc} = wasm_component:encode_snapshot(Image),
    wasm_component:decode_snapshot(Enc, Bin);
through(prepared, Image, Bin, _Config) ->
    {ok, Enc} = wasm_component:encode_snapshot(Image),
    {ok, Prepared} = wasm_component:prepare(Bin),
    wasm_component:decode_snapshot(Enc, Prepared);
through(storage, Image, Bin, _Config) ->
    T = recording_image_store:new(),
    application:set_env(wasm, snapshot_storage,
                        {recording_image_store, #{table => T}}),
    try
        Key = crypto:hash(sha256, term_to_binary(make_ref())),
        ok = wasm_snapshot_store:store(Key, Image, undefined),
        wasm_snapshot_store:lookup(Key, Bin)
    after
        application:set_env(wasm, snapshot_storage, none)
    end.

%% `Name' instantiated with `Imports', each export in `Calls' called once,
%% and captured with `Opts'.
snap(Name, Imports, Calls) ->
    snap(Name, Imports, Calls, #{}).

snap(Name, Imports, Calls, Opts) ->
    snap(Name, Imports, Calls, Opts, ?SNAP).

snap(Name, Imports, Calls, Opts, InstOpts) ->
    {ok, I} = wasm_component:instantiate(fixture(Name), Imports, InstOpts),
    [{ok, _} = wasm_component:call(I, C, sig(C), []) || C <- Calls],
    {ok, Image} = wasm_component:snapshot(I, Opts),
    ok = wasm_component:destroy(I, fun wasi_preview2:close_resource/1),
    Image.

%% The exports these fixtures are set up with answer nothing; the others a
%% number.
sig(C) when C =:= ~"setup"; C =:= ~"init" -> {[], none};
sig(_C) -> {[], u32}.

u32(I, Name) -> wasm_component:call(I, Name, {[], u32}, []).

destroy(R) -> wasm_component:destroy(R, fun wasi_preview2:close_resource/1).

wasi(Out, Err, Stdin) ->
    Self = self(),
    #{stdin => Stdin, stdout => fun(B) -> Self ! {Out, B}, ok end,
      stderr => fun(B) -> Self ! {Err, B}, ok end}.

wasi_hooks() -> #{snapshot_hooks => wasi_preview2:snapshot_hooks()}.

dirs(Config) ->
    Base = ?config(priv_dir, Config),
    Dir1 = filename:join(Base, "one"),
    Dir2 = filename:join(Base, "two"),
    ok = filelib:ensure_path(Dir1),
    ok = filelib:ensure_path(Dir2),
    {list_to_binary(Dir1), list_to_binary(Dir2)}.

claims() ->
    {ok, C} = wasm_module_cache:claims(self()),
    lists:sort(C).

%% `Bin' with its contents edited by `Edit' and written again.
with_contents_of(Bin, Edit) ->
    {ok, Lim} = wasm_snapshot_file:limits(),
    {ok, C} = wasm_component_image_file:decode(Bin, Lim),
    {ok, New} = wasm_component_image_file:encode(Edit(C)),
    New.

body_of(Bin) ->
    {ok, Lim} = wasm_snapshot_file:limits(),
    {ok, Body} = wasm_snapshot_file:unframe(
                   Bin, ~"WASMCIM\0", wasm_component_image_file:abi(), Lim),
    Body.

reframe(Body) ->
    wasm_snapshot_file:frame(~"WASMCIM\0", wasm_component_image_file:abi(),
                             Body).

flip(Bin, At) ->
    <<Pre:At/binary, B, Post/binary>> = Bin,
    <<Pre/binary, (B bxor (1 bsl rand:uniform(8) - 1)), Post/binary>>.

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
