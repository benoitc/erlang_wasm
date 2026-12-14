%% Compiled code built ahead of time: `wasm:precompile/2', the unit file, and
%% `wasm:preload/1'.
%%
%% A unit file is built from a module alone, loaded into the slot it names
%% before any call, and held by the process that loaded it. Everything that
%% can go wrong with one is a miss, after which the module interprets as it
%% would have; nothing raises and nothing in a file becomes an atom.
-module(wasm_precompile_SUITE).

-compile([export_all, nowarn_export_all]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").
-include_lib("wasm/include/wasm.hrl").
-include_lib("wasm/include/wasm_exec.hrl").

all() ->
    [a_unit_built_without_an_instance_is_the_one_an_instance_builds,
     precompile_refuses_what_it_cannot_build,
     a_request_past_one_unit_is_refused_before_it_is_lowered,
     a_preloaded_unit_runs_from_the_first_call,
     a_call_that_never_returns_runs_compiled,
     the_tier_decides_whether_a_preloaded_unit_is_entered,
     a_unit_is_for_one_kind_of_memory,
     every_miss_is_named,
     a_unit_loads_on_any_system_of_its_word_size_and_byte_order,
     a_native_unit_is_a_miss_without_the_memory_library,
     the_slot_claim_never_takes_what_another_module_holds,
     the_preloader_holds_the_unit_while_it_lives,
     a_damaged_file_makes_no_atom_and_raises_nothing,
     a_reactor_hands_its_hot_set_to_precompile,
     what_any_process_ran_is_the_hot_set,
     what_ran_since_a_mark_leaves_setup_out,
     an_unloaded_module_has_no_record,
     the_build_script_gives_two_modules_two_slots,
     the_build_script_skips_a_module_it_cannot_compile,
     unit_built_on_large_pool_preloads_on_default_pool,
     a_large_request_is_built_as_a_group_and_preloaded_whole,
     the_split_follows_the_size_of_the_request,
     a_group_loads_whole_or_not_at_all].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(wasm),
    Config.

end_per_suite(_) -> ok.

init_per_testcase(_Case, Config) ->
    ok = wasm_test_slots:reset(),
    wasm_jit:reset_counts(),
    Config.

end_per_testcase(_Case, _Config) ->
    ok = wasm_test_slots:reset().

%%% --------------------------------------------------------------- cases ---

%% A request split into a group of units: one file, a unit for each of the
%% home slot and the slots after it, every function in exactly one unit, all
%% of it loaded by one preload, and the group answering as the interpreter
%% does through every kind of call between units: a pure callee, a
%% mutually recursive pair, a stateful callee, a table call, and a trap.
%%
%% The calls between units are direct: `wasm_exec:shard_call/8' is never
%% reached. Fails on the parent, which built one unit whatever was asked and
%% wrote no list of units into the file.
%% A unit file built on a node whose pool is larger than the default names
%% the same slot it would name on a default node, so it preloads there and
%% runs compiled from the first call. The module is one whose home among the
%% 100 general slots of a 400-slot pool is past 63, the last slot a unit file
%% holds: a unit built for that pool's general slots could not be written.
unit_built_on_large_pool_preloads_on_default_pool(Config) ->
    Key = fun(Wat) ->
              {ok, Bytes} = wasm:encode({wat, Wat}),
              {{sha256, crypto:hash(sha256, Bytes)}, wasm_jit:abi()}
          end,
    {N, Wat} = hd([{C, W} || C <- lists:seq(0, 1000), W <- [add_wat(C)],
                             erlang:phash2(Key(W), 100) >= 64]),
    Home = filename:join(?config(priv_dir, Config), "large-pool"),
    {Total, General, Bin} =
        fresh_vm:call(Home, [{max_compiled_modules, 400}],
                      ?MODULE, precompile_in_this_vm, [Wat]),
    ?assertEqual({400, 100}, {Total, General}),
    {ok, #{units := [#{slot := Slot}]}} = wasm_unit_file:decode(Bin),
    {ok, H} = wasm:load({wat, Wat}),
    {ok, M} = wasm_module_cache:get(H),
    ?assertEqual(wasm_jit:home_slot(M), Slot),
    File = filename:join(?config(priv_dir, Config), "large-pool.unit"),
    ok = file:write_file(File, Bin),
    ?assertEqual(256, length(wasm_code_slots:slots())),
    ?assertEqual(ok, wasm:preload(File)),
    {ok, I} = wasm:instantiate(H, #{}, #{compile => true}),
    ?assertEqual({ok, [N + 1]}, wasm:call(I, ~"f", [1])),
    ?assertMatch(#{entered := 1, compiled := 0}, wasm_jit:counts()),
    ?assertEqual({ok, [0]}, wasm_jit:compiled_functions(H)),
    ok = wasm:destroy(I).

%% Run on the peer of the case above.
precompile_in_this_vm(Wat) ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, H} = wasm:load({wat, Wat}),
    {ok, Bin, _} = wasm:precompile(H, #{}),
    {length(wasm_code_slots:slots()), wasm_code_slots:general(), Bin}.

add_wat(N) ->
    iolist_to_binary(["(module (func (export \"f\") (param i32) (result i32) "
                      "local.get 0 i32.const ", integer_to_list(N),
                      " i32.add))"]).

a_large_request_is_built_as_a_group_and_preloaded_whole(Config) ->
    {ok, H} = wasm:load({wat, group_wat()}),
    {ok, M} = wasm_module_cache:get(H),
    Home = wasm_jit:home_slot(M),
    {ok, Bin, #{compiled := 9}} =
        wasm:precompile(H, #{compile_shards => 4}),
    {ok, #{units := Units}} = wasm_unit_file:decode(Bin),
    G = wasm_code_slots:precompile_slots(),
    ?assertEqual([(Home + K) rem G || K <- lists:seq(0, 3)],
                 [S || #{slot := S} <- Units]),
    Fs = lists:append([F || #{functions := F} <- Units]),
    ?assertEqual(lists:seq(0, 8), lists:sort(Fs)),
    File = filename:join(?config(priv_dir, Config), "group.unit"),
    ok = file:write_file(File, Bin),

    {ok, Plain} = wasm:instantiate(H, #{}, #{}),
    Calls = [{~"direct", [N]} || N <- [0, 1, 6, 7]]
        ++ [{~"deep", [N]} || N <- [10, 11, 100000]]
        ++ [{~"table", [Ix, 9]} || Ix <- [0, 1, 2, 3, 4]]
        ++ [{~"boom", [N]} || N <- [0, 2]],
    Want = [kind(wasm:call(Plain, F, A)) || {F, A} <- Calls],
    ok = wasm:destroy(Plain),

    ?assertEqual(ok, wasm:preload(File)),
    {ok, I} = wasm:instantiate(H, #{}, #{compile => true}),
    ?assertEqual(4, wasm_jit:shards(I)),
    ok = wasm_jit:reset_counts(),
    erlang:trace_pattern({wasm_exec, shard_call, 8}, true, [call_count]),
    try
        ?assertEqual(Want, [kind(wasm:call(I, F, A)) || {F, A} <- Calls]),
        ?assertEqual({call_count, 0},
                     erlang:trace_info({wasm_exec, shard_call, 8},
                                       call_count))
    after
        erlang:trace_pattern({wasm_exec, shard_call, 8}, false, [call_count])
    end,
    ?assertMatch(#{compiled := 0}, wasm_jit:counts()),
    ?assertEqual(length(Calls), maps:get(entered, wasm_jit:counts())),
    ok = wasm:destroy(I).

kind({error, #{kind := K}}) -> {error, K};
kind(Other) -> Other.

%% One unit while the request is small, so a small module keeps one slot and
%% the code it always had; past that, by its size, never more units than
%% schedulers and never more than eight.
the_split_follows_the_size_of_the_request(_) ->
    Fn = fun(Elems) -> lists:duplicate(Elems, {i32_const, 1}) end,
    Unit = fun(N, Elems) -> [{P, P, fn, Fn(Elems)} || P <- lists:seq(0, N - 1)]
           end,
    Sched = erlang:system_info(schedulers_online),
    %% Five words a constant: 95,000 words is one unit, 200,000 two, and
    %% three million is capped.
    ?assertEqual(1, wasm_jit:precompile_shards(Unit(1, 10))),
    ?assertEqual(1, wasm_jit:precompile_shards(Unit(1, 19000))),
    ?assertEqual(min(2, Sched), wasm_jit:precompile_shards(Unit(4, 10000))),
    ?assertEqual(min(8, Sched), wasm_jit:precompile_shards(Unit(10, 60000))).

%% A group is loaded whole or not at all. With one of its slots held by
%% another module, the preload is a miss, and the slots it would have taken
%% are free again rather than left as followers of nothing.
a_group_loads_whole_or_not_at_all(Config) ->
    {ok, H} = wasm:load({wat, group_wat()}),
    {ok, Bin, _} = wasm:precompile(H, #{compile_shards => 4}),
    {ok, #{units := Units}} = wasm_unit_file:decode(Bin),
    File = filename:join(?config(priv_dir, Config), "busy.unit"),
    ok = file:write_file(File, Bin),
    #{slot := Third} = lists:nth(3, Units),
    Other = {{sha256, <<0:256>>}, wasm_jit:abi()},
    {compile, _, T} = wasm_code_slots:claim_slot(Other, Third + 1,
                                                 {manual, other}, self()),
    ok = wasm_code_slots:publish(T),
    ?assertEqual({miss, slot_busy}, wasm:preload(File)),
    ?assertEqual([Other], [K || {_, K, _} <- wasm_code_slots:resident()]),
    ?assertEqual([], [N || {N, _, {follower, _}, _}
                               <- ets:tab2list(wasm_code_slots)]),
    ok = wasm_code_slots:release(Other, {manual, other}),
    ?assertEqual(ok, wasm:preload(File)).

%% `compile_view/1' stands in for an instance: the unit it builds must be the
%% unit an instance of the same module builds, here an import, a table call
%% and a static table, and QuickJS where the fixture is fetched.
a_unit_built_without_an_instance_is_the_one_an_instance_builds(_) ->
    {ok, H} = wasm:load({wat, mixed_wat()}),
    {ok, M} = wasm_module_cache:get(H),
    {ok, I} = wasm:instantiate(H, #{{~"env", ~"tick"} => fun(_, []) -> {ok, []} end},
                               #{}),
    ?assertEqual(iolist_to_binary(wasm_jit:dump(I)),
                 iolist_to_binary(wasm_jit:dump(wasm_instance:compile_view(M)))),
    ok = wasm:destroy(I),
    Qjs = filename:join([code:lib_dir(wasm), "..", "..", "..", "..", "test",
                         "fixtures", "lang", "qjs.wasm"]),
    case file:read_file(Qjs) of
        {ok, Bin} ->
            {ok, QH} = wasm:load(Bin),
            {ok, QM} = wasm_module_cache:get(QH),
            {ok, QI} = wasm:instantiate(QH, wasi_preview1:imports(#{}), #{}),
            A = crypto:hash(sha256, wasm_jit:dump(QI)),
            ok = wasm:destroy(QI),
            ?assertEqual(A, crypto:hash(sha256, wasm_jit:dump(
                                                  wasm_instance:compile_view(QM))));
        {error, _} ->
            ct:comment("no QuickJS fixture: only the small module checked")
    end.

precompile_refuses_what_it_cannot_build(_) ->
    {ok, H} = wasm:load({wat, sum_wat()}),
    {ok, M} = wasm:compile({wat, sum_wat()}),
    ?assertMatch({error, #{kind := not_a_handle}}, wasm:precompile(M, #{})),
    ?assertMatch({error, #{kind := bad_function}},
                 wasm:precompile(H, #{functions => [7]})),
    {ok, Mixed} = wasm:load({wat, mixed_wat()}),
    %% Function 0 is the import.
    ?assertMatch({error, #{kind := bad_function}},
                 wasm:precompile(Mixed, #{functions => [0]})),
    ?assertMatch({error, #{kind := bad_quality}},
                 wasm:precompile(H, #{quality => fast})),
    {ok, Refused} = wasm:load({wat, ~"(module (func (export \"f\")
                                  ref.null func drop))"}),
    ?assertMatch({error, #{kind := nothing_to_compile}},
                 wasm:precompile(Refused, #{})),
    ?assertMatch({ok, <<"WASMUNT", 0, _/binary>>, #{compiled := 1, left_out := 0}},
                 wasm:precompile(H, #{})).

%% One unit holds 4,096 functions. A request past that is refused by counting,
%% before any function is lowered.
a_request_past_one_unit_is_refused_before_it_is_lowered(_) ->
    #{max_funs := Max} = wasm_core:limits(),
    {ok, H} = wasm:load({wat, many_wat(Max + 1)}),
    {module, _} = code:ensure_loaded(wasm_instance),
    1 = erlang:trace_pattern({wasm_instance, compiler_ir, 2}, true, [call_count]),
    try
        ?assertMatch({error, #{kind := too_many_functions,
                               ctx := #{requested := N, max := Max}}}
                       when N =:= Max + 1, wasm:precompile(H, #{})),
        {call_count, Lowered} =
            erlang:trace_info({wasm_instance, compiler_ir, 2}, call_count),
        ?assertEqual(0, Lowered)
    after
        _ = erlang:trace_pattern({wasm_instance, compiler_ir, 2}, false,
                                 [call_count])
    end.

a_preloaded_unit_runs_from_the_first_call(Config) ->
    File = unit_file(Config, sum_wat(), #{}),
    ?assertEqual(ok, wasm:preload(File)),
    {ok, H} = wasm:load({wat, sum_wat()}),
    {ok, I} = wasm:instantiate(H, #{}, #{compile => true}),
    ?assertEqual({ok, [500500]}, wasm:call(I, ~"sum", [1000])),
    ?assertMatch(#{entered := 1, compiled := 0}, wasm_jit:counts()),
    ?assertEqual({ok, [0]}, wasm_jit:compiled_functions(H)),
    %% A second preload of the same unit finds it and holds it again.
    ?assertEqual(ok, wasm:preload(File)),
    ok = wasm:destroy(I).

%% The kernel's shape: the only call parks in a host function and never
%% returns, so the tier never asks for a compile. The host function looks at
%% its own stack, which shows the generated module it was called from.
a_call_that_never_returns_runs_compiled(Config) ->
    File = unit_file(Config, parked_wat(), #{}),
    ?assertEqual(ok, wasm:preload(File)),
    {ok, H} = wasm:load({wat, parked_wat()}),
    Self = self(),
    Park = fun(_, []) ->
               {current_stacktrace, St} = process_info(self(), current_stacktrace),
               Self ! {frames, [M || {M, _, _, _} <- St]},
               {ok, [7]}
           end,
    {ok, I} = wasm:instantiate(H, #{{~"env", ~"park"} => Park},
                               #{compile => true}),
    ?assertEqual({ok, [8]}, wasm:call(I, ~"run", [])),
    Frames = receive {frames, F} -> F after 5000 -> [] end,
    ?assert(lists:any(fun(M) -> lists:prefix("wasm_code_", atom_to_list(M)) end,
                      Frames)),
    ok = wasm:destroy(I).

%% A unit is entered only where the tier is on for the call: off for the
%% instance, on for one call through its options.
the_tier_decides_whether_a_preloaded_unit_is_entered(Config) ->
    File = unit_file(Config, sum_wat(), #{}),
    ok = wasm:preload(File),
    {ok, H} = wasm:load({wat, sum_wat()}),
    {ok, I} = wasm:instantiate(H, #{}, #{}),
    {ok, [55]} = wasm:call(I, ~"sum", [10]),
    ?assertMatch(#{entered := 0}, wasm_jit:counts()),
    {ok, [55]} = wasm:call(I, ~"sum", [10], #{compile => true}),
    ?assertMatch(#{entered := 1}, wasm_jit:counts()),
    ok = wasm:destroy(I).

%% A unit is built for one kind of memory 0, and the kind is part of what
%% names it: the unit for another kind is resident beside it under its own
%% key, in its own file, and an instance on an ordinary memory never enters
%% it.
a_unit_is_for_one_kind_of_memory(Config) ->
    {ok, {wasm_module, Hash} = H} = wasm:load({wat, sum_wat()}),
    Other = unit_file(Config, sum_wat(), #{memory => native}),
    {ok, OtherBin} = file:read_file(Other),
    ?assertMatch({ok, #{memory := native}}, wasm_unit_file:decode(OtherBin)),
    Abi = wasm_jit:abi(),
    Id = {sha256, Hash},
    %% The unit for a native memory is loaded only where the memory library is.
    Beside = case wasm_mem_nif:available() of
                 true ->
                     ?assertEqual(ok, wasm:preload(Other)),
                     [{{Id, native}, Abi}];
                 false ->
                     ?assertEqual({miss, no_memory_library}, wasm:preload(Other)),
                     []
             end,
    ?assertEqual(Beside, [K || {_, K, _} <- wasm_code_slots:resident()]),
    %% Resident or not, it is not this instance's: its memory is the ordinary
    %% kind.
    {ok, I} = wasm:instantiate(H, #{}, #{compile => true}),
    {ok, [55]} = wasm:call(I, ~"sum", [10]),
    ?assertMatch(#{entered := 0}, wasm_jit:counts()),
    %% Its own unit goes in beside the other, and is the one it enters.
    Own = unit_file(Config, sum_wat(), #{}),
    {ok, OwnBin} = file:read_file(Own),
    ?assertMatch({ok, #{memory := words64}}, wasm_unit_file:decode(OwnBin)),
    ?assertEqual(ok, wasm:preload(Own)),
    ?assertEqual(lists:sort([{Id, Abi} | Beside]),
                 lists:sort([K || {_, K, _} <- wasm_code_slots:resident()])),
    {ok, [55]} = wasm:call(I, ~"sum", [10]),
    ?assertMatch(#{entered := 1}, wasm_jit:counts()),
    ?assertMatch({ok, [_ | _]}, wasm_jit:compiled_functions(H)),
    ok = wasm:destroy(I),
    %% The file of each kind has its own name beside the module's.
    ?assertEqual("priv/m.wasm.unit", wasm_unit_file:name("priv/m.wasm", words64)),
    ?assertEqual("priv/m.wasm.native.unit", wasm_unit_file:name("priv/m.wasm", native)),
    %% There are two kinds. Anything else is refused by name, and nothing is
    %% compiled for it: a name that was never a kind, and one that was once
    %% planned.
    ?assertEqual([words64, native], wasm_memory:kinds()),
    [?assertMatch({Kind, {error, #{kind := bad_memory}}},
                  {Kind, wasm:precompile(H, #{memory => Kind})})
     || Kind <- [floppy, words32, ~"native"]],
    %% A unit file says its kind in a byte: 0 and 2. The 1 between them is
    %% kept, and a file that carries it is refused as damaged.
    <<Head:14/binary, _:32/binary, Payload/binary>> = OwnBin,
    <<Before:36/binary, 0, After/binary>> = Payload,
    Reserved = <<Before/binary, 1, After/binary>>,
    ?assertEqual({miss, corrupt},
                 wasm_unit_file:decode(<<Head/binary,
                                         (crypto:hash(sha256, Reserved))/binary,
                                         Reserved/binary>>)),
    %% A memory says its kind.
    {ok, Mem} = wasm_memory:new(1, 2, #{}),
    ?assertEqual(words64, wasm_memory:kind(Mem)),
    %% Standalone, so another holder sees it grow, as with `new/2'.
    {ok, 1, _} = wasm_memory:grow(Mem, 1),
    ?assertEqual(2, wasm_memory:size_pages(Mem)),
    ok = wasm_memory:free(Mem),
    [?assertEqual({Kind, {error, {memory_kind, Kind}}},
                  {Kind, wasm_memory:new(1, 1, #{kind => Kind})})
     || Kind <- [floppy, words32]].

%% A unit for a `native' memory calls the memory library for every access, so
%% on a node that has no library it is not loaded: its first access would
%% raise where the tier would have compiled the ordinary code. The unit for an
%% ordinary memory loads there as it always did, and with the library the
%% native one loads.
a_native_unit_is_a_miss_without_the_memory_library(Config) ->
    Native = unit_file(Config, sum_wat(), #{memory => native}),
    Ordinary = unit_file(Config, sum_wat(), #{}),
    Available = wasm_mem_nif:available(),
    try
        persistent_term:put({wasm_mem_nif, available}, false),
        ?assertEqual({miss, no_memory_library}, wasm:preload(Native)),
        ?assertEqual([], wasm_code_slots:resident()),
        ?assertEqual(ok, wasm:preload(Ordinary))
    after
        persistent_term:put({wasm_mem_nif, available}, Available)
    end,
    ok = wasm_test_slots:reset(),
    case Available of
        true -> ?assertEqual(ok, wasm:preload(Native));
        false -> ?assertEqual({miss, no_memory_library}, wasm:preload(Native))
    end.

every_miss_is_named(Config) ->
    File = unit_file(Config, sum_wat(), #{}),
    {ok, Bin} = file:read_file(File),
    {ok, U} = wasm_unit_file:decode(Bin),
    Write = fun(Name, Bytes) ->
                Path = filename:join(?config(priv_dir, Config), Name),
                ok = file:write_file(Path, Bytes),
                Path
            end,
    Field = fun(K, V) -> wasm_unit_file:encode(U#{K => V}) end,
    <<Head:14/binary, Digest:32/binary, Payload/binary>> = Bin,
    Cases =
        [{not_read, filename:join(?config(priv_dir, Config), "none.unit")},
         {corrupt, Write("digest.unit",
                         <<Head/binary, (flip(Digest))/binary, Payload/binary>>)},
         {corrupt, Write("short.unit", binary:part(Bin, 0, byte_size(Bin) - 1))},
         {corrupt, Write("magic.unit", <<"WASMIMG", 0, (binary:part(Bin, 8, 20))/binary>>)},
         {format, Write("format.unit", <<"WASMUNT", 0, 4:16, 0:32>>)},
         {format, Write("format2.unit", <<"WASMUNT", 0, 2:16, 0:32>>)},
         {format, Write("format1.unit", <<"WASMUNT", 0, 1:16, 0:32>>)},
         {abi, Write("abi.unit", Field(abi, wasm_jit:abi() + 1))},
         {otp_release, Write("otp.unit", Field(otp, ~"21"))},
         {emulator, Write("emu.unit", Field(emulator, other_flavor()))},
         {architecture, Write("arch.unit", Field(architecture, ~"pdp11"))},
         {load_failed,
          Write("beam.unit",
                Field(units, [Part#{beam => <<"not a beam">>}
                              || Part <- maps:get(units, U)]))}],
    [?assertEqual({Why, {miss, Why}}, {Why, wasm:preload(P)}) || {Why, P} <- Cases],
    %% A failed load gives its slot back: the good file loads after it.
    ?assertEqual(ok, wasm:preload(File)),
    ok = wasm_test_slots:reset(),
    %% Loading: a compiler is filling a slot for this module.
    {ok, {wasm_module, Hash}} = wasm:load({wat, sum_wat()}),
    Key = {{sha256, Hash}, wasm_jit:abi()},
    {compile, _, Token} = wasm_code_slots:claim_loading(Key, {manual, t}, self()),
    ?assertEqual({miss, loading}, wasm:preload(File)),
    ok = wasm_code_slots:abort(Token).

%% A unit records only what its code depends on of the machine, the word size
%% and the byte order, and not the platform name OTP was configured with,
%% which names the operating system and, on macOS, its release: that refused a
%% unit built on Linux, or on the next Mac, whose BEAM code was the same.
a_unit_loads_on_any_system_of_its_word_size_and_byte_order(Config) ->
    File = unit_file(Config, sum_wat(), #{}),
    {ok, Bin} = file:read_file(File),
    {ok, U} = wasm_unit_file:decode(Bin),
    {Bits, Order, OtherOrder} = this_machine(),
    Machine = iolist_to_binary([Bits, "-", Order]),
    OtherBits = case Bits of "64" -> "32"; "32" -> "64" end,
    Write = fun(Name, Arch) ->
                Path = filename:join(?config(priv_dir, Config), Name),
                ok = file:write_file(
                       Path, wasm_unit_file:encode(U#{architecture => Arch})),
                Path
            end,
    Misses = [Write("bits.unit", iolist_to_binary([OtherBits, "-", Order])),
              Write("order.unit", iolist_to_binary([Bits, "-", OtherOrder])),
              Write("platform.unit",
                    list_to_binary(erlang:system_info(system_architecture)))],
    [?assertEqual({P, {miss, architecture}}, {P, wasm:preload(P)})
     || P <- Misses],
    %% What a build on another system of this word size and byte order
    %% writes, whatever the system is called there.
    ?assertEqual(ok, wasm:preload(Write("elsewhere.unit", Machine))),
    ok = wasm_test_slots:reset(),
    ?assertEqual(Machine, maps:get(architecture, U)).

%% The named slot is taken only when it is free or holds code nobody leases;
%% the key already resident anywhere is a lease on it, and loading anywhere is
%% `loading', so one key never has two rows.
the_slot_claim_never_takes_what_another_module_holds(_) ->
    {ok, {wasm_module, Hash}} = wasm:load({wat, sum_wat()}),
    Key = {{sha256, Hash}, wasm_jit:abi()},
    Other = {{sha256, <<0:256>>}, wasm_jit:abi()},
    Slot = unit_home(Key),
    %% Another key holds the slot with a lease: busy.
    {compile, Name, T1} = wasm_code_slots:claim_slot(Other, Slot, {manual, a}, self()),
    ok = wasm_code_slots:publish(T1),
    ?assertEqual(slot_busy, wasm_code_slots:claim_slot(Key, Slot, {manual, b}, self())),
    %% With no lease left it may be taken.
    ok = wasm_code_slots:release(Other, {manual, a}),
    {compile, Name, T2} = wasm_code_slots:claim_slot(Key, Slot, {manual, b}, self()),
    ?assertEqual(loading, wasm_code_slots:claim_slot(Key, Slot rem 16 + 1,
                                                     {manual, c}, self())),
    ok = wasm_code_slots:publish(T2),
    ?assertEqual({resident, Name},
                 wasm_code_slots:claim_slot(Key, Slot rem 16 + 1, {manual, c}, self())).

%% The process that preloads holds the unit: another module wanting the slot
%% does not get it while that process lives, and may once it has gone.
the_preloader_holds_the_unit_while_it_lives(Config) ->
    File = unit_file(Config, sum_wat(), #{}),
    {ok, {wasm_module, Hash}} = wasm:load({wat, sum_wat()}),
    Slot = unit_home({{sha256, Hash}, wasm_jit:abi()}),
    Holder = spawn(fun() -> ok = wasm:preload(File), receive stop -> ok end end),
    ok = until(fun() -> wasm_code_slots:resident() =/= [] end),
    Other = {{sha256, <<1:256>>}, wasm_jit:abi()},
    ?assertEqual(slot_busy, wasm_code_slots:claim_slot(Other, Slot, {manual, o},
                                                       self())),
    Ref = monitor(process, Holder),
    Holder ! stop,
    receive {'DOWN', Ref, _, _, _} -> ok end,
    ok = until(fun() ->
                   case wasm_code_slots:claim_slot(Other, Slot, {manual, o}, self()) of
                       {compile, _, T} -> ok = wasm_code_slots:abort(T), true;
                       _ -> false
                   end
               end).

a_damaged_file_makes_no_atom_and_raises_nothing(Config) ->
    File = unit_file(Config, sum_wat(), #{}),
    {ok, Bin} = file:read_file(File),
    Path = filename:join(?config(priv_dir, Config), "damaged.unit"),
    Before = erlang:system_info(atom_count),
    rand:seed(exsss, {7, 8, 9}),
    _ = [begin
             ok = file:write_file(Path, damage(Bin)),
             {miss, _} = wasm:preload(Path)
         end || _ <- lists:seq(1, 200)],
    ?assertEqual(Before, erlang:system_info(atom_count)).

%% The path a reactor's hot set takes: run it with the tier on, read what was
%% compiled, build a unit of exactly that, load it on a node that has nothing.
a_reactor_hands_its_hot_set_to_precompile(_) ->
    {ok, H} = wasm:load({wat, mixed_wat()}),
    Imports = #{{~"env", ~"tick"} => fun(_, []) -> {ok, []} end},
    {ok, I} = wasm:instantiate(H, Imports, #{compile => true, compile_after => 1,
                                             compile_sync => true}),
    {ok, [7]} = wasm:call(I, ~"run", [3]),
    ok = wasm_jit:await(I, 30000),
    {ok, Fs} = wasm_jit:compiled_functions(H),
    ok = wasm:destroy(I),
    ?assert(Fs =/= []),
    ?assertMatch({ok, _, #{compiled := N}} when N =:= length(Fs),
                 wasm:precompile(H, #{functions => Fs})).

%% The path a guest whose calls never return takes, with threads: what ran,
%% in any process, including one that has exited. Fail-first: only
%% `executed/1' answered, and only for the process that asked.
what_any_process_ran_is_the_hot_set(_) ->
    {ok, H} = wasm:load({wat, many_wat(300)}),
    {Pid, Ref} = spawn_monitor(fun() ->
                                       {ok, I} = wasm:instantiate(H, #{}, #{}),
                                       {ok, [3]} = wasm:call(I, ~"f3", [])
                               end),
    receive {'DOWN', Ref, process, Pid, Why} -> normal = Why end,
    {ok, I} = wasm:instantiate(H, #{}, #{}),
    {ok, [5]} = wasm:call(I, ~"f5", []),
    ?assertEqual([4], wasm_jit:executed(I)),
    ?assertEqual({ok, [2, 4]}, wasm_jit:executed_functions(H)),
    ?assertMatch({ok, _, #{compiled := 2}},
                 wasm:precompile(H, #{functions => [2, 4]})),
    ok = wasm:destroy(I).

%% The path of a worker that keeps one instance: setup and requests in one
%% process, a mark between them. Fail-first: without the bodies set aside
%% at the mark, the request function this process had already called during
%% setup was never recorded again, and the list was empty.
what_ran_since_a_mark_leaves_setup_out(_) ->
    {ok, H} = wasm:load({wat, many_wat(300)}),
    {ok, I} = wasm:instantiate(H, #{}, #{}),
    {ok, [3]} = wasm:call(I, ~"f3", []),
    {ok, [5]} = wasm:call(I, ~"f5", []),
    {ok, M} = wasm_jit:mark(H),
    {ok, [5]} = wasm:call(I, ~"f5", []),
    ?assertEqual({ok, [4]}, wasm_jit:executed_functions(H, #{since => M})),
    %% What ran since load, and what this process ran, are unchanged.
    ?assertEqual({ok, [2, 4]}, wasm_jit:executed_functions(H)),
    ?assertEqual([2, 4], wasm_jit:executed(I)),
    %% Another process, which first calls after the mark, is recorded too.
    {Pid, Ref} = spawn_monitor(fun() ->
                                       {ok, J} = wasm:instantiate(H, #{}, #{}),
                                       {ok, [7]} = wasm:call(J, ~"f7", [])
                               end),
    receive {'DOWN', Ref, process, Pid, Why} -> normal = Why end,
    ?assertEqual({ok, [4, 6]}, wasm_jit:executed_functions(H, #{since => M})),
    {ok, M2} = wasm_jit:mark(H),
    ?assertEqual({ok, []}, wasm_jit:executed_functions(H, #{since => M2})),
    {ok, [3]} = wasm:call(I, ~"f3", []),
    ?assertEqual({ok, [2]}, wasm_jit:executed_functions(H, #{since => M2})),
    ok = wasm:destroy(I).

an_unloaded_module_has_no_record(_) ->
    ?assertEqual({error, not_loaded},
                 wasm_jit:executed_functions({wasm_module, <<0:256>>})),
    ?assertEqual({error, not_loaded}, wasm_jit:mark({wasm_module, <<0:256>>})),
    {ok, Small} = wasm:load({wat, sum_wat()}),
    ?assertEqual({ok, []}, wasm_jit:executed_functions(Small)),
    ?assertEqual({error, not_recorded}, wasm_jit:mark(Small)).

%% `scripts/wasm-units.escript' over an application that declares two modules
%% with one home slot: each gets a unit, in different slots, a second run
%% leaves both alone, and `wasm:preload_app/1' loads both.
the_build_script_gives_two_modules_two_slots(Config) ->
    {A, B} = two_with_one_home(),
    {App, Script} = script_app(Config, twoapp, [{"a.wat", A}, {"b.wat", B}],
                               [#{file => "priv/a.wat"},
                                #{file => "priv/b.wat"}]),
    First = os:cmd("escript " ++ Script ++ " " ++ App),
    ct:log("~s", [First]),
    Slots = [S || {ok, Bin} <- [file:read_file(filename:join([App, "priv", F]))
                                || F <- ["a.wat.unit", "b.wat.unit"]],
                  {ok, #{units := [#{slot := S}]}}
                      <- [wasm_unit_file:decode(Bin)]],
    ?assertMatch([_, _], Slots),
    ?assertEqual(2, length(lists:usort(Slots))),
    Second = os:cmd("escript " ++ Script ++ " " ++ App),
    ?assertEqual(2, length(binary:matches(list_to_binary(Second),
                                          <<"up to date">>))),
    true = code:add_patha(filename:join(App, "ebin")),
    ok = application:load(twoapp),
    try
        ?assertEqual([{"priv/a.wat", ok}, {"priv/b.wat", ok}],
                     wasm:preload_app(twoapp))
    after
        _ = application:unload(twoapp),
        code:del_path(filename:join(App, "ebin"))
    end.

%% A declared module that cannot be compiled is reported and skipped, and the
%% script still builds the others and exits 0. The compile error used to be
%% matched against a variable already bound to the memory kind, so the script
%% died with a `case_clause' and failed the build it was run from.
the_build_script_skips_a_module_it_cannot_compile(Config) ->
    Wat = fun(N) ->
              iolist_to_binary(["(module (func (export \"f\") (result i32) "
                                "i32.const ", integer_to_list(N), "))"])
          end,
    {App, Script} = script_app(Config, badapp,
                               [{"a.wat", Wat(1)}, {"a.hot", <<"99\n">>},
                                {"b.wat", Wat(2)}],
                               [#{file => "priv/a.wat",
                                  functions => "priv/a.hot"},
                                #{file => "priv/b.wat"}]),
    Out = list_to_binary(os:cmd("escript " ++ Script ++ " " ++ App
                                ++ "; echo exit=$?")),
    ct:log("~s", [Out]),
    ?assertMatch({_, _},
                 binary:match(Out, <<"priv/a.wat: not compiled: "
                                     "bad_function">>)),
    ?assertMatch({_, _}, binary:match(Out, <<"exit=0">>)),
    ?assertNot(filelib:is_file(filename:join([App, "priv", "a.wat.unit"]))),
    ?assert(filelib:is_file(filename:join([App, "priv", "b.wat.unit"]))).

%% An application `Name' beside the `wasm' application, with `Files' in its
%% `priv' and `Entries' as the modules it declares, and the build script.
script_app(Config, Name, Files, Entries) ->
    Lib = filename:join(?config(priv_dir, Config), "lib"),
    App = filename:join(Lib, atom_to_list(Name)),
    ok = filelib:ensure_path(filename:join(App, "ebin")),
    ok = filelib:ensure_path(filename:join(App, "priv")),
    WasmLib = filename:dirname(code:lib_dir(wasm)),
    _ = [file:make_symlink(D, filename:join(Lib, filename:basename(D)))
         || D <- filelib:wildcard(filename:join(WasmLib, "*"))],
    [ok = file:write_file(filename:join([App, "priv", F]), B)
     || {F, B} <- Files],
    ok = file:write_file(
           filename:join([App, "ebin", atom_to_list(Name) ++ ".app"]),
           io_lib:format("~p.~n", [{application, Name,
                                    [{vsn, "1"}, {modules, []},
                                     {applications, [kernel, stdlib]},
                                     {env, [{wasm_modules, Entries}]}]}])),
    Script = filename:join([code:lib_dir(wasm), "..", "..", "..", "..",
                            "scripts", "wasm-units.escript"]),
    {App, Script}.

%% Two modules whose keys hash to one slot, found by trying constants.
two_with_one_home() ->
    %% The cache names a module by the SHA-256 of its bytes, so the slot is
    %% known without loading anything, which a thousand loads would be refused.
    Home = fun(Wat) ->
               {ok, Bytes} = wasm:encode({wat, Wat}),
               unit_home({{sha256, crypto:hash(sha256, Bytes)},
                          wasm_jit:abi()})
           end,
    Wat = fun(N) ->
              iolist_to_binary(["(module (func (export \"f\") (result i32) "
                                "i32.const ", integer_to_list(N), "))"])
          end,
    First = Home(Wat(0)),
    N = hd([I || I <- lists:seq(1, 1000), Home(Wat(I)) =:= First]),
    {Wat(0), Wat(N)}.

%%% ------------------------------------------------------------ helpers ---

%% The slot, from 1, a unit built ahead of time names for `Key': one of the
%% first `wasm_code_slots:precompile_slots/0', the same on every node.
unit_home(Key) ->
    erlang:phash2(Key, wasm_code_slots:precompile_slots()) + 1.

unit_file(Config, Wat, Opts) ->
    {ok, H} = wasm:load({wat, Wat}),
    {ok, Bin, _} = wasm:precompile(H, Opts),
    Path = filename:join(?config(priv_dir, Config),
                         integer_to_list(erlang:unique_integer([positive]))
                         ++ ".unit"),
    ok = file:write_file(Path, Bin),
    Path.

%% This machine's word size in bits and its byte order, and the other order,
%% from what OTP documents rather than from the module under test.
this_machine() ->
    Bits = integer_to_list(8 * erlang:system_info(wordsize)),
    case <<1:16/native>> =:= <<1:16/little>> of
        true -> {Bits, "little", "big"};
        false -> {Bits, "big", "little"}
    end.

flip(<<B, Rest/binary>>) -> <<(B bxor 1), Rest/binary>>.

other_flavor() ->
    case erlang:system_info(emu_flavor) of jit -> emu; emu -> jit end.

%% A byte changed, a run of bytes cut out, or the file cut short.
damage(Bin) ->
    N = byte_size(Bin),
    case rand:uniform(3) of
        1 -> P = rand:uniform(N) - 1,
             <<A:P/binary, B, C/binary>> = Bin,
             <<A/binary, (B bxor rand:uniform(255)), C/binary>>;
        2 -> P = rand:uniform(N) - 1, L = rand:uniform(N - P),
             <<A:P/binary, _:L/binary, C/binary>> = Bin,
             <<A/binary, C/binary>>;
        3 -> binary:part(Bin, 0, rand:uniform(N) - 1)
    end.

until(F) -> until(F, 100).
until(_F, 0) -> {error, timeout};
until(F, N) ->
    case F() of
        true -> ok;
        false -> timer:sleep(20), until(F, N - 1)
    end.

sum_wat() ->
    ~"(module (func (export \"sum\") (param $n i32) (result i32) (local $acc i32)
        (block $done (loop $next
          (br_if $done (i32.eqz (local.get $n)))
          (local.set $acc (i32.add (local.get $acc) (local.get $n)))
          (local.set $n (i32.sub (local.get $n) (i32.const 1)))
          (br $next)))
        (local.get $acc)))".

%% An import, a function reached through a table nothing writes, and a loop.
mixed_wat() ->
    ~"(module
        (import \"env\" \"tick\" (func $tick))
        (type $ii (func (param i32) (result i32)))
        (table 2 funcref)
        (elem (i32.const 0) $dbl $inc)
        (func $dbl (type $ii) local.get 0 i32.const 2 i32.mul)
        (func $inc (type $ii) local.get 0 i32.const 1 i32.add)
        (func (export \"run\") (param i32) (result i32)
          call $tick
          local.get 0 i32.const 0 call_indirect (type $ii)
          i32.const 1 call_indirect (type $ii)))".

%% Nine functions to split across units: a pure callee, a mutually recursive
%% pair, a stateful callee, one that traps, and four entries reaching them
%% directly and through a table.
group_wat() ->
    ~"(module
        (memory 1)
        (type $t (func (param i32) (result i32)))
        (table 4 funcref)
        (elem (i32.const 0) $sq $even $store $boom)
        (func $sq (param i32) (result i32) local.get 0 local.get 0 i32.mul)
        (func $even (param i32) (result i32)
          local.get 0 i32.eqz if (result i32) i32.const 1
          else local.get 0 i32.const 1 i32.sub call $odd end)
        (func $odd (param i32) (result i32)
          local.get 0 i32.eqz if (result i32) i32.const 0
          else local.get 0 i32.const 1 i32.sub call $even end)
        (func $store (param i32) (result i32)
          i32.const 16 local.get 0 i32.store i32.const 16 i32.load)
        (func $boom (param i32) (result i32) i32.const 1 local.get 0 i32.div_u)
        (func (export \"direct\") (param i32) (result i32)
          local.get 0 call $sq local.get 0 call $even i32.add
          local.get 0 call $store i32.add)
        (func (export \"deep\") (param i32) (result i32)
          local.get 0 call $even)
        (func (export \"table\") (param i32 i32) (result i32)
          local.get 1 local.get 0 call_indirect (type $t))
        (func (export \"boom\") (param i32) (result i32)
          local.get 0 call $boom))".

parked_wat() ->
    ~"(module
        (import \"env\" \"park\" (func $park (result i32)))
        (func (export \"run\") (result i32) call $park i32.const 1 i32.add))".

many_wat(N) ->
    iolist_to_binary(
      ["(module ",
       [["(func (export \"f", integer_to_list(I), "\") (result i32) i32.const ",
         integer_to_list(I), ")"] || I <- lists:seq(1, N)],
       ")"]).
