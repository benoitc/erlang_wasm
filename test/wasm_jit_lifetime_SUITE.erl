%% @doc What the compiled tier does when things go wrong around it.
%%
%% Compilation runs on a process nobody waits for, owns a slot reservation while
%% it does, and publishes code that other processes then call. Every one of
%% those is a lifetime that can end early: the compiler can be killed, the
%% instance can be destroyed underneath it, the caller can be killed while it is
%% inside generated code, and the sixteen slots can all be taken.
%%
%% None of that may lose a slot, run somebody else's code, or answer wrongly.
%% Interpreting is always available and is the correct answer to every failure
%% here, which is what makes the property testable at all: the *answers* must be
%% identical whatever happened to the machinery.
%%
%% This is the gate item `test/audit/PERF.md` lists as unmet before the tier
%% could reasonably be on by default.
-module(wasm_jit_lifetime_SUITE).

-compile([export_all, nowarn_export_all]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").
-include_lib("wasm/include/wasm.hrl").
-include_lib("wasm/include/wasm_exec.hrl").
-include_lib("kernel/include/file.hrl").

-define(TMP, "/tmp").

all() ->
    [compiled_is_counted_before_the_code_is_published,
     killing_the_compiler_takes_the_otp_compiler_with_it,
     a_compiler_killed_mid_flight_leaves_no_slot_behind,
     destroying_the_instance_while_it_compiles_is_harmless,
     a_caller_killed_inside_generated_code_leaves_the_slot_usable,
     every_slot_pinned_by_a_leaked_lease_still_recovers,
     a_killed_compiler_lets_its_instance_ask_again,
     the_compiler_is_supervised,
     a_stale_temp_file_in_the_cache_is_swept,
     a_cached_artifact_is_used_instead_of_compiling_again,
     a_module_without_a_content_hash_is_never_cached,
     many_processes_compiling_at_once_all_answer_the_same,
     more_modules_than_slots_still_all_answer,
     hashed_modules_contending_for_slots_all_answer,
     a_metered_invocation_never_reaches_generated_code,
     destroying_an_instance_gives_its_slot_lease_back,
     more_small_modules_than_general_slots_all_stay_compiled,
     a_module_too_large_for_the_small_slots_takes_a_general_one,
     a_module_whose_slot_was_taken_compiles_again,
     a_caller_that_never_destroys_keeps_a_bounded_entry_cache,
     a_module_split_across_shards_answers_the_same,
     a_group_is_never_taken_while_a_call_is_inside_it,
     a_group_a_killed_caller_was_inside_is_never_repaired,
     a_call_between_units_allocates_what_a_call_inside_one_does,
     every_tier_bounds_recursion_at_the_same_depth,
     a_per_call_max_depth_is_honoured_by_a_compiled_module,
     a_crossing_does_not_roll_back_host_calls,
     cross_instance_recursion_is_bounded,
     a_compiled_crossing_resolves_the_table_once,
     a_call_into_another_instance_enters_its_compiled_code,
     a_compiled_crossing_keeps_max_depth,
     a_crossing_adopts_a_preloaded_unit,
     a_module_only_called_through_a_table_gets_compiled,
     a_crossing_asks_once_while_no_slot_is_free,
     a_large_module_is_never_asked_for_from_a_crossing,
     compile_after_zero_compiles_a_small_module_when_it_is_created,
     a_module_without_an_identity_never_runs_compiled_code,
     a_crossing_without_a_budget_starts_where_it_is_told,
     a_fresh_instance_adopts_resident_code_on_its_first_call,
     a_group_writable_cache_directory_is_refused,
     a_cache_directory_owned_by_another_user_is_refused,
     a_symlinked_cache_directory_is_refused,
     a_symlinked_ancestor_is_refused,
     a_group_writable_ancestor_is_refused,
     an_ancestor_owned_by_another_user_is_refused,
     a_relative_cache_directory_is_refused,
     a_missing_cache_directory_is_created_private,
     an_entry_that_is_not_a_regular_file_is_refused,
     a_tampered_entry_is_a_miss,
     a_truncated_entry_is_a_miss,
     a_refused_path_does_not_decide_the_next_one,
     a_malformed_cache_directory_is_a_miss,
     a_refused_directory_warns_once_per_path,
     concurrent_first_use_initialises_once,
     storing_into_a_refused_directory_writes_nothing,
     purging_a_refused_directory_deletes_nothing,
     a_refused_directory_does_not_stop_the_node_compiling,
     a_profile_sets_what_you_did_not,
     an_unknown_profile_is_a_value_not_a_crash,
     both_engines_answer_the_same_bad_arguments].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(wasm),
    Config.

end_per_suite(_) -> ok.

init_per_testcase(_, Config) -> wasm_test_slots:reset(), Config.
end_per_testcase(_, _) -> wasm_test_slots:reset(), ok.

%%% --------------------------------------------------------------- cases ---

%% The hole nothing in this repo has ever tested, and it is not ours: OTP's
%% `compile:forms/2` spawns its worker with `spawn_monitor/1`, which monitors
%% and does *not* link. So a compiler killed by `wasm_jit_sup`'s `brutal_kill`,
%% or by `application:stop(wasm)`, leaves the OTP compiler running to completion
%% holding its own copy of the forms, with nothing in the tree able to see or
%% stop it.
%%
%% On the parent commit step 2 finds OTP's child and step 4 times out, because
%% that child compiles to completion whatever happens to the process that asked
%% for it. The anti-vacuity guard is step 2: if no compiler is ever caught, the
%% case has proved nothing and says so instead of passing.
-define(ORPHAN_MS, 8000).
-define(COMPILE_MS, 40000).

killing_the_compiler_takes_the_otp_compiler_with_it(_) ->
    wasm_jit:reset_counts(),
    %% Big enough that the compile is seconds rather than milliseconds, so
    %% there is a window in which to catch and kill it.
    M = big_module(2000),
    {ok, I} = wasm:instantiate(M, #{}, #{compile => true, compile_after => 1,
                                         compile_whole => true}),
    ?assertEqual({ok, [11]}, wasm:call(I, ~"f", [10])),
    Started = erlang:monotonic_time(millisecond),
    %% Caught once, by identity, and then asked only whether it is alive.
    %%
    %% Asking "is any process currently inside the compiler" twice does not
    %% work, and the way it fails is a false pass: the test is a sample of a
    %% stacktrace against a handful of module names, and a compiler moves
    %% between passes constantly. The first draft found the orphan, killed
    %% nothing that mattered, sampled again one millisecond later while that
    %% same live process happened to be inside a pass the list does not name,
    %% and concluded it had gone. `is_process_alive/1` has no such gap.
    Pid = catch_orphan(erlang:monotonic_time(millisecond) + 30000),
    Waited = erlang:monotonic_time(millisecond) - Started,
    ok = kill_compilers(),
    ?assertEqual(ok, until(fun () -> not is_process_alive(Pid) end, ?ORPHAN_MS),
                 "a killed compiler left the OTP compiler running"),
    %% Both guards against a vacuous pass, and the second one is the one that
    %% caught this case cheating. The compiler is killed a second or two in and
    %% this module needs about forty, so an orphan is still working long after
    %% the window closes. Sized at 600 functions it needed eleven seconds
    %% against a ten second window, and the case passed on the parent commit by
    %% letting the orphan finish rather than by anything killing it.
    ?assert(Waited < 25000),
    Total = erlang:monotonic_time(millisecond) - Started,
    ?assert(Total < ?COMPILE_MS div 2),
    ok = wasm:destroy(I).

%% The first process found inside the OTP compiler that is not one of ours.
%% Fails rather than returns when there is none, because a case that never
%% caught a compiler has proved nothing.
catch_orphan(Deadline) ->
    case otp_compilers() of
        [Pid | _] -> Pid;
        [] ->
            case erlang:monotonic_time(millisecond) < Deadline of
                true -> timer:sleep(20), catch_orphan(Deadline);
                false -> ct:fail("no OTP compiler ever ran, so this case "
                                 "proved nothing")
            end
    end.

%% `f` plus N-1 more, each with a body long enough that compiling all of them
%% takes seconds.
big_module(N) ->
    Wat = iolist_to_binary(
            ["(module (func (export \"f\") (param i32) (result i32)
                local.get 0 i32.const 1 i32.add)",
             [["(func (param i32) (result i32) local.get 0",
               [" i32.const 1 i32.add" || _ <- lists:seq(1, 40)], ")"]
              || _ <- lists:seq(2, N)],
             ")"]),
    {ok, P} = wasm_wat:module(Wat),
    {ok, Mod} = wasm_validate:module(P),
    Mod.


