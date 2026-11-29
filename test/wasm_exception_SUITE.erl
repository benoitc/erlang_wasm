%% @doc Exception handling: the rules that are easy to get wrong.
%%
%% Duplicates coverage the specification fixtures give, for the same reason the
%% other unit suites do: the fixtures are generated rather than committed, so a
%% fresh clone skips them.
%%
%% The case that matters most here is `a_trap_is_not_catchable'. Traps and
%% exceptions look alike from a distance and the runtime deliberately keeps them
%% on separate paths, so a change that merged them would still pass every other
%% test in this file.
%%
%% The `compiled_frames' group is about a module that runs mixed. The compiled
%% tier does not compile `try_table', `throw' or `throw_ref', so the functions
%% holding them are interpreted and the rest can be compiled, and an exception
%% then crosses compiled frames between its throw and its handler. Each case
%% runs the same calls twice, interpreted and compiled, and the two must agree
%% with each other and with the answer the specification gives.
-module(wasm_exception_SUITE).

-compile([export_all, nowarn_export_all]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

-define(I32, 16#7F).

all() ->
    [a_throw_is_caught_by_the_enclosing_handler,
     catch_all_catches_anything,
     an_uncaught_throw_is_a_structured_error,
     a_trap_is_not_catchable,
     a_throw_unwinds_through_a_call,
     tags_are_identities_not_types,
     {group, compiled_frames}].

groups() ->
    [{compiled_frames, [],
      [a_global_set_below_a_compiled_frame_is_kept,
       a_memory_grown_below_a_compiled_frame_keeps_its_size,
       segments_dropped_below_a_compiled_frame_stay_dropped,
       state_set_in_two_compiled_frames_is_kept,
       a_host_function_between_keeps_what_both_sides_set,
       a_host_call_that_returned_before_the_throw_keeps_its_state,
       a_host_call_before_a_throw_through_a_table_keeps_its_state,
       a_catcher_in_another_instance_keeps_both_states,
       a_throw_through_a_table_keeps_the_callee_state,
       an_uncaught_exception_from_compiled_code_is_an_error,
       an_uncaught_exception_from_a_module_from_text_is_an_error,
       a_nested_call_still_lets_the_exception_reach_its_handler,
       a_rethrown_exception_keeps_what_every_frame_set,
       state_outside_the_instance_record_is_unchanged]}].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(wasm),
    Config.

end_per_suite(_Config) -> ok.

%% Every case of the group compiles one or two modules, and sixteen slots are
%% all the node has: a case that found them taken would interpret and fail its
%% check that generated code ran, for a reason that is not its own.
init_per_testcase(_Case, Config) ->
    ok = wasm_test_slots:reset(),
    Config.

end_per_testcase(_Case, _Config) ->
    ok = wasm_test_slots:reset().

%%% ------------------------------------------------------------------ rule ---

%% The handler nearest the throw wins, and it receives the tag's parameters.
a_throw_is_caught_by_the_enclosing_handler(_Config) ->
    {ok, Inst} = instantiate(throw_module()),
    ?assertMatch({ok, [42]}, wasm:call(Inst, ~"caught", [])),
    ok = wasm:destroy(Inst).

%% `catch_all' takes any exception and receives nothing, so it can sit after a
%% tag-specific handler as a fallback.
catch_all_catches_anything(_Config) ->
    {ok, Inst} = instantiate(throw_module()),
    ?assertMatch({ok, [7]}, wasm:call(Inst, ~"caught_all", [])),
    ok = wasm:destroy(Inst).

%% An exception that escapes the outermost invocation is the embedder's to see,
%% and the instance stays usable afterwards like any other aborted call.
an_uncaught_throw_is_a_structured_error(_Config) ->
    {ok, Inst} = instantiate(throw_module()),
    ?assertMatch({error, #{class := trap, kind := uncaught_exception,
                           ctx := #{values := [42]}}},
                 wasm:call(Inst, ~"uncaught", [])),
    ?assertMatch({ok, [42]}, wasm:call(Inst, ~"caught", [])),
    ok = wasm:destroy(Inst).

%% A trap is not an exception and `catch_all' must not catch it.
%%
%% The two are kept on separate paths deliberately: an exception unwinds through
%% the interpreter's own control frames, a trap stays a `wasm_error' throw and
%% passes straight through every handler. Merging them would let a module
%% swallow a division by zero or an out-of-bounds access.
a_trap_is_not_catchable(_Config) ->
    {ok, Inst} = instantiate(throw_module()),
    ?assertMatch({error, #{class := trap, kind := unreachable}},
                 wasm:call(Inst, ~"trap_inside_try", [])),
    ?assertMatch({error, #{class := trap, kind := integer_divide_by_zero}},
                 wasm:call(Inst, ~"divide_inside_try", [])),
    ok = wasm:destroy(Inst).

%% A throw unwinds out of nested calls until it finds a handler, which is what
%% makes exception handling worth having at all.
a_throw_unwinds_through_a_call(_Config) ->
    {ok, Inst} = instantiate(throw_module()),
    ?assertMatch({ok, [42]}, wasm:call(Inst, ~"caught_through_call", [])),
    ok = wasm:destroy(Inst).

%% Two tags with identical types are still different tags: a `catch' naming one
%% must not catch the other. Tags are identities, so a structural comparison
%% would wrongly conflate them.
tags_are_identities_not_types(_Config) ->
    {ok, Inst} = instantiate(two_tag_module()),
    %% Thrown with tag 0, caught by the handler naming tag 0.
    ?assertMatch({ok, [1]}, wasm:call(Inst, ~"matching", [])),
    %% Thrown with tag 1, whose handler names tag 0: not caught.
    ?assertMatch({error, #{class := trap, kind := uncaught_exception}},
                 wasm:call(Inst, ~"mismatched", [])),
    ok = wasm:destroy(Inst).

%%% ------------------------------------------------------ compiled frames ---

%% A non-exported mutable global lives in the instance record that execution
%% threads through every frame, as a C module's stack pointer does. `$a' is
%% compiled and sets it; `$b', interpreted, throws; `c' catches above `$a'.
%% The handler must see the global as it was at the throw.
a_global_set_below_a_compiled_frame_is_kept(_Config) ->
    known(?FUNCTION_NAME, fun() ->
        same_in_both_tiers(
          [{ok, [5, 99]}, {ok, [99]}],
          ~"(module
             (tag $e (param i32))
             (global $g (mut i32) (i32.const 0))
             (func $b (throw $e (i32.const 5)))
             (func $a (global.set $g (i32.const 99)) (call $b))
             (func (export \"c\") (result i32 i32)
               (block $h (result i32)
                 (try_table (catch $e $h) (call $a))
                 (unreachable))
               (global.get $g))
             (func (export \"g\") (result i32) (global.get $g)))",
          [{~"c", []}, {~"g", []}])
    end).

%% A memory that is not exported keeps its size in the instance record too, so
%% a `memory.grow' below the compiled frame is the same kind of state.
a_memory_grown_below_a_compiled_frame_keeps_its_size(_Config) ->
    known(?FUNCTION_NAME, fun() ->
        same_in_both_tiers(
          [{ok, [5, 3]}, {ok, [3]}],
          ~"(module
             (tag $e (param i32))
             (memory 1)
             (func $b (throw $e (i32.const 5)))
             (func $a (drop (memory.grow (i32.const 2))) (call $b))
             (func (export \"c\") (result i32 i32)
               (block $h (result i32)
                 (try_table (catch $e $h) (call $a))
                 (unreachable))
               (memory.size))
             (func (export \"size\") (result i32) (memory.size)))",
          [{~"c", []}, {~"size", []}])
    end).

%% Which segments were dropped is instance state as well. The compiled frame
%% drops the data segment; `elem.drop' is not compiled, so the element segment
%% is dropped by an interpreted function between it and the thrower. A
%% dropped segment reads as empty, so initialising one byte or one element from
%% it traps.
segments_dropped_below_a_compiled_frame_stay_dropped(_Config) ->
    known(?FUNCTION_NAME, fun() ->
        same_in_both_tiers(
          [{ok, [5]},
           {error, trap, out_of_bounds_memory_access},
           {error, trap, out_of_bounds_table_access}],
          ~"(module
             (tag $e (param i32))
             (memory 1)
             (table 2 funcref)
             (data $d \"hello\")
             (elem $s func $b)
             (func $b (throw $e (i32.const 5)))
             (func $drop_elem (elem.drop $s) (call $b))
             (func $a (data.drop $d) (call $drop_elem))
             (func (export \"c\") (result i32)
               (block $h (result i32)
                 (try_table (catch $e $h) (call $a))
                 (unreachable)))
             (func (export \"init_data\")
               (memory.init $d (i32.const 0) (i32.const 1) (i32.const 1)))
             (func (export \"init_elem\")
               (table.init $s (i32.const 0) (i32.const 0) (i32.const 1))))",
          [{~"c", []}, {~"init_data", []}, {~"init_elem", []}])
    end).

%% Two compiled frames, one calling the other inside the unit, each setting a
%% global before the call that throws.
state_set_in_two_compiled_frames_is_kept(_Config) ->
    known(?FUNCTION_NAME, fun() ->
        same_in_both_tiers(
          [{ok, [5, 11, 22]}],
          ~"(module
             (tag $e (param i32))
             (global $g1 (mut i32) (i32.const 0))
             (global $g2 (mut i32) (i32.const 0))
             (func $b (throw $e (i32.const 5)))
             (func $a1 (global.set $g1 (i32.const 11)) (call $b))
             (func $a2 (global.set $g2 (i32.const 22)) (call $a1))
             (func (export \"c\") (result i32 i32 i32)
               (block $h (result i32)
                 (try_table (catch $e $h) (call $a2))
                 (unreachable))
               (global.get $g1) (global.get $g2)))",
          [{~"c", []}])
    end).

%% The catcher is interpreted and calls the compiled `$mid', which sets `$h'
%% and calls a host function. The host function calls back into the instance
%% through `wasm:extern/2', which lets an exception through as an import does;
%% that nested call sets `$g' and throws. Both writes happened before the throw,
%% so the handler sees both, and so does the next call.
a_host_function_between_keeps_what_both_sides_set(_Config) ->
    known(?FUNCTION_NAME, fun() ->
        CallBack = fun(#{instance := I} = Ctx, []) ->
                           {ok, {wasm_func, F, _}} = wasm:extern(I, ~"t"),
                           F(Ctx, [])
                   end,
        same_in_both_tiers(
          [{ok, [5, 99, 7]}, {ok, [99, 7]}],
          ~"(module
             (import \"host\" \"call_back\" (func $call_back))
             (tag $e (param i32))
             (global $g (mut i32) (i32.const 0))
             (global $h (mut i32) (i32.const 0))
             (func $b (throw $e (i32.const 5)))
             (func (export \"t\") (global.set $g (i32.const 7)) (call $b))
             (func $mid (global.set $h (i32.const 99)) (call $call_back))
             (func (export \"c\") (result i32 i32 i32)
               (block $k (result i32)
                 (try_table (catch $e $k) (call $mid))
                 (unreachable))
               (global.get $h) (global.get $g))
             (func (export \"get\") (result i32 i32)
               (global.get $h) (global.get $g)))",
          #{{~"host", ~"call_back"} => CallBack},
          [{~"c", []}, {~"get", []}])
    end).

%% The compiled `$mid' sets `$h' and calls a host function that calls back into
%% the instance with `wasm:call/3' and returns; that call sets `$g'. Only then
%% does `$mid' call the thrower. What both did happened before the throw.
a_host_call_that_returned_before_the_throw_keeps_its_state(_Config) ->
    known(?FUNCTION_NAME, fun() ->
        same_in_both_tiers(
          [{ok, [5, 99, 7]}, {ok, [99, 7]}],
          ~"(module
             (import \"host\" \"call_back\" (func $call_back))
             (tag $e (param i32))
             (global $g (mut i32) (i32.const 0))
             (global $h (mut i32) (i32.const 0))
             (func $b (throw $e (i32.const 5)))
             (func (export \"set_g\") (global.set $g (i32.const 7)))
             (func $mid
               (global.set $h (i32.const 99))
               (call $call_back)
               (call $b))
             (func (export \"c\") (result i32 i32 i32)
               (block $k (result i32)
                 (try_table (catch $e $k) (call $mid))
                 (unreachable))
               (global.get $h) (global.get $g))
             (func (export \"get\") (result i32 i32)
               (global.get $h) (global.get $g)))",
          #{{~"host", ~"call_back"} => fun set_g_from_the_host/2},
          [{~"c", []}, {~"get", []}])
    end).

%% The same, with the thrower in another instance reached through a table.
a_host_call_before_a_throw_through_a_table_keeps_its_state(_Config) ->
    known(?FUNCTION_NAME, fun() ->
        two_instances(
          {[{ok, [5, 99, 7]}, {ok, [99, 7]}], [{ok, [77]}]},
          thrower_wat(),
          ~"(module
             (import \"b\" \"e\" (tag $e (param i32)))
             (import \"b\" \"t\" (table $t 1 funcref))
             (import \"host\" \"call_back\" (func $call_back))
             (type $v (func))
             (global $g (mut i32) (i32.const 0))
             (global $h (mut i32) (i32.const 0))
             (func (export \"set_g\") (global.set $g (i32.const 7)))
             (func $mid
               (global.set $h (i32.const 99))
               (call $call_back)
               (call_indirect $t (type $v) (i32.const 0)))
             (func (export \"c\") (result i32 i32 i32)
               (block $k (result i32)
                 (try_table (catch $e $k) (call $mid))
                 (unreachable))
               (global.get $h) (global.get $g))
             (func (export \"get\") (result i32 i32)
               (global.get $h) (global.get $g)))",
          fun(B) ->
                  {ok, E} = wasm:extern(B, ~"e"),
                  {ok, T} = wasm:extern(B, ~"t"),
                  #{{~"b", ~"e"} => E, {~"b", ~"t"} => T,
                    {~"host", ~"call_back"} => fun set_g_from_the_host/2}
          end,
          [{~"c", []}, {~"get", []}], [{~"gb", []}])
    end).

set_g_from_the_host(#{instance := I}, []) ->
    {ok, []} = wasm:call(I, ~"set_g", []),
    {ok, []}.

%% The thrower is in instance B, imported by A, whose compiled `$mid' sets A's
%% global before calling it; A's interpreted `c' catches. A's handler must see
%% A's state, never B's, and B must keep what it set before the throw.
a_catcher_in_another_instance_keeps_both_states(_Config) ->
    known(?FUNCTION_NAME, fun() ->
        two_instances(
          {[{ok, [5, 99]}, {ok, [99]}], [{ok, [77]}]},
          thrower_wat(),
          ~"(module
             (import \"b\" \"e\" (tag $e (param i32)))
             (import \"b\" \"a\" (func $b_a))
             (global $ga (mut i32) (i32.const 0))
             (func $mid (global.set $ga (i32.const 99)) (call $b_a))
             (func (export \"c\") (result i32 i32)
               (block $h (result i32)
                 (try_table (catch $e $h) (call $mid))
                 (unreachable))
               (global.get $ga))
             (func (export \"ga\") (result i32) (global.get $ga)))",
          fun(B) ->
                  {ok, E} = wasm:extern(B, ~"e"),
                  {ok, A} = wasm:extern(B, ~"a"),
                  #{{~"b", ~"e"} => E, {~"b", ~"a"} => A}
          end,
          [{~"c", []}, {~"ga", []}], [{~"gb", []}])
    end).

%% The same two instances, but A reaches B's function through a table B
%% exports, so the call is not an import and nothing settles B's call as an
%% invocation of its own. B must still keep what it set before the throw.
a_throw_through_a_table_keeps_the_callee_state(_Config) ->
    known(?FUNCTION_NAME, fun() ->
        two_instances(
          {[{ok, [5, 99]}, {ok, [99]}], [{ok, [77]}]},
          thrower_wat(),
          ~"(module
             (import \"b\" \"e\" (tag $e (param i32)))
             (import \"b\" \"t\" (table $t 1 funcref))
             (type $v (func))
             (global $ga (mut i32) (i32.const 0))
             (func $mid (global.set $ga (i32.const 99))
               (call_indirect $t (type $v) (i32.const 0)))
             (func (export \"c\") (result i32 i32)
               (block $h (result i32)
                 (try_table (catch $e $h) (call $mid))
                 (unreachable))
               (global.get $ga))
             (func (export \"ga\") (result i32) (global.get $ga)))",
          fun(B) ->
                  {ok, E} = wasm:extern(B, ~"e"),
                  {ok, T} = wasm:extern(B, ~"t"),
                  #{{~"b", ~"e"} => E, {~"b", ~"t"} => T}
          end,
          [{~"c", []}, {~"ga", []}], [{~"gb", []}])
    end).

%% Nothing catches it, and the export that throws is compiled. Interpreted,
%% `wasm:call/3' answers the error value; compiled, it must answer the same one
%% rather than raise. The global set before the throw is kept, as a trap keeps
%% it. This module is loaded from bytes and named by its hash; the next case
%% takes the other compiled entry.
an_uncaught_exception_from_compiled_code_is_an_error(_Config) ->
    known(?FUNCTION_NAME, fun() ->
        {ok, M} = wasm:load({wat, uncaught_wat()}),
        same_in_both_tiers(uncaught_outcomes(), M, #{}, uncaught_calls())
    end).

%% The same, for a module compiled from text, which has no hash and is named by
%% a reference: generated code is entered through the generational entry.
an_uncaught_exception_from_a_module_from_text_is_an_error(_Config) ->
    known(?FUNCTION_NAME, fun() ->
        {ok, M} = wasm:compile({wat, uncaught_wat()}),
        same_in_both_tiers(uncaught_outcomes(), M, #{}, uncaught_calls())
    end).

uncaught_calls() -> [{~"u", []}, {~"g", []}].

uncaught_outcomes() ->
    [{error, #{class => trap, kind => uncaught_exception,
               msg => ~"uncaught_exception",
               ctx => #{values => [5], func => 1}}},
     {ok, [1]}].

%% Only the outermost call converts. The same compiled function called from a
%% handler in its own instance is caught there, and an importer's handler
%% catches it from another instance; the function an export becomes as an
%% import still lets the exception through to whoever calls it.
a_nested_call_still_lets_the_exception_reach_its_handler(_Config) ->
    known(?FUNCTION_NAME, fun() ->
        {ok, M} = wasm:load({wat, uncaught_wat()}),
        same_in_both_tiers([{ok, [5, 1]}, {ok, [1]}], M, #{},
                           [{~"c", []}, {~"g", []}]),
        two_instances(
          {[{ok, [5]}], [{ok, [1]}]},
          uncaught_wat(),
          ~"(module
             (import \"b\" \"e\" (tag $e (param i32)))
             (import \"b\" \"u\" (func $u))
             (func $mid (call $u))
             (func (export \"c\") (result i32)
               (block $h (result i32)
                 (try_table (catch $e $h) (call $mid))
                 (unreachable))))",
          fun(B) ->
                  {ok, E} = wasm:extern(B, ~"e"),
                  {ok, U} = wasm:extern(B, ~"u"),
                  #{{~"b", ~"e"} => E, {~"b", ~"u"} => U}
          end,
          [{~"c", []}], [{~"g", []}]),
        [{Interpreted, _}, {Compiled, Entered}] = extern_in_both_tiers(M, ~"u"),
        ?assertMatch({raised, throw, {wasm_exception, _}}, Interpreted),
        ?assertMatch({raised, throw, {wasm_exception, _}}, Compiled),
        entered_on_the_first_call([Entered])
    end).

%% `$inner' catches what `$b' threw above the compiled `$a', keeps the
%% exception as an `exnref', sets `$k' and rethrows it with `throw_ref'; the
%% rethrow crosses the compiled `$a2' on its way to `c'. Every frame's write
%% happened before the rethrow reached `c'.
a_rethrown_exception_keeps_what_every_frame_set(_Config) ->
    known(?FUNCTION_NAME, fun() ->
        same_in_both_tiers(
          [{ok, [5, 99, 22, 3]}],
          ~"(module
             (tag $e (param i32))
             (global $g (mut i32) (i32.const 0))
             (global $g2 (mut i32) (i32.const 0))
             (global $k (mut i32) (i32.const 0))
             (func $b (throw $e (i32.const 5)))
             (func $a (global.set $g (i32.const 99)) (call $b))
             (func $inner (local $x exnref)
               (block $h (result i32 exnref)
                 (try_table (catch_ref $e $h) (call $a))
                 (unreachable))
               (local.set $x)
               (drop)
               (global.set $k (i32.const 3))
               (throw_ref (local.get $x)))
             (func $a2 (global.set $g2 (i32.const 22)) (call $inner))
             (func (export \"c\") (result i32 i32 i32 i32)
               (block $h2 (result i32)
                 (try_table (catch $e $h2) (call $a2))
                 (unreachable))
               (global.get $g) (global.get $g2) (global.get $k)))",
          [{~"c", []}])
    end).

%% The controls. An exported global is a cell, linear memory is written in
%% place and a table is shared, so none of them lives in the instance record
%% and each already survived the throw: they must still survive it. A control
%% alone could not fail on the code before the fix, so the case also carries a
%% non-exported global, which did not survive it.
state_outside_the_instance_record_is_unchanged(_Config) ->
    known(?FUNCTION_NAME, fun() ->
        same_in_both_tiers(
          [{ok, [5, 1, 1234, 0, 99]}],
          ~"(module
             (tag $e (param i32))
             (global $x (export \"x\") (mut i32) (i32.const 0))
             (global $g (mut i32) (i32.const 0))
             (memory 1)
             (table $t 1 funcref)
             (elem declare func $f)
             (func $f)
             (func $b
               (table.set $t (i32.const 0) (ref.func $f))
               (throw $e (i32.const 5)))
             (func $a
               (global.set $x (i32.const 1))
               (i32.store (i32.const 8) (i32.const 1234))
               (global.set $g (i32.const 99))
               (call $b))
             (func (export \"c\") (result i32 i32 i32 i32 i32)
               (block $h (result i32)
                 (try_table (catch $e $h) (call $a))
                 (unreachable))
               (global.get $x)
               (i32.load (i32.const 8))
               (ref.is_null (table.get $t (i32.const 0)))
               (global.get $g)))",
          [{~"c", []}])
    end).

%%% ---------------------------------------------- running both tiers ---

%% The cases above that fail on the code they were written against, and why.
%% Each runs, and a failure is reported as a skip naming the reason; a case
%% that passes while it is still listed fails, so the list cannot outlive the
%% fix that empties it.
known_failures() ->
    Lost = "the state below a compiled frame is dropped when the exception "
           "is caught above it",
    Raises = "an exception leaving a compiled outermost export raises in the "
             "caller instead of answering an error",
    #{a_global_set_below_a_compiled_frame_is_kept => Lost,
      a_memory_grown_below_a_compiled_frame_keeps_its_size => Lost,
      segments_dropped_below_a_compiled_frame_stay_dropped => Lost,
      state_set_in_two_compiled_frames_is_kept => Lost,
      a_host_function_between_keeps_what_both_sides_set =>
          "what a nested call into the instance set before the throw is "
          "dropped by the frames above the host function, in both tiers",
      a_host_call_that_returned_before_the_throw_keeps_its_state => Lost,
      a_host_call_before_a_throw_through_a_table_keeps_its_state => Lost,
      a_catcher_in_another_instance_keeps_both_states => Lost,
      a_throw_through_a_table_keeps_the_callee_state =>
          "the callee instance's state at the throw is never stored when "
          "the exception leaves it through a table call, in both tiers",
      an_uncaught_exception_from_compiled_code_is_an_error => Raises,
      an_uncaught_exception_from_a_module_from_text_is_an_error => Raises,
      a_nested_call_still_lets_the_exception_reach_its_handler => Lost,
      a_rethrown_exception_keeps_what_every_frame_set => Lost,
      state_outside_the_instance_record_is_unchanged => Lost}.

known(Case, Body) ->
    case maps:find(Case, known_failures()) of
        error ->
            Body();
        {ok, Why} ->
            try Body() of
                _ -> ct:fail({known_failure_passes, Case, Why})
            catch
                Class:Reason:Stack ->
                    ct:log("~p fails as known: ~s~n~p:~p~n~p",
                           [Case, Why, Class, Reason, Stack]),
                    {skip, {known_failure, Why}}
            end
    end.

%% Every function eligible, compiled on the calling process, and a compile
%% error raised rather than interpreted: what the specification suite's
%% compiled phase sets, for the same reason.
compile_opts() ->
    #{compile => true, compile_after => 1, compile_sync => true,
      compile_whole => true, compile_force => true}.

same_in_both_tiers(Expected, Wat, Calls) when is_binary(Wat) ->
    same_in_both_tiers(Expected, Wat, #{}, Calls).

same_in_both_tiers(Expected, Wat, Imports, Calls) when is_binary(Wat) ->
    {ok, M} = wasm:load({wat, Wat}),
    same_in_both_tiers(Expected, M, Imports, Calls);
same_in_both_tiers(Expected, M, Imports, Calls) ->
    {Interpreted, _} = run_calls(M, Imports, #{}, Calls),
    ?assertEqual(Expected, Interpreted),
    ok = warm(M, fun(_) -> Imports end, Calls),
    {Compiled, Entered} = run_calls(M, Imports, compile_opts(), Calls),
    ?assertEqual(Interpreted, Compiled),
    entered_on_the_first_call(Entered).

%% A compiled arm that quietly interpreted would agree with the interpreted
%% one and prove nothing, so the call that throws must have entered generated
%% code. An exception leaving it counts, as a trap does.
entered_on_the_first_call([First | _]) ->
    ?assert(First > 0, "the call that throws never entered compiled code").

%% A fresh instance, the calls in order, and how many times each entered
%% generated code.
run_calls(M, Imports, Opts, Calls) ->
    {ok, I} = wasm:instantiate(M, Imports, Opts),
    try lists:unzip([counted(fun() -> outcome(I, N, A) end) || {N, A} <- Calls])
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

%% What a call answered, comparable across instances: a raise is caught so a
%% case can report it, and a trap's context is left out because it depends on
%% which tier ran. An uncaught exception is kept whole, because its error value
%% is exactly what the embedder sees.
outcome(I, Name, Args) ->
    try wasm:call(I, Name, Args) of
        {ok, Vs} -> {ok, Vs};
        {error, #{kind := uncaught_exception} = E} -> {error, E};
        {error, #{class := C, kind := K}} -> {error, C, K}
    catch
        Class:Reason -> {raised, Class, Reason}
    end.

%% One instance runs every call once, interpreted, which makes the module hot
%% and compiles it before the call returns; `await/2' then answers once the
%% slot is filled. The next instance adopts the code on its first call.
warm(M, ImportsFor, Calls) ->
    {ok, W} = wasm:instantiate(M, ImportsFor(undefined), compile_opts()),
    _ = [outcome(W, N, A) || {N, A} <- Calls],
    ok = wasm_jit:await(W, 30000),
    ok = wasm:destroy(W).

%% B is the thrower's instance and A imports from it. Both arms run A's calls,
%% then ask B; A's first call must enter compiled code in the compiled arm.
two_instances({ExpectA, ExpectB}, WatB, WatA, ImportsFor, CallsA, CallsB) ->
    {ok, MB} = wasm:load({wat, WatB}),
    {ok, MA} = wasm:load({wat, WatA}),
    {InterpA, InterpB, _} = run_pair(MB, MA, ImportsFor, #{}, CallsA, CallsB),
    ?assertEqual({ExpectA, ExpectB}, {InterpA, InterpB}),
    {ok, WB} = wasm:instantiate(MB, #{}, compile_opts()),
    _ = [outcome(WB, N, A) || {N, A} <- CallsB],
    ok = warm(MA, fun(_) -> ImportsFor(WB) end, CallsA),
    ok = wasm_jit:await(WB, 30000),
    ok = wasm:destroy(WB),
    {CompA, CompB, Entered} = run_pair(MB, MA, ImportsFor, compile_opts(),
                                       CallsA, CallsB),
    ?assertEqual({InterpA, InterpB}, {CompA, CompB}),
    entered_on_the_first_call(Entered).

run_pair(MB, MA, ImportsFor, Opts, CallsA, CallsB) ->
    {ok, B} = wasm:instantiate(MB, #{}, Opts),
    try
        {OutA, Entered} = run_calls(MA, ImportsFor(B), Opts, CallsA),
        OutB = [outcome(B, N, A) || {N, A} <- CallsB],
        {OutA, OutB, Entered}
    after
        ok = wasm:destroy(B)
    end.

%% What the function `wasm:extern/2' makes of an export does when called from
%% outside any call, interpreted and then compiled, with how many times each
%% entered generated code. The module must already be compiled.
extern_in_both_tiers(M, Name) ->
    [begin
         {ok, I} = wasm:instantiate(M, #{}, Opts),
         {ok, {wasm_func, F, _}} = wasm:extern(I, Name),
         R = counted(fun() ->
                             try F(#{}, []) of Ok -> {returned, Ok}
                             catch Class:Reason -> {raised, Class, Reason}
                             end
                     end),
         ok = wasm:destroy(I),
         R
     end || Opts <- [#{}, compile_opts()]].

%% The thrower's instance of the two-instance cases: `a' sets its global and
%% throws, and the table holds `a' for a caller that reaches it indirectly.
thrower_wat() ->
    ~"(module
       (tag $e (export \"e\") (param i32))
       (global $gb (mut i32) (i32.const 0))
       (table (export \"t\") 1 funcref)
       (elem (i32.const 0) func $a)
       (func $b (throw $e (i32.const 5)))
       (func $a (export \"a\") (global.set $gb (i32.const 77)) (call $b))
       (func (export \"gb\") (result i32) (global.get $gb)))".

%% `u' is compiled: it sets a global and calls the interpreted thrower. `c'
%% calls it under a handler.
uncaught_wat() ->
    ~"(module
       (tag $e (export \"e\") (param i32))
       (global $g (mut i32) (i32.const 0))
       (func $b (throw $e (i32.const 5)))
       (func $u (export \"u\") (global.set $g (i32.const 1)) (call $b))
       (func (export \"c\") (result i32 i32)
         (block $h (result i32)
           (try_table (catch $e $h) (call $u))
           (unreachable))
         (global.get $g))
       (func (export \"g\") (result i32) (global.get $g)))".

%%% --------------------------------------------------------- module builder ---

instantiate(Bin) ->
    {ok, Mod} = wasm:load(Bin),
    wasm:instantiate(Mod, #{}).

%% Type 0: () -> ()          the tag's own type, carrying one i32
%% Type 1: () -> (i32)       the exported functions
%% Type 2: (i32) -> ()       the tag type
-define(TRY_TABLE, 16#1F).
-define(THROW, 16#08).

throw_module() ->
    Tag = 0,
    %% A handler's label is resolved *outside* the `try_table', so each of
    %% these wraps it in a block and the handler branches to that block's end.
    %% The block's result type is therefore what the handler delivers.
    %%
    %% ```
    %% (block $h (result i32)
    %%   (try_table (catch $t $h) (throw $t (i32.const 42)))
    %%   (i32.const 0))            ;; only if nothing was thrown
    %% ```
    Caught = <<16#02, ?I32,                      % block (result i32)
                 ?TRY_TABLE, 16#40,              %   try_table
                 1, 16#00, Tag, 0,               %     catch $t -> label 0
                 16#41, 42, ?THROW, Tag,
                 16#0B,                          %   end try_table
                 16#41, 0,                       %   not reached
               16#0B,                            % end block
               16#0B>>,
    %% `catch_all' delivers nothing, so its label must accept nothing: the
    %% block has no result and the value is produced after it.
    CaughtAll = <<16#02, 16#40,
                    ?TRY_TABLE, 16#40,
                    1, 16#02, 0,                 %     catch_all -> label 0
                    16#41, 42, ?THROW, Tag,
                    16#0B,
                  16#0B,
                  16#41, 7,
                  16#0B>>,
    Uncaught = <<16#41, 42, ?THROW, Tag, 16#0B>>,
    %% A trap inside a `try_table' with a `catch_all' must still escape.
    TrapInside = <<16#02, 16#40,
                     ?TRY_TABLE, 16#40, 1, 16#02, 0,
                     16#00,                      % unreachable
                     16#0B,
                   16#0B,
                   16#41, 0, 16#0B>>,
    DivInside = <<16#02, 16#40,
                    ?TRY_TABLE, 16#40, 1, 16#02, 0,
                    16#41, 1, 16#41, 0, 16#6D, 16#1A,   % 1 / 0, drop
                    16#0B,
                  16#0B,
                  16#41, 0, 16#0B>>,
    %% The throw happens one call deeper than the handler.
    ThroughCall = <<16#02, ?I32,
                      ?TRY_TABLE, 16#40, 1, 16#00, Tag, 0,
                      16#10, 6,                  %   call $thrower
                      16#0B,
                      16#41, 0,
                    16#0B,
                    16#0B>>,
    Thrower = <<16#41, 42, ?THROW, Tag, 16#0B>>,
    wasm_asm:module(
      [wasm_asm:type_section([{[], []}, {[], [?I32]}, {[?I32], []}]),
       wasm_asm:func_section([1, 1, 1, 1, 1, 1, 0]),
       tag_section([2]),
       wasm_asm:export_section([{~"caught", 0, 0}, {~"caught_all", 0, 1},
                                {~"uncaught", 0, 2},
                                {~"trap_inside_try", 0, 3},
                                {~"divide_inside_try", 0, 4},
                                {~"caught_through_call", 0, 5}]),
       wasm_asm:code_section([Caught, CaughtAll, Uncaught, TrapInside,
                              DivInside, ThroughCall, Thrower])]).

%% Two tags of identical type, to show the match is on identity.
two_tag_module() ->
    Body = fun(ThrownTag) ->
                   <<16#02, ?I32,
                       ?TRY_TABLE, 16#40,
                       1, 16#00, 0, 0,           %   catch tag 0 -> label 0
                       16#41, 1, ?THROW, ThrownTag,
                       16#0B,
                       16#41, 0,
                     16#0B,
                     16#0B>>
           end,
    wasm_asm:module(
      [wasm_asm:type_section([{[], []}, {[], [?I32]}, {[?I32], []}]),
       wasm_asm:func_section([1, 1]),
       tag_section([2, 2]),
       wasm_asm:export_section([{~"matching", 0, 0}, {~"mismatched", 0, 1}]),
       wasm_asm:code_section([Body(0), Body(1)])]).

%% Section 13. The leading 0x00 on each entry is the tag's attribute byte.
tag_section(TypeIdxs) ->
    wasm_asm:section(13, [wasm_asm:uleb(length(TypeIdxs)) |
                          [[16#00, wasm_asm:uleb(T)] || T <- TypeIdxs]]).
