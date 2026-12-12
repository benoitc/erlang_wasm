-module(wasm_native_runners_SUITE).
-moduledoc """
`execution => native` where a caller does not call `wasm:instantiate/3`
itself: the WASI 0.2 and 0.3 runners, a component's cores, and
`wasm_instance_worker`.

The `refused` group runs on every node: what is refused is refused before
anything is built, the same way whether the engine is here or not. The
`engine` group needs the engine and skips without it. The handlers the
runners serve are in `wasm_wasi2_serve_SUITE` and `wasm_wasi3_p3_SUITE`,
beside their fixtures.
""".

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

-export([all/0, groups/0, suite/0, init_per_suite/1, end_per_suite/1,
         init_per_group/2, end_per_group/2]).
-export([a_runner_refuses_an_execution_it_does_not_have/1,
         native_on_a_words64_memory_is_refused/1,
         without_the_engine_native_is_refused/1,
         a_worker_refuses_an_execution_it_does_not_have/1,
         a_p2_command_runs_natively/1,
         a_p3_command_runs_natively/1,
         compile_is_ignored_under_native/1,
         a_core_importing_its_memory_runs_natively/1,
         a_shared_memory_component_is_refused/1,
         a_worker_runs_natively/1,
         a_worker_takes_execution_from_its_limits/1,
         a_native_worker_is_killed_at_its_deadline/1,
         a_worker_refuses_an_uncached_module/1]).

-define(HOST, ~"local:coop/host").

suite() -> [{timetrap, {seconds, 120}}].

all() -> [{group, refused}, {group, engine}].

groups() ->
    [{refused, [],
      [a_runner_refuses_an_execution_it_does_not_have,
       native_on_a_words64_memory_is_refused,
       without_the_engine_native_is_refused,
       a_worker_refuses_an_execution_it_does_not_have]},
     {engine, [],
      [a_p2_command_runs_natively,
       a_p3_command_runs_natively,
       compile_is_ignored_under_native,
       a_core_importing_its_memory_runs_natively,
       a_shared_memory_component_is_refused,
       a_worker_runs_natively,
       a_worker_takes_execution_from_its_limits,
       a_native_worker_is_killed_at_its_deadline,
       a_worker_refuses_an_uncached_module]}].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(wasm),
    Config.

end_per_suite(_Config) ->
    ok.

init_per_group(engine, Config) ->
    case wasm_vm:available() of
        true -> Config;
        false -> {skip, "the native engine is not built on this node"}
    end;
init_per_group(_, Config) ->
    Config.

end_per_group(_, _Config) ->
    ok.

%%% ------------------------------------------------------------- refused ---

