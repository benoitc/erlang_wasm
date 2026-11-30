-module(wasm_trap_effects_SUITE).
-moduledoc """
What a trapped computation leaves behind.

A trap ends the computation; it does not undo it. The store keeps every write
made before the trap, which the specification requires and which `linking.wast`
asserts for an imported memory and an imported table. Writes that go straight
to a shared structure were always kept. The ones threaded through the
interpreter's own state were discarded with the stack the trap unwound.

The `both_tiers` group is about the globals a Rust or C guest moves on every
call, such as its stack pointer: mutable, integer, and seen by no other
module. Each case runs its calls interpreted and then compiled, and the
compiled run must have entered generated code on the call that traps.
""".

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

-export([all/0, groups/0, init_per_suite/1, end_per_suite/1,
         init_per_testcase/2, end_per_testcase/2]).
-export([a_global_written_before_a_trap_survives/1,
         a_global_written_before_a_host_call_survives_a_trap/1,
         a_global_written_around_re_entry_survives_a_trap/1,
         a_private_memory_keeps_the_size_it_grew_to/1,
         a_dropped_segment_stays_dropped/1]).
-export([globals_set_by_two_compiled_frames_survive_a_trap/1,
         globals_set_around_a_compiled_re_entry_survive_a_trap/1,
         a_global_set_across_an_interpreted_frame_survives_a_trap/1,
         a_callee_reached_through_a_table_keeps_its_global/1]).

all() ->
    [a_global_written_before_a_trap_survives,
     a_global_written_before_a_host_call_survives_a_trap,
     a_global_written_around_re_entry_survives_a_trap,
     a_private_memory_keeps_the_size_it_grew_to,
     a_dropped_segment_stays_dropped,
     {group, both_tiers}].

groups() ->
    [{both_tiers, [],
      [globals_set_by_two_compiled_frames_survive_a_trap,
       globals_set_around_a_compiled_re_entry_survive_a_trap,
       a_global_set_across_an_interpreted_frame_survives_a_trap,
       a_callee_reached_through_a_table_keeps_its_global]}].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, Parsed} = wasm_wat:module(source()),
    {ok, Mod} = wasm_validate:module(Parsed),
    [{mod, Mod} | Config].

end_per_suite(_) -> ok.

%% A case of the group compiles a module, and sixteen slots are all the node
%% has: one that found them taken would interpret and fail its check that
%% generated code ran, for a reason that is not its own.
init_per_testcase(_Case, Config) ->
    ok = wasm_test_slots:reset(),
    Config.

end_per_testcase(_Case, _Config) ->
    ok = wasm_test_slots:reset().

%% The memory is deliberately not exported. An exported one publishes its size
%% and would keep it however the call ended, which is the case that already
%% worked and not the one under test.
source() -> ~"""
(module
  (import "e" "h" (func $h))
  (import "e" "reenter" (func $reenter))
  (global $g (mut i32) (i32.const 0))
  (memory 1 8)
  (data $d "hello")
  (func (export "set_then_trap") (param i32)
    (global.set $g (local.get 0))
    (unreachable))
  (func (export "set_host_trap") (param i32)
    (global.set $g (local.get 0))
    (call $h)
    (unreachable))
  (func (export "set_reenter_trap") (param i32) (param i32)
    (global.set $g (local.get 0))
    (call $reenter)
    (global.set $g (local.get 1))
    (unreachable))
  (func (export "get_g") (result i32) (global.get $g))
  (func (export "set_g") (param i32) (global.set $g (local.get 0)))
  (func (export "grow_then_trap")
    (drop (memory.grow (i32.const 3)))
    (unreachable))
  (func (export "size") (result i32) (memory.size))
  (func (export "drop_then_trap")
    (data.drop $d)
    (unreachable))
  (func (export "init") (param i32)
    (memory.init $d (local.get 0) (i32.const 0) (i32.const 5))))
""".

%%% ----------------------------------------------------------------- cases ---

