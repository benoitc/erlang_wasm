-module(wasm_module_cache_SUITE).
-moduledoc """
The module cache under concurrency, and what happens to a claim nobody drops.

Every case here comes from a defect found by measuring rather than by reading:
the cache used to block the whole node for 24 seconds inside a `handle_call`,
`load/1` used to exit rather than return a value when that timed out, a process
that loaded and died kept its module resident for the life of the node, and two
callers racing to load the same bytes ended up sharing one claim between them.

They are cheap and they are about behaviour under concurrency, which is exactly
what a single-caller test cannot see.
""".

-compile([export_all, nowarn_export_all]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").
-include_lib("wasm/include/wasm.hrl").
-include_lib("wasm/include/wasm_exec.hrl").

all() ->
    [a_dead_holder_gives_its_claim_back,
     concurrent_loads_of_one_module_each_keep_a_claim,
     a_large_load_does_not_block_the_server,
     load_returns_a_value_when_the_server_is_gone,
     release_from_a_non_holder_does_not_evict,
     a_failed_compile_answers_everybody_waiting,
     a_restart_leaves_nothing_published,
     a_waiter_that_dies_before_the_compile_lands_leaves_no_claim,
     a_waiter_that_gave_up_leaves_no_claim,
     a_holder_that_dies_after_the_compile_lands_leaves_no_claim,
     two_loads_of_the_same_bytes_share_an_identity,
     a_module_without_bytes_still_has_an_identity,
     a_small_module_shares_its_lowered_functions,
     a_second_request_lowers_nothing,
     the_tier_still_learns_what_ran,
     a_lone_process_lets_compiled_bodies_go,
     eviction_takes_the_shared_bodies_with_it,
     eviction_takes_every_generation_with_it,
     a_restart_leaves_no_generation_published,
     a_third_process_takes_a_large_body_without_lowering_it,
     the_first_caller_gives_its_copy_up_once_shared,
     one_process_publishes_past_the_floor_only,
     a_lone_process_publishes_without_a_destroy,
     a_later_destroy_adds_what_the_published_set_lacks,
     inline_and_snapshotable_instances_publish_no_generation,
     racing_publishers_leave_contiguous_generations,
     the_generation_cap_holds,
     a_publish_after_eviction_erases_itself,
     a_shared_instance_leaves_the_destroy_map_alone,
     stats_count_published_bodies,
     only_the_cached_module_shares,
     two_destroys_at_once_publish_once,
     a_publish_racing_an_eviction_leaves_nothing,
     claims_name_what_a_process_holds_and_hand_over,
     a_module_past_the_size_limit_is_refused_before_any_work,
     a_load_the_literal_area_cannot_hold_is_refused,
     the_cache_refuses_a_load_past_its_byte_budget,
     a_loaded_module_validates_by_its_handle].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, Small} = file:read_file(filename:join(
                                   [wasm_spec_runner:fixtures_dir(), "seeds", "fac.wasm"])),
    [{small, Small} | Config].

end_per_suite(_) -> ok.

init_per_testcase(_, Config) -> wasm_test_slots:reset(), Config.
end_per_testcase(_, _) -> wasm_test_slots:reset(), ok.

