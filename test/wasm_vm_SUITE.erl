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
-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").
-include_lib("wasm/include/wasm_memory.hrl").

-export([all/0, init_per_suite/1, end_per_suite/1]).
-export([ops_table_is_the_engines/1,
         the_default_never_enters_the_engine/1,
         execution_is_refused_where_it_cannot_run/1,
         the_engine_replaces_the_compiled_tier/1,
         an_image_is_not_restored_into_a_native_instance/1,
         arithmetic_matches_the_interpreter/1,
         traps_match_the_interpreter/1,
         globals_match_the_interpreter/1,
         fuel_runs_out_where_the_interpreter_runs_out/1,
         depth_runs_out_where_the_interpreter_runs_out/1,
         depth_through_a_host_runs_out_where_the_interpreter_runs_out/1,
         a_host_calling_back_in_nests_engines/1,
         a_memory_retired_during_a_call_traps/1,
         a_runaway_loop_yields_and_dies_promptly/1,
         malformed_bytecode_is_refused/1,
         mutated_bytecode_never_crashes/1]).
-export([preempt/0]).

all() ->
    [ops_table_is_the_engines,
     the_default_never_enters_the_engine,
     execution_is_refused_where_it_cannot_run,
     the_engine_replaces_the_compiled_tier,
     an_image_is_not_restored_into_a_native_instance,
     arithmetic_matches_the_interpreter,
     traps_match_the_interpreter,
     globals_match_the_interpreter,
     fuel_runs_out_where_the_interpreter_runs_out,
     depth_runs_out_where_the_interpreter_runs_out,
     depth_through_a_host_runs_out_where_the_interpreter_runs_out,
     a_host_calling_back_in_nests_engines,
     a_memory_retired_during_a_call_traps,
     a_runaway_loop_yields_and_dies_promptly,
     malformed_bytecode_is_refused,
     mutated_bytecode_never_crashes].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(wasm),
    case wasm_vm:available() of
        true -> Config;
        false -> {skip, "the native engine is not built on this node"}
    end.

end_per_suite(_Config) ->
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

