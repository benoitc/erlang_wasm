-module(wasm_snapshot_SUITE).
-moduledoc """
Initialized runtime snapshots, against reactors built from WAT.

A wrong snapshot looks exactly like a right one, which is why the governing
assertion is not "it worked": an instance restored from an image must be
**indistinguishable** from one that ran `init()` itself, compared as state and
again as behaviour.

No interpreter is needed to check any of that, and none is used: the mechanism
has no JavaScript or Python in it, and a fixture that needed one would be
testing the artifact rather than the mechanism.
""".

-compile([export_all, nowarn_export_all]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").
-include_lib("kernel/include/file.hrl").
-include("wasm.hrl").
-include("wasm_snapshot_budget.hrl").
-include("wasm_exec.hrl").
-include("wasm_memory.hrl").

suite() -> [{timetrap, {seconds, 60}}].

all() ->
    [every_atom_an_image_holds_exists_once_the_decoder_is_loaded,
     a_restored_instance_matches_one_that_ran_init,
     restore_does_not_run_the_start_function,
     a_restore_expands_a_profile,
     a_restored_instance_is_isolated_from_the_image,
     self_referencing_funcrefs_are_relocated,
     an_inline_module_cannot_be_captured,
     the_forgery_is_refused,
     an_imported_memory_is_refused,
     a_reference_to_an_imported_function_is_rebound,
     a_compatibility_key_mismatch_is_refused,
     restore_reports_what_it_holds,
     an_ordinary_instance_cannot_be_captured,
     a_capture_is_refused_while_a_call_is_running,
     a_call_is_refused_while_a_capture_holds_the_instance,
     extern_is_refused_on_a_snapshotable_instance,
     destroy_during_a_capture_returns_ok,
     an_image_outlives_its_creator_if_something_acquired_first,
     a_released_image_cannot_be_restored,
     the_budget_is_charged_once_and_given_back,
     the_budget_refuses_a_capture_that_would_exceed_it,
     an_import_with_no_hook_refuses_the_capture,
     a_hook_that_keeps_something_unportable_fails_the_capture,
     a_hook_that_refuses_fails_the_capture,
     a_hook_sees_the_restored_instance,
     a_descriptor_left_open_by_init_refuses_the_capture,
     a_restore_hook_that_fails_leaves_no_instance,
     a_grown_unexported_memory_restores,
     an_exported_global_is_not_shared_between_restores,
     a_private_global_is_not_shared_between_restores,
     a_repeated_restore_is_the_image,
     a_repeated_restore_is_the_image_in_generated_code,
     a_destroyed_restore_leaves_nothing_for_the_next,
     a_grown_table_restores,
     a_funcref_table_is_packed,
     a_table_holding_anything_else_stays_a_list,
     a_packed_table_restores_every_slot,
     a_packed_table_survives_a_file,
     a_packed_image_files_as_the_list_did,
     every_producer_restores_a_plain_table_alike,
     every_producer_restores_a_grown_table_alike,
     a_file_table_is_packed_without_a_list,
     a_packed_table_allocates_under_two_words_a_slot,
     the_packed_decode_keeps_the_term_decode_limits,
     an_out_of_range_funcref_on_disk_is_refused,
     packed_words_fill_a_table_directly,
     a_data_segment_the_guest_zeroed_stays_zero,
     a_zeroed_gap_between_runs_stays_zero,
     a_global_holding_a_host_term_refuses_the_capture,
     an_image_survives_a_file,
     an_image_file_is_its_owners_alone,
     an_image_survives_its_own_bytes,
     two_nodes_saving_one_path_never_share_a_temporary,
     a_corrupt_image_is_refused,
     a_truncated_image_is_refused,
     an_image_for_another_module_is_refused,
     an_image_of_another_shape_is_refused,
     an_image_over_the_ceiling_is_refused,
     a_malformed_ceiling_is_refused,
     an_image_naming_an_unknown_atom_is_refused,
     concurrent_charges_are_all_counted,
     charge_fails_closed_on_a_legacy_counter,
     charge_fails_closed_when_the_counter_is_missing,
     an_injected_external_reference_is_refused,
     an_out_of_range_funcref_is_refused,
     an_image_for_a_module_with_imported_state_is_refused,
     an_image_with_a_shared_memory_is_refused,
     a_filed_image_directory_stays_under_its_cap,
     a_purge_takes_the_half_written_files_too,
     an_unset_cap_is_the_default,
     a_set_cap_is_the_one_reported,
     a_cap_that_is_not_a_size_falls_back,
     a_raised_cap_takes_effect_at_the_next_store,
     a_lowered_cap_does_not_shrink_the_directory,
     an_image_goes_to_the_storage_the_setting_names,
     a_deleted_key_is_a_miss,
     none_keeps_nothing,
     a_malformed_storage_setting_falls_back_with_one_warning,
     a_storage_that_raises_is_a_miss_and_said_once,
     the_suites_keep_nothing,
     the_default_directory_is_private,
     a_core_file_keeps_its_bytes,
     a_frame_reads_back_only_under_its_own_magic_and_abi,
     a_part_body_reads_back_and_spends_the_budget,
     a_table_of_names_refuses_every_name_it_does_not_list,
     a_default_directory_others_can_read_is_refused,
     an_image_in_a_directory_you_name_is_private].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(wasm),
    Config.

end_per_suite(_Config) -> ok.

%% The fixtures are **binaries**, committed, and emitted by
%% `scripts/build-snapshot-fixtures.py`. They have to be binaries: a snapshot
%% requires provenance, provenance is the cache handle, and the cache takes
%% bytes. There is no WAT-to-binary encoder here, so a module written as text
%% can never be a cached one.
%%
%% They are hand-emitted rather than compiled because the shapes are ones no
%% ordinary toolchain produces: a module whose only purpose is to import a
%% memory, and one whose only purpose is to put an imported function in a
%% table. Committed for the same reason the typed fixture is: a CI job that
%% needs a WebAssembly toolchain is one that can fail on the network.
fixture(Name) ->
    Path = filename:join([wasm_spec_runner:fixtures_dir(), "snapshot",
                          atom_to_list(Name) ++ ".wasm"]),
    {ok, Bytes} = file:read_file(Path),
    {ok, Handle} = wasm:load(Bytes),
    Handle.

%% `snapshotable => true` is what allocates the lease counters, and an
%% instance without them cannot be captured at all: there would be no way to
%% prove no call was running on it. Only the initialisation instance asks for
%% it, which is why an ordinary request instance pays nothing.
%% `env` holds nothing, and saying so is the point: a module in `bindings` with
%% no hook refuses the capture, because silence means unknown and unknown means
%% no.
init(Handle, Imports) ->
    init(Handle, Imports,
         #{snapshotable => true, snapshot_hooks => #{~"env" => stateless}}).

init(Handle, Imports, Opts) ->
    {ok, Inst} = wasm:instantiate(Handle, Imports, Opts),
    {ok, []} = wasm:call(Inst, ~"init", []),
    Inst.

%%% ----------------------------------------------------------------- cases ---

a_restored_instance_matches_one_that_ran_init(_Config) ->
    Handle = fixture(reactor),
    Init = init(Handle, #{}),
    {ok, Image} = wasm:snapshot(Init),
    {ok, Fresh} = wasm:restore(Image, #{}, #{}),
    %% As **state**: the global `init` set, and the memory it wrote.
    ?assertEqual({ok, [1]}, wasm:call(Fresh, ~"ready", [])),
    %% And again as **behaviour**: the same call on both answers the same.
    ?assertEqual(wasm:call(Init, ~"handle", []), wasm:call(Fresh, ~"handle", [])),
    ok = wasm:destroy(Init),
    ok = wasm:destroy(Fresh).

%% `profile' is a set of options, and a restore takes the same options an
%% instantiation does. It was ignored here, so a worker restoring one instance
%% per request under `profile => script' kept the default threshold of 32 and
%% never compiled anything. What you set yourself still wins, and an unknown
%% profile is a value rather than a crash, as it is for `instantiate/3'.
a_restore_expands_a_profile(_Config) ->
    Handle = fixture(reactor),
    Init = init(Handle, #{}),
    {ok, Image} = wasm:snapshot(Init),
    {ok, Script} = wasm:restore(Image, #{}, #{profile => script}),
    ?assertMatch(#{compile := true, compile_after := 1,
                   compile_quality := baseline}, Script#inst.limits),
    {ok, Mine} = wasm:restore(Image, #{}, #{profile => script,
                                            compile_after => 7}),
    ?assertMatch(#{compile_after := 7}, Mine#inst.limits),
    ?assertMatch({error, #{kind := unknown_profile}},
                 wasm:restore(Image, #{}, #{profile => nonsense})),
    [ok = wasm:destroy(I) || I <- [Init, Script, Mine]],
    ok.

restore_does_not_run_the_start_function(_Config) ->
    Handle = fixture(started),
    Self = self(),
    Tick = fun(_Ctx, []) -> Self ! ticked, {ok, []} end,
    Init = init(Handle, #{{~"env", ~"tick"} => Tick}),
    ?assertEqual(1, ticks()),
    {ok, Image} = wasm:snapshot(Init),
    ok = wasm:destroy(Init),
    {ok, Fresh} = wasm:restore(Image, #{{~"env", ~"tick"} => Tick}, #{}),
    %% **Counted at the host**, not read out of a global. The image overwrites
    %% every global, so a start function that ran again would leave no trace
    %% inside the guest at all: the first version of this case asserted on a
    %% counter the restore had already overwritten, and passed with the defect
    %% present. What survives a restore is an effect outside the guest.
    ?assertEqual(0, ticks()),
    ?assertEqual({ok, [1]}, wasm:call(Fresh, ~"starts", [])),
    ok = wasm:destroy(Fresh).

%% Drains whatever the start function's import has sent since the last call.
ticks() -> ticks(0).
ticks(N) -> receive ticked -> ticks(N + 1) after 0 -> N end.

a_restored_instance_is_isolated_from_the_image(_Config) ->
    Handle = fixture(reactor),
    Init = init(Handle, #{}),
    {ok, Image} = wasm:snapshot(Init),
    ok = wasm:destroy(Init),
    %% Repeated restore-and-destroy against one image, each isolated from the
    %% last, which is the shape a worker actually produces. A restore that
    %% shared state with the image would count up.
    [begin
         {ok, I} = wasm:restore(Image, #{}, #{}),
         ?assertEqual({ok, [1235]}, wasm:call(I, ~"handle", [])),
         ok = wasm:destroy(I)
     end || _ <- lists:seq(1, 5)].

self_referencing_funcrefs_are_relocated(_Config) ->
    Handle = fixture(reactor),
    Init = init(Handle, #{}),
    {ok, Image} = wasm:snapshot(Init),
    ok = wasm:destroy(Init),
    {ok, Fresh} = wasm:restore(Image, #{}, #{}),
    %% A `funcref` carries the instance it came from, and the source instance
    %% is gone. Calling **through** the table is what catches this: comparing
    %% table contents would not, because the reference would look plausible
    %% right up to the moment it was used.
    ?assertEqual({ok, [42]}, wasm:call(Fresh, ~"through_table", [])),
    ok = wasm:destroy(Fresh).

an_inline_module_cannot_be_captured(_Config) ->
    {ok, Bytes} = file:read_file(
                    filename:join([wasm_spec_runner:fixtures_dir(), "snapshot",
                                   "reactor.wasm"])),
    %% `compile/1`, not `load/1`: the same bytes, through the other door.
    {ok, Mod} = wasm:compile(Bytes),
    {ok, Inst} = wasm:instantiate(Mod, #{}, #{snapshotable => true}),
    {ok, []} = wasm:call(Inst, ~"init", []),
    %% No cache entry, so nothing can say where this came from.
    ?assertMatch({error, #{kind := module_not_loaded}}, wasm:snapshot(Inst)),
    ok = wasm:destroy(Inst).

the_forgery_is_refused(_Config) ->
    %% Load A under its own hash, then compile a *different* module B claiming
    %% that same name. A claim on the name succeeds, because the cache does
    %% hold something under it -- and the instance is B's.
    {wasm_module, Hash} = fixture(reactor),
    {ok, BinB} = file:read_file(
                   filename:join([wasm_spec_runner:fixtures_dir(), "snapshot",
                                  "started.wasm"])),
    {ok, ModB} = wasm:compile(BinB, #{identity => {sha256, Hash}}),
    Tick = fun(_Ctx, []) -> {ok, []} end,
    {ok, InstB} = wasm:instantiate(ModB, #{{~"env", ~"tick"} => Tick},
                                   #{snapshotable => true,
                                     snapshot_hooks => #{~"env" => stateless}}),
    %% Refused, because provenance is retained rather than inferred: `ModB`
    %% never came through the cache, so it has no handle, whatever it is named.
    ?assertMatch({error, #{kind := module_not_loaded}}, wasm:snapshot(InstB)),
    ok = wasm:destroy(InstB).

an_imported_memory_is_refused(_Config) ->
    Handle = fixture(imports_memory),
    {ok, Mem} = wasm_memory:new(1),
    {ok, Inst} = wasm:instantiate(Handle, #{{~"env", ~"mem"} => Mem},
                                  #{snapshotable => true,
                                    snapshot_hooks => #{~"env" => stateless}}),
    {ok, []} = wasm:call(Inst, ~"init", []),
    %% An imported memory aliases something another holder also has, and an
    %% image cannot represent that: restoring would duplicate the state or
    %% silently share whatever the new imports happen to be.
    ?assertMatch({error, #{kind := imported_state_not_snapshottable}},
                 wasm:snapshot(Inst)),
    ok = wasm:destroy(Inst).

a_reference_to_an_imported_function_is_rebound(_Config) ->
    Handle = fixture(holds_external),
    Seven = fun(_Ctx, []) -> {ok, [7]} end,
    {ok, Inst} = wasm:instantiate(Handle, #{{~"env", ~"f"} => Seven},
                                  #{snapshotable => true,
                                    snapshot_hooks => #{~"env" => stateless}}),
    {ok, []} = wasm:call(Inst, ~"init", []),
    %% A `funcref` naming an *imported* function still belongs to this
    %% instance: it names an index in this instance's function space, and the
    %% binding behind that index is reconstructed per restore. So it is
    %% captured and relocated rather than refused, and the restored instance
    %% reaches whatever the **new** imports put there.
    %%
    %% This case exists because the fixture was written to prove the opposite,
    %% and the opposite is not true. What `only_own_refs/1` refuses is a
    %% reference naming a *different* instance, which no fixture here can
    %% produce: reaching one needs an imported table or global, and both of
    %% those are already refused as imported state.
    {ok, Image} = wasm:snapshot(Inst),
    ok = wasm:destroy(Inst),
    Nine = fun(_Ctx, []) -> {ok, [9]} end,
    {ok, Fresh} = wasm:restore(Image, #{{~"env", ~"f"} => Nine},
                               #{snapshot_hooks => #{~"env" => stateless}}),
    ?assertEqual({ok, [9]}, wasm:call(Fresh, ~"through_table", [])),
    ok = wasm:destroy(Fresh).

a_compatibility_key_mismatch_is_refused(_Config) ->
    Handle = fixture(reactor),
    Init = init(Handle, #{}),
    {ok, Image} = wasm:snapshot(Init, #{compatibility_key => {v, 1}}),
    ok = wasm:destroy(Init),
    ?assertMatch({error, #{kind := snapshot_incompatible}},
                 wasm:restore(Image, #{}, #{compatibility_key => {v, 2}})),
    %% And the matching one still works, so the check is a comparison rather
    %% than a refusal of everything.
    {ok, Fresh} = wasm:restore(Image, #{}, #{compatibility_key => {v, 1}}),
    ok = wasm:destroy(Fresh).

restore_reports_what_it_holds(_Config) ->
    Handle = fixture(reactor),
    Init = init(Handle, #{}),
    {ok, Image} = wasm:snapshot(Init, #{version => ~"7"}),
    ok = wasm:destroy(Init),
    Info = wasm:snapshot_info(Image),
    %% What the image **retains**: every page that is not zero, whole, and a
    %% word per page for the tuple that maps them. The reactor's one page holds
    %% data, so it is kept, and that is all.
    Bytes = maps:get(bytes, Info),
    ?assertEqual(65536 + 8, Bytes),
    %% And it is the number the budget charges, which is the only reading of
    %% `bytes` a host can act on.
    ?assertEqual(Bytes, wasm_snapshot_owner:charged()),
    ?assertEqual(~"7", maps:get(version, Info)),
    ?assertEqual(Handle, maps:get(module, Info)).

%%% ------------------------------------------------------------ quiescence ---

an_ordinary_instance_cannot_be_captured(_Config) ->
    Handle = fixture(reactor),
    Inst = init(Handle, #{}, #{}),
    %% No lease counters, so nothing can prove no call is running. Refused by
    %% construction rather than by a check that could be wrong.
    ?assertMatch({error, #{kind := not_snapshotable}}, wasm:snapshot(Inst)),
    ok = wasm:destroy(Inst).

a_capture_is_refused_while_a_call_is_running(_Config) ->
    Handle = fixture(holds_external),
    Self = self(),
    %% The host decides when this call ends, which is what holds it open.
    Blocking = fun(_Ctx, []) ->
                   Self ! blocked,
                   receive release -> {ok, [1]} end
               end,
    Inst = init(Handle, #{{~"env", ~"f"} => Blocking}),
    Caller = spawn_link(fun() -> _ = wasm:call(Inst, ~"block", []) end),
    receive blocked -> ok after 5_000 -> ct:fail(never_blocked) end,
    %% **Another process** is inside a call, and checking that *this* process
    %% is not would have said the instance was quiescent: depth is counted per
    %% process, and a handle works in another one while its creator is alive.
    ?assertMatch({error, #{kind := busy}}, wasm:snapshot(Inst)),
    Caller ! release,
    %% And once the call returns, it is capturable again, so the refusal is a
    %% state and not a verdict.
    ?assertMatch({ok, _}, until_capturable(Inst, 100)),
    ok = wasm:destroy(Inst).

a_call_is_refused_while_a_capture_holds_the_instance(_Config) ->
    Handle = fixture(reactor),
    Inst = init(Handle, #{}),
    ok = wasm_instance:begin_capture(Inst),
    %% Exclusivity has to actually exclude, so the other direction is checked
    %% too: a call arriving mid-capture is refused rather than reading state
    %% that is being copied.
    ?assertMatch({error, #{kind := instance_busy}}, wasm:call(Inst, ~"ready", [])),
    ok = wasm_instance:end_capture(Inst),
    ?assertEqual({ok, [1]}, wasm:call(Inst, ~"ready", [])),
    ok = wasm:destroy(Inst).

extern_is_refused_on_a_snapshotable_instance(_Config) ->
    Handle = fixture(reactor),
    Inst = init(Handle, #{}),
    %% A lease on `call/4` alone does not cover this: `extern/2` hands out
    %% **mutable** handles whose later use the instance never sees, so a
    %% capture could read a torn image while the state machine reported the
    %% instance quiescent.
    ?assertMatch({error, #{kind := instance_snapshotable}},
                 wasm:extern(Inst, ~"memory")),
    %% An ordinary instance is unaffected, which is the point of it being
    %% opt-in.
    Plain = init(Handle, #{}, #{}),
    ?assertMatch({ok, _}, wasm:extern(Plain, ~"memory")),
    ok = wasm:destroy(Inst),
    ok = wasm:destroy(Plain).

destroy_during_a_capture_returns_ok(_Config) ->
    Handle = fixture(reactor),
    Inst = init(Handle, #{}),
    ok = wasm_instance:begin_capture(Inst),
    %% `destroy/1`'s published contract is `ok`, and adding a busy return would
    %% break every existing caller to serve a case only this path meets. It
    %% marks and returns; the instance goes when the capture finishes.
    ?assertEqual(ok, wasm:destroy(Inst)),
    %% Not destroyed yet, and not usable either: the state is `capturing`, so a
    %% call is refused for that reason rather than because the instance is
    %% gone. A half-destroyed instance is exactly what an image must never be
    %% taken from.
    ?assertMatch({error, #{kind := instance_busy}}, wasm:call(Inst, ~"ready", [])),
    %% Ending the capture is what performs the destruction that was waiting.
    ?assertEqual(destroy_now, wasm_instance:end_capture(Inst)).

until_capturable(_Inst, 0) -> {error, never};
until_capturable(Inst, N) ->
    case wasm:snapshot(Inst) of
        {ok, _} = Ok -> Ok;
        _ -> timer:sleep(20), until_capturable(Inst, N - 1)
    end.

%%% -------------------------------------------------------- resource model ---

an_image_outlives_its_creator_if_something_acquired_first(_Config) ->
    Self = self(),
    Capturer = spawn(fun() ->
                        %% **Loaded here and nowhere else.** Module claims are
                        %% per process, so a `fixture/1` in the test process
                        %% would keep the module resident on its own and the
                        %% image's claim would never be what mattered. The
                        %% first version of this case did exactly that and
                        %% passed with the claim made for the wrong process.
                        Handle = fixture(reactor),
                        Inst = init(Handle, #{}),
                        {ok, Image} = wasm:snapshot(Inst),
                        Self ! {image, Image},
                        receive go -> ok end,
                        ok = wasm:destroy(Inst)
                    end),
    Image = receive {image, I} -> I after 5_000 -> ct:fail(no_image) end,
    %% **Acquire, then let the creator go.** A holder is dropped when its
    %% process dies, so the reverse order is a race that would pass most of the
    %% time and fail under load.
    ok = wasm:acquire(Image),
    Capturer ! go,
    Mon = erlang:monitor(process, Capturer),
    receive {'DOWN', Mon, process, Capturer, _} -> ok after 5_000 -> ct:fail(alive) end,
    %% The only claim left on the module is the image's own, made for a process
    %% whose life matches the image rather than the one that captured it.
    {ok, Fresh} = wasm:restore(Image, #{}, #{}),
    ?assertEqual({ok, [1]}, wasm:call(Fresh, ~"ready", [])),
    ok = wasm:destroy(Fresh),
    ok = wasm:release(Image).

a_released_image_cannot_be_restored(_Config) ->
    Handle = fixture(reactor),
    Init = init(Handle, #{}),
    {ok, Image} = wasm:snapshot(Init),
    ok = wasm:destroy(Init),
    ?assertEqual(1, wasm_snapshot_owner:holders(wasm_snapshot:owner(Image))),
    ok = wasm:release(Image),
    %% Said plainly. Without this it would surface as `module_not_loaded`,
    %% which is true but describes the consequence rather than the cause.
    ?assertMatch({error, #{kind := snapshot_invalidated}},
                 until_invalidated(Image, 100)).

the_budget_is_charged_once_and_given_back(_Config) ->
    Handle = fixture(reactor),
    Before = wasm_snapshot_owner:charged(),
    Init = init(Handle, #{}),
    {ok, Image} = wasm:snapshot(Init),
    ok = wasm:destroy(Init),
    %% Charged what the image holds, which since it keeps runs rather than
    %% whole memories is well under a page for this guest.
    Held = maps:get(bytes, wasm:snapshot_info(Image)),
    ?assert(Held > 0),
    ?assertEqual(Before + Held, wasm_snapshot_owner:charged()),
    %% A restore takes the existing image; the fresh memories it builds are an
    %% instance's and are charged to ordinary instance accounting. Charging
    %% here would make the budget mean something different depending on how
    %% many restores were in flight.
    {ok, Fresh} = wasm:restore(Image, #{}, #{}),
    ?assertEqual(Before + Held, wasm_snapshot_owner:charged()),
    ok = wasm:destroy(Fresh),
    ok = wasm:release(Image),
    ?assertEqual(Before, until_charged(Before, 100)).

the_budget_refuses_a_capture_that_would_exceed_it(_Config) ->
    Handle = fixture(reactor),
    Init = init(Handle, #{}),
    application:set_env(wasm, max_snapshot_bytes, wasm_snapshot_owner:charged() + 1),
    try
        ?assertMatch({error, #{kind := snapshot_budget}}, wasm:snapshot(Init)),
        %% Refused as a value, and nothing charged for the refusal.
        Charged = wasm_snapshot_owner:charged(),
        ?assertMatch({error, #{kind := snapshot_budget}}, wasm:snapshot(Init)),
        ?assertEqual(Charged, wasm_snapshot_owner:charged())
    after
        application:unset_env(wasm, max_snapshot_bytes),
        ok = wasm:destroy(Init)
    end.

until_invalidated(_Image, 0) -> never;
until_invalidated(Image, N) ->
    case wasm:restore(Image, #{}, #{}) of
        {error, #{kind := snapshot_invalidated}} = E -> E;
        {ok, I} -> ok = wasm:destroy(I), timer:sleep(20),
                   until_invalidated(Image, N - 1);
        _ -> timer:sleep(20), until_invalidated(Image, N - 1)
    end.

until_charged(_Want, 0) -> wasm_snapshot_owner:charged();
until_charged(Want, N) ->
    case wasm_snapshot_owner:charged() of
        Want -> Want;
        _    -> timer:sleep(20), until_charged(Want, N - 1)
    end.

%%% ------------------------------------------------------------ the hooks ---

with_hook(Hook) ->
    #{snapshotable => true, snapshot_hooks => #{~"env" => Hook}}.

ticking(Handle, Opts) ->
    Tick = fun(_Ctx, []) -> {ok, []} end,
    init(Handle, #{{~"env", ~"tick"} => Tick}, Opts).

an_import_with_no_hook_refuses_the_capture(_Config) ->
    Handle = fixture(started),
    Inst = ticking(Handle, #{snapshotable => true}),
    %% **Silence means no**, which is the only default that stays correct when
    %% somebody adds a stateful import later and forgets to say so here. The
    %% module in question holds nothing at all, and it still has to say that.
    ?assertMatch({error, #{kind := import_not_snapshottable}},
                 wasm:snapshot(Inst)),
    ok = wasm:destroy(Inst),
    Declared = ticking(Handle, with_hook(stateless)),
    ?assertMatch({ok, _}, wasm:snapshot(Declared)),
    ok = wasm:destroy(Declared).

a_hook_that_keeps_something_unportable_fails_the_capture(_Config) ->
    Handle = fixture(started),
    Self = self(),
    Hook = #{eligible => fun(_) -> ok end,
             %% A pid means something only in this node at this moment, and an
             %% image carrying one would restore into a reference to something
             %% already gone. The type is restricted *and* checked, because a
             %% hook free to return any term could contradict the promise that
             %% host resources are never captured.
             capture => fun(_) -> {ok, #{owner => Self}} end,
             restore => fun(_, _) -> ok end},
    Inst = ticking(Handle, with_hook(Hook)),
    ?assertMatch({error, #{kind := hook_capture_not_portable}},
                 wasm:snapshot(Inst)),
    ok = wasm:destroy(Inst).

a_hook_that_refuses_fails_the_capture(_Config) ->
    Handle = fixture(started),
    Refusing = #{eligible => fun(_) ->
                                 {error, #{class => invalid, kind => busy_import,
                                           msg => ~"not now", ctx => #{}}}
                             end,
                 capture => fun(_) -> {ok, nothing} end,
                 restore => fun(_, _) -> ok end},
    Inst = ticking(Handle, with_hook(Refusing)),
    %% A hook that fails fails the capture, rather than producing an image
    %% whose import state nobody vouched for.
    ?assertMatch({error, #{kind := busy_import}}, wasm:snapshot(Inst)),
    ok = wasm:destroy(Inst).

a_hook_sees_the_restored_instance(_Config) ->
    Handle = fixture(started),
    Self = self(),
    Hook = #{eligible => fun(_) -> ok end,
             capture => fun(_) -> {ok, ~"kept"} end,
             restore => fun(_Inst, Kept) -> Self ! {restored, Kept}, ok end},
    Inst = ticking(Handle, with_hook(Hook)),
    {ok, Image} = wasm:snapshot(Inst),
    ok = wasm:destroy(Inst),
    Tick = fun(_Ctx, []) -> {ok, []} end,
    {ok, Fresh} = wasm:restore(Image, #{{~"env", ~"tick"} => Tick},
                               with_hook(Hook)),
    %% The **new** instance's hooks run, with what the old one kept: imports
    %% are reconstructed per restore, and a hook restores only the guest-visible
    %% state its own module owns.
    receive {restored, Kept} -> ?assertEqual(~"kept", Kept)
    after 5_000 -> ct:fail(hook_not_called) end,
    ok = wasm:destroy(Fresh).

a_descriptor_left_open_by_init_refuses_the_capture(Config) ->
    Dir = filename:join(?config(priv_dir, Config), "opener"),
    ok = filelib:ensure_path(Dir),
    ok = file:write_file(filename:join(Dir, "input.txt"), ~"x"),
    Handle = fixture(wasi_opener),
    Cfg = #{args => [~"opener"], env => #{}, dirs => [{~"/", Dir, read}]},
    Opts = #{snapshotable => true,
             snapshot_hooks =>
                 #{~"wasi_snapshot_preview1" => wasi_preview1:snapshot_hook()}},
    %% The guest opened a file during `init()` and kept it. A live descriptor
    %% is not reconstructible, so the hook refuses by name rather than letting
    %% an image restore into a reference to a file nobody opened.
    Opened = init(Handle, wasi_preview1:imports(Cfg), Opts),
    ?assertMatch({error, #{kind := wasi_descriptor_not_snapshottable}},
                 wasm:snapshot(Opened)),
    ok = wasm:destroy(Opened),
    %% The same module, the same preopens, `init()` not run: eligible. So what
    %% the refusal turns on is the descriptor, not the artifact or its mounts.
    {ok, Untouched} = wasm:instantiate(Handle, wasi_preview1:imports(Cfg), Opts),
    ?assertMatch({ok, _}, wasm:snapshot(Untouched)),
    ok = wasm:destroy(Untouched).

a_restore_hook_that_fails_leaves_no_instance(_Config) ->
    Handle = fixture(started),
    Refusing = #{eligible => fun(_) -> ok end,
                 capture  => fun(_) -> {ok, ~"kept"} end,
                 restore  => fun(_, _) ->
                                 {error, #{class => invalid, kind => no_room,
                                           msg => ~"not now", ctx => #{}}}
                             end},
    Good = Refusing#{restore => fun(_, _) -> ok end},
    Inst = ticking(Handle, with_hook(Good)),
    {ok, Image} = wasm:snapshot(Inst),
    ok = wasm:destroy(Inst),
    Tick = fun(_Ctx, []) -> {ok, []} end,
    Bindings = #{{~"env", ~"tick"} => Tick},
    %% The hook's **own** error comes back, not a raise flattened into
    %% `internal`, and the half-built instance is released rather than escaping.
    Before = wasm_keeper:resources(),
    ?assertMatch({error, #{kind := no_room}},
                 wasm:restore(Image, Bindings, with_hook(Refusing))),
    ?assertEqual(Before, wasm_keeper:resources()),
    %% The image is untouched: a failed restore is not a spent one.
    {ok, Fresh} = wasm:restore(Image, Bindings, with_hook(Good)),
    ok = wasm:destroy(Fresh).

%%% ------------------------------------- shapes a normal toolchain emits ---
%%
%% Four fixtures for four things `reactor.wasm` does not do: it exports its
%% memory, exports no global, grows nothing, and has no data section. Each of
%% the first three was a live defect that the suite could not see, and the
%% fourth guards a restore that skips what it thinks is already there.

plain(Name) ->
    Handle = fixture(Name),
    {ok, Inst} = wasm:instantiate(Handle, #{},
                                  #{snapshotable => true,
                                    snapshot_hooks => #{}}),
    {ok, _} = wasm:call(Inst, ~"init", []),
    Inst.

image_of(Inst) ->
    {ok, Image} = wasm:snapshot(Inst),
    ok = wasm:acquire(Image),
    ok = wasm:destroy(Inst),
    Image.

handled(Image) ->
    {ok, Fresh} = wasm:restore(Image, #{}, #{snapshotable => true,
                                             snapshot_hooks => #{}}),
    R = wasm:call(Fresh, ~"handle", []),
    ok = wasm:destroy(Fresh),
    R.

%% `grow/2` answers a new record, and writing through the old one used the
%% pre-grow size. Only visible on a memory the module does not export: an
%% exported one keeps its size in an atomics cell that the stale record still
%% reads correctly.
a_grown_unexported_memory_restores(_Config) ->
    Image = image_of(plain(grown_memory)),
    ?assertEqual({ok, [4242]}, handled(Image)),
    ?assertEqual({ok, [4242]}, handled(Image)).

%% A mutable global the module exports is a **cell**, and capturing the tuple
%% raw captured the source instance's cell: two restores shared one global, and
%% destroying the initialisation instance took it with them. The fixture's
%% `handle` answers the value it found and then bumps it, so a shared cell
%% counts up and an isolated one does not.
an_exported_global_is_not_shared_between_restores(_Config) ->
    Image = image_of(plain(exported_global)),
    ?assertEqual({ok, [7]}, handled(Image)),
    ?assertEqual({ok, [7]}, handled(Image)),
    ?assertEqual({ok, [7]}, handled(Image)).

%% A mutable integer global the module keeps to itself is a slot of the
%% instance's counter array, written in place. The image holds its value, and
%% each restore must get a slot of its own: `handle` answers the value it
%% found and bumps it, so a shared slot counts up across restores and a
%% restore's own slot counts up across its calls.
a_private_global_is_not_shared_between_restores(_Config) ->
    {ok, Handle} = wasm:load({wat, ~"(module
        (global $g (mut i32) (i32.const 0))
        (func (export \"init\") (global.set $g (i32.const 7)))
        (func (export \"handle\") (result i32)
          (global.get $g)
          (global.set $g (i32.add (global.get $g) (i32.const 1)))))"}),
    {ok, Inst} = wasm:instantiate(Handle, #{},
                                  #{snapshotable => true,
                                    snapshot_hooks => #{}}),
    {ok, []} = wasm:call(Inst, ~"init", []),
    Image = image_of(Inst),
    ?assertEqual({ok, [7]}, handled(Image)),
    ?assertEqual({ok, [7]}, handled(Image)),
    {ok, Fresh} = wasm:restore(Image, #{}, #{}),
    ?assertEqual({ok, [7]}, wasm:call(Fresh, ~"handle", [])),
    ?assertEqual({ok, [8]}, wasm:call(Fresh, ~"handle", [])),
    ?assertEqual({ok, [7]}, handled(Image)),
    ok = wasm:destroy(Fresh).

%% Memories grew to fit on restore and tables did not, so a guest that called
%% `table.grow` during `init()` captured fine and could never be restored.
a_grown_table_restores(_Config) ->
    Image = image_of(plain(grown_table)),
    ?assertEqual({ok, [99]}, handled(Image)).

%%% -------------------------------------------------------- packed tables ---
%%
%% A table of nulls and the instance's own functions is kept as one binary, so
%% sending an image copies a reference rather than a list of tuples. These
%% read the record's `tables' field, which is the only place packing shows:
%% everything a guest or a file can observe is meant to be unchanged.

%% Positions in `wasm_snapshot''s private record: id, handle, version, key,
%% source, globals, tables.
-define(SOURCE, 6).
-define(TABLES, 8).

tables_of(Image) ->
    snapshot = element(1, Image),
    element(?TABLES, Image).

%% The list a packed table stands for, written out here rather than asked of
%% the module under test, so the comparison does not trust what it checks.
as_lists(Image) ->
    Src = element(?SOURCE, Image),
    setelement(?TABLES, Image,
               [case T of
                    B when is_binary(B) ->
                        [case W of
                             16#FFFFFFFF -> null;
                             F -> {funcref, Src, F}
                         end || <<W:32>> <= B];
                    L -> L
                end || T <- tables_of(Image)]).

packed_init(Imports) ->
    Handle = fixture(packed_table),
    init(Handle, Imports).

seven() -> #{{~"env", ~"f"} => fun(_Ctx, []) -> {ok, [7]} end}.
nine() -> #{{~"env", ~"f"} => fun(_Ctx, []) -> {ok, [9]} end}.

a_funcref_table_is_packed(_Config) ->
    Init = init(fixture(reactor), #{}),
    {ok, Image} = wasm:snapshot(Init),
    ok = wasm:destroy(Init),
    %% Two slots: the function `init()' stored, and a null.
    ?assertEqual([<<0:32, 16#FFFFFFFF:32>>], tables_of(Image)),
    ok = wasm:release(Image).

%% Capture admits a funcref by any integer index and an `i31' anywhere, and
%% packing must not change what it admits: each is captured as before, as the
%% list it was.
a_table_holding_anything_else_stays_a_list(_Config) ->
    [begin
         Inst = packed_init(seven()),
         #mut{tables = {T}} = wasm_instance:mut(Inst),
         Id = Inst#inst.id,
         V = case Odd of
                 {funcref, F} -> {funcref, Id, F};
                 Other -> Other
             end,
         ok = wasm_table:set(T, 1, V),
         {ok, Image} = wasm:snapshot(Inst),
         ok = wasm:destroy(Inst),
         ?assertMatch([[_, V, _, _]], tables_of(Image)),
         ok = wasm:release(Image)
     end || Odd <- [{funcref, 5}, {funcref, -1}, {funcref, 1 bsl 32},
                    {i31, 5}]],
    ok.

%% A null hole, an imported function and the last function index, each called
%% through the table of a restored instance.
a_packed_table_restores_every_slot(_Config) ->
    Init = packed_init(seven()),
    {ok, Image} = wasm:snapshot(Init),
    ok = wasm:destroy(Init),
    ?assertEqual([<<0:32, 16#FFFFFFFF:32, 3:32, 4:32>>], tables_of(Image)),
    ok = slots_answer(Image, #{}),
    ok = wasm:release(Image).

slots_answer(Image, Opts) ->
    {ok, Fresh} = wasm:restore(Image, nine(),
                               Opts#{snapshot_hooks => #{~"env" => stateless}}),
    ?assertEqual({ok, [9]}, wasm:call(Fresh, ~"call_at", [0])),
    ?assertMatch({error, #{class := trap}}, wasm:call(Fresh, ~"call_at", [1])),
    ?assertEqual({ok, [11]}, wasm:call(Fresh, ~"call_at", [2])),
    ?assertEqual({ok, [44]}, wasm:call(Fresh, ~"call_at", [3])),
    ok = wasm:destroy(Fresh).

a_packed_table_survives_a_file(Config) ->
    Path = image_file(Config),
    Handle = fixture(packed_table),
    Init = init(Handle, seven()),
    {ok, Image} = wasm:snapshot(Init),
    ok = wasm:destroy(Init),
    ok = wasm:save_snapshot(Image, Path),
    Shape = maps:get(shape, wasm_snapshot:to_parts(Image)),
    Info = wasm:snapshot_info(Image),
    ok = wasm:release(Image),
    {ok, Read} = wasm:load_snapshot(Path, Handle),
    ?assertEqual([<<0:32, 16#FFFFFFFF:32, 3:32, 4:32>>], tables_of(Read)),
    %% What the file says and what the loaded image answers agree.
    ?assertEqual({0, [4], []}, Shape),
    ?assertEqual(Shape, maps:get(shape, wasm_snapshot:to_parts(Read))),
    ?assertEqual(maps:get(bytes, Info),
                 maps:get(bytes, wasm:snapshot_info(Read))),
    ok = slots_answer(Read, #{}),
    ok = wasm:release(Read).

%% `wasm_table:init_funcrefs/3' builds the slots straight from the words:
%% every slot, a null in each hole, the largest word that is not null, an
%% imported function's index, and a table grown past the words, whose slots
%% beyond them keep what they held. The expected list is written out here.
packed_words_fill_a_table_directly(_Config) ->
    Inst = make_ref(),
    Words = [0, 16#FFFFFFFF, 3, 16#FFFFFFFF, 16#FFFFFFFF, 1, 16#FFFFFFFE, 2,
             16#FFFFFFFF, 5],
    Packed = << <<W:32>> || W <- Words >>,
    Expected = [case W of
                    16#FFFFFFFF -> null;
                    F -> {funcref, Inst, F}
                end || W <- Words],
    T = wasm_table:new(length(Words), null),
    ok = wasm_table:set(T, 1, {funcref, other, 9}),
    ok = wasm_table:init_funcrefs(T, Packed, Inst),
    ?assertEqual(Expected, wasm_table:to_list(T)),
    Grown = wasm_table:new(4, null),
    {ok, 4} = wasm_table:grow(Grown, length(Words) + 3 - 4, null),
    Kept = {funcref, other, 7},
    ok = wasm_table:set(Grown, length(Words) + 2, Kept),
    ok = wasm_table:init_funcrefs(Grown, Packed, Inst),
    ?assertEqual(Expected ++ [null, null, Kept], wasm_table:to_list(Grown)),
    Empty = wasm_table:new(2, null),
    ok = wasm_table:init_funcrefs(Empty, <<>>, Inst),
    ?assertEqual([null, null], wasm_table:to_list(Empty)).

%% The file format is unchanged: an image with packed tables writes the bytes
%% the same image wrote with lists, and its shape is the same.
a_packed_image_files_as_the_list_did(Config) ->
    Dir = ?config(priv_dir, Config),
    Init = packed_init(seven()),
    {ok, Image} = wasm:snapshot(Init, #{version => ~"v1",
                                        compatibility_key => ~"k"}),
    ok = wasm:destroy(Init),
    Lists = as_lists(Image),
    ?assertMatch([[_ | _]], tables_of(Lists)),
    ?assertEqual(maps:get(shape, wasm_snapshot:to_parts(Lists)),
                 maps:get(shape, wasm_snapshot:to_parts(Image))),
    A = filename:join(Dir, "packed.img"),
    B = filename:join(Dir, "lists.img"),
    ok = wasm:save_snapshot(Image, A),
    ok = wasm:save_snapshot(Lists, B),
    ?assertEqual(file:read_file(B), file:read_file(A)),
    ok = wasm:release(Image).

%%% ------------------------------------------- producers and consumers ---
%%
%% A packed table must not depend on what made the image or what restores it.
%% Three producers: the live capture, a file (saved, then decoded straight into
%% words), and a parts map written out by hand with list tables, which
%% `from_parts/3' packs. Two consumers: an interpreted restore and one through
%% generated code. Each restore calls every slot, and every producer's image
%% saves to the same bytes.

-define(IMG_RES, 14).
-define(COMPILED, #{compile => true, compile_sync => true, compile_after => 1,
                   compile_force => true}).

every_producer_restores_a_plain_table_alike(Config) ->
    producers_alike(Config, plain, [{ok, [9]}, trap, {ok, [11]}, {ok, [44]}]).

%% Grown from the host past the module's minimum of 4, with an imported
%% function and an own one in the new slots, so a restore must grow its fresh
%% table before it lays the words.
every_producer_restores_a_grown_table_alike(Config) ->
    producers_alike(Config, grown, [{ok, [9]}, trap, {ok, [11]}, {ok, [44]},
                                    trap, {ok, [11]}, {ok, [9]}]).

producers_alike(Config, Shape, Expected) ->
    ct:timetrap({minutes, 3}),
    Dir = ?config(priv_dir, Config),
    Handle = fixture(packed_table),
    {ok, M} = wasm_module_cache:get(Handle),
    Init = init(Handle, seven()),
    ok = shaped(Shape, Init),
    {ok, Captured} = wasm:snapshot(Init, #{version => ~"v1",
                                           compatibility_key => ~"k"}),
    ok = wasm:destroy(Init),
    [Words] = tables_of(Captured),
    ?assert(is_binary(Words)),
    ?assertEqual(length(Expected) * 4, byte_size(Words)),
    CapFile = filename:join(Dir, atom_to_list(Shape) ++ "-capture.img"),
    ok = wasm:save_snapshot(Captured, CapFile),
    {ok, FromFile} = wasm:load_snapshot(CapFile, Handle),
    Parts = (wasm_snapshot:to_parts(Captured))#{tables => [by_hand(Words)]},
    {ok, Built} = wasm_snapshot:from_parts(Parts, Handle, M),
    %% No memory to build: the owner and the page record are the capture's,
    %% which is what `wasm:load_snapshot/2' would attach.
    FromParts = wasm_snapshot:with_owner(
                  wasm_snapshot:build(Built, element(?IMG_RES, Captured)),
                  wasm_snapshot:owner(Captured)),
    {ok, CapBytes} = file:read_file(CapFile),
    [begin
         ?assertEqual({Name, [Words]}, {Name, tables_of(Image)}),
         File = filename:join(Dir, atom_to_list(Shape) ++ "-" ++
                                  atom_to_list(Name) ++ ".img"),
         ok = wasm:save_snapshot(Image, File),
         ?assertEqual({Name, {ok, CapBytes}}, {Name, file:read_file(File)}),
         [?assertEqual({Name, Tier, Expected},
                       {Name, Tier, slots(Image, Tier, length(Expected))})
          || Tier <- [interpreted, compiled]]
     end || {Name, Image} <- [{capture, Captured}, {file, FromFile},
                              {parts, FromParts}]],
    ok = wasm:release(FromFile),
    ok = wasm:release(Captured).

shaped(plain, _Inst) ->
    ok;
shaped(grown, Inst) ->
    #mut{tables = {T}} = wasm_instance:mut(Inst),
    {ok, 4} = wasm_table:grow(T, 3, null),
    ok = wasm_table:set(T, 5, {funcref, Inst#inst.id, 3}),
    wasm_table:set(T, 6, {funcref, Inst#inst.id, 0}).

%% The file's `self' form of a packed table, written out here.
by_hand(Words) ->
    [case W of
         16#FFFFFFFF -> null;
         F -> {funcref, self, F}
     end || <<W:32>> <= Words].

%% Every slot of a fresh restore, called three times, and in the compiled tier
%% only once the module is compiled, which the count of entries confirms.
slots(Image, Tier, N) ->
    Opts = case Tier of
               interpreted -> #{};
               compiled    -> ?COMPILED
           end,
    {ok, Fresh} = wasm:restore(Image, nine(),
                               Opts#{snapshot_hooks => #{~"env" => stateless},
                                     compatibility_key => ~"k"}),
    ok = tiered(Tier, Fresh),
    Entered = maps:get(entered, wasm_jit:counts()),
    Answers = [lists:usort([answer(wasm:call(Fresh, ~"call_at", [I]))
                            || _ <- lists:seq(1, 3)])
               || I <- lists:seq(0, N - 1)],
    ok = wasm:destroy(Fresh),
    ?assertEqual({Tier, true},
                 {Tier, (Tier =:= compiled) =:=
                      (maps:get(entered, wasm_jit:counts()) > Entered)}),
    [?assertMatch({Tier, [_]}, {Tier, A}) || A <- Answers],
    [A || [A] <- Answers].

%% The first call compiles, synchronously, and the calls after it run the
%% generated code.
tiered(interpreted, _Fresh) ->
    ok;
tiered(compiled, Fresh) ->
    {ok, [11]} = wasm:call(Fresh, ~"call_at", [2]),
    wasm_jit:await(Fresh, 60000).

answer({ok, _} = R)                  -> R;
answer({error, #{class := trap}})    -> trap.

%% Decoding a file's funcref table builds the packed words and no list. A
%% list holds at least two words a slot (a cons, and four more for a
%% funcref's tuple) until the decode ends; the packed words are one binary
%% that grows where it is, so what the decode keeps live on its heap stays
%% under a quarter of a word a slot at every collection. What it allocates
%% in all, garbage included, is bounded by
%% `a_packed_table_allocates_under_two_words_a_slot'.
a_file_table_is_packed_without_a_list(_Config) ->
    N = 20000,
    Table = [case I rem 3 of 0 -> null; _ -> {funcref, self, I} end
             || I <- lists:seq(1, N)],
    Bin = wasm_snapshot_file:encode(bare_parts(#{tables => [Table]})),
    {ok, Lim} = wasm_snapshot_file:limits(),
    {Live, Result} =
        peak_live(fun() -> wasm_snapshot_file:decode(Bin, Lim) end),
    ct:pal("decode of ~b slots kept at most ~b words live", [N, Live]),
    ?assert(Live < N div 4, {live, Live}),
    {ok, #{tables := [Packed]}} = Result,
    ?assertEqual(<< <<(case E of null -> 16#FFFFFFFF;
                                 {funcref, self, F} -> F
                       end):32>> || E <- Table >>, Packed).

%% Decoding a file's funcref table allocates under two heap words a slot in
%% `wasm_snapshot_file', garbage included. From OTP 29.2, where each append
%% to a binary builds a term, appending one entry at a time allocated five
%% words a slot, 101,365 for 20,000; four at a time it allocates about a
%% word and a third. Up to OTP 29.1 the compiler appends in place and the
%% decode allocates about 1,400 words either way, so only a build from OTP
%% 29.2's compiler can fail this (`test/audit/PERF.md', "Reads built by a
%% comprehension").
a_packed_table_allocates_under_two_words_a_slot(_Config) ->
    N = 20000,
    Table = [case I rem 3 of 0 -> null; _ -> {funcref, self, I} end
             || I <- lists:seq(1, N)],
    Bin = wasm_snapshot_file:encode(bare_parts(#{tables => [Table]})),
    {ok, Lim} = wasm_snapshot_file:limits(),
    {Result, Words} =
        allocated(wasm_snapshot_file,
                  fun() -> wasm_snapshot_file:decode(Bin, Lim) end),
    ct:pal("decode of ~b slots allocated ~b words", [N, Words]),
    ?assert(Words < 2 * N, {words, Words}),
    {ok, #{tables := [Packed]}} = Result,
    ?assertEqual(4 * N, byte_size(Packed)).

%% What `Fun' answers, run in a fresh process, and the heap words the
%% functions of `Mod' allocated there while it ran, from `call_memory'
%% tracing. The process reads its own counters before it exits.
allocated(Mod, Fun) ->
    Self = self(),
    {Pid, Ref} =
        spawn_monitor(
          fun() ->
                  _ = erlang:trace_pattern({Mod, '_', '_'}, true,
                                           [call_memory]),
                  1 = erlang:trace(self(), true, [call]),
                  R = Fun(),
                  1 = erlang:trace(self(), false, [call]),
                  Words = lists:sum(
                            [W || {F, A} <- Mod:module_info(functions),
                                  {call_memory, Rows}
                                      <- [erlang:trace_info({Mod, F, A},
                                                            call_memory)],
                                  is_list(Rows),
                                  {P, _Calls, W} <- Rows,
                                  P =:= self()]),
                  _ = erlang:trace_pattern({Mod, '_', '_'}, false,
                                           [call_memory]),
                  Self ! {self(), R, Words}
          end),
    receive
        {Pid, R, Words} ->
            erlang:demonitor(Ref, [flush]),
            {R, Words};
        {'DOWN', Ref, process, Pid, Why} ->
            error({allocated, Why})
    end.

%% The most words live on a fresh process's heap after any collection while
%% it runs `Fun', from the collections traced in it, and what `Fun' answers.
peak_live(Fun) ->
    Self = self(),
    P = spawn(fun() ->
                      receive go -> ok end,
                      R = Fun(),
                      Self ! {done, self(), R}
              end),
    1 = erlang:trace(P, true, [garbage_collection]),
    P ! go,
    R = receive {done, P, R0} -> R0 end,
    Ref = erlang:trace_delivered(P),
    receive {trace_delivered, P, Ref} -> ok end,
    {most_live(0), R}.

most_live(Max) ->
    receive
        {trace, _, E, I} when E =:= gc_major_end; E =:= gc_minor_end ->
            most_live(max(Max, used(I)));
        {trace, _, _, _} ->
            most_live(Max)
    after 0 ->
        Max
    end.

used(Info) ->
    proplists:get_value(heap_size, Info) +
        proplists:get_value(old_heap_size, Info).

bare_parts(Overrides) ->
    maps:merge(#{hash => <<0:256>>, version => ~"1", key => ~"k",
                 shape => undefined, globals => [], tables => [],
                 mems => [], dropped => {#{}, #{}}, hooks => #{}},
               Overrides).

%% The packed path spends the node budget and the depth the term path would.
%% Two tables of one size, one packed and one the decoder cannot pack (a
%% negative index), are decoded under every node limit and every depth around
%% their cost, and each limit refuses both or neither, by the same name.
the_packed_decode_keeps_the_term_decode_limits(_Config) ->
    Packable = [{funcref, self, 1}, null, {funcref, self, 0}],
    Declined = [{funcref, self, -1}, null, {funcref, self, 0}],
    {ok, Lim} = wasm_snapshot_file:limits(),
    Decode = fun(T, L) ->
                     case wasm_snapshot_file:decode(
                            wasm_snapshot_file:encode(
                              bare_parts(#{tables => [T]})), L) of
                         {ok, _}                 -> ok;
                         {error, #{kind := K}} -> K
                     end
             end,
    Outcomes = [{L, Decode(Packable, L), Decode(Declined, L)}
                || L <- [Lim#{nodes := K} || K <- lists:seq(1, 40)] ++
                        [Lim#{depth := D} || D <- lists:seq(1, 6)]],
    [?assertEqual({L, B}, {L, A}) || {L, A, B} <- Outcomes],
    %% Both answers occur, so the limits really were crossed.
    ?assertEqual([ok, snapshot_too_deep, snapshot_too_many_nodes],
                 lists:usort([A || {_, A, _} <- Outcomes])),
    %% And the packed path stops where the budget runs out, as the term path
    %% does, rather than packing the whole table first: a large table under a
    %% small node limit costs what the same table costs when the term path
    %% decodes it from its first entry. Without the stop it costs a reduction
    %% or more per entry beyond the limit.
    N = 200000,
    Small = Lim#{nodes := 1000},
    Costs = [begin
                 Bin = wasm_snapshot_file:encode(
                         bare_parts(#{tables => [[First | Rest]]})),
                 reductions(fun() -> wasm_snapshot_file:decode(Bin, Small) end)
             end || Rest <- [[{funcref, self, I} || I <- lists:seq(2, N)]],
                    First <- [{funcref, self, 1}, {funcref, self, -1}]],
    [{PackedCost, {error, #{kind := snapshot_too_many_nodes}}},
     {TermCost, {error, #{kind := snapshot_too_many_nodes}}}] = Costs,
    ct:pal("under a 1000 node limit: packed path ~b, term path ~b reductions",
           [PackedCost, TermCost]),
    ?assert(PackedCost < TermCost + N div 4).

reductions(Fun) ->
    Self = self(),
    P = spawn(fun() ->
                      {reductions, R0} = process_info(self(), reductions),
                      R = Fun(),
                      {reductions, R1} = process_info(self(), reductions),
                      Self ! {self(), R1 - R0, R}
              end),
    receive {P, Cost, R} -> {Cost, R} end.

%% The decoder packs any index below the null word, since it cannot know the
%% module's function count; an index past it is still refused when the image
%% is bound to the module, as the list form was.
an_out_of_range_funcref_on_disk_is_refused(_Config) ->
    {ok, Lim} = wasm_snapshot_file:limits(),
    {ok, Parts} = wasm_snapshot_file:decode(
                    wasm_snapshot_file:encode(
                      bare_parts(#{tables => [[null, {funcref, self, 99}]]})),
                    Lim),
    ?assertMatch(#{tables := [<<16#FFFFFFFF:32, 99:32>>]}, Parts),
    Two = #limits{min = 2},
    ?assertMatch({error, #{kind := snapshot_invalid_value,
                           ctx := #{shape := funcref}}},
                 wasm_snapshot:from_parts(Parts, {wasm_module, <<0:256>>},
                                          with_table(module_with(1), Two))),
    ?assertMatch({ok, _},
                 wasm_snapshot:from_parts(Parts, {wasm_module, <<0:256>>},
                                          with_table(module_with(100), Two))),
    %% A binary that is not whole words is no table at all.
    ?assertMatch({error, #{kind := snapshot_corrupt}},
                 restore_parts(#{tables => [<<0, 0, 0>>]}, module_with(1))).

%% **A fresh instance is not zero.** `wasm_instance:new/3` runs the active data
%% segments before a restore sees it, so a restore that skipped the regions it
%% believed were already zero would leave the segment's byte where `init()`
%% wrote a zero. The fixture's segment fills 256 bytes with 0xAA and `init()`
%% zeroes byte 0, so the low byte of the answer is the whole assertion.
a_data_segment_the_guest_zeroed_stays_zero(_Config) ->
    Image = image_of(plain(zeroed_data)),
    Want = 0 bor (16#99 bsl 8) bor (16#AA bsl 16),
    ?assertEqual({ok, [Want]}, handled(Image)),
    ?assertEqual({ok, [Want]}, handled(Image)).

%% The case above cannot fail for the reason it names, and this one can.
%%
%% `wasm_snapshot:runs/1` aligns a run's start down to 8 and its end up to 8,
%% so the single zeroed byte above is inside the run that follows it and gets
%% written back correctly however the memory underneath was prepared. It was
%% asserting that a run is written, not that a gap is zero.
%%
%% This fixture zeroes **sixteen aligned bytes**, which fall between two runs
%% and are written by nothing. It is what says a restored memory is zero where
%% the image is zero, which is what lets `restore/4` ask `wasm_instance:new/3`
%% to skip the active data segments and lay only the runs. Against a build that
%% skips the fills while still applying the segments, this reads 16#AAAA.
a_zeroed_gap_between_runs_stays_zero(_Config) ->
    Image = image_of(plain(zeroed_gap)),
    Want = 0 bor (0 bsl 8) bor (16#99 bsl 16),
    ?assertEqual({ok, [Want]}, handled(Image)),
    ?assertEqual({ok, [Want]}, handled(Image)).

%% An external reference is whatever the embedder handed over, and none of what
%% it can be means anything outside this node. The check that was here named
%% `{externref, _}`, a term nothing constructs, so a pid went into an image
%% unremarked.
a_global_holding_a_host_term_refuses_the_capture(_Config) ->
    Handle = fixture(holds_host_value),
    Self = self(),
    Get = fun(_Ctx, []) -> {ok, [Self]} end,
    {ok, Inst} = wasm:instantiate(Handle, #{{~"env", ~"get"} => Get},
                                  #{snapshotable => true,
                                    snapshot_hooks => #{~"env" => stateless}}),
    {ok, _} = wasm:call(Inst, ~"init", []),
    ?assertMatch({error, #{kind := foreign_reference_not_snapshottable,
                           ctx := #{shape := pid}}},
                 wasm:snapshot(Inst)),
    ok = wasm:destroy(Inst).

%%% ------------------------------------------------------------- on disk ---

image_file(Config) ->
    filename:join(?config(priv_dir, Config), "image.img").

%% An image can hold what the guest read while it initialised, so only this
%% node's user may read the file. Fail-first: the file took the umask's mode,
%% readable by everyone under the usual 022.
an_image_file_is_its_owners_alone(Config) ->
    Path = image_file(Config),
    Handle = fixture(reactor),
    Init = init(Handle, #{}),
    {ok, Image} = wasm:snapshot(Init, #{}),
    ok = wasm:save_snapshot(Image, Path),
    {ok, #file_info{mode = Mode}} = file:read_file_info(Path),
    ?assertEqual(8#600, Mode band 8#777),
    ok = wasm:release(Image),
    ok = wasm:destroy(Init).

%% The bytes a storage of one's own keeps: what `encode_snapshot/1' gives,
%% `decode_snapshot/2' takes back for the module the caller names, as a file
%% would be; another module's handle is refused by name. Fail-first: neither
%% function existed.
an_image_survives_its_own_bytes(_Config) ->
    Handle = fixture(reactor),
    Init = init(Handle, #{}),
    {ok, Image} = wasm:snapshot(Init, #{version => ~"v1"}),
    Live = wasm:call(Init, ~"handle", []),
    {ok, Bin} = wasm:encode_snapshot(Image),
    ok = wasm:release(Image),
    ok = wasm:destroy(Init),
    {ok, Read} = wasm:decode_snapshot(Bin, Handle),
    ?assertEqual(~"v1", maps:get(version, wasm:snapshot_info(Read))),
    Opts = #{snapshotable => true, snapshot_hooks => #{}},
    {ok, R} = wasm:restore(Read, #{}, Opts),
    ?assertEqual(Live, wasm:call(R, ~"handle", [])),
    ok = wasm:destroy(R),
    ok = wasm:release(Read),
    ?assertMatch({error, #{kind := snapshot_wrong_module}},
                 wasm:decode_snapshot(Bin, fixture(started))),
    ?assertMatch({error, _}, wasm:decode_snapshot(<<"not an image">>, Handle)).

%% Two nodes keeping images in one directory, as two releases sharing the
%% default one do, save to the same path at the same time, many times: every
%% save lands, what is left is a whole image, and no temporary is left behind.
%% This passed before the exclusive writer too: two fresh nodes draw
%% `unique_integer/1' from different offsets, so the old names rarely met. The
%% case that shows a taken name is never written into is
%% `wasm_file_cache_SUITE:a_temporary_another_writer_holds_is_never_written'.
two_nodes_saving_one_path_never_share_a_temporary(Config) ->
    Dir = filename:join(?config(priv_dir, Config), "shared"),
    ok = filelib:ensure_path(Dir),
    Path = filename:join(Dir, "image.img"),
    Peers = [begin
                 {ok, P, _} = peer:start_link(
                                #{connection => standard_io,
                                  args => ["-pa" | code:get_path()]}),
                 P
             end || _ <- [1, 2]],
    try
        Self = self(),
        [spawn_link(fun() ->
                            Self ! {saved, P, peer:call(P, ?MODULE, save_many,
                                                        [Path, 300], 120000)}
                    end) || P <- Peers],
        Failed = [receive {saved, P, F} -> F after 150000 -> ct:fail(slow) end
                  || P <- Peers],
        ?assertEqual([[], []], Failed),
        ?assertMatch({ok, _}, wasm:load_snapshot(Path, fixture(reactor))),
        ?assertEqual([], filelib:wildcard(filename:join(Dir, "*.tmp")))
    after
        [peer:stop(P) || P <- Peers]
    end.

%% In a peer: capture the reactor's image, then save it `N' times to `Path',
%% answering every save that did not answer `ok'.
save_many(Path, N) ->
    {ok, _} = application:ensure_all_started(wasm),
    Init = init(fixture(reactor), #{}),
    {ok, Image} = wasm:snapshot(Init, #{}),
    [R || R <- [wasm:save_snapshot(Image, Path) || _ <- lists:seq(1, N)],
          R =/= ok].

%% The whole point, in one case: capture here, restore from a file, and get
%% what the live image gave. Twice, because an image read once must serve every
%% request after it.
an_image_survives_a_file(Config) ->
    Path = image_file(Config),
    Handle = fixture(reactor),
    Init = init(Handle, #{}),
    {ok, Image} = wasm:snapshot(Init, #{version => ~"v1",
                                        compatibility_key => ~"k"}),
    Live = wasm:call(Init, ~"handle", []),
    ok = wasm:save_snapshot(Image, Path),
    ok = wasm:release(Image),
    ok = wasm:destroy(Init),
    {ok, Read} = wasm:load_snapshot(Path, Handle),
    ?assertEqual(~"v1", maps:get(version, wasm:snapshot_info(Read))),
    Opts = #{snapshotable => true, snapshot_hooks => #{},
             compatibility_key => ~"k"},
    {ok, A} = wasm:restore(Read, #{}, Opts),
    {ok, B} = wasm:restore(Read, #{}, Opts),
    ?assertEqual(Live, wasm:call(A, ~"handle", [])),
    ?assertEqual(Live, wasm:call(B, ~"handle", [])),
    ok = wasm:destroy(A),
    ok = wasm:destroy(B),
    ok = wasm:release(Read).

%% One flipped byte, and the digest is checked before anything in the payload
%% is used rather than after.
a_corrupt_image_is_refused(Config) ->
    Path = image_file(Config),
    Handle = written(Config, Path),
    {ok, <<Head:40/binary, B, Rest/binary>>} = file:read_file(Path),
    ok = file:write_file(Path, <<Head/binary, (B bxor 255), Rest/binary>>),
    ?assertMatch({error, #{kind := snapshot_corrupt}},
                 wasm:load_snapshot(Path, Handle)).

%% Checked against the length the header states, so a short read is a refusal
%% and not a digest over whatever arrived.
a_truncated_image_is_refused(Config) ->
    Path = image_file(Config),
    Handle = written(Config, Path),
    {ok, Bin} = file:read_file(Path),
    ok = file:write_file(Path, binary:part(Bin, 0, byte_size(Bin) - 3)),
    ?assertMatch({error, #{kind := snapshot_truncated}},
                 wasm:load_snapshot(Path, Handle)).

%% **The forgery, from the other side.** On the live path `restore/3` takes the
%% module from the image, which is what leaves no argument to forge. Off disk
%% that inverts: a file naming its own module would pick whichever resident one
%% suited it, so the caller names the module and the image must match.
an_image_for_another_module_is_refused(Config) ->
    Path = image_file(Config),
    _ = written(Config, Path),
    ?assertMatch({error, #{kind := snapshot_wrong_module}},
                 wasm:load_snapshot(Path, fixture(started))).

%% A file is checked against the module it is bound to before it is a hit, so
%% one with more or fewer globals or tables than the module defines, or a
%% table outside the module's limits, is refused by name when it is read.
%% Fail-first: each of these loaded, and its restore answered `internal'.
an_image_of_another_shape_is_refused(_Config) ->
    Handle = fixture(reactor),
    Init = init(Handle, #{}),
    {ok, Image} = wasm:snapshot(Init, #{version => ~"v1",
                                        compatibility_key => ~"k"}),
    {ok, Bin} = wasm:encode_snapshot(Image),
    ok = wasm:release(Image),
    ok = wasm:destroy(Init),
    {ok, Lim} = wasm_snapshot_file:limits(),
    {ok, #{globals := [G | _] = Gs, tables := [T]} = Parts} =
        wasm_snapshot_file:decode(Bin, Lim),
    %% reactor's table is two entries, at its minimum.
    ?assertEqual(8, byte_size(T)),
    Forged = [{extra_global, Parts#{globals := Gs ++ [G]}},
              {missing_global, Parts#{globals := tl(Gs)}},
              {extra_table, Parts#{tables := [T, T]}},
              {missing_table, Parts#{tables := []}},
              {table_below_its_minimum,
               Parts#{tables := [binary:part(T, 0, 4)]}}],
    Answers = [{Name, kind(wasm:decode_snapshot(
                             wasm_snapshot_file:encode(P), Handle))}
               || {Name, P} <- Forged],
    ?assertEqual([{Name, snapshot_wrong_shape} || {Name, _} <- Forged],
                 Answers),
    %% The file as it was still loads, so the refusals are the forgeries'.
    {ok, Read} = wasm:decode_snapshot(Bin, Handle),
    ok = wasm:release(Read),
    %% No fixture declares a table maximum, so the module is built here.
    Capped = with_table(module_with(1), #limits{min = 1, max = 1}),
    ?assertMatch({ok, _}, restore_parts(#{tables => [[null]]}, Capped)),
    ?assertMatch({error, #{kind := snapshot_wrong_shape}},
                 restore_parts(#{tables => [[null, null]]}, Capped)).

kind({ok, Image}) -> ok = wasm:release(Image), loaded;
kind({error, #{kind := Kind}}) -> Kind.

%% The size ceilings are operator settings, so an image larger than the
%% configured stored limit is refused before its payload is read.
an_image_over_the_ceiling_is_refused(Config) ->
    Path = image_file(Config),
    Handle = written(Config, Path),
    application:set_env(wasm, max_snapshot_stored_bytes, 8),
    try
        ?assertMatch({error, #{kind := snapshot_too_large}},
                     wasm:load_snapshot(Path, Handle))
    after
        application:unset_env(wasm, max_snapshot_stored_bytes)
    end.

%% A malformed ceiling is a named refusal, not a raise out of the public API.
a_malformed_ceiling_is_refused(Config) ->
    Path = image_file(Config),
    Handle = written(Config, Path),
    application:set_env(wasm, max_snapshot_inflated_bytes, not_a_number),
    try
        ?assertMatch({error, #{kind := snapshot_config_invalid}},
                     wasm:load_snapshot(Path, Handle))
    after
        application:unset_env(wasm, max_snapshot_inflated_bytes)
    end.

%% **Nothing a file supplies becomes an atom.** The name is replaced with one
%% of the same length that this node has never seen, and the digest recomputed,
%% so the refusal is the atom check rather than the corruption check. The
%% header layout is known here on purpose: a case that could not build a valid
%% image with one bad field could not test this at all.
an_image_naming_an_unknown_atom_is_refused(Config) ->
    Path = image_file(Config),
    Handle = fixture(reactor),
    Init = init(Handle, #{}),
    {ok, Image} = wasm:snapshot(Init, #{version => ~"v1",
                                        compatibility_key => known_atom()}),
    ok = wasm:save_snapshot(Image, Path),
    ok = wasm:release(Image),
    ok = wasm:destroy(Init),
    {ok, Bin} = file:read_file(Path),
    %% magic 8, format 2, ABI 4, payload length 4, then the digest.
    <<Head:18/binary, _Digest:32/binary, Payload/binary>> = Bin,
    Known = atom_to_binary(known_atom(), utf8),
    Unknown = <<"qqq_absent_in_this_node_alwayss">>,
    ?assertEqual(byte_size(Known), byte_size(Unknown)),
    Patched = binary:replace(Payload, Known, Unknown),
    ?assertNotEqual(Payload, Patched),
    ok = file:write_file(Path, <<Head/binary,
                                 (crypto:hash(sha256, Patched))/binary,
                                 Patched/binary>>),
    ?assertMatch({error, #{kind := snapshot_unknown_atom}},
                 wasm:load_snapshot(Path, Handle)).

known_atom() -> zzz_present_in_this_node_always.

%% The counter is seeded once, deterministically, so concurrent charges all
%% land on the same `atomics' cell and none is lost. The old lazy creation
%% raced two `atomics:new' calls and dropped charges against the loser.
concurrent_charges_are_all_counted(_Config) ->
    Base = wasm_snapshot_owner:charged(),
    N = 200,
    Self = self(),
    Pids = [spawn(fun() ->
                          {ok, _} = wasm_keeper:image_reserve(1, self(),
                                                              make_ref()),
                          Self ! {done, self()},
                          receive stop -> ok end
                  end) || _ <- lists:seq(1, N)],
    [receive {done, P} -> ok after 5000 -> ct:fail(timeout) end || P <- Pids],
    ?assertEqual(Base + N, wasm_snapshot_owner:charged()),
    %% Each image's only holder goes, and with it the charge.
    [P ! stop || P <- Pids],
    ?assertEqual(Base, until_charged(Base, 100)).

%% A counter an older, racy build left is not trusted after an upgrade: a new
%% charge fails closed by name, and the diagnostics never raise.
charge_fails_closed_on_a_legacy_counter(_Config) ->
    Handle = fixture(reactor),
    Init = init(Handle, #{}),
    with_counter({legacy_bare_ref, atomics:new(1, [])},
                 fun() ->
                         ?assertMatch({error, #{kind := snapshot_counter_untrusted}},
                                      wasm:snapshot(Init)),
                         ?assertEqual(0, wasm_snapshot_owner:charged())
                 end),
    ok = wasm:destroy(Init).

%% Reachable on a hot upgrade where the old build never created its lazy
%% counter: the application is up but the counter is absent.
charge_fails_closed_when_the_counter_is_missing(_Config) ->
    Handle = fixture(reactor),
    Init = init(Handle, #{}),
    Saved = persistent_term:get(?SNAPSHOT_BUDGET_KEY),
    _ = persistent_term:erase(?SNAPSHOT_BUDGET_KEY),
    try
        ?assertMatch({error, #{kind := snapshot_counter_uninitialised}},
                     wasm:snapshot(Init)),
        ?assertEqual(0, wasm_snapshot_owner:charged())
    after
        persistent_term:put(?SNAPSHOT_BUDGET_KEY, Saved),
        ok = wasm:destroy(Init)
    end.

%% Swap the counter for a given value, run F, and restore the real one so the
%% node's live budget is untouched.
with_counter(Value, F) ->
    Saved = persistent_term:get(?SNAPSHOT_BUDGET_KEY),
    _ = persistent_term:put(?SNAPSHOT_BUDGET_KEY, Value),
    try F()
    after
        persistent_term:put(?SNAPSHOT_BUDGET_KEY, Saved)
    end.

%% Restore validates each stored value against the same allowlist capture uses.
%% An external reference is a bare host term; a forged image that slipped one
%% into a global would hand it to a host function as if the host had made it.
an_injected_external_reference_is_refused(_Config) ->
    ?assertMatch({error, #{kind := snapshot_invalid_value}},
                 restore_parts(#{globals => [{extern, evil}]}, module_with(1))).

%% A funcref names a function by index; restore writes it straight into a table,
%% so an index past the module's functions is refused rather than reaching an
%% out-of-range `element/2`.
an_out_of_range_funcref_is_refused(_Config) ->
    ?assertMatch({error, #{kind := snapshot_invalid_value}},
                 restore_parts(#{tables => [[{funcref, self, 99}]]},
                               module_with(1))).

%% Restore re-applies the module eligibility capture enforces. An imported
%% memory, table or global is caller-owned; restoring into it would overwrite
%% or alias somebody else's state.
an_image_for_a_module_with_imported_state_is_refused(_Config) ->
    Imported = (module_with(1))#module{
                 imports = [#import{module = ~"env", name = ~"g",
                                    desc = {global,
                                            #globaltype{valtype = i32,
                                                        mut = const}}}]},
    ?assertMatch({error, #{kind := imported_state_not_snapshottable}},
                 restore_parts(#{}, Imported)).

%% A shared memory has no single owner an image can speak for.
an_image_with_a_shared_memory_is_refused(_Config) ->
    Shared = (module_with(1))#module{
               mems = [#memtype{limits = #limits{min = 1, shared = true}}]},
    ?assertMatch({error, #{kind := shared_memory_not_snapshottable}},
                 restore_parts(#{}, Shared)).

%% Build a well-formed parts map with one field overridden, and run it through
%% the off-disk validation for a given module.
restore_parts(Overrides, M) ->
    Hash = <<0:256>>,
    Parts = maps:merge(#{hash => Hash, version => ~"1", key => ~"k",
                         shape => undefined, globals => [], tables => [],
                         mems => [], dropped => {[], []}, hooks => #{}},
                       Overrides),
    wasm_snapshot:from_parts(Parts, {wasm_module, Hash}, M).

module_with(NFuncs) ->
    #module{identity = {sha256, <<0:256>>},
            funcs = [#func{type = 0} || _ <- lists:seq(1, NFuncs)]}.

%% One funcref table of these limits: an image with one table is bound only to
%% a module that declares one.
with_table(M, Limits) ->
    M#module{tables = [#tabletype{limits = Limits,
                                  elemtype = {ref, null, func}}]}.

written(Config, Path) ->
    Handle = fixture(reactor),
    _ = written_to(Config, Path),
    Handle.

written_to(_Config, Path) ->
    Handle = fixture(reactor),
    Init = init(Handle, #{}),
    {ok, Image} = wasm:snapshot(Init, #{version => ~"v1",
                                        compatibility_key => ~"k"}),
    ok = wasm:save_snapshot(Image, Path),
    ok = wasm:release(Image),
    ok = wasm:destroy(Init),
    Path.

%%% ------------------------------------------------ the directory is bounded ---

%% Files in `Dir', capped at `Max'. The suite runs with no storage
%% (`test/sys.config'), so the case names the file storage itself and puts
%% back what was there.
with_store(Dir, Max, F) ->
    ok = filelib:ensure_path(Dir),
    with_env(snapshot_storage, {wasm_snapshot_storage_file, #{}}, fun() ->
        with_env(snapshot_dir, Dir, fun() ->
            with_env(max_snapshot_dir_bytes, Max, F)
        end)
    end).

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

images(Dir) -> filelib:wildcard(filename:join(Dir, "*.img")).

total(Dir) -> lists:sum([filelib:file_size(F) || F <- images(Dir)]).

%% Files an image under a key of its own, the way a worker does for a distinct
%% module or adapter version.
file_one(Handle, Key) ->
    Init = init(Handle, #{}),
    {ok, Image} = wasm:snapshot(Init, #{version => ~"v1",
                                        compatibility_key => Key}),
    ok = wasm_snapshot_store:store(
           wasm_snapshot_store:key(hash_of(Handle), ~"v1", Key,
                                   wasm_snapshot_file:image_abi()),
           Image, undefined),
    ok = wasm:release(Image),
    ok = wasm:destroy(Init).

hash_of({wasm_module, Hash}) -> Hash.

%% **The disk-filling bug, as an assertion.** A worker files an image per
%% module, version and compatibility key, and before this nothing ever removed
%% one: the directory grew with the deploy count until the disk was full.
a_filed_image_directory_stays_under_its_cap(Config) ->
    Dir = filename:join(?config(priv_dir, Config), "capped"),
    Handle = fixture(reactor),
    %% Room for one image and not two. The images are a few hundred bytes, so
    %% the cap is too -- which is the whole reason it is a setting rather than
    %% a constant nothing can reach.
    One = filed_size(Config, Handle),
    with_store(Dir, One + (One div 2), fun() ->
        [file_one(Handle, K) || K <- [~"a", ~"b", ~"c", ~"d"]],
        ?assert(total(Dir) =< One + (One div 2)),
        ?assertMatch([_], images(Dir)),
        %% And what survived is still usable, not a truncated remnant.
        [Survivor] = images(Dir),
        ?assertMatch({ok, _}, wasm:load_snapshot(Survivor, Handle))
    end).

%% How big one image is on disk, measured rather than guessed, so the cap in
%% the case above tracks the format instead of a number that rots.
filed_size(Config, Handle) ->
    Dir = filename:join(?config(priv_dir, Config), "sizing"),
    with_store(Dir, 1 bsl 40, fun() ->
        file_one(Handle, ~"sizing"),
        [F] = images(Dir),
        filelib:file_size(F)
    end).

%% `wasm:save_snapshot/2` writes `<hex>.img.<n>.tmp` and renames. A node that
%% dies in between leaves one, and `purge/0` globbed `*.img`, so it did not.
a_purge_takes_the_half_written_files_too(Config) ->
    Dir = filename:join(?config(priv_dir, Config), "purged"),
    Handle = fixture(reactor),
    with_store(Dir, 1 bsl 40, fun() ->
        file_one(Handle, ~"p"),
        [Img] = images(Dir),
        Tmp = Img ++ ".999.tmp",
        ok = file:write_file(Tmp, ~"half written"),
        ok = wasm_snapshot_store:purge(),
        ?assertEqual([], filelib:wildcard(filename:join(Dir, "*")))
    end).

%%% ---------------------------------------------------------- the setting ---
%%
%% Every case above sets the cap low and watches eviction happen, and **all of
%% them would pass against a hardcoded cap of the same size**. These are what
%% say the setting is read, what an absent or unusable one does, and *when* a
%% change takes effect.

with_cap(Max, F) ->
    application:set_env(wasm, max_snapshot_dir_bytes, Max),
    try F() after application:unset_env(wasm, max_snapshot_dir_bytes) end.

an_unset_cap_is_the_default(_Config) ->
    ok = application:unset_env(wasm, max_snapshot_dir_bytes),
    %% The resolved number, not "a small directory survived", which would pass
    %% with no cap at all.
    ?assertEqual(512 * 1024 * 1024, wasm_snapshot_store:max_bytes()).

%% Two values, because one cannot tell a setting being read from a constant
%% that happens to match it.
a_set_cap_is_the_one_reported(_Config) ->
    with_cap(4096, fun() -> ?assertEqual(4096, wasm_snapshot_store:max_bytes()) end),
    with_cap(99, fun() -> ?assertEqual(99, wasm_snapshot_store:max_bytes()) end).

%% Taken literally, a cap of `0` or `-1` deletes every image on the next store,
%% and a float reaches `lists:sum/1` comparisons that silently do the wrong
%% thing. The same treatment `compile_max_heap_words` already gets.
a_cap_that_is_not_a_size_falls_back(_Config) ->
    Default = 512 * 1024 * 1024,
    [with_cap(Bad, fun() ->
         ?assertEqual(Default, wasm_snapshot_store:max_bytes())
     end) || Bad <- [-1, 1.5, unlimited, ~"512"]].

%% Read on every store, so a change is in force from the next one. This pins
%% both that the value is read and when.
a_raised_cap_takes_effect_at_the_next_store(Config) ->
    Dir = filename:join(?config(priv_dir, Config), "raised"),
    Handle = fixture(reactor),
    One = filed_size(Config, Handle),
    with_store(Dir, One + (One div 2), fun() ->
        [file_one(Handle, K) || K <- [~"a", ~"b"]],
        ?assertMatch([_], images(Dir)),
        %% Room for three now, and the next store is what notices.
        application:set_env(wasm, max_snapshot_dir_bytes, One * 3 + 100),
        [file_one(Handle, K) || K <- [~"c", ~"d"]],
        ?assertEqual(3, length(images(Dir)))
    end).

%% The surprising half of "eviction happens on a store": lowering the setting
%% does nothing until something is written, and `purge/0` is what shrinks a
%% directory now. Worth an assertion rather than only a sentence in the guide.
a_lowered_cap_does_not_shrink_the_directory(Config) ->
    Dir = filename:join(?config(priv_dir, Config), "lowered"),
    Handle = fixture(reactor),
    One = filed_size(Config, Handle),
    with_store(Dir, One * 4, fun() ->
        [file_one(Handle, K) || K <- [~"a", ~"b", ~"c"]],
        ?assertEqual(3, length(images(Dir))),
        application:set_env(wasm, max_snapshot_dir_bytes, One),
        %% No store, so nothing moved.
        ?assertEqual(3, length(images(Dir))),
        %% And this is the way to shrink one now.
        ok = wasm_snapshot_store:purge(),
        ?assertEqual([], images(Dir))
    end).

%%% ------------------------------------------------------------ the storage ---
%%
%% The store files through the `snapshot_storage' setting. The cases above use
%% the default, files in `snapshot_dir'; these name the storage.

with_storage(Storage, F) ->
    with_env(snapshot_storage, Storage, F).

%% The key `file_one/2' files under.
key_for(Handle, Key) ->
    wasm_snapshot_store:key(hash_of(Handle), ~"v1", Key,
                            wasm_snapshot_file:image_abi()).

%% A backend of your own is called with its options, and what it answers is
%% what a lookup reads back, checked against the module before it is used.
an_image_goes_to_the_storage_the_setting_names(_Config) ->
    Handle = fixture(reactor),
    T = recording_image_store:new(),
    with_storage({recording_image_store, #{table => T}}, fun() ->
        Key = key_for(Handle, ~"s"),
        ?assertEqual(miss, wasm_snapshot_store:lookup(Key, Handle)),
        file_one(Handle, ~"s"),
        ?assertEqual([Key], recording_image_store:images(T)),
        {ok, Image} = wasm_snapshot_store:lookup(Key, Handle),
        ?assertEqual(Handle, wasm_snapshot:module_of(Image)),
        ok = wasm:release(Image),
        ?assertMatch([{get, miss}, {put, ok}, {get, {ok, _}}],
                     recording_image_store:calls(T))
    end).

%% `delete/1' forgets one key and leaves the others, in a backend of your own
%% and in files.
a_deleted_key_is_a_miss(Config) ->
    Handle = fixture(reactor),
    Gone = key_for(Handle, ~"gone"),
    Kept = key_for(Handle, ~"kept"),
    Check = fun() ->
                file_one(Handle, ~"gone"),
                file_one(Handle, ~"kept"),
                ok = wasm_snapshot_store:delete(Gone),
                ?assertEqual(miss, wasm_snapshot_store:lookup(Gone, Handle)),
                {ok, Image} = wasm_snapshot_store:lookup(Kept, Handle),
                ok = wasm:release(Image)
            end,
    T = recording_image_store:new(),
    with_storage({recording_image_store, #{table => T}}, Check),
    ?assertEqual([Kept], recording_image_store:images(T)),
    Dir = filename:join(?config(priv_dir, Config), "deleted"),
    with_store(Dir, 1 bsl 40, Check),
    ?assertMatch([_], images(Dir)).

%% `none' keeps nothing, even with a directory named.
none_keeps_nothing(Config) ->
    Dir = filename:join(?config(priv_dir, Config), "none"),
    Handle = fixture(reactor),
    with_store(Dir, 1 bsl 40, fun() ->
        with_storage(none, fun() ->
            file_one(Handle, ~"n"),
            ?assertEqual([], images(Dir)),
            ?assertEqual(miss, wasm_snapshot_store:lookup(key_for(Handle, ~"n"),
                                                          Handle))
        end)
    end).

%% A setting of another shape answers the default, files in `snapshot_dir',
%% and is said once rather than at every store. The value is the case's own,
%% since each distinct one is said once per node.
a_malformed_storage_setting_falls_back_with_one_warning(Config) ->
    Dir = filename:join(?config(priv_dir, Config), "malformed"),
    Handle = fixture(reactor),
    Bad = {erlang:unique_integer([positive]), files},
    Said = listening(fun() ->
        with_store(Dir, 1 bsl 40, fun() ->
            with_storage(Bad, fun() ->
                ?assertEqual({wasm_snapshot_storage_file, #{}},
                             wasm_snapshot_store:storage()),
                [file_one(Handle, K) || K <- [~"m1", ~"m2"]]
            end)
        end)
    end),
    ?assertEqual(2, length(images(Dir))),
    ?assertMatch([_],
                 [L || L <- Said, binary:match(L, ~"setting") =/= nomatch]).

%% A backend that raises is a miss, a store that answers `ok' anyway, and one
%% line per callback however many calls fail.
a_storage_that_raises_is_a_miss_and_said_once(_Config) ->
    Handle = fixture(reactor),
    T = recording_image_store:new(),
    Said = listening(fun() ->
        with_storage({recording_image_store, #{table => T, raise => true}},
                     fun() ->
            [file_one(Handle, K) || K <- [~"r1", ~"r2"]],
            [?assertEqual(miss, wasm_snapshot_store:lookup(key_for(Handle, K),
                                                           Handle))
             || K <- [~"r1", ~"r2"]],
            ok = wasm_snapshot_store:delete(key_for(Handle, ~"r1")),
            ok = wasm_snapshot_store:purge()
        end)
    end),
    ?assertEqual([], recording_image_store:calls(T)),
    Raised = [L || L <- Said, binary:match(L, ~"storage_down") =/= nomatch],
    ?assertEqual(4, length(Raised)).

%%% ----------------------------------------------------- the file's pieces ---
%%
%% `wasm_snapshot_file' gives another format its frame, one image's body and
%% the value encoding. Taking them apart must not move a byte of a core file.

%% The bytes of one small image, as `main' wrote them before the pieces were
%% exported. Under 4 KiB, so stored as it is: no zlib in it to differ between
%% platforms.
a_core_file_keeps_its_bytes(_Config) ->
    Handle = fixture(reactor),
    Init = init(Handle, #{}),
    {ok, Image} = wasm:snapshot(Init, #{version => ~"v1",
                                        compatibility_key => ~"k"}),
    {ok, Bin} = wasm:encode_snapshot(Image),
    ok = wasm:release(Image),
    ok = wasm:destroy(Init),
    ?assertEqual(340, byte_size(Bin)),
    ?assertEqual(<<"C025645336BC8FD11546AA43B6DDB25C"
                   "CE514A6EDDD14CD9B0FB787D0FBF0F02">>,
                 binary:encode_hex(crypto:hash(sha256, Bin))).

a_frame_reads_back_only_under_its_own_magic_and_abi(_Config) ->
    {ok, Lim} = wasm_snapshot_file:limits(),
    [begin
         Framed = wasm_snapshot_file:frame(~"WASMTST\0", 7, Body),
         ?assertEqual({ok, Body},
                      wasm_snapshot_file:unframe(Framed, ~"WASMTST\0", 7, Lim)),
         ?assertMatch({error, #{kind := snapshot_not_an_image}},
                      wasm_snapshot_file:unframe(Framed, ~"WASMIMG\0", 7, Lim)),
         ?assertMatch({error, #{kind := snapshot_abi_mismatch}},
                      wasm_snapshot_file:unframe(Framed, ~"WASMTST\0", 8, Lim))
     end || Body <- [~"small", binary:copy(~"compressed ", 1000)]].

a_part_body_reads_back_and_spends_the_budget(_Config) ->
    Handle = fixture(reactor),
    Init = init(Handle, #{}),
    {ok, Image} = wasm:snapshot(Init, #{version => ~"v1",
                                        compatibility_key => ~"k"}),
    Parts = wasm_snapshot:to_parts(Image),
    ok = wasm:release(Image),
    ok = wasm:destroy(Init),
    {ok, Lim} = wasm_snapshot_file:limits(),
    Body = wasm_snapshot_file:part_body(Parts),
    {ok, Read, #{nodes := Left}} =
        wasm_snapshot_file:decode_part(Body, Lim, existing),
    {ok, Whole} = wasm_snapshot_file:decode(wasm_snapshot_file:encode(Parts),
                                            Lim),
    ?assertEqual(Whole, Read),
    ?assert(Left < maps:get(nodes, Lim)).

%% `null' is in the table and reads back. `exit' exists on every node but is
%% not in it, and is refused; read as `existing' it is accepted. A name no node
%% has is refused either way and mints nothing.
a_table_of_names_refuses_every_name_it_does_not_list(_Config) ->
    Table = #{~"null" => null, ~"funcref" => funcref, ~"self" => self},
    Read = fun(V, Atoms) ->
                   wasm_snapshot_file:decode_value(
                     wasm_snapshot_file:encode_value(V), 8, 100, Atoms)
           end,
    ?assertMatch({ok, [null, {funcref, self, 3}], <<>>, _},
                 Read([null, {funcref, self, 3}], Table)),
    ?assertMatch({ok, exit, <<>>, _}, Read(exit, existing)),
    ?assertMatch({error, #{kind := snapshot_unknown_atom}}, Read(exit, Table)),
    Atoms = erlang:system_info(atom_count),
    Planted = <<4, 1:32, 3, 4:16, "qqqz">>,
    [?assertMatch({error, #{kind := snapshot_unknown_atom}},
                  wasm_snapshot_file:decode_value(Planted, 8, 100, A))
     || A <- [existing, Table]],
    ?assertEqual(Atoms, erlang:system_info(atom_count)).

%%% ------------------------------------------------- the default directory ---
%%
%% With nothing set, images are files in this user's cache. Each case runs in
%% an emulator of its own whose cache is under the case's directory, so that
%% the default is the one in force and nothing reaches a real cache.

%% `test/sys.config' turns storage off for every suite. Without it, any case
%% that starts a worker would file its image in the cache of whoever runs it.
the_suites_keep_nothing(_Config) ->
    ?assertEqual(none, wasm_snapshot_store:storage()).

%% Made where nobody else can read it, each file its owner's alone, and read
%% back by the next lookup.
the_default_directory_is_private(Config) ->
    Home = filename:join(?config(priv_dir, Config), "home-private"),
    {Dir, DirMode, FileModes, Found} =
        fresh_vm:call(Home, ?MODULE, file_by_default, [none]),
    ?assert(lists:prefix(Home, Dir)),
    ?assertEqual(8#700, DirMode),
    ?assertEqual([8#600], FileModes),
    ?assertEqual(found, Found).

%% A default directory that already exists and that others can read or write
%% is not used: nothing is written there and every lookup misses.
a_default_directory_others_can_read_is_refused(Config) ->
    [begin
         Home = filename:join(?config(priv_dir, Config),
                              "home-" ++ integer_to_list(Mode, 8)),
         {Dir, DirMode, FileModes, Found} =
             fresh_vm:call(Home, ?MODULE, file_by_default, [Mode]),
         ?assert(lists:prefix(Home, Dir)),
         ?assertEqual({Mode, [], miss}, {DirMode, FileModes, Found})
     end || Mode <- [8#755, 8#777]].

%% A directory you name may be readable by others, as the code cache's may,
%% but each image in it is still its owner's alone.
an_image_in_a_directory_you_name_is_private(Config) ->
    Dir = filename:join(?config(priv_dir, Config), "named"),
    ok = filelib:ensure_path(Dir),
    ok = file:change_mode(Dir, 8#755),
    with_store(Dir, 1 bsl 40, fun() -> file_one(fixture(reactor), ~"o") end),
    ?assertEqual([8#600], [mode(F) || F <- images(Dir)]).

%% In the emulator `fresh_vm' started: make the default directory first with
%% `Mode' unless it is `none', file one image with nothing set, and say where
%% it went, the modes of the directory and of each file in it, and whether a
%% lookup reads it back.
file_by_default(Mode) ->
    {ok, _} = application:ensure_all_started(wasm),
    Dir = wasm_snapshot_store:dir(),
    case Mode of
        none -> ok;
        _ -> ok = filelib:ensure_path(Dir), ok = file:change_mode(Dir, Mode)
    end,
    Handle = fixture(reactor),
    file_one(Handle, ~"default"),
    Found = case wasm_snapshot_store:lookup(key_for(Handle, ~"default"),
                                            Handle) of
                {ok, Image} -> ok = wasm:release(Image), found;
                miss -> miss
            end,
    {Dir, mode(Dir), [mode(F) || F <- images(Dir)], Found}.

mode(Path) ->
    {ok, #file_info{mode = M}} = file:read_file_info(Path),
    M band 8#777.

%% What `F' had logged, as lines, through a handler of this suite's.
listening(F) ->
    ok = logger:add_handler(?MODULE, ?MODULE, #{config => #{to => self()}}),
    try F() after logger:remove_handler(?MODULE) end,
    said([]).

said(Acc) ->
    receive {said, Line} -> said([Line | Acc])
    after 0 -> lists:reverse(Acc)
    end.

log(#{msg := {Format, Args}}, #{config := #{to := Pid}})
  when is_list(Format), is_list(Args) ->
    Pid ! {said, iolist_to_binary(io_lib:format(Format, Args))};
log(_Event, _Handler) ->
    ok.

%% An image is decoded with `binary_to_existing_atom/2`, which is right: a file
%% must not be able to mint an atom. But "existing" is a property of the
%% emulator at that instant, and Erlang loads modules lazily, so before
%% `wasm_snapshot_file:own_atoms/0' existed the answer depended on whether some
%% unrelated module carrying the same literal happened to have been loaded.
%%
%% It cost a hundred and four seconds a time: a CPython image holds `funcref',
%% a freshly started node did not have that atom, the image was refused,
%% `wasm_snapshot_store:lookup/2' turned the refusal into a miss as it must,
%% and the worker captured a snapshot it already had on disk.
%%
%% **This needs a node of its own.** In this one everything is loaded long
%% before the case runs, so the property is unfalsifiable here: the assertion
%% would pass whether or not the fix exists. A peer starts with nothing loaded,
%% which is the only place the question can be asked.
every_atom_an_image_holds_exists_once_the_decoder_is_loaded(_Config) ->
    %% `standard_io' rather than a named node: the suite runs as
    %% `nonode@nohost' and a named peer wants distribution started, which this
    %% case has no use for.
    {ok, Peer, _} =
        peer:start_link(#{connection => standard_io,
                          args => ["-pa" | code:get_path()]}),
    try
        %% Loading the decoder is the whole intervention. Nothing in that node
        %% has decoded, validated or instantiated anything.
        ?assertEqual({module, wasm_snapshot_file},
                     peer:call(Peer, code, ensure_loaded, [wasm_snapshot_file])),
        %% **Written out here, not read from `own_atoms/0`.** Taking the list
        %% from the module under test would make this vacuous: dropping a name
        %% from the list would drop it from the test in the same motion, and
        %% the case would go on passing. That is exactly what happened the
        %% first time this was falsified.
        Expected = [funcref, null, i31, nan, infinity, neg_infinity],
        ?assertEqual(lists:sort(Expected),
                     lists:sort(wasm_snapshot_file:own_atoms())),
        [?assertEqual(A, peer:call(Peer, erlang, binary_to_existing_atom,
                                   [atom_to_binary(A, utf8), utf8]))
         || A <- Expected]
    after
        peer:stop(Peer)
    end.

%%% ------------------------------------------------------ repeated restores ---
%%
%% One image restored over and over in one process, each instance written and
%% destroyed before the next. Each cycle below writes through every path a
%% guest or a host has -- a plain store, a wide store, fill, copy, init, an
%% atomic read-modify-write, a vector store, growth and a host write -- at
%% addresses spread over the whole memory, and the next restore must hand back
%% exactly the bytes of the first.

a_repeated_restore_is_the_image(_Config) ->
    restore_cycles(#{}, 30).

%% The same through generated code, whose stores are inlined rather than going
%% through `wasm_memory`. `store` compiles; the other writes are in a function
%% the generator refuses and stay interpreted.
a_repeated_restore_is_the_image_in_generated_code(_Config) ->
    ct:timetrap({minutes, 3}),
    Before = maps:get(entered, wasm_jit:counts()),
    restore_cycles(#{compile => true, compile_after => 1, compile_force => true},
                   60),
    ?assert(maps:get(entered, wasm_jit:counts()) > Before).

%% A destroyed instance leaves nothing behind for the next restore of its
%% image: no memory kept in this process, no reservation held for it, and not
%% one array shared with the instance that follows. `recycle' is passed to show
%% that asking for the old reuse no longer gets it.
a_destroyed_restore_leaves_nothing_for_the_next(_Config) ->
    {ok, H} = wasm:load(scribbler()),
    Run = #{fuel => infinity},
    {ok, I0} = wasm:instantiate(H, #{}, Run#{snapshotable => true}),
    {ok, Image} = wasm:snapshot(I0, #{version => ~"nothing kept"}),
    ok = wasm:destroy(I0),
    {ok, I1} = wasm:restore(Image, #{}, Run#{recycle => true}),
    First = chunks_of(I1),
    ok = wasm:destroy(I1),
    ?assertEqual([], [K || {{wasm_snapshot, recycle, _} = K, _} <- get()]),
    ?assertEqual([], [T || Row <- ets:tab2list(wasm_holders),
                           tuple_size(Row) >= 4, Hs <- [element(4, Row)],
                           is_map(Hs),
                           {recycle, _} = T <- maps:keys(Hs)]),
    {ok, I2} = wasm:restore(Image, #{}, Run#{recycle => true}),
    Second = chunks_of(I2),
    ?assertEqual([], [C || C <- Second, lists:member(C, First)]),
    ok = wasm:destroy(I2),
    ok = wasm:release(Image).

%% The arrays a memory is made of: its chunks, past any image placeholder,
%% and its page table.
chunks_of(I) ->
    #mut{mems = {Mem}} = wasm_instance:mut(I),
    [C || C <- [element(?MEM_IMG_BYTES + 2, Mem)
                | tuple_to_list(element(?MEM_CHUNKS, Mem))],
          not is_atom(C)].

restore_cycles(Tier, Cycles) ->
    rand:seed(exsss, {7, 11, 13}),
    {ok, H} = wasm:load(scribbler()),
    Run = Tier#{fuel => infinity},
    {ok, I0} = wasm:instantiate(H, #{}, Run#{snapshotable => true}),
    %% Something worth keeping in the image, in some chunks and not others.
    [ok = scribble(I0, Run) || _ <- lists:seq(1, 40)],
    {ok, Image} = wasm:snapshot(I0, #{version => ~"cycles"}),
    ok = wasm:destroy(I0),
    {ok, Ref} = wasm:restore(Image, #{}, Run),
    Pristine = memory_of(Ref),
    ok = wasm:destroy(Ref),
    lists:foreach(
      fun(N) ->
          {ok, I} = wasm:restore(Image, #{}, Run),
          ?assertEqual({cycle, N, true}, {cycle, N, memory_of(I) =:= Pristine}),
          [ok = scribble(I, Run) || _ <- lists:seq(1, 8)],
          ok = wasm:destroy(I)
      end, lists:seq(1, Cycles)),
    ok = wasm:release(Image).

%% Every write path, each at an address of its own: two writes landing in one
%% chunk would let one path's mark cover another's missing one.
scribble(I, Run) ->
    V = rand:uniform(16#7FFFFFFF),
    [{ok, []} = wasm:call(I, F, [addr(), V], Run)
     || F <- [~"store", ~"wide", ~"fill", ~"copy", ~"init", ~"atomic", ~"vec"]],
    {ok, [_]} = wasm:call(I, ~"grow", [], Run),
    ok = wasm:write_memory(I, addr(), <<V:32, V:32>>).

%% Aligned to 256 and short of the end by the widest write's reach.
addr() -> rand:uniform(64 * 65536 div 256 - 64) * 256.

memory_of(I) ->
    {ok, Pages} = wasm:memory_size(I),
    {ok, Bytes} = wasm:read_memory(I, 0, min(Pages, 64) * 65536),
    Bytes.

%% One function per write path, each `(a, v)': i32.store, i64.store,
%% memory.fill, memory.copy (from a far address to `a'), memory.init from a
%% passive segment, an atomic add, a v128 store; and `grow', a page.
scribbler() ->
    A = [16#20, 0], V = [16#20, 1], End = [16#0B],
    Bodies =
        [A ++ V ++ [16#36, 2, 0] ++ End,
         A ++ V ++ [16#AD, 16#37, 3, 0] ++ End,
         A ++ V ++ [16#41, 48, 16#FC, 11, 0] ++ End,
         A ++ [16#41, 0, 16#41, 16#C0, 0, 16#FC, 10, 0, 0] ++ End,
         A ++ [16#41, 0, 16#41, 8, 16#FC, 8, 0, 0] ++ End,
         A ++ V ++ [16#FE, 16#1E, 2, 0, 16#1A] ++ End,
         A ++ [16#FD, 16#0C] ++ lists:duplicate(16, 16#AB) ++ [16#FD, 16#0B, 4, 0]
             ++ End,
         [16#41, 1, 16#40, 0] ++ End],
    Names = [~"store", ~"wide", ~"fill", ~"copy", ~"init", ~"atomic", ~"vec",
             ~"grow"],
    wasm_asm:module([wasm_asm:type_section([{[16#7F, 16#7F], []}, {[], [16#7F]}]),
                     wasm_asm:func_section([0, 0, 0, 0, 0, 0, 0, 1]),
                     wasm_asm:memory_section(1, 64, 96),
                     wasm_asm:export_section(
                       [{N, 0, Ix} || {Ix, N} <- lists:enumerate(0, Names)]
                       ++ [{~"memory", 2, 0}]),
                     wasm_asm:data_count_section(1),
                     wasm_asm:code_section([list_to_binary(B) || B <- Bodies]),
                     wasm_asm:data_section([~"PASSIVE!"])]).