%% `wasm:validate/1' takes a module as `wasm:load/1' returns it, a handle, as
%% well as a decoded module. It gave the handle to a function expecting the
%% decoded record, so validating a module that had loaded answered
%% `malformed'/`internal'. A handle the node no longer holds is refused as
%% `instantiate/3' refuses it. Fail-first: both handles answered `internal'.
a_loaded_module_validates_by_its_handle(_Config) ->
    Dir = wasm_spec_runner:fixtures_dir(),
    [begin
         {ok, Bin} = file:read_file(filename:join(Dir, F)),
         {ok, M} = wasm_decode:module(Bin),
         ?assertMatch({ok, _}, wasm:validate(M)),
         {ok, H} = wasm:load(unique(Bin)),
         ?assertEqual({ok, H}, wasm:validate(H)),
         ok = wasm:unload(H),
         ?assertMatch({error, #{kind := module_not_loaded}}, wasm:validate(H))
     end || F <- ["plugin/plugin.wasm", "rust/wasi_demo.wasm"]].

%% Nothing bounded a module's size: decoding, validating and, through the
%% cache, hashing all ran on whatever arrived. Past `max_module_bytes' both
%% ways in refuse it before any of that, and a module under it still loads.
a_module_past_the_size_limit_is_refused_before_any_work(Config) ->
    Bin = unique(?config(small, Config)),
    ok = application:set_env(wasm, max_module_bytes, byte_size(Bin) - 1),
    try
        ?assertMatch({error, #{class := exhaustion, kind := module_too_large,
                               ctx := #{bytes := _, limit := _}}},
                     wasm:compile(Bin)),
        ?assertMatch({error, #{kind := module_too_large}}, wasm:load(Bin)),
        ok = application:set_env(wasm, max_module_bytes, byte_size(Bin)),
        ?assertMatch({ok, _}, wasm:compile(Bin)),
        ?assertMatch({ok, _}, wasm:load(Bin))
    after
        application:unset_env(wasm, max_module_bytes)
    end.

%% The cache counted modules, never their size: 256 large modules held far
%% more memory than a node has. With a budget of one byte, the first module is
%% admitted (nothing is resident yet), the second is refused, and once the
%% first has gone the second loads.
the_cache_refuses_a_load_past_its_byte_budget(Config) ->
    ok = application:set_env(wasm, max_resident_module_bytes, 1),
    try
        ok = restart_cache(),
        A = unique(?config(small, Config)),
        B = unique(?config(small, Config)),
        {ok, HA} = wasm:load(A),
        ?assertMatch({error, {module_cache_full, 1}}, wasm:load(B)),
        ok = wasm:unload(HA),
        ?assertMatch({ok, _}, wasm:load(B))
    after
        application:unset_env(wasm, max_resident_module_bytes),
        ok = restart_cache()
    end.

%% A cached module lives in the literal area, which `persistent_term' shares
%% with every loaded module's literals and is 1 GiB unless `+MIscs' says
%% otherwise. When it is full the BEAM aborts the node, so a load the area
%% cannot hold has to be refused before its `put'. A node with a 160 MiB area
%% loads modules of about 30 MB each until one is refused, and is still up.
%% Fail-first: the cache's own budget is 2 GiB, so the node aborted.
a_load_the_literal_area_cannot_hold_is_refused(_Config) ->
    Paths = lists:append([["-pa", D] || D <- code:get_path()]),
    {ok, Peer, _} = peer:start_link(#{connection => standard_io,
                                      args => ["+MIscs", "160" | Paths]}),
    try
        ok = peer:call(Peer, application, set_env,
                       [wasm, snapshot_storage, none]),
        {ok, _} = peer:call(Peer, application, ensure_all_started, [wasm]),
        {Loaded, Refused} = peer:call(Peer, ?MODULE, load_until_refused, [20],
                                      600000),
        ct:log("loaded ~b, then ~p", [Loaded, Refused]),
        ?assert(Loaded >= 1),
        ?assertMatch({module_cache_full, _}, Refused),
        ?assertEqual(pong, peer:call(Peer, ?MODULE, ping, []))
    after
        try peer:stop(Peer) catch _:_ -> ok end
    end.

ping() -> pong.

%% Distinct modules of 200 functions, each 2,000 `i32.const' and `drop'
%% pairs: about 1.2 MB of wasm and about 30 MB held. At or under the size up to
%% which a module keeps its bodies as terms, so this holds whatever a larger
%% module keeps.
load_until_refused(Max) ->
    load_until_refused(1, Max).

load_until_refused(N, Max) when N > Max ->
    {Max, none};
load_until_refused(N, Max) ->
    case wasm:load(heavy_module(N)) of
        {ok, _} -> load_until_refused(N + 1, Max);
        {error, Reason} -> {N - 1, Reason}
    end.

heavy_module(Seed) ->
    Body = iolist_to_binary([<<0>>,
                             [[<<16#41>>, wasm_leb128:encode_s32(Seed), <<16#1A>>]
                              || _ <- lists:seq(1, 2000)],
                             <<16#0B>>]),
    Code = [wasm_leb128:encode_u32(byte_size(Body)), Body],
    NFuncs = 200,
    Sections = [{1, [<<1, 16#60, 0, 0>>]},
                {3, [wasm_leb128:encode_u32(NFuncs), lists:duplicate(NFuncs, <<0>>)]},
                {10, [wasm_leb128:encode_u32(NFuncs), lists:duplicate(NFuncs, Code)]}],
    iolist_to_binary([<<"\0asm", 1:32/little>>,
                      [[Id, wasm_leb128:encode_u32(iolist_size(B)), B]
                       || {Id, B} <- Sections]]).

restart_cache() ->
    Old = whereis(wasm_module_cache),
    exit(Old, kill),
    wait_for_restart(Old, 2000),
    ok.

%% Distinct bytes per case, so cases cannot inherit each other's residency.
%% A custom section carries the difference: the decoder skips it, so the module
%% still validates and only its hash changes.
unique(Bin) ->
    Name = integer_to_binary(erlang:unique_integer([positive])),
    Payload = <<(byte_size(Name)), Name/binary>>,
    <<Bin/binary, 0, (byte_size(Payload)), Payload/binary>>.

holders(Bin) ->
    Hash = crypto:hash(sha256, Bin),
    case maps:find(Hash, element(2, sys:get_state(wasm_module_cache))) of
        {ok, #{holders := N}} -> N;
        error -> absent
    end.

%%% ----------------------------------------------------------------- cases ---

%% Nothing monitored the loader, so a worker that loaded a module and then
%% crashed kept it resident forever. Twenty-one of them left twenty-one claims
%% on a module nobody held, and the resident cap filled with the dead.
a_dead_holder_gives_its_claim_back(Config) ->
    Bin = unique(?config(small, Config)),
    [begin
         {P, M} = spawn_monitor(fun() -> {ok, _} = wasm:load(Bin) end),
         receive {'DOWN', M, process, P, _} -> ok after 5000 -> ct:fail(no_down) end
     end || _ <- lists:seq(1, 21)],
    wait_until(fun() -> holders(Bin) =:= absent end, 5000),
    ?assertEqual(absent, holders(Bin)),
    ?assertEqual({error, not_loaded},
                 wasm_module_cache:get({wasm_module, crypto:hash(sha256, Bin)})).

%% Both callers asked for the module, so both must keep a handle that works.
%% The cache used to let them both compile it and then write `holders => 1',
%% discarding one claim; the first `unload/1' then erased the module under the
%% other one.
concurrent_loads_of_one_module_each_keep_a_claim(Config) ->
    Bin = unique(?config(small, Config)),
    Self = self(),
    Ps = [element(1, spawn_monitor(
                       fun() ->
                               Self ! {self(), catch_load(Bin)},
                               receive done -> ok end
                       end)) || _ <- [1, 2]],
    Rs = [receive {P, R} -> R after 30000 -> ct:fail(slow) end || P <- Ps],
    ?assertEqual([ok, ok], Rs),
    ?assertEqual(2, holders(Bin)),
    %% One of them drops out; the other's handle still works.
    [First, Second] = Ps,
    First ! done,
    wait_until(fun() -> holders(Bin) =:= 1 end, 5000),
    ?assertMatch({ok, _}, wasm_module_cache:get({wasm_module, crypto:hash(sha256, Bin)})),
    Second ! done.

%% `erts_debug:size/1' on a compiled 1.8 MB module measured 24 seconds, and it
%% ran inside `handle_call', so every other loader waited behind it. The
%% expensive work belongs to the loading process.
a_large_load_does_not_block_the_server(Config) ->
    Bin = unique(?config(small, Config)),
    Self = self(),
    Loader = spawn(fun() ->
                           {ok, _} = wasm:load(Bin),
                           Self ! loaded,
                           receive done -> ok end
                   end),
    Worst = poll_worst(300, 0),
    receive loaded -> ok after 30000 -> ct:fail(slow) end,
    Loader ! done,
    %% Generous by three orders of magnitude against the 24 s it used to be,
    %% so this cannot go red because the machine is busy.
    ?assert(Worst < 1000000, {worst_latency_us, Worst}).

poll_worst(0, Worst) -> Worst;
poll_worst(N, Worst) ->
    {T, _} = timer:tc(fun() -> wasm_module_cache:resident() end),
    timer:sleep(1),
    poll_worst(N - 1, erlang:max(T, Worst)).

%% Every failure in this library is a value, including this one. It used to be
%% an `exit' from `gen_server:call/3', which a supervised loader could not
%% report as anything better than a crash.
load_returns_a_value_when_the_server_is_gone(Config) ->
    Bin = unique(?config(small, Config)),
    Pid = whereis(wasm_module_cache),
    Ref = erlang:monitor(process, Pid),
    true = exit(Pid, kill),
    receive {'DOWN', Ref, process, Pid, _} -> ok after 5000 -> ct:fail(no_down) end,
    Result = catch_load(Bin),
    %% The supervisor restarts it, so this races: either the server was still
    %% missing and we get a value describing that, or it was back and the load
    %% succeeded. Both are values, which is the property under test.
    case Result of
        ok -> ok;
        {error, #{class := link, kind := K}} ->
            ?assert(lists:member(K, [cache_unavailable, cache_timeout]), K);
        Other ->
            ct:fail({not_a_value, Other})
    end,
    wait_until(fun() -> is_pid(whereis(wasm_module_cache)) end, 5000).

%% A claim belongs to the process that took it. Releasing one you never took
%% must not take somebody else's away.
release_from_a_non_holder_does_not_evict(Config) ->
    Bin = unique(?config(small, Config)),
    {ok, Handle} = wasm:load(Bin),
    ?assertEqual(1, holders(Bin)),
    {P, M} = spawn_monitor(fun() -> ok = wasm:unload(Handle) end),
    receive {'DOWN', M, process, P, _} -> ok after 5000 -> ct:fail(no_down) end,
    ?assertEqual(1, holders(Bin)),
    ?assertMatch({ok, _}, wasm_module_cache:get(Handle)),
    ok = wasm:unload(Handle),
    wait_until(fun() -> holders(Bin) =:= absent end, 5000).

%% A second caller waits for the first to finish compiling instead of
%% compiling the same bytes again. If the compile fails, waiting must not mean
%% waiting forever.
a_failed_compile_answers_everybody_waiting(_Config) ->
    Bad = <<0, 97, 115, 109, 1, 0, 0, 0, 99, 99, 99, 99>>,
    Self = self(),
    _ = [spawn(fun() -> Self ! {self(), catch_load(Bad)} end) || _ <- [1, 2]],
    Rs = [receive {_, R} -> R after 30000 -> ct:fail(slow) end || _ <- [1, 2]],
    [?assertMatch({error, #{class := _}}, R) || R <- Rs].

%%% ---------------------------------------------------------------- helpers ---

catch_load(Bin) ->
    try wasm:load(Bin) of
        {ok, _} -> ok;
        Other -> Other
    catch
        Class:Reason -> {raised, Class, Reason}
    end.

wait_until(F, Timeout) when Timeout =< 0 -> F() orelse ct:fail(timeout);
wait_until(F, Timeout) ->
    case F() of
        true -> ok;
        false -> timer:sleep(50), wait_until(F, Timeout - 50)
    end.

%% The cache's state is a map of what is resident and it starts empty, but the
%% modules themselves live in `persistent_term', which is node-wide and
%% outlives the process. After a restart every module ever loaded was still
%% published with nothing tracking it: an old handle still worked, no claim was
%% counted against it, and no eviction would ever reach it. Modules are
%% megabytes each, so a restart loop held the node's memory for good while the
%% cache believed it held nothing.
a_restart_leaves_nothing_published(Config) ->
    Bin = unique(?config(small, Config)),
    {ok, Handle} = wasm:load(Bin),
    ?assertMatch({ok, _}, wasm_module_cache:get(Handle)),
    Before = published(),
    ?assert(Before >= 1),

    Pid = whereis(wasm_module_cache),
    Ref = monitor(process, Pid),
    exit(Pid, kill),
    receive {'DOWN', Ref, _, _, _} -> ok after 5000 -> ct:fail(alive) end,
    wait_for_restart(Pid, 2000),

    ?assertEqual(0, published()),
    %% The handle names a module the node no longer has, which is a value
    %% callers already deal with rather than a stale success.
    ?assertEqual({error, not_loaded}, wasm_module_cache:get(Handle)),
    ?assertMatch({error, #{kind := module_not_loaded}},
                 wasm:instantiate(Handle, #{})),
    %% And loading it again works, which a cache still holding the old entry
    %% would have made a no-op with no claim behind it.
    ?assertMatch({ok, _}, wasm:load(Bin)).

published() ->
    length([K || {{wasm_module, _} = K, _} <- persistent_term:get()]).

%% The name is registered before `init/1' runs, so seeing the new pid is not
%% seeing it started: a call waits for `init/1', and with it for the purge of
%% whatever the old cache had published. Without it a slow purge, a loaded CI
%% runner, read as a generation the restart had left behind.
wait_for_restart(_Old, 0) -> ct:fail(no_restart);
wait_for_restart(Old, Ms) ->
    case whereis(wasm_module_cache) of
        undefined -> timer:sleep(20), wait_for_restart(Old, Ms - 20);
        Old -> timer:sleep(20), wait_for_restart(Old, Ms - 20);
        New -> _ = sys:get_state(New), ok
    end.

%% Three points at which a caller can vanish, and the module has to end up
%% held by exactly the ones still there to hold it. The third, dying after the
%% claim was granted, is `a_dead_holder_gives_its_claim_back` above; these are
%% the two before it.

%% Dying while waiting for somebody else's compile. Its `DOWN` is handled
%% before the compile finishes, so granting it a claim afterwards puts back one
%% that nothing will ever remove and the module stays resident for the life of
%% the node.
a_waiter_that_dies_before_the_compile_lands_leaves_no_claim(Config) ->
    {Bin, Hash} = begin_compile(Config),
    Self = self(),
    Waiter = spawn(fun() -> _ = wasm:load(Bin), Self ! waited end),
    wait_until(fun() -> waiting_on(Hash) >= 1 end, 5000),

    Ref = monitor(process, Waiter),
    exit(Waiter, kill),
    receive {'DOWN', Ref, _, _, _} -> ok after 5000 -> ct:fail(alive) end,

    stored(Hash),
    release_last_claim(Bin, Hash).

%% Dying is not the only way to stop waiting. `wasm_module_cache:load/1` has a
%% thirty-second deadline, and a caller that reaches it is very much alive: it
%% got an error, has no handle, and will never call `unload/1`. The claim
%% `stored` made for it was therefore permanent, and the module stayed resident
%% for the life of the node.
%%
%% Driven through the message the timeout path now sends rather than by waiting
%% out thirty seconds, and the two orders that message can arrive in are the
%% two this asserts: before the compile lands, and after it.
a_waiter_that_gave_up_leaves_no_claim(Config) ->
    waiter_gives_up(Config, before_store),
    waiter_gives_up(Config, after_store).

waiter_gives_up(Config, Order) ->
    {Bin, Hash} = begin_compile(Config),
    Self = self(),

    %% `send_request/2` puts this process in the server's waiting list exactly
    %% as a call does, and then lets the test decide when it gives up. Shortening
    %% a real deadline instead made the case a race against how long the compile
    %% takes, which is a different number every run.
    Waiter = spawn(fun() ->
                       _Req = gen_server:send_request(wasm_module_cache,
                                                      {acquire, Hash}),
                       Self ! registered,
                       receive give_up -> ok end,
                       %% What `wasm_module_cache:call/1` now does on a timeout.
                       %% The result is deliberately not matched: a server that
                       %% does not know this message must leave the waiter
                       %% *alive*, or the case passes against the defect for the
                       %% wrong reason, a dead waiter being skipped.
                       _ = try gen_server:call(wasm_module_cache,
                                               {gave_up, Hash})
                           catch exit:_ -> ignored
                           end,
                       Self ! {waiter, gave_up},
                       receive never -> ok end
                   end),
    try
        receive registered -> ok after 5000 -> ct:fail(never_registered) end,
        wait_until(fun() -> waiting_on(Hash) >= 1 end, 5000),
        case Order of
            before_store ->
                give_up(Waiter),
                stored(Hash);
            after_store ->
                stored(Hash),
                ?assertEqual(2, holders(Bin)),
                give_up(Waiter)
        end,
        release_last_claim(Bin, Hash)
    after
        exit(Waiter, kill)
    end.

give_up(Waiter) ->
    Waiter ! give_up,
    receive {waiter, gave_up} -> ok after 5000 -> ct:fail(never_gave_up) end.

%% Drive the compiling caller's two cache messages explicitly. The waiter
%% can die or give up between them however fast a real load finishes.
begin_compile(Config) ->
    Bin = unique(?config(small, Config)),
    Hash = crypto:hash(sha256, Bin),
    {ok, compile_it} = gen_server:call(wasm_module_cache, {acquire, Hash}),
    {Bin, Hash}.

stored(Hash) ->
    ok = gen_server:call(wasm_module_cache, {stored, Hash, 0}).

release_last_claim(Bin, Hash) ->
    ?assertEqual(1, holders(Bin)),
    ok = wasm:unload({wasm_module, Hash}),
    ?assertEqual(absent, holders(Bin)).

waiting_on(Hash) ->
    case maps:find(Hash, element(3, sys:get_state(wasm_module_cache))) of
        {ok, {_Compiler, Waiting}} -> length(Waiting);
        error -> 0
    end.

%% Dying between the compile landing and the claim being counted. Same rule,
%% reached from the other side.
a_holder_that_dies_after_the_compile_lands_leaves_no_claim(Config) ->
    Bin = unique(?config(small, Config)),
    Self = self(),
    Loader = spawn(fun() -> {ok, _} = wasm:load(Bin), Self ! done,
                            receive never -> ok end end),
    receive done -> ok after 20000 -> ct:fail(no_load) end,
    ?assertEqual(1, holders(Bin)),
    Ref = monitor(process, Loader),
    exit(Loader, kill),
    receive {'DOWN', Ref, _, _, _} -> ok after 5000 -> ct:fail(alive) end,
    wait_until(fun() -> holders(Bin) =:= 0 orelse holders(Bin) =:= absent end,
               3000).

two_loads_of_the_same_bytes_share_an_identity(Config) ->
    %% Identity is what anything caching work derived from a module keys on, so
    %% two loads of the same bytes have to agree and two different modules must
    %% never agree. The cache hands its content hash down rather than letting
    %% the module take a fresh reference, which is the only reason the first
    %% holds.
    Bin = unique(?config(small, Config)),
    {ok, H1} = wasm:load(Bin),
    {ok, H2} = wasm:load(Bin),
    {ok, M1} = wasm_module_cache:get(H1),
    {ok, M2} = wasm_module_cache:get(H2),
    ?assertMatch({sha256, _}, M1#module.identity),
    ?assertEqual(M1#module.identity, M2#module.identity),

    %% An instance carries it, which is how a call finds the compiled code for
    %% the module it is running.
    {ok, I} = wasm:instantiate(M1, #{}),
    ?assertEqual(M1#module.identity, wasm_instance:identity(I)),
    ?assertEqual(undefined, wasm_instance:code_slot(I)),
    ?assertEqual(true, wasm_instance:set_code_slot(I, 3)),
    ?assertEqual(3, wasm_instance:code_slot(I)),
    %% Only the first setter wins: two processes may reach a hot call together
    %% and only one should take the instance lease.
    ?assertEqual(false, wasm_instance:set_code_slot(I, 4)),
    ok = wasm:destroy(I),
    ok = wasm:unload(H1), ok = wasm:unload(H2).

%% A module built without bytes still gets an identity, and a different one
%% every time, which is correct: it simply does not share.
a_module_without_bytes_still_has_an_identity(_Config) ->
    Wat = ~"(module (func (export \"f\") (result i32) (i32.const 1)))",
    {ok, P} = wasm_wat:module(Wat),
    {ok, A} = wasm_validate:module(P),
    {ok, B} = wasm_validate:module(P),
    ?assert(is_reference(A#module.identity)),
    ?assertNotEqual(A#module.identity, B#module.identity).

%% Reproduce three request processes: one loads, two instantiate. Start the
%% loader in unfused mode to catch preparation inheriting its caller's flag.
a_small_module_shares_its_lowered_functions(_) ->
    Bin = wasm_asm:module([
        wasm_asm:type_section([{[16#7F], [16#7F]}]),
        wasm_asm:func_section([0]),
        wasm_asm:export_section([{~"go", 0, 0}]),
        wasm_asm:code_section([<<16#20, 0, 16#41, 1, 16#6A, 16#0B>>])]),
    put(wasm_no_fuse, true),
    {ok, H} = try
                  Loaded = wasm:load(Bin),
                  ?assertEqual(true, get(wasm_no_fuse)),
                  Loaded
              after erase(wasm_no_fuse) end,
    MFA = {wasm_instance, ir, 2},
    try
        Fused = [{lg_const_add, 1, 1}],
        Plain = [{local_get, 0}, {i32_const, 1}, i32_add],
        {Fused, _} = small_request(H, true),
        %% Check the public call-count probe against a private module first.
        {ok, Inline} = wasm:compile(Bin),
        1 = erlang:trace_pattern(MFA, true, [call_count]),
        {Plain, true} = small_request(Inline, false),
        {call_count, Positive} = erlang:trace_info(MFA, call_count),
        ?assert(Positive > 0),
        1 = erlang:trace_pattern(MFA, restart, [call_count]),
        {Body, Private} = small_request(H, true),
        ?assertEqual({call_count, 0}, erlang:trace_info(MFA, call_count)),
        ?assertEqual({Fused, false}, {Body, Private}),
        {Plain, _} = small_request(H, false),
        {Fused, false} = small_request(H, true)
    after
        erlang:trace_pattern(MFA, false, [call_count]),
        ok = wasm:unload(H)
    end.

small_request(M, Fuse) ->
    {P, Ref} = spawn_monitor(fun() ->
        {ok, I} = wasm:instantiate(M, #{}, #{fuse => Fuse}),
        ok = wasm_instance:drop_compiled(I, [0]),
        {ok, [42]} = wasm:call(I, ~"go", [41]),
        {Fn} = I#inst.funcs,
        ok = wasm:destroy(I),
        exit({result, Fn#fn.body, get(wasm_funcs_cache) =/= undefined})
    end),
    receive
        {'DOWN', Ref, process, P, {result, Body, Cached}} -> {Body, Cached};
        {'DOWN', Ref, process, P, Why} -> ct:fail(Why)
    after 10000 -> ct:fail(timeout)
    end.

%%% ------------------------------------------------------ shared lowering ---
%%
%% A request builds its instance in a fresh process, and lowering lived in the
%% process dictionary, so every request lowered every function it called again:
%% a fifth of an interpreted QuickJS or CPython request. The cache now keeps
%% what the first request lowered beside the module.

%% The first request lowers what it calls and the second, in another fresh
%% process, lowers nothing and answers the same.
a_second_request_lowers_nothing(_Config) ->
    {ok, H} = wasm:load(lazy_bin(0)),
    {{56, Ran}, First} = lowerings(fun() -> request(H, #{}) end),
    ?assertEqual(11, First),
    {{56, Again}, Second} = lowerings(fun() -> request(H, #{}) end),
    ?assertEqual(0, Second),
    %% And it still knows what it ran, because a shared body is recorded
    %% exactly as a lowered one is.
    ?assertEqual(lists:sort(Ran), lists:sort(Again)),
    ok = wasm:unload(H).

%% The compiled tier picks what to compile from `wasm_instance:executed/1',
%% which is filled where a body is first taken. A shared body that skipped that
%% record would leave the tier nothing to compile and nothing would say so.
the_tier_still_learns_what_ran(_Config) ->
    {ok, H} = wasm:load(lazy_bin(0)),
    {{56, _}, _} = lowerings(fun() -> request(H, #{}) end),
    Tier = #{compile => true, compile_sync => true, compile_after => 1},
    {{Ran, C0, C1, C2}, Lowered} =
        lowerings(fun() ->
                          {ok, I} = wasm:instantiate(H, #{}, Tier),
                          C0 = wasm_jit:counts(),
                          {ok, [56]} = wasm:call(I, ~"go", [1]),
                          Ran = wasm_instance:executed(I),
                          C1 = wasm_jit:counts(),
                          {ok, [56]} = wasm:call(I, ~"go", [1]),
                          C2 = wasm_jit:counts(),
                          ok = wasm:destroy(I),
                          {Ran, C0, C1, C2}
                  end),
    ?assertEqual(0, Lowered),
    ?assertEqual(11, length(Ran)),
    ?assert(maps:get(compiled, C1) > maps:get(compiled, C0)),
    ?assert(maps:get(entered, C2) > maps:get(entered, C1)),
    ok = wasm:unload(H).

%% A guest that is the only user of its instance lets go of what it lowered
%% for the functions that run compiled, at its first call into the compiled
%% code, and a call that interprets them again lowers them again and answers
%% the same. Fails on a runtime that keeps every body it lowered for the life
%% of the instance, where a long-lived guest's collections copy them all.
a_lone_process_lets_compiled_bodies_go(_Config) ->
    {ok, H} = wasm:load(lazy_bin(7)),
    Self = self(),
    P = spawn_link(
          fun() ->
                  {ok, I} = wasm:instantiate(H, #{}, #{compile => true,
                                                      compile_after => 1}),
                  {ok, [W]} = wasm:call(I, ~"go", [1]),
                  ok = wasm_jit:await(I, 60000),
                  {ok, [W]} = wasm:call(I, ~"go", [1]),
                  Id = wasm_instance:id(I),
                  Held = [Idx || {{wasm_ir, Id0, Idx}, _} <- get(), Id0 =:= Id],
                  Again = wasm:call(I, ~"go", [1], #{fuel => 1000000}),
                  Self ! {self(), W, Held, Again,
                          lists:usort(wasm_instance:executed(I))},
                  receive stop -> ok = wasm:destroy(I) end
          end),
    {W, Held, Again, Ran} =
        receive {P, W0, H0, A0, R0} -> {W0, H0, A0, R0}
        after 60000 -> ct:fail(slow)
        end,
    {ok, Compiled} = wasm_jit:compiled_functions(H),
    ?assertEqual(126, W),
    ?assertNotEqual([], Compiled),
    ?assertEqual([], [Idx || Idx <- Held, lists:member(Idx, Compiled)]),
    ?assertEqual({ok, [W]}, Again),
    %% The record of what ran is whole: dropping a body does not unlearn it.
    ?assertEqual(11, length(Ran)),
    P ! stop,
    ok = wasm:unload(H).

%% The bodies are the module's and go with it, under both fuse settings, and a
%% module loaded again after that publishes again.
eviction_takes_the_shared_bodies_with_it(_Config) ->
    Bin = lazy_bin(0),
    Hash = crypto:hash(sha256, Bin),
    {ok, H} = wasm:load(Bin),
    {{56, _}, _} = lowerings(fun() -> request(H, #{}) end),
    {{56, _}, _} = lowerings(fun() -> request(H, #{fuse => false}) end),
    ?assertMatch(#{}, shared(Hash, true)),
    ?assertMatch(#{}, shared(Hash, false)),
    {ok, M} = wasm_module_cache:get(H),
    ?assertMatch({ok, {_, [_ | _]}, Hash}, wasm_instance:shared_prep(M)),
    ok = wasm:unload(H),
    wait_until(fun() -> holders(Bin) =:= absent end, 5000),
    ?assertEqual(undefined, shared(Hash, true)),
    ?assertEqual(undefined, shared(Hash, false)),
    ?assertEqual(undefined, persistent_term:get({wasm_module, Hash},
                                                undefined)),
    {ok, H} = wasm:load(Bin),
    {{56, _}, 11} = lowerings(fun() -> request(H, #{}) end),
    ?assertMatch(#{}, shared(Hash, true)),
    ok = wasm:unload(H),
    wait_until(fun() -> shared(Hash, true) =:= undefined end, 5000).

%% What processes sharing an instance published is the module's too, every
%% generation under both fuse settings, and goes with it. Planted here, as the
%% producer would leave them, so this holds before anything produces them.
eviction_takes_every_generation_with_it(_Config) ->
    Bin = lazy_bin(0),
    Hash = crypto:hash(sha256, Bin),
    {ok, H} = wasm:load(Bin),
    Keys = [{wasm_ir_shared, Hash, F, N}
            || F <- [true, false], N <- [1, 2, ?SHARED_IR_GENERATIONS]],
    [persistent_term:put(K, #{1 => [nop]}) || K <- Keys],
    ok = wasm:unload(H),
    wait_until(fun() -> holders(Bin) =:= absent end, 5000),
    ?assertEqual([undefined || _ <- Keys],
                 [persistent_term:get(K, undefined) || K <- Keys]).

%% And a restarted cache, which has no record of them, clears them as it clears
%% everything else it once published.
a_restart_leaves_no_generation_published(_Config) ->
    Key = {wasm_ir_shared, crypto:strong_rand_bytes(32), true, 3},
    persistent_term:put(Key, #{1 => [nop]}),
    Pid = whereis(wasm_module_cache),
    Ref = monitor(process, Pid),
    exit(Pid, kill),
    receive {'DOWN', Ref, _, _, _} -> ok after 5000 -> ct:fail(alive) end,
    wait_for_restart(Pid, 2000),
    ?assertEqual(undefined, persistent_term:get(Key, undefined)).

%% `identity' is a name anybody can give a module, so it cannot be what decides
%% sharing. An inline module, one compiled under a resident module's hash with
%% other code in it, and one under a hash the cache never loaded all run their
%% own code and publish nothing. The cached one does publish, which is what
%% makes the rest mean something.
only_the_cached_module_shares(_Config) ->
    Bin = lazy_bin(0),
    Hash = crypto:hash(sha256, Bin),
    {ok, H} = wasm:load(Bin),
    Other = lazy_bin(100),
    {ok, Inline} = wasm:compile(Bin),
    {ok, Forged} = wasm:compile(Other, #{identity => {sha256, Hash}}),
    Unloaded = crypto:hash(sha256, Other),
    {ok, Stray} = wasm:compile(Other, #{identity => {sha256, Unloaded}}),
    [{{Want, _}, _} = lowerings(fun() -> request(Mod, #{}) end)
     || {Mod, Want} <- [{Inline, 56}, {Forged, 1056}, {Stray, 1056}]],
    ?assertEqual(undefined, shared(Hash, true)),
    ?assertEqual(undefined, shared(Unloaded, true)),
    {{56, _}, _} = lowerings(fun() -> request(H, #{}) end),
    ?assertMatch(#{}, shared(Hash, true)),
    %% With the real one's bodies published, the forged one still lowers and
    %% runs its own.
    {{1056, _}, 11} = lowerings(fun() -> request(Forged, #{}) end),
    ?assertEqual(undefined, shared(Unloaded, true)),
    ?assertEqual(error, wasm_instance:shared_prep(Inline)),
    ?assertEqual(error, wasm_instance:shared_prep(Forged)),
    ?assertEqual(error, wasm_instance:shared_prep(Stray)),
    ok = wasm:unload(H).

%% Four instances destroyed at the same moment, each holding a lowered set and
%% each seeing nothing published yet: one of them publishes.
two_destroys_at_once_publish_once(_Config) ->
    {ok, H} = wasm:load(lazy_bin(0)),
    Self = self(),
    Ps = [spawn(fun() ->
                        {ok, I} = wasm:instantiate(H, #{}, #{}),
                        {ok, [56]} = wasm:call(I, ~"go", [1]),
                        Self ! {ready, self()},
                        receive destroy -> ok end,
                        ok = wasm:destroy(I),
                        Self ! {done, self()}
                end) || _ <- lists:seq(1, 4)],
    [receive {ready, P} -> ok after 30000 -> ct:fail(slow) end || P <- Ps],
    1 = erlang:trace_pattern({persistent_term, put, 2},
                             [{[{wasm_ir_shared, '_', '_'}, '_'], [], []}],
                             [global]),
    [erlang:trace(P, true, [call]) || P <- Ps],
    [P ! destroy || P <- Ps],
    [receive {done, P} -> ok after 30000 -> ct:fail(slow) end || P <- Ps],
    erlang:trace_pattern({persistent_term, put, 2}, false, [global]),
    Puts = drain([{trace, P, call, {persistent_term, put, '_'}} || P <- Ps],
                 Ps),
    ?assertEqual(1, Puts),
    ok = wasm:unload(H).

%% An eviction between the claim and the `put' must not leave a key behind
%% for a module nobody holds, whether the publisher reports back or dies
%% before it can.
a_publish_racing_an_eviction_leaves_nothing(_Config) ->
    Bin = lazy_bin(0),
    Hash = crypto:hash(sha256, Bin),
    Key = {wasm_ir_shared, Hash, true},
    [begin
         {ok, H} = wasm:load(Bin),
         Self = self(),
         P = spawn(fun() ->
                           ok = gen_server:call(wasm_module_cache,
                                                {claim_ir, Hash, true}),
                           Self ! claimed,
                           receive put -> ok end,
                           ok = persistent_term:put(Key, #{0 => []}),
                           case Ending of
                               reports -> ok = gen_server:call(
                                                 wasm_module_cache,
                                                 {ir_stored, Hash, true});
                               dies -> ok
                           end,
                           Self ! {ended, self()}
                   end),
         receive claimed -> ok after 5000 -> ct:fail(no_claim) end,
         ok = wasm:unload(H),
         wait_until(fun() -> holders(Bin) =:= absent end, 5000),
         Mon = monitor(process, P),
         P ! put,
         receive {ended, P} -> ok after 5000 -> ct:fail(slow) end,
         receive {'DOWN', Mon, _, _, _} -> ok after 5000 -> ct:fail(alive) end,
         wait_until(fun() -> persistent_term:get(Key, undefined) =:= undefined
                    end, 5000),
         %% And the claim is gone with it, so the next load publishes.
         wait_until(fun() -> not maps:is_key({Hash, true}, ir_claims()) end,
                    5000)
     end || Ending <- [reports, dies]].

%%% ------------------------------------------- sharing between processes ---

%% One instance, three processes one after the other. The first lowers both
%% bodies and publishes them, the large one being past the floor; the second
%% and the third take them and lower nothing, and the tier still sees what
%% they ran. Fails on a runtime where each process lowers what it reaches.
a_third_process_takes_a_large_body_without_lowering_it(_Config) ->
    {Bin, Hash, Big, Want} = shared_module(),
    {ok, H} = wasm:load(Bin),
    {ok, I} = wasm:instantiate(H, #{}),
    Go = fun() -> {wasm:call(I, ~"go", [1]), wasm_instance:executed(I)} end,
    {{{ok, [Want]}, _}, 2} = lowerings(Go),
    {{{ok, [Want]}, _}, 0} = lowerings(Go),
    #{Big := IR} = generation(Hash, 1),
    ?assert(erlang:external_size(IR) >= ?SHARED_IR_FLOOR_BYTES),
    {{{ok, [Want]}, Ran}, 0} = lowerings(Go),
    ?assert(lists:member(Big, Ran)),
    ok = wasm:destroy(I),
    ok = wasm:unload(H).

%% A process that published what it lowered keeps no copy of it: its own
%% dictionary points at the literals, which a collection does not copy, so
%% its heap holds less than half of the large body it lowered.
the_first_caller_gives_its_copy_up_once_shared(_Config) ->
    {Bin, Hash, Big, Want} = shared_module(),
    {ok, H} = wasm:load(Bin),
    {ok, I} = wasm:instantiate(H, #{}),
    Self = self(),
    A = spawn_link(fun() ->
                           {ok, [Want]} = wasm:call(I, ~"go", [1]),
                           Self ! {heap, self(), heap_words()},
                           receive stop -> ok end
                   end),
    Heap = receive {heap, A, W} -> W after 60000 -> ct:fail(slow) end,
    #{Big := IR} = generation(Hash, 1),
    ?assert(Heap < erts_debug:flat_size(IR) div 2),
    A ! stop,
    ok = wasm:destroy(I),
    ok = wasm:unload(H).

%% One process calling an instance publishes a generation only once it has
%% lowered past the floor. Under it, as a request of small bodies is, its
%% destroy publishes what it lowered, as it always did; past it, the
%% generation holds everything and the destroy has nothing left to add.
one_process_publishes_past_the_floor_only(_Config) ->
    Request = fun(H) ->
                      fun() ->
                              {ok, I} = wasm:instantiate(H, #{}),
                              R = wasm:call(I, ~"go", [1]),
                              ok = wasm:destroy(I),
                              R
                      end
              end,
    Small = lazy_bin(3),
    {ok, HS} = wasm:load(Small),
    {{ok, [86]}, 11} = lowerings(Request(HS)),
    SHash = crypto:hash(sha256, Small),
    ?assertEqual([], generations(SHash)),
    ?assertMatch(#{}, shared(SHash, true)),
    ok = wasm:unload(HS),
    {Bin, Hash, Big, Want} = shared_module(),
    {ok, H} = wasm:load(Bin),
    {{ok, [Want]}, 2} = lowerings(Request(H)),
    ?assertMatch(#{Big := _}, generation(Hash, 1)),
    ?assertEqual(undefined, shared(Hash, true)),
    ok = wasm:unload(H).

%% A guest that is the only user of its instance, and lives for the node's
%% life as a database does, publishes what it lowered past the floor without
%% waiting for a destroy, and another instance of the module, in another
%% process, takes those bodies while the first still runs. Fails on a runtime
%% where only a destroy or a second process sharing one instance publishes.
a_lone_process_publishes_without_a_destroy(_Config) ->
    {Bin, Hash, Big, Want} = shared_module(),
    {ok, H} = wasm:load(Bin),
    Self = self(),
    A = spawn_link(fun() ->
                           {ok, I} = wasm:instantiate(H, #{}),
                           {ok, [Want]} = wasm:call(I, ~"go", [1]),
                           Self ! {ran, self()},
                           receive stop -> ok = wasm:destroy(I) end
                   end),
    receive {ran, A} -> ok after 60000 -> ct:fail(slow) end,
    ?assertMatch(#{Big := _}, generation(Hash, 1)),
    ?assertEqual(undefined, shared(Hash, true)),
    {{ok, [Want]}, 0} =
        lowerings(fun() ->
                          {ok, J} = wasm:instantiate(H, #{}),
                          R = wasm:call(J, ~"go", [1]),
                          ok = wasm:destroy(J),
                          R
                  end),
    A ! stop,
    ok = wasm:unload(H).

%% Only an instance of the module the cache holds, not built to be
%% captured, shares: a compiled module and a snapshotable instance called
%% from two processes each publish nothing.
inline_and_snapshotable_instances_publish_no_generation(_Config) ->
    {Bin, Hash, _Big, Want} = shared_module(),
    {ok, Inline} = wasm:compile(Bin),
    {ok, H} = wasm:load(Bin),
    [begin
         {ok, I} = wasm:instantiate(Mod, #{}, Opts),
         [{{ok, [Want]}, 2} = lowerings(fun() -> wasm:call(I, ~"go", [1]) end)
          || _ <- [1, 2]],
         ok = wasm:destroy(I)
     end || {Mod, Opts} <- [{Inline, #{}}, {H, #{snapshotable => true}}]],
    ?assertEqual([], generations(Hash)),
    ok = wasm:unload(H).

%% Eight processes lowering at once publish generations that run 1, 2, ...
%% with no number taken twice and no hole, and every call answers right.
racing_publishers_leave_contiguous_generations(_Config) ->
    {Bin, Hash, _Big, Want} = shared_module(),
    {ok, H} = wasm:load(Bin),
    {ok, I} = wasm:instantiate(H, #{}),
    {{ok, [Want]}, 2} = lowerings(fun() -> wasm:call(I, ~"go", [1]) end),
    Self = self(),
    Ps = [spawn_link(fun() ->
                             receive go -> ok end,
                             Self ! {self(), wasm:call(I, ~"go", [1])}
                     end) || _ <- lists:seq(1, 8)],
    [P ! go || P <- Ps],
    [{ok, [Want]} = receive {P, R} -> R after 60000 -> ct:fail(slow) end
     || P <- Ps],
    Ns = lists:sort([N || {_, _, _, N} <- generations(Hash)]),
    ?assertNotEqual([], Ns),
    ?assertEqual(lists:seq(1, length(Ns)), Ns),
    ok = wasm:destroy(I),
    ok = wasm:unload(H).

%% With every generation taken, a publisher stops and keeps its bodies, which
%% still run, and there is never one past the cap.
the_generation_cap_holds(_Config) ->
    {Bin, Hash, _Big, Want} = shared_module(),
    {ok, H} = wasm:load(Bin),
    Taken = [?SHARED_IR_GEN_KEY(Hash, true, N)
             || N <- lists:seq(1, ?SHARED_IR_GENERATIONS)],
    [persistent_term:put(K, #{999999 => []}) || K <- Taken],
    {ok, I} = wasm:instantiate(H, #{}),
    [{{ok, [Want]}, 2} = lowerings(fun() -> wasm:call(I, ~"go", [1]) end)
     || _ <- [1, 2, 3]],
    Past = ?SHARED_IR_GEN_KEY(Hash, true, ?SHARED_IR_GENERATIONS + 1),
    ?assertEqual(undefined, persistent_term:get(Past, undefined)),
    ok = wasm:destroy(I),
    ok = wasm:unload(H),
    [persistent_term:erase(K) || K <- Taken].

%% An instance can outlive its module's residency. A publisher that lands
%% after the eviction finds the module gone and takes its key back, so the
%% node holds nothing for a module nobody holds.
a_publish_after_eviction_erases_itself(_Config) ->
    {Bin, Hash, _Big, Want} = shared_module(),
    {ok, H} = wasm:load(Bin),
    {ok, I} = wasm:instantiate(H, #{}),
    {{ok, [Want]}, 2} = lowerings(fun() -> wasm:call(I, ~"go", [1]) end),
    ok = wasm:unload(H),
    wait_until(fun() -> holders(Bin) =:= absent end, 5000),
    1 = erlang:trace_pattern({persistent_term, put_new, 2}, true, [call_count]),
    {{ok, [Want]}, 2} = lowerings(fun() -> wasm:call(I, ~"go", [1]) end),
    {call_count, Puts} = erlang:trace_info({persistent_term, put_new, 2},
                                           call_count),
    1 = erlang:trace_pattern({persistent_term, put_new, 2}, false,
                             [call_count]),
    ?assert(Puts >= 1),
    ?assertEqual([], generations(Hash)),
    ok = wasm:destroy(I).

%% A later destroy adds what the published sets lack. The first request runs
%% only `small', so the first set holds that. The second process lowers the
%% larger body and publishes it as it goes; the smaller one it lowers after is
%% past the floor but under what it already published, so it waits, and the
%% destroy publishes it as a generation. A third process then lowers nothing.
%% Fails on a runtime whose destroy adds nothing once a first set exists.
a_later_destroy_adds_what_the_published_set_lacks(_Config) ->
    {Bin, Hash, {Large, Smaller}, {WantA, WantB}} = two_large_module(),
    {ok, H} = wasm:load(Bin),
    Call = fun(Names) ->
                   fun() ->
                           {ok, I} = wasm:instantiate(H, #{}),
                           Rs = [wasm:call(I, N, [1]) || N <- Names],
                           ok = wasm:destroy(I),
                           Rs
                   end
           end,
    {[{ok, [_]}], 2} = lowerings(Call([~"small"])),
    ?assertMatch(#{}, shared(Hash, true)),
    {[{ok, [WantA]}, {ok, [WantB]}], 4} = lowerings(Call([~"a", ~"b"])),
    ?assertMatch(#{Large := _}, generation(Hash, 1)),
    ?assertMatch(#{Smaller := _}, generation(Hash, 2)),
    {[{ok, [WantA]}, {ok, [WantB]}], 0} = lowerings(Call([~"a", ~"b"])),
    ok = wasm:unload(H).

%% A shared instance's bodies are in its generations, so its destroy leaves the
%% destroy-time set alone, and so does a later request that finds every body
%% it needs in them: it lowers nothing and has nothing to add.
a_shared_instance_leaves_the_destroy_map_alone(_Config) ->
    {Bin, Hash, _Big, Want} = shared_module(),
    {ok, H} = wasm:load(Bin),
    Self = self(),
    A = spawn_link(fun() ->
                           {ok, I} = wasm:instantiate(H, #{}),
                           {ok, [Want]} = wasm:call(I, ~"go", [1]),
                           Self ! {inst, I},
                           receive destroy -> ok end,
                           Self ! {destroyed, wasm:destroy(I)}
                   end),
    I = receive {inst, X} -> X after 60000 -> ct:fail(slow) end,
    {{ok, [Want]}, 0} = lowerings(fun() -> wasm:call(I, ~"go", [1]) end),
    A ! destroy,
    ok = receive {destroyed, D} -> D after 60000 -> ct:fail(slow) end,
    ?assertEqual(undefined, shared(Hash, true)),
    {{ok, [Want]}, 0} =
        lowerings(fun() ->
                          {ok, J} = wasm:instantiate(H, #{}),
                          R = wasm:call(J, ~"go", [1]),
                          ok = wasm:destroy(J),
                          R
                  end),
    ?assertEqual(undefined, shared(Hash, true)),
    ok = wasm:unload(H).

%% Published bodies are memory the cache's byte budget does not count, so
%% `stats/0' reports them: a planted generation adds its size, as
%% `erlang:external_size/1' counts it.
stats_count_published_bodies(_Config) ->
    #{ir_bytes := Before} = wasm_module_cache:stats(),
    Key = ?SHARED_IR_GEN_KEY(crypto:strong_rand_bytes(32), true, 1),
    Bodies = #{1 => lists:seq(1, 1000)},
    persistent_term:put(Key, Bodies),
    #{ir_bytes := After} = wasm_module_cache:stats(),
    persistent_term:erase(Key),
    ?assertEqual(erlang:external_size(Bodies), After - Before).

%% 300 small functions, over the deferral threshold, then one whose lowered
%% body is past the publishing floor, `go' calling it and `small' calling a
%% small one. Distinct bytes per call, so no case shares another's bodies.
shared_module() ->
    Ops = 100000,
    Small = [<<16#20, 0, 16#41, (wasm_asm:sleb(N))/binary, 16#6A, 16#0B>>
             || N <- lists:seq(0, 299)],
    Big = iolist_to_binary([<<16#20, 0>>,
                            lists:duplicate(Ops, <<16#41, 1, 16#6A>>),
                            <<16#0B>>]),
    Go = <<16#20, 0, 16#10, (wasm_asm:uleb(300))/binary, 16#0B>>,
    Little = <<16#20, 0, 16#10, 1, 16#0B>>,
    Name = integer_to_binary(erlang:unique_integer([positive])),
    Payload = <<(byte_size(Name)), Name/binary>>,
    Bin = iolist_to_binary(
            [wasm_asm:module(
               [wasm_asm:type_section([{[16#7F], [16#7F]}]),
                wasm_asm:func_section(lists:duplicate(303, 0)),
                wasm_asm:export_section([{~"go", 0, 301}, {~"small", 0, 302}]),
                wasm_asm:code_section(Small ++ [Big, Go, Little])]),
             0, byte_size(Payload), Payload]),
    {Bin, crypto:hash(sha256, Bin), 300, 1 + Ops}.

%% 300 small functions, then two whose bodies are both past the publishing
%% floor, the first larger: `a' calls the larger, `b' the smaller and `small'
%% a small one.
two_large_module() ->
    Large = 130000,
    Smaller = 100000,
    Small = [<<16#20, 0, 16#41, (wasm_asm:sleb(N))/binary, 16#6A, 16#0B>>
             || N <- lists:seq(0, 299)],
    Body = fun(Ops) ->
                   iolist_to_binary([<<16#20, 0>>,
                                     lists:duplicate(Ops, <<16#41, 1, 16#6A>>),
                                     <<16#0B>>])
           end,
    Calls = fun(F) -> <<16#20, 0, 16#10, (wasm_asm:uleb(F))/binary, 16#0B>> end,
    Name = integer_to_binary(erlang:unique_integer([positive])),
    Payload = <<(byte_size(Name)), Name/binary>>,
    Bin = iolist_to_binary(
            [wasm_asm:module(
               [wasm_asm:type_section([{[16#7F], [16#7F]}]),
                wasm_asm:func_section(lists:duplicate(305, 0)),
                wasm_asm:export_section([{~"a", 0, 302}, {~"b", 0, 303},
                                         {~"small", 0, 304}]),
                wasm_asm:code_section(Small ++ [Body(Large), Body(Smaller),
                                                Calls(300), Calls(301),
                                                Calls(1)])]),
             0, byte_size(Payload), Payload]),
    {Bin, crypto:hash(sha256, Bin), {300, 301}, {1 + Large, 1 + Smaller}}.

generation(Hash, N) ->
    persistent_term:get(?SHARED_IR_GEN_KEY(Hash, true, N), undefined).

generations(Hash) ->
    [K || {{wasm_ir_shared, H, _, _} = K, _} <- persistent_term:get(),
          H =:= Hash].

heap_words() ->
    true = erlang:garbage_collect(),
    {total_heap_size, W} = process_info(self(), total_heap_size),
    W.

%%% ------------------------------------------------------ shared helpers ---

%% 300 functions, over the deferral threshold, function N computing
%% `x + K + N'; `go' calls functions 1 to 10, so `go(1)' is `56 + 10 * K'.
%% `K' makes two modules of the same shape run different code, and the custom
%% section makes every call distinct bytes, so no case inherits another's
%% residency.
lazy_bin(K) ->
    Fns = [<<16#20, 0, 16#41, (wasm_asm:sleb(K + N))/binary, 16#6A,
             16#0B>> || N <- lists:seq(0, 299)],
    Go = iolist_to_binary([<<16#20, 0>>,
                           [<<16#10, (wasm_asm:uleb(N))/binary>>
                            || N <- lists:seq(1, 10)],
                           <<16#0B>>]),
    Name = integer_to_binary(erlang:unique_integer([positive])),
    Payload = <<(byte_size(Name)), Name/binary>>,
    iolist_to_binary(
      [wasm_asm:module(
         [wasm_asm:type_section([{[16#7F], [16#7F]}]),
          wasm_asm:func_section(lists:duplicate(301, 0)),
          wasm_asm:export_section([{~"go", 0, 300}]),
          wasm_asm:code_section(Fns ++ [Go])]),
       0, byte_size(Payload), Payload]).

%% One request: an instance, a call and a destroy, in the calling process.
request(Mod, Opts) ->
    {ok, I} = wasm:instantiate(Mod, #{}, Opts),
    {ok, [R]} = wasm:call(I, ~"go", [1]),
    Ran = wasm_instance:executed(I),
    ok = wasm:destroy(I),
    {R, Ran}.

%% Runs `F' in a fresh process and counts the bodies it lowered, by tracing
%% `wasm_instance:lower/2', the one place a body becomes IR.
lowerings(F) ->
    Self = self(),
    P = spawn(fun() -> receive go -> Self ! {self(), F()} end end),
    _ = erlang:trace_pattern({wasm_instance, lower, 2}, true, [local]),
    1 = erlang:trace(P, true, [call]),
    P ! go,
    R = receive {P, X} -> X after 60000 -> ct:fail(slow) end,
    _ = erlang:trace_pattern({wasm_instance, lower, 2}, false, [local]),
    {R, drain([{trace, P, call, {wasm_instance, lower, '_'}}], [P])}.

%% Counts the trace messages matching one of `Patterns', after making sure
%% everything the traced processes sent has arrived.
drain(Patterns, Ps) ->
    [begin
         Ref = erlang:trace_delivered(P),
         receive {trace_delivered, P, Ref} -> ok
         after 5000 -> ct:fail(undelivered)
         end
     end || P <- Ps],
    drain_count(Patterns, 0).

drain_count(Patterns, N) ->
    receive
        {trace, _, call, {M, F, _}} = Msg ->
            case lists:any(fun({trace, P, call, {PM, PF, '_'}}) ->
                                   element(2, Msg) =:= P andalso PM =:= M
                                       andalso PF =:= F
                           end, Patterns) of
                true -> drain_count(Patterns, N + 1);
                false -> drain_count(Patterns, N)
            end
    after 0 ->
        N
    end.

shared(Hash, Fuse) ->
    persistent_term:get({wasm_ir_shared, Hash, Fuse}, undefined).

ir_claims() ->
    State = sys:get_state(wasm_module_cache),
    element(tuple_size(State), State).

%% `claims/1' answers each module a process holds and how many times, which
%% is what a short-lived loader needs to hand them to the process that
%% outlives it: claimed for the survivor first, so the module is never
%% unclaimed in between, and still resident once the loader is gone.
claims_name_what_a_process_holds_and_hand_over(Config) ->
    A = unique(?config(small, Config)),
    B = unique(?config(small, Config)),
    Self = self(),
    {Loader, Mon} =
        spawn_monitor(
          fun() ->
                  {ok, HA} = wasm:load(A),
                  {ok, HA} = wasm:load(A),
                  {ok, HB} = wasm:load(B),
                  {ok, Held} = wasm_module_cache:claims(self()),
                  [ok = wasm_module_cache:claim_for(H, Self)
                   || {H, N} <- Held, _ <- lists:seq(1, N)],
                  Self ! {held, self(), lists:sort(Held), HA, HB}
          end),
    {Held, HA, HB} = receive {held, Loader, Hs, X, Y} -> {Hs, X, Y} end,
    ?assertEqual(lists:sort([{HA, 2}, {HB, 1}]), Held),
    receive {'DOWN', Mon, process, Loader, _} -> ok end,
    wait_until(fun() -> holders(A) =:= 2 andalso holders(B) =:= 1 end, 5000),
    {ok, Mine} = wasm_module_cache:claims(self()),
    ?assertEqual(Held, lists:sort(Mine)),
    {ok, Gone} = wasm_module_cache:claims(Loader),
    ?assertEqual([], Gone),
    ?assertMatch({ok, _}, wasm_module_cache:get(HA)),
    [ok = wasm_module_cache:unclaim_for(H, self())
     || {H, N} <- Mine, _ <- lists:seq(1, N)],
    ?assertEqual({ok, []}, wasm_module_cache:claims(self())),
    ?assertEqual({absent, absent}, {holders(A), holders(B)}).