%% Fail-first: the runners passed `execution' to the import builder, which
%% ignored it, and the command ran in Erlang.
a_runner_refuses_an_execution_it_does_not_have(_Config) ->
    Cat = fixture("catcat"),
    ?assertMatch({error, #{class := invalid, kind := native_execution,
                           ctx := #{execution := jit}}},
                 wasi_preview2:run_command(Cat, <<>>, #{execution => jit})),
    ?assertMatch({error, #{kind := native_execution}},
                 wasi_preview3:run_command(Cat, <<>>,
                                           #{execution => "native"})),
    ?assertMatch({error, #{kind := native_execution}},
                 wasi_preview2:run_serve(Cat, #{}, #{execution => 7})),
    ?assertMatch({error, #{kind := native_execution}},
                 wasi_preview3:run_serve(Cat, #{}, #{execution => sideways})).

%% A native instance runs on a native memory 0: asking for another kind with
%% it is refused by name, before anything is built, wherever it is asked.
%% Fail-first: the instance's own option silently replaced the kind asked
%% for, and the runners did not read `execution' at all.
native_on_a_words64_memory_is_refused(_Config) ->
    Words64 = #{reason => memory_kind, memory => words64},
    ?assertMatch({error, #{kind := native_execution, ctx := Words64}},
                 wasi_preview2:run_command(fixture("catcat"), <<>>,
                                           #{execution => native,
                                             memory => words64})),
    {ok, M} = wasm:load({wat, ~"(module (memory 1) (func (export \"f\")))"}),
    ?assertMatch({error, #{kind := native_execution, ctx := Words64}},
                 wasm:instantiate(M, #{},
                                  #{execution => native,
                                    memory_opts => #{0 => #{kind => words64}}})),
    ?assertMatch({error, #{kind := native_execution, ctx := Words64}},
                 start_worker(M, #{execution => native,
                                   limits => #{memory_opts =>
                                                   #{0 => #{kind => words64}}}})).

%% Without the engine, every way in answers `native_unavailable', before
%% anything is built. Faked on a node that has it; real under WASM_NIF=off.
without_the_engine_native_is_refused(_Config) ->
    Had = persistent_term:get({wasm_mem_nif, vm}, false),
    {ok, M} = wasm:load({wat, ~"(module (func (export \"f\")))"}),
    try
        persistent_term:put({wasm_mem_nif, vm}, false),
        Cat = fixture("catcat"),
        _ = [?assertMatch({error, #{class := invalid,
                                    kind := native_unavailable}}, R)
             || R <- [wasi_preview2:run_command(Cat, <<>>,
                                                #{execution => native}),
                      wasi_preview3:run_command(Cat, <<>>,
                                                #{execution => native}),
                      wasi_preview2:run_serve(Cat, #{},
                                              #{execution => native}),
                      start_worker(M, #{execution => native}),
                      start_worker(M, #{limits => #{execution => native}})]],
        %% And `erlang' still runs.
        ?assertMatch({ok, #{stdout := <<"hi">>}},
                     wasi_preview2:run_command(Cat, <<"hi">>,
                                               #{execution => erlang}))
    after
        persistent_term:put({wasm_mem_nif, vm}, Had)
    end.

%% Fail-first: the worker ignored a top-level `execution', and a bad one in
%% its limits stopped it only after `start_link/2' had answered `{ok, Pid}'.
a_worker_refuses_an_execution_it_does_not_have(_Config) ->
    {ok, M} = wasm:load({wat, ~"(module (func (export \"f\")))"}),
    ?assertMatch({error, #{class := invalid, kind := native_execution,
                           ctx := #{execution := jit}}},
                 start_worker(M, #{execution => jit})),
    ?assertMatch({error, #{kind := native_execution,
                           ctx := #{execution := jit}}},
                 start_worker(M, #{limits => #{execution => jit}})).

%%% -------------------------------------------------------------- engine ---

%% Fail-first: `execution' did not reach the cores, and nothing entered the
%% engine.
a_p2_command_runs_natively(_Config) ->
    Cat = fixture("catcat"),
    Want = wasi_preview2:run_command(Cat, <<"hi there">>, #{}),
    {Got, Runs} = engine_runs(fun() ->
                                      wasi_preview2:run_command(
                                        Cat, <<"hi there">>,
                                        #{execution => native})
                              end),
    ?assertMatch({ok, #{stdout := <<"hi there">>, exit_code := 0}}, Want),
    ?assertEqual(Want, Got),
    ?assert(Runs >= 1, no_engine_entry),
    %% A native memory asked for as well is what it gets anyway.
    ?assertEqual(Want, wasi_preview2:run_command(Cat, <<"hi there">>,
                                                 #{execution => native,
                                                   memory => native})).

a_p3_command_runs_natively(_Config) ->
    Run = fixture("syncrun"),
    Want = wasi_preview3:run_command(Run, <<>>, #{}),
    {Got, Runs} = engine_runs(fun() ->
                                      wasi_preview3:run_command(
                                        Run, <<>>, #{execution => native})
                              end),
    ?assertMatch({ok, #{exit_code := 0}}, Want),
    ?assertEqual(Want, Got),
    ?assert(Runs >= 1, no_engine_entry).

%% `compile => true' asks for the compiled tier, which the engine replaces:
%% the cores are still loaded through the cache, which a native instance
%% needs, and the command runs in the engine. Fail-first: `compile' chose
%% the inline loader, and the cores were refused as uncached.
compile_is_ignored_under_native(_Config) ->
    {Got, Runs} = engine_runs(fun() ->
                                      wasi_preview2:run_command(
                                        fixture("catcat"), <<"hi">>,
                                        #{execution => native,
                                          compile => true})
                              end),
    ?assertMatch({ok, #{stdout := <<"hi">>, exit_code := 0}}, Got),
    ?assert(Runs >= 1, no_engine_entry).

%% A component whose memory is defined by one core and imported by another,
%% with a core that has none: each is built natively, the importing one on
%% the memory the first made native.
a_core_importing_its_memory_runs_natively(_Config) ->
    Coop = fixture("coopthreads"),
    Calls = [{~"len-hello", []}, {~"realloc-slots", []},
             {~"double", [21]}, {~"thread-slots", []}],
    Want = coop_calls(Coop, #{loader => load}, Calls),
    {Got, Runs} = engine_runs(fun() ->
                                      coop_calls(Coop,
                                                 #{loader => load,
                                                   execution => native},
                                                 Calls)
                              end),
    ?assertEqual(Want, Got),
    ?assert(Runs >= 1, no_engine_entry).

coop_calls(Coop, Opts, Calls) ->
    {ok, I} = wasm_component:instantiate(Coop, coop_imports(self()), Opts),
    try
        [wasm_component:call(I, E, {[u32 || _ <- A], u32}, A)
         || {E, A} <- Calls]
    after
        ok = wasm_component:destroy(I)
    end.

coop_imports(Test) ->
    Later = fun(#{owner := Owner, task_ref := Ref, handle := H}) ->
                    Owner ! {async_ready, Ref, H, subtask_complete}
            end,
    #{{?HOST, ~"double"} => {async_import, {[u32], u32},
                             fun([X]) -> X * 2 end},
      {?HOST, ~"later"} => {async_import, {[u32], u32}, fun([X]) -> X * 2 end,
                            {producer, Later}},
      {?HOST, ~"len"} => {async_import, {[string], u32},
                          fun([S]) -> byte_size(S) end},
      {?HOST, ~"name"} => wasm_component:import_fun({[], string},
                                                    fun([]) -> ~"guest" end),
      {?HOST, ~"note"} => wasm_component:import_fun(
                            {[u32], none}, fun([X]) -> Test ! {note, X}, ok end)}.

%% A component whose core has a thread-shared memory: refused by name, as
%% the core would be on its own.
a_shared_memory_component_is_refused(_Config) ->
    {ok, Core} = wasm:compile({wat, ~"(module (memory 1 1 shared))"}),
    {ok, CoreBin} = wasm:encode(Core),
    Comp = component([{1, CoreBin}, {2, <<1, 0, 0, 0>>}]),
    ?assertMatch({error, #{class := invalid, kind := native_execution,
                           ctx := #{reason := shared_memory}}},
                 wasi_preview2:run_command(Comp, <<>>,
                                           #{execution => native})).

%% Fail-first: a top-level `execution' was ignored, so the calls ran in
%% Erlang.
a_worker_runs_natively(_Config) ->
    {ok, M} = wasm:load({wat, counter_wat()}),
    _ = [begin
             {ok, W} = start_worker(M, #{execution => native,
                                         isolation => Isolation}),
             {Got, Runs} = engine_runs(fun() ->
                                               [wasm_instance_worker:call(
                                                  W, ~"next", [])
                                                || _ <- lists:seq(1, 3)]
                                       end),
             ok = wasm_instance_worker:stop(W),
             ?assertEqual(Want, Got, Isolation),
             ?assert(Runs >= 3, {no_engine_entry, Isolation})
         end || {Isolation, Want} <- [{fresh, [{ok, [1]}, {ok, [1]}, {ok, [1]}]},
                                      {reuse, [{ok, [1]}, {ok, [2]}, {ok, [3]}]}]],
    ok.

%% What already worked stays working: `execution' inside `limits' reaches
%% instantiation too, and a top-level one wins over it.
a_worker_takes_execution_from_its_limits(_Config) ->
    {ok, M} = wasm:load({wat, counter_wat()}),
    {ok, W} = start_worker(M, #{limits => #{execution => native}}),
    {_, Runs} = engine_runs(fun() -> wasm_instance_worker:call(W, ~"next", [])
                            end),
    ok = wasm_instance_worker:stop(W),
    ?assert(Runs >= 1, no_engine_entry),
    {ok, W2} = start_worker(M, #{execution => erlang,
                                 limits => #{execution => native}}),
    {_, Runs2} = engine_runs(fun() -> wasm_instance_worker:call(W2, ~"next", [])
                             end),
    ok = wasm_instance_worker:stop(W2),
    ?assertEqual(0, Runs2).

%% A runaway in the engine is killed at the call's deadline, as it is in
%% Erlang, and the next worker runs.
a_native_worker_is_killed_at_its_deadline(_Config) ->
    {ok, M} = wasm:load({wat, ~"(module (func (export \"spin\")
                                   (loop $l (br $l))))"}),
    {ok, W} = start_worker(M, #{execution => native}),
    Ref = monitor(process, W),
    T0 = erlang:monotonic_time(millisecond),
    {Answer, Runs} = engine_runs(fun() ->
                                         wasm_instance_worker:call(
                                           W, ~"spin", [], 100)
                                 end),
    ?assertMatch({error, #{kind := timeout}}, Answer),
    ?assert(Runs >= 1, no_engine_entry),
    receive {'DOWN', Ref, process, W, _} -> ok after 2000 -> ct:fail(alive)
    end,
    ?assert(erlang:monotonic_time(millisecond) - T0 < 1000).

%% A module from `wasm:compile/1' has no cache entry for the engine's code to
%% live with: refused from `start_link/2', not after it.
a_worker_refuses_an_uncached_module(_Config) ->
    {ok, Inline} = wasm:compile({wat, ~"(module (func (export \"f\")))"}),
    ?assertMatch({error, #{kind := native_execution,
                           ctx := #{reason := uncached_module}}},
                 start_worker(Inline, #{execution => native})).

%%% ------------------------------------------------------------- helpers ---

%% A worker started linked, as a supervisor would, with exits trapped so a
%% refusal is a value here and the test can read it. One that started is
%% unlinked, so a kill at its deadline does not reach the test.
start_worker(Module, Opts) ->
    Old = process_flag(trap_exit, true),
    try wasm_instance_worker:start_link(Module, Opts) of
        {ok, Pid} = Ok ->
            %% One that stops while it instantiates answers here as it would
            %% to a linked caller.
            receive
                {'EXIT', Pid, Why} -> {error, Why}
            after 200 -> true = unlink(Pid), Ok
            end;
        Other ->
            receive {'EXIT', _, _} -> ok after 0 -> ok end,
            Other
    after
        process_flag(trap_exit, Old)
    end.

counter_wat() ->
    ~"(module (global $n (mut i32) (i32.const 0))
        (func (export \"next\") (result i32)
          (global.set $n (i32.add (global.get $n) (i32.const 1)))
          (global.get $n)))".

%% How many runs the engine started while `Fun' ran.
engine_runs(Fun) ->
    {module, _} = code:ensure_loaded(wasm_mem_nif),
    MFA = {wasm_mem_nif, vm_start, 8},
    1 = erlang:trace_pattern(MFA, true, [call_count]),
    _ = erlang:trace_pattern(MFA, restart, [call_count]),
    R = Fun(),
    {call_count, N} = erlang:trace_info(MFA, call_count),
    _ = erlang:trace_pattern(MFA, false, [call_count]),
    {R, N}.

%% A component of the given sections, each `{Id, Content}'.
component(Sections) ->
    iolist_to_binary([<<0, "asm", 16#0d, 0, 1, 0>>
                      | [[Id, leb(byte_size(C)), C] || {Id, C} <- Sections]]).

leb(N) when N < 128 -> <<N>>;
leb(N) -> <<1:1, (N band 127):7, (leb(N bsr 7))/binary>>.

fixture(Name) ->
    Path = filename:join([code:lib_dir(wasm), "..", "..", "..", "..", "test",
                          "fixtures", "component", Name ++ ".component.wasm"]),
    {ok, Bin} = file:read_file(Path),
    Bin.