a_global_written_before_a_trap_survives(Config) ->
    I = instance(Config),
    ?assertEqual({ok, [0]}, wasm:call(I, ~"get_g", [])),
    ?assertMatch({error, #{class := trap, kind := unreachable}},
                 wasm:call(I, ~"set_then_trap", [11])),
    ?assertEqual({ok, [11]}, wasm:call(I, ~"get_g", [])),
    ok = wasm:destroy(I).

%% Publishing around a host call and adopting afterwards already existed, for
%% re-entrancy. What did not was any of it surviving the trap that follows.
a_global_written_before_a_host_call_survives_a_trap(Config) ->
    I = instance(Config),
    ?assertMatch({error, #{class := trap}}, wasm:call(I, ~"set_host_trap", [22])),
    ?assertEqual({ok, [22]}, wasm:call(I, ~"get_g", [])),
    ok = wasm:destroy(I).

%% Three writes: the outer one, a nested one that must see it, and an outer one
%% after the nested call returns. The last is the one the trap must not lose.
a_global_written_around_re_entry_survives_a_trap(Config) ->
    I = instance(Config),
    ?assertMatch({error, #{class := trap}},
                 wasm:call(I, ~"set_reenter_trap", [33, 44])),
    ?assertEqual({ok, [44]}, wasm:call(I, ~"get_g", [])),
    %% And the nested call did see the outer's write rather than a stale one.
    receive {saw, Seen} -> ?assertEqual(33, Seen)
    after 0 -> ct:fail(no_reenter)
    end,
    ok = wasm:destroy(I).

%% A private memory keeps its size in the handle, so growth is a store mutation
%% like any other. `memory.grow` answered the old size, the guest believed it
%% had the pages, and the trap put the handle back the way it was.
a_private_memory_keeps_the_size_it_grew_to(Config) ->
    I = instance(Config),
    ?assertEqual({ok, [1]}, wasm:call(I, ~"size", [])),
    ?assertMatch({error, #{class := trap}}, wasm:call(I, ~"grow_then_trap", [])),
    ?assertEqual({ok, [4]}, wasm:call(I, ~"size", [])),
    ok = wasm:destroy(I).

%% Dropping a passive segment is a store mutation too, and undoing it would
%% make a `memory.init` that must trap succeed instead.
a_dropped_segment_stays_dropped(Config) ->
    I = instance(Config),
    ?assertEqual({ok, []}, wasm:call(I, ~"init", [0])),
    ?assertMatch({error, #{class := trap}}, wasm:call(I, ~"drop_then_trap", [])),
    ?assertMatch({error, #{class := trap,
                           kind := out_of_bounds_memory_access}},
                 wasm:call(I, ~"init", [0])),
    ok = wasm:destroy(I).

%%% ------------------------------------------------------------ both tiers ---

%% Two compiled frames each write before the inner one traps out of a memory
%% access: an i32 and an i64, written as negative numbers so a lost sign
%% shows, and an f64, which is not an integer and stays in the instance's
%% state. The next call must find every last write.
globals_set_by_two_compiled_frames_survive_a_trap(_Config) ->
    both_tiers(
      [{error, trap, out_of_bounds_memory_access}, {ok, [-7, -9, 7.0]}],
      ~"(module
         (memory 1)
         (global $g (mut i32) (i32.const 0))
         (global $w (mut i64) (i64.const 0))
         (global $f (mut f64) (f64.const 0))
         (func $inner (param i32)
           (global.set $g (i32.sub (i32.const 0) (local.get 0)))
           (drop (i32.load (i32.const 65536))))
         (func (export \"set_then_trap\") (param i32)
           (global.set $g (local.get 0))
           (global.set $w (i64.sub (i64.const -2)
                                   (i64.extend_i32_u (local.get 0))))
           (global.set $f (f64.convert_i32_u (local.get 0)))
           (call $inner (local.get 0)))
         (func (export \"get\") (result i32 i64 f64)
           (global.get $g) (global.get $w) (global.get $f)))",
      #{},
      [{~"set_then_trap", [7]}, {~"get", []}]).

%% A compiled function writes `$g' and calls a host function, which calls
%% back into the instance; that nested call records the `$g' it found and
%% adds 100. Back in the compiled frame, `$seen' records what it finds, `$g'
%% is written again and the frame traps. The nested call saw the first
%% write, the outer frame saw the nested one, and the last write is kept.
globals_set_around_a_compiled_re_entry_survive_a_trap(_Config) ->
    both_tiers(
      [{error, trap, unreachable}, {ok, [44, 103, 3]}],
      ~"(module
         (import \"e\" \"reenter\" (func $reenter))
         (global $g (mut i32) (i32.const 0))
         (global $seen (mut i32) (i32.const 0))
         (global $nested (mut i32) (i32.const 0))
         (func (export \"set_reenter_trap\") (param i32 i32)
           (global.set $g (local.get 0))
           (call $reenter)
           (global.set $seen (global.get $g))
           (global.set $g (local.get 1))
           (unreachable))
         (func (export \"bump\")
           (global.set $nested (global.get $g))
           (global.set $g (i32.add (global.get $g) (i32.const 100))))
         (func (export \"get\") (result i32 i32 i32)
           (global.get $g) (global.get $seen) (global.get $nested)))",
      #{{~"e", ~"reenter"} =>
            fun(#{instance := I}, []) ->
                    {ok, []} = wasm:call(I, ~"bump", []),
                    {ok, []}
            end},
      [{~"set_reenter_trap", [3, 44]}, {~"get", []}]).

%% The compiled export writes `$g' and calls `$b', which the compiler refuses
%% (`table.get' is not compiled), so the call crosses into the interpreter;
%% `$b' writes and calls `$c', which crosses back into generated code, writes
%% and traps. Three frames of two tiers, and the trap must keep the last.
a_global_set_across_an_interpreted_frame_survives_a_trap(_Config) ->
    both_tiers(
      [{error, trap, unreachable}, {ok, [12]}],
      ~"(module
         (table 1 funcref)
         (global $g (mut i32) (i32.const 0))
         (func $c (param i32)
           (global.set $g (i32.add (local.get 0) (i32.const 2)))
           (unreachable))
         (func $b (param i32)
           (drop (table.get 0 (i32.const 0)))
           (global.set $g (i32.add (local.get 0) (i32.const 1)))
           (call $c (local.get 0)))
         (func (export \"through\") (param i32)
           (global.set $g (local.get 0))
           (call $b (local.get 0)))
         (func (export \"get\") (result i32) (global.get $g)))",
      #{},
      [{~"through", [10]}, {~"get", []}]).

%% A calls a function of B through a table B exports. That is not an import,
%% so B's part of the call is not an invocation of its own and nothing settles
%% it when the trap passes: what B wrote before trapping was lost, and B's next
%% call found its global as it was before. A's own write is the control.
a_callee_reached_through_a_table_keeps_its_global(_Config) ->
    {ok, MB} = wasm:load({wat, ~"(module
        (global $g (mut i32) (i32.const 0))
        (table $t (export \"t\") 1 funcref)
        (elem (i32.const 0) $f)
        (func $f (global.set $g (i32.const 77)) (unreachable))
        (func (export \"gb\") (result i32) (global.get $g)))"}),
    {ok, MA} = wasm:load({wat, ~"(module
        (import \"b\" \"t\" (table $t 1 funcref))
        (type $v (func))
        (global $ga (mut i32) (i32.const 0))
        (func (export \"c\")
          (global.set $ga (i32.const 5))
          (call_indirect $t (type $v) (i32.const 0)))
        (func (export \"ga\") (result i32) (global.get $ga)))"}),
    Run = fun(Opts) ->
                  {ok, B} = wasm:instantiate(MB, #{}),
                  {ok, T} = wasm:extern(B, ~"t"),
                  {ok, A} = wasm:instantiate(MA, #{{~"b", ~"t"} => T}, Opts),
                  {C, Entered} = counted(fun() -> outcome(A, ~"c", []) end),
                  Outcomes = [C, outcome(A, ~"ga", []), outcome(B, ~"gb", [])],
                  ok = wasm:destroy(A), ok = wasm:destroy(B),
                  {Outcomes, Entered}
          end,
    Expected = [{error, trap, unreachable}, {ok, [5]}, {ok, [77]}],
    ?assertEqual(Expected, element(1, Run(#{}))),
    {ok, B0} = wasm:instantiate(MB, #{}),
    {ok, T0} = wasm:extern(B0, ~"t"),
    {ok, W} = wasm:instantiate(MA, #{{~"b", ~"t"} => T0}, compile_opts()),
    _ = outcome(W, ~"c", []),
    ok = wasm_jit:await(W, 30000),
    ok = wasm:destroy(W), ok = wasm:destroy(B0),
    {Compiled, Entered} = Run(compile_opts()),
    ?assertEqual(Expected, Compiled),
    ?assert(Entered > 0, "the call that traps never entered compiled code").

%%% ---------------------------------------------- running both tiers ---

%% Every function eligible, compiled on the calling process, and a compile
%% error raised rather than interpreted, as `wasm_exception_SUITE' runs it.
%% A function the compiler refuses is still interpreted.
compile_opts() ->
    #{compile => true, compile_after => 1, compile_sync => true,
      compile_whole => true, compile_force => true}.

%% The calls in order on a fresh instance, interpreted and then compiled. One
%% instance runs them first to make the module hot and compile it, and the
%% compiled run's instance adopts that code on its first call. A compiled run
%% that quietly interpreted would agree with the other and prove nothing, so
%% its first call, the one that traps, must have entered generated code.
both_tiers(Expected, Wat, Imports, Calls) ->
    {ok, M} = wasm:load({wat, Wat}),
    {Interpreted, _} = run_calls(M, Imports, #{}, Calls),
    ?assertEqual(Expected, Interpreted),
    {ok, W} = wasm:instantiate(M, Imports, compile_opts()),
    _ = [outcome(W, N, A) || {N, A} <- Calls],
    ok = wasm_jit:await(W, 30000),
    ok = wasm:destroy(W),
    {Compiled, [Entered | _]} = run_calls(M, Imports, compile_opts(), Calls),
    ?assertEqual(Expected, Compiled),
    ?assert(Entered > 0, "the call that traps never entered compiled code").

run_calls(M, Imports, Opts, Calls) ->
    {ok, I} = wasm:instantiate(M, Imports, Opts),
    try lists:unzip([counted(fun() -> outcome(I, N, A) end)
                     || {N, A} <- Calls])
    after
        ok = wasm:destroy(I)
    end.

counted(Fun) ->
    Before = entries(),
    Outcome = Fun(),
    {Outcome, entries() - Before}.

entries() ->
    #{entered := E, reentered := R} = wasm_jit:counts(),
    E + R.

%% What a call answered, without a trap's context, which names the tier.
outcome(I, Name, Args) ->
    case wasm:call(I, Name, Args) of
        {ok, Vs} -> {ok, Vs};
        {error, #{class := C, kind := K}} -> {error, C, K}
    end.

%%% --------------------------------------------------------------- helpers ---

instance(Config) ->
    Self = self(),
    Ref = make_ref(),
    put(Ref, undefined),
    Imports = #{{~"e", ~"h"} => fun(_C, []) -> {ok, []} end,
                {~"e", ~"reenter"} =>
                    fun(_C, []) ->
                        Inst = get(Ref),
                        {ok, [Seen]} = wasm:call(Inst, ~"get_g", []),
                        Self ! {saw, Seen},
                        {ok, []} = wasm:call(Inst, ~"set_g", [99]),
                        {ok, []}
                    end},
    {ok, I} = wasm:instantiate(?config(mod, Config), Imports),
    put(Ref, I),
    I.