%% The same calls on a default instance and a native one, answers compared.
%% A default instance on a native memory, so both read the same kind of
%% memory and only the execution differs.
differ(Wat, Imports, Calls) ->
    M = load(Wat),
    {ok, D} = wasm:instantiate(M, Imports(),
                               #{memory_opts => #{0 => #{kind => native}}}),
    {ok, N} = wasm:instantiate(M, Imports(), #{execution => native}),
    _ = [begin
             put(inst, D),
             Want = wasm:call(D, F, Args, Opts),
             put(inst, N),
             {Got, Runs} = engine_runs(fun() -> wasm:call(N, F, Args, Opts) end),
             ?assertEqual(comparable(Want), comparable(Got), {F, Args, Opts}),
             ?assert(Runs >= 1, {not_in_engine, F, Args})
         end || {F, Args, Opts} <- Calls],
    ok = wasm:destroy(D),
    ok = wasm:destroy(N).

no_imports() -> #{}.

%% An error as both sides must agree on it: everything but the Erlang
%% stacktrace of a host function that raised, which names the frames of
%% whichever tier called it.
comparable({error, E}) -> {error, strip(E)};
comparable(R) -> R.

strip(#{} = M) -> maps:map(fun(_, V) -> strip(V) end, maps:remove(stacktrace, M));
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
    Imp = load(~"(module (import \"env\" \"m\" (memory 1)) (func (export \"f\")))"),
    {ok, Mem} = wasm_memory:new(1, 2, #{}),
    ?assertMatch({error, #{class := invalid, kind := native_execution,
                           ctx := #{reason := imported_memory}}},
                 wasm:instantiate(Imp, #{{~"env", ~"m"} => Mem},
                                  #{execution => native})),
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

%% Capture works as it always did; a restore that asks to run natively is
%% refused by name in this stage, and the same image restores without it.
an_image_is_not_restored_into_a_native_instance(_Config) ->
    M = load(arith_wat()),
    {ok, Init} = wasm:instantiate(M, #{}, #{snapshotable => true}),
    {ok, [3]} = wasm:call(Init, ~"add", [1, 2]),
    {ok, Image} = wasm:snapshot(Init),
    ok = wasm:destroy(Init),
    ?assertMatch({error, #{class := invalid, kind := native_execution,
                           ctx := #{reason := snapshot_restore}}},
                 wasm:restore(Image, #{}, #{execution => native})),
    {ok, R} = wasm:restore(Image, #{}, #{}),
    ?assertEqual({ok, [5]}, wasm:call(R, ~"add", [2, 3])),
    ok = wasm:destroy(R).

arith_wat() ->
    ~"(module (memory 1)
      (func (export \"add\") (param i32 i32) (result i32) (i32.add (local.get 0) (local.get 1)))
      (func (export \"i32\") (param i32 i32) (result i32 i32 i32 i32 i32 i32 i32 i32 i32 i32)
        (i32.shl (local.get 0) (local.get 1)) (i32.shr_s (local.get 0) (local.get 1))
        (i32.shr_u (local.get 0) (local.get 1)) (i32.rotl (local.get 0) (local.get 1))
        (i32.rotr (local.get 0) (local.get 1)) (i32.clz (local.get 0))
        (i32.ctz (local.get 0)) (i32.popcnt (local.get 0))
        (i32.lt_s (local.get 0) (local.get 1)) (i32.lt_u (local.get 0) (local.get 1)))
      (func (export \"i64\") (param i64 i64) (result i64 i64 i64 i64 i64 i64 i32 i32 i64 i64)
        (i64.mul (local.get 0) (local.get 1)) (i64.shr_s (local.get 0) (local.get 1))
        (i64.rotl (local.get 0) (local.get 1)) (i64.clz (local.get 0))
        (i64.ctz (local.get 0)) (i64.popcnt (local.get 0))
        (i64.ge_s (local.get 0) (local.get 1)) (i64.ge_u (local.get 0) (local.get 1))
        (i64.div_u (local.get 0) (i64.const 7)) (i64.rem_s (local.get 0) (i64.const -7)))
      (func (export \"ext\") (param i64) (result i32 i64 i64 i32 i32 i64 i64 i64)
        (i32.wrap_i64 (local.get 0)) (i64.extend_i32_s (i32.wrap_i64 (local.get 0)))
        (i64.extend_i32_u (i32.wrap_i64 (local.get 0)))
        (i32.extend8_s (i32.wrap_i64 (local.get 0))) (i32.extend16_s (i32.wrap_i64 (local.get 0)))
        (i64.extend8_s (local.get 0)) (i64.extend16_s (local.get 0)) (i64.extend32_s (local.get 0)))
      (func (export \"mem\") (param i32 i64) (result i64 i32 i32 i64 i64 i32)
        (i64.store (local.get 0) (local.get 1))
        (i64.load (local.get 0)) (i32.load8_s (local.get 0)) (i32.load16_u offset=1 (local.get 0))
        (i64.load32_s (local.get 0)) (i64.load8_u offset=7 (local.get 0)) (memory.size))
      (func (export \"ctl\") (param i32) (result i32)
        (block $b (result i32)
          (if (result i32) (local.get 0)
            (then (drop (br_if $b (i32.const 10) (i32.eq (local.get 0) (i32.const 3))))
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
      (func (export \"div_s\") (param i32 i32) (result i32) (i32.div_s (local.get 0) (local.get 1)))
      (func (export \"div_u\") (param i32 i32) (result i32) (i32.div_u (local.get 0) (local.get 1)))
      (func (export \"rem_s\") (param i32 i32) (result i32) (i32.rem_s (local.get 0) (local.get 1)))
      (func (export \"div_s64\") (param i64 i64) (result i64) (i64.div_s (local.get 0) (local.get 1)))
      (func (export \"rem_s64\") (param i64 i64) (result i64) (i64.rem_s (local.get 0) (local.get 1)))
      (func (export \"rem_u64\") (param i64 i64) (result i64) (i64.rem_u (local.get 0) (local.get 1)))
      (func (export \"ld\") (param i32) (result i32) (i32.load (local.get 0)))
      (func (export \"ld_far\") (param i32) (result i64) (i64.load offset=4294967295 (local.get 0)))
      (func (export \"st8\") (param i32) (i32.store8 (local.get 0) (i32.const 1)))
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
        (global.set $slot (i64.const 77)) (global.set $cell (i32.const 55)) unreachable)
      (func (export \"read\") (result i64 i32) (global.get $slot) (global.get $cell)))",
    differ(Wat, fun no_imports/0,
           [{~"bump", [3], #{}}, {~"bump", [-10], #{}},
            {~"bump_then_trap", [], #{}}, {~"read", [], #{}}]).

fuel_wat() ->
    ~"(module
      (import \"env\" \"h\" (func $h (param i32) (result i32)))
      (memory 1)
      (func $sq (param i32) (result i32) (i32.mul (local.get 0) (local.get 0)))
      (func $fl (param i32) (result i32) (i32.trunc_f64_s (f64.convert_i32_s (local.get 0))))
      (func (export \"run\") (param $n i32) (result i32) (local $i i32) (local $a i32)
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
            || F <- lists:seq(Least - 25, Least + 3)]).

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
          (else (i32.add (i32.const 1) (call $r (i32.sub (local.get 0) (i32.const 1))))))))".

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
          (else (i32.add (i32.const 1) (call $back (i32.sub (local.get 0) (i32.const 1))))))))".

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
          (else (local.set $r (i32.add (call $h (i32.sub (local.get 0) (i32.const 1)))
                                       (i32.load (i32.mul (local.get 0) (i32.const 4)))))))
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
                           {~"f", [2], #{}}, {~"g", [], #{}}]),
    differ(Wat, Host(trap), [{~"f", [3], #{}}, {~"g", [], #{}}]),
    differ(Wat, Host(raise), [{~"f", [3], #{}}, {~"g", [], #{}}]).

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
                                      {ok, Mem} = wasm:extern(get(inst), ~"mem"),
                                      Nif = element(?MEM_NIF, Mem),
                                      R = wasm_mem_nif:retire(Nif),
                                      _ = Release andalso R =:= remap andalso
                                          wasm_mem_nif:finish_release(Nif),
                                      {ok, []}
                              end}
                end, [{~"f", [], #{}}])
         || Release <- [false, true]],
    ok.

%%% ----------------------------------------------------------- preemption ---

%% On a node with one scheduler, a guest in an endless loop leaves another
%% process running, and dies promptly when killed. The gate is the RFC's:
%% `exit(Pid, kill)' to `DOWN' under 1 ms at p99, and no gap over 2 ms in a
%% process that only wants to run. For context, the same measures with a
%% busy Erlang loop and an idle process in the guest's place, and how late a
%% killer that asked to wake at a time wakes behind each.
a_runaway_loop_yields_and_dies_promptly(_Config) ->
    Paths = lists:append([["-pa", P] || P <- code:get_path()]),
    {ok, Peer, _} = peer:start_link(#{connection => standard_io,
                                      args => ["+S", "1:1" | Paths]}),
    try
        R = peer:call(Peer, ?MODULE, preempt, [], 180000),
        _ = [ct:pal("~p: ticker gap max ~b us, p99 ~b us; exit to DOWN p50 ~b us, "
                    "p99 ~b us; woke late p50 ~b us, p99 ~b us; load ~s",
                    [V, G, p(99, Gs), p(50, K), p(99, K), p(50, L), p(99, L),
                     os:cmd("sysctl -n vm.loadavg 2>/dev/null")])
             || {V, #{gap := G, gaps := Gs, kill := K, late := L}}
                    <- maps:to_list(R),
                V =/= runs],
        #{engine := #{gap := Gap, kill := Kills}, runs := Runs} = R,
        ?assert(Runs >= length(Kills)),
        ?assert(Gap =< 2000, {max_gap_us, Gap}),
        ?assert(p(99, Kills) < 1000, {kill_p99_us, p(99, Kills)})
    after
        peer:stop(Peer)
    end.

p(Pct, Xs) ->
    S = lists:sort(Xs),
    lists:nth(max(1, (length(S) * Pct) div 100), S).

-define(SPIN, ~"(module (memory 1) (func (export \"spin\") (loop $l (br $l))))").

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

%%% ------------------------------------------------------------- bytecode ---

-define(MAGIC, 16#314D5657).

words(Ws) -> << <<W:32/little>> || W <- Ws >>.

op(Name) ->
    {I, _} = lists:keyfind(Name, 2, lists:enumerate(0, [N || {N, _} <- wasm_vm_lower:ops()])),
    I.

%% A module of one native function: header, then the code.
one(NP, NR, NL, Frame, Code) ->
    words([?MAGIC, 1, 1, 0, length(Code), 0, NP, NR, NL, Frame, 0,
           length(Code) | Code]).

malformed_bytecode_is_refused(_Config) ->
    Ret = op(return), Br = op(br), Mov = op(mov), Call = op(call),
    BrBack = op(br_back),
    Cases =
        [{magic, <<0:160>>},
         {truncated_header, words([?MAGIC, 1, 1])},
         {length, <<(one(0, 0, 0, 1, [Ret]))/binary, 0:32>>},
         {opcode, one(0, 0, 0, 1, [10000])},
         {register, one(0, 0, 0, 1, [Mov, 0, 1, Ret])},
         {truncated, one(0, 0, 0, 1, [Mov, 0])},
         {target, one(0, 0, 0, 1, [Br, 99, Ret])},
         {mid_instruction, one(0, 0, 0, 2, [Br, 4, Mov, 0, 1, Ret])},
         {backward_forward_branch, one(0, 0, 0, 1, [Ret, Br, 0])},
         {forward_back_edge, one(0, 0, 0, 1, [BrBack, 3, 1, Ret])},
         {zero_weight, one(0, 0, 0, 1, [BrBack, 0, 0])},
         {function, one(0, 0, 0, 1, [Call, 7, 0, Ret])},
         {call_frame, one(0, 0, 0, 1, [Call, 0, 1, Ret])},
         {falls_off, one(0, 0, 0, 2, [Mov, 0, 1])},
         {locals, one(2, 0, 1, 4, [Ret])}],
    _ = [?assertMatch({error, {bad_bytecode, _, _, _}},
                      wasm_mem_nif:vm_load(B), Name)
         || {Name, B} <- Cases],
    %% And a good one loads.
    ?assertMatch({ok, _}, wasm_mem_nif:vm_load(one(0, 0, 0, 0, [Ret]))).

%% Valid bytecode from real modules, one word changed at a time: the loader
%% refuses it or it runs to a value, a trap or an exit, with fuel so a loop
%% ends. Ten thousand of them, and the node is still here.
mutated_bytecode_never_crashes(_Config) ->
    rand:seed(exsss, {7, 11, 13}),
    Bins = [bytecode(W) || W <- [arith_wat(), fuel_wat(), rec_wat(),
                                 host_rec_wat()]],
    {ok, Mem} = wasm_mem_nif:new(65536, 131072),
    Tally = lists:foldl(
              fun(_, Acc) ->
                      Bin = lists:nth(rand:uniform(length(Bins)), Bins),
                      Out = try_mutant(mutate(Bin), Mem),
                      maps:update_with(Out, fun(V) -> V + 1 end, 1, Acc)
              end, #{}, lists:seq(1, 10000)),
    ct:pal("10,000 mutants: ~p", [Tally]),
    ?assert(maps:get(refused, Tally, 0) > 0),
    ?assert(maps:get(ran, Tally, 0) > 0).

bytecode(Wat) ->
    M = load(Wat),
    {ok, I} = wasm:instantiate(M, #{{~"env", ~"h"} => fun(_, [X]) -> {ok, [X]} end,
                                    {~"env", ~"back"} => fun(_, [X]) -> {ok, [X]} end},
                               #{execution => native}),
    {ok, Bin, _} = wasm_vm_lower:lower(I),
    ok = wasm:destroy(I),
    Bin.

mutate(Bin) ->
    N = byte_size(Bin) div 4,
    At = case rand:uniform(10) of
             1 -> rand:uniform(5) - 1;            % the module header
             _ -> 4 + rand:uniform(N - 5)          % function headers and code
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

try_mutant(Bin, Mem) ->
    case wasm_mem_nif:vm_load(Bin) of
        {error, {bad_bytecode, _, _, _}} -> refused;
        {ok, Code} ->
            <<_:32, _:32, NF:32/little, NG:32/little, _:32, Heads/binary>> = Bin,
            Fs = [{F, NP} || {F, <<0:32, NP:32/little, _:20/binary>>}
                                 <- lists:enumerate(0, [H || <<H:28/binary>>
                                                                <= binary:part(Heads, 0, NF * 28)])],
            _ = [run_mutant(Code, Mem, F, NP, NG) || {F, NP} <- Fs],
            ran
    end.

run_mutant(Code, Mem, F, NP, NG) ->
    R = wasm_mem_nif:vm_start(Code, Mem, F, lists:duplicate(NP, 3),
                              lists:duplicate(NG, 0), 2000, 0, 32),
    finish_mutant(R, NP).

finish_mutant({done, _, _, _}, _) -> ok;
finish_mutant({trap, _, _, _, _}, _) -> ok;
finish_mutant({error, _}, _) -> ok;
finish_mutant(Exit, _) when element(1, Exit) =:= call;
                            element(1, Exit) =:= global_get;
                            element(1, Exit) =:= global_set ->
    ok = wasm_mem_nif:vm_release(element(2, Exit)).
