-module(wasm_worker_kernel_SUITE).
-moduledoc """
The kernel, exercised by two adapters built from WAT at test time.

**This suite never skips.** It downloads nothing and needs no network, which is
what lets it be the required gate: a skip here is a failure, since the whole
point is that it cannot be skipped.

Every case body lives in `wasm_adapter_conformance`, not here. That is the
acceptance rule made structural: a new language is accepted when it passes the
applicable cases **without modifying the kernel**, and a suite that wrote its
own cases would let a language quietly become a special case instead.

The two adapters run the identical **base** list. Their capability cases differ
by construction, since `fake_typed_adapter` declares no files and is therefore
never asked to stage one. What must not differ is the base list: the typed
adapter failing there is the signal that the kernel is a WASI runner, and it is
the only signal there is.
""".

-compile([export_all, nowarn_export_all]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").
-include_lib("wasm/include/wasm_exec.hrl").
-include_lib("wasm/include/wasm_memory.hrl").

-define(KIT, wasm_adapter_conformance).

%% A wedged case must fail rather than run to Common Test's default, because
%% breaking the deadline or the cancel path on purpose has to be seen quickly.
suite() -> [{timetrap, {seconds, 90}}].

all() ->
    [every_setting_is_documented,
     a_runner_heap_floor_is_resolved_and_reported,
     the_shipped_defaults_follow_the_tier,
     stopping_the_reaper_stops_its_journal_writers,
     the_cpython_key_follows_its_library,
     a_cpython_library_it_cannot_read_gives_no_key,
     a_cpython_artifact_that_fails_leaves_nothing_behind,
     a_second_vm_starts_from_the_first_ones_file,
     {group, typed}, {group, command}, {group, script_v1},
     {group, script_v1_channel}, {group, reactor}, {group, reactor_ahead},
     {group, wrappers}, {group, pool}, {group, reactor_pooled},
     {group, loader}, {group, reactor_native}, {group, reactor_native_ahead},
     {group, reactor_native_memory}, {group, native_options}].

groups() ->
    [{typed, [], cases(fake_typed_adapter)},
     {command, [], cases(fake_command_adapter)},
     %% The profile runs the same kit as everything else, and then the cases
     %% that are about the profile rather than the kernel. It needs no
     %% interpreter: a WAT guest that reads the marker out of `argv' and frames
     %% its result on stdout exercises `script_v1.combined' completely, so a
     %% failure here is the profile's rather than QuickJS's.
     {script_v1, [], cases(fake_script_v1_adapter) ++ profile_cases()},
     %% The other transport, and the reason both exist: three descriptors
     %% rather than two things sharing one, so the bounds are independent and
     %% no delimiter is involved at all.
     {script_v1_channel, [],
      cases(fake_script_v1_channel_adapter) ++ channel_cases()},
     %% The kernel's snapshot path, in the job that always runs. It otherwise
     %% exists only where a QuickJS or CPython build does, and those are in the
     %% integration job: a capability the required gate cannot exercise is a
     %% capability nobody would notice breaking.
     {reactor, [],
      cases(fake_reactor_adapter) ++ snapshot_cases() ++ fresh_memory_cases()
      ++ compiled_cases()},
     %% The same, with the next instance restored before each request arrives.
     %% Every case the kit has must hold unchanged, which is the claim that a
     %% waiting instance is as fresh as one restored on demand.
     {reactor_ahead, [],
      cases(fake_reactor_adapter) ++ snapshot_cases() ++ ahead_cases()},
     %% `run/3' and `submit/3', through an adapter that records the request
     %% it is handed, since the kernel never looks inside one.
     {wrappers, [], [run_3_hands_the_adapter_source_and_context,
                     submit_3_can_be_awaited_and_cancelled]},
     %% One image for many workers: shared with nothing asked for it, and
     %% the pool the guide shows.
     {pool, [], pool_cases()},
     %% Every case the kit has, on workers holding an image another worker
     %% built: sharing the image must not share anything a request can see.
     {reactor_pooled, [],
      cases(fake_reactor_adapter) ++ [a_request_starts_from_the_image]},
     %% The artifact is loaded in a process of its own, which hands its module
     %% claims to the worker and takes the module file with it when it exits.
     {loader, [], loader_cases()},
     %% Every case the kit has, the snapshot path's and restoring ahead, on a
     %% worker whose capture and requests the native engine runs: a request
     %% restored natively must be as fresh and as bounded as any other.
     {reactor_native, [],
      cases(fake_reactor_adapter) ++ snapshot_cases() ++ native_cases()},
     {reactor_native_ahead, [],
      cases(fake_reactor_adapter) ++ snapshot_cases() ++ ahead_cases()},
     %% And on a native memory, which the interpreter and the compiled tier
     %% both run.
     {reactor_native_memory, [],
      cases(fake_reactor_adapter) ++ snapshot_cases()
      ++ [a_request_restores_onto_the_memory_asked]},
     %% What a worker answers to `execution' and `memory' it cannot have, on
     %% any node.
     {native_options, [], native_option_cases()}].

%% A declared capability makes its cases mandatory; an undeclared one
%% contributes none and is reported rather than passed.
%%
%% `groups/0` runs before `init_per_suite`, and listing an adapter's capability
%% cases means building its artifact. For the WAT adapters that is
%% `wasm:compile/1` and needs nothing; for `fake_reactor_adapter` it is
%% `wasm:load/1`, which needs a started application. Idempotent, and without it
%% `groups/0` raises and Common Test reports **zero suites** rather than an
%% error anyone would read.
cases(Adapter) ->
    {ok, _} = application:ensure_all_started(wasm),
    ?KIT:base_cases() ++ ?KIT:capability_cases(Adapter).

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(wasm),
    ok = wasm_adapter_conformance:take_over_reaper(),
    Config.

end_per_suite(_Config) ->
    wasm_adapter_conformance:hand_back_reaper().

init_per_group(wrappers, Config)  -> [{adapter, fake_recording_adapter} | Config];
init_per_group(typed, Config)     -> [{adapter, fake_typed_adapter} | Config];
init_per_group(command, Config)   -> [{adapter, fake_command_adapter} | Config];
init_per_group(script_v1, Config) -> [{adapter, fake_script_v1_adapter} | Config];
init_per_group(script_v1_channel, Config) ->
    [{adapter, fake_script_v1_channel_adapter} | Config];
init_per_group(reactor, Config) -> [{adapter, fake_reactor_adapter} | Config];
init_per_group(pool, Config) -> [{adapter, fake_reactor_adapter} | Config];
init_per_group(loader, Config) -> [{adapter, fake_reactor_adapter} | Config];
init_per_group(reactor_pooled, Config) ->
    [{adapter, fake_reactor_adapter}, {pooled, true} | Config];
init_per_group(reactor_ahead, Config) ->
    [{adapter, fake_reactor_adapter},
     {worker_opts, #{restore_ahead => true}} | Config];
init_per_group(reactor_native, Config) ->
    engine_group(Config, #{execution => native});
init_per_group(reactor_native_ahead, Config) ->
    engine_group(Config, #{execution => native, restore_ahead => true});
init_per_group(reactor_native_memory, Config) ->
    case wasm_mem_nif:available() of
        true ->
            [{adapter, fake_reactor_adapter},
             {worker_opts, #{memory => native}} | Config];
        false ->
            {skip, "the memory NIF is not built on this node"}
    end;
init_per_group(native_options, Config) ->
    [{adapter, fake_reactor_adapter} | Config].

engine_group(Config, Opts) ->
    case wasm_vm:available() of
        true ->
            [{adapter, fake_reactor_adapter}, {worker_opts, Opts} | Config];
        false ->
            {skip, "the native engine is not built on this node"}
    end.

%% Three things the kernel does only on this path, each of which would
%% otherwise be exercised by nothing in the required gate.
snapshot_cases() ->
    [a_request_starts_from_the_image,
     a_capture_that_does_not_finish_fails_the_start,
     a_validate_that_refuses_fails_the_start,
     a_worker_starts_from_a_filed_image,
     a_worker_ignores_an_image_it_cannot_read,
     a_worker_starts_from_the_storage_it_is_given,
     a_storage_that_raises_never_fails_a_worker,
     a_runner_gets_the_heap_floor_it_was_given,
     an_unset_floor_leaves_the_runner_the_system_default,
     a_floor_with_no_room_under_the_ceiling_still_answers,
     a_capture_floor_does_not_stop_a_worker_starting,
     an_adapter_default_floor_reaches_the_runner,
     an_explicit_floor_wins_over_the_adapter_default,
     a_zero_floor_turns_the_adapter_default_off,
     an_adapter_default_follows_the_tier,
     an_adapter_default_with_no_room_is_said_and_skipped].

%% A worker whose capture and requests the engine runs.
native_cases() ->
    [a_native_worker_runs_its_requests_in_the_engine,
     a_native_worker_captures_in_the_engine,
     an_image_one_execution_filed_serves_the_other,
     a_request_restores_onto_the_memory_asked].

native_option_cases() ->
    [native_execution_refuses_compiled,
     an_execution_or_memory_it_does_not_have_refuses_to_start,
     a_native_worker_needs_the_engine].

%% `compiled => true', and the one combination it refuses.
compiled_cases() ->
    [compiled_with_a_finite_fuel_refuses_to_start].

end_per_group(_G, _Config) -> ok.

%% Needs no worker, no reaper and no adapter: it reads names out of the code
%% and looks for them in a guide.
init_per_testcase(every_setting_is_documented, Config) ->
    Config;
init_per_testcase(a_runner_heap_floor_is_resolved_and_reported, Config) ->
    Config;
init_per_testcase(the_shipped_defaults_follow_the_tier, Config) ->
    Config;
init_per_testcase(the_cpython_key_follows_its_library, Config) ->
    Config;
init_per_testcase(a_cpython_library_it_cannot_read_gives_no_key, Config) ->
    Config;
init_per_testcase(a_cpython_artifact_that_fails_leaves_nothing_behind,
                  Config) ->
    Config;
init_per_testcase(a_second_vm_starts_from_the_first_ones_file, Config) ->
    Config;
init_per_testcase(stopping_the_reaper_stops_its_journal_writers = TC, Config) ->
    start_case(TC, [{adapter, fake_typed_adapter} | Config]);
init_per_testcase(TC, Config) ->
    start_case(TC, Config).

start_case(TC, Config) ->
    process_flag(trap_exit, true),
    Root = filename:join([?config(priv_dir, Config), atom_to_list(TC), "root"]),
    ok = filelib:ensure_path(Root),
    {ok, Reaper} = wasm_worker_reaper:start_link(#{scratch => Root}),
    {ok, W} = start(Config, Root, #{}),
    [{reaper, Reaper}, {worker, W}, {root, Root} | Config].

end_per_testcase(every_setting_is_documented, _Config) ->
    ok;
end_per_testcase(a_runner_heap_floor_is_resolved_and_reported, _Config) ->
    ok;
end_per_testcase(the_shipped_defaults_follow_the_tier, _Config) ->
    ok;
end_per_testcase(the_cpython_key_follows_its_library, _Config) ->
    ok;
end_per_testcase(a_cpython_library_it_cannot_read_gives_no_key, _Config) ->
    ok;
end_per_testcase(a_cpython_artifact_that_fails_leaves_nothing_behind,
                 _Config) ->
    ok;
end_per_testcase(a_second_vm_starts_from_the_first_ones_file, _Config) ->
    ok;
end_per_testcase(_TC, Config) ->
    try wasm_script_worker:stop(?config(worker, Config)) catch _:_ -> ok end,
    try wasm_worker_reaper:stop() catch _:_ -> ok end,
    ok.

start(Config, _Root, Opts) ->
    Group = proplists:get_value(worker_opts, Config, #{}),
    Adapter = ?config(adapter, Config),
    All = maps:merge(Group#{root => scratch}, Opts),
    case proplists:get_value(pooled, Config, false) of
        false -> wasm_script_worker:start_link(Adapter, All);
        true  -> start_pooled(Adapter, All)
    end.

%% A worker on the image a sibling built, the sibling stopped at once: what
%% is left is the worker's own hold on a shared image.
start_pooled(Adapter, Opts) ->
    case wasm_script_worker:start_link(Adapter, Opts) of
        {ok, Sibling} ->
            Started = wasm_script_worker:start_link(Adapter, Opts),
            ok = wasm_script_worker:stop(Sibling),
            Started;
        {error, _} = E ->
            E
    end.

%% What every case is handed. The kit reads nothing else, so a suite for a
%% language adapter is this function and the delegations below.
ctx(Config) ->
    Root = ?config(root, Config),
    #{adapter => ?config(adapter, Config),
      worker => ?config(worker, Config),
      root => Root,
      start => fun(Opts) -> start(Config, Root, Opts) end}.

%% The writers are linked to the reaper, and a link does not carry the `normal'
%% exit `wasm_worker_reaper:stop/0' ends it with, so without an explicit stop
%% every reaper that was stopped left its writers running.
stopping_the_reaper_stops_its_journal_writers(Config) ->
    Reaper = ?config(reaper, Config),
    {ok, _} = wasm_script_worker:run(?config(worker, Config),
                                     ?KIT:fixture(fake_typed_adapter, echo)),
    {links, Links} = process_info(Reaper, links),
    Writers = [P || P <- Links, is_pid(P),
                    {current_function, {wasm_worker_reaper, writer, 1}}
                        =:= process_info(P, current_function)],
    ?assert(Writers =/= []),
    Mons = [erlang:monitor(process, P) || P <- Writers],
    ok = wasm_script_worker:stop(?config(worker, Config)),
    ok = wasm_worker_reaper:stop(),
    [receive {'DOWN', M, process, _, _} -> ok
     after 5_000 -> ct:fail(a_journal_writer_outlived_its_reaper)
     end || M <- Mons].

%%% ---------------------------------------------------- restore ahead cases ---

ahead_cases() ->
    [an_instance_is_waiting_before_the_request,
     a_runner_killed_at_the_deadline_is_replaced,
     a_runner_that_dies_between_requests_is_replaced,
     a_request_handed_a_dead_runner_still_runs,
     stopping_the_worker_stops_its_runner].

an_instance_is_waiting_before_the_request(Config) ->
    W = ?config(worker, Config),
    Runner = waiting(W),
    {ok, First} = wasm_script_worker:run(W, #{}),
    %% `handle' bumps a counter `init' left in memory. The same answer twice is
    %% two fresh instances; a rising one is the first request's memory reaching
    %% the second.
    ?assertEqual({ok, First}, wasm_script_worker:run(W, #{})),
    %% And it was the same runner both times: nothing was killed, and the
    %% instance the second request used was restored while the worker waited.
    ?assertEqual(Runner, waiting(W)).

a_runner_killed_at_the_deadline_is_replaced(Config) ->
    {ok, W} = start(Config, ?config(root, Config),
                    #{limits => #{timeout => 300, fuel => infinity}}),
    Runner = waiting(W),
    ?assertMatch({error, #{kind := timeout}},
                 wasm_script_worker:run(W, #{call => ~"spin"})),
    ?assertNot(is_process_alive(Runner)),
    %% The replacement is there before the next request is accepted, and that
    %% request answers as if nothing had happened.
    ?assertMatch({ok, #{values := _}}, wasm_script_worker:run(W, #{})),
    ?assertNotEqual(Runner, waiting(W)),
    ok = wasm_script_worker:stop(W).

a_runner_that_dies_between_requests_is_replaced(Config) ->
    W = ?config(worker, Config),
    Runner = waiting(W),
    Mon = erlang:monitor(process, Runner),
    exit(Runner, kill),
    receive {'DOWN', Mon, process, Runner, _} -> ok end,
    ?assertMatch({ok, #{values := _}}, wasm_script_worker:run(W, #{})),
    ?assertNotEqual(Runner, waiting(W)).

%% The worker learns of a runner's death by message, and a request can arrive
%% first. The guardian then finds a runner that is not there, and the request
%% runs the way it would without `restore_ahead' rather than failing. The dead
%% pid is planted directly because the ordinary race cannot be scheduled.
a_request_handed_a_dead_runner_still_runs(Config) ->
    W = ?config(worker, Config),
    Runner = waiting(W),
    {Dead, DMon} = spawn_monitor(fun() -> ok end),
    receive {'DOWN', DMon, process, Dead, _} -> ok end,
    sys:replace_state(W, fun(S) -> swap(S, Runner, Dead) end),
    ?assertMatch({ok, #{values := _}}, wasm_script_worker:run(W, #{})),
    %% Told, the worker started a runner of its own rather than keep the dead
    %% one. The one it had is still alive and nobody's, which only this case
    %% can arrange, so it goes here.
    New = waiting(W),
    ?assertNotEqual(Dead, New),
    exit(Runner, kill).

stopping_the_worker_stops_its_runner(Config) ->
    {ok, W} = start(Config, ?config(root, Config), #{}),
    Runner = waiting(W),
    Mon = erlang:monitor(process, Runner),
    ok = wasm_script_worker:stop(W),
    receive {'DOWN', Mon, process, Runner, _} -> ok
    after 5_000 -> ct:fail(runner_outlived_its_worker)
    end.

%% The worker's runner, once it has an instance waiting. Between requests the
%% worker monitors exactly one process, and that is it.
waiting(W) -> waiting(W, 200).

waiting(W, 0) -> ct:fail({no_instance_waiting, W});
waiting(W, N) ->
    case process_info(W, monitors) of
        {monitors, [{process, Runner}]} ->
            case process_info(Runner, dictionary) of
                {dictionary, D} ->
                    case lists:keymember(wasm_worker_ahead, 1, D) of
                        true  -> Runner;
                        false -> timer:sleep(10), waiting(W, N - 1)
                    end;
                undefined ->
                    timer:sleep(10), waiting(W, N - 1)
            end;
        _ ->
            timer:sleep(10), waiting(W, N - 1)
    end.

swap(Term, From, To) when Term =:= From -> To;
swap(T, From, To) when is_tuple(T) ->
    list_to_tuple([swap(E, From, To) || E <- tuple_to_list(T)]);
swap(Term, _From, _To) -> Term.

%%% -------------------------------------------------------- wrapper cases ---

run_3_hands_the_adapter_source_and_context(Config) ->
    W = ?config(worker, Config),
    ok = fake_recording_adapter:forget(),
    Source = ~"handle",
    Context = #{~"value" => 41},
    Three = wasm_script_worker:run(W, Source, Context),
    ?assertEqual(#{source => Source, context => Context},
                 fake_recording_adapter:last_request()),
    ?assertMatch({ok, _}, Three),
    ?assertEqual(Three, wasm_script_worker:run(W, #{source => Source,
                                                    context => Context})).

submit_3_can_be_awaited_and_cancelled(Config) ->
    W = ?config(worker, Config),
    ok = fake_recording_adapter:forget(),
    {ok, Ref} = wasm_script_worker:submit(W, ~"handle", #{}),
    ?assert(is_reference(Ref)),
    ?assertMatch({ok, _}, wasm_script_worker:await(W, Ref, 10000)),
    ?assertEqual(#{source => ~"handle", context => #{}},
                 fake_recording_adapter:last_request()),
    {ok, Ref2} = wasm_script_worker:submit(W, ~"spin", #{}),
    ok = wasm_script_worker:cancel(W, Ref2),
    ?assertMatch({error, #{kind := cancelled}},
                 wasm_script_worker:await(W, Ref2, 10000)).

%%% --------------------------------------------------------- profile cases ---
%%
%% These are about `script_v1' and not about the kernel, which is why they live
%% here rather than in the kit: the kit is what a *language* reuses, and a
%% second profile would bring its own list.

profile_cases() ->
    [a_decoy_hex_string_is_not_the_delimiter,
     the_last_marker_wins_and_authenticates_nothing,
     nothing_framed_is_no_result,
     a_non_json_result_is_bad_result,
     profile_codes_are_binaries,
     the_context_reaches_the_guest_as_json,
     the_combined_stream_and_stderr_are_bounded_apart,
     every_profile_code_has_a_fixture,
     an_invented_code_is_a_bad_result].

request(Config, Extra) ->
    maps:merge(?KIT:fixture(?config(adapter, Config), echo), Extra).

run(Config, Extra) ->
    wasm_script_worker:run(?config(worker, Config), request(Config, Extra)).

a_decoy_hex_string_is_not_the_delimiter(Config) ->
    %% Tenant output containing a different 32-hex string. A fixed delimiter
    %% would have collided with ordinary output; sixteen random bytes per
    %% request make that negligible.
    {ok, Result} = run(Config, #{shape => decoy}),
    ?assertMatch(#{~"answer" := 42}, maps:get(result, Result)),
    %% And the tenant keeps every byte it printed, decoy included. What comes
    %% back as `stdout` is the stream up to the delimiter, not the stream since
    %% the last thing that looked like one.
    ?assertEqual(match, re:run(maps:get(stdout, Result), "deadbeef",
                               [{capture, none}])).

the_last_marker_wins_and_authenticates_nothing(Config) ->
    %% One fixture, two meanings, and they are the same observation.
    %%
    %% The guest frames `{"fake":1}` and then `{"answer":42}`, both behind the
    %% real marker. Reading the **last** occurrence is what makes the second
    %% the result: until the guest terminates, any byte could be followed by
    %% more.
    %%
    %% And the tenant can read `argv`, so it can print the marker itself, which
    %% is exactly what this fixture does. The transport cannot tell bootstrap
    %% output from tenant output imitating it, and does not pretend to. A
    %% tenant controls its own result either way, so nothing is lost that was
    %% ever held, but `argv` is not a boundary. Strict framing needs
    %% `script_v1.channel` and its dedicated `worker.result` import.
    ?assertMatch({ok, #{result := #{~"answer" := 42}}},
                 run(Config, #{shape => echo_marker})).

nothing_framed_is_no_result(Config) ->
    {error, E} = run(Config, #{shape => no_result}),
    ?assertEqual(adapter_failure, maps:get(kind, E)),
    ?assertEqual(~"no_result", maps:get(code, maps:get(ctx, E))).

a_non_json_result_is_bad_result(Config) ->
    {error, E} = run(Config, #{shape => bad_result}),
    ?assertEqual(adapter_failure, maps:get(kind, E)),
    ?assertEqual(~"bad_result", maps:get(code, maps:get(ctx, E))).

profile_codes_are_binaries(Config) ->
    %% The kernel's `kind' set stays closed and the profile's vocabulary is
    %% binaries in `ctx', because the atom table is node-wide and never
    %% reclaimed. A profile can add codes for ever without moving that set.
    [?assert(is_binary(C)) || C <- wasm_script_v1:codes()],
    {error, E} = run(Config, #{shape => no_result}),
    ?assert(lists:member(maps:get(code, maps:get(ctx, E)), wasm_script_v1:codes())),
    ?assert(lists:member(maps:get(kind, E), wasm_worker_error:kinds())).

the_context_reaches_the_guest_as_json(Config) ->
    %% Encoded once, staged as a file, and the keys stay binaries all the way
    %% through: `json:decode/1' does not intern them, which is the half of the
    %% atom rule that matters on the way back.
    Ctx = #{~"value" => 41, ~"nested" => #{~"a" => [1, 2, 3]}},
    ?assertEqual(Ctx, json:decode(wasm_script_v1:encode_context(Ctx))),
    ?assertMatch({ok, #{result := _}}, run(Config, #{context => Ctx})).

every_profile_code_has_a_fixture(Config) ->
    %% All four, each produced by a guest rather than asserted about. The two
    %% below the line are what a bootstrap reports when the tenant's code never
    %% ran or ran and raised, which is why the framed value is an envelope: a
    %% bare result cannot say which of those happened.
    Produced = [{~"no_result", no_result}, {~"bad_result", bad_result},
                {~"no_entry_point", no_entry_point}, {~"exception", raised}],
    [begin
         {error, E} = run(Config, #{shape => Shape}),
         ?assertEqual(adapter_failure, maps:get(kind, E)),
         ?assertEqual(Code, maps:get(code, maps:get(ctx, E))),
         %% A binary, every time. The kernel's `kind' set stays closed and the
         %% profile's vocabulary never reaches the atom table.
         ?assert(is_binary(maps:get(code, maps:get(ctx, E))))
     end || {Code, Shape} <- Produced],
    ?assertEqual(lists:sort(wasm_script_v1:codes()),
                 lists:sort([C || {C, _} <- Produced])).

an_invented_code_is_a_bad_result(Config) ->
    {error, E} = run(Config, #{shape => invented_code}),
    %% The code set belongs to the profile, not to the tenant. A host that
    %% switched on an unrecognised one would be switching on tenant input, so
    %% a guest naming a code nobody defined has simply returned a malformed
    %% result.
    ?assertEqual(~"bad_result", maps:get(code, maps:get(ctx, E))).

the_combined_stream_and_stderr_are_bounded_apart(Config) ->
    %% On this transport stdout carries the tenant's output *and* the framed
    %% result, so it is one descriptor carrying two things and the combined
    %% budget belongs to it. `stderr` is a different descriptor and keeps its
    %% own, which is why a single number would have been wrong: bounding the
    %% shared stream tightly would have bounded the unshared one with it.
    Limits = wasm_script_v1:combined_limits(#{max_combined_bytes => 64,
                                         max_output_bytes => 1_000_000}),
    {ok, W} = wasm_script_worker:start_link(?config(adapter, Config),
                                       #{root => scratch, limits => Limits,
                                         timeout => 30_000}),
    {error, E} = wasm_script_worker:run(W, request(Config, #{shape => flood})),
    ?assertEqual(output_limit, maps:get(kind, E)),
    ?assertEqual(stdout, maps:get(stream, maps:get(ctx, E))),
    %% Same worker, same tight combined budget: a guest writing to stderr is
    %% untouched by it and still frames its result.
    ?assertMatch({ok, #{result := #{~"answer" := 42}}},
                 wasm_script_worker:run(W, request(Config, #{shape => noisy_stderr}))),
    ok = wasm_script_worker:stop(W).

%%% ----------------------------------------------- the channel transport ---

channel_cases() ->
    [the_result_does_not_travel_on_stdout,
     stdout_and_result_are_bounded_independently,
     nothing_written_is_no_result,
     a_non_json_channel_result_is_bad_result].

the_result_does_not_travel_on_stdout(Config) ->
    {ok, Result} = run(Config, #{}),
    ?assertMatch(#{~"answer" := 42}, maps:get(result, Result)),
    %% The tenant's own output is exactly what the tenant wrote, with no
    %% delimiter in it and nothing stripped out of it, because the result was
    %% never in this stream.
    ?assertEqual(~"tenant output\n", maps:get(stdout, Result)).

stdout_and_result_are_bounded_independently(Config) ->
    %% Generous for the result, tight for stdout. On the combined transport
    %% these are one descriptor and this configuration cannot be expressed;
    %% here it is the ordinary case.
    {ok, W} = wasm_script_worker:start_link(
                ?config(adapter, Config),
                #{root => scratch, timeout => 30_000,
                  limits => #{max_output_bytes => 128,
                              max_result_bytes => 1_000_000}}),
    %% The output bound kills the runner, so the guardian finishes from the
    %% runner's own `DOWN'. That path used to wait 5 s for a `DOWN' it had
    %% already consumed; the trip must return promptly.
    {Us, {error, Flooded}} =
        timer:tc(fun() ->
                         wasm_script_worker:run(W,
                                                request(Config,
                                                        #{shape => flood_stdout}))
                 end),
    ?assert(Us < 2_000_000, {stalled, Us}),
    ?assertEqual(output_limit, maps:get(kind, Flooded)),
    ?assertEqual(stdout, maps:get(stream, maps:get(ctx, Flooded))),
    ok = wasm_script_worker:stop(W),
    %% And the other way round: a result that runs away is stopped by its own
    %% bound, which the combined transport does not consult at all.
    {ok, W2} = wasm_script_worker:start_link(
                 ?config(adapter, Config),
                 #{root => scratch, timeout => 30_000,
                   limits => #{max_output_bytes => 1_000_000,
                               max_result_bytes => 128, fuel => infinity}}),
    {error, Runaway} = wasm_script_worker:run(W2, request(Config, #{shape => flood_result})),
    ?assertEqual(result_limit, maps:get(kind, Runaway)),
    ok = wasm_script_worker:stop(W2).

nothing_written_is_no_result(Config) ->
    {error, E} = run(Config, #{shape => no_result}),
    ?assertEqual(~"no_result", maps:get(code, maps:get(ctx, E))).

a_non_json_channel_result_is_bad_result(Config) ->
    {error, E} = run(Config, #{shape => bad_result}),
    ?assertEqual(~"bad_result", maps:get(code, maps:get(ctx, E))).


%%% ------------------------------------------------------------ delegation ---

a_caller_that_dies_cancels(Config) -> ?KIT:a_caller_that_dies_cancels(ctx(Config)).
a_corrupt_journal_record_is_quarantined(Config) -> ?KIT:a_corrupt_journal_record_is_quarantined(ctx(Config)).
a_failed_restage_leaves_the_previous_file(Config) -> ?KIT:a_failed_restage_leaves_the_previous_file(ctx(Config)).
a_failed_transfer_aborts_before_the_guest_runs(Config) -> ?KIT:a_failed_transfer_aborts_before_the_guest_runs(ctx(Config)).
a_finite_await_leaves_the_slot_free(Config) -> ?KIT:a_finite_await_leaves_the_slot_free(ctx(Config)).
a_guest_failure_is_a_worker_error(Config) -> ?KIT:a_guest_failure_is_a_worker_error(ctx(Config)).
a_half_written_record_is_ignored(Config) -> ?KIT:a_half_written_record_is_ignored(ctx(Config)).
a_hanging_cleanup_does_not_wedge_the_reaper(Config) -> ?KIT:a_hanging_cleanup_does_not_wedge_the_reaper(ctx(Config)).
a_late_finish_does_not_kill_the_reaper(Config) -> ?KIT:a_late_finish_does_not_kill_the_reaper(ctx(Config)).
a_non_wasi_adapter_never_names_start(Config) -> ?KIT:a_non_wasi_adapter_never_names_start(ctx(Config)).
a_read_only_mount_refuses_a_guest_write(Config) -> ?KIT:a_read_only_mount_refuses_a_guest_write(ctx(Config)).
a_record_naming_an_unknown_root_is_left_alone(Config) -> ?KIT:a_record_naming_an_unknown_root_is_left_alone(ctx(Config)).
a_restage_debits_only_the_delta(Config) -> ?KIT:a_restage_debits_only_the_delta(ctx(Config)).
a_restarted_reaper_adopts_a_live_request(Config) -> ?KIT:a_restarted_reaper_adopts_a_live_request(ctx(Config)).
a_reused_pid_denies_the_handshake(Config) -> ?KIT:a_reused_pid_denies_the_handshake(ctx(Config)).
a_second_await_is_already_awaited(Config) -> ?KIT:a_second_await_is_already_awaited(ctx(Config)).
a_second_submit_is_busy(Config) -> ?KIT:a_second_submit_is_busy(ctx(Config)).
a_silent_guardian_ends_held_holding_capacity(Config) -> ?KIT:a_silent_guardian_ends_held_holding_capacity(ctx(Config)).
a_stale_job_is_refused_by_the_replacement(Config) -> ?KIT:a_stale_job_is_refused_by_the_replacement(ctx(Config)).
a_stream_bound_terminates_the_runner(Config) -> ?KIT:a_stream_bound_terminates_the_runner(ctx(Config)).
a_writable_mount_lets_the_guest_write(Config) -> ?KIT:a_writable_mount_lets_the_guest_write(ctx(Config)).
a_writable_mount_needs_a_trusted_worker(Config) -> ?KIT:a_writable_mount_needs_a_trusted_worker(ctx(Config)).
an_empty_invoke_is_an_adapter_error(Config) -> ?KIT:an_empty_invoke_is_an_adapter_error(ctx(Config)).
an_exit_stops_the_remaining_invocations(Config) -> ?KIT:an_exit_stops_the_remaining_invocations(ctx(Config)).
an_infinite_timeout_is_accepted(Config) -> ?KIT:an_infinite_timeout_is_accepted(ctx(Config)).
an_unacknowledged_outcome_survives(Config) -> ?KIT:an_unacknowledged_outcome_survives(ctx(Config)).
await_after_acknowledgement_is_unknown(Config) -> ?KIT:await_after_acknowledgement_is_unknown(ctx(Config)).
cancel_stops_a_runaway(Config) -> ?KIT:cancel_stops_a_runaway(ctx(Config)).
cleanup_capacity_refuses_admission(Config) -> ?KIT:cleanup_capacity_refuses_admission(ctx(Config)).
cleanup_runs_after_a_trap(Config) -> ?KIT:cleanup_runs_after_a_trap(ctx(Config)).
cleanup_that_cannot_finish_is_quarantined(Config) -> ?KIT:cleanup_that_cannot_finish_is_quarantined(ctx(Config)).
dead_worker_answers_with_a_value(Config) -> ?KIT:dead_worker_answers_with_a_value(ctx(Config)).
declared_snapshots_export_the_callback(Config) -> ?KIT:declared_snapshots_export_the_callback(ctx(Config)).
echo_returns_a_result(Config) -> ?KIT:echo_returns_a_result(ctx(Config)).
errors_have_the_same_structure(Config) -> ?KIT:errors_have_the_same_structure(ctx(Config)).
host_calls_are_bounded(Config) -> ?KIT:host_calls_are_bounded(ctx(Config)).
max_cleanup_actions_refuses_the_next(Config) -> ?KIT:max_cleanup_actions_refuses_the_next(ctx(Config)).
memory_pages_are_bounded(Config) -> ?KIT:memory_pages_are_bounded(ctx(Config)).
no_state_leaks_between_requests(Config) -> ?KIT:no_state_leaks_between_requests(ctx(Config)).
register_performs_what_it_cannot_record(Config) -> ?KIT:register_performs_what_it_cannot_record(ctx(Config)).
repeated_requests_leak_nothing(Config) -> ?KIT:repeated_requests_leak_nothing(ctx(Config)).
stage_refuses_a_traversal_path(Config) -> ?KIT:stage_refuses_a_traversal_path(ctx(Config)).
stage_refuses_an_absolute_path(Config) -> ?KIT:stage_refuses_an_absolute_path(ctx(Config)).
stage_refuses_an_undeclared_mount(Config) -> ?KIT:stage_refuses_an_undeclared_mount(ctx(Config)).
stage_refuses_past_the_byte_bound(Config) -> ?KIT:stage_refuses_past_the_byte_bound(ctx(Config)).
stage_refuses_past_the_file_bound(Config) -> ?KIT:stage_refuses_past_the_file_bound(ctx(Config)).
submit_is_refused_without_a_reaper(Config) -> ?KIT:submit_is_refused_without_a_reaper(ctx(Config)).
the_adapter_decides_the_stop(Config) -> ?KIT:the_adapter_decides_the_stop(ctx(Config)).
the_deadline_stops_a_runaway(Config) -> ?KIT:the_deadline_stops_a_runaway(ctx(Config)).
the_guardian_reacts_to_the_workers_death(Config) -> ?KIT:the_guardian_reacts_to_the_workers_death(ctx(Config)).
the_job_deadline_bounds_the_whole_chain(Config) -> ?KIT:the_job_deadline_bounds_the_whole_chain(ctx(Config)).
the_journal_is_unreachable_from_the_guest(Config) -> ?KIT:the_journal_is_unreachable_from_the_guest(ctx(Config)).
the_journal_survives_the_request(Config) -> ?KIT:the_journal_survives_the_request(ctx(Config)).
the_reaper_finishes_what_a_killed_guardian_left(Config) -> ?KIT:the_reaper_finishes_what_a_killed_guardian_left(ctx(Config)).
the_request_directory_is_removed(Config) -> ?KIT:the_request_directory_is_removed(ctx(Config)).
the_result_channel_has_its_own_bound(Config) -> ?KIT:the_result_channel_has_its_own_bound(ctx(Config)).
transferred_actions_run_only_when_cleanup_fails(Config) -> ?KIT:transferred_actions_run_only_when_cleanup_fails(ctx(Config)).

%%% ----------------------------------------------------- the snapshot path ---

%% `handle` adds a counter it bumps to a number `init` wrote into memory. A
%% restored instance answers the same thing every time; an instance that
%% carried state between requests counts up. This is the isolation claim and
%% the *only* way to see it from outside.
a_request_starts_from_the_image(Config) ->
    W = ?config(worker, Config),
    First = wasm_script_worker:run(W, #{}),
    ?assertMatch({ok, #{values := [_]}}, First),
    ?assertEqual(First, wasm_script_worker:run(W, #{})),
    ?assertEqual(First, wasm_script_worker:run(W, #{})),
    %% And it really is the image talking: `init` wrote 1234 and `handle` adds
    %% its first bump, so anything else means the capture did not happen.
    {ok, #{values := [V]}} = First,
    ?assertEqual(1235, V).

%% `capture_timeout` bounds one `init()`. A limits map cannot do it -- a
%% timeout there is enforced by whoever owns the instance, and an inline call
%% cannot be interrupted -- so this is what says the kernel gave the capture an
%% owner rather than running it in the worker.
a_capture_that_does_not_finish_fails_the_start(Config) ->
    Start = maps:get(start, ctx(Config)),
    T = erlang:monotonic_time(millisecond),
    Got = Start(#{init_call => ~"spin", capture_timeout => 300}),
    Took = erlang:monotonic_time(millisecond) - T,
    ?assertMatch({error, #{class := worker, kind := timeout}}, Got),
    %% Bounded by the setting, not by a test timetrap that would pass whatever
    %% the kernel did.
    ?assert(Took < 5_000).

%% Declaring the capability is a promise. A worker that started anyway would
%% invoke `handle` on an instance that never ran `init`.
a_validate_that_refuses_fails_the_start(Config) ->
    Start = maps:get(start, ctx(Config)),
    ?assertMatch({error, #{class := adapter, kind := adapter_failure}},
                 Start(#{validate => refuse})).

%% **The 90 s fix, in the gate that always runs.** A worker files the image it
%% captured and the next one reads it instead of running `init()` again.
%%
%% With a WAT reactor there is no time to measure and both workers answer the
%% same thing either way, so the assertion that matters is the **capture
%% count**: the adapter bumps it in `validate`, which runs on the capture path
%% and not on the read. Without that this case passes with the lookup deleted,
%% which is how a test that cannot fail arrives.
a_worker_starts_from_a_filed_image(Config) ->
    %% Its own directory per run: two groups run this case, and the second
    %% would otherwise read the image the first one filed.
    Dir = filename:join(?config(priv_dir, Config),
                        "images-" ++ integer_to_list(
                                       erlang:unique_integer([positive]))),
    with_store(Dir, fun() ->
        Own = own(),
        Start = maps:get(start, ctx(Config)),
        ok = fake_reactor_adapter:reset_captures(),
        {ok, W1} = Start(Own),
        First = wasm_script_worker:run(W1, #{}),
        ok = wasm_script_worker:stop(W1),
        ?assertEqual(1, fake_reactor_adapter:captures()),
        ?assertMatch([_], filelib:wildcard(filename:join(Dir, "*.img"))),
        {ok, W2} = Start(Own),
        ?assertEqual(First, wasm_script_worker:run(W2, #{})),
        %% Still one. The second worker read the file.
        ?assertEqual(1, fake_reactor_adapter:captures()),
        ok = wasm_script_worker:stop(W2)
    end).

%% Every reason a file might be unusable has the same answer, and it is to
%% capture. A corrupt one must not fail a start that would otherwise have
%% worked perfectly well.
a_worker_ignores_an_image_it_cannot_read(Config) ->
    Dir = filename:join(?config(priv_dir, Config), "bad-images"),
    with_store(Dir, fun() ->
        Own = own(),
        Start = maps:get(start, ctx(Config)),
        {ok, W1} = Start(Own),
        First = wasm_script_worker:run(W1, #{}),
        ok = wasm_script_worker:stop(W1),
        [File] = filelib:wildcard(filename:join(Dir, "*.img")),
        {ok, <<H:40/binary, B, R/binary>>} = file:read_file(File),
        ok = file:write_file(File, <<H/binary, (B bxor 255), R/binary>>),
        Before = fake_reactor_adapter:captures(),
        {ok, W2} = Start(Own),
        ?assertEqual(First, wasm_script_worker:run(W2, #{})),
        %% It captured, which is what a miss must cost and all it must cost.
        ?assertEqual(Before + 1, fake_reactor_adapter:captures()),
        ok = wasm_script_worker:stop(W2)
    end).

%% The same through a backend of your own, and this time the read is seen
%% rather than inferred: the first worker's image is gone from memory before
%% the second starts, so the second can only have it from the storage, and the
%% storage says it answered.
a_worker_starts_from_the_storage_it_is_given(Config) ->
    T = recording_image_store:new(),
    with_storage({recording_image_store, #{table => T}}, fun() ->
        Own = own(),
        Start = maps:get(start, ctx(Config)),
        ok = fake_reactor_adapter:reset_captures(),
        {ok, W1} = Start(Own),
        First = wasm_script_worker:run(W1, #{}),
        Image = worker_image(W1),
        ok = wasm_script_worker:stop(W1),
        ok = gone(Image),
        ?assertMatch([_], recording_image_store:images(T)),
        {ok, W2} = Start(Own),
        ?assertEqual(First, wasm_script_worker:run(W2, #{})),
        ?assertEqual(1, fake_reactor_adapter:captures()),
        ?assertMatch([{get, miss}, {put, ok}, {get, {ok, _}}],
                     recording_image_store:calls(T)),
        ok = wasm_script_worker:stop(W2)
    end).

%% Storage that raises on every call costs a capture per start and a line in
%% the log, and nothing else: both workers start and answer.
a_storage_that_raises_never_fails_a_worker(Config) ->
    T = recording_image_store:new(),
    ok = logger:add_handler(?MODULE, ?MODULE, #{config => #{to => self()}}),
    try
        with_storage({recording_image_store, #{table => T, raise => true}},
                     fun() ->
            Own = own(),
            Start = maps:get(start, ctx(Config)),
            ok = fake_reactor_adapter:reset_captures(),
            {ok, W1} = Start(Own),
            First = wasm_script_worker:run(W1, #{}),
            Image = worker_image(W1),
            ok = wasm_script_worker:stop(W1),
            ok = gone(Image),
            {ok, W2} = Start(Own),
            ?assertEqual(First, wasm_script_worker:run(W2, #{})),
            ?assertEqual(2, fake_reactor_adapter:captures()),
            ok = wasm_script_worker:stop(W2)
        end)
    after
        logger:remove_handler(?MODULE)
    end,
    ?assert(said(<<"snapshot storage">>)).

%% What restarting a node does: the first emulator captures and files, and a
%% second one, which never saw the image in memory, starts from the file and
%% captures nothing.
a_second_vm_starts_from_the_first_ones_file(Config) ->
    Dir = fresh_dir(Config, "two-vms"),
    Home = fresh_dir(Config, "two-vms-home"),
    [{First, 1}, {Second, 0}] =
        [fresh_vm:call(Home, ?MODULE, worker_in_this_vm, [Dir])
         || _ <- [1, 2]],
    ?assertMatch({ok, _}, First),
    ?assertEqual(First, Second),
    ?assertMatch([_], filelib:wildcard(filename:join(Dir, "*.img"))).

%% In the emulator `fresh_vm' started: a worker over files in `Dir', asked
%% once and stopped, and how many captures that took.
worker_in_this_vm(Dir) ->
    {ok, _} = application:ensure_all_started(wasm),
    ok = application:set_env(wasm, snapshot_storage,
                             {wasm_snapshot_storage_file, #{dir => Dir}}),
    ok = fake_reactor_adapter:reset_captures(),
    {ok, W} = wasm_script_worker:start_link(fake_reactor_adapter,
                                            #{root => scratch}),
    Answer = wasm_script_worker:run(W, #{}),
    ok = wasm_script_worker:stop(W),
    {Answer, fake_reactor_adapter:captures()}.

%%% ------------------------------------------------ the CPython image key ---
%%
%% `init()' imports from the standard library, so a CPython image is of the
%% library as much as of the interpreter, and the worker files it under a key
%% that covers the adapter's compatibility key. These read that key where the
%% adapter builds it, at capture and at every request, without running CPython:
%% the key does not depend on which module the artifact loads, so a small one
%% stands in for the interpreter.

%% Another byte, another file: another key. The same tree read twice: the same
%% key, or no image would ever be found again. And the key a request restores
%% with is the one the image was captured with, or every restore is refused.
the_cpython_key_follows_its_library(Config) ->
    Lib = fresh_dir(Config, "pylib"),
    ok = put_lib(Lib, [{"os.py", ~"import sys\n"},
                       {"encodings/utf_8.py", ~"codec = 1\n"}]),
    K1 = cpython_key(Lib),
    ?assertNotEqual(undefined, K1),
    ?assertEqual(K1, cpython_key(Lib)),
    ok = put_lib(Lib, [{"encodings/utf_8.py", ~"codec = 2\n"}]),
    K2 = cpython_key(Lib),
    ?assertNotEqual(K1, K2),
    ok = put_lib(Lib, [{"json/__init__.py", ~""}]),
    ?assertNotEqual(K2, cpython_key(Lib)).

%% A library with a file the node cannot read has no key, and an image without
%% a key is never filed.
a_cpython_library_it_cannot_read_gives_no_key(Config) ->
    Lib = fresh_dir(Config, "pylib-unreadable"),
    ok = put_lib(Lib, [{"os.py", ~"import sys\n"}, {"secret.py", ~"x = 1\n"}]),
    Secret = filename:join(Lib, "secret.py"),
    ok = file:change_mode(Secret, 8#000),
    try
        case file:read_file(Secret) of
            {ok, _} ->
                {skip, "this user reads a file of mode 000"};
            {error, _} ->
                ?assertEqual(undefined, cpython_key(Lib)),
                ?assertEqual(undefined,
                             wasm_snapshot_store:key(<<0:256>>, ~"v",
                                                     cpython_key(Lib), 1))
        end
    after
        file:change_mode(Secret, 8#600)
    end.

%% The digest runs beside the module load, in processes of its own. A load
%% that fails stops it, and no answer from it reaches the caller's mailbox
%% afterwards, where a worker would read it as a message of its own.
a_cpython_artifact_that_fails_leaves_nothing_behind(Config) ->
    Lib = fresh_dir(Config, "pylib-failed"),
    ok = put_lib(Lib, [{"m" ++ integer_to_list(I) ++ ".py", ~"x = 1\n"}
                       || I <- lists:seq(1, 64)]),
    Missing = filename:join(Lib, "no-such-interpreter.wasm"),
    ?assertMatch({error, _},
                 wasm_python:artifact(#{path => Missing, lib => Lib})),
    timer:sleep(200),
    ?assertEqual({messages, []}, process_info(self(), messages)).

put_lib(Lib, Files) ->
    lists:foreach(fun({Rel, Bytes}) ->
                      Path = filename:join(Lib, Rel),
                      ok = filelib:ensure_dir(Path),
                      ok = file:write_file(Path, Bytes)
                  end, Files).

%% The compatibility key of a CPython worker over `Lib', as its capture sees
%% it, after checking that a request's import set carries the same one.
cpython_key(Lib) ->
    Path = filename:join([wasm_spec_runner:fixtures_dir(), "snapshot",
                          "reactor.wasm"]),
    {ok, A} = wasm_python:artifact(#{path => Path, lib => Lib}),
    #{imports := #{compatibility_key := Key}} =
        wasm_python:snapshot_capability(A),
    Env = #{mounts => #{ro => #{host_dir => Lib}},
            channels => #{stdout => none, stderr => none, result => none},
            stage => fun(_, _, _) -> ok end},
    {ok, #{imports := #{compatibility_key := Key}}, _} =
        wasm_python:prepare(#{}, A, Env),
    Key.

%%% ------------------------------------------------- one image for a pool ---
%%
%% Workers started with the same adapter and options share one image, with
%% nothing asked for it: the first loads or captures it, the others hold it.
%% These count what a pool holds from outside: captures through the adapter,
%% files in the store, holders through the image's owner, and the node's
%% charge.

pool_cases() ->
    [a_pool_started_at_once_captures_once,
     a_pool_started_one_by_one_shares_one_image,
     other_options_or_another_module_get_their_own_image,
     the_image_goes_with_its_last_worker,
     a_failed_capture_is_tried_again_by_the_next_worker,
     a_dead_worker_leaves_the_rest_sharing,
     the_documented_pool_restarts_as_supervised].

%% Four workers on a missing image, started together: one capture, one file,
%% one image held by the four, and one image's bytes charged.
a_pool_started_at_once_captures_once(Config) ->
    Own = own(),
    Dir = fresh_dir(Config, "pool-images"),
    with_store(Dir, fun() ->
        ok = fake_reactor_adapter:reset_captures(),
        Before = wasm_snapshot_owner:charged(),
        Ws = start_together(fake_reactor_adapter, Own, 4),
        [Image] = lists:usort([worker_image(W) || W <- Ws]),
        ?assertEqual(1, fake_reactor_adapter:captures()),
        ?assertMatch([_], filelib:wildcard(filename:join(Dir, "*.img"))),
        ?assertEqual(4, holders_of(Image)),
        ?assertEqual(wasm_snapshot:bytes(Image),
                     wasm_snapshot_owner:charged() - Before),
        Answers = [wasm_script_worker:run(W, #{}) || W <- Ws],
        ?assertEqual([{ok, #{values => [1235]}}], lists:usort(Answers)),
        [ok = wasm_script_worker:stop(W) || W <- Ws],
        ok = charge_back_to(Before)
    end).

%% Without a store, one by one: the second worker holds the first's image
%% rather than capturing again.
a_pool_started_one_by_one_shares_one_image(_Config) ->
    Own = own(),
    ok = fake_reactor_adapter:reset_captures(),
    {ok, W1} = wasm_script_worker:start_link(fake_reactor_adapter, Own),
    {ok, W2} = wasm_script_worker:start_link(fake_reactor_adapter, Own),
    Image = worker_image(W1),
    ?assertEqual(Image, worker_image(W2)),
    ?assertEqual(1, fake_reactor_adapter:captures()),
    ?assertEqual(2, holders_of(Image)),
    [ok = wasm_script_worker:stop(W) || W <- [W1, W2]].

%% Other options, another adapter, and a module whose bytes changed under the
%% same path: each gets an image of its own.
other_options_or_another_module_get_their_own_image(Config) ->
    Path = filename:join(?config(priv_dir, Config), "changing.wasm"),
    {ok, Bytes} = file:read_file(
                    filename:join([wasm_spec_runner:fixtures_dir(),
                                   "snapshot", "reactor.wasm"])),
    ok = file:write_file(Path, Bytes),
    Base = (own())#{path => Path},
    {ok, W} = wasm_script_worker:start_link(fake_reactor_adapter, Base),
    Image = worker_image(W),
    {ok, Other} = wasm_script_worker:start_link(
                    fake_reactor_adapter, Base#{lib => "other"}),
    {ok, Floor} = wasm_script_worker:start_link(fake_floor_adapter,
                                                Base),
    %% The same module with a custom section after it: the same behaviour,
    %% another hash, so another store key.
    ok = file:write_file(Path, <<Bytes/binary, 0, 2, 1, $x>>),
    {ok, Changed} = wasm_script_worker:start_link(fake_reactor_adapter,
                                                  Base),
    Images = [worker_image(X) || X <- [Other, Floor, Changed]],
    ?assertEqual([], [I || I <- Images, I =:= Image]),
    ?assertEqual(1, holders_of(Image)),
    [ok = wasm_script_worker:stop(X) || X <- [W, Other, Floor, Changed]].

%% The image is freed with the last worker that holds it, and the next start
%% builds another rather than reaching for the freed one.
the_image_goes_with_its_last_worker(_Config) ->
    Own = own(),
    Before = wasm_snapshot_owner:charged(),
    [W1, W2] = start_together(fake_reactor_adapter, Own, 2),
    Image = worker_image(W1),
    ok = wasm_script_worker:stop(W1),
    ?assertEqual({ok, #{values => [1235]}}, wasm_script_worker:run(W2, #{})),
    ok = wasm_script_worker:stop(W2),
    ok = gone(Image),
    ok = charge_back_to(Before),
    {ok, W3} = wasm_script_worker:start_link(fake_reactor_adapter, Own),
    ?assertNotEqual(wasm_snapshot:owner(Image),
                    wasm_snapshot:owner(worker_image(W3))),
    ?assertEqual({ok, #{values => [1235]}}, wasm_script_worker:run(W3, #{})),
    ok = wasm_script_worker:stop(W3).

%% A capture that does not finish fails its own start only: the next worker
%% captures again, and nothing is left held.
a_failed_capture_is_tried_again_by_the_next_worker(_Config) ->
    Before = wasm_snapshot_owner:charged(),
    Opts = (own())#{init_call => ~"spin", capture_timeout => 300},
    process_flag(trap_exit, true),
    ?assertMatch({error, #{class := worker, kind := timeout}},
                 wasm_script_worker:start_link(fake_reactor_adapter, Opts)),
    ?assertMatch({error, #{class := worker, kind := timeout}},
                 wasm_script_worker:start_link(fake_reactor_adapter, Opts)),
    process_flag(trap_exit, false),
    ok = charge_back_to(Before).

%% Three workers on one capture, held at its gate. A waiting worker killed
%% takes nothing with it, and a builder killed hands its build to a worker
%% still waiting: the rest capture once and share the image.
a_dead_worker_leaves_the_rest_sharing(_Config) ->
    ok = fake_reactor_adapter:reset_captures(),
    Opts = (own())#{validate => {gate, self()}},
    Test = self(),
    Start = fun() ->
                    spawn(fun() ->
                                  Test ! {started, self(),
                                          wasm_script_worker:start_link(
                                            fake_reactor_adapter, Opts)},
                                  receive stop -> ok end
                          end)
            end,
    Builder = Start(),
    Gate1 = receive {gate, G1} -> G1 after 10000 -> ct:fail(no_capture) end,
    [Waiter, Last] = [Start(), Start()],
    ok = queued(2),
    exit(Waiter, kill),
    ok = queued(1),
    exit(Builder, kill),
    Gate2 = receive {gate, G2} -> G2 after 10000 -> ct:fail(no_handover) end,
    ?assertNotEqual(Gate1, Gate2),
    Next = Start(),
    ok = queued(1),
    Gate2 ! go,
    Ws = [receive {started, P, {ok, W}} -> W after 10000 -> ct:fail(no_start) end
          || P <- [Last, Next]],
    [Image] = lists:usort([worker_image(W) || W <- Ws]),
    ?assertEqual(1, fake_reactor_adapter:captures()),
    ?assertEqual(2, holders_of(Image)),
    [ok = wasm_script_worker:stop(W) || W <- Ws],
    [P ! stop || P <- [Last, Next]],
    ok = gone(Image).

%% Until the one build in the image registry has `N' workers waiting on it.
queued(N) -> queued(N, 500).

queued(N, 0) -> ct:fail({not_queued, N, sys:get_state(wasm_worker_images)});
queued(N, Left) ->
    {s, Keys, _Mons} = sys:get_state(wasm_worker_images),
    case [length(Ws) || {building, _, _, Ws} <- maps:values(Keys)] of
        [N] -> ok;
        _   -> timer:sleep(10), queued(N, Left - 1)
    end.

%% The pool `docs/scripting.md' shows, compiled from the guide itself so the
%% example cannot drift from what is tested: three workers on one image, and
%% a killed worker restarts alone, on the image the others hold.
the_documented_pool_restarts_as_supervised(_Config) ->
    ok = load_guide_modules("scripting.md", [my_pool_sup]),
    {ok, Sup} = my_pool_sup:start_link(fake_reactor_adapter,
                                       (own())#{root => scratch}, 3),
    unlink(Sup),
    try
        Ws = [child(Sup, {worker, I}) || I <- [1, 2, 3]],
        [Image] = lists:usort([worker_image(W) || W <- Ws]),
        ?assertEqual(3, holders_of(Image)),
        [Wa, Wb, Wc] = Ws,
        exit(Wb, kill),
        Wb2 = restarted(Sup, {worker, 2}, Wb),
        ?assertEqual({Wa, Wc}, {child(Sup, {worker, 1}), child(Sup, {worker, 3})}),
        ?assertEqual(Image, worker_image(Wb2)),
        ?assertEqual(3, holders_of(Image)),
        [?assertEqual({ok, #{values => [1235]}},
                      wasm_script_worker:run(W, #{})) || W <- [Wa, Wb2, Wc]]
    after
        Mon = erlang:monitor(process, Sup),
        exit(Sup, shutdown),
        receive {'DOWN', Mon, process, Sup, _} -> ok end
    end.

%%% ------------------------------------------- the artifact, loaded aside ---
%%
%% A worker does little after it starts and is rarely collected, so a module
%% file read in its own process stayed referenced for the worker's life: 30 MB
%% per idle CPython worker. The module here is padded with a custom section so
%% its file is a binary of a size nothing else has.

loader_cases() ->
    [a_worker_keeps_no_module_file,
     the_worker_holds_the_module_claim,
     a_failed_artifact_load_leaves_no_claim].

%% A plain start, a start on a shared image and a start with no image at
%% all: none of the workers references the file once it is up.
a_worker_keeps_no_module_file(Config) ->
    {Path, Size} = padded_module(Config),
    Opts = #{path => Path},
    {ok, Plain} = wasm_script_worker:start_link(fake_reactor_adapter, Opts),
    {ok, Pooled} = wasm_script_worker:start_link(fake_reactor_adapter, Opts),
    {ok, Bare} = wasm_script_worker:start_link(fake_recording_adapter, Opts),
    Ws = [Plain, Pooled, Bare],
    ?assertEqual([], [W || W <- Ws, references_binary_of(W, Size)]),
    [?assertMatch({ok, _}, wasm_script_worker:run(W, #{})) || W <- Ws],
    [ok = wasm_script_worker:stop(W) || W <- Ws].

%% With no image to hold the module for it, the worker's own claim is all that
%% keeps the module resident once the loader is gone: it is the worker's, and
%% a request still instantiates.
the_worker_holds_the_module_claim(Config) ->
    {Path, _Size} = padded_module(Config),
    {ok, Bytes} = file:read_file(Path),
    H = {wasm_module, crypto:hash(sha256, Bytes)},
    {Got, Spawned} = spawned_by(fun() ->
                         wasm_script_worker:start_link(fake_recording_adapter,
                                                       #{path => Path})
                     end, [set_on_spawn]),
    {ok, W} = Got,
    Loaders = [Pid || Pid <- Spawned, Pid =/= W],
    ?assertNotEqual([], Loaders),
    ?assertEqual([], [Pid || Pid <- Loaders, is_process_alive(Pid)]),
    ok = no_claims(Loaders),
    ?assertEqual({ok, [{H, 1}]}, wasm_module_cache:claims(W)),
    ?assertMatch({ok, _}, wasm_module_cache:get(H)),
    ?assertMatch({ok, _}, wasm_script_worker:run(W, #{})),
    ok = wasm_script_worker:stop(W),
    ok = evicted(H).

%% An artifact that loads its module and then refuses, and one that raises:
%% each start answers what it answered when the load ran in the worker, and
%% no claim is left behind on the module.
a_failed_artifact_load_leaves_no_claim(Config) ->
    {Path, _Size} = padded_module(Config),
    {ok, Bytes} = file:read_file(Path),
    H = {wasm_module, crypto:hash(sha256, Bytes)},
    {Got, Spawned} = spawned_by(fun() ->
                         wasm_script_worker:start_link(
                           fake_reactor_adapter,
                           #{path => Path, fail_after_load => true})
                     end, [set_on_spawn]),
    ?assertEqual({error, wasm_worker_error:adapter(
                           adapter_failure, ~"refused after load", #{})},
                 Got),
    ?assertMatch([_, _ | _], Spawned),
    ?assertEqual([], [Pid || Pid <- Spawned, is_process_alive(Pid)]),
    ok = no_claims(Spawned),
    ok = evicted(H),
    Missing = filename:join(?config(priv_dir, Config), "missing.wasm"),
    ?assertMatch({error, {{badmatch, {error, enoent}}, [_ | _]}},
                 wasm_script_worker:start_link(fake_reactor_adapter,
                                               #{path => Missing})).

%%% ---------------------------------------------------------- pool helpers ---

%% N workers started at the same moment, each from a process of its own.
start_together(Adapter, Opts, N) ->
    Test = self(),
    Ps = [spawn(fun() ->
                        Got = wasm_script_worker:start_link(Adapter, Opts),
                        Test ! {started, self(), Got},
                        receive stop -> ok end
                end) || _ <- lists:seq(1, N)],
    %% A worker outlives a starter that exits normally.
    [receive {started, P, {ok, W}} -> P ! stop, W
     after 30000 -> ct:fail(no_start)
     end || P <- Ps].

%% Options no other worker in the suite has, so a case's workers share an
%% image with each other and with nothing else.
own() -> #{case_tag => erlang:unique_integer([positive])}.

%% The image a worker holds, read from its state by position: this suite is
%% looking at what it holds.
worker_image(W) -> element(10, sys:get_state(W)).

holders_of(Image) ->
    wasm_snapshot_owner:holders(wasm_snapshot:owner(Image)).

fresh_dir(Config, Name) ->
    filename:join(?config(priv_dir, Config),
                  Name ++ "-" ++ integer_to_list(
                                   erlang:unique_integer([positive]))).

%% What `F' answers, and every process the caller spawned while it ran. The
%% trace goes to a collector: a process tracing itself is sent nothing.
spawned_by(F) -> spawned_by(F, []).

%% With `[set_on_spawn]', what those processes spawned as well.
spawned_by(F, Flags) ->
    Self = self(),
    C = spawn_link(fun() -> collect([]) end),
    1 = erlang:trace(Self, true, [procs, {tracer, C} | Flags]),
    Got = try F() after erlang:trace(Self, false, [procs | Flags]) end,
    Ref = erlang:trace_delivered(Self),
    receive {trace_delivered, Self, Ref} -> ok end,
    C ! {spawned, Self},
    receive {spawned, C, Pids} -> {Got, Pids} end.

collect(Acc) ->
    receive
        {trace, _, spawn, Pid, _} -> collect([Pid | Acc]);
        {spawned, From} -> From ! {spawned, self(), Acc};
        _Other -> collect(Acc)
    end.

%% The module cache drops a dead process's claims when it sees the `DOWN',
%% which is not ordered with this process's own, so it is given a moment.
no_claims(Pids) -> no_claims(Pids, 100).

no_claims(Pids, 0) ->
    ct:fail({claims_held, [P || P <- Pids, maps:is_key(P, claims())]});
no_claims(Pids, N) ->
    Claims = claims(),
    case [P || P <- Pids, maps:is_key(P, Claims)] of
        [] -> ok;
        _  -> timer:sleep(10), no_claims(Pids, N - 1)
    end.

%% The snapshot fixture with a 1 MB custom section after it, under a name of
%% its own so its hash is new: the same behaviour, a file nothing else holds.
padded_module(Config) ->
    {ok, Bytes} = file:read_file(
                    filename:join([wasm_spec_runner:fixtures_dir(),
                                   "snapshot", "reactor.wasm"])),
    Tag = integer_to_binary(erlang:unique_integer([positive])),
    Payload = <<(byte_size(Tag)), Tag/binary, 0:(1 bsl 23)>>,
    Padded = <<Bytes/binary, 0, (leb(byte_size(Payload)))/binary,
               Payload/binary>>,
    Path = filename:join(?config(priv_dir, Config),
                         <<"padded-", Tag/binary, ".wasm">>),
    ok = file:write_file(Path, Padded),
    {Path, byte_size(Padded)}.

leb(N) when N < 128 -> <<N>>;
leb(N) -> <<(N band 127 bor 128), (leb(N bsr 7))/binary>>.

references_binary_of(Pid, Size) ->
    {binary, Bins} = process_info(Pid, binary),
    lists:keymember(Size, 2, Bins).

%% Resident no more once its last holder is gone; the `DOWN' that drops a
%% claim reaches the cache after the holder's exit.
evicted(H) -> evicted(H, 100).

evicted(H, 0) ->
    ct:fail({still_resident, H, wasm_module_cache:get(H)});
evicted(H, N) ->
    case wasm_module_cache:get(H) of
        {error, not_loaded} -> ok;
        {ok, _} -> timer:sleep(10), evicted(H, N - 1)
    end.

%% `#state.claims' of `wasm_module_cache', by position.
claims() -> element(4, sys:get_state(wasm_module_cache)).

charge_back_to(Before) -> charge_back_to(Before, 200).

charge_back_to(Before, 0) ->
    ct:fail({still_charged, wasm_snapshot_owner:charged() - Before});
charge_back_to(Before, N) ->
    case wasm_snapshot_owner:charged() of
        Before -> ok;
        _      -> timer:sleep(10), charge_back_to(Before, N - 1)
    end.

gone(Image) -> gone(Image, 200).

gone(Image, 0) -> ct:fail({still_held, holders_of(Image)});
gone(Image, N) ->
    case holders_of(Image) of
        gone -> ok;
        _    -> timer:sleep(10), gone(Image, N - 1)
    end.

child(Sup, Id) ->
    hd([Pid || {I, Pid, _, _} <- supervisor:which_children(Sup), I =:= Id,
               is_pid(Pid)]).

%% The child under `Id', once it is a live process other than `Old'.
restarted(Sup, Id, Old) -> restarted(Sup, Id, Old, 500).

restarted(_Sup, Id, _Old, 0) -> ct:fail({not_restarted, Id});
restarted(Sup, Id, Old, N) ->
    case [P || {I, P, _, _} <- supervisor:which_children(Sup), I =:= Id,
               is_pid(P), P =/= Old] of
        [New] -> New;
        []    -> timer:sleep(10), restarted(Sup, Id, Old, N - 1)
    end.

%% Compile the guide's own module blocks and load them: the blocks whose text
%% starts with `-module(Name).' for each name asked for.
load_guide_modules(Guide, Names) ->
    Text = read_guide(Guide),
    Blocks = re:split(Text, "```erlang\n", [{return, binary}]),
    Sources = [hd(binary:split(B, <<"```">>)) || B <- tl(Blocks)],
    Dir = filename:join(code:lib_dir(wasm), "guide_modules"),
    ok = filelib:ensure_path(Dir),
    [begin
         Head = <<"-module(", (atom_to_binary(Name))/binary, ").">>,
         [Src] = [S || S <- Sources, binary:match(S, Head) =/= nomatch],
         Path = filename:join(Dir, atom_to_list(Name) ++ ".erl"),
         ok = file:write_file(Path, Src),
         {ok, Name, Bin} = compile:file(Path, [binary, return_errors]),
         {module, Name} = code:load_binary(Name, Path, Bin)
     end || Name <- Names],
    ok.

%%% ------------------------------------------------------- fresh memory ---
%%
%% A default worker restores every request from the image and carries nothing
%% from one request's instance to the next.

fresh_memory_cases() ->
    [the_next_restore_shares_nothing_with_the_last].

%% Nothing a request wrote is seen by the next, no reservation is held between
%% requests, and the two restores share no array: sharing one would be the old
%% recycling, which kept the chunks a request had not written.
the_next_restore_shares_nothing_with_the_last(Config) ->
    W = two_page_worker(Config, #{}),
    First = wasm_script_worker:run(W, #{}),
    {C0, Seen0} = restored(),
    ?assertEqual([], kept_holds()),
    ?assertEqual(First, wasm_script_worker:run(W, #{})),
    {C1, Seen1} = restored(),
    ?assertEqual({0, 0}, {Seen0, Seen1}),
    ?assertEqual([], [C || C <- C1, lists:member(C, C0)]),
    ?assertEqual([], kept_holds()),
    ok = wasm_script_worker:stop(W).

%% The reactor with two pages instead of one, so one page can be written and
%% one left alone. Patched rather than committed: it is the same module with a
%% different minimum.
two_page_worker(Config, Opts) ->
    {ok, Bytes} = file:read_file(
                    filename:join([wasm_spec_runner:fixtures_dir(),
                                   "snapshot", "reactor.wasm"])),
    [A, B] = binary:split(Bytes, <<5, 3, 1, 0, 1>>),
    Path = filename:join(?config(priv_dir, Config), "reactor2.wasm"),
    ok = file:write_file(Path, <<A/binary, 5, 3, 1, 0, 2, B/binary>>),
    Self = self(),
    Hook = fun(Inst) ->
               #mut{mems = {Mem}} = wasm_instance:mut(Inst),
               %% The arrays: chunks past any image placeholder, and the
               %% page table. An image's pages are shared on purpose and are
               %% not arrays.
               Chunks = [C || C <- [element(?MEM_IMG_BYTES + 2, Mem)
                                    | tuple_to_list(element(?MEM_CHUNKS, Mem))],
                              not is_atom(C)],
               {ok, <<Seen>>} = wasm:read_memory(Inst, 65536, 1),
               ok = wasm:write_memory(Inst, 65536, <<7>>),
               Self ! {restored, Chunks, Seen},
               ok
           end,
    {ok, W} = start(Config, ?config(root, Config),
                    Opts#{path => Path, on_restore => Hook}),
    W.

restored() ->
    receive {restored, Chunks, Seen} -> {Chunks, Seen}
    after 5_000 -> ct:fail(no_restore)
    end.

%% Holders that are memory kept between requests, whichever worker would hold
%% them. Read by position rather than by the row's whole shape, so a row that
%% grew a field is still looked at instead of silently skipped.
kept_holds() ->
    Rows = ets:tab2list(wasm_holders),
    lists:sort([T || Row <- Rows, tuple_size(Row) >= 4,
                     Hs <- [element(4, Row)], is_map(Hs),
                     {recycle, _} = T <- maps:keys(Hs)]).

%%% -------------------------------------------------------- compiled mode ---

%% A finite `fuel' is metering the caller asked for, and the tier gives it up by
%% construction, so the two together cannot mean what they say. Every release
%% before this one started such a worker and interpreted it without a word.
compiled_with_a_finite_fuel_refuses_to_start(Config) ->
    Root = ?config(root, Config),
    ?assertEqual({error, {bad_option, compiled, #{fuel => 1_000_000}}},
                 start(Config, Root, #{compiled => true,
                                       limits => #{fuel => 1_000_000}})),
    ?assertEqual({error, {bad_option, compiled, yes}},
                 start(Config, Root, #{compiled => yes})),
    %% Infinite fuel said twice is not a conflict, and `false' is no option.
    {ok, W} = start(Config, Root, #{compiled => true,
                                    limits => #{fuel => infinity}}),
    ok = wasm_script_worker:stop(W),
    {ok, W2} = start(Config, Root, #{compiled => false}),
    ok = wasm_script_worker:stop(W2).

%%% ------------------------------------------------------- native engine ---

%% The group asks for `execution => native', and a request is answered by the
%% engine with what a worker the interpreter runs answers. A top-level
%% `execution' wins over the group's.
a_native_worker_runs_its_requests_in_the_engine(Config) ->
    W = ?config(worker, Config),
    {Native, Runs} = engine_runs(fun() -> wasm_script_worker:run(W, #{}) end),
    ?assert(Runs >= 1, no_engine_entry),
    {ok, E} = start(Config, ?config(root, Config), #{execution => erlang}),
    {Erlang, None} = engine_runs(fun() -> wasm_script_worker:run(E, #{}) end),
    ?assertEqual(0, None),
    ?assertEqual(Erlang, Native),
    ?assertEqual({ok, #{values => [1235]}}, Native),
    ok = wasm_script_worker:stop(E).

%% The capture runs where the requests do: the guest's `init' is entered in
%% the engine, before any request.
a_native_worker_captures_in_the_engine(Config) ->
    Start = maps:get(start, ctx(Config)),
    with_store(fresh_dir(Config, "native-capture"), fun() ->
        ok = fake_reactor_adapter:reset_captures(),
        {{ok, W}, Runs} = engine_runs(fun() -> Start(own()) end),
        ?assertEqual(1, fake_reactor_adapter:captures()),
        ?assert(Runs >= 1, no_engine_entry),
        ok = wasm_script_worker:stop(W)
    end).

%% An image does not say which execution captured it, so the file one worker
%% wrote serves a worker of the other execution without a capture, in both
%% directions: both answer the same, and only the native one enters the
%% engine.
an_image_one_execution_filed_serves_the_other(Config) ->
    Start = maps:get(start, ctx(Config)),
    [with_store(fresh_dir(Config, "cross"), fun() ->
         Own = own(),
         ok = fake_reactor_adapter:reset_captures(),
         {ok, W1} = Start(Own#{execution => First}),
         {Answer, Runs1} =
             engine_runs(fun() -> wasm_script_worker:run(W1, #{}) end),
         ok = wasm_script_worker:stop(W1),
         ?assertEqual(1, fake_reactor_adapter:captures()),
         {ok, W2} = Start(Own#{execution => Second}),
         {Again, Runs2} =
             engine_runs(fun() -> wasm_script_worker:run(W2, #{}) end),
         ?assertEqual({ok, #{values => [1235]}}, Answer),
         ?assertEqual(Answer, Again),
         ?assertEqual({First, Second, 1},
                      {First, Second, fake_reactor_adapter:captures()}),
         ?assertEqual({entered, First == native, Second == native},
                      {entered, Runs1 > 0, Runs2 > 0}),
         ok = wasm_script_worker:stop(W2)
     end) || {First, Second} <- [{erlang, native}, {native, erlang}]],
    ok.

%% Each request's instance is restored onto a native memory when the worker
%% asks for one, by `execution => native' or by `memory => native', and on
%% the compiled tier as well as the interpreter.
a_request_restores_onto_the_memory_asked(Config) ->
    Self = self(),
    Seen = fun(Inst) ->
                   #mut{mems = {M}} = wasm_instance:mut(Inst),
                   Self ! {memory_kind, wasm_memory:kind(M)},
                   ok
           end,
    Root = ?config(root, Config),
    Group = proplists:get_value(worker_opts, Config, #{}),
    Tiers = case Group of
                #{execution := native} -> [#{}];
                _ -> [#{}, #{compiled => true,
                             limits => #{fuel => infinity}}]
            end,
    [begin
         {ok, W} = start(Config, Root, Tier#{on_restore => Seen}),
         ?assertEqual({ok, #{values => [1235]}},
                      wasm_script_worker:run(W, #{})),
         ?assertEqual({Tier, native},
                      {Tier, receive {memory_kind, K} -> K
                             after 5_000 -> none
                             end}),
         ok = wasm_script_worker:stop(W)
     end || Tier <- Tiers],
    ok.

%% The engine takes the compiled tier's place, so asking for both cannot mean
%% what it says and is refused, whichever way `execution' is given. A
%% `compile' inside `limits' is left to the engine to ignore, as it is for an
%% instance.
native_execution_refuses_compiled(Config) ->
    Root = ?config(root, Config),
    Refused = {error, {bad_option, compiled, #{execution => native}}},
    ?assertEqual(Refused, start(Config, Root, #{execution => native,
                                                compiled => true})),
    ?assertEqual(Refused, start(Config, Root,
                                #{compiled => true,
                                  limits => #{execution => native}})),
    {ok, W} = start(Config, Root, #{execution => erlang, compiled => true,
                                    limits => #{execution => native}}),
    ok = wasm_script_worker:stop(W),
    case wasm_vm:available() of
        true ->
            {ok, W2} = start(Config, Root,
                             #{execution => native,
                               limits => #{compile => true,
                                           fuel => infinity}}),
            ?assertEqual({ok, #{values => [1235]}},
                         wasm_script_worker:run(W2, #{})),
            ok = wasm_script_worker:stop(W2);
        false ->
            ok
    end.

%% A value the runtime does not have is refused by name, and so is a memory 0
%% of the default kind under the engine, which reads only a native one.
an_execution_or_memory_it_does_not_have_refuses_to_start(Config) ->
    Root = ?config(root, Config),
    ?assertEqual({error, {bad_option, execution, bogus}},
                 start(Config, Root, #{execution => bogus})),
    ?assertEqual({error, {bad_option, execution, bogus}},
                 start(Config, Root, #{limits => #{execution => bogus}})),
    ?assertEqual({error, {bad_option, memory, sparse}},
                 start(Config, Root, #{memory => sparse})),
    ?assertEqual({error, {bad_option, memory, #{execution => native}}},
                 start(Config, Root, #{memory => words64,
                                       execution => native})).

%% A worker that asks for the engine on a node without it does not start, and
%% says why.
a_native_worker_needs_the_engine(Config) ->
    Key = {wasm_mem_nif, vm},
    Was = persistent_term:get(Key, false),
    persistent_term:put(Key, false),
    try
        ?assertMatch({error,
                      #{class := runtime,
                        ctx := #{error := #{kind := native_unavailable}}}},
                     start(Config, ?config(root, Config),
                           #{execution => native}))
    after
        persistent_term:put(Key, Was)
    end.

%% How many runs the engine started while `Fun' ran, in any process.
engine_runs(Fun) ->
    {module, _} = code:ensure_loaded(wasm_mem_nif),
    MFA = {wasm_mem_nif, vm_start, 8},
    1 = erlang:trace_pattern(MFA, true, [call_count]),
    _ = erlang:trace_pattern(MFA, restart, [call_count]),
    R = Fun(),
    {call_count, N} = erlang:trace_info(MFA, call_count),
    _ = erlang:trace_pattern(MFA, false, [call_count]),
    {R, N}.

%%% ------------------------------------------------- the runner heap floor ---
%%
%% `runner_min_heap_words' is a floor on the request runner's heap, and the
%% reason it exists is that a restored instance keeps almost nothing on that
%% heap -- the module is a cache handle, the memories are `atomics' pages --
%% so the collector sizes the runner a 233-word heap and collects through the
%% request dozens of times. `test/audit/PERF.md' has the measurements and
%% `docs/tuning.md' is how to find the number for a guest.
%%
%% None of the cases here asserts a time. What they assert is that the number
%% resolves the way the policy says and that it reaches the process that runs
%% the guest, which is a claim a suite can hold at any load average.

%% Pure: no worker, no reaper, no adapter. Two different set values, because
%% one value cannot tell a setting being read from a constant that matches it.
a_runner_heap_floor_is_resolved_and_reported(_Config) ->
    Limits = #{max_heap_words => 8 * 1024 * 1024},
    ?assertEqual({0, ok}, wasm_script_worker:runner_heap_words(#{}, Limits)),
    ?assertEqual({0, ok}, wasm_script_worker:runner_heap_words(
                            #{runner_min_heap_words => 0}, Limits)),
    ?assertEqual({100_000, ok},
                 wasm_script_worker:runner_heap_words(
                   #{runner_min_heap_words => 100_000}, Limits)),
    ?assertEqual({200_000, ok},
                 wasm_script_worker:runner_heap_words(
                   #{runner_min_heap_words => 200_000}, Limits)),
    %% Nothing that is not a heap size becomes one. A floor taken literally
    %% from a float or a negative number is a `badarg' from `spawn_opt', which
    %% is a worker whose every request dies at creation.
    [?assertMatch({0, {bad, Bad}},
                  wasm_script_worker:runner_heap_words(
                    #{runner_min_heap_words => Bad}, Limits))
     || Bad <- [-1, 1.5, unlimited, ~"200000", 1 bsl 59]],
    %% Below the emulator's own minimum is not a floor either.
    {min_heap_size, Min} = erlang:system_info(min_heap_size),
    ?assertMatch({0, {bad, _}},
                 wasm_script_worker:runner_heap_words(
                   #{runner_min_heap_words => Min - 1}, Limits)),
    %% The ceiling is read from the limits and the headroom is real: half the
    %% ceiling fits, more than half does not.
    Small = #{max_heap_words => 400_000},
    ?assertEqual({200_000, ok},
                 wasm_script_worker:runner_heap_words(
                   #{runner_min_heap_words => 200_000}, Small)),
    ?assertEqual({0, {no_room, 400_000}},
                 wasm_script_worker:runner_heap_words(
                   #{runner_min_heap_words => 200_001}, Small)).

%% What the shipped adapters answer, asked directly: no worker, no guest. The
%% worker cases below hold that an answer reaches the runner; this holds the
%% answers. CPython's compiled tier wants more room than its interpreter
%% (`test/audit/PERF.md', "Compiled CPython's floor, by tier"); Lua and QuickJS
%% measured one number for both. Every answer fits, with the worker's 2x
%% headroom, under the ceiling its adapter's `limits/0' sets and under the
%% untrusted preset, so none is dropped as `no_room' under either. QuickJS
%% has no `limits/0', so the preset is its only ceiling here.
the_shipped_defaults_follow_the_tier(_Config) ->
    Compiled = #{compile => true, fuel => infinity},
    Fueled = #{compile => true, fuel => 10_000_000},
    ?assertEqual(#{runner_min_heap_words => 1_500_000},
                 wasm_python:defaults(Compiled)),
    ?assertEqual(#{runner_min_heap_words => 1_000_000},
                 wasm_python:defaults(Fueled)),
    ?assertEqual(#{runner_min_heap_words => 1_000_000},
                 wasm_python:defaults(#{fuel => infinity})),
    [?assertEqual(#{runner_min_heap_words => 200_000}, M:defaults(L))
     || M <- [wasm_lua, wasm_javascript], L <- [Compiled, Fueled, #{}]],
    Ceilings = [{wasm_python, wasm_python:limits()},
                {wasm_python, wasm_limits:untrusted()},
                {wasm_lua, wasm_lua:limits()},
                {wasm_lua, wasm_limits:untrusted()},
                {wasm_javascript, wasm_limits:untrusted()}],
    [?assertMatch({W, ok} when W > 0,
                  wasm_script_worker:runner_heap_words(
                    M:defaults(Tier), maps:merge(Ceiling, Tier)))
     || {M, Ceiling} <- Ceilings, Tier <- [Compiled, #{}]].

%% That the resolved number reaches the process running the guest, which the
%% case above cannot say. The adapter reads its own flags in `decode/2', after
%% the guest has run, so this is the floor holding across the call.
%%
%% A lower bound, not equality: the emulator rounds a requested floor up to a
%% heap-size class, and 200,000 words becomes 318,187.
a_runner_gets_the_heap_floor_it_was_given(Config) ->
    Start = maps:get(start, ctx(Config)),
    {ok, W} = Start(#{runner_min_heap_words => 200_000}),
    {ok, #{runner_heap := Words}} = wasm_script_worker:run(W, #{probe => heap}),
    ?assert(Words >= 200_000),
    ok = wasm_script_worker:stop(W).

%% Off unless set, and "off" means the emulator's default rather than some
%% number of this module's own. Without this, hardcoding any floor passes
%% every other case here.
an_unset_floor_leaves_the_runner_the_system_default(Config) ->
    {min_heap_size, Min} = erlang:system_info(min_heap_size),
    {ok, #{runner_heap := Words}} =
        wasm_script_worker:run(?config(worker, Config), #{probe => heap}),
    ?assertEqual(Min, Words).

%% The case that matters, and the one whose failure does not look like a wrong
%% number: a floor the ceiling has no room for must leave the runner without
%% one, because `min_heap_size' above `max_heap_size' is a kill at spawn and a
%% worker whose every request fails for a reason nothing names.
%%
%% The floor asked for here fits *under* the ceiling and still has no room,
%% which is the whole point of the headroom: the emulator rounds up.
a_floor_with_no_room_under_the_ceiling_still_answers(Config) ->
    Start = maps:get(start, ctx(Config)),
    {min_heap_size, Min} = erlang:system_info(min_heap_size),
    {ok, W} = Start(#{runner_min_heap_words => 300_000,
                      limits => #{max_heap_words => 400_000}}),
    {ok, #{runner_heap := Words}} = wasm_script_worker:run(W, #{probe => heap}),
    ?assertEqual(Min, Words),
    ok = wasm_script_worker:stop(W).

%% The capture floor is the same policy on a different process, so what the
%% cases above prove about resolution carries. What does not carry is that a
%% capture still *works* with one, and a capture failing fails the start, so
%% this asserts a worker that answers.
%%
%% No timing. The effect is 5x on a CPython start and nothing measurable on a
%% WAT reactor that captures in microseconds, and a suite is the wrong place
%% for either.
a_capture_floor_does_not_stop_a_worker_starting(Config) ->
    Limits = #{max_heap_words => 8 * 1024 * 1024},
    ?assertEqual({200_000, ok},
                 wasm_script_worker:capture_heap_words(
                   #{capture_min_heap_words => 200_000}, Limits)),
    ?assertEqual({0, ok}, wasm_script_worker:capture_heap_words(#{}, Limits)),
    %% Resolved from its own key, not the runner's: a worker given only the
    %% runner's floor must capture without one.
    ?assertEqual({0, ok},
                 wasm_script_worker:capture_heap_words(
                   #{runner_min_heap_words => 200_000}, Limits)),
    Start = maps:get(start, ctx(Config)),
    {ok, W} = Start(#{capture_min_heap_words => 200_000}),
    ?assertMatch({ok, _}, wasm_script_worker:run(W, #{})),
    ok = wasm_script_worker:stop(W).

%%% ------------------------------------------- the adapter's default floor ---
%%
%% An adapter may answer `defaults/1', and the worker takes its floors from
%% there when the caller set none. `fake_floor_adapter' is the reactor with
%% that callback added and nothing else, so every difference below is the
%% callback's. `an_unset_floor_leaves_the_runner_the_system_default' above is
%% the control: an adapter without it is the worker it always was.
%%
%% Each case asserts the default first, so none of them can pass on a worker
%% that ignores `defaults/1'.

start_floored(Config, Opts) ->
    Group = proplists:get_value(worker_opts, Config, #{}),
    wasm_script_worker:start_link(fake_floor_adapter,
                                  maps:merge(Group#{root => scratch}, Opts)).

runner_heap(W) ->
    {ok, #{runner_heap := Words}} = wasm_script_worker:run(W, #{probe => heap}),
    ok = wasm_script_worker:stop(W),
    Words.

an_adapter_default_floor_reaches_the_runner(Config) ->
    {ok, W} = start_floored(Config, #{}),
    ?assert(runner_heap(W) >= 200_000).

%% The two floors round to different heap-size classes, 200,000 to 318,187
%% and 100,000 to 121,536, so the explicit one is told apart from the default
%% by the class it landed in.
an_explicit_floor_wins_over_the_adapter_default(Config) ->
    {ok, W0} = start_floored(Config, #{}),
    ?assert(runner_heap(W0) >= 200_000),
    {ok, W} = start_floored(Config, #{runner_min_heap_words => 100_000}),
    Words = runner_heap(W),
    ?assert(Words >= 100_000 andalso Words < 200_000).

a_zero_floor_turns_the_adapter_default_off(Config) ->
    {min_heap_size, Min} = erlang:system_info(min_heap_size),
    {ok, W0} = start_floored(Config, #{}),
    ?assert(runner_heap(W0) >= 200_000),
    {ok, W} = start_floored(Config, #{runner_min_heap_words => 0}),
    ?assertEqual(Min, runner_heap(W)).

%% The callback is asked with the worker's final limits, so an adapter can
%% answer per tier. `fake_floor_adapter' gives 400,000 words where generated
%% code runs and 200,000 elsewhere, the rule `wasm_python' ships; the two land
%% in different heap-size classes, so each is told apart from the other.
%% `compile => true' under the preset's finite fuel is the interpreter,
%% because `wasm_jit:entry/3' runs no generated code under a fuel budget.
an_adapter_default_follows_the_tier(Config) ->
    Compiled = #{limits => #{compile => true, fuel => infinity}},
    {ok, W} = start_floored(Config, Compiled),
    ?assert(runner_heap(W) >= 400_000),
    {ok, W1} = start_floored(Config, #{}),
    Interpreted = runner_heap(W1),
    ?assert(Interpreted >= 200_000 andalso Interpreted < 400_000),
    {ok, W2} = start_floored(Config, #{limits => #{compile => true}}),
    Fueled = runner_heap(W2),
    ?assert(Fueled >= 200_000 andalso Fueled < 400_000),
    %% On the compiled tier as on the other, a set value wins and 0 is off.
    {min_heap_size, Min} = erlang:system_info(min_heap_size),
    {ok, W3} = start_floored(Config, Compiled#{runner_min_heap_words => 0}),
    ?assertEqual(Min, runner_heap(W3)),
    {ok, W4} = start_floored(Config,
                             Compiled#{runner_min_heap_words => 100_000}),
    Explicit = runner_heap(W4),
    ?assert(Explicit >= 100_000 andalso Explicit < 200_000),
    %% And an adapter without the callback has no floor on either tier.
    Group = proplists:get_value(worker_opts, Config, #{}),
    {ok, W5} = wasm_script_worker:start_link(
                 fake_reactor_adapter,
                 maps:merge(Group#{root => scratch}, Compiled)),
    ?assertEqual(Min, runner_heap(W5)).

%% A default goes through the checks a set value does. Under a ceiling with
%% no room for it the runner gets none and still answers, and the warning
%% says the floor was the adapter's, because the operator never wrote it.
an_adapter_default_with_no_room_is_said_and_skipped(Config) ->
    {min_heap_size, Min} = erlang:system_info(min_heap_size),
    ok = logger:add_handler(?MODULE, ?MODULE, #{config => #{to => self()}}),
    try
        {ok, W} = start_floored(Config,
                                #{limits => #{max_heap_words => 300_000}}),
        ?assertEqual(Min, runner_heap(W))
    after
        logger:remove_handler(?MODULE)
    end,
    ?assert(said(<<"runner_min_heap_words (the adapter's default) does not "
                   "fit">>)).

%% A logger handler, so a case can read what the worker said.
log(#{msg := {Format, Args}}, #{config := #{to := Pid}})
  when is_list(Format), is_list(Args) ->
    Pid ! {said, iolist_to_binary(io_lib:format(Format, Args))};
log(_Event, _Handler) ->
    ok.

said(What) ->
    receive
        {said, Line} ->
            binary:match(Line, What) =/= nomatch orelse said(What)
    after 0 ->
        false
    end.

%% Files in `Dir'. The suite runs with no storage (`test/sys.config'), so the
%% case names the file storage itself and puts back what was there.
with_store(Dir, F) ->
    ok = filelib:ensure_path(Dir),
    with_storage({wasm_snapshot_storage_file, #{}}, fun() ->
        with_env(snapshot_dir, Dir, F)
    end).

with_storage(Storage, F) ->
    with_env(snapshot_storage, Storage, F).

%% `F' with one setting changed, and the setting as it was afterwards.
with_env(Key, Value, F) ->
    Old = application:get_env(wasm, Key),
    ok = application:set_env(wasm, Key, Value),
    try F()
    after
        case Old of
            {ok, V} -> application:set_env(wasm, Key, V);
            undefined -> application:unset_env(wasm, Key)
        end
    end.

%%% ------------------------------------------------------------- settings ---

%% **A default nobody can find is a default nobody can change.** Six of these
%% existed only as a `-define` and a `default/1` clause: not in a guide, not in
%% a moduledoc, invisible to anyone who had not read the source. This is what
%% stops the next one being added the same way.
%%
%% It reads the names out of the code rather than listing them here, so adding
%% a setting and forgetting the guide fails rather than passing. A worker
%% setting is documented in the worker reference; a node-wide one in the
%% configuration page, which lists every application setting.
every_setting_is_documented(_Config) ->
    Guide = <<(read_guide("worker-reference.md"))/binary,
              (read_guide("configuration.md"))/binary>>,
    Undocumented = [S || S <- settings(), not documented(S, Guide)],
    ?assertEqual([], Undocumented).

settings() ->
    Worker = maps:keys(wasm_script_worker:default_limits()),
    Worker ++ wasm_worker_reaper:setting_keys() ++
        [trusted, capture_timeout, runner_min_heap_words,
         capture_min_heap_words, restore_ahead,
         root, compiled, execution, memory,
         %% Node-wide, and each one turns something substantial on or off.
         max_snapshot_bytes, max_snapshot_dir_bytes, snapshot_dir,
         snapshot_storage,
         code_cache_dir, scratch_roots, reaper_options, worker_timeout].

%% Quoted as code, so a setting is documented by being named and not by being
%% an ordinary word: `compiled` appears in the guide's prose whether or not
%% the option does.
documented(Setting, Guide) ->
    binary:match(Guide, <<"`", (atom_to_binary(Setting, utf8))/binary, "`">>)
        =/= nomatch.

%% Walked up from the built application rather than counting `..` segments,
%% because how deep `_build` puts it is rebar's business and not this suite's.
read_guide(Name) ->
    {ok, Bin} = file:read_file(find_guide(code:lib_dir(wasm), Name, 8)),
    Bin.

find_guide(_Dir, Name, 0) ->
    ct:fail({no_guide, Name});
find_guide(Dir, Name, N) ->
    Path = filename:join([Dir, "docs", Name]),
    case filelib:is_regular(Path) of
        true  -> Path;
        false -> find_guide(filename:dirname(Dir), Name, N - 1)
    end.
