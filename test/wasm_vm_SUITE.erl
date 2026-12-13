-module(wasm_vm_SUITE).
%% The optional native engine, `execution => native', against the interpreter.
%%
%% Every differential case runs the same module twice, on an instance made the
%% default way and on one made with `execution => native', compares what each
%% answers term for term (an error's class, kind and context included), and
%% checks that the native one really entered the engine: a case that passed
%% because both ran in the interpreter would test nothing.
%%
%% Gates of Checkpoint 1 of the engine's RFC, case by case:
%%   C1-T  traps_match_the_interpreter, arithmetic_matches_the_interpreter
%%   C1-F  fuel_runs_out_where_the_interpreter_runs_out
%%   C1-D  depth_runs_out_where_the_interpreter_runs_out,
%%         depth_through_a_host_runs_out_where_the_interpreter_runs_out
%%   C1-R  a_host_calling_back_in_nests_engines
%%   C1-M  a_memory_retired_during_a_call_traps
%%   C1-P  a_runaway_loop_yields_and_dies_promptly
%%   C1-V  malformed_bytecode_is_refused, mutated_bytecode_never_crashes
%%
%% And of Checkpoint 2, the whole of WebAssembly 2.0's numeric and control
%% instructions:
%%   floats_match_the_interpreter, conversions_match_the_interpreter (every
%%   NaN rule, bit for bit), tables_and_tail_calls_match_the_interpreter,
%%   blocks_carry_many_values, memory_operations_match_the_interpreter,
%%   fuel_across_yields_matches_the_interpreter, and
%%   refused_without_the_engine, the one case of a node built without it.
%%   C2-Z is mutated_bytecode_never_crashes at WASM_VM_MUTANTS=100000.
-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").
-include_lib("wasm/include/wasm_memory.hrl").
-include_lib("wasm/include/wasm_exec.hrl").

-define(PAGE, 65536).

-export([all/0, groups/0, init_per_suite/1, end_per_suite/1,
         init_per_group/2, end_per_group/2]).
-export([ops_table_is_the_engines/1,
         the_default_never_enters_the_engine/1,
         execution_is_refused_where_it_cannot_run/1,
         the_engine_replaces_the_compiled_tier/1,
         an_image_restores_into_a_native_instance/1,
         a_native_capture_restores_into_either_execution/1,
         a_native_restore_refuses_what_it_cannot_have/1,
         arithmetic_matches_the_interpreter/1,
         traps_match_the_interpreter/1,
         globals_match_the_interpreter/1,
         many_globals_match_the_interpreter/1,
         fuel_runs_out_where_the_interpreter_runs_out/1,
         depth_runs_out_where_the_interpreter_runs_out/1,
         depth_through_a_host_runs_out_where_the_interpreter_runs_out/1,
         a_host_calling_back_in_nests_engines/1,
         a_memory_retired_during_a_call_traps/1,
         a_runaway_loop_yields_and_dies_promptly/1,
         straight_line_code_yields_and_dies_promptly/1,
         malformed_bytecode_is_refused/1,
         mutated_bytecode_never_crashes/1,
         floats_match_the_interpreter/1,
         conversions_match_the_interpreter/1,
         tables_and_tail_calls_match_the_interpreter/1,
         blocks_carry_many_values/1,
         memory_operations_match_the_interpreter/1,
         fuel_across_yields_matches_the_interpreter/1,
         fused_branches_match_the_interpreter/1,
         immediates_match_the_interpreter/1,
         locals_are_read_before_they_change/1,
         simd_matches_the_interpreter/1,
         other_memories_are_left_to_erlang/1,
         release_and_resume_race/1,
         an_unaligned_binary_loads/1,
         large_budgets_are_clamped/1,
         empty_bulk_operations_on_an_empty_memory/1,
         an_evicted_module_keeps_no_code_object/1,
         code_objects_stay_inside_the_cache_budget/1,
         tail_calls_change_arity/1,
         refused_without_the_engine/1,
         a_call_passing_nothing_at_the_top_of_the_stack/1,
         real_guests_load_into_the_engine/1,
         code_objects_count_in_the_cache_budget/1,
         unclocked_work_yields_promptly/1]).
-export([preempt/0, preempt_straight/1, preempt_unclocked/1]).

all() ->
    [refused_without_the_engine, {group, engine}].

groups() ->
    [{engine, [],
      [ops_table_is_the_engines,
       the_default_never_enters_the_engine,
       execution_is_refused_where_it_cannot_run,
       the_engine_replaces_the_compiled_tier,
       an_image_restores_into_a_native_instance,
       a_native_capture_restores_into_either_execution,
       a_native_restore_refuses_what_it_cannot_have,
       arithmetic_matches_the_interpreter,
       traps_match_the_interpreter,
       globals_match_the_interpreter,
       many_globals_match_the_interpreter,
       fuel_runs_out_where_the_interpreter_runs_out,
       depth_runs_out_where_the_interpreter_runs_out,
       depth_through_a_host_runs_out_where_the_interpreter_runs_out,
       a_host_calling_back_in_nests_engines,
       a_memory_retired_during_a_call_traps,
       code_objects_count_in_the_cache_budget,
       floats_match_the_interpreter,
       conversions_match_the_interpreter,
       tables_and_tail_calls_match_the_interpreter,
       blocks_carry_many_values,
       a_call_passing_nothing_at_the_top_of_the_stack,
       real_guests_load_into_the_engine,
       memory_operations_match_the_interpreter,
       fuel_across_yields_matches_the_interpreter,
       fused_branches_match_the_interpreter,
       immediates_match_the_interpreter,
       locals_are_read_before_they_change,
       simd_matches_the_interpreter,
       other_memories_are_left_to_erlang,
       release_and_resume_race,
       an_unaligned_binary_loads,
       large_budgets_are_clamped,
       empty_bulk_operations_on_an_empty_memory,
       an_evicted_module_keeps_no_code_object,
       code_objects_stay_inside_the_cache_budget,
       tail_calls_change_arity,
       a_runaway_loop_yields_and_dies_promptly,
       straight_line_code_yields_and_dies_promptly,
       unclocked_work_yields_promptly,
       malformed_bytecode_is_refused,
       mutated_bytecode_never_crashes]}].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(wasm),
    Config.

end_per_suite(_Config) ->
    ok.

init_per_group(engine, Config) ->
    case wasm_vm:available() of
        true -> Config;
        false -> {skip, "the native engine is not built on this node"}
    end.

end_per_group(_, _Config) ->
    ok.

%%% --------------------------------------------------------------- helpers ---

load(Wat) ->
    {ok, M} = wasm:load({wat, Wat}),
    M.

%% How many runs the engine started while `Fun' ran, by call count on the
%% library's entry: 1 from `trace_pattern/3' means it matched.
engine_runs(Fun) ->
    {module, _} = code:ensure_loaded(wasm_mem_nif),
    1 = erlang:trace_pattern({wasm_mem_nif, vm_start, 8}, true, [call_count]),
    _ = erlang:trace_pattern({wasm_mem_nif, vm_start, 8}, restart,
                             [call_count]),
    R = Fun(),
    {call_count, N} = erlang:trace_info({wasm_mem_nif, vm_start, 8},
                                        call_count),
    _ = erlang:trace_pattern({wasm_mem_nif, vm_start, 8}, false,
                             [call_count]),
    {R, N}.

%% How many times the engine was resumed after an exit while `Fun' ran.
resumes(Fun) ->
    MFA = {wasm_mem_nif, vm_resume, 4},
    1 = erlang:trace_pattern(MFA, true, [call_count]),
    _ = erlang:trace_pattern(MFA, restart, [call_count]),
    R = Fun(),
    {call_count, N} = erlang:trace_info(MFA, call_count),
    _ = erlang:trace_pattern(MFA, false, [call_count]),
    {R, N}.

%% The same calls on a default instance and a native one, answers compared.
%% A default instance on a native memory, so both read the same kind of
%% memory and only the execution differs.
differ(Wat, Imports, Calls) ->
    differ(Wat, Imports, Calls, []).

%% `External' names the reasons a function may be left to Erlang; any other
%% fails the case, so a case cannot pass because what it means to test was
%% quietly interpreted.
differ(Wat, Imports, Calls, External) ->
    M = load(Wat),
    {ok, D} = wasm:instantiate(M, Imports(),
                               #{memory_opts => #{0 => #{kind => native}}}),
    {ok, N} = wasm:instantiate(M, Imports(), #{execution => native}),
    {ok, _, #{reasons := Why}} = wasm_vm_lower:lower(N),
    ?assertEqual([], maps:keys(Why) -- External, {left_to_erlang, Why}),
    _ = [begin
             put(inst, D),
             Want = wasm:call(D, F, Args, Opts),
             put(inst, N),
             {Got, Runs} = engine_runs(fun() ->
                                               wasm:call(N, F, Args, Opts)
                                       end),
             ?assertEqual(comparable(Want), comparable(Got), {F, Args, Opts}),
             ?assert(Runs >= 1, {not_in_engine, F, Args})
         end || {F, Args, Opts} <- sample(Calls)],
    ok = wasm:destroy(D),
    ok = wasm:destroy(N).

%% Under ThreadSanitizer, one call in ten. It looks for races, which these
%% calls one after another cannot have, and it runs every call several
%% times slower; both instances still get the same calls in the same order,
%% so the comparison holds. Every other build makes every call.
sample(Calls) ->
    case os:getenv("WASM_NIF_SANITIZE") of
        "thread" -> [C || {I, C} <- lists:enumerate(0, Calls), I rem 10 =:= 0];
        _ -> Calls
    end.

no_imports() -> #{}.

%% An error as both sides must agree on it: everything but the Erlang
%% stacktrace of a host function that raised, which names the frames of
%% whichever tier called it.
comparable({error, E}) -> {error, strip(E)};
comparable(R) -> R.

strip(#{} = M) ->
    maps:map(fun(_, V) -> strip(V) end, maps:remove(stacktrace, M));
strip(V) -> V.

%%% ----------------------------------------------------------------- cases ---

%% The lowering writes opcodes by its own table; the engine's is the one in
%% `c_src/wasm_vm.h'. Equal, name and operand kinds, or nothing lines up.
ops_table_is_the_engines(_Config) ->
    C = [{string:lowercase(Name), Kinds}
         || {_, Name, Kinds} <- wasm_mem_nif:vm_ops()],
    E = [{atom_to_list(Name), Kinds} || {Name, Kinds} <- wasm_vm_lower:ops()],
    ?assertEqual(C, E).

the_default_never_enters_the_engine(_Config) ->
    {ok, I} = wasm:instantiate(load(arith_wat()), #{}, #{}),
    {_, Runs} = engine_runs(fun() -> wasm:call(I, ~"add", [1, 2]) end),
    ?assertEqual(0, Runs),
    ok = wasm:destroy(I).

execution_is_refused_where_it_cannot_run(_Config) ->
    M = load(~"(module (memory 1) (func (export \"f\")))"),
    ?assertMatch({error, #{class := invalid, kind := native_execution,
                           ctx := #{execution := sideways}}},
                 wasm:instantiate(M, #{}, #{execution => sideways})),
    Shared = load(~"(module (memory 1 1 shared) (func (export \"f\")))"),
    ?assertMatch({error, #{class := invalid, kind := native_execution,
                           ctx := #{reason := shared_memory}}},
                 wasm:instantiate(Shared, #{}, #{execution => native})),
    M64 = load(~"(module (memory i64 1) (func (export \"f\")))"),
    ?assertMatch({error, #{class := invalid, kind := native_execution,
                           ctx := #{reason := memory64}}},
                 wasm:instantiate(M64, #{}, #{execution => native})),
    Imp = load(~"(module (import \"env\" \"m\" (memory 1))
                   (func (export \"f\")))"),
    {ok, Mem} = wasm_memory:new(1, 2, #{}),
    ?assertMatch({error, #{class := invalid, kind := native_execution,
                           ctx := #{reason := imported_memory}}},
                 wasm:instantiate(Imp, #{{~"env", ~"m"} => Mem},
                                  #{execution => native})),
    %% A module the cache does not name: its code would have nothing to
    %% live as long as.
    {ok, Inline} = wasm:compile({wat, ~"(module (func (export \"f\")))"}),
    ?assertMatch({error, #{class := invalid, kind := native_execution,
                           ctx := #{reason := uncached_module}}},
                 wasm:instantiate(Inline, #{}, #{execution => native})),
    %% A node without the engine refuses by name, and never ignores it.
    Key = {wasm_mem_nif, vm},
    persistent_term:put(Key, false),
    try
        ?assertMatch({error, #{class := invalid, kind := native_unavailable}},
                     wasm:instantiate(M, #{}, #{execution => native}))
    after
        persistent_term:put(Key, true)
    end.

%% `compile => true' beside it changes nothing: no compile is asked for.
the_engine_replaces_the_compiled_tier(_Config) ->
    {ok, I} = wasm:instantiate(load(arith_wat()), #{},
                               #{execution => native, compile => true,
                                 compile_after => 1, compile_sync => true}),
    Before = maps:get(compiled, wasm_jit:counts()),
    {_, Runs} = engine_runs(fun() ->
                                    [wasm:call(I, ~"add", [K, 1])
                                     || K <- lists:seq(1, 5)]
                            end),
    ?assertEqual(5, Runs),
    ?assertEqual(Before, maps:get(compiled, wasm_jit:counts())),
    ok = wasm:destroy(I).

%% An image captured by the interpreter restores into an instance the engine
%% runs, on a native memory holding the image's bytes: the engine answers what
%% the interpreter answers from the same image, and growth after the restore
%% works. Fail-first: a native restore was refused by name.
an_image_restores_into_a_native_instance(_Config) ->
    M = load(state_wat()),
    {ok, Init} = wasm:instantiate(M, #{}, #{snapshotable => true}),
    {ok, []} = wasm:call(Init, ~"init", []),
    {ok, Image} = wasm:snapshot(Init),
    ok = wasm:destroy(Init),
    {ok, E} = wasm:restore(Image, #{}, #{}),
    {Native, Runs} = engine_runs(
                       fun() ->
                               {ok, N} = wasm:restore(Image, #{},
                                                      #{execution => native}),
                               {N, [wasm:call(N, ~"bump", []),
                                    wasm:call(N, ~"bump", [])]}
                       end),
    {N, Answers} = Native,
    ?assert(Runs >= 2, no_engine_entry),
    ?assertEqual([wasm:call(E, ~"bump", []), wasm:call(E, ~"bump", [])],
                 Answers),
    ?assertEqual([{ok, [1042]}, {ok, [1043]}], Answers),
    ?assertEqual(native, wasm_memory:kind(mem(N))),
    ?assert(wasm:read_memory(E, 0, 2 * ?PAGE)
            =:= wasm:read_memory(N, 0, 2 * ?PAGE)),
    ?assertEqual({ok, [2]}, wasm:call(N, ~"grow", [1])),
    ?assertEqual({ok, [3]}, wasm:call(N, ~"size", [])),
    ?assertEqual({ok, [0]}, wasm:call(N, ~"ld", [3 * ?PAGE - 4])),
    ok = wasm:destroy(N),
    ok = wasm:destroy(E),
    ok = wasm:release(Image).

%% An instance the engine runs is captured as any other, and its image
%% restores into either execution with the same answers.
a_native_capture_restores_into_either_execution(_Config) ->
    M = load(state_wat()),
    {ok, Init} = wasm:instantiate(M, #{}, #{snapshotable => true,
                                            execution => native}),
    {ok, []} = wasm:call(Init, ~"init", []),
    {ok, [1042]} = wasm:call(Init, ~"bump", []),
    ?assertEqual(native, wasm_memory:kind(mem(Init))),
    {ok, Image} = wasm:snapshot(Init),
    ok = wasm:destroy(Init),
    [begin
         {ok, R} = wasm:restore(Image, #{}, Opts),
         ?assertEqual({Opts, {ok, [1043]}}, {Opts, wasm:call(R, ~"bump", [])}),
         ?assertEqual({Opts, Kind}, {Opts, wasm_memory:kind(mem(R))}),
         ok = wasm:destroy(R)
     end || {Opts, Kind} <- [{#{}, words64},
                             {#{execution => native}, native}]],
    ok = wasm:release(Image).

%% What a native restore cannot have is refused by name before anything is
%% built: a memory 0 of another kind, and the engine on a node without it.
a_native_restore_refuses_what_it_cannot_have(_Config) ->
    M = load(state_wat()),
    {ok, Init} = wasm:instantiate(M, #{}, #{snapshotable => true}),
    {ok, []} = wasm:call(Init, ~"init", []),
    {ok, Image} = wasm:snapshot(Init),
    ok = wasm:destroy(Init),
    Pages = wasm_engine:pages_in_use(),
    ?assertMatch({error, #{class := invalid, kind := native_execution,
                           ctx := #{reason := memory_kind,
                                    memory := words64}}},
                 wasm:restore(Image, #{},
                              #{execution => native,
                                memory_opts => #{0 => #{kind => words64}}})),
    Key = {wasm_mem_nif, vm},
    persistent_term:put(Key, false),
    try
        ?assertMatch({error, #{class := invalid,
                               kind := native_unavailable}},
                     wasm:restore(Image, #{}, #{execution => native}))
    after
        persistent_term:put(Key, true)
    end,
    ?assertEqual(Pages, wasm_engine:pages_in_use()),
    ok = wasm:release(Image).

%% `init' grows the memory to two pages and leaves a counter in the first and
%% a constant in the second; `bump' adds one to the counter and answers the
%% sum, so a restore that lost either page answers something else.
state_wat() ->
    ~"(module (memory (export \"memory\") 1 4)
      (func (export \"init\")
        (drop (memory.grow (i32.const 1)))
        (i32.store (i32.const 100) (i32.const 41))
        (i32.store (i32.const 70000) (i32.const 1000)))
      (func (export \"bump\") (result i32)
        (i32.store (i32.const 100)
                   (i32.add (i32.load (i32.const 100)) (i32.const 1)))
        (i32.add (i32.load (i32.const 100)) (i32.load (i32.const 70000))))
      (func (export \"grow\") (param i32) (result i32)
        (memory.grow (local.get 0)))
      (func (export \"size\") (result i32) (memory.size))
      (func (export \"ld\") (param i32) (result i32)
        (i32.load (local.get 0))))".

mem(I) ->
    #mut{mems = {Mem}} = wasm_instance:mut(I),
    Mem.

arith_wat() ->
    ~"(module (memory 1)
      (func (export \"add\") (param i32 i32) (result i32) (i32.add (local.get
        0) (local.get 1)))
      (func (export \"i32\") (param i32 i32) (result i32 i32 i32 i32 i32 i32
        i32 i32 i32 i32)
        (i32.shl (local.get 0) (local.get 1)) (i32.shr_s (local.get 0)
          (local.get 1))
        (i32.shr_u (local.get 0) (local.get 1)) (i32.rotl (local.get 0)
          (local.get 1))
        (i32.rotr (local.get 0) (local.get 1)) (i32.clz (local.get 0))
        (i32.ctz (local.get 0)) (i32.popcnt (local.get 0))
        (i32.lt_s (local.get 0) (local.get 1)) (i32.lt_u (local.get 0)
          (local.get 1)))
      (func (export \"i64\") (param i64 i64) (result i64 i64 i64 i64 i64 i64
        i32 i32 i64 i64)
        (i64.mul (local.get 0) (local.get 1)) (i64.shr_s (local.get 0)
          (local.get 1))
        (i64.rotl (local.get 0) (local.get 1)) (i64.clz (local.get 0))
        (i64.ctz (local.get 0)) (i64.popcnt (local.get 0))
        (i64.ge_s (local.get 0) (local.get 1)) (i64.ge_u (local.get 0)
          (local.get 1))
        (i64.div_u (local.get 0) (i64.const 7)) (i64.rem_s (local.get 0)
          (i64.const -7)))
      (func (export \"ext\") (param i64) (result i32 i64 i64 i32 i32 i64 i64
        i64)
        (i32.wrap_i64 (local.get 0)) (i64.extend_i32_s (i32.wrap_i64 (local.get
          0)))
        (i64.extend_i32_u (i32.wrap_i64 (local.get 0)))
        (i32.extend8_s (i32.wrap_i64 (local.get 0))) (i32.extend16_s
          (i32.wrap_i64 (local.get 0)))
        (i64.extend8_s (local.get 0)) (i64.extend16_s (local.get 0))
          (i64.extend32_s (local.get 0)))
      (func (export \"mem\") (param i32 i64) (result i64 i32 i32 i64 i64 i32)
        (i64.store (local.get 0) (local.get 1))
        (i64.load (local.get 0)) (i32.load8_s (local.get 0)) (i32.load16_u
          offset=1 (local.get 0))
        (i64.load32_s (local.get 0)) (i64.load8_u offset=7 (local.get 0))
          (memory.size))
      (func (export \"ctl\") (param i32) (result i32)
        (block $b (result i32)
          (if (result i32) (local.get 0)
            (then (drop (br_if $b (i32.const 10) (i32.eq (local.get 0)
              (i32.const 3))))
                  (i32.const 20))
            (else (i32.const 30))))
        (select (i32.const 1) (i32.const 2) (local.get 0)) i32.add))".

arithmetic_matches_the_interpreter(_Config) ->
    I32s = [0, 1, -1, 7, 31, 32, 33, -2147483648, 2147483647, 123456789],
    I64s = [0, 1, -1, 63, 64, -9223372036854775808, 9223372036854775807,
            16#123456789ABCDEF0, -16#123456789ABCDEF0],
    differ(arith_wat(), fun no_imports/0,
           [{~"i32", [A, B], #{}} || A <- I32s, B <- I32s]
           ++ [{~"i64", [A, B], #{}} || A <- I64s, B <- I64s]
           ++ [{~"ext", [A], #{}} || A <- I64s]
           ++ [{~"mem", [A, B], #{}} || A <- [0, 3, 100, 65528], B <- I64s]
           ++ [{~"ctl", [A], #{}} || A <- [0, 1, 3, 4]]).

traps_match_the_interpreter(_Config) ->
    Wat = ~"(module (memory 1)
      (func (export \"div_s\") (param i32 i32) (result i32) (i32.div_s
        (local.get 0) (local.get 1)))
      (func (export \"div_u\") (param i32 i32) (result i32) (i32.div_u
        (local.get 0) (local.get 1)))
      (func (export \"rem_s\") (param i32 i32) (result i32) (i32.rem_s
        (local.get 0) (local.get 1)))
      (func (export \"div_s64\") (param i64 i64) (result i64) (i64.div_s
        (local.get 0) (local.get 1)))
      (func (export \"rem_s64\") (param i64 i64) (result i64) (i64.rem_s
        (local.get 0) (local.get 1)))
      (func (export \"rem_u64\") (param i64 i64) (result i64) (i64.rem_u
        (local.get 0) (local.get 1)))
      (func (export \"ld\") (param i32) (result i32) (i32.load (local.get 0)))
      (func (export \"ld_far\") (param i32) (result i64) (i64.load
        offset=4294967295 (local.get 0)))
      (func (export \"st8\") (param i32) (i32.store8 (local.get 0) (i32.const
        1)))
      (func (export \"un\") (result i32) unreachable))",
    Min32 = -2147483648, Min64 = -9223372036854775808,
    differ(Wat, fun no_imports/0,
           [{~"div_s", [7, 0], #{}}, {~"div_s", [Min32, -1], #{}},
            {~"div_s", [Min32, 1], #{}}, {~"div_u", [-1, 0], #{}},
            {~"rem_s", [Min32, -1], #{}}, {~"rem_s", [5, 0], #{}},
            {~"div_s64", [Min64, -1], #{}}, {~"div_s64", [1, 0], #{}},
            {~"rem_s64", [Min64, -1], #{}}, {~"rem_u64", [1, 0], #{}},
            {~"ld", [65532], #{}}, {~"ld", [65533], #{}}, {~"ld", [-1], #{}},
            {~"ld_far", [0], #{}}, {~"ld_far", [-1], #{}},
            {~"st8", [65535], #{}}, {~"st8", [65536], #{}},
            {~"un", [], #{}}]).

%% A slot (private mutable i32/i64), a value global, and a cell: each read
%% and written as the interpreter does, and a trap after a write keeps it.
globals_match_the_interpreter(_Config) ->
    Wat = ~"(module (memory 1)
      (global $slot (mut i64) (i64.const 5))
      (global $imm i32 (i32.const 9))
      (global $cell (export \"cell\") (mut i32) (i32.const 100))
      (func (export \"bump\") (param i64) (result i64 i32 i32)
        (global.set $slot (i64.add (global.get $slot) (local.get 0)))
        (global.set $cell (i32.add (global.get $cell) (i32.const 1)))
        (global.get $slot) (global.get $imm) (global.get $cell))
      (func (export \"bump_then_trap\") (result i32)
        (global.set $slot (i64.const 77)) (global.set $cell (i32.const 55))
          unreachable)
      (func (export \"read\") (result i64 i32) (global.get $slot) (global.get
        $cell)))",
    differ(Wat, fun no_imports/0,
           [{~"bump", [3], #{}}, {~"bump", [-10], #{}},
            {~"bump_then_trap", [], #{}}, {~"read", [], #{}}]).

%% Past a few thousand globals the engine enters and leaves on a dirty
%% scheduler: globals written on either side of a host call, by the call
%% itself re-entering, and before a trap all come back as the interpreter's.
many_globals_match_the_interpreter(_Config) ->
    Fill = [io_lib:format("(global (mut i32) (i32.const ~b))", [N])
            || N <- lists:seq(1, 5000)],
    Wat = iolist_to_binary(
            ["(module (import \"env\" \"h\" (func $h (param i32)))
      (global $slot (mut i64) (i64.const 5))
      (global $cell (export \"cell\") (mut i32) (i32.const 100))",
             Fill,
             "(global $last (mut i32) (i32.const -1))
      (func (export \"bump\") (param i32) (result i64 i32 i32)
        (global.set $slot (i64.add (global.get $slot) (i64.const 1)))
        (global.set $last (i32.add (global.get $last) (local.get 0)))
        (global.get $slot) (global.get $cell) (global.get $last))
      (func (export \"around\") (result i64 i32 i32)
        (global.set $cell (i32.const 7)) (global.set $last (i32.const 9))
        (call $h (i32.const 3))
        (global.get $slot) (global.get $cell) (global.get $last))
      (func (export \"then_trap\") (result i32)
        (global.set $last (i32.const 77)) unreachable)
      (func (export \"read\") (result i64 i32 i32)
        (global.get $slot) (global.get $cell) (global.get $last)))"]),
    Host = fun() ->
                   #{{~"env", ~"h"} =>
                         fun(_C, [K]) ->
                                 {ok, _} = wasm:call(get(inst), ~"bump", [K]),
                                 {ok, []}
                         end}
           end,
    differ(Wat, Host, [{~"bump", [2], #{}}, {~"around", [], #{}},
                       {~"read", [], #{}}, {~"then_trap", [], #{}},
                       {~"read", [], #{}}], [host]).

fuel_wat() ->
    ~"(module
      (import \"env\" \"h\" (func $h (param i32) (result i32)))
      (memory 1)
      (func $sq (param i32) (result i32) (i32.mul (local.get 0) (local.get 0)))
      (func $fl (param i32) (result i32) (i32.trunc_f64_s (f64.convert_i32_s
        (local.get 0))))
      (func (export \"run\") (param $n i32) (result i32) (local $i i32) (local
        $a i32)
        (block $d (loop $l
          (br_if $d (i32.ge_u (local.get $i) (local.get $n)))
          (local.set $a (i32.add (local.get $a) (call $sq (local.get $i))))
          (local.set $a (i32.add (local.get $a) (call $h (local.get $i))))
          (local.set $a (i32.add (local.get $a) (call $fl (local.get $i))))
          (local.set $i (i32.add (local.get $i) (i32.const 1)))
          (br $l)))
        (local.get $a)))".

host_echo() -> #{{~"env", ~"h"} => fun(_C, [X]) -> {ok, [X + 1]} end}.

%% The smallest fuel that completes, and every fuel around it, the same on
%% both: the engine charges where and as much as the interpreter, across a
%% host call and a call to a function the engine hands back.
fuel_runs_out_where_the_interpreter_runs_out(_Config) ->
    M = load(fuel_wat()),
    {ok, D} = wasm:instantiate(M, host_echo(), #{}),
    Least = least_fuel(D, 1, 20000),
    ok = wasm:destroy(D),
    ct:pal("smallest fuel that completes: ~b", [Least]),
    differ(fuel_wat(), fun host_echo/0,
           [{~"run", [20], #{fuel => F}}
            || F <- lists:seq(Least - 25, Least + 3)], [host]).

least_fuel(_I, Lo, Hi) when Lo >= Hi -> Lo;
least_fuel(I, Lo, Hi) ->
    Mid = (Lo + Hi) div 2,
    case wasm:call(I, ~"run", [20], #{fuel => Mid}) of
        {ok, _} -> least_fuel(I, Lo, Mid);
        {error, #{kind := out_of_fuel}} -> least_fuel(I, Mid + 1, Hi)
    end.

rec_wat() ->
    ~"(module (memory 1)
      (func $r (export \"r\") (param i32) (result i32)
        (if (result i32) (i32.eqz (local.get 0)) (then (i32.const 0))
          (else (i32.add (i32.const 1) (call $r (i32.sub (local.get 0)
            (i32.const 1))))))))".

depth_runs_out_where_the_interpreter_runs_out(_Config) ->
    differ(rec_wat(), fun no_imports/0,
           [{~"r", [N], #{max_depth => Max}}
            || Max <- [8, 64, 1024], N <- lists:seq(Max - 3, Max + 1)]).

host_rec_wat() ->
    ~"(module
      (import \"env\" \"back\" (func $back (param i32) (result i32)))
      (memory 1)
      (func (export \"r\") (param i32) (result i32)
        (if (result i32) (i32.eqz (local.get 0)) (then (i32.const 0))
          (else (i32.add (i32.const 1) (call $back (i32.sub (local.get 0)
            (i32.const 1))))))))".

%% Back in through a host function, from the depth already reached.
host_back() ->
    #{{~"env", ~"back"} =>
          fun(_C, [N]) ->
                  case wasm:call(get(inst), ~"r", [N]) of
                      {ok, R} -> {ok, R};
                      {error, E} -> {trap, E}
                  end
          end}.

depth_through_a_host_runs_out_where_the_interpreter_runs_out(_Config) ->
    M = load(host_rec_wat()),
    {ok, D} = wasm:instantiate(M, host_back(), #{}),
    {ok, N} = wasm:instantiate(M, host_back(), #{execution => native}),
    _ = [begin
             put(inst, D),
             Want = wasm:call(D, ~"r", [K], #{max_depth => Max}),
             put(inst, N),
             {Got, Runs} = engine_runs(
                             fun() -> wasm:call(N, ~"r", [K],
                                                #{max_depth => Max}) end),
             ?assertEqual(Want, Got, {K, Max}),
             ?assert(Runs >= 1, {not_in_engine, K, Max})
         end || Max <- [8, 16], K <- lists:seq(Max div 2 - 2, Max div 2 + 2)],
    ok = wasm:destroy(D),
    ok = wasm:destroy(N).

%% Wasm, a host, wasm again, a host, wasm again: each level a new engine run
%% suspended under the one before, globals written at every level seen by the
%% next, and a trap or a host error at the deepest level coming back out
%% through all of them as the interpreter's own.
a_host_calling_back_in_nests_engines(_Config) ->
    Wat = ~"(module
      (import \"env\" \"h\" (func $h (param i32) (result i32)))
      (memory 1)
      (global $g (mut i32) (i32.const 0))
      (func (export \"f\") (param i32) (result i32) (local $r i32)
        (global.set $g (i32.add (global.get $g) (i32.const 1)))
        (i32.store (i32.mul (local.get 0) (i32.const 4)) (global.get $g))
        (if (i32.eqz (local.get 0))
          (then (local.set $r (i32.load (i32.const 0))))
          (else (local.set $r (i32.add (call $h (i32.sub (local.get 0)
            (i32.const 1)))
                                       (i32.load (i32.mul (local.get 0)
                                         (i32.const 4)))))))
        ;; After the call: the global as the deeper levels left it.
        (global.set $g (i32.add (global.get $g) (i32.const 100)))
        (i32.add (local.get $r) (global.get $g)))
      (func (export \"g\") (result i32) (global.get $g)))",
    Host = fun(Mode) ->
                   fun() ->
                           #{{~"env", ~"h"} =>
                                 fun(_C, [0]) when Mode =:= trap ->
                                         {trap, #{reason => deep}};
                                    (_C, [0]) when Mode =:= raise ->
                                         error(host_failed);
                                    (_C, [K]) ->
                                         case wasm:call(get(inst), ~"f", [K]) of
                                             {ok, R} -> {ok, R};
                                             {error, E} -> {trap, E}
                                         end
                                 end}
                   end
           end,
    differ(Wat, Host(ok), [{~"f", [3], #{}}, {~"g", [], #{}},
                           {~"f", [2], #{}}, {~"g", [], #{}}], [host]),
    differ(Wat, Host(trap), [{~"f", [3], #{}}, {~"g", [], #{}}], [host]),
    differ(Wat, Host(raise), [{~"f", [3], #{}}, {~"g", [], #{}}], [host]).

%% A host function releases the memory under the suspended engine run: the
%% next access is out of bounds, as the interpreter reports it, and nothing
%% faults. Retired only, and then retired and given back.
a_memory_retired_during_a_call_traps(_Config) ->
    Wat = ~"(module
      (import \"env\" \"h\" (func $h))
      (memory (export \"mem\") 1)
      (func (export \"f\") (result i32)
        (i32.store (i32.const 16) (i32.const 42))
        (call $h)
        (i32.load (i32.const 16))))",
    _ = [differ(Wat,
                fun() ->
                        #{{~"env", ~"h"} =>
                              fun(_C, []) ->
                                      {ok, Mem} = wasm:extern(get(inst),
                                                              ~"mem"),
                                      Nif = element(?MEM_NIF, Mem),
                                      R = wasm_mem_nif:retire(Nif),
                                      _ = Release andalso R =:= remap andalso
                                          wasm_mem_nif:finish_release(Nif),
                                      {ok, []}
                              end}
                end, [{~"f", [], #{}}], [host])
         || Release <- [false, true]],
    ok.

%% The engine's code for a module counts in the module cache's byte budget
%% from the first native call, and goes when the module leaves the cache.
code_objects_count_in_the_cache_budget(_Config) ->
    {ok, {wasm_module, Hash} = M} =
        wasm:load({wat, ~"(module (func (export \"budget\") (result i32)
                            (i32.const 424242)))"}),
    #{bytes := B0, vm_code_bytes := V0} = wasm_module_cache:stats(),
    {ok, I} = wasm:instantiate(M, #{}, #{execution => native}),
    {ok, [424242]} = wasm:call(I, ~"budget", []),
    #{bytes := B1, vm_code_bytes := V1} = wasm_module_cache:stats(),
    Own = wasm_store:vm_code_bytes({sha256, Hash}),
    ?assert(Own > 0),
    ?assertEqual(V0 + Own, V1),
    ?assertEqual(B0 + Own, B1),
    ok = wasm:destroy(I),
    ok = wasm:unload(M),
    #{vm_code_bytes := V2} = wasm_module_cache:stats(),
    ?assertEqual(V0, V2),
    ?assertEqual(none, wasm_store:vm_code({sha256, Hash})).

%%% --------------------------------------------------------------- floats ---

%% Values that reach every rule: both zeros, halves for rounding, the
%% extremes, subnormals, the infinities, and NaNs quiet and signalling, of
%% both signs, with payloads small and large.
f32_bits() ->
    [16#00000000, 16#80000000, 16#3F800000, 16#BF800000, 16#3F000000,
     16#BF000000, 16#3FC00000, 16#40200000, 16#C0200000, 16#7F7FFFFF,
     16#FF7FFFFF, 16#00000001, 16#80000001, 16#007FFFFF, 16#7F800000,
     16#FF800000, 16#7FC00000, 16#FFC00000, 16#7FA00000, 16#7F800001,
     16#FFC00123, 16#4B000001, 16#4EFFFFFF, 16#CF000000].

f64_bits() ->
    [16#0000000000000000, 16#8000000000000000, 16#3FF0000000000000,
     16#BFF0000000000000, 16#3FE0000000000000, 16#BFE0000000000000,
     16#3FF8000000000000, 16#4004000000000000, 16#C004000000000000,
     16#7FEFFFFFFFFFFFFF, 16#FFEFFFFFFFFFFFFF, 16#0000000000000001,
     16#8000000000000001, 16#000FFFFFFFFFFFFF, 16#7FF0000000000000,
     16#FFF0000000000000, 16#7FF8000000000000, 16#FFF8000000000000,
     16#7FF4000000000000, 16#7FF0000000000001, 16#FFF0000000400000,
     16#7FF0000000800000, 16#7FF8000000000123, 16#4330000000000001,
     16#41DFFFFFFFC00000, 16#C3E0000000000000].

f32s() -> [wasm_num:f32_from_bits(B) || B <- f32_bits()].
f64s() -> [wasm_num:f64_from_bits(B) || B <- f64_bits()].

floats_wat() ->
    ~"(module
      (func (export \"f32bin\") (param f32 f32) (result f32 f32 f32 f32 f32 f32
        f32)
        (f32.add (local.get 0) (local.get 1)) (f32.sub (local.get 0) (local.get
          1))
        (f32.mul (local.get 0) (local.get 1)) (f32.div (local.get 0) (local.get
          1))
        (f32.min (local.get 0) (local.get 1)) (f32.max (local.get 0) (local.get
          1))
        (f32.copysign (local.get 0) (local.get 1)))
      (func (export \"f32cmp\") (param f32 f32) (result i32 i32 i32 i32 i32 i32)
        (f32.eq (local.get 0) (local.get 1)) (f32.ne (local.get 0) (local.get
          1))
        (f32.lt (local.get 0) (local.get 1)) (f32.gt (local.get 0) (local.get
          1))
        (f32.le (local.get 0) (local.get 1)) (f32.ge (local.get 0) (local.get
          1)))
      (func (export \"f32un\") (param f32) (result f32 f32 f32 f32 f32 f32 f32
        f64 i32)
        (f32.abs (local.get 0)) (f32.neg (local.get 0)) (f32.ceil (local.get 0))
        (f32.floor (local.get 0)) (f32.trunc (local.get 0))
        (f32.nearest (local.get 0)) (f32.sqrt (local.get 0))
        (f64.promote_f32 (local.get 0)) (i32.reinterpret_f32 (local.get 0)))
      (func (export \"f64bin\") (param f64 f64) (result f64 f64 f64 f64 f64 f64
        f64)
        (f64.add (local.get 0) (local.get 1)) (f64.sub (local.get 0) (local.get
          1))
        (f64.mul (local.get 0) (local.get 1)) (f64.div (local.get 0) (local.get
          1))
        (f64.min (local.get 0) (local.get 1)) (f64.max (local.get 0) (local.get
          1))
        (f64.copysign (local.get 0) (local.get 1)))
      (func (export \"f64cmp\") (param f64 f64) (result i32 i32 i32 i32 i32 i32)
        (f64.eq (local.get 0) (local.get 1)) (f64.ne (local.get 0) (local.get
          1))
        (f64.lt (local.get 0) (local.get 1)) (f64.gt (local.get 0) (local.get
          1))
        (f64.le (local.get 0) (local.get 1)) (f64.ge (local.get 0) (local.get
          1)))
      (func (export \"f64un\") (param f64) (result f64 f64 f64 f64 f64 f64 f64
        f32 i64)
        (f64.abs (local.get 0)) (f64.neg (local.get 0)) (f64.ceil (local.get 0))
        (f64.floor (local.get 0)) (f64.trunc (local.get 0))
        (f64.nearest (local.get 0)) (f64.sqrt (local.get 0))
        (f32.demote_f64 (local.get 0)) (i64.reinterpret_f64 (local.get 0)))
      (global $g (mut f64) (f64.const 1.5))
      (func (export \"fmem\") (param i32 f32 f64) (result f32 f64 f64 f32)
        (f32.store (local.get 0) (local.get 1))
        (f64.store offset=8 (local.get 0) (local.get 2))
        (global.set $g (f64.add (global.get $g) (local.get 2)))
        (f32.load (local.get 0)) (f64.load offset=8 (local.get 0)) (global.get
          $g)
        (f32.const nan:0x200001))
      (memory 1))".

%% Every binary operation on every pair, every unary one on every value: the
%% bits of each answer, NaN payloads and the sign of zero included.
floats_match_the_interpreter(_Config) ->
    F32 = f32s(), F64 = f64s(),
    differ(floats_wat(), fun no_imports/0,
           [{~"f32bin", [A, B], #{}} || A <- F32, B <- F32]
           ++ [{~"f32cmp", [A, B], #{}} || A <- F32, B <- F32]
           ++ [{~"f32un", [A], #{}} || A <- F32]
           ++ [{~"f64bin", [A, B], #{}} || A <- F64, B <- F64]
           ++ [{~"f64cmp", [A, B], #{}} || A <- F64, B <- F64]
           ++ [{~"f64un", [A], #{}} || A <- F64]
           ++ [{~"fmem", [8, A, B], #{}}
               || {A, B} <- lists:zip(F32, lists:sublist(F64, length(F32)))]).

%% Values either side of every bound a conversion has, and random ones.
conv_f32() ->
    f32s() ++ [wasm_num:f32_from_bits(B)
               || B <- [16#4F000000, 16#CF000001, 16#4F7FFFFF, 16#4F800000,
                        16#BF666666, 16#5EFFFFFF, 16#5F000000, 16#DF000000,
                        16#DF000001, 16#5F7FFFFF, 16#5F800000]].

conv_f64() ->
    f64s() ++ [wasm_num:f64_from_bits(B)
               || B <- [16#41DFFFFFFFFFFFFF, 16#41E0000000000000,
                        16#C1E0000000000000, 16#C1E0000000200000,
                        16#C1E00000001FFFFF, 16#41EFFFFFFFFFFFFF,
                        16#41F0000000000000, 16#BFECCCCCCCCCCCCD,
                        16#43DFFFFFFFFFFFFF, 16#43E0000000000000,
                        16#C3E0000000000001, 16#43EFFFFFFFFFFFFF,
                        16#43F0000000000000]].

conv_wat() ->
    Traps = [<<"(func (export \"", (atom_to_binary(Op))/binary,
               "\") (param ", From/binary, ") (result ", To/binary, ") (",
               (dotted(Op))/binary, " (local.get 0)))">>
             || {Op, From, To} <- trunc_ops()],
    iolist_to_binary(
      ["(module ", Traps,
       "(func (export \"sat32\") (param f32) (result i32 i32 i64 i64)
          (i32.trunc_sat_f32_s (local.get 0)) (i32.trunc_sat_f32_u (local.get
            0))
          (i64.trunc_sat_f32_s (local.get 0)) (i64.trunc_sat_f32_u (local.get
            0)))
        (func (export \"sat64\") (param f64) (result i32 i32 i64 i64)
          (i32.trunc_sat_f64_s (local.get 0)) (i32.trunc_sat_f64_u (local.get
            0))
          (i64.trunc_sat_f64_s (local.get 0)) (i64.trunc_sat_f64_u (local.get
            0)))
        (func (export \"cvt32\") (param i32) (result f32 f32 f64 f64 f32)
          (f32.convert_i32_s (local.get 0)) (f32.convert_i32_u (local.get 0))
          (f64.convert_i32_s (local.get 0)) (f64.convert_i32_u (local.get 0))
          (f32.reinterpret_i32 (local.get 0)))
        (func (export \"cvt64\") (param i64) (result f32 f32 f64 f64 f64)
          (f32.convert_i64_s (local.get 0)) (f32.convert_i64_u (local.get 0))
          (f64.convert_i64_s (local.get 0)) (f64.convert_i64_u (local.get 0))
          (f64.reinterpret_i64 (local.get 0))))"]).

trunc_ops() ->
    [{Op, F, T} || {Op, F, T} <-
         [{i32_trunc_f32_s, ~"f32", ~"i32"}, {i32_trunc_f32_u, ~"f32", ~"i32"},
          {i32_trunc_f64_s, ~"f64", ~"i32"}, {i32_trunc_f64_u, ~"f64", ~"i32"},
          {i64_trunc_f32_s, ~"f32", ~"i64"}, {i64_trunc_f32_u, ~"f32", ~"i64"},
          {i64_trunc_f64_s, ~"f64", ~"i64"},
          {i64_trunc_f64_u, ~"f64", ~"i64"}]].

dotted(Op) ->
    [T, Rest] = string:split(atom_to_binary(Op), ~"_"),
    <<T/binary, ".", Rest/binary>>.

%% The trapping conversions trap where the interpreter does and with its
%% context, the saturating ones clamp as it does, and an integer becomes the
%% float it rounds to, once.
conversions_match_the_interpreter(_Config) ->
    rand:seed(exsss, {3, 5, 7}),
    I64s = [0, 1, -1, 16#7FFFFFFFFFFFFFFF, -16#8000000000000000,
            (1 bsl 53) + 1, (1 bsl 53) + 3, (1 bsl 24) + 1, (1 bsl 63) - 1025,
            -(1 bsl 53) - 1, 16#FFFFFFFF, 16#80000000]
        ++ [rand:uniform(1 bsl 64) - (1 bsl 63) || _ <- lists:seq(1, 300)],
    I32s = [0, 1, -1, 16#7FFFFFFF, -16#80000000, 16777217, -16777217]
        ++ [rand:uniform(1 bsl 32) - (1 bsl 31) || _ <- lists:seq(1, 200)],
    differ(conv_wat(), fun no_imports/0,
           [{atom_to_binary(Op), [V], #{}}
            || {Op, From, _} <- trunc_ops(),
               V <- case From of ~"f32" -> conv_f32(); ~"f64" -> conv_f64() end]
           ++ [{~"sat32", [V], #{}} || V <- conv_f32()]
           ++ [{~"sat64", [V], #{}} || V <- conv_f64()]
           ++ [{~"cvt32", [V], #{}} || V <- I32s]
           ++ [{~"cvt64", [V], #{}} || V <- I64s]).

%%% ------------------------------------------------------ tables and calls ---

tables_wat() ->
    ~"(module
      (import \"env\" \"h\" (func $h (param i32) (result i32)))
      (import \"env\" \"t\" (table $ext 2 funcref))
      (type $ii (func (param i32) (result i32)))
      (type $iii (func (param i32 i32) (result i32)))
      (type $ff (func (param f64) (result f64)))
      (memory 1)
      (table $t 8 funcref)
      (table $w (export \"w\") 4 funcref)
      (elem (table $t) (i32.const 0) func $inc $dbl $h $add $half)
      (elem (table $t) (i32.const 6) func $inc)
      (elem (table $w) (i32.const 0) func $inc $dbl)
      (func $inc (type $ii) (i32.add (local.get 0) (i32.const 1)))
      (func $dbl (type $ii) (i32.mul (local.get 0) (i32.const 2)))
      (func $add (type $iii) (i32.add (local.get 0) (local.get 1)))
      (func $half (type $ff) (f64.mul (local.get 0) (f64.const 0.5)))
      (func (export \"ind\") (param $i i32) (param $x i32) (result i32)
        (call_indirect $t (type $ii) (local.get $x) (local.get $i)))
      (func (export \"ind2\") (param $i i32) (param $x i32) (result i32)
        (call_indirect $t (type $iii) (local.get $x) (local.get $x) (local.get
          $i)))
      (func (export \"indf\") (param $i i32) (param $x f64) (result f64)
        (call_indirect $t (type $ff) (local.get $x) (local.get $i)))
      (func (export \"indw\") (param $i i32) (param $x i32) (result i32)
        (call_indirect $w (type $ii) (local.get $x) (local.get $i)))
      (func (export \"inde\") (param $i i32) (param $x i32) (result i32)
        (call_indirect $ext (type $ii) (local.get $x) (local.get $i)))
      (func $set (param $i i32)
        (table.set $w (local.get $i) (ref.func $dbl)))
      (func (export \"setw\") (param $i i32) (call $set (local.get $i)))
      (func $count (export \"count\") (param $n i32) (param $acc i32) (result
        i32)
        (if (result i32) (i32.eqz (local.get $n)) (then (local.get $acc))
          (else (return_call $count (i32.sub (local.get $n) (i32.const 1))
                                    (i32.add (local.get $acc) (i32.const 2))))))
      (func (export \"tail_host\") (param i32) (result i32)
        (return_call $h (i32.add (local.get 0) (i32.const 1))))
      (func (export \"tail_ind\") (param $i i32) (param $x i32) (result i32)
        (return_call_indirect $t (type $ii) (local.get $x) (local.get $i)))
      (func (export \"tail_indw\") (param $i i32) (param $x i32) (result i32)
        (return_call_indirect $w (type $ii) (local.get $x) (local.get $i)))
      (func (export \"tail_inde\") (param $i i32) (param $x i32) (result i32)
        (return_call_indirect $ext (type $ii) (local.get $x) (local.get $i)))
      (func (export \"sw\") (param $k i32) (result i32) (local $acc i32) (local
        $t i32)
        (block $out
          (loop $top
            (local.set $t (local.get $k))
            (local.set $k (i32.sub (local.get $k) (i32.const 1)))
            (block $c (block $b (block $a
              (br_table $a $b $c $top $out (local.get $t)))
              (local.set $acc (i32.add (local.get $acc) (i32.const 1)))
              (local.set $k (i32.const 4)) (br $top))
            (local.set $acc (i32.add (local.get $acc) (i32.const 10)))
            (local.set $k (i32.const 0)) (br $top))
            (local.set $acc (i32.add (local.get $acc) (i32.const 100)))
            (local.set $k (i32.const 1)) (br $top)))
        (local.get $acc))
      (func (export \"sw2\") (param $k i32) (result i32)
        (i32.add (i32.const 1000)
          (block $a (result i32)
            (i32.add (i32.const 100)
              (block $b (result i32)
                (br_table $b $a 2 (i32.const 7) (local.get $k))))))))".

%% A provider of the imported table: another instance's functions, so a call
%% through it is a call into that instance.
other_table() ->
    M = load(~"(module (table (export \"t\") 2 funcref)
                (elem (i32.const 0) func $a)
                (func $a (param i32) (result i32) (i32.mul (local.get 0)
                  (i32.const 3))))"),
    {ok, O} = wasm:instantiate(M, #{}, #{}),
    {ok, T} = wasm:extern(O, ~"t"),
    T.

%% Through a table the module alone decides (in the engine), an exported one
%% and an imported one (through Erlang), before and after a slot is written;
%% to this instance, another one and a host; an empty slot, a slot past the
%% end, the wrong type; tail calls of each kind, one counting far past the
%% depth limit; and a branch table to blocks, a loop and the function.
tables_and_tail_calls_match_the_interpreter(_Config) ->
    T = other_table(),
    Imports = fun() -> (host_echo())#{{~"env", ~"t"} => T} end,
    differ(tables_wat(), Imports,
           [{~"ind", [I, 20], #{}} || I <- lists:seq(0, 9) ++ [-1]]
           ++ [{~"ind2", [I, 20], #{}} || I <- [0, 3]]
           ++ [{~"indf", [I, 3.0], #{}} || I <- [0, 4]]
           ++ [{~"indw", [I, 20], #{}} || I <- lists:seq(0, 4)]
           ++ [{~"inde", [I, 20], #{}} || I <- lists:seq(0, 2)]
           ++ [{~"setw", [2], #{}}]
           ++ [{~"indw", [2, 20], #{}}]
           ++ [{~"count", [N, 0], #{max_depth => 32}} || N <- [0, 1, 1000]]
           ++ [{~"tail_host", [5], #{}}]
           ++ [{~"tail_ind", [I, 20], #{}} || I <- lists:seq(0, 9)]
           ++ [{~"tail_indw", [I, 20], #{}} || I <- [0, 1, 2, 3]]
           ++ [{~"tail_inde", [I, 20], #{}} || I <- [0, 1, 2]]
           ++ [{~"sw", [K], #{}} || K <- lists:seq(-1, 6)]
           ++ [{~"sw2", [K], #{}} || K <- lists:seq(-1, 4)],
           %% `setw' writes a table, which is left to Erlang.
           [host, ref_func]),
    %% And the fixed table is read in the engine: no exit to Erlang, where
    %% the exported one takes one.
    {ok, N} = wasm:instantiate(load(tables_wat()), Imports(),
                               #{execution => native}),
    ?assertEqual({{ok, [21]}, 0},
                 resumes(fun() -> wasm:call(N, ~"ind", [0, 20]) end)),
    ?assertEqual({{ok, [21]}, 1},
                 resumes(fun() -> wasm:call(N, ~"indw", [0, 20]) end)),
    ok = wasm:destroy(N).

%% Blocks, loops and functions that take and give several values, a branch
%% carrying them out of the middle of a block, and a call of a function with
%% several results.
blocks_carry_many_values(_Config) ->
    Wat = ~"(module
      (type $two (func (param i32 i64) (result i64 i32)))
      (func $swap (type $two) (local.get 1) (local.get 0))
      (func (export \"mv\") (param i32 i64) (result i64 i32 f64)
        (local.get 0) (local.get 1)
        (block (type $two)
          (call $swap) (br_if 0 (i32.const 0)) (drop) (drop)
          (i64.const 7) (i32.const 8) (br 0))
        (local.get 0) (local.get 1)
        (loop (param i32 i64) (result i64 i32)
          (call $swap))
        (drop) (drop)
        (f64.convert_i32_s (local.get 0)))
      (func (export \"acc\") (param $n i32) (result i32 i32)
        (i32.const 0) (i32.const 1)
        (loop $l (param i32 i32) (result i32 i32)
          (i32.add (local.get $n) (i32.const -1)) (local.set $n)
          (br_if $l (i32.add (i32.const 1)) (local.get $n))))
      (func (export \"ifs\") (param i32) (result i32 i32)
        (i32.const 5) (i32.const 6)
        (if (param i32 i32) (result i32 i32) (local.get 0)
          (then (i32.add) (i32.const 1))
          (else (i32.sub) (i32.const 2)))))",
    differ(Wat, fun no_imports/0,
           [{~"mv", [A, B], #{}} || A <- [0, -3], B <- [1, -1]]
           ++ [{~"acc", [N], #{}} || N <- [1, 2, 5]]
           ++ [{~"ifs", [C], #{}} || C <- [0, 1]]).

%% A call that passes and answers nothing, made with the stack at its highest,
%% names the frame's end as its base: an empty range, and legal. The loader
%% refused it as a register outside the frame, and with it the whole of
%% QuickJS, which then ran interpreted without a word but a log line.
a_call_passing_nothing_at_the_top_of_the_stack(_Config) ->
    Wat = ~"(module
      (global $g (mut i32) (i32.const 0))
      (func $v (global.set $g (i32.add (global.get $g) (i32.const 1))))
      (func (export \"f\") (result i32) (i32.const 1) (call $v))
      (func (export \"t\") (return_call $v))
      (func (export \"g\") (result i32) (global.get $g)))",
    differ(Wat, fun no_imports/0,
           [{~"f", [], #{}}, {~"t", [], #{}}, {~"g", [], #{}}]).

%% The real guests this repository carries load into the engine whole: a
%% refusal makes the module run interpreted, which no other case would see.
real_guests_load_into_the_engine(_Config) ->
    Stub = fun(_, _) -> {ok, [0]} end,
    Imports = (wasi_preview1:imports(#{}))#{
                {~"worker", ~"result"} => fun(_, _) -> {ok, []} end,
                {~"worker", ~"context"} => Stub,
                {~"worker", ~"context_size"} => Stub},
    Guests = [G || G <- ["lang/qjs.wasm", "lang/py_reactor.wasm",
                         "lang/qjs_reactor.wasm", "lang/lua_reactor.wasm"],
                   filelib:is_regular(fixture(G))],
    case Guests of
        [] -> {skip, "no guest fixture: run scripts/fetch-qjs-fixture.sh"};
        _ -> load_guests(Guests, Imports)
    end.

load_guests(Guests, Imports) ->
    _ = [begin
             {ok, H} = wasm:load_file(fixture(G)),
             {ok, I} = wasm:instantiate(H, Imports, #{execution => native}),
             {ok, Bin, #{reasons := Why} = Info} = wasm_vm_lower:lower(I),
             ct:pal("~s: ~p", [G, Info]),
             %% QuickJS's SIMD is the subset the engine runs: only its host
             %% functions are left to Erlang.
             G =:= "lang/qjs.wasm" andalso
                 ?assertEqual([host], maps:keys(Why), G),
             ?assertMatch({ok, _}, wasm_mem_nif:vm_load(Bin), G),
             ok = wasm:destroy(I)
         end || G <- Guests],
    ok.

fixture(Rel) ->
    filename:join([code:lib_dir(wasm), "test", "fixtures", Rel]).

%%% ---------------------------------------------------------------- memory ---

%% memory.grow inside its limit and past it, fill and copy in bounds (in the
%% engine), longer than its 64 KiB (in Erlang), overlapping both ways, empty
%% at the end and one past it, and out of bounds.
memory_operations_match_the_interpreter(_Config) ->
    Wat = ~"(module (memory 1 3)
      (func (export \"grow\") (param i32) (result i32 i32)
        (memory.grow (local.get 0)) (memory.size))
      (func (export \"fill\") (param i32 i32 i32) (result i64 i64)
        (memory.fill (local.get 0) (local.get 1) (local.get 2))
        (i64.load (local.get 0)) (i64.load (i32.const 65528)))
      (func (export \"copy\") (param i32 i32 i32) (result i64 i64 i64)
        (i64.store (i32.const 0) (i64.const 0x0102030405060708))
        (i64.store (i32.const 8) (i64.const 0x1112131415161718))
        (memory.copy (local.get 0) (local.get 1) (local.get 2))
        (i64.load (i32.const 0)) (i64.load (i32.const 8)) (i64.load (i32.const
          16))))",
    Big = 70000,
    differ(Wat, fun no_imports/0,
           [{~"fill", [0, 16#AB, 16], #{}}, {~"fill", [65528, 7, 8], #{}},
            {~"fill", [0, 1, Big], #{}}, {~"fill", [65536, 0, 0], #{}},
            {~"fill", [65537, 0, 0], #{}}, {~"fill", [65530, 1, 7], #{}},
            {~"fill", [0, 2, -1], #{}},
            {~"copy", [4, 0, 12], #{}}, {~"copy", [0, 4, 12], #{}},
            {~"copy", [0, 0, Big], #{}}, {~"copy", [65536, 0, 0], #{}},
            {~"copy", [65530, 0, 8], #{}}, {~"copy", [0, 65530, 8], #{}},
            {~"grow", [0], #{}}, {~"grow", [1], #{}}, {~"grow", [5], #{}},
            {~"grow", [-1], #{}},
            {~"fill", [65536, 9, 16], #{}}, {~"fill", [0, 3, 2 * Big], #{}},
            {~"grow", [1], #{}}, {~"grow", [1], #{}}]).

%%% ------------------------------------------------------------------ fuel ---

%% Long enough that the engine gives back its timeslice many times (about
%% 12 ms, 50 slices), in loops of twelve shapes. Where the clock is read
%% depends on the shape, and in some it is read at a call: the fuel runs out
%% at the same iteration as in the interpreter, which it did not while a call
%% that yielded charged its fuel again when it ran on (shapes 1 and 3 stopped
%% 10 and 13 iterations early).
fuel_across_yields_matches_the_interpreter(_Config) ->
    Pad = fun(K) ->
                  binary:copy(~"(local.set $j (i32.add (local.get $j)
                                 (i32.const 1)))", K)
          end,
    Ks = lists:seq(0, 11),
    Fs = [[~"(func (export \"run", integer_to_binary(K),
           ~"\") (local $i i32) (local $j i32) (loop $l (local.set $i
               (call $id (i32.add (local.get $i) (i32.const 1))))",
           Pad(K), ~"(i32.store (i32.const ", integer_to_binary(K * 4),
           ~") (local.get $i)) (br $l)))
            (func (export \"count", integer_to_binary(K),
           ~"\") (result i32) (i32.load (i32.const ", integer_to_binary(K * 4),
           ~")))"] || K <- Ks],
    Wat = iolist_to_binary(
            [~"(module (memory 1)
                (func $id (param i32) (result i32) (local.get 0))",
             Fs, ~")"]),
    differ(Wat, fun no_imports/0,
           lists:append(
             [[{<<"run", (integer_to_binary(K))/binary>>, [],
                #{fuel => 4000003}},
               {<<"count", (integer_to_binary(K))/binary>>, [], #{}}]
              || K <- Ks])).

%% A node built without the engine (WASM_NIF=off, or no C compiler) refuses
%% by name, and the default still runs.
refused_without_the_engine(_Config) ->
    case wasm_vm:available() of
        true ->
            {skip, "the engine is built on this node; "
                   "execution_is_refused_where_it_cannot_run "
                   "fakes its absence"};
        false ->
            M = load(arith_wat()),
            ?assertMatch({error, #{class := invalid,
                                   kind := native_unavailable}},
                         wasm:instantiate(M, #{}, #{execution => native})),
            {ok, I} = wasm:instantiate(M, #{}, #{}),
            ?assertEqual({ok, [3]}, wasm:call(I, ~"add", [1, 2])),
            ok = wasm:destroy(I)
    end.

%%% ----------------------------------------------------------- preemption ---

%% On a node with one scheduler, a guest in an endless loop leaves another
%% process running, and dies promptly when killed: `exit(Pid, kill)' to
%% `DOWN' under 1 ms at p99, and a process that only wants to run waits at
%% most 2 ms at p99 between turns. The p99, not the longest wait: on a loaded
%% host or in a container the operating system deschedules the whole emulator
%% now and then, and an idle victim showed 15.7 ms and 110 ms worst waits
%% where the engine's own turn is the slice, 250 us. The worst wait is
%% reported, and was checked once on a quiet machine (`test/audit/PERF.md').
%% For context, the same measures with a busy Erlang loop and an idle process
%% in the guest's place, and how late a killer that asked to wake at a time
%% wakes behind each.
a_runaway_loop_yields_and_dies_promptly(_Config) ->
    Paths = lists:append([["-pa", P] || P <- code:get_path()]),
    {ok, Peer, _} = peer:start_link(#{connection => standard_io,
                                      args => ["+S", "1:1" | Paths]}),
    try
        R = peer:call(Peer, ?MODULE, preempt, [], 180000),
        _ = [ct:pal("~p: ticker gap max ~b us, p99 ~b us; "
                    "exit to DOWN p50 ~b us, p99 ~b us; "
                    "woke late p50 ~b us, p99 ~b us; load ~s",
                    [V, G, p(99, Gs), p(50, K), p(99, K), p(50, L), p(99, L),
                     os:cmd("sysctl -n vm.loadavg 2>/dev/null")])
             || {V, #{gap := G, gaps := Gs, kill := K, late := L}}
                    <- maps:to_list(R),
                V =/= runs],
        #{engine := #{gaps := Gaps, kill := Kills}, runs := Runs} = R,
        ?assert(Runs >= length(Kills)),
        timed(fun() ->
                      ?assert(p(99, Gaps) =< 2000, {p99_gap_us, p(99, Gaps)}),
                      ?assert(p(99, Kills) < 1000, {kill_p99_us, p(99, Kills)})
              end)
    after
        peer:stop(Peer)
    end.

%% A sanitizer slows the whole emulator: under one, even an idle process
%% wakes milliseconds late, so these timings measure the instrumentation.
%% They are reported, and asserted only on a plain build.
timed(Assert) ->
    case os:getenv("WASM_NIF_SANITIZE") of
        false -> _ = Assert(), ok;
        San -> ct:pal("built with ~s: timings reported, not asserted", [San])
    end.

p(Pct, Xs) ->
    S = lists:sort(Xs),
    lists:nth(max(1, (length(S) * Pct) div 100), S).

-define(SPIN, ~"(module (memory 1)
                  (func (export \"spin\") (loop $l (br $l))))").

%% Code with no branch back and no call still gives its scheduler back: a
%% long run of SIMD shuffles, and a long run of 64 KiB fills, each one call
%% of several milliseconds. On one scheduler, a ticker beside it and a kill
%% of it are served as promptly as beside a loop.
straight_line_code_yields_and_dies_promptly(_Config) ->
    Paths = lists:append([["-pa", P] || P <- code:get_path()]),
    {ok, Peer, _} = peer:start_link(#{connection => standard_io,
                                      args => ["+S", "1:1" | Paths]}),
    try
        R = peer:call(Peer, ?MODULE, preempt_straight,
                      [#{shuffles => shuffle_module(300000),
                         fills => fill_module(2000)}], 600000),
        _ = [ct:pal("~p: one call ~b us; ticker gap max ~b us, p99 ~b us; "
                    "exit to DOWN p50 ~b us, p99 ~b us; "
                    "killer woke late p50 ~b us, p99 ~b us",
                    [V, Call, G, p(99, Gs), p(50, K), p(99, K), p(50, L),
                     p(99, L)])
             || {V, #{call := Call, gap := G, gaps := Gs, kill := K,
                      late := L}} <- maps:to_list(R)],
        %% On one scheduler the killer cannot run while the victim holds
        %% it, so how late it wakes is what shows a kill held up: held, it
        %% was 44 to 175 ms late, against a timer good to a millisecond.
        timed(fun() ->
                      [begin
                           ?assert(p(99, Gs) =< 2000,
                                   {V, p99_gap_us, p(99, Gs)}),
                           ?assert(p(99, K) < 1000, {V, kill_p99_us, p(99, K)}),
                           ?assert(p(99, L) < 5000,
                                   {V, killer_late_p99_us, p(99, L)})
                       end || {V, #{gaps := Gs, kill := K, late := L}}
                                  <- maps:to_list(R)]
              end)
    after
        peer:stop(Peer)
    end.

%% Runs in the peer: each module loaded and lowered once, timed for one
%% call, then a victim calling it again and again.
preempt_straight(Modules) ->
    {ok, _} = application:ensure_all_started(wasm),
    maps:map(fun(_, Bin) ->
                     {ok, M} = wasm:load(Bin),
                     {ok, I} = wasm:instantiate(M, #{},
                                                #{execution => native}),
                     {Call, {ok, []}} = timer:tc(wasm, call, [I, ~"run", []]),
                     ok = wasm:destroy(I),
                     Spin = fun(Parent) ->
                                    {ok, J} = wasm:instantiate(
                                                M, #{},
                                                #{execution => native}),
                                    Parent ! {spinning, self()},
                                    call_forever(J)
                            end,
                     (victim(Spin))#{call => Call}
             end, Modules).

call_forever(I) ->
    {ok, []} = wasm:call(I, ~"run", []),
    call_forever(I).

%% One exported function, `run', of no parameters and no results, with the
%% locals and body given, and a memory of one page if asked.
run_module(Locals, Body, Memory) ->
    Sec = fun(Id, C) -> <<Id, (leb(byte_size(C)))/binary, C/binary>> end,
    Func = <<Locals/binary, Body/binary, 16#0B>>,
    iolist_to_binary(
      [<<0, "asm", 1, 0, 0, 0>>,
       Sec(1, <<1, 16#60, 0, 0>>),
       Sec(3, <<1, 0>>),
       case Memory of
           true -> Sec(5, <<1, 0, 1>>);
           false -> <<>>
       end,
       Sec(7, <<1, 3, "run", 0, 0>>),
       Sec(10, <<1, (leb(byte_size(Func)))/binary, Func/binary>>)]).

leb(N) when N < 128 -> <<N>>;
leb(N) -> <<(N band 127 bor 128), (leb(N bsr 7))/binary>>.

%% N times: a v128 local shuffled with itself into itself.
shuffle_module(N) ->
    Lanes = << <<((I * 7) rem 32)>> || I <- lists:seq(0, 15) >>,
    Op = <<16#20, 0, 16#20, 0, 16#FD, 13, Lanes/binary, 16#21, 0>>,
    run_module(<<1, 1, 16#7B>>, binary:copy(Op, N), false).

%% N times: memory.fill of the first 64 KiB.
fill_module(N) ->
    Op = <<16#41, 0, 16#41, 7, 16#41, 16#80, 16#80, 16#04, 16#FC, 11, 0>>,
    run_module(<<0>>, binary:copy(Op, N), true).

%% Runs in the peer, once per kind of victim.
preempt() ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, M} = wasm:load({wat, ?SPIN}),
    {module, _} = code:ensure_loaded(wasm_mem_nif),
    1 = erlang:trace_pattern({wasm_mem_nif, vm_start, 8}, true, [call_count]),
    Victims =
        #{engine => fun(Parent) ->
                            {ok, I} = wasm:instantiate(M, #{},
                                                       #{execution => native}),
                            Parent ! {spinning, self()},
                            wasm:call(I, ~"spin", [])
                    end,
          erlang_loop => fun(Parent) ->
                                 Parent ! {spinning, self()},
                                 busy(0)
                         end,
          idle => fun(Parent) ->
                          Parent ! {spinning, self()},
                          receive never -> ok end
                  end},
    R = maps:map(fun(_, Spin) -> victim(Spin) end, Victims),
    {call_count, Runs} = erlang:trace_info({wasm_mem_nif, vm_start, 8},
                                           call_count),
    R#{runs => Runs}.

busy(N) -> busy(N + 1).

victim(Spin) ->
    Self = self(),
    S = spawn(fun() -> Spin(Self) end),
    receive {spinning, S} -> ok end,
    T = spawn_link(fun() ->
                           Self ! {gaps, tick(now_us(), now_us() + 2000000, [])}
                   end),
    Gaps = receive {gaps, Gs} -> Gs end,
    exit(S, kill),
    _ = T,
    {Kills, Lates} = lists:unzip([kill_once(Spin) || _ <- lists:seq(1, 100)]),
    #{gap => lists:max(Gaps), gaps => Gaps, kill => Kills, late => Lates}.

tick(Prev, End, Acc) ->
    erlang:yield(),
    Now = now_us(),
    case Now >= End of
        true -> [Now - Prev | Acc];
        false -> tick(Now, End, [Now - Prev | Acc])
    end.

kill_once(Spin) ->
    Self = self(),
    P = spawn(fun() -> Spin(Self) end),
    receive {spinning, P} -> ok end,
    Ref = monitor(process, P),
    Wake = now_us() + 3000,
    receive after 3 -> ok end,
    Woke = now_us(),
    exit(P, kill),
    receive {'DOWN', Ref, process, P, killed} -> ok end,
    {now_us() - Woke, max(0, Woke - Wake)}.

now_us() -> erlang:monotonic_time(microsecond).

%% Work no clock counted: on one scheduler, a ticker beside each of these
%% guests waits at most 2 ms at p99 between turns.
%%
%% - `calls_out': a guest that runs about 150 us and calls the host, a
%%   hundred times a call. A NIF call is worth one reduction unless it says
%%   otherwise, so the process kept its scheduler through dozens of them.
%% - `zeroing': a function of 65,000 locals, about the most a frame takes,
%%   calling itself in tail position: each call zeroed 520 KB of registers
%%   and counted as eight steps.
%% - `growth': a recursion whose stack grows to tens of megabytes, copied and
%%   zeroed on the normal scheduler at each doubling, its frames zeroed too.
%%
%% Fail-first: on the parent each held the ticker off for milliseconds; the
%% numbers are in `test/audit/PERF.md', "NIF safety".
unclocked_work_yields_promptly(_Config) ->
    Ping = #{{~"env", ~"ping"} => fun(_C, []) -> {ok, []} end},
    Paths = lists:append([["-pa", P] || P <- code:get_path()]),
    {ok, Peer, _} = peer:start_link(#{connection => standard_io,
                                      args => ["+S", "1:1" | Paths]}),
    try
        R = peer:call(Peer, ?MODULE, preempt_unclocked,
                      [#{calls_out => {calls_out_module(100000, 100),
                                       Ping},
                         zeroing => {zeroing_module(65000, 2000), #{}},
                         growth => {growth_module(30000, 200), #{}}}],
                      900000),
        _ = [ct:pal("~p: one call ~b us; ticker gap max ~b us, p99 ~b us",
                    [V, Call, lists:max(Gs), p(99, Gs)])
             || {V, #{call := Call, gaps := Gs}} <- maps:to_list(R)],
        timed(fun() ->
                      [?assert(p(99, Gs) =< 2000, {V, p99_gap_us, p(99, Gs)})
                       || {V, #{gaps := Gs}} <- maps:to_list(R)]
              end)
    after
        peer:stop(Peer)
    end.

%% Runs in the peer: each module loaded and instantiated once, one call
%% timed, then a victim calling it again and again beside a ticker.
preempt_unclocked(Modules) ->
    {ok, _} = application:ensure_all_started(wasm),
    maps:map(fun(_, {Bin, Imports}) ->
                     {ok, M} = wasm:load(Bin),
                     {ok, I} = wasm:instantiate(M, Imports,
                                                #{execution => native}),
                     {Call, {ok, []}} = timer:tc(wasm, call, [I, ~"run", []]),
                     Self = self(),
                     S = spawn(fun() ->
                                       Self ! {spinning, self()},
                                       call_forever(I)
                               end),
                     receive {spinning, S} -> ok end,
                     Gaps = tick(now_us(), now_us() + 2000000, []),
                     exit(S, kill),
                     #{call => Call, gaps => Gaps}
             end, Modules).

%% A module from its parts: types as {Params, Results} of value-type bytes,
%% imported functions as {Module, Name, Type}, functions as {Type, Locals,
%% Body}, and exported functions by index.
wasm_module(Types, Imports, Funcs, Exports) ->
    Sec = fun(_, []) -> <<>>;
             (Id, Items) ->
                  C = iolist_to_binary([leb(length(Items)) | Items]),
                  <<Id, (leb(byte_size(C)))/binary, C/binary>>
          end,
    Name = fun(B) -> [leb(byte_size(B)), B] end,
    Vec = fun(Ts) -> [leb(length(Ts)) | Ts] end,
    iolist_to_binary(
      [<<0, "asm", 1, 0, 0, 0>>,
       Sec(1, [[16#60, Vec(P), Vec(R)] || {P, R} <- Types]),
       Sec(2, [[Name(Mod), Name(Nm), 0, leb(T)] || {Mod, Nm, T} <- Imports]),
       Sec(3, [leb(T) || {T, _, _} <- Funcs]),
       Sec(7, [[Name(Nm), 0, leb(F)] || {Nm, F} <- Exports]),
       Sec(10, [begin
                    B = iolist_to_binary([L, Body, 16#0B]),
                    [leb(byte_size(B)), B]
                end || {_, L, Body} <- Funcs])]).

sleb(N) when N >= -64, N < 64 -> <<(N band 127)>>;
sleb(N) -> <<(N band 127 bor 128), (sleb(N bsr 7))/binary>>.

%% `run' counts `Work' down `Calls' times, calling `env.ping' after each.
calls_out_module(Work, Calls) ->
    Body = <<16#03, 16#40,
               16#41, (sleb(Work))/binary, 16#21, 1,
               16#03, 16#40,
                 16#20, 1, 16#41, 1, 16#6B, 16#22, 1, 16#0D, 0,
               16#0B,
               16#10, 0,
               16#20, 0, 16#41, 1, 16#6A, 16#22, 0,
               16#41, (sleb(Calls))/binary, 16#49, 16#0D, 0,
             16#0B>>,
    wasm_module([{[], []}], [{~"env", ~"ping", 0}],
                [{0, <<1, 2, 16#7F>>, Body}], [{~"run", 1}]).

%% `run' calls `f(Times)', which has `Locals' i64 locals and calls itself in
%% tail position until its argument is 0.
zeroing_module(Locals, Times) ->
    Run = <<16#41, (sleb(Times))/binary, 16#10, 1>>,
    F = <<16#20, 0, 16#45, 16#04, 16#40, 16#0F, 16#0B,
          16#20, 0, 16#41, 1, 16#6B, 16#12, 1>>,
    wasm_module([{[], []}, {[16#7F], []}], [],
                [{0, <<0>>, Run},
                 {1, <<1, (leb(Locals))/binary, 16#7E>>, F}],
                [{~"run", 0}]).

%% `run' calls `g(Depth)', which has `Locals' i64 locals and calls itself
%% until its argument is 0, `Depth' frames deep.
growth_module(Locals, Depth) ->
    Run = <<16#41, (sleb(Depth))/binary, 16#10, 1>>,
    G = <<16#20, 0, 16#04, 16#40,
            16#20, 0, 16#41, 1, 16#6B, 16#10, 1,
          16#0B>>,
    wasm_module([{[], []}, {[16#7F], []}], [],
                [{0, <<0>>, Run},
                 {1, <<1, (leb(Locals))/binary, 16#7E>>, G}],
                [{~"run", 0}]).

%%% -------------------------------------------------- the lowering's forms ---

%% An instruction on a memory other than the first is left to Erlang, even
%% when it looks like one the engine has: `{memory_fill, 1}' once lowered as
%% a lane instruction and filled the wrong memory.
other_memories_are_left_to_erlang(_Config) ->
    Wat = ~"(module (memory 1) (memory $b 1 2)
      (func $fill (param i32 i32 i32)
        (memory.fill $b (local.get 0) (local.get 1) (local.get 2)))
      (func $load (param i32) (result i32) (i32.load8_u $b (local.get 0)))
      (func $size (result i32) (memory.size $b))
      (func $grow (param i32) (result i32) (memory.grow $b (local.get 0)))
      (func (export \"fill\") (param i32 i32 i32) (result i32 i32)
        (call $fill (local.get 0) (local.get 1) (local.get 2))
        (call $load (i32.add (local.get 0) (i32.const 1)))
        (i32.load8_u (i32.add (local.get 0) (i32.const 1))))
      (func (export \"grow\") (param i32) (result i32 i32)
        (call $grow (local.get 0)) (call $size)))",
    {ok, N} = wasm:instantiate(load(Wat), #{}, #{execution => native}),
    {ok, _, #{reasons := Why}} = wasm_vm_lower:lower(N),
    ok = wasm:destroy(N),
    Reasons = [memory, memory_fill, memory_grow, memory_size],
    ?assertEqual(Reasons, lists:sort(maps:keys(Why)), Why),
    differ(Wat, fun no_imports/0,
           [{~"fill", [A, 255, 3], #{}} || A <- [0, 1, 65533, 65534]]
           ++ [{~"grow", [D], #{}} || D <- [0, 1, 2]],
           Reasons).



%% Every comparison, i32 and i64, through every way the lowering writes a
%% branch on it: on two registers, on a constant either side (one that fits
%% the immediate and one that does not), back to a loop, negated, as an
%% `if', with the value the label takes moved first, and as a conditional
%% return. Each answers which way it went.
fused_branches_match_the_interpreter(_Config) ->
    Calls = [{Name, [A, B], #{}}
             || {Ty, Vs} <- [{i32, i32_edges()}, {i64, i64_edges()}],
                C <- cmps(),
                Name <- [cmp_name(~"br", Ty, C), cmp_name(~"ret", Ty, C)],
                A <- Vs, B <- Vs]
        ++ [{~"eqz", [A, B], #{}} || A <- i32_edges(), B <- i64_edges()],
    differ(branches_wat(), fun no_imports/0, Calls).

%% Every operation that takes an immediate, with the constant on the right
%% and on the left, for constants that fit the immediate and some that do
%% not.
immediates_match_the_interpreter(_Config) ->
    differ(immediates_wat(), fun no_imports/0,
           [{<<"imm_", (atom_to_binary(Ty))/binary, "_",
               (atom_to_binary(Op))/binary>>, [A], #{}}
            || {Ty, Vs} <- [{i32, i32_edges()}, {i64, i64_edges()}],
               Op <- imm_ops(), A <- Vs]).

%% What reading a local in place and writing straight into one must get
%% right: a value read before the local changes, a swap through the stack,
%% several results that are locals in another order, a block and a branch
%% that take locals, a value kept across a call, a block and a loop, a
%% `local.tee' read back, and a constant written to a local.
locals_are_read_before_they_change(_Config) ->
    Wat = ~"(module
      (func $id (param i32) (result i32) (local.get 0))
      (func (export \"old\") (param i32) (result i32)
        (local.get 0) (local.set 0 (i32.const 9)) (local.get 0) (i32.sub))
      (func (export \"tee\") (param i32) (result i32)
        (i32.sub (local.get 0) (local.tee 0 (i32.const 5))))
      (func (export \"swap\") (param i32 i32) (result i32 i32)
        (local.get 0) (local.get 1) (local.set 0) (local.set 1)
        (local.get 0) (local.get 1))
      (func (export \"crossed\") (param i32 i32) (result i32 i32)
        (local.get 1) (local.get 0))
      (func (export \"block\") (param i32 i32) (result i32 i32)
        (block (result i32 i32) (br 0 (local.get 1) (local.get 0))))
      (func (export \"brif\") (param i32 i32) (result i32 i32)
        (block (result i32 i32)
          (br_if 0 (local.get 1) (local.get 0) (local.get 0))
          (local.set 0) (local.set 1) (local.get 0) (local.get 1)))
      (func (export \"call\") (param i32) (result i32)
        (local.get 0) (local.set 0 (call $id (i32.const 3))) (local.get 0)
        (i32.sub))
      (func (export \"inblock\") (param i32) (result i32)
        (local.get 0) (block (local.set 0 (i32.const 3))) (local.get 0)
        (i32.sub))
      (func (export \"inloop\") (param i32) (result i32)
        (local.get 0)
        (loop (local.set 0 (i32.sub (local.get 0) (i32.const 1)))
              (br_if 0 (i32.gt_s (local.get 0) (i32.const 0))))
        (local.get 0) (i32.add))
      (func (export \"chain\") (param i32) (result i32 i32 i32)
        (local i32 i32)
        (local.set 1 (local.tee 2 (i32.add (local.get 0) (i32.const 1))))
        (local.set 0 (i32.mul (local.get 1) (local.get 2)))
        (local.get 0) (local.get 1) (local.get 2))
      (func (export \"imm\") (param i32) (result i64 i32 f64)
        (local i64 f64)
        (local.set 1 (i64.const -5)) (local.set 0 (i32.const 0x7FFFFFFF))
        (local.set 2 (f64.const 2.5))
        (local.get 1) (local.get 0) (local.get 2))
      (func (export \"sel\") (param i32 i32) (result i32 i64)
        (select (local.get 0) (i32.const 44) (local.get 1))
        (select (i64.const 1) (i64.const 0x100000000) (local.get 0))))",
    Vs = [0, 1, -1, 7, 1000, -2147483648],
    differ(Wat, fun no_imports/0,
           [{F, [A], #{}} || F <- [~"old", ~"tee", ~"call", ~"inblock",
                                   ~"inloop", ~"chain", ~"imm"],
                             A <- Vs]
           ++ [{F, [A, B], #{}} || F <- [~"swap", ~"crossed", ~"block",
                                         ~"brif", ~"sel"],
                                   A <- Vs, B <- Vs]).

%% Every SIMD operation the engine runs, on lanes at their edges, through
%% memory and through locals, blocks and `select'; and the loads and stores
%% at the end of memory.
simd_matches_the_interpreter(_Config) ->
    rand:seed(exsss, {5, 7, 11}),
    W = [0, -1, 1, 16#7FFFFFFF80000000, 16#0000000180000001,
         -9223372036854775808, 16#0102030405060708
         | [rand_i64() || _ <- lists:seq(1, 4)]],
    Pairs = [{A, B} || A <- W, B <- lists:sublist(W, 5)],
    differ(simd_wat(), fun no_imports/0,
           [{atom_to_binary(Op), [A, B, C, D], #{}}
            || Op <- simd_bin_ops(), {A, B} <- Pairs,
               {C, D} <- [{B, A}, {A, A}]]
           ++ [{atom_to_binary(Op), [A, B, S], #{}}
               || Op <- simd_shift_ops(), {A, B} <- lists:sublist(Pairs, 10),
                  S <- [0, 1, 31, 32, 33, 63, 64, -1]]
           ++ [{F, [A, B], #{}} || F <- [~"lanes", ~"shuffle", ~"locals"],
                                   {A, B} <- Pairs]
           ++ [{~"splat", [X], #{}} || X <- W]
           ++ [{~"replace", [A, B, X], #{}}
               || {A, B} <- lists:sublist(Pairs, 8), X <- [0, -1, 7]]
           ++ [{~"loads", [Addr], #{}}
               || Addr <- [0, 3, 65520, 65527, 65528, 65529, 65532, 65533,
                           65536, -1]]
           ++ lists:append([[{~"store", [Addr], #{}}, {~"tail", [], #{}}]
                            || Addr <- [0, 65520, 65521, 65528, -16]])).

rand_i64() -> rand:uniform(1 bsl 64) - 1 - (1 bsl 63).

i32_edges() -> [0, 1, -1, 6, 7, 8, 2147483647, -2147483648].

i64_edges() ->
    [0, 1, -1, 6, 7, 8, 2147483647, -2147483648, 2147483648,
     9223372036854775807, -9223372036854775808].

cmps() -> [eq, ne, lt_s, lt_u, gt_s, gt_u, le_s, le_u, ge_s, ge_u].

imm_ops() ->
    [add, sub, mul, 'and', 'or', 'xor', shl, shr_s, shr_u, rotl, rotr
     | cmps()].

%% The constants a branch or an operation is written with: for i64, two
%% that do not fit a sign-extended i32.
consts(i32) -> [0, -1, 7, 2147483647, -2147483648];
consts(i64) -> [0, -1, 7, 2147483647, -2147483648, 2147483648,
                -9223372036854775808].

cmp_name(Kind, Ty, C) ->
    <<Kind/binary, "_", (atom_to_binary(Ty))/binary, "_",
      (atom_to_binary(C))/binary>>.

wat_op(Ty, Op) ->
    <<(atom_to_binary(Ty))/binary, ".", (atom_to_binary(Op))/binary>>.

wat_const(Ty, K) ->
    io_lib:format("(~s.const ~b)", [Ty, K]).

branches_wat() ->
    Fns = [branch_fns(Ty, C) || Ty <- [i32, i64], C <- cmps()],
    iolist_to_binary(
      ["(module ", Fns,
       "(func (export \"eqz\") (param i32 i64) (result i32 i32 i32 i32 i32)
          (local $c i32)
          (block (result i32)
            (drop (br_if 0 (i32.const 1) (i32.eqz (local.get 0))))
            (i32.const 0))
          (block (result i32)
            (drop (br_if 0 (i32.const 1) (i64.eqz (local.get 1))))
            (i32.const 0))
          (block $out
            (loop $l
              (local.set $c (i32.add (local.get $c) (i32.const 1)))
              (br_if $out (i32.ge_u (local.get $c) (i32.const 3)))
              (br_if $l (i32.eqz (local.get 0)))))
          (local.get $c)
          (local.set $c (i32.const 0))
          (block $out
            (loop $l
              (local.set $c (i32.add (local.get $c) (i32.const 1)))
              (br_if $out (i32.ge_u (local.get $c) (i32.const 3)))
              (br_if $l (i64.eqz (local.get 1)))))
          (local.get $c)
          (if (result i32) (i64.eqz (local.get 1))
            (then (i32.const 1)) (else (i32.const 0)))))"]).

%% One comparison: a function answering each way of branching on it, and
%% one returning on it.
branch_fns(Ty, C) ->
    Op = wat_op(Ty, C),
    Ks = consts(Ty),
    Fwd = fun(Cond) ->
                  ["(block (result i32) (drop (br_if 0 (i32.const 1) ", Cond,
                   ")) (i32.const 0))"]
          end,
    Back = fun(Cond) ->
                   ["(local.set $c (i32.const 0))
                     (block $out (loop $l
                       (local.set $c (i32.add (local.get $c) (i32.const 1)))
                       (br_if $out (i32.ge_u (local.get $c) (i32.const 3)))
                       (br_if $l ", Cond, ")))
                     (local.get $c)"]
           end,
    RegReg = ["(", Op, " (local.get 0) (local.get 1))"],
    Right = [["(", Op, " (local.get 0) ", wat_const(Ty, K), ")"] || K <- Ks],
    Left = [["(", Op, " ", wat_const(Ty, K), " (local.get 1))"] || K <- Ks],
    Conds = [RegReg | Right ++ Left],
    N = 2 * length(Conds) + 3,
    T = atom_to_binary(Ty),
    ["(func (export \"", cmp_name(~"br", Ty, C), "\") (param ", T, " ", T,
     ") (result", lists:duplicate(N, " i32"), ") (local $c i32)",
     [Fwd(Cond) || Cond <- Conds],
     [Back(Cond) || Cond <- Conds],
     Fwd(["(i32.eqz ", RegReg, ")"]),
     "(if (result i32) ", RegReg, " (then (i32.const 1)) (else (i32.const 0)))",
     "(block (result i32) (i32.const 5) (br_if 0 (i32.const 9) ", RegReg,
     ") (drop) (drop) (i32.const 0)))",
     "(func (export \"", cmp_name(~"ret", Ty, C), "\") (param ", T, " ", T,
     ") (result i32) (drop (br_if 0 (i32.const 42) ", RegReg,
     ")) (i32.const 7))"].

immediates_wat() ->
    Fns = [begin
               Name = <<"imm_", (atom_to_binary(Ty))/binary, "_",
                        (atom_to_binary(Op))/binary>>,
               Res = case lists:member(Op, cmps()) of
                         true -> ~"i32";
                         false -> atom_to_binary(Ty)
                     end,
               W = wat_op(Ty, Op),
               Ks = consts(Ty),
               ["(func (export \"", Name, "\") (param ", atom_to_binary(Ty),
                ") (result", lists:duplicate(2 * length(Ks), [" ", Res]), ")",
                [["(", W, " (local.get 0) ", wat_const(Ty, K), ")"]
                 || K <- Ks],
                [["(", W, " ", wat_const(Ty, K), " (local.get 0))"]
                 || K <- Ks],
                ")"]
           end || Ty <- [i32, i64], Op <- imm_ops()],
    iolist_to_binary(["(module ", Fns, ")"]).

simd_bin_ops() ->
    [i32x4_add, i32x4_sub, i32x4_mul, i32x4_eq, i32x4_ne, i32x4_lt_s,
     i32x4_lt_u, i32x4_gt_s, i32x4_ge_s, i32x4_ge_u, i64x2_add, i64x2_sub,
     i64x2_mul, v128_and, v128_or].

simd_shift_ops() ->
    [i32x4_shl, i32x4_shr_s, i32x4_shr_u, i64x2_shl, i64x2_shr_u].

simd_dotted(Op) ->
    [T, Rest] = string:split(atom_to_binary(Op), ~"_"),
    <<T/binary, ".", Rest/binary>>.

%% Two i64 locals into memory at `At' and `At + 8'.
v128_in(At, A, B) ->
    io_lib:format("(i64.store (i32.const ~b) (local.get ~b))"
                  "(i64.store (i32.const ~b) (local.get ~b))",
                  [At, A, At + 8, B]).

v128_out() -> "(i64.load (i32.const 32)) (i64.load (i32.const 40))".

simd_wat() ->
    Bins = [["(func (export \"", atom_to_binary(Op), "\")
               (param i64 i64 i64 i64) (result i64 i64)",
             v128_in(0, 0, 1), v128_in(16, 2, 3),
             "(v128.store (i32.const 32) (", simd_dotted(Op),
             " (v128.load (i32.const 0)) (v128.load (i32.const 16))))",
             v128_out(), ")"] || Op <- simd_bin_ops()],
    Shifts = [["(func (export \"", atom_to_binary(Op), "\")
                 (param i64 i64 i32) (result i64 i64)",
               v128_in(0, 0, 1),
               "(v128.store (i32.const 32) (", simd_dotted(Op),
               " (v128.load (i32.const 0)) (local.get 2)))",
               v128_out(), ")"] || Op <- simd_shift_ops()],
    iolist_to_binary(
      ["(module (memory 1) ", Bins, Shifts,
       "(func (export \"lanes\") (param i64 i64)
          (result i32 i32 i32 i32 i64 i64 i32 i32 i32 i32 i32 i32 i32 i32)
          (local $v v128)",
       v128_in(0, 0, 1),
       "(local.set $v (v128.load (i32.const 0)))
          (i32x4.extract_lane 0 (local.get $v))
          (i32x4.extract_lane 1 (local.get $v))
          (i32x4.extract_lane 2 (local.get $v))
          (i32x4.extract_lane 3 (local.get $v))
          (i64x2.extract_lane 0 (local.get $v))
          (i64x2.extract_lane 1 (local.get $v))",
       [io_lib:format("(i16x8.extract_lane_u ~b (local.get $v))", [L])
        || L <- lists:seq(0, 7)],
       ")
        (func (export \"shuffle\") (param i64 i64) (result i64 i64 i64 i64)",
       v128_in(0, 0, 1), v128_in(16, 1, 0),
       "(v128.store (i32.const 32)
            (i8x16.shuffle 15 14 13 12 11 10 9 8 7 6 5 4 3 2 1 0
              (v128.load (i32.const 0)) (v128.load (i32.const 16))))",
       v128_out(),
       "(v128.store (i32.const 32)
            (i8x16.shuffle 0 16 1 17 2 18 3 19 31 30 29 28 8 9 24 25
              (v128.load (i32.const 0)) (v128.load (i32.const 16))))",
       v128_out(), ")
        (func (export \"splat\") (param i64) (result i64 i64 i64 i64)
          (v128.store (i32.const 32) (i64x2.splat (local.get 0)))",
       v128_out(),
       "(v128.store (i32.const 32) (i32x4.splat (i32.wrap_i64 (local.get 0))))",
       v128_out(), ")
        (func (export \"replace\") (param i64 i64 i32)
          (result i64 i64 i64 i64 i64 i64 i64 i64)",
       v128_in(0, 0, 1),
       [io_lib:format("(v128.store (i32.const 32) (i32x4.replace_lane ~b
                         (v128.load (i32.const 0)) (local.get 2)))~s",
                      [L, v128_out()]) || L <- lists:seq(0, 3)],
       ")
        (func (export \"locals\") (param i64 i64) (result i64 i64 i64 i64)
          (local $a v128) (local $b v128)",
       v128_in(0, 0, 1),
       "(local.set $b (local.tee $a (v128.load (i32.const 0))))
          (local.set $a (i64x2.add (local.get $a) (local.get $b)))
          (v128.store (i32.const 32)
            (select (result v128) (local.get $a) (local.get $b)
              (i64.lt_s (local.get 0) (local.get 1))))",
       v128_out(),
       "(v128.store (i32.const 32)
            (block (result v128)
              (br_if 0 (local.get $b) (i64.eqz (local.get 0)))
              (drop) (local.get $a)))",
       v128_out(), ")
        (func (export \"loads\") (param i32) (result i64 i64 i64 i64 i64 i64)
          (i64.store (i32.const 0) (i64.const 0x8877665544332211))
          (i64.store (i32.const 65528) (i64.const 0x0102030405060708))
          (v128.store (i32.const 32) (v128.load8x8_u (local.get 0)))",
       v128_out(),
       "(v128.store (i32.const 32) (v128.load16x4_u (local.get 0)))",
       v128_out(),
       "(v128.store (i32.const 32) (v128.load32_splat (local.get 0)))",
       v128_out(), ")
        (func (export \"tail\") (result i64 i64)
          (i64.load (i32.const 65520)) (i64.load (i32.const 65528)))
        (func (export \"store\") (param i32) (result i64 i64)
          (v128.store (local.get 0) (v128.const i64x2 7 -8))
          (v128.store (i32.const 32) (v128.load (local.get 0)))",
       v128_out(), "))"]).

%%% ------------------------------------------------------------- hardening ---

%% A release and a resume of the same continuation, at once, from two
%% processes: one wins, the other is refused, and nothing is used after it
%% is freed. Under ThreadSanitizer a race on the continuation's state is a
%% report the NIF owns.
release_and_resume_race(_Config) ->
    Call = op(call), Ret = op(return),
    Bin = module([{0, 0, 0, 1, [Call, 1, 0, Ret]}, {0, 0, 0, 0, []}],
                 [], [], []),
    %% Function 1 external, so function 0 stops at its call and waits.
    Ws = [W || <<W:32/little>> <= Bin],
    {ok, Code} = wasm_mem_nif:vm_load(
                   words(lists:sublist(Ws, 16) ++ [1]
                         ++ lists:nthtail(17, Ws))),
    Outcomes = [race_once(Code) || _ <- lists:seq(1, 2000)],
    ct:pal("release, resume: ~p", [count(Outcomes)]),
    %% The release always lands; the resume ran first or found it gone.
    ?assertEqual([], [O || O <- Outcomes,
                           not lists:member(O, [[released, ran],
                                                [released, refused]])]).

%% Both meet at a barrier, so they run at once on two schedulers, then each
%% retries while the other holds the continuation.
race_once(Code) ->
    {call, Cont, 1, [], _, _, _} =
        wasm_mem_nif:vm_start(Code, none, 0, [], [], infinity, 0, 64),
    Bar = atomics:new(1, []),
    Self = self(),
    Ps = [spawn_link(fun() ->
                             atomics:add(Bar, 1, 1),
                             barrier(Bar),
                             Self ! {self(), F(Cont)}
                     end) || F <- [fun release/1, fun resume/1]],
    [receive {P, R} -> R end || P <- Ps].

barrier(Bar) ->
    case atomics:get(Bar, 1) >= 2 of
        true -> ok;
        false -> barrier(Bar)
    end.

release(Cont) ->
    case wasm_mem_nif:vm_release(Cont) of
        ok -> released;
        {error, busy} -> release(Cont)
    end.

resume(Cont) ->
    case wasm_mem_nif:vm_resume(Cont, [], [], infinity) of
        {done, [], _, _} -> ran;
        {error, released} -> refused;
        {error, busy} -> resume(Cont)
    end.

count(Xs) ->
    lists:foldl(fun(X, M) -> maps:update_with(X, fun(V) -> V + 1 end, 1, M)
                end, #{}, Xs).

%% Bytecode handed in a sub-binary whose bytes start at an odd address: the
%% loader reads it a word at a time without assuming alignment.
an_unaligned_binary_loads(_Config) ->
    Bin = bytecode(arith_wat(), other_table()),
    <<_:8, Odd/binary>> = <<0, Bin/binary>>,
    ?assertMatch({ok, _}, wasm_mem_nif:vm_load(Odd)).

%% A fuel budget past 64 bits and a depth limit past 32 run as the
%% interpreter runs them; a call that only recurses stops at the engine's
%% own bound on its frames, as a stack overflow.
large_budgets_are_clamped(_Config) ->
    differ(fuel_wat(), fun host_echo/0,
           [{~"run", [20], #{fuel => F}}
            || F <- [1 bsl 70, (1 bsl 63) - 1, 1 bsl 63]], [host]),
    {ok, I} = wasm:instantiate(load(~"(module (func $f (export \"f\")
                                         (call $f)))"),
                               #{}, #{execution => native}),
    ?assertMatch({error, #{kind := call_stack_exhausted}},
                 wasm:call(I, ~"f", [], #{max_depth => 1 bsl 40})),
    ok = wasm:destroy(I).

%% memory.fill and memory.copy of nothing, on a memory of no pages, in
%% bounds and one past them.
empty_bulk_operations_on_an_empty_memory(_Config) ->
    Wat = ~"(module (memory 0 0)
      (func (export \"f\") (param i32 i32)
        (memory.fill (local.get 0) (i32.const 7) (i32.const 0))
        (memory.copy (local.get 0) (local.get 1) (i32.const 0))))",
    differ(Wat, fun no_imports/0,
           [{~"f", [D, S], #{}} || D <- [0, 1], S <- [0, 1]]).

%% A code object built for a module that left the cache meanwhile is not
%% kept: nothing else would ever drop it.
an_evicted_module_keeps_no_code_object(_Config) ->
    Id = {sha256, crypto:strong_rand_bytes(32)},
    ?assertEqual({error, not_resident},
                 wasm_module_cache:vm_code_publish(Id, {put, entry, 100})),
    ?assertEqual(none, wasm_store:vm_code(Id)),
    ?assertEqual(0, wasm_store:vm_code_bytes(Id)).

%% Four modules that fill the cache's byte budget exactly: the engine's code
%% objects do not fit, so each call runs interpreted, answers the same, and
%% the cache stays inside its budget. Once one module is unloaded there is
%% room, and the next call runs in the engine.
code_objects_stay_inside_the_cache_budget(_Config) ->
    Wats = [<<"(module (func (export \"f\") (result i32) (i32.const ",
              (integer_to_binary(K))/binary, ")))">>
            || K <- [erlang:unique_integer([positive])
                     || _ <- lists:seq(1, 4)]],
    ok = restart_cache(),
    Hs0 = [load(W) || W <- Wats],
    #{bytes := Total, vm_code_bytes := 0} = wasm_module_cache:stats(),
    _ = [ok = wasm:unload(H) || H <- Hs0],
    ok = application:set_env(wasm, max_resident_module_bytes, Total),
    try
        ok = restart_cache(),
        Hs = [load(W) || W <- Wats],
        Calls = [begin
                     {ok, I} = wasm:instantiate(H, #{},
                                                #{execution => native}),
                     {R, Runs} = engine_runs(fun() ->
                                                     wasm:call(I, ~"f", [])
                                             end),
                     {R, Runs, I}
                 end || H <- Hs],
        #{bytes := Bytes, max_resident_bytes := Max} =
            wasm_module_cache:stats(),
        ct:pal("budget ~b, resident ~b, calls ~p",
               [Max, Bytes, [{R, N} || {R, N, _} <- Calls]]),
        ?assert(Bytes =< Max, {over_budget, Bytes, Max}),
        _ = [?assertMatch({{ok, [_]}, 0}, {R, N}) || {R, N, _} <- Calls],
        [H1 | _] = Hs,
        [{_, _, I1}, {_, _, I2} | _] = Calls,
        ok = wasm:destroy(I1),
        ok = wasm:unload(H1),
        {{ok, [_]}, Runs2} = engine_runs(fun() -> wasm:call(I2, ~"f", []) end),
        ?assert(Runs2 >= 1, no_room_after_an_unload),
        #{bytes := Bytes2} = wasm_module_cache:stats(),
        ?assert(Bytes2 =< Max, {over_budget, Bytes2, Max})
    after
        application:unset_env(wasm, max_resident_module_bytes),
        ok = restart_cache()
    end.

restart_cache() ->
    Old = whereis(wasm_module_cache),
    exit(Old, kill),
    wait_for_restart(Old, 2000).

wait_for_restart(_Old, Ms) when Ms =< 0 -> ct:fail(no_restart);
wait_for_restart(Old, Ms) ->
    case whereis(wasm_module_cache) of
        New when is_pid(New), New =/= Old -> _ = sys:get_state(New), ok;
        _ -> timer:sleep(20), wait_for_restart(Old, Ms - 20)
    end.

%% Tail calls to a function with more parameters and a larger frame, and to
%% one with none, as the interpreter runs them.
tail_calls_change_arity(_Config) ->
    Wat = ~"(module
      (func $three (param i32 i32 i32) (result i32)
        (local i64 i64 i64 i64 i64 i64)
        (return_call $none_then (i32.add (local.get 0)
                       (i32.mul (local.get 1) (local.get 2)))))
      (func $none_then (param i32) (result i32)
        (if (result i32) (i32.gt_s (local.get 0) (i32.const 1000))
          (then (return_call $none))
          (else (local.get 0))))
      (func $none (result i32) (i32.const -1))
      (func (export \"f\") (param i32) (result i32)
        (return_call $three (local.get 0) (i32.add (local.get 0) (i32.const 1))
                     (i32.const 9))))",
    differ(Wat, fun no_imports/0,
           [{~"f", [X], #{}} || X <- [0, 1, 7, 99, 100, 5000, -3]]).

%%% ------------------------------------------------------------- bytecode ---

-define(MAGIC, 16#314D5657).

words(Ws) -> << <<W:32/little>> || W <- Ws >>.

op(Name) ->
    Names = [N || {N, _} <- wasm_vm_lower:ops()],
    {I, _} = lists:keyfind(Name, 2, lists:enumerate(0, Names)),
    I.

%% A module of one native function: header, then the code.
one(NP, NR, NL, Frame, Code) ->
    module([{NP, NR, NL, Frame, Code}], [], [], []).

%% A module as the loader reads it: functions as {NP, NR, NL, Frame, Code},
%% types as {NP, NR, Canon}, views as {First, Len}, then the slots.
module(Funcs, Types, Views, Slots) ->
    {Heads, Codes, _} =
        lists:foldl(fun({NP, NR, NL, Frame, Code}, {Hs, Cs, Off}) ->
                            {[Hs, 0, NP, NR, NL, Frame, Off, length(Code), 0],
                             [Cs | Code], Off + length(Code)}
                    end, {[], [], 0}, Funcs),
    Code = lists:flatten(Codes),
    words(lists:flatten(
            [?MAGIC, wasm_mem_nif:vm_abi(), length(Funcs), 0, length(Types),
             length(Views),
             length(Slots), length(Code), Heads,
             [[P, R, C] || {P, R, C} <- Types],
             [[O, L] || {O, L} <- Views], Slots, Code])).

%% The bytecode with the code offset of function F set to Off.
words_with_offset(Bin, F, Off) ->
    Ws = [W || <<W:32/little>> <= Bin],
    I = 8 + 8 * (F - 1) + 5,
    words(lists:sublist(Ws, I) ++ [Off] ++ lists:nthtail(I + 1, Ws)).

malformed_bytecode_is_refused(_Config) ->
    Ret = op(return), Br = op(br), Mov = op(mov), Call = op(call),
    BrBack = op(br_back), Table = op(br_table), CallI = op(call_indirect),
    Tail = op(return_call), TailI = op(return_call_indirect),
    VConst = op(v128_const), BrLt = op(br_i32_lt_s), Poll = op(poll),
    Unless = op(br_unless),
    Movs = fun(N) -> lists:append(lists:duplicate(N, [Mov, 0, 0])) end,
    BrLtBack = op(br_i32_lt_s_i_back), UnlessBack = op(br_unless_back),
    NoView = 16#FFFFFFFF,
    Cases =
        [{magic, <<0:256>>},
         {truncated_header, words([?MAGIC, wasm_mem_nif:vm_abi(), 1])},
         {length, <<(one(0, 0, 0, 1, [Ret]))/binary, 0:32>>},
         {opcode, one(0, 0, 0, 1, [10000])},
         {register, one(0, 0, 0, 1, [Mov, 0, 1, Ret])},
         {truncated, one(0, 0, 0, 1, [Mov, 0])},
         {target, one(0, 0, 0, 1, [Br, 99, Ret])},
         {mid_instruction, one(0, 0, 0, 2, [Br, 4, Mov, 0, 1, Ret])},
         {backward_forward_branch, one(0, 0, 0, 1, [Ret, Br, 0])},
         {forward_back_edge, one(0, 0, 0, 1, [BrBack, 3, 1, Ret])},
         {zero_weight, one(0, 0, 0, 1, [BrBack, 0, 0])},
         {register_pair, one(0, 0, 0, 2, [VConst, 1, 0, 0, 0, 0, Ret])},
         {fused_forward_backward, one(0, 0, 0, 1, [Ret, BrLt, 0, 0, 0])},
         {fused_back_edge_forward,
          one(0, 0, 0, 1, [BrLtBack, 0, 7, 5, 1, Ret])},
         {fused_zero_weight, one(0, 0, 0, 1, [BrLtBack, 0, 7, 0, 0, Ret])},
         {unless_zero_weight, one(0, 0, 0, 1, [UnlessBack, 0, 0, 0, Ret])},
         %% 4,098 words with nowhere the clock is read, one past the limit.
         {too_far_between_checkpoints, one(0, 0, 0, 1, Movs(1366) ++ [Ret])},
         %% A POLL halfway, and a branch around it: the path that takes
         %% the branch never reads the clock.
         {a_branch_around_the_poll,
          one(0, 0, 0, 1, Movs(1000) ++ [Unless, 0, 3004, Poll]
                          ++ Movs(400) ++ [Ret])},
         {overlapping_spans,
          words_with_offset(module([{0, 0, 0, 1, [Ret]}, {0, 0, 0, 1, [Ret]}],
                                   [], [], []), 2, 0)},
         {function, one(0, 0, 0, 1, [Call, 7, 0, Ret])},
         {call_frame, module([{0, 0, 0, 1, [Call, 1, 1, Ret]},
                              {1, 0, 1, 1, [Ret]}], [], [], [])},
         {call_base, one(0, 0, 0, 1, [Call, 0, 2, Ret])},
         {falls_off, one(0, 0, 0, 2, [Mov, 0, 1])},
         {locals, one(2, 0, 1, 4, [Ret])},
         {table_truncated, one(0, 0, 0, 1, [Table, 0, 99, 4, Ret])},
         {table_count_wraps, one(0, 0, 0, 1, [Table, 0, 16#FFFFFFFF, 4, Ret])},
         {table_backward, one(0, 0, 0, 1, [Ret, Table, 0, 0, 0])},
         {table_mid_instruction,
          one(0, 0, 0, 2, [Table, 0, 0, 5, Mov, 0, 1, Ret])},
         {type, module([{0, 0, 0, 2, [CallI, 0, 5, 0, NoView, 0, Ret]}],
                       [], [], [])},
         {view, module([{0, 0, 0, 2, [CallI, 0, 0, 0, 3, 0, Ret]}],
                       [{0, 0, 0}], [], [])},
         {indirect_frame, module([{0, 0, 0, 2, [CallI, 0, 0, 0, NoView, 1,
                                                Ret]}],
                                 [{4, 0, 0}], [], [])},
         {slot, module([{0, 0, 0, 1, [Ret]}], [], [{0, 1}], [7])},
         {view_past_slots, module([{0, 0, 0, 1, [Ret]}], [], [{0, 5}], [0])},
         {tail_results, module([{0, 0, 0, 1, [Tail, 1, 0]},
                                {0, 1, 0, 1, [Ret]}], [], [], [])},
         {tail_indirect_results,
          module([{0, 0, 0, 2, [TailI, 0, 0, 0, NoView, 0]}],
                 [{0, 1, 0}], [], [])}],
    _ = [?assertMatch({error, {bad_bytecode, _, _, _}},
                      wasm_mem_nif:vm_load(B), Name)
         || {Name, B} <- Cases],
    _ = [?assertMatch({error, {bad_bytecode, 0, _,
                               "too far between checkpoints"}},
                      wasm_mem_nif:vm_load(proplists:get_value(Name, Cases)),
                      Name)
         || Name <- [too_far_between_checkpoints, a_branch_around_the_poll]],
    %% And good ones load.
    ?assertMatch({ok, _}, wasm_mem_nif:vm_load(one(0, 0, 0, 0, [Ret]))),
    ?assertMatch({ok, _}, wasm_mem_nif:vm_load(
                            one(0, 0, 0, 1, Movs(1000) ++ [Poll]
                                            ++ Movs(1000) ++ [Ret]))),
    ?assertMatch({ok, _}, wasm_mem_nif:vm_load(
                            module([{0, 0, 0, 2, [Table, 0, 1, 5, 6, Ret, Ret]},
                                    {0, 0, 0, 1, [CallI, 0, 0, 0, 0, 0, Ret]}],
                                   [{0, 0, 0}], [{0, 1}], [0]))).

%% Valid bytecode from real modules, one word changed at a time: the loader
%% refuses it or it runs to a value, a trap or an exit, with fuel so a loop
%% ends. Ten thousand of them, and the node is still here.
mutated_bytecode_never_crashes(_Config) ->
    rand:seed(exsss, {7, 11, 13}),
    Count = list_to_integer(os:getenv("WASM_VM_MUTANTS", "10000")),
    T = other_table(),
    Bins = [bytecode(W, T) || W <- [arith_wat(), fuel_wat(), rec_wat(),
                                    host_rec_wat(), floats_wat(), conv_wat(),
                                    tables_wat(), branches_wat(),
                                    simd_wat()]],
    {ok, Mem} = wasm_mem_nif:new(65536, 131072),
    Tally = lists:foldl(
              fun(_, Acc) ->
                      Bin = lists:nth(rand:uniform(length(Bins)), Bins),
                      Out = try_mutant(mutate(Bin), Mem),
                      maps:update_with(Out, fun(V) -> V + 1 end, 1, Acc)
              end, #{}, lists:seq(1, Count)),
    ct:pal("~b mutants: ~p", [Count, Tally]),
    ?assert(maps:get(refused, Tally, 0) > 0),
    ?assert(maps:get(ran, Tally, 0) > 0).

bytecode(Wat, T) ->
    M = load(Wat),
    Echo = fun(_, [X]) -> {ok, [X]} end,
    {ok, I} = wasm:instantiate(M, #{{~"env", ~"h"} => Echo,
                                    {~"env", ~"back"} => Echo,
                                    {~"env", ~"t"} => T},
                               #{execution => native}),
    {ok, Bin, _} = wasm_vm_lower:lower(I),
    ok = wasm:destroy(I),
    Bin.

mutate(Bin) ->
    N = byte_size(Bin) div 4,
    At = case rand:uniform(10) of
             1 -> rand:uniform(8) - 1;            % the module header
             _ -> 7 + rand:uniform(N - 8)          % everything after it
         end,
    V = case rand:uniform(6) of
            1 -> 0;
            2 -> 16#FFFFFFFF;
            3 -> rand:uniform(8) - 1;
            4 -> rand:uniform(200);
            5 -> rand:uniform(16#10000);
            6 -> rand:uniform(16#FFFFFFFF)
        end,
    <<Pre:(At * 4)/binary, _:32, Post/binary>> = Bin,
    <<Pre/binary, V:32/little, Post/binary>>.

%% Every function the loader accepted, run with arguments, globals and fuel
%% it can take: an accepted header is a checked one, so its counts are sane.
try_mutant(Bin, Mem) ->
    case wasm_mem_nif:vm_load(Bin) of
        {error, {bad_bytecode, _, _, _}} -> refused;
        {ok, Code} ->
            <<_:32, _:32, NF:32/little, NG:32/little, _:16/binary,
              Heads/binary>> = Bin,
            Hs = [H || <<H:32/binary>> <= binary:part(Heads, 0, NF * 32)],
            Fs = [{F, NP} || {F, <<0:32, NP:32/little, _:24/binary>>}
                                 <- lists:enumerate(0, Hs)],
            _ = [run_mutant(Code, Mem, F, NP, NG) || {F, NP} <- Fs],
            ran
    end.

run_mutant(Code, Mem, F, NP, NG) ->
    R = wasm_mem_nif:vm_start(Code, Mem, F, lists:duplicate(NP, 3),
                              lists:duplicate(NG, 0), 2000, 0, 32),
    finish_mutant(R).

%% Any exit to Erlang is left unanswered and its continuation released.
finish_mutant({done, _, _, _}) -> ok;
finish_mutant({trap, _, _, _, _}) -> ok;
finish_mutant({error, _}) -> ok;
finish_mutant(Exit) when is_reference(element(2, Exit)) ->
    ok = wasm_mem_nif:vm_release(element(2, Exit)).