a_compiler_killed_mid_flight_leaves_no_slot_behind(_) ->
    %% The reservation is owned by the process doing the work precisely so that
    %% this is true. Killing it must return the slot, not strand it: sixteen
    %% stranded slots and the tier is off for the life of the node.
    M = build(loop_wat()),
    ?assertEqual(length(wasm_code_slots:slots()), reusable_slots()),
    [begin
         {ok, I} = wasm:instantiate(M, #{}, opts()),
         {ok, _} = wasm:call(I, ~"f", [10]),
         %% The compiler is whatever process is holding a slot loading. Kill it
         %% while it is in there.
         kill_compilers(),
         ok = wasm:destroy(I)
     end || _ <- lists:seq(1, 8)],
    %% No slot may be left reserved by a process that no longer exists. Not
    %% immediately: the owner's DOWN has to be seen. A slot that reached
    %% `resident` before the kill landed is a success and not a leak, which is
    %% why this counts stuck reservations rather than free slots.
    ?assertEqual(ok, until(fun() -> loading_slots() =:= 0 end, 5000),
                 "a killed compiler left its slot reserved"),
    %% And the module still answers, through whichever path is left.
    {ok, J} = wasm:instantiate(M, #{}, opts()),
    ?assertEqual({ok, [55]}, wasm:call(J, ~"f", [10])),
    ok = wasm:destroy(J).

destroying_the_instance_while_it_compiles_is_harmless(_) ->
    %% The compiler holds the instance in a closure, so destroying it does not
    %% take the term away, but it does release the memories and tables the
    %% instance held. Generating reads only the immutable half, so this must
    %% finish or fail cleanly rather than crash the compiler and strand a slot.
    M = build(loop_wat()),
    Before = free_slots(),
    [begin
         {ok, I} = wasm:instantiate(M, #{}, opts()),
         {ok, _} = wasm:call(I, ~"f", [10]),
         ok = wasm:destroy(I)
     end || _ <- lists:seq(1, 4)],
    ?assertEqual(ok, until(fun() -> free_slots() >= Before - 1 end, 10000)),
    {ok, J} = wasm:instantiate(M, #{}, opts()),
    ?assertEqual({ok, [55]}, wasm:call(J, ~"f", [10])),
    ok = wasm:destroy(J).

a_caller_killed_inside_generated_code_leaves_the_slot_usable(_) ->
    %% A call lease is taken around every entry into generated code and given
    %% back in an `after`. A process killed while it holds one must not leave
    %% the slot pinned for ever, or the module can never be replaced.
    %%
    %% This is also the answer to cancellation on this runtime: an embedder
    %% running something untrusted kills the process, which BEAM makes safe, and
    %% that is why compiled code does not need an interruption check on its
    %% back edges.
    M = build(loop_wat()),
    {ok, I} = wasm:instantiate(M, #{}, opts()),
    {ok, _} = wasm:call(I, ~"f", [10]),
    ok = wasm_jit:await(I, 30000),
    Slot = wasm_instance:code_slot(I),
    ?assertNotEqual(undefined, Slot),
    Mod = wasm_code_slots:slot_module(Slot),

    %% Long enough that the kill lands while it is inside.
    [begin
         P = spawn(fun() -> _ = wasm:call(I, ~"f", [200000000]) end),
         timer:sleep(20),
         true = exit(P, kill),
         ok
     end || _ <- lists:seq(1, 5)],
    %% The lease counter does *not* come back: `release_call/1` runs in an
    %% `after`, and an `after` does not run for an untrappable kill. That is the
    %% leak, and the property that matters is that it cannot pin the slot: the
    %% next module must still be able to take it, because `code:soft_purge/1`
    %% is asked whenever the counter disagrees with reality.
    ?assert(wasm_code_slots:calls_in(Mod) > 0),
    ?assertEqual({ok, [55]}, wasm:call(I, ~"f", [10])),
    ok = wasm:destroy(I).

every_slot_pinned_by_a_leaked_lease_still_recovers(_) ->
    %% A call lease is given back in an `after`, and an `after` does not run
    %% when a process is killed untrappably. `exit(Pid, kill)` is how an
    %% embedder stops a runaway invocation on this runtime, so leaked leases are
    %% ordinary rather than a caller bug, and every one of them used to pin a
    %% slot for the life of the node.
    %%
    %% What makes reclaiming them safe is that the counter no longer carries
    %% correctness: generated code checks the slot generation it was built for
    %% against the one its caller was promised, which is atomic with the call in
    %% a way no lease can be. So a stuck counter can be repaired from
    %% `code:soft_purge/1`, and a caller that loses the race is told `stale` by
    %% the callee and interprets.
    %%
    %% One pinned slot proves nothing, because the next module simply takes a
    %% different one: the failure is when *every* slot is pinned. A module built
    %% from text takes a fresh identity every time it is validated, so sixteen
    %% builds of the same source are sixteen modules and fill sixteen slots.
    N = length(wasm_code_slots:slots()),
    Is = [begin
              M = build(loop_wat()),
              {ok, I} = wasm:instantiate(M, #{}, opts()),
              {ok, _} = wasm:call(I, ~"f", [10]),
              ok = wasm_jit:await(I, 60000),
              %% Leak a call lease: killed untrappably, so the `after` that
              %% would give it back never runs.
              P = spawn(fun() -> _ = wasm:call(I, ~"f", [200000000]) end),
              timer:sleep(20),
              true = exit(P, kill),
              I
          end || _ <- lists:seq(1, N)],
    Pinned = [wasm_code_slots:calls_in(Nm) || Nm <- wasm_code_slots:slots()],
    ct:log("call counters after ~p killed callers: ~p", [N, Pinned]),
    ?assert(lists:sum(Pinned) > 0, "no lease was actually leaked"),
    [ok = wasm:destroy(I) || I <- Is],

    %% Every slot now holds a counter nobody will ever give back. A further
    %% module must still compile.
    Other = build(loop_wat()),
    {ok, J} = wasm:instantiate(Other, #{}, opts()),
    {ok, [55]} = wasm:call(J, ~"f", [10]),
    ?assertEqual(ok, wasm_jit:await(J, 60000),
                 "leaked call leases pinned every slot for good"),
    ?assertEqual({ok, [55]}, wasm:call(J, ~"f", [10])),
    ok = wasm:destroy(J).

a_killed_compiler_lets_its_instance_ask_again(_) ->
    %% The leak this exists for. An instance records that it has asked for a
    %% compile so that every hot call during the tens of seconds it takes does
    %% not ask again, and each ask copies the instance to the process that will
    %% do the work.
    %%
    %% That record used to be a flag given back only on the `error` *return*, so
    %% a compiler that crashed or was killed left it set and the instance was
    %% never compiled again for the life of the node, with nothing to see. It is
    %% a time now, and a time expires.
    M = build(loop_wat()),
    {ok, I} = wasm:instantiate(M, #{}, opts()),
    {ok, _} = wasm:call(I, ~"f", [10]),
    %% Kill whoever is compiling, before it can publish.
    kill_compilers(),
    ?assertEqual(ok, until(fun() -> loading_slots() =:= 0 end, 5000)),

    %% Inside the window a second ask is refused, which is what stops every hot
    %% call copying the instance while a compile is genuinely in flight.
    ?assertNot(wasm_instance:ask_compile(I)),

    %% And once the window passes, asking is possible again. This is the whole
    %% property: with the record kept as a flag rather than a time, a compiler
    %% that was killed left it set and this instance could never be compiled
    %% again for the life of the node.
    ok = application:set_env(wasm, compile_retry_seconds, 0),
    try
        ?assert(wasm_instance:ask_compile(I),
                "a killed compiler left this instance unable to ask again")
    after
        ok = application:unset_env(wasm, compile_retry_seconds)
    end,
    ok = wasm:destroy(I).

the_compiler_is_supervised(_) ->
    %% A process nothing can see is a process nothing can stop, bound or count.
    %% Compiling used to be a bare `spawn/1`: invisible to the tree, outliving
    %% `application:stop(wasm)`, and unbounded.
    %% Under `wasm_code_sup` rather than the root: the slot manager and the
    %% compilers that reserve slots from it share one subsystem, and one
    %% restart budget, on purpose. See `wasm_sup`.
    ?assertMatch({wasm_code_sup, _, supervisor, _},
                 lists:keyfind(wasm_code_sup, 1,
                               supervisor:which_children(wasm_sup))),
    ?assertMatch({wasm_jit_sup, _, supervisor, _},
                 lists:keyfind(wasm_jit_sup, 1,
                               supervisor:which_children(wasm_code_sup))),
    %% Started empty and told what to compile afterwards, so the instance is
    %% copied to the child and not through the supervisor as well.
    {ok, Pid} = supervisor:start_child(wasm_jit_sup, []),
    ?assert(is_process_alive(Pid)),
    ?assertEqual(1, proplists:get_value(workers,
                                        supervisor:count_children(wasm_jit_sup))),
    exit(Pid, kill),
    ?assertEqual(ok, until(fun() ->
        proplists:get_value(workers, supervisor:count_children(wasm_jit_sup)) =:= 0
    end, 5000), "a killed compiler was not reaped").

a_cached_artifact_is_used_instead_of_compiling_again(_) ->
    %% What the cache is for: a node that has compiled a module once does not
    %% pay for it again, here or after a restart.
    %%
    %% A restart is simulated by throwing the slots away, which is what a fresh
    %% node has: no resident code and no memory of having compiled anything. The
    %% cache is on disk and survives that, which is the whole point.
    Dir = cache_dir("codecache"),
    ok = application:set_env(wasm, code_cache_dir, Dir),
    ok = wasm_code_cache:purge(),
    try
        %% A fixture, because the cache only keys on a content hash and a module
        %% built from text takes a fresh `reference()` on every validation. This
        %% project decodes wasm and never writes it, so bytes have to come from
        %% a file.
        Bin = fixture(["seeds", "fac.wasm"]),
        Compile = fun() ->
            {ok, M} = wasm:compile(Bin, #{identity => {sha256, crypto:hash(sha256, Bin)}}),
            {ok, I} = wasm:instantiate(M, #{}, opts()),
            {ok, [120]} = wasm:call(I, ~"fac-rec", [5]),
            ok = wasm_jit:await(I, 60000),
            %% Again, after waiting: the call that makes a module hot always
            %% interprets, because the compiler has not finished yet. That is
            %% the design, and it is why this has to call twice to see compiled
            %% code run at all.
            {ok, [120]} = wasm:call(I, ~"fac-rec", [5]),
            ok = wasm:destroy(I)
        end,
        ok = wasm_jit:reset_counts(),
        Compile(),
        ?assertEqual(0, maps:get(cached, wasm_jit:counts()),
                     "the first compilation cannot have come from the cache"),

        %% The restart.
        wasm_test_slots:reset(),
        ok = wasm_jit:reset_counts(),
        Compile(),
        ?assertEqual(1, maps:get(cached, wasm_jit:counts()),
                     "the second compilation did not use the cached artifact"),
        %% And it is real code, not a file that merely loaded.
        ?assert(maps:get(entered, wasm_jit:counts()) > 0)
    after
        ok = wasm_code_cache:purge(),
        ok = application:unset_env(wasm, code_cache_dir)
    end.

a_stale_temp_file_in_the_cache_is_swept(_) ->
    %% `store/2` writes to a temporary name and renames, and a node killed
    %% between the two leaves the temp behind. Named `X.beam.<n>` it was
    %% invisible to both the sweep and the size cap: `*.beam` does not match it,
    %% so it accumulated for ever and counted for nothing.
    Dir = cache_dir("codecache3"),
    ok = application:set_env(wasm, code_cache_dir, Dir),
    ok = wasm_code_cache:purge(),
    try
        Old = filename:join(Dir, "999999.tmp"),
        ok = file:write_file(Old, <<"half written">>),
        %% Backdate it past the sweep's hour.
        Then = calendar:gregorian_seconds_to_datetime(
                 calendar:datetime_to_gregorian_seconds(calendar:local_time())
                 - 7200),
        ok = file:change_time(Old, Then),
        %% Any store sweeps.
        ok = wasm_code_cache:store(crypto:hash(sha256, <<"k">>), <<"artifact">>),
        ?assertEqual(false, filelib:is_regular(Old),
                     "a stale temp survived a store"),
        %% And purging takes the temps as well as the entries.
        ok = file:write_file(Old, <<"again">>),
        ok = wasm_code_cache:purge(),
        ?assertEqual([], filelib:wildcard(filename:join(Dir, "*")))
    after
        ok = wasm_code_cache:purge(),
        ok = application:unset_env(wasm, code_cache_dir)
    end.

a_module_without_a_content_hash_is_never_cached(_) ->
    %% Text modules take a fresh identity on every validation, so caching them
    %% would fill the cache with entries nothing can ever hit.
    Dir = cache_dir("codecache2"),
    ok = application:set_env(wasm, code_cache_dir, Dir),
    ok = wasm_code_cache:purge(),
    try
        ?assertEqual(undefined,
                     wasm_code_cache:key(make_ref(), 1, wasm_code_0, full, [1], x)),
        M = build(loop_wat()),
        {ok, I} = wasm:instantiate(M, #{}, opts()),
        {ok, [55]} = wasm:call(I, ~"f", [10]),
        ok = wasm_jit:await(I, 60000),
        ok = wasm:destroy(I),
        ?assertEqual([], filelib:wildcard(filename:join(Dir, "*.beam")))
    after
        ok = wasm_code_cache:purge(),
        ok = application:unset_env(wasm, code_cache_dir)
    end.

many_processes_compiling_at_once_all_answer_the_same(_) ->
    %% Two processes can reach a hot call together, and both may ask. Only one
    %% may publish, and every one of them must answer the same thing whether it
    %% ended up interpreting or not.
    M = build(loop_wat()),
    Args = [0, 1, 10, 100],
    Want = [begin {ok, R} = call_fresh(M, #{}, A), R end || A <- Args],
    Self = self(),
    Ps = [spawn_monitor(
            fun() ->
                Got = [begin {ok, R} = call_fresh(M, opts(), A), R end || A <- Args],
                Self ! {self(), Got}
            end) || _ <- lists:seq(1, 24)],
    [receive
         {P, Got} -> ?assertEqual(Want, Got), demonitor(Mon, [flush]);
         {'DOWN', Mon, process, P, Why} -> ct:fail({worker_died, Why})
     after 60000 -> ct:fail(timeout)
     end || {P, Mon} <- Ps],
    ok.

%% The same contention, for modules identified by a content hash.
%%
%% Those take a different entry: their stamp is the hash and does not depend on
%% the slot generation, so the lease skips the row lookup that says which key a
%% slot holds. What stops one of them running another's code is the stamp check
%% inside generated code, and nothing else. Every module here answers a
%% different number, so borrowing a neighbour's code is visible in the result.
%%
%% `more_modules_than_slots_still_all_answer' cannot cover this: it builds from
%% text, and a text module takes a fresh `reference()` and the generational
%% entry.
hashed_modules_contending_for_slots_all_answer(_) ->
    Ms = [hashed(N) || N <- lists:seq(1, 24)],
    Want = [{ok, [N + 7]} || N <- lists:seq(1, 24)],
    %% Twice per instance, because compiling happens on the way out of the first
    %% call: it is the second that can run compiled. Calling once per instance
    %% and throwing it away, which is what the case above does, never enters
    %% generated code at all.
    Run = fun() ->
              [begin
                   %% Synchronously, so the second call really is after the
                   %% compile rather than racing it. `opts/0` compiles in the
                   %% background, which is right everywhere else and useless
                   %% here.
                   Sync = (opts())#{compile_sync => true},
                   {ok, I} = wasm:instantiate(M, #{}, Sync),
                   _ = wasm:call(I, ~"f", [7]),
                   R = wasm:call(I, ~"f", [7]),
                   ok = wasm:destroy(I),
                   R
               end || M <- Ms]
          end,
    ?assertEqual(Want, Run()),
    ok = wasm_jit:reset_counts(),
    %% Again, with every slot now holding somebody's code.
    ?assertEqual(Want, Run()),
    %% And they really ran compiled. Every refusal in this design falls back to
    %% the interpreter, which answers correctly, so the results above are
    %% equally consistent with nothing having been entered at all: a stamp that
    %% never matched would pass the assertions and prove nothing.
    #{entered := Entered} = wasm_jit:counts(),
    ?assert(Entered > 0),
    wasm_test_slots:reset().

more_modules_than_slots_still_all_answer(_) ->
    %% There are sixteen slots. The seventeenth module gets `no_slot` and
    %% interprets, which is a correct answer and not a failure, and it must not
    %% wedge anything for the ones that did get a slot.
    Ms = [build(numbered_wat(N)) || N <- lists:seq(1, 24)],
    Want = [{ok, [N + 7]} || N <- lists:seq(1, 24)],
    Got = [begin
               {ok, I} = wasm:instantiate(M, #{}, opts()),
               R = wasm:call(I, ~"f", [7]),
               ok = wasm:destroy(I),
               R
           end || M <- Ms],
    ?assertEqual(Want, Got),
    %% Ask them all again, now that the slots are contended.
    Got2 = [begin
                {ok, I} = wasm:instantiate(M, #{}, opts()),
                R = wasm:call(I, ~"f", [7]),
                ok = wasm:destroy(I),
                R
            end || M <- Ms],
    ?assertEqual(Want, Got2).

a_metered_invocation_never_reaches_generated_code(_) ->
    %% Fuel is charged at every loop back edge, and charging it round a compiled
    %% loop gives back what compiling it bought, so a metered invocation is
    %% interpreted outright. That is a deliberate refusal and it has to hold
    %% even for an instance whose module is already compiled and adopted, or a
    %% caller that asked for a fuel limit would silently not get one.
    M = build(loop_wat()),
    {ok, I} = wasm:instantiate(M, #{}, opts()),
    {ok, _} = wasm:call(I, ~"f", [10]),
    ok = wasm_jit:await(I, 30000),
    ?assertNotEqual(undefined, wasm_instance:code_slot(I)),

    ok = wasm_jit:reset_counts(),
    {ok, [55]} = wasm:call(I, ~"f", [10], #{fuel => 1000000}),
    ?assertEqual(0, maps:get(entered, wasm_jit:counts())),
    %% And the limit is real: a loop that needs more fuel than it has traps.
    ?assertMatch({error, #{kind := out_of_fuel}},
                 wasm:call(I, ~"f", [1000000], #{fuel => 5000})),
    %% With no limit it is compiled again, so the refusal is per invocation and
    %% not a permanent downgrade.
    ok = wasm_jit:reset_counts(),
    {ok, [55]} = wasm:call(I, ~"f", [10]),
    ?assert(maps:get(entered, wasm_jit:counts()) > 0),
    ok = wasm:destroy(I).

destroying_an_instance_gives_its_slot_lease_back(_) ->
    %% Compiling takes an instance lease on the slot, and it is the *instance*
    %% that owns it, so `wasm:destroy/1' has to hand it back. It did not: the
    %% lease was released only when the owning process died, and a long-lived
    %% process serving many distinct modules therefore pinned slots one by one
    %% until the tier was off for good.
    %%
    %% Distinct hashed modules, because two instances of one module share a
    %% slot and would hide the accumulation behind a single lease.
    ?assertEqual(0, instance_leases()),
    N = length(wasm_code_slots:slots()) + 4,
    [begin
         M = hashed(I),
         {ok, Inst} = wasm:instantiate(M, #{}, sync_opts()),
         {ok, _} = wasm:call(Inst, ~"f", [1]),
         ok = wasm:destroy(Inst)
     end || I <- lists:seq(1, N)],
    ?assertEqual(ok, until(fun() -> instance_leases() =:= 0 end, 5000),
                 "destroy left an instance lease on a code slot"),
    %% And the pool is usable afterwards, which is the consequence that matters:
    %% with the leases stranded there was no free slot left and every later
    %% module interpreted for the life of the node.
    ?assertEqual(length(wasm_code_slots:slots()), reusable_slots()),
    {ok, J} = wasm:instantiate(hashed(50), #{}, sync_opts()),
    ?assertEqual({ok, [51]}, wasm:call(J, ~"f", [1])),
    ok = wasm:destroy(J).

%% A guest JIT keeps dozens of small modules compiled at once. With sixteen
%% slots for everything, each new one compiled took the slot of one nobody was
%% running at that moment, and that one ran interpreted from then on. Small
%% modules have slots of their own.
more_small_modules_than_general_slots_all_stay_compiled(_) ->
    wasm_test_slots:reset(),
    N = 2 * wasm_code_slots:general() + 8,
    Is = [begin
              {ok, I} = wasm:instantiate(hashed(K), #{},
                                         #{compile => true, compile_after => 0}),
              ok = wasm_jit:await(I, 30000),
              I
          end || K <- lists:seq(1, N)],
    ?assertEqual(lists:duplicate(N, 1),
                 [element(2, counting_entries(I, ~"f", [1], #{})) || I <- Is]),
    [ok = wasm:destroy(I) || I <- Is],
    wasm_test_slots:reset().

%% The small slots hold small code only, so that what they can hold together is
%% bounded; a larger module takes a general slot as before.
a_module_too_large_for_the_small_slots_takes_a_general_one(_) ->
    wasm_test_slots:reset(),
    General = wasm_code_slots:general(),
    {ok, S} = wasm:instantiate(hashed(3), #{},
                               #{compile => true, compile_after => 0}),
    ok = wasm_jit:await(S, 30000),
    ?assert(wasm_instance:code_slot(S) > General),
    {ok, L} = wasm:instantiate(build(many_functions_wat()), #{},
                               #{compile => true, compile_after => 1,
                                 compile_sync => true, compile_shards => 1}),
    {ok, [2]} = wasm:call(L, ~"f", [1]),
    ?assertMatch(Slot when is_integer(Slot) andalso Slot =< General,
                 wasm_instance:code_slot(L)),
    ok = wasm:destroy(S),
    ok = wasm:destroy(L),
    wasm_test_slots:reset().

%% A slot whose code nobody is running can be given to another module. The
%% instance kept the slot it remembered and ran interpreted for good; it now
%% forgets it and compiles again.
a_module_whose_slot_was_taken_compiles_again(_) ->
    wasm_test_slots:reset(),
    ok = application:set_env(wasm, compile_retry_seconds, 0),
    try
        {ok, I} = wasm:instantiate(hashed(7), #{},
                                   #{compile => true, compile_after => 1}),
        {ok, [8]} = wasm:call(I, ~"f", [1]),
        ok = wasm_jit:await(I, 30000),
        Slot = wasm_instance:code_slot(I),
        ?assertMatch({{ok, [9]}, 1}, counting_entries(I, ~"f", [2], #{})),
        %% Another module's code in that slot, as a compile that needed one
        %% would put there.
        {compile, Mod, Token} =
            wasm_code_slots:claim_slot(someone_else, Slot, {manual, t}, self()),
        ok = load_elsewhere(Mod),
        ok = wasm_code_slots:publish(Token),
        ?assertMatch({{ok, [10]}, 0}, counting_entries(I, ~"f", [3], #{})),
        ?assertEqual(undefined, wasm_instance:code_slot(I)),
        {ok, [11]} = wasm:call(I, ~"f", [4]),
        ok = wasm_jit:await(I, 30000),
        ?assertMatch({{ok, [12]}, 1}, counting_entries(I, ~"f", [5], #{})),
        ok = wasm:destroy(I)
    after
        ok = application:unset_env(wasm, compile_retry_seconds),
        wasm_test_slots:reset()
    end.

%% Code of another module, which refuses this one's callers as generated code
%% built for another stamp does.
load_elsewhere(Mod) ->
    Any = [{var, 1, '_'} || _ <- lists:seq(1, 6)],
    Forms = [{attribute, 1, module, Mod},
             {attribute, 1, export, [{invoke, 6}]},
             {function, 1, invoke, 6,
              [{clause, 1, Any, [],
                [{tuple, 1, [{atom, 1, error}, {atom, 1, stale}]}]}]}],
    {ok, Mod, Bin} = compile:forms(Forms, [binary, return_errors]),
    _ = code:purge(Mod),
    {module, Mod} = code:load_binary(Mod, "elsewhere", Bin),
    ok.

%% More functions than are lowered when the module is made, so it is never
%% small enough for the small slots.
many_functions_wat() ->
    Filler = [io_lib:format("(func (result i32) i32.const ~b)~n", [N])
              || N <- lists:seq(1, 300)],
    iolist_to_binary(
      ["(module (func (export \"f\") (param i32) (result i32)
          local.get 0 i32.const 1 i32.add)\n", Filler, ")"]).

%% One wasm module compiled into several generated ones. Each holds some of the
%% functions and names the next as a literal, so a call for an index this one
%% does not have is handed along the chain rather than sent back to the
%% interpreter. What must not change is any answer.
%%
%% Forced with `compile_shards`, because the automatic split only fires on a
%% module big enough that compiling it in one piece is the latency problem, and
%% no test module is remotely that.
a_module_split_across_shards_answers_the_same(_) ->
    M = build(chain_wat()),
    %% Interpreted, for the answers the compiled ones have to match.
    {ok, Plain} = wasm:instantiate(M, #{}, #{}),
    Want = [wasm:call(Plain, N, [7]) || N <- exports()],
    ?assertEqual([{ok, [7]}, {ok, [14]}, {ok, [21]}, {ok, [28]}, {ok, [35]}],
                 Want),
    ok = wasm:destroy(Plain),

    C0 = wasm_jit:counts(),
    {ok, I} = wasm:instantiate(M, #{}, (sync_opts())#{compile_shards => 3,
                                                      compile_whole => true}),
    %% One call to get it compiled. `compile_sync` builds at the *end* of an
    %% invocation, because what to compile is read from what has run, so the
    %% call that triggers it is itself interpreted.
    _ = wasm:call(I, ~"f1", [7]),
    Before = wasm_jit:counts(),
    %% Every function was compiled, so nothing was quietly dropped on the way
    %% into a unit: five functions across three of them.
    ?assertEqual(5, maps:get(compiled, Before) - maps:get(compiled, C0)),
    ?assertEqual(Want, [wasm:call(I, N, [7]) || N <- exports()]),
    After = wasm_jit:counts(),
    %% And every call *entered* generated code, which is the assertion that
    %% makes this case worth having. Answers alone prove nothing: a chain that
    %% does not chain answers `not_compiled`, the caller interprets, and the
    %% results are identical. Checked by breaking `wasm_core:miss/6` and
    %% watching this line fail.
    ?assertEqual(5, maps:get(entered, After) - maps:get(entered, Before)),
    %% A group of three units, held by one lease on its head: the units are
    %% claimed, published and reclaimed together.
    ?assertEqual(3, wasm_jit:shards(I)),
    ?assertEqual(1, instance_leases()),
    ok = wasm:destroy(I),
    ?assertEqual(ok, until(fun() -> instance_leases() =:= 0 end, 5000),
                 "destroy left the group's lease behind").

%% The units of a group call each other by module name, not through the stamp
%% check `invoke/6' makes, so nothing may take a slot of the group while a call
%% is inside it. Here a call waits in a host function inside the group, its
%% instance gone, while another module claims every slot there is and loads
%% code of its own into each. The call then goes on, makes its second call
%% between the units, and must find them as it left them.
%%
%% Checked by letting `wasm_code_slots:take_group/2' repair a raised counter
%% as a single unit's is: the filler takes the group, and the second call
%% lands in the filler's code and fails.
a_group_is_never_taken_while_a_call_is_inside_it(_) ->
    Self = self(),
    {I, Head, Followers} = parked_group(Self),
    Caller = spawn(fun() ->
                           put(park, true),
                           Self ! {answer, wasm:call(I, ~"top", [7])}
                   end),
    receive {parked, Caller} -> ok after 30000 -> ct:fail(never_parked) end,
    ok = wasm_jit:release(I),
    Filled = fill_every_slot(),
    ?assertNot(lists:member(Head, Filled)),
    [?assertNot(lists:member(F, Filled)) || F <- Followers],
    Caller ! go,
    ?assertEqual({ok, [15]},
                 receive {answer, A} -> A after 30000 -> timeout end),
    ok = wasm:destroy(I).

%% A call lease a killed caller never gave back raises its slot's counter for
%% good. A single unit is repaired from `code:soft_purge/1' and goes back to
%% the pool, because the stamp check covers any caller that loses the race.
%% A group is not: it stays resident for its own module and is never given
%% to another, whatever wants a slot.
%%
%% Checked by letting `take_group/2' repair, which hands the group to the
%% filler.
a_group_a_killed_caller_was_inside_is_never_repaired(_) ->
    Self = self(),
    {I, Head, Followers} = parked_group(Self),
    Killed = spawn(fun() -> put(park, true), wasm:call(I, ~"top", [7]) end),
    receive {parked, Killed} -> ok after 30000 -> ct:fail(never_parked) end,
    kill(Killed),
    ?assertEqual(1, wasm_code_slots:calls_in(Head)),
    %% And a single unit with a lease leaked the same way.
    M1 = build(host_wait_wat()),
    {ok, J} = wasm:instantiate(M1, parking(Self),
                               (sync_opts())#{compile_shards => 1,
                                              compile_whole => true}),
    {ok, [15]} = wasm:call(J, ~"top", [7]),
    {ok, [15]} = wasm:call(J, ~"top", [7]),
    Single = wasm_code_slots:slot_module(wasm_instance:code_slot(J)),
    ?assertEqual([], wasm_code_slots:followers(Single)),
    Gone = spawn(fun() -> put(park, true), wasm:call(J, ~"top", [7]) end),
    receive {parked, Gone} -> ok after 30000 -> ct:fail(never_parked) end,
    kill(Gone),
    ?assertEqual(1, wasm_code_slots:calls_in(Single)),
    ok = wasm:destroy(I),
    ok = wasm:destroy(J),
    Filled = fill_every_slot(),
    ?assert(lists:member(Single, Filled)),
    ?assertNot(lists:member(Head, Filled)),
    [?assertNot(lists:member(F, Filled)) || F <- Followers],
    ?assert(lists:keymember(Head, 1, wasm_code_slots:resident())),
    ?assertEqual(Followers, wasm_code_slots:followers(Head)).

%% A call between two units of a group is a call in the callee's convention,
%% as a call inside one unit is, so a run that crosses units on every call
%% allocates what the same run in one unit does. It went through
%% `wasm_exec:shard_call/8' before, which built an argument list, a result
%% list and two tuples for each, and four units of CPython allocated 41% more
%% than one (`test/audit/PERF.md', "What one unit buys").
%%
%% Fails on the parent, where four units allocate about twice what one does
%% here.
a_call_between_units_allocates_what_a_call_inside_one_does(_) ->
    Run = fun(Shards) ->
              M = build(calls_wat()),
              {ok, I} = wasm:instantiate(
                          M, #{}, (sync_opts())#{compile_shards => Shards,
                                                 compile_whole => true}),
              {ok, _} = wasm:call(I, ~"run", [10]),
              ?assertEqual(Shards, wasm_jit:shards(I)),
              {ok, [W]} = wasm:call(I, ~"run", [10]),
              Words = allocated(fun() -> wasm:call(I, ~"run", [100000]) end),
              ok = wasm:destroy(I),
              ct:log("~b units: ~b words (~p)", [Shards, Words, W]),
              Words
          end,
    One = Run(1),
    Four = Run(4),
    ct:log("four over one: ~.3f", [Four / One]),
    ?assert(Four =< 1.02 * One).


exports() -> [~"f1", ~"f2", ~"f3", ~"f4", ~"f5"].

%% Two functions in two units, `top' calling `leaf' twice; `leaf' calls the
%% host's `wait', which holds the first call a process makes with `park' set.
host_wait_wat() ->
    ~"(module
        (import \"env\" \"wait\" (func $wait (param i32) (result i32)))
        (func $leaf (param i32) (result i32) local.get 0 call $wait)
        (func (export \"top\") (param i32) (result i32)
          local.get 0 call $leaf
          local.get 0 i32.const 1 i32.add call $leaf
          i32.add))".

parking(Parent) ->
    #{{~"env", ~"wait"} =>
          fun(_Ctx, [X]) ->
                  case erase(park) of
                      true -> Parent ! {parked, self()},
                              receive go -> ok end;
                      undefined -> ok
                  end,
                  {ok, [X]}
          end}.

%% `host_wait_wat/0' compiled into a group of two, called compiled once.
parked_group(Parent) ->
    M = build(host_wait_wat()),
    {ok, I} = wasm:instantiate(M, parking(Parent),
                               (sync_opts())#{compile_shards => 2,
                                              compile_whole => true}),
    {ok, [15]} = wasm:call(I, ~"top", [7]),
    ok = wasm_jit:reset_counts(),
    {ok, [15]} = wasm:call(I, ~"top", [7]),
    ?assertEqual(1, maps:get(entered, wasm_jit:counts())),
    ?assertEqual(2, wasm_jit:shards(I)),
    Head = wasm_code_slots:slot_module(wasm_instance:code_slot(I)),
    {I, Head, wasm_code_slots:followers(Head)}.

kill(Pid) ->
    Ref = monitor(process, Pid),
    exit(Pid, kill),
    receive {'DOWN', Ref, _, _, _} -> ok end.

%% Claim every slot that can be had, for keys of nobody's, and load a module
%% of the filler's own into each: what another module wanting slots does.
%% Answers the slots taken.
fill_every_slot() ->
    fill_every_slot(0, []).

fill_every_slot(N, Acc) ->
    case wasm_code_slots:claim_loading({filler, N}, {manual, filler}, self(),
                                       small) of
        {compile, Name, Token} ->
            {ok, Name, Bin} = compile:forms([{attribute, 1, module, Name}],
                                            [binary]),
            {module, Name} = code:load_binary(Name, "filler", Bin),
            ok = wasm_code_slots:publish(Token),
            fill_every_slot(N + 1, [Name | Acc]);
        {error, no_slot} ->
            Acc
    end.

%% Four functions, each calling the next, all touching a global, so every
%% call passes the instance and its state, and with four units every call
%% crosses into another.
calls_wat() ->
    ~"(module
        (global $g (mut i32) (i32.const 1))
        (func $a (param i32) (result i32) global.get $g local.get 0 i32.add)
        (func $b (param i32) (result i32)
          local.get 0 call $a i32.const 1 i32.add)
        (func $c (param i32) (result i32)
          local.get 0 call $b i32.const 1 i32.add)
        (func (export \"run\") (param i32) (result i32) (local i32)
          block loop
            local.get 0 i32.eqz br_if 1
            local.get 1 call $c local.set 1
            local.get 0 i32.const 1 i32.sub local.set 0
            br 0
          end end
          local.get 1))".

%% The heap words `F' allocates in a process of its own, from its collection
%% trace (`bench/paths/allocwords.erl' says why, and validates the method).
allocated(F) ->
    Parent = self(),
    Pid = spawn(fun() ->
                        receive go -> ok end,
                        erlang:garbage_collect(),
                        R = F(),
                        erlang:garbage_collect(),
                        Parent ! {done, self(), R}
                end),
    erlang:trace(Pid, true, [garbage_collection]),
    Pid ! go,
    receive {done, Pid, _} -> ok after 60000 -> ct:fail(no_answer) end,
    Ref = erlang:trace_delivered(Pid),
    receive {trace_delivered, Pid, Ref} -> ok end,
    Ends = gc_ends([]),
    [Open | Rest] = Ends,
    Live = fun(I) -> proplists:get_value(heap_size, I, 0)
                         + proplists:get_value(old_heap_size, I, 0)
           end,
    Last = case Rest of [] -> Open; _ -> lists:last(Rest) end,
    lists:sum([proplists:get_value(wordsize, I, 0) || I <- Rest])
        + Live(Last) - Live(Open).

gc_ends(Acc) ->
    receive
        {trace, _, K, I} when K =:= gc_minor_end; K =:= gc_major_end ->
            gc_ends([I | Acc]);
        {trace, _, _, _} -> gc_ends(Acc)
    after 0 -> lists:reverse(Acc)
    end.

%% Five functions, each calling the one below it, so a call crosses whatever
%% shard boundary the split happens to draw.
chain_wat() ->
    ~"(module
        (func (export \"f1\") (param i32) (result i32) local.get 0)
        (func (export \"f2\") (param i32) (result i32)
          local.get 0 call 0 local.get 0 i32.add)
        (func (export \"f3\") (param i32) (result i32)
          local.get 0 call 1 local.get 0 i32.add)
        (func (export \"f4\") (param i32) (result i32)
          local.get 0 call 2 local.get 0 i32.add)
        (func (export \"f5\") (param i32) (result i32)
          local.get 0 call 3 local.get 0 i32.add))".
%% A profile names a workload and expands into options that already exist. What
%% has to hold is that it sets them and that anything you set yourself wins,
%% because the whole point is a starting position rather than a policy.
a_profile_sets_what_you_did_not(_) ->
    M = build(loop_wat()),
    %% `script` asks for a compile after one call, so one call is enough. Under
    %% the default threshold of 32 nothing would be compiled here at all, which
    %% is exactly the case it exists for.
    Before = maps:get(compiled, wasm_jit:counts()),
    {ok, I} = wasm:instantiate(M, #{}, #{profile => script,
                                         compile_sync => true}),
    {ok, [55]} = wasm:call(I, ~"f", [10]),
    ?assert(maps:get(compiled, wasm_jit:counts()) > Before),
    ok = wasm:destroy(I),

    %% And an explicit option beats the profile's: `compile => false` means the
    %% tier is off however loudly the profile asks for it.
    Mid = maps:get(compiled, wasm_jit:counts()),
    {ok, J} = wasm:instantiate(M, #{}, #{profile => script, compile => false,
                                         compile_sync => true}),
    {ok, [55]} = wasm:call(J, ~"f", [10]),
    ?assertEqual(Mid, maps:get(compiled, wasm_jit:counts())),
    ok = wasm:destroy(J).

%% Nothing in this library raises, including on a name nobody defined.
an_unknown_profile_is_a_value_not_a_crash(_) ->
    M = build(loop_wat()),
    ?assertMatch({error, #{kind := unknown_profile}},
                 wasm:instantiate(M, #{}, #{profile => turbo})).

%% The compiled entry is built once per instance and kept in the *calling*
%% process's dictionary under a bare reference, which is what makes a hit one
%% `get/1'. Nothing else can recognise that key as belonging to an instance, so
%% the sweep that drops a destroyed instance's caches could not reach it and
%% `wasm_instance:release/1' only ever runs in the process that destroys the
%% instance. A worker calling instances a request handler creates and destroys
%% kept one closure per instance for as long as it lived.
%%
%% The number is not the point; that it stops growing is.
a_caller_that_never_destroys_keeps_a_bounded_entry_cache(_) ->
    M = build(loop_wat()),
    Caller = spawn(fun() -> serve() end),
    Mon = monitor(process, Caller),
    try
        First = serve_and_count(M, Caller, 200),
        Second = serve_and_count(M, Caller, 200),
        ct:pal("entry cache after 200: ~p, after 400: ~p", [First, Second]),
        ?assert(First < 200),
        %% Four hundred instances served, and still bounded: the sweep collects
        %% them the same way it collects everything else keyed by instance.
        ?assert(Second < 200)
    after
        %% It has to survive two reports, so the report clause cannot be what
        %% ends it. Stopped here instead, rather than left running for the rest
        %% of the suite holding four hundred instances' worth of closures.
        Caller ! stop,
        receive {'DOWN', Mon, _, _, _} -> ok
        after 5000 -> exit(Caller, kill)
        end
    end.

serve_and_count(M, Caller, N) ->
    Self = self(),
    _ = [begin
             {ok, I} = wasm:instantiate(M, #{}, sync_opts()),
             Caller ! {call, I, Self},
             receive
                 called -> ok;
                 {'DOWN', _, _, _, Why} -> ct:fail({caller_died, Why})
             after 10000 -> ct:fail(no_call) end,
             %% Destroyed here, which is the point: the caller never runs the
             %% erase and has no way to key one.
             ok = wasm:destroy(I)
         end || _ <- lists:seq(1, N)],
    Caller ! {report, Self},
    receive {cached, K} -> K after 10000 -> ct:fail(no_report) end.

serve() ->
    receive
        {call, I, From} ->
            %% Twice: the first call adopts the slot and interprets, and the
            %% second is the one that builds and caches the compiled entry.
            {ok, [_]} = wasm:call(I, ~"f", [3]),
            {ok, [_]} = wasm:call(I, ~"f", [3]),
            From ! called,
            serve();
        {report, To} ->
            To ! {cached, length([K || {K, _} <- get(), is_reference(K)])},
            serve();
        stop ->
            ok
    end.

%% `max_depth` has to mean the same thing whichever tier is running.
%%
%% It did not. Two mutually recursive functions at `max_depth => 1000` reached
%% 999 frames interpreted, 1000 compiled, and **99,999** when one of the two was
%% compiled and the other was not: a crossing published a relative depth and the
%% check compared it against an absolute ceiling, so every round trip started
%% again. For an untrusted guest that is unbounded recursion.
%%
%% Bounded recursion with a base case, not a search: on the parent the mixed arm
%% does not trap at all, so an unbounded version would hang rather than fail.
every_tier_bounds_recursion_at_the_same_depth(_) ->
    Plain = build(mutual_wat(plain)),
    Mixed = build(mutual_wat(mixed)),
    %% First, and on a clean slot table, because the arms below leave the module
    %% resident and a later instance would adopt rather than compile: the mixed
    %% module really is mixed. `b` holds a `ref.null`, which the generator
    %% refuses, so exactly one of the two is compiled. Without this the case could pass by never splitting the tiers.
    wasm_test_slots:reset(),
    wasm_jit:reset_counts(),
    {ok, I} = wasm:instantiate(Mixed, #{}, depth_opts()),
    try
        {ok, _} = wasm:call(I, ~"a", [2]),
        {ok, _} = wasm:call(I, ~"a", [2]),
        ?assertEqual(1, map_get(compiled, wasm_jit:counts()),
                     "the mixed module compiled both functions or neither")
    after
        ok = wasm:destroy(I)
    end,
    %% `a(N)` is N+1 frames: itself and one per level. At `max_depth => 8` the
    %% deepest that fits is `a(7)`, and `a(8)` is one too many.
    [begin
         wasm_jit:reset_counts(),
         ?assertEqual({ok, [7]}, depth_call(M, Opts, 7), Name),
         ?assertMatch({error, #{kind := call_stack_exhausted}},
                      depth_call(M, Opts, 8), Name)
     end
     || {Name, M, Opts} <- [{interpreted, Plain, #{max_depth => 8}},
                            {compiled, Plain, depth_opts()},
                            {mixed, Mixed, depth_opts()}]],
    ok.

%% Generated code reads its ceiling from the instance, so an invocation that
%% asks for a lower one has to interpret rather than quietly get the higher.
%% `entry/3` refuses compiled entry for exactly that reason, as it already does
%% for finite fuel.
a_per_call_max_depth_is_honoured_by_a_compiled_module(_) ->
    wasm_test_slots:reset(),
    M = build(mutual_wat(plain)),
    {ok, I} = wasm:instantiate(M, #{}, depth_opts()),
    try
        %% Resident and entered at the instance's own limit of 8.
        {ok, _} = wasm:call(I, ~"a", [2]),
        {ok, _} = wasm:call(I, ~"a", [2]),
        wasm_jit:reset_counts(),
        %% Four frames fit; five do not, at the limit this *call* asked for.
        ?assertMatch({ok, _}, wasm:call(I, ~"a", [3], #{max_depth => 4})),
        ?assertMatch({error, #{kind := call_stack_exhausted}},
                     wasm:call(I, ~"a", [4], #{max_depth => 4})),
        ?assertEqual(0, map_get(entered, wasm_jit:counts()),
                     "a call that overrode max_depth still entered generated "
                     "code, where the override cannot be seen")
    after
        ok = wasm:destroy(I)
    end.

%% A guard rather than a reproduction: it passes on the parent, which does not
%% touch the budget at a crossing at all. What it pins is the shape of the fix.
%% The crossing publishes the depth into the budget and takes only the depth
%% back; restoring the whole tuple would put the host-call count back with it,
%% and a compiled function could then spend `max_host_calls` again on every
%% return.
a_crossing_does_not_roll_back_host_calls(_) ->
    wasm_test_slots:reset(),
    M = build(host_loop_wat()),
    Imports = #{{~"env", ~"tick"} => fun(_Ctx, []) -> {ok, []} end},
    {ok, I} = wasm:instantiate(M, Imports,
                               (depth_opts())#{max_depth => 64,
                                               max_host_calls => 10}),
    try
        %% Ten are allowed; the eleventh is not, however many crossings it took
        %% to get there.
        ?assertMatch({error, #{kind := host_call_limit}},
                     wasm:call(I, ~"a", [20]))
    after
        ok = wasm:destroy(I)
    end.

%% The branch nothing else reaches. A guard, and it passes on the parent.
%%
%% Every other case here enters through `wasm:call/4`, which always installs a
%% `?BUDGET`, so none of them touches this branch at all. This calls the crossing
%% directly, with no budget in the process, and asserts both halves together: the
%% nested interpreter starts at the absolute depth it was given, *and* it keeps
%% the instance's whole ceiling.
%%
%% Both halves, because either alone is right by accident. The parent paired a
%% reduced ceiling with a zero base and this one pairs an absolute base with the
%% full ceiling, and the two allow exactly the same number of frames -- which is
%% why the parent passes. What fails is doing half of it: an absolute base with
%% the ceiling still reduced allows `max_depth - 2 * Depth`.
a_crossing_without_a_budget_starts_where_it_is_told(_) ->
    M = build(mutual_wat(plain)),
    {ok, I} = wasm:instantiate(M, #{}, #{max_depth => 8}),
    try
        ?assertEqual(undefined, get(wasm_budget),
                     "this case is only meaningful without a budget"),
        Mut = wasm_instance:mut(I),
        %% `a(1)` is two frames. Handed depth 6 it takes 7 and 8 and returns;
        %% handed 7 it would need 9 and traps. `a` is function index 0.
        ?assertEqual({ok, [1]},
                     wasm_error:capture(
                       fun() ->
                           {R, _} = wasm_exec:call_out(I, Mut, 0, [1], 6,
                                                       ?MODULE, 0),
                           {ok, R}
                       end)),
        ?assertMatch({error, #{kind := call_stack_exhausted}},
                     wasm_error:capture(
                       fun() ->
                           {R2, _} = wasm_exec:call_out(I, Mut, 0, [1], 7,
                                                        ?MODULE, 0),
                           {ok, R2}
                       end))
    after
        ok = wasm:destroy(I)
    end.

%% `call_out/7` names a generated module so the interpreter it crosses into can
%% call back the other way. This suite stands in for one: nothing here is
%% compiled, so every callee is `not_compiled` and stays interpreted.
invoke(_Inst, _Mut, _Idx, _Args, _Depth, _Gen) -> {error, not_compiled}.

%% Two instances calling each other through a table one of them exports.
%%
%% `indirect_out/9`'s foreign branch ignored the depth it was given, and
%% `foreign_call/5` never published the caller's, so a pair of instances could
%% recurse for ever inside `max_depth`. On the parent both arms below reach 9
%% frames against a limit of 8, and keep going.
%%
%% Depth only. Fuel is a separate defect -- a foreign callee that throws loses
%% its final fuel value, because only `leave/2` publishes and `uncaught/1` does
%% not -- and asserting it here would assert a bug this commit does not fix.
cross_instance_recursion_is_bounded(_) ->
    wasm_test_slots:reset(),
    [begin
         wasm_jit:reset_counts(),
         {IA, IB} = linked_pair(Opts),
         try
             %% Bounded by a counter with a base case: on the parent the depth
             %% resets, so an unbounded recursion would not stop and the case
             %% would hang rather than fail.
             ?assertEqual({ok, [7]}, wasm:call(IA, ~"a", [7]), Name),
             ?assertMatch({error, #{kind := call_stack_exhausted}},
                          wasm:call(IA, ~"a", [8]), Name)
         after
             ok = wasm:destroy(IB), ok = wasm:destroy(IA)
         end
     end || {Name, Opts} <- [{interpreted, #{max_depth => 8}},
                             {compiled, depth_opts()}]],
    %% And the compiled arm reached the branch it names. Without this it could
    %% fall back to `foreign_call/5`, still fail on the parent, still pass here,
    %% and never touch `foreign_out/5`.
    wasm_test_slots:reset(),
    wasm_jit:reset_counts(),
    {module, _} = code:ensure_loaded(wasm_exec),
    1 = erlang:trace_pattern({wasm_exec, foreign_out, 5}, true, [call_count]),
    try
        {IA, IB} = linked_pair(depth_opts()),
        try
            {ok, _} = wasm:call(IA, ~"a", [2]),
            {ok, _} = wasm:call(IA, ~"a", [2]),
            ?assert(map_get(entered, wasm_jit:counts()) >= 1,
                    "the compiled arm never entered generated code"),
            {call_count, N} = erlang:trace_info({wasm_exec, foreign_out, 5},
                                                call_count),
            ?assert(N > 0, "generated code never reached foreign_out/5")
        after
            ok = wasm:destroy(IB), ok = wasm:destroy(IA)
        end
    after
        _ = erlang:trace_pattern({wasm_exec, foreign_out, 5}, false,
                                 [call_count])
    end.

%% a(6) alternates between two compiled instances. Re-reading a checked
%% target used to double both the resolution count and the type checks.
a_compiled_crossing_resolves_the_table_once(_) ->
    {A, B} = compiled_pair(#{}, #{}),
    MFA = {wasm_exec, indirect_target, 5},
    S = trace:session_create(crossings, self(), []),
    try
        1 = trace:function(S, MFA, true, [call_count]),
        ?assertEqual({{ok, [6]}, 7}, counting_entries(A, ~"a", [6], #{})),
        ?assertEqual({call_count, 6}, trace:info(S, MFA, call_count))
    after
        trace:session_destroy(S),
        ok = wasm:destroy(B),
        ok = wasm:destroy(A)
    end.

%% A call into another instance enters that instance's compiled code, and a
%% call back does too. Before, every crossing interpreted the callee, whatever
%% it had compiled: a(6) entered generated code once, for A's own entry.
a_call_into_another_instance_enters_its_compiled_code(_) ->
    {IA, IB} = compiled_pair(#{}, #{}),
    try
        %% a(6) -> b(5) -> a(4) ... -> a(0): A's own entry and six crossings,
        %% each into compiled code.
        ?assertEqual({{ok, [6]}, 7}, counting_entries(IA, ~"a", [6], #{})),
        ?assertEqual({{ok, [6]}, 7}, counting_entries(IB, ~"b", [6], #{})),
        %% Metered: compiled code charges no fuel, so the crossings interpret
        %% as the outermost entry does.
        ?assertEqual({{ok, [6]}, 0},
                     counting_entries(IA, ~"a", [6], #{fuel => 1000000}))
    after
        ok = wasm:destroy(IB), ok = wasm:destroy(IA)
    end,
    %% A callee whose depth limit is not the call's interprets, since its
    %% generated code would count against its own. The calls back into A, whose
    %% limit is the call's, are still compiled: a(4) is A's entry, b(3)
    %% interpreted, a(2) compiled, b(1) interpreted, a(0) compiled.
    {JA, JB} = compiled_pair(#{max_depth => 8}, #{max_depth => 64}),
    try
        ?assertEqual({{ok, [4]}, 3}, counting_entries(JA, ~"a", [4], #{}))
    after
        ok = wasm:destroy(JB), ok = wasm:destroy(JA)
    end,
    %% The same answers with nothing compiled.
    {KA, KB} = linked_pair(#{}),
    try
        ?assertEqual({ok, [6]}, wasm:call(KA, ~"a", [6]))
    after
        ok = wasm:destroy(KB), ok = wasm:destroy(KA)
    end.

%% Both sides compiled, the recursion through the table is bounded where the
%% interpreted one is: depth 7 returns and depth 8 traps under a limit of 8.
%% And an interpreted caller that is already at the limit cannot enter a
%% compiled function that makes no call: the crossing checks the depth before
%% entering, as `enter_top/3' and `do_call/4' do, so each depth answers what it
%% answers with the callee interpreted.
a_compiled_crossing_keeps_max_depth(_) ->
    {IA, IB} = compiled_pair(#{max_depth => 8}, #{max_depth => 8}),
    try
        ?assertMatch({{ok, [7]}, 8}, counting_entries(IA, ~"a", [7], #{})),
        ?assertMatch({error, #{kind := call_stack_exhausted}},
                     wasm:call(IA, ~"a", [8]))
    after
        ok = wasm:destroy(IB), ok = wasm:destroy(IA)
    end,
    Leaf = fun(LeafOpts) ->
                   {ok, A} = wasm:instantiate(build(deep_caller_wat()), #{},
                                              #{max_depth => 8}),
                   {ok, T} = wasm:extern(A, ~"t"),
                   {ok, B} = wasm:instantiate(build(leaf_wat()),
                                              #{{~"env", ~"t"} => T},
                                              LeafOpts#{link => A}),
                   {ok, [1]} = wasm:call(B, ~"l", []),
                   try
                       [case wasm:call(A, ~"r", [N]) of
                            {ok, V} -> {N, ok, V};
                            {error, #{kind := K}} -> {N, K}
                        end || N <- lists:seq(4, 9)]
                   after
                       ok = wasm:destroy(B), ok = wasm:destroy(A)
                   end
           end,
    Interpreted = Leaf(#{max_depth => 8}),
    ?assertEqual([{4, ok, [1]}, {5, ok, [1]}, {6, ok, [1]},
                  {7, call_stack_exhausted}, {8, call_stack_exhausted},
                  {9, call_stack_exhausted}], Interpreted),
    %% r(4), r(5) and r(6) reach the leaf, compiled; r(7) is at the limit when
    %% it crosses.
    E0 = entered(),
    Compiled = Leaf((depth_opts())#{max_depth => 8}),
    ?assertEqual(3, entered() - E0),
    ?assertEqual(Interpreted, Compiled).

%% A unit preloaded for a module is adopted by the first call that crosses
%% into an instance of it, which before only an outermost call did.
a_crossing_adopts_a_preloaded_unit(_) ->
    {ok, HB} = wasm:load({wat, cross_wat(b)}),
    {ok, Unit, _} = wasm:precompile(HB, #{}),
    ok = wasm_jit:preload_unit(Unit, self()),
    {ok, IA} = wasm:instantiate(build(cross_wat(a)), #{}, #{}),
    {ok, T} = wasm:extern(IA, ~"t"),
    {ok, IB} = wasm:instantiate(HB, #{{~"env", ~"t"} => T},
                                #{compile => true, link => IA}),
    try
        undefined = wasm_instance:code_slot(IB),
        %% A interprets; b(5), b(3) and b(1) enter B's unit.
        ?assertEqual({{ok, [6]}, 3}, counting_entries(IA, ~"a", [6], #{})),
        ?assertNotEqual(undefined, wasm_instance:code_slot(IB))
    after
        ok = wasm:destroy(IB), ok = wasm:destroy(IA)
    end.

%% Calls through a table count toward `compile_after' as outermost calls do,
%% and the compile is asked for when the call that went hot returns. Before,
%% an instance nothing called directly was never compiled, however often it
%% ran. A is compiled too, through its own outermost calls, and its ask is not
%% confused with B's.
a_module_only_called_through_a_table_gets_compiled(_) ->
    {ok, IA} = wasm:instantiate(build(cross_wat(a)), #{}, opts()),
    {ok, T} = wasm:extern(IA, ~"t"),
    {ok, IB} = wasm:instantiate(build(cross_wat(b)), #{{~"env", ~"t"} => T},
                                #{compile => true, compile_after => 4,
                                  link => IA}),
    try
        %% a(1) crosses into b once: three crossings are not enough.
        [{ok, [1]} = wasm:call(IA, ~"a", [1]) || _ <- lists:seq(1, 3)],
        ?assertEqual(ok, wasm_jit:await(IA, 60000)),
        ?assertEqual(timeout, wasm_jit:await(IB, 200)),
        {ok, [1]} = wasm:call(IA, ~"a", [1]),
        ?assertEqual(ok, wasm_jit:await(IB, 60000)),
        %% A's entry and six crossings, all compiled.
        ?assertEqual({{ok, [6]}, 7}, counting_entries(IA, ~"a", [6], #{}))
    after
        ok = wasm:destroy(IB), ok = wasm:destroy(IA)
    end.

%% An ask made at a crossing is held for the retry interval whatever comes of
%% it. On the outermost path a compile that found no slot gives its ask back so
%% that the next hot call asks again; a crossing happens far more often than an
%% outermost call, and doing the same there started a compiler on almost every
%% crossing while the pool was full.
a_crossing_asks_once_while_no_slot_is_free(_) ->
    Fill = [begin
                {ok, I} = wasm:instantiate(build(loop_wat()), #{}, sync_opts()),
                {ok, [55]} = wasm:call(I, ~"f", [10]),
                true = wasm_instance:code_slot(I) =/= undefined,
                I
            end || _ <- wasm_code_slots:slots()],
    {ok, IA} = wasm:instantiate(build(cross_wat(a)), #{}, #{}),
    {ok, T} = wasm:extern(IA, ~"t"),
    {ok, IB} = wasm:instantiate(build(cross_wat(b)), #{{~"env", ~"t"} => T},
                                #{compile => true, compile_after => 1,
                                  link => IA}),
    {module, _} = code:ensure_loaded(wasm_jit),
    1 = erlang:trace_pattern({wasm_jit, start_compiler, 0}, true, [call_count]),
    try
        [{ok, [1]} = wasm:call(IA, ~"a", [1]) || _ <- lists:seq(1, 1000)],
        {call_count, N} = erlang:trace_info({wasm_jit, start_compiler, 0},
                                            call_count),
        ?assertEqual(1, N),
        ?assertEqual(undefined, wasm_instance:code_slot(IB))
    after
        _ = erlang:trace_pattern({wasm_jit, start_compiler, 0}, false,
                                 [call_count]),
        ok = wasm:destroy(IB), ok = wasm:destroy(IA),
        [ok = wasm:destroy(I) || I <- Fill]
    end.

%% A module too large to compile whole records what has run, and a crossing
%% knows only part of that: what the caller's process lowered. Compiles are
%% one shot, so a module like a kernel is never asked for from a crossing, nor
%% at its creation by `compile_after => 0'. Its outermost calls still ask.
a_large_module_is_never_asked_for_from_a_crossing(_) ->
    {ok, IA} = wasm:instantiate(build(cross_wat(a)), #{}, #{}),
    {ok, T} = wasm:extern(IA, ~"t"),
    {module, _} = code:ensure_loaded(wasm_jit),
    1 = erlang:trace_pattern({wasm_jit, start_compiler, 0}, true, [call_count]),
    try
        {ok, IB} = wasm:instantiate(build(large_b_wat()),
                                    #{{~"env", ~"t"} => T},
                                    #{compile => true, compile_after => 0,
                                      link => IA}),
        try
            [{ok, [1]} = wasm:call(IA, ~"a", [1]) || _ <- lists:seq(1, 50)],
            {call_count, N} = erlang:trace_info({wasm_jit, start_compiler, 0},
                                                call_count),
            ?assertEqual(0, N),
            ?assertEqual(undefined, wasm_instance:code_slot(IB))
        after
            ok = wasm:destroy(IB)
        end
    after
        _ = erlang:trace_pattern({wasm_jit, start_compiler, 0}, false,
                                 [call_count]),
        ok = wasm:destroy(IA)
    end.

%% `compile_after => 0' asks for a small module's compile when its instance is
%% created, so it can be compiled before anything calls it.
compile_after_zero_compiles_a_small_module_when_it_is_created(_) ->
    {ok, I} = wasm:instantiate(build(loop_wat()), #{},
                               #{compile => true, compile_after => 0}),
    try
        ?assertEqual(ok, wasm_jit:await(I, 60000)),
        ?assertEqual({{ok, [55]}, 1}, counting_entries(I, ~"f", [10], #{}))
    after
        ok = wasm:destroy(I)
    end.

%% A module that never went through validation has no identity, and every
%% such module had the same key in the tier: the second one adopted the
%% first one's compiled code and ran it for its own function indices. Its
%% outermost calls did, and since step 1 so did a call into it through a
%% table. Such a module now always interprets; validation is what gives a
%% module an identity, and generated code assumes a validated body.
a_module_without_an_identity_never_runs_compiled_code(_) ->
    Unvalidated = fun(N) ->
                          {ok, M} = wasm_wat:module(iolist_to_binary(
                              ["(module (type $v (func (result i32)))
                                 (import \"env\" \"t\" (table 1 funcref))
                                 (elem (i32.const 0) $f)
                                 (func $f (export \"f\") (result i32) i32.const ",
                               integer_to_list(N), "))"])),
                          undefined = M#module.identity,
                          M
                  end,
    {ok, IC} = wasm:instantiate(build(caller_wat()), #{}, #{}),
    {ok, T} = wasm:extern(IC, ~"t"),
    {ok, IA} = wasm:instantiate(Unvalidated(1), #{{~"env", ~"t"} => T},
                                (sync_opts())#{link => IC}),
    try
        {ok, [1]} = wasm:call(IA, ~"f", []),
        {ok, [1]} = wasm:call(IA, ~"f", []),
        {ok, IB} = wasm:instantiate(Unvalidated(2), #{{~"env", ~"t"} => T},
                                    (sync_opts())#{link => IC}),
        try
            %% Directly, twice: the second is where a compile would be used.
            ?assertEqual({ok, [2]}, wasm:call(IB, ~"f", [])),
            ?assertEqual({ok, [2]}, wasm:call(IB, ~"f", [])),
            %% And through the table, which B's segment filled last.
            ?assertEqual({ok, [2]}, wasm:call(IC, ~"call0", [])),
            ?assertEqual(undefined, wasm_instance:code_slot(IA)),
            ?assertEqual(undefined, wasm_instance:code_slot(IB))
        after
            ok = wasm:destroy(IB)
        end
    after
        ok = wasm:destroy(IA), ok = wasm:destroy(IC)
    end.

%% A table of one slot and a function that calls it.
caller_wat() ->
    ~"(module (type $v (func (result i32)))
        (table (export \"t\") 1 funcref)
        (func (export \"call0\") (result i32)
          i32.const 0 call_indirect (type $v)))".

%% `cross_wat(b)' and 300 functions nothing calls: over the size above which
%% an instance lowers its functions only when they first run.
large_b_wat() ->
    Filler = [io_lib:format("(func (result i32) i32.const ~b)~n", [N])
              || N <- lists:seq(1, 300)],
    iolist_to_binary(
      ["(module
        (type $ii (func (param i32) (result i32)))
        (import \"env\" \"t\" (table $t 2 funcref))
        (elem (table $t) (i32.const 0) func $b)
        (func $b (export \"b\") (param i32) (result i32)
          local.get 0 i32.eqz
          if (result i32) i32.const 0
          else local.get 0 i32.const 1 i32.sub i32.const 1
               call_indirect (type $ii) i32.const 1 i32.add end)\n",
       Filler, ")"]).

%% A call's answer, and how many times it entered generated code.
counting_entries(Inst, Name, Args, Opts) ->
    E0 = entered(),
    R = wasm:call(Inst, Name, Args, Opts),
    {R, entered() - E0}.

entered() -> map_get(entered, wasm_jit:counts()).

%% `a` and `b` of `cross_wat/1`, each compiled by one outermost call of its
%% own on this process before the pair is handed back.
compiled_pair(OptsA, OptsB) ->
    Sync = #{compile => true, compile_after => 1, compile_sync => true,
             compile_shards => 1},
    {ok, IA} = wasm:instantiate(build(cross_wat(a)), #{}, maps:merge(Sync, OptsA)),
    {ok, T} = wasm:extern(IA, ~"t"),
    {ok, IB} = wasm:instantiate(build(cross_wat(b)), #{{~"env", ~"t"} => T},
                                (maps:merge(Sync, OptsB))#{link => IA}),
    {ok, [0]} = wasm:call(IA, ~"a", [0]),
    {ok, [0]} = wasm:call(IB, ~"b", [0]),
    true = wasm_instance:code_slot(IA) =/= undefined,
    true = wasm_instance:code_slot(IB) =/= undefined,
    {IA, IB}.

%% `peer_wat/1` with `b` exported, so it can be compiled by a call of its own.
cross_wat(a) ->
    peer_wat(0);
cross_wat(b) ->
    ~"(module
        (type $ii (func (param i32) (result i32)))
        (import \"env\" \"t\" (table $t 2 funcref))
        (elem (table $t) (i32.const 0) func $b)
        (func $b (export \"b\") (param i32) (result i32)
          local.get 0 i32.eqz
          if (result i32) i32.const 0
          else local.get 0 i32.const 1 i32.sub i32.const 1
               call_indirect (type $ii) i32.const 1 i32.add end))".

%% `r(N)` recurses N times in its own instance, then calls slot 0 of the table
%% it exports, which the other instance fills with a function that calls
%% nothing.
deep_caller_wat() ->
    ~"(module
        (type $v (func (result i32)))
        (table (export \"t\") 1 funcref)
        (func $r (export \"r\") (param i32) (result i32)
          local.get 0 i32.eqz
          if (result i32) i32.const 0 call_indirect (type $v)
          else local.get 0 i32.const 1 i32.sub call $r end))".

leaf_wat() ->
    ~"(module
        (type $v (func (result i32)))
        (import \"env\" \"t\" (table $t 1 funcref))
        (elem (table $t) (i32.const 0) func $l)
        (func $l (export \"l\") (result i32) i32.const 1))".

%% `a` in one instance and `b` in another, each calling the other through the
%% table the first exports and the second imports.
linked_pair(Opts) ->
    {ok, IA} = wasm:instantiate(build(peer_wat(0)), #{}, Opts),
    {ok, T} = wasm:extern(IA, ~"t"),
    {ok, IB} = wasm:instantiate(build(peer_wat(1)),
                                #{{~"env", ~"t"} => T},
                                (maps:remove(compile, Opts))#{link => IA}),
    {IA, IB}.

%% Slot 0 holds the importer's function, slot 1 the exporter's, so each side
%% calls the other by index.
peer_wat(0) ->
    ~"(module
        (type $ii (func (param i32) (result i32)))
        (table (export \"t\") 2 funcref)
        (elem (i32.const 1) $a)
        (func $a (export \"a\") (param i32) (result i32)
          local.get 0 i32.eqz
          if (result i32) i32.const 0
          else local.get 0 i32.const 1 i32.sub i32.const 0
               call_indirect (type $ii) i32.const 1 i32.add end))";
peer_wat(1) ->
    ~"(module
        (type $ii (func (param i32) (result i32)))
        (import \"env\" \"t\" (table $t 2 funcref))
        (elem (table $t) (i32.const 0) func $b)
        (func $b (param i32) (result i32)
          local.get 0 i32.eqz
          if (result i32) i32.const 0
          else local.get 0 i32.const 1 i32.sub i32.const 1
               call_indirect (type $ii) i32.const 1 i32.add end))".

%% `a` calls the import, then `b`, which calls `a`. With a `ref.null` in it `b`
%% is refused, so every other level is a crossing and every level makes a host
%% call.
host_loop_wat() ->
    ~"(module
        (import \"env\" \"tick\" (func $tick))
        (func $a (export \"a\") (param i32) (result i32)
          call $tick
          local.get 0 i32.eqz
          if (result i32) i32.const 0
          else local.get 0 i32.const 1 i32.sub call $b i32.const 1 i32.add end)
        (func $b (param i32) (result i32)
          ref.null func drop
          local.get 0 i32.eqz
          if (result i32) i32.const 0
          else local.get 0 i32.const 1 i32.sub call $a i32.const 1 i32.add end))".

depth_opts() -> #{max_depth => 8, compile => true, compile_after => 1,
                  compile_sync => true, compile_shards => 1}.

%% Warmed, so a compiled arm is actually compiled before the depths are probed.
depth_call(M, Opts, N) ->
    {ok, I} = wasm:instantiate(M, #{}, Opts),
    try
        _ = wasm:call(I, ~"a", [1]),
        _ = wasm:call(I, ~"a", [1]),
        wasm:call(I, ~"a", [N])
    after
        ok = wasm:destroy(I)
    end.

%% `a` calls `b` calls `a`, one frame per level, with a base case at zero.
%%
%% `mixed` gives `b` a `ref.null`, which is outside the generator's subset and
%% refused with `{unsupported, {ref_null, func}}`. `a` still compiles, so every
%% level crosses the boundary.
mutual_wat(Kind) ->
    Read = case Kind of
               mixed -> " ref.null func drop";
               plain -> ""
           end,
    iolist_to_binary(
      ["(module
         (func $a (export \"a\") (param i32) (result i32)
           local.get 0 i32.eqz
           if (result i32) i32.const 0
           else local.get 0 i32.const 1 i32.sub call $b i32.const 1 i32.add end)
         (func $b (export \"b\") (param i32) (result i32)", Read,
       "   local.get 0 i32.eqz
           if (result i32) i32.const 0
           else local.get 0 i32.const 1 i32.sub call $a i32.const 1 i32.add end))"]).


%% `await/2' returns as soon as the code is published, and so does the next
%% call into it, so `compiled' must already count it then: counted after, a
%% loaded node read `compiled => 0' beside `entered => 1'. The compiler's
%% calls are traced, the count it adds to `compiled' and its `publish/2', and
%% trace messages from one process arrive in the order it made the calls.
%% Holding the compiler at `publish/2' instead raced its exit on a loaded node:
%% by the time the tracer suspended it, it could be gone.
compiled_is_counted_before_the_code_is_published(_) ->
    wasm_test_slots:reset(),
    wasm_jit:reset_counts(),
    Self = self(),
    Tracer = spawn(fun() -> trace_order(Self, []) end),
    {module, _} = code:ensure_loaded(wasm_code_slots),
    1 = erlang:trace_pattern({wasm_code_slots, publish, 2}, true, [global]),
    %% Only an add to slot 1 of an atomics array, where `compiled' lives.
    1 = erlang:trace_pattern({atomics, add, 3}, [{['_', 1, '_'], [], []}],
                             [global]),
    _ = erlang:trace(all, true, [call, {tracer, Tracer}]),
    try
        M = build(~"(module (func (export \"f\") (param i32) (result i32)
                     local.get 0 i32.const 1 i32.add))"),
        {ok, I} = wasm:instantiate(M, #{}, #{compile => true, compile_after => 1}),
        {ok, [2]} = wasm:call(I, ~"f", [1]),
        ok = wasm_jit:await(I, 30000),
        _ = erlang:trace(all, false, [call]),
        Tracer ! {report, Self},
        Events = receive {events, Es} -> Es after 30000 -> timeout end,
        %% What the process that published did before it published.
        [{Pid, publish} | Before] =
            lists:dropwhile(fun({_, E}) -> E =/= publish end, Events),
        ?assert(lists:member({Pid, counted}, Before),
                "the compiler published before it counted"),
        ok = wasm:destroy(I)
    after
        _ = erlang:trace(all, false, [call]),
        _ = erlang:trace_pattern({wasm_code_slots, publish, 2}, false,
                                 [global]),
        _ = erlang:trace_pattern({atomics, add, 3}, false, [global])
    end.

%% The traced calls, newest first, until asked for them.
trace_order(Self, Acc) ->
    receive
        {trace, Pid, call, {wasm_code_slots, publish, _}} ->
            trace_order(Self, [{Pid, publish} | Acc]);
        {trace, Pid, call, {atomics, add, _}} ->
            trace_order(Self, [{Pid, counted} | Acc]);
        {report, Self} ->
            Self ! {events, Acc};
        _ ->
            trace_order(Self, Acc)
    end.

%%% -------------------------------------------------------------- helpers ---

%% The two engines answer a bad argument the same way.
%%
%% `wasm_exec:check_arity/2` guards the interpreter and the compiled tier never
%% reaches it, so the same mistake used to answer `{link, argument_arity}`
%% interpreted and `{malformed, internal}` compiled, and which one an embedder
%% saw depended on whether the function was hot yet. Types were checked on
%% neither: a float where an i32 belonged crashed the interpreter into a
%% captured error, and the tier ran `i32.add` on it and answered `{ok, [-2.5]}`.
%%
%% Both arms call with a valid argument first, which is what makes the second
%% arm compiled at all. The counter assertion is the non-vacuity half: without
%% it this passes just as well with the tier switched off, comparing the
%% interpreter against itself.
both_engines_answer_the_same_bad_arguments(_Config) ->
    %% Straight-line, not `loop_wat/0`. Before the check existed the tier ran
    %% `i32.eqz` against a float, never matched, and spun for ever: the first
    %% version of this case did not fail against the parent commit, it hung.
    M = build(~"(module (func (export \"f\") (param i32) (result i32)
                  local.get 0 i32.const 1 i32.add))"),
    Bad = [[], [1, 2], [1.5], [-3.5], [<<"x">>], [null]],
    Interp = answers(M, #{}, Bad),
    wasm_jit:reset_counts(),
    Jit = answers(M, sync_opts(), Bad),
    #{entered := Entered} = wasm_jit:counts(),
    ?assert(Entered > 0, "the compiled tier was never entered, so this case "
                         "compared the interpreter with itself"),
    ?assertEqual(Interp, Jit),
    %% And every one of them is a link error naming the problem, rather than an
    %% internal one or, worse, an answer.
    [?assertMatch({link, K} when K =:= argument_arity orelse
                                 K =:= argument_type, A)
     || A <- Interp].

%% One instance, a valid call to make it hot, then each bad argument list.
answers(M, Opts, Argss) ->
    {ok, I} = wasm:instantiate(M, #{}, Opts),
    try
        {ok, [11]} = wasm:call(I, ~"f", [10]),
        {ok, [11]} = wasm:call(I, ~"f", [10]),
        [case wasm:call(I, ~"f", A) of
             {ok, V} -> {ok, V};
             {error, #{class := C, kind := K}} -> {C, K}
         end || A <- Argss]
    after
        wasm:destroy(I)
    end.

opts() -> #{compile => true, compile_after => 1}.

%% On the calling process, so a case that counts leases counts them after the
%% compilation rather than racing a background compiler.
sync_opts() -> (opts())#{compile_sync => true}.

%% Adoption and compilation are two decisions, and only the second wants a
%% threshold. A reactor builds a fresh instance per request, so an instance that
%% could only adopt on the call where `wasm_code_slots:hot/2' fires would
%% interpret 31 requests in 32 with the compiled code sitting resident beside
%% it. `test/audit/PERF.md' has that measured.
%%
%% **This case cannot use `opts/0`.** That is `compile_after => 1`, which makes
%% the old hotness gate fire on the fresh instance's very first call, so the
%% case would pass whether or not the two decisions are separated. The fresh
%% instance here is given 32 deliberately, and one call.
a_fresh_instance_adopts_resident_code_on_its_first_call(_Config) ->
    {ok, M} = wasm:compile({wat, loop_wat()}),
    %% Synchronous, so the module is resident before anything else runs rather
    %% than at whatever moment a background compiler finishes.
    {ok, Warm} = wasm:instantiate(M, #{}, sync_opts()),
    {ok, [_]} = wasm:call(Warm, ~"f", [4]),
    %% Destroyed **without** resetting the slots: releasing the last lease
    %% deliberately leaves the key on the slot so a later instance adopts
    %% rather than reloads, and that state is the whole premise here.
    ok = wasm:destroy(Warm),
    ok = wasm_jit:reset_counts(),
    ?assertMatch([{_, _, _} | _], wasm_code_slots:resident()),
    %% 32, not 1, and the tier explicitly on: `compile_after` alone does not
    %% enable it.
    {ok, Fresh} = wasm:instantiate(M, #{}, #{compile => true,
                                             compile_after => 32}),
    ?assertEqual(undefined, wasm_instance:code_slot(Fresh)),
    try
        ?assertEqual(0, maps:get(entered, wasm_jit:counts())),
        %% Exactly one, which is the claim: not "eventually", not "within 32".
        {ok, [_]} = wasm:call(Fresh, ~"f", [4]),
        ?assertEqual(1, maps:get(entered, wasm_jit:counts())),
        ?assertNotEqual(undefined, wasm_instance:code_slot(Fresh))
    after
        wasm:destroy(Fresh)
    end.

call_fresh(M, Opts, Arg) ->
    {ok, I} = wasm:instantiate(M, #{}, Opts),
    R = wasm:call(I, ~"f", [Arg]),
    ok = wasm:destroy(I),
    R.

%% A loop, so a call can be made to last long enough to be killed in the middle,
%% and so the answer is a checkable sum rather than a constant.
loop_wat() ->
    ~"(module (func (export \"f\") (param i32) (result i32) (local i32)
        block loop
          local.get 0 i32.eqz br_if 1
          local.get 1 local.get 0 i32.add local.set 1
          local.get 0 i32.const 1 i32.sub local.set 0
          br 0
        end end
        local.get 1))".

%% Distinct modules, so each takes its own slot rather than sharing one.
numbered_wat(N) ->
    iolist_to_binary(
      ["(module (func (export \"f\") (param i32) (result i32)
          local.get 0 i32.const ", integer_to_list(N), " i32.add))"]).

%% Absolute, because the cache refuses a relative path: one means something
%% different after `file:set_cwd/1' and cannot be vouched for.
%%% ------------------------------------------------ the cache's trust model ---
%%
%% Reading a cache entry is `code:load_binary/3` on bytes from a file, so the
%% directory is executable code and is checked like it. These cases are what
%% says the checks exist, and every one of them names the thing that breaks it.
%%
%% `docs/security.md` has the boundary; the short version is that the digest
%% catches damage, not a malicious writer, and the path checks catch
%% misconfiguration rather than an attacker who is already the node's user.

%% The mode cases carry the contract, because they hold for any user. The
%% ownership cases below cannot say that, which is why there are both.
a_group_writable_cache_directory_is_refused(Config) ->
    Dir = fresh_dir(Config, "group-writable"),
    ok = file:change_mode(Dir, 8#777),
    ?assertEqual(miss, with_cache_dir(Dir, fun() -> store_then_lookup() end)).

a_group_writable_ancestor_is_refused(Config) ->
    Parent = fresh_dir(Config, "loose-parent"),
    Dir = filename:join(Parent, "cache"),
    ok = filelib:ensure_path(Dir),
    ok = file:change_mode(Dir, 8#700),
    ok = file:change_mode(Parent, 8#777),
    ?assertEqual(miss, with_cache_dir(Dir, fun() -> store_then_lookup() end)).

%% Not as root: root owns `/usr`, so the check it is meant to exercise would
%% pass for the wrong reason. As root the layout can simply be built.
a_cache_directory_owned_by_another_user_is_refused(Config) ->
    case uid() of
        0 ->
            Dir = fresh_dir(Config, "other-owner"),
            ok = chown_to_somebody_else(Dir),
            ?assertEqual(miss, with_cache_dir(Dir, fun() -> store_then_lookup() end));
        _ ->
            %% Root-owned and `0755` on every POSIX system this runs on, so the
            %% mode check passes and only the owner check can refuse it.
            %%
            %% **Asserting `miss` alone would be vacuous**: an ordinary user
            %% cannot write into `/usr` either, so a build with no checks at
            %% all also answers `miss`, for a reason that has nothing to do
            %% with ownership. What distinguishes them is the recorded verdict.
            ?assertEqual(miss, with_cache_dir("/usr", fun() -> store_then_lookup() end)),
            ?assertMatch([{"/usr", {refused, {leaf, "/usr"}}}],
                         ets:lookup(wasm_code_cache_paths, "/usr"))
    end.

%% An ordinary user cannot build this layout and cannot borrow a uid to build
%% it with, so the policy is asserted directly. That is what the predicate is
%% exported in the test profile for.
an_ancestor_owned_by_another_user_is_refused(_Config) ->
    Me = uid(),
    Other = Me + 1,
    Dir = #file_info{type = directory, mode = 8#755, uid = Other},
    ?assertNot(wasm_code_cache:ancestor_ok(Dir, Me)),
    %% Root above us is fine: it is the one owner besides ourselves that
    %% nothing untrusted can act as.
    ?assert(wasm_code_cache:ancestor_ok(Dir#file_info{uid = 0}, Me)),
    ?assert(wasm_code_cache:ancestor_ok(Dir#file_info{uid = Me}, Me)),
    %% And the leaf is held tighter than an ancestor: root owning it is not
    %% good enough, because then something else writes this node's artifacts.
    ?assertNot(wasm_code_cache:leaf_ok(Dir#file_info{uid = 0}, Me)),
    ?assert(wasm_code_cache:leaf_ok(Dir#file_info{uid = Me}, Me)),
    %% A group-writable directory is out whoever owns it.
    ?assertNot(wasm_code_cache:leaf_ok(Dir#file_info{mode = 8#775, uid = Me}, Me)),
    ?assertNot(wasm_code_cache:ancestor_ok(Dir#file_info{mode = 8#757}, Me)),
    %% And a symlink is not a directory, whatever its mode says.
    ?assertNot(wasm_code_cache:leaf_ok(Dir#file_info{type = symlink, uid = Me}, Me)).

a_symlinked_cache_directory_is_refused(Config) ->
    Real = fresh_dir(Config, "real-cache"),
    Link = filename:join(?config(priv_dir, Config), "linked-cache"),
    _ = file:delete(Link),
    ok = file:make_symlink(Real, Link),
    ?assertEqual(miss, with_cache_dir(Link, fun() -> store_then_lookup() end)).

a_symlinked_ancestor_is_refused(Config) ->
    Real = fresh_dir(Config, "real-parent"),
    Link = filename:join(?config(priv_dir, Config), "linked-parent"),
    _ = file:delete(Link),
    ok = file:make_symlink(Real, Link),
    Dir = filename:join(Link, "cache"),
    ok = filelib:ensure_path(Dir),
    ok = file:change_mode(Dir, 8#700),
    ?assertEqual(miss, with_cache_dir(Dir, fun() -> store_then_lookup() end)).

a_relative_cache_directory_is_refused(_Config) ->
    ?assertEqual(miss, with_cache_dir("_build/test/logs/relative-cache",
                                      fun() -> store_then_lookup() end)).

a_malformed_cache_directory_is_a_miss(_Config) ->
    [?assertEqual(miss, with_cache_dir(Bad, fun() -> store_then_lookup() end))
     || Bad <- [not_a_path, 42, {dir, "/tmp"}]].

%% The runtime makes the leaf and nothing above it, and makes it private.
a_missing_cache_directory_is_created_private(Config) ->
    Parent = fresh_dir(Config, "will-create"),
    Dir = filename:join(Parent, "cache"),
    ?assertEqual({ok, ~"artifact"},
                 with_cache_dir(Dir, fun() -> store_then_lookup() end)),
    {ok, #file_info{mode = Mode}} = file:read_link_info(Dir, [{time, posix}]),
    ?assertEqual(0, Mode band 8#077).

%%% -------------------------------------------------------- entry integrity ---

%% A symlink an entry's name points at, and a directory wearing an entry's
%% name. Both are misses; the second already was, and is here so that a change
%% from "is it a symlink" to "is it regular" cannot regress silently.
an_entry_that_is_not_a_regular_file_is_refused(Config) ->
    Dir = fresh_dir(Config, "odd-entries"),
    Elsewhere = filename:join(?config(priv_dir, Config), "planted.beam"),
    ok = file:write_file(Elsewhere, ~"anything at all"),
    Link = entry_path(Dir, ~"link"),
    _ = file:delete(Link),
    ok = file:make_symlink(Elsewhere, Link),
    ?assertEqual(miss, with_cache_dir(Dir, fun() ->
                                                  wasm_code_cache:lookup(~"link")
                                          end)),
    AsDir = entry_path(Dir, ~"dir"),
    ok = filelib:ensure_path(AsDir),
    ?assertEqual(miss, with_cache_dir(Dir, fun() ->
                                                  wasm_code_cache:lookup(~"dir")
                                          end)).

a_tampered_entry_is_a_miss(Config) ->
    Dir = fresh_dir(Config, "tampered"),
    ?assertEqual({ok, ~"artifact"},
                 with_cache_dir(Dir, fun() -> store_then_lookup() end)),
    File = entry_path(Dir, ~"k"),
    {ok, Framed} = file:read_file(File),
    %% One byte of the payload, which the digest is over.
    Size = byte_size(Framed),
    <<Head:(Size - 1)/binary, Last>> = Framed,
    ok = file:write_file(File, <<Head/binary, (Last bxor 255)>>),
    ?assertEqual(miss, with_cache_dir(Dir, fun() ->
                                                  wasm_code_cache:lookup(~"k")
                                          end)).

a_truncated_entry_is_a_miss(Config) ->
    Dir = fresh_dir(Config, "truncated"),
    ?assertEqual({ok, ~"artifact"},
                 with_cache_dir(Dir, fun() -> store_then_lookup() end)),
    File = entry_path(Dir, ~"k"),
    {ok, Framed} = file:read_file(File),
    Keep = byte_size(Framed) - 3,
    <<Short:Keep/binary, _/binary>> = Framed,
    ok = file:write_file(File, Short),
    ?assertEqual(miss, with_cache_dir(Dir, fun() ->
                                                  wasm_code_cache:lookup(~"k")
                                          end)).

%%% ------------------------------------------------------------- the verdict ---

%% A verdict belongs to the path it was reached for. Setting a second directory
%% must not inherit the first one's answer, in either direction.
a_refused_path_does_not_decide_the_next_one(Config) ->
    Bad = fresh_dir(Config, "bad-first"),
    ok = file:change_mode(Bad, 8#777),
    ?assertEqual(miss, with_cache_dir(Bad, fun() -> store_then_lookup() end)),
    Good = fresh_dir(Config, "good-second"),
    ?assertEqual({ok, ~"artifact"},
                 with_cache_dir(Good, fun() -> store_then_lookup() end)),
    %% And the first is still refused, so the good one did not clear it either.
    ?assertEqual(miss, with_cache_dir(Bad, fun() -> store_then_lookup() end)).

storing_into_a_refused_directory_writes_nothing(Config) ->
    Dir = fresh_dir(Config, "no-writing"),
    ok = file:change_mode(Dir, 8#777),
    ok = with_cache_dir(Dir, fun() -> wasm_code_cache:store(~"k", ~"x") end),
    ok = file:change_mode(Dir, 8#700),
    ?assertEqual({ok, []}, file:list_dir(Dir)).

purging_a_refused_directory_deletes_nothing(Config) ->
    Dir = fresh_dir(Config, "no-purging"),
    File = entry_path(Dir, ~"k"),
    ok = file:write_file(File, ~"not ours to delete"),
    ok = file:change_mode(Dir, 8#777),
    ok = with_cache_dir(Dir, fun() -> wasm_code_cache:purge() end),
    ok = file:change_mode(Dir, 8#700),
    ?assertMatch({ok, [_]}, file:list_dir(Dir)).

%% Lazy, and not an OTP startup child: a case that merely starts the
%% application would prove nothing here. This drives a real compile against a
%% refused directory and asserts both halves -- nothing cached, and the module
%% compiled and entered anyway.
a_refused_directory_does_not_stop_the_node_compiling(Config) ->
    Dir = fresh_dir(Config, "refused-but-working"),
    ok = file:change_mode(Dir, 8#777),
    WasDir = application:get_env(wasm, code_cache_dir),
    ok = application:set_env(wasm, code_cache_dir, Dir),
    ok = wasm_jit:reset_counts(),
    try
        %% A **hashed** module, from a fixture. A module built from text takes a
        %% fresh `reference()` every validation, so `key/6' answers `undefined'
        %% and nothing is ever cacheable: the case would then prove the cache
        %% empty without the cache ever having been asked.
        Bin = fixture(["seeds", "fac.wasm"]),
        {ok, M} = wasm:compile(Bin, #{identity => {sha256, crypto:hash(sha256, Bin)}}),
        {ok, I} = wasm:instantiate(M, #{}, sync_opts()),
        {ok, [120]} = wasm:call(I, ~"fac-rec", [5]),
        ok = wasm_jit:await(I, 60000),
        {ok, [120]} = wasm:call(I, ~"fac-rec", [5]),
        ok = wasm:destroy(I),
        Counts = wasm_jit:counts(),
        %% It compiled and ran compiled code, with the cache refused throughout.
        ?assert(maps:get(compiled, Counts) > 0),
        ?assert(maps:get(entered, Counts) > 0),
        ?assertEqual(0, maps:get(cached, Counts)),
        ok = file:change_mode(Dir, 8#700),
        ?assertEqual({ok, []}, file:list_dir(Dir))
    after
        restore_cache_dir(WasDir)
    end.

a_refused_directory_warns_once_per_path(Config) ->
    Dir = fresh_dir(Config, "warns-once"),
    ok = file:change_mode(Dir, 8#777),
    ok = with_cache_dir(Dir, fun() ->
                                     _ = wasm_code_cache:lookup(~"a"),
                                     _ = wasm_code_cache:lookup(~"b"),
                                     _ = wasm_code_cache:lookup(~"c"),
                                     ok
                             end),
    %% The verdict is recorded, so the second and third lookups never reach the
    %% code that warns. Counting log lines would mean owning a handler; the
    %% observable form of "warned once" is "judged once", and a second judging
    %% is what a lost verdict looks like.
    ?assertMatch([{_, {refused, _}}],
                 ets:lookup(wasm_code_cache_paths, Dir)).

%% The one race this phase has, driven rather than hoped for: under the usual
%% umask `make_dir/1` produces `0755`, so the world-writable moment a competing
%% reader would reject may never appear on its own.
concurrent_first_use_initialises_once(Config) ->
    Parent = fresh_dir(Config, "concurrent"),
    Dir = filename:join(Parent, "cache"),
    WasDir = application:get_env(wasm, code_cache_dir),
    ok = application:set_env(wasm, code_cache_dir, Dir),
    Self = self(),
    Count = counters:new(1, []),
    %% The fun the manager runs. It reports that it has started, waits to be
    %% let go, and counts itself.
    Init = fun() ->
                   counters:add(Count, 1, 1),
                   Self ! {initialising, self()},
                   receive go -> ok end,
                   {ok, Dir}
           end,
    Racers = 4,
    try
        _ = [spawn_link(fun() ->
                                Self ! {done, self(),
                                        wasm_code_slots:cache_verdict(Dir, Init)}
                        end) || _ <- lists:seq(1, Racers)],
        %% **The manager is what waits**, not the racer: `Init' is run inside
        %% `wasm_code_slots', so the pid that reports itself here is the
        %% server, and the server is what has to be released. Sending `go' to
        %% the racers instead leaves the manager blocked for ever, which wedges
        %% every later case in the suite on a server that cannot answer.
        Server = receive {initialising, P} -> P
                 after 5000 -> ct:fail(never_started)
                 end,
        %% The first racer is inside; wait for the others to queue behind it.
        %% Asserting "they are blocked" before they arrive would pass whether
        %% or not anything serialises.
        ok = until_queued(Racers - 1, 200),
        ?assertEqual([], drain_done()),
        Server ! go,
        Results = collect_done(Racers, []),
        ?assertEqual(Racers, length(Results)),
        [?assertEqual({ok, Dir}, R) || R <- Results],
        %% The point of the case. Every racer got an answer; only one of them
        %% did the work, because `handle_call/3` looks at the table again
        %% before running the fun.
        ?assertEqual(1, counters:get(Count, 1))
    after
        %% Never leave the manager blocked on a fun nobody will release. An
        %% assertion above can fail with the server still waiting, and then
        %% every later case hangs on a manager that cannot answer, so any
        %% outstanding `initialising' is released here whether or not the body
        %% got that far.
        flush_go(),
        restore_cache_dir(WasDir),
        ok = wasm_code_slots:forget_cache_verdicts()
    end.

until_queued(_N, 0) -> ct:fail(never_queued);
until_queued(N, Tries) ->
    case erlang:process_info(whereis(wasm_code_slots), message_queue_len) of
        {message_queue_len, L} when L >= N -> ok;
        _ -> timer:sleep(25), until_queued(N, Tries - 1)
    end.

drain_done() ->
    receive {done, P, R} -> [{P, R} | drain_done()] after 0 -> [] end.

collect_done(0, Acc) -> Acc;
collect_done(N, Acc) ->
    receive {done, _, R} -> collect_done(N - 1, [R | Acc])
    after 5000 -> ct:fail({missing_results, N})
    end.

flush_go() ->
    receive {initialising, P} -> P ! go, flush_go() after 0 -> ok end.

%%% ------------------------------------------------------- cache test helpers ---

with_cache_dir(Dir, F) ->
    Was = application:get_env(wasm, code_cache_dir),
    ok = application:set_env(wasm, code_cache_dir, Dir),
    try F()
    after restore_cache_dir(Was)
    end.

restore_cache_dir(undefined)  -> application:unset_env(wasm, code_cache_dir);
restore_cache_dir({ok, Old})  -> application:set_env(wasm, code_cache_dir, Old).

store_then_lookup() ->
    ok = wasm_code_cache:store(~"k", ~"artifact"),
    wasm_code_cache:lookup(~"k").

%% A directory nothing has judged yet, so a case never inherits a verdict left
%% by the one before it.
fresh_dir(Config, Name) ->
    D = filename:join(?config(priv_dir, Config), Name),
    _ = file:del_dir_r(D),
    ok = filelib:ensure_path(D),
    ok = file:change_mode(D, 8#700),
    %% Tolerated rather than asserted, so that running these cases against a
    %% build without the verdict table fails them on their own assertions
    %% rather than on this line. A case that dies of `undef' in its setup has
    %% not been watched to fail; it has been watched to not run.
    _ = try wasm_code_slots:forget_cache_verdicts() catch _:_ -> ok end,
    D.

entry_path(Dir, Key) ->
    filename:join(Dir, binary_to_list(binary:encode_hex(Key)) ++ ".beam").

uid() ->
    P = filename:join(?TMP, "uid-probe-" ++
                          integer_to_list(erlang:unique_integer([positive]))),
    {ok, Fd} = file:open(P, [exclusive, raw, write]),
    try
        {ok, #file_info{uid = Uid}} = file:read_file_info(Fd, [{time, posix}]),
        Uid
    after
        _ = file:close(Fd), _ = file:delete(P)
    end.

chown_to_somebody_else(Dir) ->
    %% Root only; any uid that is neither 0 nor ours will do.
    file:write_file_info(Dir, #file_info{uid = 65534, mode = 8#700}).

cache_dir(Name) ->
    D = filename:absname(filename:join(["_build", "test", "logs", Name])),
    _ = filelib:ensure_path(D),
    D.

fixture(Parts) ->
    {ok, Bin} = file:read_file(
                  filename:join([wasm_spec_runner:fixtures_dir() | Parts])),
    Bin.

build(Wat) ->
    {ok, P} = wasm_wat:module(Wat),
    {ok, M} = wasm_validate:module(P),
    M.

%% `numbered_wat/1' as bytes, so it can carry a content hash.
%%
%% A module built from text takes a fresh `reference()` every validation and
%% therefore the generational entry; only a module loaded from bytes gets a
%% hash, and only a hash reaches the entry this exercises. So this one is
%% assembled rather than parsed.
hashed(N) ->
    Body = <<16#20, 0,                       % local.get 0
             16#41, (wasm_asm:sleb(N))/binary, % i32.const N
             16#6A,                          % i32.add
             16#0B>>,                        % end
    Bin = wasm_asm:module(
            [wasm_asm:type_section([{[16#7F], [16#7F]}]),
             wasm_asm:func_section([0]),
             wasm_asm:export_section([{~"f", 0, 0}]),
             wasm_asm:section(10, [wasm_asm:uleb(1),
                                   wasm_asm:uleb(byte_size(Body) + 1),
                                   <<0>>, Body])]),
    {ok, M} = wasm:compile(Bin, #{identity => {sha256, crypto:hash(sha256, Bin)}}),
    M.

%% Every process inside the OTP compiler that is not one of ours.
%%
%% The exclusion is the whole point and the first version did not have it. A
%% process *waiting* in `compile:do_compile/2`'s receive has `compile` frames in
%% its stacktrace just as the process doing the work does, so without excluding
%% the slot owners this finds our own coordinator, and killing the coordinator
%% then satisfies the assertion. The case passed on the parent commit, which is
%% precisely the vacuous pass it was written to avoid.
%%
%% Written in terms both this commit and its parent have, so it can be watched
%% to fail: it names no function this branch introduced.
otp_compilers() ->
    Ours = [self() | loading_owner_pids()],
    [P || P <- processes(), not lists:member(P, Ours), in_compiler(P)].

loading_owner_pids() ->
    [Pid || {_N, _G, {loading, _}, Leases} <- ets:tab2list(wasm_code_slots),
            Pid <- maps:values(Leases), is_pid(Pid)].

in_compiler(P) ->
    case process_info(P, current_stacktrace) of
        {current_stacktrace, Stack} ->
            lists:any(fun ({compile, _, _, _}) -> true;
                          ({beam_ssa_opt, _, _, _}) -> true;
                          ({beam_ssa_pre_codegen, _, _, _}) -> true;
                          ({v3_core, _, _, _}) -> true;
                          ({sys_core_fold, _, _, _}) -> true;
                          (_) -> false
                      end, Stack);
        undefined -> false
    end.

free_slots() ->
    length([N || {N, _G, free, _} <- ets:tab2list(wasm_code_slots)]).

%% Free, or holding code no instance leases: either can be given to a module
%% that needs a slot.
reusable_slots() ->
    length([N || {N, _G, St, L} <- ets:tab2list(wasm_code_slots),
                 St =:= free orelse map_size(L) =:= 0]).

loading_slots() ->
    length([N || {N, _G, St, _} <- ets:tab2list(wasm_code_slots),
                 is_tuple(St), element(1, St) =:= loading]).

%% Whoever is holding a slot in `loading`. There is no api for this, and there
%% should not be: it exists to be killed from a test.
%%
%% The *values*, not the keys. A lease map is `Lease => Owner', so the keys are
%% `{instance, Id}' tuples and `is_pid/1' over them matched nothing: this killed
%% no compiler at all, and the case that calls it passed for four months by
%% doing nothing. The fourth vacuous test in this project.
kill_compilers() ->
    [begin
         [exit(Pid, kill) || Pid <- maps:values(Leases), is_pid(Pid)],
         ok
     end || {_N, _G, {loading, _}, Leases} <- ets:tab2list(wasm_code_slots)],
    ok.

%% Slots holding an instance lease, which is what `wasm:destroy/1' has to give
%% back. A lease map is `Lease => Owner'.
instance_leases() ->
    length([L || {_N, _G, _St, Leases} <- ets:tab2list(wasm_code_slots),
                 {instance, _} = L <- maps:keys(Leases)]).

compiled_something() -> maps:get(compiled, wasm_jit:counts()) > 0.

until(F, Timeout) ->
    Deadline = erlang:monotonic_time(millisecond) + Timeout,
    until_1(F, Deadline).

until_1(F, Deadline) ->
    case F() of
        true -> ok;
        false ->
            case erlang:monotonic_time(millisecond) < Deadline of
                false -> timeout;
                true -> timer:sleep(25), until_1(F, Deadline)
            end
    end.

