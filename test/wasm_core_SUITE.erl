%% @doc What generated code is allowed to name, and how much of it there can be.
%%
%% Every case here is about the atom table. It is node-wide and never reclaimed,
%% so a compiler that derives a name from a module's own bytes is a permanent
%% leak that a remote attacker controls the tap on. `wasm_code_slots' makes that
%% argument for module names by writing sixteen of them out; these are the ones
%% that cannot be written out, so the argument has to be made by test instead.
-module(wasm_core_SUITE).

-compile([export_all, nowarn_export_all]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").
-include_lib("wasm/include/wasm.hrl").
-include_lib("wasm/include/wasm_exec.hrl").
-include_lib("wasm/include/wasm_validate.hrl").
-include_lib("wasm/include/wasm_memory.hrl").

-define(NEEDS_QJS, [the_bounds_cover_the_real_modules,
                    the_subset_covers_a_measured_share_of_the_real_modules]).

%% The QuickJS build is fetched, not committed: it is 1.8 MB of somebody
%% else's program. The cases that read it skip when it is absent, the same way
%% `wasm_lang_SUITE' does, rather than failing with `enoent' five times.
init_per_testcase(Case, Config) ->
    case lists:member(Case, ?NEEDS_QJS) andalso not filelib:is_regular(qjs()) of
        true ->
            {skip, "no QuickJS build: run scripts/fetch-qjs-fixture.sh"};
        false ->
            Config
    end.

end_per_testcase(_Case, _Config) -> ok.

qjs() ->
    filename:join([wasm_spec_runner:fixtures_dir(), "lang", "qjs.wasm"]).

all() ->
    [units_of_a_group_call_each_other_directly,
     the_pools_are_bounded_by_what_the_source_says,
     every_name_is_distinct,
     a_name_past_the_bound_is_refused_rather_than_created,
     naming_every_slot_of_every_pool_creates_no_further_atoms,
     compiling_new_shapes_of_code_creates_no_atoms,
     the_bounds_cover_the_real_modules,
     every_supported_operation_reaches_an_implementation,
     a_refusal_says_which_kind_of_refusal_it_is,
     the_subset_covers_a_measured_share_of_the_real_modules,
     a_generated_function_computes_what_the_interpreter_computes,
     a_hot_instance_runs_compiled_and_answers_the_same,
     the_memory_field_indices_match_the_record,
     every_memory_access_agrees_with_the_interpreter,
     every_access_over_an_image_agrees_with_the_interpreter,
     every_access_to_a_native_memory_agrees_with_the_interpreter,
     a_unit_is_right_on_a_memory_of_another_kind,
     a_unit_for_a_native_memory_carries_no_cache,
     a_memory_the_module_fixes_is_reached_without_the_cache,
     every_access_to_a_fixed_memory_agrees_with_the_interpreter,
     a_fixed_unit_is_right_on_a_memory_that_grows,
     two_loads_in_one_call_agree_with_the_interpreter,
     two_loads_one_call_cannot_take_stay_two,
     a_caller_with_a_stale_generation_is_refused,
     compilation_does_not_block_the_call_that_triggers_it,
     everything_that_can_fail_falls_back_to_the_interpreter,
     the_core_you_can_read_is_the_core_that_is_compiled,
     a_dump_of_one_function_names_that_function,
     each_function_gets_the_calling_convention_its_callees_allow,
     calls_across_the_conventions_answer_what_the_interpreter_answers,
     a_compiled_recursion_traps_at_the_interpreters_depth,
     a_frame_that_ends_its_body_builds_no_continuation,
     a_continuation_takes_only_the_locals_its_construct_writes,
     a_continuation_leaves_out_a_local_that_is_dead,
     a_local_read_after_a_construct_is_never_left_out,
     a_continuation_with_one_call_is_not_a_function,
     a_continuation_that_has_to_stay_a_function_does,
     locals_a_function_never_touches_do_not_bound_it,
     an_unsigned_shift_by_a_constant_is_not_wrapped_wrongly,
     an_unsigned_i64_comparison_reads_the_sign,
     a_narrow_load_into_an_i64_is_in_range,
     a_bounded_product_is_not_wrapped,
     only_a_call_that_can_recurse_counts_the_depth,
     an_endless_recursion_traps_in_generated_code,
     every_i32_operation_agrees_in_either_form,
     an_i32_crosses_every_boundary_unchanged,
     fib_compiles_to_one_mask_per_result,
     a_frame_holds_its_values_in_the_form_their_type_needs,
     a_block_result_is_not_converted_on_its_way_out,
     an_i32_load_gives_its_value_in_the_form_its_readers_need,
     f64_arithmetic_agrees_inline_and_through_the_helper,
     a_table_call_reaches_every_kind_of_target,
     a_table_call_to_another_instance_still_crosses,
     a_read_only_call_into_another_instance_stores_nothing,
     a_call_that_changes_another_instance_stores_its_state,
     a_function_that_uses_a_shared_global_compiles,
     a_shared_global_is_one_value_across_compiled_instances,
     a_table_call_into_the_unit_is_a_local_dispatch,
     a_table_nothing_can_change_is_resolved_when_compiled].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(wasm),
    Config.

end_per_suite(_) -> ok.

%%% --------------------------------------------------------------- cases ---

the_pools_are_bounded_by_what_the_source_says(_) ->
    #{max_funs := F, max_frames := K} = wasm_core:limits(),
    ?assertEqual(F + K, length(wasm_core:atoms())).

every_name_is_distinct(_) ->
    %% Two frames sharing a name along one nesting path would make a branch
    %% resolve to the wrong continuation, and Core would accept it: an inner
    %% `letrec' binding shadows an outer one rather than complaining.
    All = wasm_core:atoms(),
    ?assertEqual(length(All), length(lists:usort(All))).

a_name_past_the_bound_is_refused_rather_than_created(_) ->
    #{max_funs := F, max_frames := K} = wasm_core:limits(),
    ?assertError({limit, too_many_functions}, wasm_core:fun_name(F)),
    ?assertError({limit, too_deeply_nested}, wasm_core:frame_name(K)),
    %% And the last legal one still works, so the bound is off by nothing.
    ?assert(is_atom(wasm_core:fun_name(F - 1))),
    ?assert(is_atom(wasm_core:frame_name(K - 1))).

naming_every_slot_of_every_pool_creates_no_further_atoms(_) ->
    %% The property the whole design exists for. Names are shared by every
    %% generated module, so compiling a thousand modules costs the same atoms as
    %% compiling one, and that number is a literal in `wasm_core'.
    #{max_funs := F, max_frames := K} = wasm_core:limits(),
    _ = wasm_core:atoms(),                       % pool built before counting
    Before = erlang:system_info(atom_count),
    [_ = wasm_core:fun_name(N) || N <- lists:seq(0, F - 1)],
    [_ = wasm_core:frame_name(N) || N <- lists:seq(0, K - 1)],
    ?assertEqual(Before, erlang:system_info(atom_count)).

%% The same property through the OTP compiler, over code of many shapes. A
%% guest's code decides how many continuations a function has and how many
%% arguments each takes. The compiler names what it lifts out of a function
%% after those and a counter, and each name is an atom the node keeps, so while
%% the compiler did the lifting every new shape compiled added atoms: about 60
%% for each block a guest JIT made, with nothing bounding the total. The
%% generator lifts them itself now, under pool names.
compiling_new_shapes_of_code_creates_no_atoms(_) ->
    Compile = fun(K) ->
                      {I, Unit, Sigs, TSigs} = unit_of(blocks_in_a_row(K)),
                      {ok, _} = wasm_core:module('wasm_code_0', Unit, Sigs,
                                                 TSigs),
                      ok = wasm:destroy(I)
              end,
    ok = Compile(1),                 % the compiler's own atoms, loaded once
    Before = erlang:system_info(atom_count),
    [ok = Compile(K) || K <- lists:seq(2, 30)],
    Grew = erlang:system_info(atom_count) - Before,
    ct:log("atoms added over 29 shapes: ~b", [Grew]),
    %% Some slack for whatever else the node interns meanwhile.
    ?assert(Grew < 5).

%% A function of `K' blocks in a row, the Jth writing J locals, so that each
%% continuation takes a different number of them.
blocks_in_a_row(K) ->
    I = fun integer_to_list/1,
    Blocks = [["block\n",
               [["local.get 0 i64.const ", I(J), " i64.add local.set ", I(L),
                 "\n"] || L <- lists:seq(1, J)],
               "local.get 0 i64.eqz br_if 0\nend\n"]
              || J <- lists:seq(1, K)],
    Sum = [["local.get ", I(L), " i64.add\n"] || L <- lists:seq(1, K)],
    iolist_to_binary(
      ["(module (func (export \"f\") (param i64) (result i64) (local",
       lists:duplicate(K, " i64"), ")\n", Blocks, "local.get 0\n", Sum,
       "))"]).

the_bounds_cover_the_real_modules(_) ->
    %% The bounds came from `bench/paths/subset.erl' over these two modules, and
    %% this is what says they still do. A module past a bound is interpreted
    %% rather than mis-compiled, so this failing is a coverage loss and not a
    %% correctness one -- but it should fail loudly rather than quietly stop
    %% compiling QuickJS.
    #{max_funs := MaxF, max_frames := MaxK, max_arity := MaxA} =
        wasm_core:limits(),
    [begin
         {Funs, Nesting, Arity} = shape(Parts),
         ct:log("~p: ~p functions, nesting ~p, arity bound ~p",
                [Parts, Funs, Nesting, Arity]),
         ?assert(Funs =< MaxF),
         ?assert(Nesting =< MaxK),
         ?assert(Arity =< MaxA)
     end || Parts <- [["plugin", "plugin.wasm"], ["lang", "qjs.wasm"]]].

every_supported_operation_reaches_an_implementation(_) ->
    %% The property that makes routing through `wasm_exec' worth it: generated
    %% code and the interpreter share one implementation of every operation, so
    %% they cannot diverge. This says there are no gaps in that sharing -- an
    %% operation `supported/1' accepts and `op1/2' or `op2/3' has no clause for
    %% would be a `function_clause' out of generated code at run time.
    [begin
         R = try apply_op(Op, N) catch C:E -> {C, E} end,
         ?assert(R =/= error orelse ct:fail({no_implementation, Op})),
         ?assertNotMatch({error, function_clause}, R)
     end || {Op, N} <- wasm_core:ops()].

%% Operands that are legal for every operation in the set, including the ones
%% that trap: a divisor of one divides, and a shift of one shifts. The arity
%% comes from `wasm_core:ops/0` rather than from a list here, so an operation
%% added to the wrong table is a failure and not a silent pass.
apply_op(Op, 2) -> wasm_exec:op2(Op, a(Op), b(Op));
apply_op(Op, 1) -> wasm_exec:op1(Op, a(Op)).

a(Op) -> case takes_float(Op) of true -> 6.0; false -> 6 end.
b(Op) -> case takes_float(Op) of true -> 1.0; false -> 1 end.

%% What an operation *consumes*, which is not always what it is named for. A
%% conversion is named for its result: `f64.convert_i32_u` takes an integer and
%% `i32.trunc_f64_s` takes a float, and feeding either the wrong one is a
%% `function_clause` that says nothing about whether the operation is
%% implemented.
takes_float(Op) ->
    S = atom_to_list(Op),
    Named = lists:prefix("f32_", S) orelse lists:prefix("f64_", S),
    FromInt = lists:prefix("f32_convert", S) orelse lists:prefix("f64_convert", S)
        orelse Op =:= f32_reinterpret_i32 orelse Op =:= f64_reinterpret_i64,
    FromFloat = lists:prefix("i32_trunc", S) orelse lists:prefix("i64_trunc", S)
        orelse Op =:= i32_reinterpret_f32 orelse Op =:= i64_reinterpret_f64,
    (Named andalso not FromInt) orelse FromFloat.

a_refusal_says_which_kind_of_refusal_it_is(_) ->
    %% Force-eligible mode has to tell an expected fallback from a generator
    %% defect, and `false' cannot.
    Fn = #fn{nparams = 1, defaults = []},
    ?assertMatch({ok, #{shape := pure, nesting := 0}},
                 wasm_core:can_compile(Fn, [{local_get, 0}, {i32_const, 1},
                                            i32_add])),
    ?assertMatch({ok, #{shape := reads}},
                 wasm_core:can_compile(Fn, [{i32_load, {2, 0, 0}}])),
    ?assertMatch({ok, #{shape := writes}},
                 wasm_core:can_compile(Fn, [{global_set, 0}])),
    %% A direct call is in the subset and makes the function stateful.
    ?assertMatch({ok, #{shape := writes}},
                 wasm_core:can_compile(Fn, [{local_get, 0}, {call, 3}])),
    %% An indirect one is not, and nesting is where a shallow walk would miss it.
    ?assertMatch({unsupported, {return_call, 1}},
                 wasm_core:can_compile(Fn, [{return_call, 1}])),
    ?assertMatch({unsupported, {return_call, 1}},
                 wasm_core:can_compile(Fn, [{block, 0, 0, [{return_call, 1}],
                                             {[], []}}])),
    #{max_frames := MaxK} = wasm_core:limits(),
    ?assertMatch({limit, too_deeply_nested},
                 wasm_core:can_compile(Fn, nest(MaxK))),
    ?assertMatch({limit, too_many_locals},
                 wasm_core:can_compile(#fn{nparams = 200, defaults = []},
                                       [{local_get, 0}])).

nest(0) -> [nop];
%% The compiler's IR: each frame carries its types.
nest(N) -> [{block, 0, 0, nest(N - 1), {[], []}}].

the_subset_covers_a_measured_share_of_the_real_modules(_) ->
    %% Not a threshold, a record. `bench/paths/subset.erl' predicted 10.3% of
    %% QuickJS functions without calls, and this is the same claim made by the
    %% code that will actually decide it. The two disagreeing means the
    %% analysis and the oracle have drifted.
    [begin
         {Ok, Unsupported, Limit} = classify(Parts),
         Total = Ok + Unsupported + Limit,
         ct:log("~p: ~p of ~p compilable (~.1f%), ~p unsupported, ~p over a limit",
                [Parts, Ok, Total, Ok * 100 / Total, Unsupported, Limit]),
         ?assert(Ok > 0)
     end || Parts <- [["plugin", "plugin.wasm"], ["lang", "qjs.wasm"]]].

classify(Parts) ->
    {ok, Bin} = file:read_file(
                  filename:join([wasm_spec_runner:fixtures_dir() | Parts])),
    {ok, M} = wasm:compile(Bin),
    {ok, I} = wasm:instantiate(M, wasi_preview1:imports(#{})),
    R = lists:foldl(
          fun(F, {A, B, C}) ->
                  case wasm_core:can_compile(F, wasm_instance:compiler_ir(F, I)) of
                      {ok, _} -> {A + 1, B, C};
                      {unsupported, _} -> {A, B + 1, C};
                      {limit, _} -> {A, B, C + 1}
                  end
          end, {0, 0, 0},
          [F || F <- tuple_to_list(I#inst.funcs), is_record(F, fn)]),
    ok = wasm:destroy(I),
    R.

a_generated_function_computes_what_the_interpreter_computes(_) ->
    %% The whole vertical slice: wasm IR to Core Erlang to `compile:forms/2' to
    %% `code:load_binary/3' to a call, against the interpreter running the same
    %% function on the same arguments.
    %%
    %% Hand-written rather than taken from a fixture, because a case has to say
    %% which construct it is exercising: a loop with a back edge, a block with a
    %% result crossing its boundary, a branch out of two frames, a jump table,
    %% and a trap.
    %% Flat rather than folded, so the operand order a case depends on is
    %% written down instead of inferred.
    Cases =
        [{"loop with a back edge",
          ~"(func (export \"f\") (param i32) (result i32) (local i32)
              block loop
                local.get 0 i32.eqz br_if 1
                local.get 1 local.get 0 i32.add local.set 1
                local.get 0 i32.const 1 i32.sub local.set 0
                br 0
              end end
              local.get 1)",
          [[0], [1], [10], [100]], same},
         {"operands below a frame's base",
          ~"(func (export \"f\") (param i32) (result i32)
              i32.const 100
              block (result i32)
                i32.const 7 local.get 0 br_if 0
                drop i32.const 9
              end
              i32.add)",
          [[0], [1], [-1]], same},
         {"a branch out of two frames",
          ~"(func (export \"f\") (param i32) (result i32)
              block (result i32)
                block
                  local.get 0 i32.eqz br_if 0
                  i32.const 42 br 1
                end
                i32.const 7
              end)",
          [[0], [1]], same},
         {"a jump table",
          ~"(func (export \"f\") (param i32) (result i32)
              block block block block
                local.get 0 br_table 0 1 2 3
              end i32.const 1 return
              end i32.const 2 return
              end i32.const 3 return
              end i32.const 4)",
          [[0], [1], [2], [3], [99], [-1]], same},
         {"division, which traps",
          ~"(func (export \"f\") (param i32 i32) (result i32)
              local.get 0 local.get 1 i32.div_s)",
          [[10, 3], [-10, 3], [1, 0], [-2147483648, -1]], same},
         {"select and the unary operations",
          ~"(func (export \"f\") (param i32) (result i32)
              local.get 0 i32.clz
              local.get 0 i32.popcnt
              local.get 0 i32.eqz
              select)",
          [[0], [1], [255], [-1]], same},
         {"a function that returns nothing",
          ~"(func (export \"f\") (param i32) local.get 0 drop)",
          [[0], [7]], same},
         {"memory, read and written",
          ~"(memory 1)
            (func (export \"f\") (param i32) (result i32)
              i32.const 8 local.get 0 i32.store
              i32.const 8 i32.load
              i32.const 9 i32.load8_u
              i32.add)",
          [[0], [1], [65535], [-1]], same},
         {"a load out of bounds, which traps",
          ~"(memory 1)
            (func (export \"f\") (param i32) (result i32)
              local.get 0 i32.load)",
          [[0], [65532], [65533], [1000000]], same},
         {"a call, compiled to compiled",
          ~"(func $add (param i32 i32) (result i32)
              local.get 0 local.get 1 i32.add)
            (func (export \"f\") (param i32) (result i32)
              local.get 0 i32.const 5 call $add
              i32.const 2 call $add)",
          [[0], [1], [-1]], same},
         {"a call into a function the compiler refused",
          ~"(table 1 funcref)
            (func $uncompilable (param i32) (result i32)
              local.get 0 table.get 0 ref.is_null)
            (func (export \"f\") (param i32) (result i32)
              local.get 0 call $uncompilable i32.const 10 i32.add)",
          [[0]], same},
         {"recursion, which must trap rather than exhaust the heap",
          ~"(func $rec (param i32) (result i32)
              local.get 0 i32.const 1 i32.add call $rec)
            (func (export \"f\") (param i32) (result i32)
              local.get 0 call $rec)",
          [[0]], same},
         {"an indirect call, and the traps it raises",
          ~"(type $t (func (param i32) (result i32)))
            (table 3 funcref)
            (elem (i32.const 1) $a $b)
            (func $a (type $t) local.get 0 i32.const 1 i32.add)
            (func $b (type $t) local.get 0 i32.const 2 i32.mul)
            (func (export \"f\") (param i32) (result i32)
              i32.const 7 local.get 0 call_indirect (type $t))",
          %% 0 is a null element, 1 and 2 are the two functions, 3 is past the
          %% end of the table. Every one of those is a different answer.
          [[1], [2], [0], [3], [-1]], same},
         {"a global written inside a loop",
          ~"(global $g (mut i32) (i32.const 0))
            (func (export \"f\") (param i32) (result i32)
              block loop
                local.get 0 i32.eqz br_if 1
                global.get $g local.get 0 i32.add global.set $g
                local.get 0 i32.const 1 i32.sub local.set 0
                br 0
              end end
              global.get $g)",
          [[0], [1], [10]], fresh},
         {"memory.fill, and the length that runs off the end",
          ~"(memory 1)
            (func (export \"f\") (param i32) (result i32)
              i32.const 65532 local.get 0 local.get 0 memory.fill
              i32.const 65532 i32.load)",
          %% 4 fills the last four bytes exactly; 5 is one past the end and
          %% traps. The byte written is the parameter truncated, which is what
          %% says the `band 16#FF' happens on both paths.
          [[0], [1], [4], [5], [255], [258], [-1]], same},
         {"memory.copy, overlapping and at the boundary",
          ~"(memory 1)
            (func (export \"f\") (param i32) (result i32)
              i32.const 0 i32.const 16909060 i32.store
              i32.const 2 i32.const 0 local.get 0 memory.copy
              i32.const 0 i32.load)",
          [[0], [1], [4], [65534], [65535]], same},
         {"memory.copy of nothing, past the end",
          %% The clause that was found skipping its bounds check when the
          %% length is zero. 65536 is the first address past a one-page memory
          %% and is still in range for an empty copy; 65537 is not.
          ~"(memory 1)
            (func (export \"f\") (param i32) (result i32)
              local.get 0 i32.const 0 i32.const 0 memory.copy
              i32.const 1)",
          [[0], [65536], [65537], [-1]], same},
         {"memory.init and data.drop",
          ~"(memory 1)
            (data \"hello\")
            (func (export \"f\") (param i32) (result i32)
              i32.const 32 i32.const 0 local.get 0 memory.init 0
              i32.const 32 i32.load8_u)",
          %% The segment is five bytes, so 6 traps.
          [[0], [1], [5], [6]], same},
         {"a dropped segment is empty rather than absent",
          ~"(memory 1)
            (data \"hello\")
            (func (export \"f\") (param i32) (result i32)
              i32.const 32 i32.const 0 i32.const 5 memory.init 0
              data.drop 0
              i32.const 32 local.get 0 i32.const 0 memory.init 0
              i32.const 32 i32.load8_u)",
          %% A zero-length init from a dropped segment is legal; any other
          %% length traps, because the segment is now empty.
          [[0], [1]], same},
         {"memory.size and memory.grow",
          ~"(memory 1 4)
            (func (export \"f\") (param i32) (result i32)
              local.get 0 memory.grow
              memory.size i32.add)",
          %% 3 grows to the declared maximum, 4 is one past it and answers -1
          %% rather than trapping, which is what the specification requires.
          [[0], [1], [3], [4], [-1]], fresh},
         {"the integer to f64 conversions, which are inlined",
          %% The four `wasm_core:inline1/1` open-codes rather than calling
          %% `wasm_exec:op1/2`. Signed and unsigned must differ on a negative
          %% input, which is exactly what the parameter masking that was
          %% reverted got wrong, and the i64 pair must round the way `float/1`
          %% rounds once the value stops being exact.
          ~"(func (export \"f\") (param i32) (result f64)
              local.get 0 f64.convert_i32_s
              local.get 0 f64.convert_i32_u
              f64.add
              local.get 0 i64.extend_i32_s f64.convert_i64_s f64.add
              local.get 0 i64.extend_i32_s f64.convert_i64_u f64.add)",
          [[0], [1], [-1], [-2147483648], [2147483647], [1234567]], same},
         {"float arithmetic, and the values Erlang cannot hold",
          %% Division by zero is an infinity rather than a trap, zero over zero
          %% is a NaN, and both are values this runtime represents
          %% symbolically. A compiled path that used Erlang arithmetic directly
          %% would raise `badarith` on all three.
          ~"(func (export \"f\") (param f64 f64) (result f64)
              local.get 0 local.get 1 f64.div
              local.get 0 local.get 1 f64.mul f64.add
              local.get 0 local.get 1 f64.min f64.add)",
          [[1.0, 2.0], [1.0, 0.0], [0.0, 0.0], [-1.0, 0.0],
           [1.0e308, 10.0], [-0.0, 0.0]], same},
         {"float comparisons, which answer i32",
          ~"(func (export \"f\") (param f64 f64) (result i32)
              local.get 0 local.get 1 f64.lt
              local.get 0 local.get 1 f64.ge i32.add
              local.get 0 local.get 1 f64.eq i32.add)",
          [[1.0, 2.0], [2.0, 1.0], [1.0, 1.0], [0.0, -0.0]], same},
         {"f64 loaded and stored",
          ~"(memory 1)
            (func (export \"f\") (param f64) (result f64)
              i32.const 16 local.get 0 f64.store
              i32.const 16 f64.load
              local.get 0 f64.sub
              f64.abs)",
          [[0.0], [1.5], [-1.5], [1.0e300]], same},
         {"truncation, which traps rather than saturating",
          %% `i32.trunc_f64_s` of a value outside the range traps, and of a NaN
          %% traps as well. The saturating form answers a value for both, and
          %% the two must not be confused.
          ~"(func (export \"f\") (param f64) (result i32)
              local.get 0 i32.trunc_f64_s)",
          [[1.5], [-1.5], [0.0], [2147483648.0], [-2147483904.0]], same}],
    [check(Name, Src, Args, How) || {Name, Src, Args, How} <- Cases].

check(Name, Src, ArgSets, How) -> check(Name, Src, ArgSets, How, #{}).

%% `memory' is the kind of memory 0 the instances are given, and `unit' what
%% the generated code is built for (`wasm_core:forms/10'): each the ordinary
%% one unless said, so that a case can put either on the other. `quality' is
%% the compiler's, `full' unless said.
check(Name, Src, ArgSets, How, Kinds) ->
    Wat = iolist_to_binary(["(module ", Src, ")"]),
    {ok, P} = wasm_wat:module(Wat),
    {ok, M} = wasm_validate:module(P),
    IOpts = case Kinds of
                #{memory := MemKind} -> #{memory_opts => #{0 => #{kind => MemKind}}};
                _ -> #{}
            end,
    {ok, I} = wasm:instantiate(M, #{}, IOpts),
    #{~"f" := {func, Target}} = I#inst.exports,

    %% The whole compilable set, as production compiles it, so that a call from
    %% one compiled function to another is a local call and a call to one the
    %% compiler refused is a crossing.
    Fns = [F || F <- tuple_to_list(I#inst.funcs), is_record(F, fn)],
    Eligible = [{F, wasm_instance:compiler_ir(F, I)} || F <- Fns],
    Unit = [{Pos, F#fn.idx, F, IR}
            || {Pos, {F, IR}} <- lists:enumerate(
                                   0, [X || {F, IR} = X <- Eligible,
                                            element(1, wasm_core:can_compile(F, IR))
                                                =:= ok])],
    Sigs = maps:from_list([{F#fn.idx, {F#fn.nparams, F#fn.nresults}} || F <- Fns]),
    %% What production hands the generator, static tables included.
    TSigs = wasm_jit:tsigs(I),
    ct:log("~s: ~p of ~p functions compiled", [Name, length(Unit), length(Fns)]),
    %% Without this a case whose subject the generator quietly refused still
    %% passes, having compared the interpreter against itself. Two cases below
    %% do contain a function that must be refused, but never the exported one.
    ?assert(lists:keymember(Target, 2, Unit)
            orelse ct:fail({not_compiled, Name})),

    Mod = 'wasm_code_0',
    {ok, Bin} = wasm_core:module(Mod, Unit, Sigs, TSigs,
                                 maps:get(quality, Kinds, full), 0, undefined,
                                 Mod, #{},
                                 #{single_chunk => maps:get(unit, Kinds, undefined)}),
    {module, Mod} = code:load_binary(Mod, "generated", Bin),

    [begin
         %% `same' reads the state afresh each time: the interpreted call may
         %% have written a global, and the compiled call has to start from the
         %% state the interpreted one did.
         %%
         %% `fresh' gives each side its own instance, for the operations whose
         %% effect is not confined to the `#mut{}'. A mutable i32 or i64
         %% global no other module sees is one: it is a slot, written in
         %% place, so a case whose answer depends on its earlier value runs
         %% `fresh'. `memory.grow' is the other:
         %% the page count lives in `wasm_keeper', so growing twice from one
         %% starting state answers 1 and then 2, and the two sides would differ
         %% while both being right.
         {Ii, Ic} = pair(How, M, I, IOpts),
         Mut = wasm_instance:mut(Ic),
         Want = try wasm:call(Ii, ~"f", Args) catch C:E -> {C, E} end,
         %% Zero is the caller's depth and zero is the generation this module
         %% was built for, which `wasm_core:module/4` uses when nothing has
         %% claimed a slot.
         Got = try Mod:invoke(Ic, Mut, Target, Args, 0, 0)
               catch throw:{wasm_error, #{kind := K}} -> {trap, K} end,
         ct:log("~s ~p: interpreted ~p, compiled ~p", [Name, Args, Want, Got]),
         case Want of
             %% `Rs' is bound, so this is an equality check on the results and
             %% not merely a shape. The `#mut{}' the compiled path hands back
             %% is not read here; what a lost write costs is
             %% `every_memory_access_agrees_with_the_interpreter'.
             {ok, Rs} -> ?assertMatch({ok, Rs, _}, Got);
             {error, #{kind := Kind}} -> ?assertEqual({trap, Kind}, Got)
         end,
         [ok = wasm:destroy(X) || How =:= fresh, X <- [Ii, Ic]]
     end || Args <- ArgSets],
    _ = code:purge(Mod), _ = code:delete(Mod), _ = code:purge(Mod),
    ok = wasm:destroy(I).

pair(same, _M, I, _IOpts) -> {I, I};
pair(fresh, M, _I, IOpts) ->
    {ok, A} = wasm:instantiate(M, #{}, IOpts),
    {ok, B} = wasm:instantiate(M, #{}, IOpts),
    {A, B}.

a_hot_instance_runs_compiled_and_answers_the_same(_) ->
    %% End to end through the public API: the same instance, the same calls, one
    %% run interpreted and one that goes hot and compiles itself.
    Wat = ~"(module (memory 1) (global $g (mut i32) (i32.const 0))
              (func (export \"f\") (param i32) (result i32) (local i32)
                block loop
                  local.get 0 i32.eqz br_if 1
                  global.get $g local.get 0 i32.add global.set $g
                  local.get 0 i32.const 1 i32.sub local.set 0
                  br 0
                end end
                i32.const 4 global.get $g i32.store
                i32.const 4 i32.load))",
    %% One module, instantiated repeatedly. The hotness counter is per module,
    %% keyed on identity, and a module built from text takes a fresh identity
    %% every time it is validated -- so eight builds would never get hot, which
    %% is correct and is not what this case is about.
    M = build(Wat),
    Want = [run(M, #{}, N) || N <- lists:seq(1, 8)],

    %% Compilation happens off the calling process, so the calls that make a
    %% module hot are *not* the calls that run compiled: they interpret, which
    %% is the whole point of doing it that way. This waits for the module to
    %% arrive and then calls again, which is what an embedder warming an
    %% instance would do.
    ok = wasm_jit:reset_counts(),
    Opts = #{compile => true, compile_after => 3},
    Got = [run(M, Opts, N) || N <- lists:seq(1, 8)],
    ?assertEqual(Want, Got),

    {ok, I} = wasm:instantiate(M, #{}, Opts),
    ok = wasm_jit:await(I, 30000),
    Warm = [wasm:call(I, ~"f", [N]) || N <- lists:seq(1, 8)],
    ok = wasm:destroy(I),
    %% One instance, so the global a compiled call writes has to persist into
    %% the next call the way an interpreted one does. `f(n)' adds the first `n'
    %% integers to it, so the answers are the running sums of those: the
    %% tetrahedral numbers, `n(n+1)(n+2)/6'. A compiled `global.set' that did
    %% not thread would answer the triangular numbers instead, and both are
    %% `{ok, [_]}'.
    ?assertEqual([{ok, [N * (N + 1) * (N + 2) div 6]} || N <- lists:seq(1, 8)],
                 Warm),

    #{compiled := C, entered := E} = wasm_jit:counts(),
    ct:log("compiled ~p functions, entered generated code ~p times", [C, E]),
    %% The point of counting: every failure in this design falls back, so a
    %% green run proves nothing unless generated code was actually reached.
    ?assert(C > 0),
    ?assert(E > 0),
    wasm_test_slots:reset().

the_memory_field_indices_match_the_record(_) ->
    %% Generated code reads a memory handle directly rather than calling in for
    %% every access, so it indexes the record by literal. A literal that
    %% disagreed with the record would read the wrong field and corrupt memory
    %% rather than fail, which is the one way this optimisation could go wrong
    %% quietly. Adding a field to `#mem{}` fails here instead.
    ?assertEqual(#{chunks => ?MEM_CHUNKS, pages => ?MEM_PAGES,
                   pages_ref => ?MEM_PAGES_REF, chunks_ref => ?MEM_CHUNKS_REF,
                   shift => ?MEM_SHIFT, img_bytes => ?MEM_IMG_BYTES,
                   image => ?MEM_IMAGE, tab => ?MEM_TAB, arena => ?MEM_ARENA,
                   kind => ?MEM_KIND,
                   nif => ?MEM_NIF, size => ?MEM_SIZE},
                 wasm_memory:field_indices()).

every_memory_access_agrees_with_the_interpreter(_) ->
    %% Two implementations of one rule, pinned together.
    %%
    %% `wasm_core:decode/3` and `encode/2` generate the widening that
    %% `wasm_exec:decode_loaded/3` and `encode_stored/2` perform, and they cannot
    %% be merged because one builds Core and the other runs. Everything else in
    %% this project keeps one implementation so the paths cannot drift; here the
    %% only thing that can say they have not is a test.
    %%
    %% Every load and every store, against patterns chosen to catch a wrong
    %% width or a missing sign extension: the sign bit of each width, all ones,
    %% and values that straddle a 64-bit word boundary and so take the
    %% interpreter's path in generated code rather than the inline one.
    Addrs = [0, 1, 3, 4, 7, 8, 13, 65528],
    Vals = [0, 1, -1, 127, 128, 255, 256, 32767, 32768, 65535,
            2147483647, -2147483648, 16#7FFFFFFF, 16#DEADBEEF],
    [check(io_lib:format("~s at ~p", [Op, A]), roundtrip_wat(Op, A),
           [[V] || V <- Vals], same)
     || Op <- ["i32.load", "i32.load8_s", "i32.load8_u", "i32.load16_s",
               "i32.load16_u", "i64.load8_s", "i64.load16_u", "i64.load32_s"],
        A <- Addrs],
    ok.

%% Every store and every load, at each of the sixteen offsets on either side of
%% a 4 KiB page boundary and of the end of an image, over a memory laid on an
%% image: the first page is the image's, the second is ordinary memory after
%% it. The interpreter and generated code start from the same image, run the
%% same store, and must then agree on every load and on every byte.
every_access_over_an_image_agrees_with_the_interpreter(_) ->
    Image = << <<((I * 13) band 16#FF)>> || I <- lists:seq(0, 65535) >>,
    Stores = [{"i32.store", i32, 16#89ABCDEF}, {"i32.store8", i32, 16#1FF},
              {"i32.store16", i32, 16#8001}, {"i64.store", i64, -2},
              {"i64.store8", i64, 16#80}, {"i64.store16", i64, 16#FFFE},
              {"i64.store32", i64, 16#80000001}, {"f32.store", f32, -1.5},
              {"f64.store", f64, 2.25}],
    Loads = ["i32.load", "i32.load8_s", "i32.load8_u", "i32.load16_s",
             "i32.load16_u", "i64.load", "i64.load8_s", "i64.load8_u",
             "i64.load16_s", "i64.load16_u", "i64.load32_s", "i64.load32_u",
             "f32.load", "f64.load"],
    Addrs = [B + D || B <- [4096, 65536], D <- lists:seq(-16, 15)],
    %% A unit that takes memory 0 for one array, on a memory restored over
    %% an image, which is not one: every access goes to the helper. A
    %% restored memory of one page is a single chunk with an image, the case
    %% the image test on entry is for.
    [over_image(A, Stores, Loads, Image, Single, 2)
     || Single <- [undefined, fixed], A <- Addrs],
    [over_image(4096 + D, Stores, Loads, Image, fixed, 1)
     || D <- lists:seq(-16, 15)],
    ok.

over_image(A, Stores, Loads, Image, Single, Pages) ->
    Src = iolist_to_binary(
            ["(memory ", integer_to_list(Pages), ")\n",
             [["(func (export \"", S, "\") (param ", atom_to_list(T), ") i32.const ",
               integer_to_list(A), " local.get 0 ", S, ")\n"]
              || {S, T, _} <- Stores],
             [["(func (export \"", L, "\") (result ", lists:sublist(L, 3),
               ") i32.const ", integer_to_list(A), " ", L, ")\n"]
              || L <- Loads]]),
    {ok, P} = wasm_wat:module(iolist_to_binary(["(module ", Src, ")"])),
    {ok, M} = wasm_validate:module(P),
    Opts = #{memory_opts => #{0 => #{image => wasm_memory:image_of(Image)}}},
    {ok, I0} = wasm:instantiate(M, #{}, Opts),
    Fns = [F || F <- tuple_to_list(I0#inst.funcs), is_record(F, fn)],
    Unit = [{Pos, F#fn.idx, F, wasm_instance:compiler_ir(F, I0)}
            || {Pos, F} <- lists:enumerate(0, Fns)],
    Sigs = maps:from_list([{F#fn.idx, {F#fn.nparams, F#fn.nresults}} || F <- Fns]),
    Mod = 'wasm_code_0',
    {ok, Bin} = wasm_core:module(Mod, Unit, Sigs, #{}, full, 0, undefined, Mod,
                                 #{}, #{single_chunk => Single}),
    {module, Mod} = code:load_binary(Mod, "generated", Bin),
    ok = wasm:destroy(I0),
    [begin
         {ok, Ii} = wasm:instantiate(M, #{}, Opts),
         {ok, Ic} = wasm:instantiate(M, #{}, Opts),
         %% Thirteen other pages made private first, so the page under test
         %% lands in a slot well into its arena chunk, where reading the
         %% table entry wrongly would land on the wrong slot.
         [ok = wasm:write_memory(X, Pg * 4096 + 2048, <<Pg>>)
          || X <- [Ii, Ic], Pg <- lists:seq(2, 14)],
         Target = fun(Name) ->
                          #{Name := {func, X}} = Ic#inst.exports, X
                  end,
         {ok, []} = wasm:call(Ii, list_to_binary(S), [V]),
         {ok, [], Mut} = Mod:invoke(Ic, wasm_instance:mut(Ic),
                                    Target(list_to_binary(S)), [V], 0, 0),
         ok = wasm_instance:set_mut(Ic, Mut),
         [begin
              {ok, Want} = wasm:call(Ii, list_to_binary(L), []),
              {ok, Got, _} = Mod:invoke(Ic, wasm_instance:mut(Ic),
                                        Target(list_to_binary(L)), [], 0, 0),
              ?assertEqual({A, S, L, Want}, {A, S, L, Got})
          end || L <- Loads],
         ?assertEqual({A, S, wasm:read_memory(Ii, 0, Pages * 65536)},
                      {A, S, wasm:read_memory(Ic, 0, Pages * 65536)}),
         [ok = wasm:destroy(X) || X <- [Ii, Ic]]
     end || {S, _T, V} <- Stores],
    _ = code:purge(Mod), _ = code:delete(Mod), _ = code:purge(Mod),
    ok.

%% Store the parameter and read it back through `Op`, so one module exercises
%% the store path and the load path at a known address.
roundtrip_wat(Op, Addr) ->
    iolist_to_binary(
      ["(memory 1)\n",
       "(func (export \"f\") (param i64) (result i64)\n",
       "  i32.const ", integer_to_list(Addr), " local.get 0 i64.store\n",
       "  i32.const ", integer_to_list(Addr), " ", Op,
       case lists:prefix("i32", Op) of true -> " i64.extend_i32_s"; false -> "" end,
       ")"]).

%% Sixteen bytes of a pattern, one store of the width under test over them,
%% and the two words read back: what the store wrote, and that it wrote
%% nothing else.
store_wat(Op, Addr) ->
    Value = case Op of
                "f64.store" -> " local.get 0 f64.reinterpret_i64 ";
                "f32.store" -> " local.get 0 i32.wrap_i64 f32.reinterpret_i32 ";
                "i32." ++ _ -> " local.get 0 i32.wrap_i64 ";
                _ -> " local.get 0 "
            end,
    iolist_to_binary(
      ["(memory 1)\n",
       "(func (export \"f\") (param i64) (result i64)\n",
       "  i32.const 0 i64.const 0x5a5a5a5a5a5a5a5a i64.store\n",
       "  i32.const 8 i64.const 0x5a5a5a5a5a5a5a5a i64.store\n",
       "  i32.const ", integer_to_list(Addr), Value, Op, "\n",
       "  i32.const 0 i64.load i32.const 8 i64.load i64.const 1 i64.rotl i64.xor)"]).

native_loads() ->
    ["i32.load", "i32.load8_s", "i32.load8_u", "i32.load16_s", "i32.load16_u",
     "i64.load", "i64.load8_s", "i64.load8_u", "i64.load16_s", "i64.load16_u",
     "i64.load32_s", "i64.load32_u", "f64.load i64.reinterpret_f64",
     "f32.load i32.reinterpret_f32 i64.extend_i32_u"].

native_stores() ->
    ["i32.store", "i32.store8", "i32.store16", "i64.store", "i64.store8",
     "i64.store16", "i64.store32", "f64.store", "f32.store"].

native_values() ->
    [[V] || V <- [0, 1, -1, 127, 128, 255, 256, 32767, 32768, 65535,
                  2147483647, -2147483648, 16#DEADBEEF, 16#7FF0000000000001,
                  (1 bsl 59) - 1, 1 bsl 59, -(1 bsl 59), (1 bsl 63) - 1,
                  -(1 bsl 63)]].

%% A unit built for a memory 0 the memory library holds calls the library for
%% each access, and the library answers a value in the form it is held in.
%% Every load and every store against the interpreter on the same kind of
%% memory, inside the page, across its end and past it, where the call
%% answers `oob' and the helper gives the trap.
every_access_to_a_native_memory_agrees_with_the_interpreter(_) ->
    case wasm_mem_nif:available() of
        false ->
            {skip, "the memory NIF is not built"};
        true ->
            Native = #{memory => native, unit => native},
            [check(io_lib:format("native ~s at ~p", [Op, A]),
                   roundtrip_wat(Op, A), native_values(), fresh, Native)
             || Op <- native_loads(),
                A <- [0, 1, 3, 4, 7, 8, 13, 65528, 65529, 65533, 65535, 65536]],
            [check(io_lib:format("native ~s at ~p", [Op, A]),
                   store_wat(Op, A), native_values(), fresh, Native)
             || Op <- native_stores(), A <- [0, 1, 3, 4, 5, 7, 8, 9, 12, 15]],
            ok
    end.

%% Generated code reads one kind of memory inline, and a memory of another
%% kind is still read right: its handle holds nothing the code can take for
%% its own, the access takes the helper, and the helper asks the memory.
%% Each kind of unit on the other kind of memory. The stored bytes read back
%% a word at a time are what would differ if either took the other's layout.
a_unit_is_right_on_a_memory_of_another_kind(_) ->
    case wasm_mem_nif:available() of
        false ->
            {skip, "the memory NIF is not built"};
        true ->
            [begin
                 [check(io_lib:format("~p ~s at ~p", [Kinds, Op, A]),
                        roundtrip_wat(Op, A), native_values(), fresh, Kinds)
                  || Op <- ["i32.load", "i32.load8_s", "i64.load",
                            "i64.load16_u", "i64.load32_s"],
                     A <- [0, 3, 8, 13, 65533, 65536]],
                 [check(io_lib:format("~p ~s at ~p", [Kinds, Op, A]),
                        store_wat(Op, A), native_values(), fresh, Kinds)
                  || Op <- ["i32.store", "i32.store8", "i64.store",
                            "i64.store16", "i64.store32"],
                     A <- [0, 1, 4, 5, 8, 9]]
             end || Kinds <- [#{memory => native},     % ordinary unit
                              #{unit => native}]],     % ordinary memory
            ok
    end.

%% A memory 0 that is one array for its whole life has no translation cache
%% in the code that reaches it: no miss functions, nothing carried for it.
%% `wasm_jit' decides which memories those are; each case here is on one side
%% of that line, and a memory on the wrong side shows in the dump.
a_memory_the_module_fixes_is_reached_without_the_cache(_) ->
    Body = ~"(func (export \"f\") (param i32) (result i32)
               local.get 0 local.get 0 i32.store local.get 0 i32.load)",
    Misses = fun(Mem) ->
                     Wat = iolist_to_binary(["(module ", Mem, " ", Body, ")"]),
                     {ok, I} = wasm:instantiate(build(Wat), #{}, #{}),
                     Text = unicode:characters_to_list(wasm_jit:dump(I)),
                     ok = wasm:destroy(I),
                     %% The cache's miss functions take nine or ten
                     %% arguments; the out-of-line access of a fixed
                     %% memory, two or three.
                     re:run(Text, "'wasm_m_[a-z0-9_]+'/(9|10) =") =/= nomatch
             end,
    %% Kept to itself, within one chunk, never grown: no cache.
    ?assertNot(Misses(~"(memory 1)")),
    ?assertNot(Misses(~"(memory 16)")),
    %% Its type fixes it: no cache, exported or not.
    ?assertNot(Misses(~"(memory (export \"m\") 32 32)")),
    %% Exported, more than one chunk, no pages, or grown: the cache.
    ?assert(Misses(~"(memory (export \"m\") 1)")),
    ?assert(Misses(~"(memory 17)")),
    ?assert(Misses(~"(memory 0 1)")),
    ?assert(Misses(~"(memory 1) (func (export \"g\") (result i32)
                        i32.const 1 memory.grow)")),
    ok.

%% Every load and store on a memory 0 the unit takes for one array, against
%% the interpreter, at both qualities: inside the page, across its end and
%% past it, and straddling a word, where the access goes to the helper.
every_access_to_a_fixed_memory_agrees_with_the_interpreter(_) ->
    [begin
         Fixed = #{unit => fixed, quality => Q},
         [check(io_lib:format("fixed ~s at ~p, ~s", [Op, A, Q]),
                roundtrip_wat(Op, A), native_values(), fresh, Fixed)
          || Op <- native_loads(),
             A <- [0, 1, 3, 4, 7, 8, 13, 65528, 65529, 65533, 65535, 65536]],
         [check(io_lib:format("fixed ~s at ~p, ~s", [Op, A, Q]),
                store_wat(Op, A), native_values(), fresh, Fixed)
          || Op <- native_stores(),
             A <- [0, 1, 3, 4, 5, 7, 8, 9, 12, 15]]
     end || Q <- [full, baseline]],
    ok.

%% A unit that takes memory 0 for one array stays right when the memory grows
%% past its chunk, during the call and before the next one: what the function
%% bound on entry falls short of the memory, and the rest is the helper's.
a_fixed_unit_is_right_on_a_memory_that_grows(_) ->
    Src = ~"(memory 1)
            (func (export \"f\") (param i64) (result i64)
              i32.const 65528 local.get 0 i64.store
              i32.const 20 memory.grow drop
              i32.const 655360 local.get 0 i64.const 3 i64.mul i64.store
              i32.const 655360 i64.load
              i32.const 65528 i64.load i64.add
              i32.const 1310712 i64.load i64.add)",
    [check(io_lib:format("fixed, growing, ~s", [Q]), Src, native_values(),
           fresh, #{unit => fixed, quality => Q})
     || Q <- [full, baseline]],
    ok.

%% Two `i64.load's that follow each other are one call on a native memory.
%% Each shape the generator takes, with each address inside the memory, at its
%% last eight bytes, across its end and past it: the first out of bounds, the
%% second, both. On an ordinary memory the same unit's call answers `oob' every
%% time, so there the two loads one by one are what is compared.
two_loads_in_one_call_agree_with_the_interpreter(_) ->
    case wasm_mem_nif:available() of
        false ->
            {skip, "the memory NIF is not built"};
        true ->
            Addrs = [0, 8, 13, 65528, 65529, 65535, 65536, 16#FFFFFFF9],
            Args = [[0], [1], [-1], [1 bsl 40]],
            [check(io_lib:format("~p ~s ~p ~p", [Kinds, Shape, A1, A2]),
                   pair_wat(Shape, A1, A2), Args, fresh, Kinds)
             || Kinds <- [#{memory => native, unit => native}, #{unit => native}],
                Shape <- [stack, local, under, offsets],
                A1 <- Addrs, A2 <- Addrs],
            %% Both out of bounds: the trap is the first load's, by its address.
            [?assertEqual({Kinds, Shape, trap_of(interpreted, pair_wat(Shape, 65531, 65534), Kinds)},
                          {Kinds, Shape, trap_of(compiled, pair_wat(Shape, 65531, 65534), Kinds)})
             || Kinds <- [#{memory => native, unit => native}, #{unit => native}],
                Shape <- [stack, local, under]],
            ok
    end.

%% What cannot be one call stays two, each case right only if it does: a
%% division that traps before a second load that is out of bounds, a store
%% the second load reads, a second address made from the first result, a first
%% result used before the second load, and a second address read from the
%% local the first result went to.
two_loads_one_call_cannot_take_stay_two(_) ->
    case wasm_mem_nif:available() of
        false ->
            {skip, "the memory NIF is not built"};
        true ->
            Native = #{memory => native, unit => native},
            Args = [[0], [1], [8], [-1]],
            [check(io_lib:format("~s ~p ~p", [Shape, A1, A2]),
                   pair_wat(Shape, A1, A2), Args, fresh, Native)
             || Shape <- [divides, stores, chases, uses, reads_the_local],
                A1 <- [0, 16, 65528, 65530], A2 <- [8, 65528, 65530, 65536]],
            %% A division by zero between the two, and both loads out of
            %% bounds: the first load's trap, not the division's.
            ?assertEqual(trap_of(interpreted, pair_wat(divides, 65531, 65534), Native, [0]),
                         trap_of(compiled, pair_wat(divides, 65531, 65534), Native, [0])),
            ok
    end.

pair_wat(Shape, A1, A2) ->
    Body = case Shape of
               stack ->
                   "i32.const ~b i64.load i32.const ~b i64.load "
                   "i64.const 3 i64.mul i64.add local.get 0 i64.xor";
               local ->
                   "i32.const ~b i64.load local.set 1 "
                   "i32.const ~b i64.load local.set 2 "
                   "local.get 1 local.get 2 i64.const 3 i64.mul i64.add local.get 0 i64.xor";
               %% The first result stays under another value.
               under ->
                   "i32.const ~b i64.load local.get 0 i32.const ~b i64.load "
                   "i64.add i64.const 5 i64.mul i64.xor";
               %% Each load with an offset of its own.
               offsets ->
                   "i32.const ~b i64.load offset=16 i32.const ~b i64.load offset=8 "
                   "i64.const 3 i64.mul i64.add local.get 0 i64.xor";
               divides ->
                   "i32.const ~b i64.load i32.const ~b "
                   "i32.const 1 local.get 0 i32.wrap_i64 i32.div_u i32.add i64.load "
                   "i64.const 3 i64.mul i64.add";
               stores ->
                   "i32.const ~b i64.load i32.const 16 local.get 0 i64.store "
                   "i32.const ~b i64.load i64.const 3 i64.mul i64.add";
               chases ->
                   "i32.const ~b i64.load i32.wrap_i64 i32.const 0xfff8 i32.and "
                   "i32.const ~b i32.add i64.load";
               uses ->
                   "i32.const ~b i64.load i64.const 7 i64.mul "
                   "i32.const ~b i64.load i64.add";
               reads_the_local ->
                   "i32.const ~b i64.load local.set 1 "
                   "local.get 1 i32.wrap_i64 i32.const 0xfff8 i32.and "
                   "i32.const ~b i32.add i64.load local.get 1 i64.add"
           end,
    iolist_to_binary(
      ["(memory 1)\n",
       "(func (export \"f\") (param i64) (result i64) (local i64 i64)\n",
       "  i32.const 0 i64.const 0x1122334455667788 i64.store\n",
       "  i32.const 8 i64.const 24 i64.store\n",
       "  i32.const 16 i64.const -40 i64.store\n",
       "  i32.const 24 i64.const 0x7fffffffffffffff i64.store\n",
       "  i32.const 65528 i64.const -2 i64.store\n",
       io_lib:format(Body, [A1, A2]), ")"]).

%% The trap of one call, with the address it names: `check/5' compares the
%% kind alone.
trap_of(Tier, Src, Kinds) -> trap_of(Tier, Src, Kinds, [1]).

trap_of(Tier, Src, Kinds, Args) ->
    Wat = iolist_to_binary(["(module ", Src, ")"]),
    {ok, P} = wasm_wat:module(Wat),
    {ok, M} = wasm_validate:module(P),
    IOpts = case Kinds of
                #{memory := MemKind} -> #{memory_opts => #{0 => #{kind => MemKind}}};
                _ -> #{}
            end,
    {ok, I} = wasm:instantiate(M, #{}, IOpts),
    #{~"f" := {func, Target}} = I#inst.exports,
    Err = case Tier of
              interpreted ->
                  {error, E} = wasm:call(I, ~"f", Args),
                  E;
              compiled ->
                  Fns = [F || F <- tuple_to_list(I#inst.funcs), is_record(F, fn)],
                  Unit = [{Pos, F#fn.idx, F, wasm_instance:compiler_ir(F, I)}
                          || {Pos, F} <- lists:enumerate(0, Fns)],
                  Sigs = maps:from_list([{F#fn.idx, {F#fn.nparams, F#fn.nresults}}
                                         || F <- Fns]),
                  Mod = 'wasm_code_0',
                  {ok, Bin} = wasm_core:module(
                                Mod, Unit, Sigs, wasm_jit:tsigs(I), full, 0,
                                undefined, Mod, #{},
                                #{single_chunk => maps:get(unit, Kinds, undefined)}),
                  {module, Mod} = code:load_binary(Mod, "generated", Bin),
                  E = try Mod:invoke(I, wasm_instance:mut(I), Target, Args, 0, 0) of
                          Other -> {no_trap, Other}
                      catch throw:{wasm_error, E0} -> E0
                      end,
                  _ = code:purge(Mod), _ = code:delete(Mod), _ = code:purge(Mod),
                  E
          end,
    ok = wasm:destroy(I),
    ct:log("~p ~p: ~p", [Tier, Kinds, Err]),
    %% The interpreter adds the function it was in.
    #{class := Class, kind := Kind, ctx := Ctx} = Err,
    {Class, Kind, maps:remove(func, Ctx)}.

%% The region of a native memory never moves, so a function binds it once and
%% its continuations carry no translation cache: the loop below passes its two
%% locals and the state, where the same loop on an ordinary memory passes the
%% six values of the cache as well.
a_unit_for_a_native_memory_carries_no_cache(_) ->
    case wasm_mem_nif:available() of
        false ->
            {skip, "the memory NIF is not built"};
        true ->
            %% Exported, so the ordinary unit keeps its translation cache:
            %% a memory the module kept to itself would have none.
            Wat = ~"(module (memory (export \"m\") 1)
              (func (export \"f\") (param i32) (result i32) (local i32)
                loop $l
                  local.get 0 i32.const 4 i32.mul local.get 0 i32.store
                  local.get 1 local.get 0 i32.const 4 i32.mul i32.load i32.add
                  local.set 1
                  local.get 0 i32.const 1 i32.sub local.tee 0
                  br_if $l
                end
                local.get 1))",
            Dump = fun(IOpts) ->
                       {ok, I} = wasm:instantiate(build(Wat), #{}, IOpts),
                       Text = unicode:characters_to_list(wasm_jit:dump(I)),
                       ok = wasm:destroy(I),
                       {match, Ms} = re:run(Text, "'wasm_k_[0-9]+'/([0-9]+) =",
                                            [global, {capture, all_but_first, list}]),
                       {Text, lists:max([list_to_integer(A) || [A] <- Ms])}
                   end,
            {Ordinary, Wide} = Dump(#{}),
            {Native, Narrow} = Dump(#{memory_opts => #{0 => #{kind => native}}}),
            ?assertEqual(nomatch, string:find(Ordinary, "wasm_mem_nif")),
            ?assertNotEqual(nomatch, string:find(Native, "'wasm_mem_nif':'ld32'")),
            ?assertNotEqual(nomatch, string:find(Native, "'wasm_mem_nif':'st32'")),
            ?assertEqual(nomatch, string:find(Native, "'atomics'")),
            ct:log("widest continuation: ordinary ~b, native ~b", [Wide, Narrow]),
            ?assertEqual(6, Wide - Narrow),
            check_module(native_loop, Wat, [[1], [2], [100]])
    end.

a_caller_with_a_stale_generation_is_refused(_) ->
    %% What makes a code slot safe to reuse.
    %%
    %% A caller reads a slot, decides which module it means, and only then
    %% calls. In that window the slot can be refilled, and nothing outside the
    %% callee can close it: a call lease is not atomic with the call, and
    %% `code:soft_purge/1` cannot see a process that has not entered yet. It
    %% also cannot see one at all, because it only purges code already marked
    %% old, which is a second reason not to build safety on it.
    %%
    %% So the generated module carries the slot generation it was built for and
    %% checks it. A caller that was overtaken holds an older one and is told
    %% `stale`, which means interpret. Without this it would run the new
    %% module's function at the old module's index, which is the wrong function
    %% and would answer rather than fail.
    Src = ~"(func (export \"f\") (param i32) (result i32)
              local.get 0 i32.const 1 i32.add)",
    Wat = iolist_to_binary(["(module ", Src, ")"]),
    {ok, P} = wasm_wat:module(Wat),
    {ok, M} = wasm_validate:module(P),
    {ok, I} = wasm:instantiate(M, #{}),
    #{~"f" := {func, Target}} = I#inst.exports,
    Fns = [F || F <- tuple_to_list(I#inst.funcs), is_record(F, fn)],
    Unit = [{Pos, F#fn.idx, F, wasm_instance:compiler_ir(F, I)}
            || {Pos, F} <- lists:enumerate(0, Fns)],
    Sigs = maps:from_list([{F#fn.idx, {F#fn.nparams, F#fn.nresults}} || F <- Fns]),
    Mod = 'wasm_code_0',
    {ok, Bin} = wasm_core:module(Mod, Unit, Sigs, #{}, full, 7),
    {module, Mod} = code:load_binary(Mod, "generated", Bin),
    Mut = wasm_instance:mut(I),

    %% The generation it was built for.
    ?assertMatch({ok, [42], _}, Mod:invoke(I, Mut, Target, [41], 0, 7)),
    %% Any other, whether the slot moved on or a caller remembered an older one.
    ?assertEqual({error, stale}, Mod:invoke(I, Mut, Target, [41], 0, 8)),
    ?assertEqual({error, stale}, Mod:invoke(I, Mut, Target, [41], 0, 6)),
    _ = code:purge(Mod), _ = code:delete(Mod), _ = code:purge(Mod),
    ok = wasm:destroy(I).

compilation_does_not_block_the_call_that_triggers_it(_) ->
    %% The defect this asynchrony exists for. Compiling QuickJS takes 46
    %% seconds; doing that inside whichever call happened to be the hot one
    %% makes the tier a latency defect however fast the code it produces is.
    %%
    %% Asserted as a bound on the *triggering* call rather than on wall time in
    %% general, because the machine this runs on carries a load average that
    %% moves by 3x. The margin is wide for the same reason.
    M = build(~"(module (func (export \"f\") (param i32) (result i32)
                  local.get 0 i32.const 1 i32.add))"),
    Opts = #{compile => true, compile_after => 1},
    {ok, I} = wasm:instantiate(M, #{}, Opts),
    {Us, {ok, [1]}} = timer:tc(fun() -> wasm:call(I, ~"f", [0]) end),
    ct:log("the call that made it hot took ~p us", [Us]),
    ?assert(Us < 200000),
    ok = wasm_jit:await(I, 30000),
    ?assertEqual({ok, [1]}, wasm:call(I, ~"f", [0])),
    ok = wasm:destroy(I),
    wasm_test_slots:reset().

everything_that_can_fail_falls_back_to_the_interpreter(_) ->
    %% Each of these is a refusal the tier is built to make, and every one has
    %% to still answer correctly rather than fail.
    Uncompilable = build(~"(module (table 1 funcref)
                      (func (export \"f\") (param i32) (result i32)
                        local.get 0 table.get 0 ref.is_null))"),
    Compilable = build(~"(module (func (export \"f\") (param i32) (result i32)
                     local.get 0 i32.const 1 i32.add))"),
    ok = wasm_jit:reset_counts(),

    %% Nothing in the module is in the subset.
    ?assertEqual(run(Uncompilable, #{}, 0),
                 run(Uncompilable, #{compile => true, compile_after => 1}, 0)),
    ?assertEqual(0, maps:get(compiled, wasm_jit:counts())),

    %% Finite fuel is interpreted, because charging it round a compiled loop
    %% gives back what compiling it bought.
    ?assertEqual(run(Compilable, #{}, 5),
                 run(Compilable, #{compile => true, compile_after => 1,
                                   fuel => 1000000}, 5)),
    ?assertEqual(0, maps:get(entered, wasm_jit:counts())),

    %% And with the tier simply off, which is the default.
    ?assertEqual({ok, [6]}, run(Compilable, #{}, 5)),
    ?assertEqual(0, maps:get(entered, wasm_jit:counts())),
    wasm_test_slots:reset().

%% The dump is only worth having if it shows the tree that actually runs.
%%
%% `module/6` calls `forms/5` and compiles what it answers, so the two agree by
%% construction rather than by convention. This is what stops that being undone
%% later by somebody adding a step to one path and not the other: build a unit,
%% compile it both ways, and require the same bytes.
%% A module split by hand into a group of three units, so that every kind of
%% call crosses from one unit into another: a pure callee, a mutually
%% recursive pair split across two units, a stateful callee, a table call to
%% each, and a trap raised two units away. Each answers what the interpreter
%% does, and a recursion that runs through two units is bounded at the same
%% depth.
%%
%% The calls are direct, in the callee's own convention: the head's Core names
%% its peers' functions and never `wasm_exec:shard_call/8', and each unit
%% exports what another calls. Fails on the parent, which had neither
%% `wasm_core:group/4' nor a way to call a peer but through `shard_call/8'.
units_of_a_group_call_each_other_directly(_) ->
    {I, Unit, Sigs, _} = unit_of(group_wat()),
    TSigs = wasm_jit:tsigs(I),
    Of = fun(Ixs) ->
             [{P, Idx, F, IR} || {P, {_, Idx, F, IR}}
                  <- lists:enumerate(0, [U || {_, Idx, _, _} = U <- Unit,
                                              lists:member(Idx, Ixs)])]
         end,
    %% Entries in the head, the pair split between the other two.
    Parts = [Of([5, 6, 7, 8]), Of([0, 1, 3]), Of([2, 4])],
    Mods = [wasm_code_0, wasm_code_1, wasm_code_2],
    Groups = wasm_core:group(Parts, Mods, Sigs, TSigs),
    Nexts = [wasm_code_1, wasm_code_2, undefined],
    Cores = [begin
                 {ok, C} = wasm_core:forms(M, P, Sigs, TSigs, 0, N, wasm_code_0,
                                           #{}, full, undefined, G),
                 C
             end || {{P, M}, {N, G}} <- lists:zip(lists:zip(Parts, Mods),
                                                  lists:zip(Nexts, Groups))],
    Text = lists:flatten(core_pp:format(hd(Cores))),
    ?assertEqual(nomatch, string:find(Text, "shard_call")),
    ?assertNotEqual(nomatch, string:find(Text, "'wasm_code_1':'wasm_f_")),
    %% $even (1) is in unit 1 and $odd (2) in unit 2, and each calls the other.
    ?assert(lists:member(1, maps:get(exported, lists:nth(2, Groups)))),
    ?assert(lists:member(2, maps:get(exported, lists:nth(3, Groups)))),
    [begin
         {ok, M, B} = compile:forms(C, [from_core, binary, return_errors]),
         {module, M} = code:load_binary(M, "generated", B)
     end || C <- Cores],
    try
        Calls = [{5, ~"direct", [N]} || N <- [0, 1, 6, 7]]
            ++ [{6, ~"deep", [N]} || N <- [10, 11, 100000]]
            ++ [{7, ~"table", [Ix, 9]} || Ix <- [0, 1, 2, 3, 4]]
            ++ [{8, ~"boom", [N]} || N <- [0, 2]],
        [begin
             Want = case wasm:call(I, Name, Args) of
                        {ok, Rs} -> {ok, Rs};
                        {error, #{kind := K}} -> {trap, K}
                    end,
             Got = try wasm_code_0:invoke(I, wasm_instance:mut(I), Idx, Args,
                                          0, 0) of
                       {ok, Rs1, _} -> {ok, Rs1}
                   catch throw:{wasm_error, #{kind := K1}} -> {trap, K1}
                   end,
             ?assertEqual({Name, Args, Want}, {Name, Args, Got})
         end || {Idx, Name, Args} <- Calls]
    after
        [begin _ = code:purge(M), _ = code:delete(M), _ = code:purge(M) end
         || M <- Mods],
        ok = wasm:destroy(I)
    end.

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

the_core_you_can_read_is_the_core_that_is_compiled(_) ->
    {I, Unit, Sigs, TSigs} = unit_of(~"(module
        (memory 1)
        (func (export \"f\") (param i32) (result i32)
          local.get 0 i32.const 7 i32.shr_u
          local.get 0 i32.load i32.add))"),

    {ok, Core} = wasm_core:forms(wasm_code_0, Unit, Sigs, TSigs, 0),
    {ok, Direct, Bin1} = compile:forms(Core, [from_core, binary, return_errors]),
    ?assertEqual(wasm_code_0, Direct),
    {ok, Bin2} = wasm_core:module(wasm_code_0, Unit, Sigs, TSigs, full, 0),

    %% On the *code*, not on the bytes. `module/6` runs the compiler in a
    %% process it spawns itself, which needs `no_spawn_compiler_process`, and
    %% that option is recorded in the `compile_info` chunk. So the two binaries
    %% differ by one atom of metadata and by nothing else, and asserting raw
    %% equality would only be asserting that this runtime never passes the
    %% compiler an option.
    %%
    %% `beam_lib:md5/1` is the code, which is what this case is about: a step
    %% added to one path and not the other changes it, and the option does not.
    ?assertEqual(beam_lib:md5(Bin2), beam_lib:md5(Bin1)),

    %% And the metadata difference is exactly the one option, so a second one
    %% appearing later is a failure rather than a shrug.
    ?assertEqual([no_spawn_compiler_process],
                 compile_options(Bin2) -- compile_options(Bin1)),
    ?assertEqual([], compile_options(Bin1) -- compile_options(Bin2)),

    %% And the rendered text is Core Erlang naming the entry point every caller
    %% goes through, not an opaque term printed with `~p`.
    Text = unicode:characters_to_list(wasm_jit:dump(I)),
    ?assert(string:find(Text, "'invoke'/6") =/= nomatch),
    ?assert(string:find(Text, "module") =/= nomatch),
    ok = wasm:destroy(I).

compile_options(Bin) ->
    {ok, {_Mod, [{compile_info, Info}]}} =
        beam_lib:chunks(Bin, [compile_info]),
    proplists:get_value(options, Info, []).

%% A whole-module dump means counting positions to find the function you want.
%% Real modules have hundreds, so the index the module itself uses is what a
%% reader has to hand.
a_dump_of_one_function_names_that_function(_) ->
    {I, _, _, _} = unit_of(~"(module
        (func (export \"f\") (param i32) (result i32) local.get 0)
        (func (export \"g\") (param i32) (result i32) local.get 0 i32.const 1 i32.add))"),
    Whole = unicode:characters_to_list(wasm_jit:dump(I)),
    One = unicode:characters_to_list(wasm_jit:dump(I, 1)),
    ?assert(string:find(Whole, "'wasm_f_1'/1") =/= nomatch),
    %% Renumbered to position zero, because `fun_name/1` expects a dense range
    %% and filtering the middle out of a unit would otherwise leave a hole.
    ?assert(string:find(One, "'wasm_f_0'/1") =/= nomatch),
    ?assert(string:find(One, "'wasm_f_1'/1") =:= nomatch),
    ?assertEqual({error, nothing_to_compile}, wasm_jit:dump(I, 99)),
    ok = wasm:destroy(I).

%% An instance and the compiler inputs derived from it, which is what
%% `wasm_jit:generate/5` assembles before it calls the generator.
unit_of(Wat) ->
    M = build(Wat),
    {ok, I} = wasm:instantiate(M, #{}, #{}),
    Fns = [F || F <- tuple_to_list(I#inst.funcs), is_record(F, fn)],
    Eligible = [{F, wasm_instance:compiler_ir(F, I)} || F <- Fns],
    Unit = [{Pos, F#fn.idx, F, IR} || {Pos, {F, IR}} <- lists:enumerate(0, Eligible)],
    Sigs = maps:from_list([{Idx, {F#fn.nparams, F#fn.nresults}}
                           || {Idx, F} <- lists:enumerate(0, tuple_to_list(I#inst.funcs)),
                              is_record(F, fn)]),
    {I, Unit, Sigs, #{}}.

functype_of(#functype{} = T) -> T;
functype_of(#subtype{body = #functype{} = T}) -> T;
functype_of(_) -> none.

build(Wat) ->
    {ok, P} = wasm_wat:module(Wat),
    {ok, M} = wasm_validate:module(P),
    M.

%% One instance per call, so the hotness counter -- which is per module -- is
%% what makes it compile rather than a long-lived instance.
run(M, Opts, N) ->
    {ok, I} = wasm:instantiate(M, #{}, Opts),
    R = wasm:call(I, ~"f", [N]),
    ok = wasm:destroy(I),
    R.


%%% ------------------------------------------------------------- helpers ---


shape(Parts) ->
    {ok, Bin} = file:read_file(
                  filename:join([wasm_spec_runner:fixtures_dir() | Parts])),
    {ok, M} = wasm:compile(Bin),
    {ok, I} = wasm:instantiate(M, wasi_preview1:imports(#{})),
    Fns = [F || F <- tuple_to_list(I#inst.funcs), is_record(F, fn)],
    Nesting = lists:max([0 | [nesting(wasm_instance:compiler_ir(F, I))
                              || F <- Fns]]),
    %% A continuation carries the frame's locals plus whatever operands are live
    %% across its boundary, so its arity is bounded by params plus locals plus
    %% the operand height the validator already recorded.
    Ctx = wasm_validate:context(M),
    Heights = [height(annotation(Ctx, F)) || F <- M#module.funcs],
    Arity = lists:max([0 | [A + H
                            || {F, H} <- lists:zip(by_index(Fns), Heights),
                               A <- [F#fn.nparams + length(F#fn.defaults)]]]),
    ok = wasm:destroy(I),
    {length(Fns), Nesting, Arity}.

%% `#fn.idx' counts imports first and `#module.funcs' holds only the defined
%% ones, so line them up by index rather than assuming an offset.
by_index(Fns) ->
    [F || {_, F} <- lists:sort([{F#fn.idx, F} || F <- Fns])].

%% A function's annotated body. A large module decoded from bytes keeps the
%% bytes and not the heights, and validating the body again gives them.
annotation(_Ctx, #func{body = {validated, Ann}}) -> Ann;
annotation(Ctx, #func{type = T} = F) ->
    FT = (element(T + 1, Ctx#ctx.types))#subtype.body,
    wasm_validate_code:function(Ctx, FT, F).

height({validated, Ann}) -> height(Ann);
height(L) when is_list(L) -> lists:max([0 | [height(I) || I <- L]]);
height({H, I}) when is_integer(H) -> max(H, height(I));
height({H, _B, I}) when is_integer(H) -> max(H, height(I));
height({block, _, Body}) -> height(Body);
height({loop, _, Body}) -> height(Body);
height({if_, _, T, E}) -> max(height(T), height(E));
height({try_table, _, _, Body}) -> height(Body);
height(_) -> 0.

nesting(L) when is_list(L) -> lists:max([0 | [nesting(I) || I <- L]]);
nesting({block, _, _, B}) -> 1 + nesting(B);
nesting({loop, _, _, B}) -> 1 + nesting(B);
nesting({try_table, _, _, _, B}) -> 1 + nesting(B);
nesting({if_, _, _, T, E}) -> 1 + max(nesting(T), nesting(E));
nesting(_) -> 0.

%%% --------------------------------------------------- calling conventions ---
%%
%% Inside a unit a function is called one of three ways (`wasm_core`'s
%% `classify/1`): pure `f(Args)`, calls-only `f(D, Max, Args)`, or stateful
%% `f(Inst, Mut, D, Max, Args)`. These cases read the arity of every generated
%% function head as well as the answer, so they prove which convention ran.

each_function_gets_the_calling_convention_its_callees_allow(_) ->
    %% Self-recursion with no state is calls-only: one parameter plus two.
    ?assertEqual(#{0 => 2}, heads(~"(module
        (func $fib (export \"f\") (param i32) (result i32)
          local.get 0 i32.const 2 i32.lt_u
          if (result i32) local.get 0
          else local.get 0 i32.const 1 i32.sub call $fib
               local.get 0 i32.const 2 i32.sub call $fib i32.add end))")),
    %% A chain reaching memory: `c' reads it, so `b' and `a', which reach it
    %% through calls, are stateful too; `d' calls nothing and stays pure.
    ?assertEqual(#{0 => 4, 1 => 4, 2 => 4, 3 => 1}, heads(~"(module
        (memory 1)
        (func $a (export \"f\") (param i32) (result i32)
          local.get 0 call $b local.get 0 call $d i32.add)
        (func $b (param i32) (result i32) local.get 0 call $c)
        (func $c (param i32) (result i32) local.get 0 i32.load)
        (func $d (param i32) (result i32) local.get 0 i32.const 1 i32.add))")),
    %% Mutual recursion with no state: both calls-only, decided together.
    ?assertEqual(#{0 => 2, 1 => 2}, heads(even_odd(~""))),
    %% The same pair where `odd' writes a global: both stateful.
    ?assertEqual(#{0 => 4, 1 => 4},
                 heads(even_odd(~"i32.const 1 global.set $g"))),
    %% An indirect call makes its caller stateful even if every target is
    %% pure.
    ?assertEqual(#{0 => 1, 1 => 4}, heads(~"(module
        (type $t (func (param i32) (result i32)))
        (table 1 funcref) (elem (i32.const 0) $p)
        (func $p (type $t) local.get 0 i32.const 1 i32.add)
        (func (export \"f\") (param i32) (result i32)
          local.get 0 i32.const 0 call_indirect (type $t)))")),
    %% A stateful caller of a calls-only callee: each keeps its own.
    ?assertEqual(#{0 => 2, 1 => 4}, heads(~"(module
        (memory 1)
        (func $r (param i32) (result i32)
          local.get 0 i32.eqz if (result i32) i32.const 0
          else local.get 0 i32.const 1 i32.sub call $r end)
        (func (export \"f\") (param i32) (result i32)
          local.get 0 call $r local.get 0 i32.load i32.add))")).

%% A call that leaves the unit (to a function the compiler refused) makes its
%% caller stateful. Checked through `check/4', whose unit leaves the refused
%% function out exactly as production does.
calls_across_the_conventions_answer_what_the_interpreter_answers(_) ->
    Cases =
        [{"calls-only to calls-only, one result", even_odd(~""),
          [[0], [1], [7], [10]], #{0 => 2, 1 => 2}},
         {"calls-only to pure, two results", ~"(module
            (func $two (param i32) (result i32 i32)
              local.get 0 local.get 0 i32.const 3 i32.mul)
            (func $c (param i32) (result i32 i32)
              local.get 0 i32.eqz if (result i32 i32) local.get 0 call $two
              else local.get 0 i32.const 1 i32.sub call $c end)
            (func (export \"f\") (param i32) (result i32 i32)
              local.get 0 call $c))", [[0], [3], [5]],
          #{0 => 1, 1 => 2, 2 => 2}},
         {"calls-only, no result", ~"(module
            (func $n (param i32)
              local.get 0 i32.eqz if else local.get 0 i32.const 1 i32.sub call $n end)
            (func (export \"f\") (param i32) local.get 0 call $n))",
          [[0], [4]], #{0 => 2, 1 => 2}},
         {"stateful to calls-only and to pure", ~"(module
            (memory 1)
            (func $r (param i32) (result i32)
              local.get 0 i32.eqz if (result i32) i32.const 0
              else local.get 0 i32.const 1 i32.sub call $r end)
            (func $p (param i32) (result i32 i32) local.get 0 local.get 0)
            (func (export \"f\") (param i32) (result i32)
              i32.const 4 local.get 0 i32.store
              local.get 0 call $r local.get 0 call $p i32.add i32.add
              i32.const 4 i32.load i32.add))", [[0], [2], [9]],
          #{0 => 2, 1 => 1, 2 => 4}},
         {"stateful to stateful, threading a global", ~"(module
            (global $g (mut i32) (i32.const 0))
            (func $s (param i32) (result i32)
              global.get $g local.get 0 i32.add global.set $g global.get $g)
            (func (export \"f\") (param i32) (result i32)
              local.get 0 call $s local.get 0 call $s i32.add))", [[1], [5]],
          #{0 => 4, 1 => 4}},
         {"stateful to stateful, two results", ~"(module
            (memory 1)
            (func $s (param i32) (result i32 i32)
              i32.const 0 local.get 0 i32.store
              i32.const 0 i32.load local.get 0 i32.const 1 i32.add)
            (func (export \"f\") (param i32) (result i32)
              local.get 0 call $s i32.sub))", [[0], [6]],
          #{0 => 4, 1 => 4}},
         {"an indirect call whose target is calls-only", ~"(module
            (type $t (func (param i32) (result i32)))
            (table 1 funcref) (elem (i32.const 0) $r)
            (func $r (type $t)
              local.get 0 i32.eqz if (result i32) i32.const 0
              else local.get 0 i32.const 1 i32.sub call $r end)
            (func (export \"f\") (param i32) (result i32)
              local.get 0 i32.const 0 call_indirect (type $t)))", [[0], [5]],
          #{0 => 2, 1 => 4}},
         {"a calls-only function entered from outside", ~"(module
            (func $fib (export \"f\") (param i32) (result i32)
              local.get 0 i32.const 2 i32.lt_u
              if (result i32) local.get 0
              else local.get 0 i32.const 1 i32.sub call $fib
                   local.get 0 i32.const 2 i32.sub call $fib i32.add end))",
          [[0], [1], [10], [20]], #{0 => 2}}],
    %% The heads first: the answers alone would pass under the old convention
    %% too, and this case is about which convention ran.
    [begin
         ?assertEqual({Name, Heads}, {Name, heads(Wat)}),
         check_module(Name, Wat, ArgSets)
     end || {Name, Wat, ArgSets, Heads} <- Cases].

%% `max_depth => 8' on the instance, compiled against interpreted: the same
%% answer below the limit, the same error at it, with the compiled side
%% proven to have run generated code.
a_compiled_recursion_traps_at_the_interpreters_depth(_) ->
    CallsOnly = ~"(module
        (func $r (export \"f\") (param i32) (result i32)
          local.get 0 i32.eqz if (result i32) i32.const 0
          else local.get 0 i32.const 1 i32.sub call $r i32.const 1 i32.add end))",
    Stateful = ~"(module
        (global $g (mut i32) (i32.const 0))
        (func $r (export \"f\") (param i32) (result i32)
          global.get $g i32.const 1 i32.add global.set $g
          local.get 0 i32.eqz if (result i32) i32.const 0
          else local.get 0 i32.const 1 i32.sub call $r i32.const 1 i32.add end))",
    ?assertEqual(#{0 => 2}, heads(CallsOnly)),
    ?assertEqual(#{0 => 4}, heads(Stateful)),
    [begin
         M = build(Wat),
         Opts = #{compile => true, compile_whole => true, compile_sync => true,
                  compile_after => 1, max_depth => 8},
         {ok, Ic} = wasm:instantiate(M, #{}, Opts),
         _ = wasm:call(Ic, ~"f", [0]),
         {ok, Ii} = wasm:instantiate(M, #{}, #{max_depth => 8}),
         [begin
              Want = wasm:call(Ii, ~"f", [N]),
              E0 = maps:get(entered, wasm_jit:counts()),
              Got = wasm:call(Ic, ~"f", [N]),
              ?assert(maps:get(entered, wasm_jit:counts()) > E0),
              ct:log("~p: interpreted ~p, compiled ~p", [N, Want, Got]),
              ?assertEqual(same_trap(Want), same_trap(Got))
          end || N <- [5, 6, 7, 8, 9, 20]],
         %% Both sides trap somewhere in that range.
         ?assertMatch({error, #{kind := call_stack_exhausted}},
                      wasm:call(Ic, ~"f", [20])),
         ok = wasm:destroy(Ic), ok = wasm:destroy(Ii)
     end || Wat <- [CallsOnly, Stateful]],
    ok.

%% A block, loop or if with nothing after it, whose exit takes exactly its
%% results, branches to that exit: no continuation is built for it. Each case
%% counts the continuations in the generated Core, so it fails on a generator
%% that still builds one, and checks the answers against the interpreter.
a_frame_that_ends_its_body_builds_no_continuation(_) ->
    Fib = ~"(module (func $fib (export \"f\") (param i32) (result i32)
          local.get 0 i32.const 2 i32.lt_u
          if (result i32) local.get 0
          else local.get 0 i32.const 1 i32.sub call $fib
               local.get 0 i32.const 2 i32.sub call $fib i32.add end))",
    FibThen = ~"(module (func $fib (export \"f\") (param i32) (result i32)
          local.get 0 i32.const 2 i32.lt_u
          if (result i32) local.get 0
          else local.get 0 i32.const 1 i32.sub call $fib
               local.get 0 i32.const 2 i32.sub call $fib i32.add end
          i32.const 0 i32.add))",
    %% The loop's own header is a continuation; the one after it is not.
    Loop = ~"(module (func (export \"f\") (param i32) (result i32) (local i32)
          loop $l (result i32)
            local.get 1 local.get 0 i32.add local.set 1
            local.get 0 i32.const 1 i32.sub local.tee 0
            br_if $l
            local.get 1
          end))",
    %% The inner block ends the outer one and forwards to the outer one's
    %% continuation; `br 1' and `br 0' reach the same place.
    Nested = ~"(module (global $g (mut i32) (i32.const 0))
        (func (export \"f\") (param i32) (result i32)
          block (result i32)
            block (result i32)
              global.get $g i32.const 1 i32.add global.set $g
              i32.const 10 local.get 0 br_if 1
              drop i32.const 20 local.get 0 i32.const 1 i32.add br_if 0
              drop i32.const 30
            end
          end
          global.get $g i32.add))",
    %% Two results, a trailing block of one: the block's continuation adds the
    %% operand below it, so it must stay.
    Below = ~"(module (func (export \"f\") (param i32) (result i32 i32)
          local.get 0
          block (result i32)
            local.get 0 i32.const 3 i32.mul local.get 0 br_if 0
            drop i32.const 7
          end))",
    ?assertEqual(0, conts(Fib)),
    ?assertEqual(1, conts(FibThen)),
    ?assertEqual(1, conts(Loop)),
    ?assertEqual(1, conts(Nested)),
    ?assertEqual(1, conts(Below)),
    %% The loop counts down to zero, so it takes positive arguments only.
    Small = [[0], [1], [2], [10]],
    [check_module(Name, Wat, Args)
     || {Name, Wat, Args} <- [{fib, Fib, Small}, {fib_then, FibThen, Small},
                              {loop, Loop, [[1], [2], [5]]},
                              {nested, Nested, [[0], [1], [-1], [5]]},
                              {below, Below, [[0], [1], [-1], [5]]}]],
    ok.

%% A continuation takes the locals its construct writes and the ones it reads
%% from outside, and nothing else. Before, every continuation took every local,
%% so a function of 40 locals made each one take 41 arguments; a guest JIT's
%% blocks declare 70 and write a dozen per branch, and those arguments were a
%% third of their code. This function touches six locals and each frame has at
%% most one result, so no continuation takes more than seven. The answers stay
%% the interpreter's, with branches out of nested frames.
a_continuation_takes_only_the_locals_its_construct_writes(_) ->
    Locals = lists:duplicate(40, " i64"),
    Wat = iolist_to_binary(
            ["(module (func (export \"f\") (param i64) (result i64) (local",
             Locals, ")
          i64.const 7 local.set 10
          block
            local.get 0 i64.const 3 i64.and local.set 3
            local.get 0 i64.eqz br_if 0
            local.get 3 i64.const 100 i64.add local.set 3
          end
          local.get 0 i64.const 1 i64.and i32.wrap_i64
          if
            local.get 3 i64.const 2 i64.mul local.set 5
          else
            i64.const 9 local.set 5
          end
          block $out
            loop $l
              local.get 1 i64.const 1 i64.add local.tee 1
              local.get 0 i64.ge_u br_if $out
              local.get 2 local.get 1 i64.add local.set 2
              br $l
            end
          end
          local.get 2 local.get 3 i64.add local.get 5 i64.add
          local.get 10 i64.add))"]),
    Arities = cont_arities(Wat),
    ct:log("continuation arities: ~p", [Arities]),
    ?assertNotEqual([], Arities),
    ?assert(lists:max(Arities) =< 7),
    check_module(locals_written, Wat, [[0], [1], [2], [7], [12]]).

%% A local that is written again before it is read is dead, and a
%% continuation does not take it: the temporaries of a block, and of one trip
%% round a loop. Taking every written local made a guest's instruction loop
%% pass 78 values at every join when about 28 were live.
a_continuation_leaves_out_a_local_that_is_dead(_) ->
    Locals = lists:duplicate(30, " i64"),
    %% Locals 1 to 20 are each written from the one before, inside the frame.
    Chain = [io_lib:format("local.get ~b i64.const ~b i64.add local.set ~b~n",
                           [N - 1, N, N]) || N <- lists:seq(1, 20)],
    Block = iolist_to_binary(
              ["(module (func (export \"f\") (param i64) (result i64) (local",
               Locals, ")
          block\n", Chain, "
            local.get 0 i64.eqz br_if 0
            local.get 20 local.set 21
          end
          local.get 21 local.get 0 i64.add))"]),
    ct:log("block: ~p", [cont_arities(Block)]),
    ?assert(lists:max(cont_arities(Block)) =< 2),
    check_module(dead_after_a_block, Block, [[0], [1], [-3], [1 bsl 40]]),
    %% Local 22 is the only one a trip leaves for the next, with the counter.
    Loop = iolist_to_binary(
             ["(module (func (export \"f\") (param i64) (result i64) (local",
              Locals, ")
          loop $l\n", Chain, "
            local.get 20 i64.const 1 i64.and i32.wrap_i64
            if local.get 19 local.set 23 else i64.const 5 local.set 23 end
            local.get 22 local.get 23 i64.add local.set 22
            local.get 0 i64.const 1 i64.sub local.tee 0
            i64.const 0 i64.gt_s br_if $l
          end
          local.get 22))"]),
    ct:log("loop: ~p", [cont_arities(Loop)]),
    ?assert(lists:max(cont_arities(Loop)) =< 4),
    check_module(dead_round_a_loop, Loop, [[1], [2], [7], [-1], [40]]).

%% The code after a construct, reached from one place, is where it is reached:
%% `lift/1' makes no function of it. Each case counts the continuations left
%% and runs every path, since a parameter bound to the wrong argument, or a
%% variable of the body taken for one of the code around the call, answers
%% wrongly without failing.
a_continuation_with_one_call_is_not_a_function(_) ->
    %% `$b' is left by one `br_if' and its body then leaves `$a': what follows
    %% `$b' has one call. What follows `$a' has two.
    Block = ~"(module (func (export \"f\") (param i32) (result i32) (local i32 i32)
          block $a
            block $b
              local.get 0 i32.const 7 i32.add local.set 1
              i32.const 2 local.set 2
              local.get 0 i32.const 1 i32.and br_if $b
              local.get 1 i32.const 100 i32.add local.set 1
              br $a
            end
            local.get 1 i32.const 3 i32.mul local.get 2 i32.add local.set 1
          end
          local.get 1 local.get 0 i32.add))",
    ?assertEqual(1, conts(Block)),
    check_module(one_branch_out_of_a_block, Block, [[0], [1], [2], [5], [-1]]),
    %% An `if' whose one arm returns: only the other reaches what follows.
    If = ~"(module (func (export \"f\") (param i32) (result i32) (local i32)
          local.get 0 i32.const 3 i32.and
          if
            local.get 0 i32.const 2 i32.mul return
          else
            local.get 0 i32.const 9 i32.add local.set 1
          end
          local.get 1 i32.const 1 i32.add))",
    ?assertEqual(0, conts(If)),
    check_module(an_arm_that_returns, If, [[0], [1], [4], [7], [-8]]),
    %% A loop left from one place: what follows it goes into the loop's body,
    %% and the head, which the body calls, stays.
    Loop = ~"(module (func (export \"f\") (param i32) (result i32) (local i32)
          loop $l
            local.get 1 local.get 0 i32.add local.set 1
            local.get 0 i32.const 1 i32.sub local.tee 0
            br_if $l
          end
          local.get 1 i32.const 5 i32.add))",
    ?assertEqual(1, conts(Loop)),
    check_module(a_loop_left_from_one_place, Loop, [[1], [2], [9]]),
    %% One put in place inside another: the inner one's variables are numbered
    %% again with the outer one's, and then once more for itself.
    Nested = ~"(module (func (export \"f\") (param i32) (result i32) (local i32)
          block $a
            block $b
              local.get 0 i32.const 1 i32.and br_if $b
              i32.const 1000 local.set 1
              br $a
            end
            block $c
              block $d
                local.get 0 i32.const 2 i32.and br_if $d
                local.get 1 i32.const 1 i32.add local.set 1
                br $c
              end
              local.get 1 i32.const 10 i32.add local.set 1
            end
            local.get 1 i32.const 3 i32.mul local.set 1
          end
          local.get 1 local.get 0 i32.add))",
    ?assertEqual(2, conts(Nested)),
    check_module(one_inside_another, Nested, [[0], [1], [2], [3], [7]]),
    %% Many values handed over, each a different one, so an argument bound to
    %% the wrong parameter shows.
    Many = ~"(module (func (export \"f\") (param i64) (result i64) (local i64 i64 i64 i64)
          block $a
            block $b
              local.get 0 i64.const 1 i64.add local.set 1
              local.get 0 i64.const 20 i64.mul local.set 2
              local.get 0 i64.const 300 i64.sub local.set 3
              local.get 0 i64.const 4000 i64.xor local.set 4
              local.get 0 i64.const 1 i64.and i32.wrap_i64 br_if $b
              i64.const 0 local.set 1
              br $a
            end
            local.get 1 local.get 2 i64.const 3 i64.mul i64.add
            local.get 3 i64.const 5 i64.mul i64.add
            local.get 4 i64.const 7 i64.mul i64.add local.set 1
          end
          local.get 1))",
    ?assertEqual(1, conts(Many)),
    check_module(many_values_handed_over, Many, [[0], [1], [3], [-5], [1 bsl 40]]).

%% The ones that stay functions: called from two places, a loop's head, and
%% one whose call is inside a loop when its own code holds another loop, which
%% would otherwise join the first loop's nest.
a_continuation_that_has_to_stay_a_function_does(_) ->
    Two = ~"(module (func (export \"f\") (param i32) (result i32) (local i32)
          block
            local.get 0 br_if 0
            i32.const 4 local.set 1
          end
          local.get 1 local.get 0 i32.add))",
    ?assertEqual(1, conts(Two)),
    check_module(two_ways_out, Two, [[0], [1], [6]]),
    %% `$out' is left from inside the first loop only, and what follows it
    %% holds the second loop: it stays, with the two heads. What follows the
    %% second loop holds no loop and goes into that loop's body.
    Loops = ~"(module (func (export \"f\") (param i32) (result i32) (local i32 i32)
          block $out
            loop $one
              local.get 1 i32.const 3 i32.add local.set 1
              local.get 0 local.get 1 i32.lt_s br_if $out
              br $one
            end
          end
          loop $two
            local.get 2 local.get 1 i32.add local.set 2
            local.get 1 i32.const 1 i32.sub local.tee 1
            br_if $two
          end
          local.get 2 local.get 0 i32.add))",
    ?assertEqual(3, conts(Loops)),
    check_module(out_of_a_loop_into_a_loop, Loops, [[0], [1], [10], [50]]),
    %% The same through another continuation. What follows `$mid' holds no
    %% loop of its own and is left from inside the first loop; what follows
    %% `$out' holds the second loop and is reached from there alone. Once the
    %% second is put in the first, the first holds a loop and stays.
    Through = ~"(module (func (export \"f\") (param i32) (result i32) (local i32 i32)
          block $out
            block $mid
              loop $one
                local.get 1 i32.const 3 i32.add local.set 1
                local.get 0 local.get 1 i32.lt_s br_if $mid
                br $one
              end
            end
            local.get 1 i32.const 1 i32.add local.set 1
          end
          loop $two
            local.get 2 local.get 1 i32.add local.set 2
            local.get 1 i32.const 1 i32.sub local.tee 1
            br_if $two
          end
          local.get 2 local.get 0 i32.add))",
    ?assertEqual(3, conts(Through)),
    check_module(out_of_a_loop_through_another, Through, [[0], [1], [10], [50]]).

%% The other side of it, and the one that fails silently: a local left out
%% while it is live reads, in the continuation, the value it had before the
%% construct. Each function here is right only if one particular local
%% travels.
a_local_read_after_a_construct_is_never_left_out(_) ->
    Counts = [[1], [2], [3], [5], [8]],
    %% Written on some trips only, and read after the loop: live at the head,
    %% though nothing in the loop reads it.
    Loop = fun(Exit) ->
               iolist_to_binary(
                 ["(module (func (export \"f\") (param i32) (result i32) (local i32)
              i32.const 7 local.set 1
              block $out
                loop $l
                  local.get 0 i32.const 2 i32.and
                  if i32.const 9 local.set 1 end
                  local.get 0 i32.const 1 i32.sub local.tee 0\n", Exit, "
                end
              end
              local.get 1))"])
           end,
    check_module(written_on_some_trips, Loop("br_if $l"), Counts),
    check_module(written_on_some_trips_table,
                 Loop("i32.eqz br_table $l $out $out"), Counts),
    check_module(written_on_some_trips_nested,
                 Loop("i32.eqz if br $out end br $l"), Counts),
    %% Written at the top of every trip, so dead at the head, and read after
    %% the loop: the continuation takes it and the head does not.
    check_module(dead_at_the_head_live_after,
                 ~"(module (func (export \"f\") (param i32) (result i32) (local i32 i32)
              loop $l
                local.get 0 i32.const 3 i32.mul local.set 1
                local.get 1 i32.const 1 i32.add local.set 2
                local.get 0 i32.const 1 i32.sub local.tee 0
                br_if $l
              end
              local.get 1 local.get 2 i32.add))", Counts),
    %% Written in one arm only, and one written in both that is dead after.
    check_module(written_in_one_arm,
                 ~"(module (func (export \"f\") (param i32) (result i32) (local i32 i32)
              i32.const 5 local.set 1
              local.get 0
              if
                i32.const 11 local.set 1
                i32.const 1 local.set 2
              else
                i32.const 2 local.set 2
              end
              i32.const 0 local.set 2
              local.get 1 local.get 2 i32.add))", [[0], [1], [-1]]),
    %% Written on one path through a frame and not on the other, which is so
    %% only if the frame as a whole is not taken to write it: the block before
    %% hands its value on.
    check_module(written_in_one_arm_inside_a_block,
                 ~"(module (func (export \"f\") (param i32) (result i32) (local i32)
              block local.get 0 i32.const 40 i32.add local.set 1 end
              block
                local.get 0 i32.const 1 i32.and
                if i32.const 9 local.set 1 end
              end
              local.get 1))", [[0], [1], [2], [3]]),
    check_module(left_before_the_write,
                 ~"(module (func (export \"f\") (param i32) (result i32) (local i32)
              block local.get 0 i32.const 40 i32.add local.set 1 end
              block
                local.get 0 i32.const 1 i32.and br_if 0
                i32.const 9 local.set 1
              end
              local.get 1))", [[0], [1], [2], [3]]),
    %% Two branches to one label, one before the write and one after it.
    check_module(two_branches_to_one_label,
                 ~"(module (func (export \"f\") (param i32) (result i32) (local i32)
              block local.get 0 i32.const 40 i32.add local.set 1 end
              block $a
                block $b
                  local.get 0 i32.const 1 i32.and br_if $a
                  i32.const 9 local.set 1
                  local.get 0 i32.const 2 i32.and br_if $a
                  i32.const 7 local.set 1
                end
              end
              local.get 1))", [[0], [1], [2], [3]]),
    %% A branch out of two frames, past a write the other path makes.
    check_module(a_branch_out_of_two_frames,
                 ~"(module (func (export \"f\") (param i32) (result i32) (local i32)
              i32.const 1 local.set 1
              block $a
                block $b
                  local.get 0 i32.const 1 i32.and i32.eqz br_if $b
                  i32.const 20 local.set 1
                  local.get 0 i32.const 2 i32.and br_if $a
                  i32.const 30 local.set 1
                end
                local.get 1 i32.const 100 i32.add local.set 1
              end
              local.get 1))", [[0], [1], [2], [3]]),
    %% Read in an inner loop, written after it: live round the outer loop only.
    check_module(live_round_the_outer_loop,
                 ~"(module (func (export \"f\") (param i32) (result i32) (local i32 i32 i32)
              loop $outer
                i32.const 3 local.set 2
                loop $inner
                  local.get 1 local.get 3 i32.add local.set 1
                  local.get 2 i32.const 1 i32.sub local.tee 2
                  br_if $inner
                end
                local.get 0 local.set 3
                local.get 0 i32.const 1 i32.sub local.tee 0
                br_if $outer
              end
              local.get 1))", Counts),
    %% The same through a function that holds state: memory, and its cache.
    check_module(live_round_a_loop_with_memory,
                 ~"(module (memory 1) (func (export \"f\") (param i32) (result i32) (local i32 i32)
              i32.const 7 local.set 2
              loop $l
                local.get 0 i32.const 4 i32.mul local.get 0 i32.store
                local.get 0 i32.const 2 i32.and
                if local.get 0 i32.const 4 i32.mul i32.load local.set 2 end
                local.get 1 local.get 2 i32.add local.set 1
                local.get 0 i32.const 1 i32.sub local.tee 0
                br_if $l
              end
              local.get 1 local.get 2 i32.add))", Counts).

%% The locals a function reads or writes bound it, and the ones it only
%% declares do not. A block of a guest JIT declared more locals than a
%% continuation may take and was refused, though it used a few dozen.
locals_a_function_never_touches_do_not_bound_it(_) ->
    Declared = iolist_to_binary(
                 ["(module (func (export \"f\") (param i64) (result i64) (local",
                  lists:duplicate(300, " i64"), ")
          local.get 0 local.set 299
          block local.get 299 i64.const 1 i64.add local.set 150 end
          local.get 150 local.get 299 i64.add))"]),
    {I, [{_, _, F, IR}], _, _} = unit_of(Declared),
    ok = wasm:destroy(I),
    ?assertMatch({ok, _}, wasm_core:can_compile(F, IR)),
    check_module(locals_declared, Declared, [[0], [1], [-5]]),
    %% Touching more than the bound is still refused.
    #{max_arity := MaxA} = wasm_core:limits(),
    Touched = iolist_to_binary(
                ["(module (func (export \"f\") (param i64) (result i64) (local",
                 lists:duplicate(MaxA + 10, " i64"), ")\n",
                 [io_lib:format("local.get ~b drop~n", [N])
                  || N <- lists:seq(1, MaxA + 5)],
                 "local.get 0))"]),
    {J, [{_, _, G, JR}], _, _} = unit_of(Touched),
    ok = wasm:destroy(J),
    ?assertEqual({limit, too_many_locals}, wasm_core:can_compile(G, JR)).

%% `i64.shr_u' by a constant from 1 to 63 cannot leave the signed range and
%% is not wrapped; by any other amount, 0 and 64 among them, it is. The values
%% with the top bit set are the ones a wrong choice gets wrong.
an_unsigned_shift_by_a_constant_is_not_wrapped_wrongly(_) ->
    Args = [[0], [1], [-1], [-9223372036854775808], [9223372036854775807],
            [-12345678901234], [(1 bsl 59) - 1], [1 bsl 59], [-(1 bsl 59)],
            [-(1 bsl 59) - 1], [1 bsl 47], [-(1 bsl 47)]],
    %% From 5 on the value is shifted signed and the sign's bits masked off,
    %% so both sides of 5, and the counts that leave a mask of 59 bits, of one
    %% bit and of none.
    [check(io_lib:format("i64.shr_u by ~b", [K]),
           io_lib:format("(func (export \"f\") (param i64) (result i64)
              local.get 0 i64.const ~b i64.shr_u)", [K]),
           Args, same)
     || K <- [0, 1, 4, 5, 6, 31, 32, 33, 58, 59, 60, 62, 63, 64, 65, 68, 69,
              127, 128, -1, -59]],
    check("i64.shr_u by a variable",
          ~"(func (export \"f\") (param i64) (result i64)
              local.get 0 local.get 0 i64.shr_u)",
          Args, same).

%% Two i64s compared unsigned are compared by sign first: no mask, which
%% would make a bignum of every negative one. Every pair of the values on
%% either side of zero, of the 60 bits of an immediate and of the 64 of the
%% type, through each of the four comparisons, with either side a constant.
an_unsigned_i64_comparison_reads_the_sign(_) ->
    Vs = [0, 1, 2, -1, -2, (1 bsl 59) - 1, 1 bsl 59, -(1 bsl 59),
          -(1 bsl 59) - 1, (1 bsl 63) - 1, -(1 bsl 63), 12345678901234,
          -12345678901234],
    Pairs = [[A, B] || A <- Vs, B <- Vs],
    [check(io_lib:format("i64.~s", [Op]),
           io_lib:format("(func (export \"f\") (param i64 i64) (result i32)
              local.get 0 local.get 1 i64.~s)", [Op]),
           Pairs, same)
     || Op <- ["lt_u", "le_u", "gt_u", "ge_u"]],
    [check(io_lib:format("i64.~s against ~b", [Op, C]),
           io_lib:format("(func (export \"f\") (param i64) (result i32)
              local.get 0 i64.const ~b i64.~s
              i64.const ~b local.get 0 i64.~s i32.const 2 i32.mul i32.add)",
                         [C, Op, C, Op]),
           [[V] || V <- Vs], same)
     || Op <- ["lt_u", "le_u", "gt_u", "ge_u"], C <- [0, 7, -1, -(1 bsl 63)]],
    ok.

%% A load of one, two or four bytes into an i64 is in range as it comes and
%% is not wrapped again. Each width, signed and unsigned, over bytes with the
%% top bit set and clear, at an address inside a word and across two.
a_narrow_load_into_an_i64_is_in_range(_) ->
    Loads = ["i64.load8_u", "i64.load8_s", "i64.load16_u", "i64.load16_s",
             "i64.load32_u", "i64.load32_s", "i32.load8_s", "i32.load16_s",
             "i64.load", "i32.load"],
    [check_module(list_to_atom("narrow_" ++ L),
                  iolist_to_binary(
                    ["(module (memory 1)
              (data (i32.const 0) \"\\ff\\7f\\80\\01\\fe\\ff\\ff\\ff\\00\\80\\ff\\ff\\ff\\ff\\ff\\ff\\7f\\12\\34\")
              (func (export \"f\") (param i32) (result i64)
                local.get 0 ", L,
                     case L of
                         "i32." ++ _ -> " i64.extend_i32_s";
                         _ -> ""
                     end, "))"]),
                  [[A] || A <- lists:seq(0, 12)])
     || L <- Loads],
    ok.

%% A product or a shift of operands widened from an i32, or constants, that
%% is known to fit an immediate is left as it is. At the edge of what fits,
%% and with a negative constant, whose magnitude is what bounds it.
a_bounded_product_is_not_wrapped(_) ->
    Args = [[0], [1], [-1], [2147483647], [-2147483648], [65535], [123456789]],
    [check(io_lib:format("extend_i32_u ~s ~b", [Op, C]),
           io_lib:format("(func (export \"f\") (param i32) (result i64)
              local.get 0 i64.extend_i32_u i64.const ~b i64.~s)", [C, Op]),
           Args, same)
     || {Op, C} <- [{"mul", 0}, {"mul", 1}, {"mul", 3}, {"mul", -3},
                    {"mul", 134217727}, {"mul", 134217728},
                    {"mul", -134217727}, {"mul", 1 bsl 40},
                    {"shl", 0}, {"shl", 1}, {"shl", 26}, {"shl", 27},
                    {"shl", 28}, {"shl", 63}, {"shl", 64}]],
    check("extend_i32_u squared",
          ~"(func (export \"f\") (param i32) (result i64)
              local.get 0 i64.extend_i32_u local.get 0 i64.extend_i32_u i64.mul)",
          Args, same).

%% The arity of every continuation the generated Core defines, sorted.
cont_arities(Wat) ->
    {I, _, _, _} = unit_of(Wat),
    Text = unicode:characters_to_list(wasm_jit:dump(I)),
    ok = wasm:destroy(I),
    case re:run(Text, "'wasm_k_[0-9]+'/([0-9]+) =",
                [global, {capture, all_but_first, list}]) of
        {match, Ms} -> lists:sort([list_to_integer(A) || [A] <- Ms]);
        nomatch -> []
    end.

%% How many continuations the generated Core defines.
conts(Wat) ->
    {I, _, _, _} = unit_of(Wat),
    Text = unicode:characters_to_list(wasm_jit:dump(I)),
    ok = wasm:destroy(I),
    case re:run(Text, "'wasm_k_[0-9]+'/[0-9]+ =", [global]) of
        {match, Ms} -> length(Ms);
        nomatch -> 0
    end.

%% A depth trap compared without its context: generated code counts the
%% frames left and reports no depth.
same_trap({error, #{class := C, kind := K, msg := M}}) -> {error, C, K, M};
same_trap(V) -> V.

%% A chain of calls that cannot recurse is not counted, so the trap can come
%% later than the interpreter's, by at most one frame per component of the
%% call graph; a recursion inside it is counted exactly.
only_a_call_that_can_recurse_counts_the_depth(_) ->
    %% f -> a -> b -> r, r recursive: three uncounted frames before r.
    Wat = ~"(module
        (func $r (param i32) (result i32)
          local.get 0 i32.eqz if (result i32) i32.const 0
          else local.get 0 i32.const 1 i32.sub call $r i32.const 1 i32.add end)
        (func $b (param i32) (result i32) local.get 0 call $r)
        (func $a (param i32) (result i32) local.get 0 call $b)
        (func (export \"f\") (param i32) (result i32) local.get 0 call $a))",
    M = build(Wat),
    Max = 16,
    Opts = #{compile => true, compile_whole => true, compile_sync => true,
             compile_after => 1, max_depth => Max},
    {ok, Ic} = wasm:instantiate(M, #{}, Opts),
    _ = wasm:call(Ic, ~"f", [0]),
    {ok, Ii} = wasm:instantiate(M, #{}, #{max_depth => Max}),
    Deepest = fun(I) ->
                      lists:last([N || N <- lists:seq(0, 2 * Max),
                                       element(1, wasm:call(I, ~"f", [N])) =:= ok])
              end,
    E0 = maps:get(entered, wasm_jit:counts()),
    Compiled = Deepest(Ic),
    ?assert(maps:get(entered, wasm_jit:counts()) > E0),
    Interpreted = Deepest(Ii),
    ct:log("deepest that answers: interpreted ~p, compiled ~p",
           [Interpreted, Compiled]),
    ?assert(Compiled >= Interpreted),
    ?assert(Compiled =< Interpreted + 3),
    ok = wasm:destroy(Ic), ok = wasm:destroy(Ii).

%% A recursion that never ends traps rather than growing the process: through
%% a call to itself, through a cycle of three functions, and through a table.
an_endless_recursion_traps_in_generated_code(_) ->
    Self = ~"(module (func $f (export \"f\") (param i32) (result i32)
          local.get 0 i32.const 1 i32.add call $f))",
    Three = ~"(module
        (func $a (export \"f\") (param i32) (result i32)
          local.get 0 i32.const 1 i32.add call $b)
        (func $b (param i32) (result i32) local.get 0 call $c)
        (func $c (param i32) (result i32) local.get 0 call $a))",
    Table = ~"(module (type $t (func (param i32) (result i32)))
        (table 1 funcref) (elem (i32.const 0) $f)
        (func $f (export \"f\") (param i32) (result i32)
          local.get 0 i32.const 1 i32.add i32.const 0 call_indirect (type $t)))",
    Opts = #{compile => true, compile_whole => true, compile_sync => true,
             compile_after => 1, max_depth => 100},
    [begin
         {ok, I} = wasm:instantiate(build(Wat), #{}, Opts),
         _ = wasm:call(I, ~"f", [0]),
         E0 = maps:get(entered, wasm_jit:counts()),
         ?assertMatch({error, #{kind := call_stack_exhausted}},
                      bounded_call(I, ~"f", [0])),
         ?assert(maps:get(entered, wasm_jit:counts()) > E0),
         ok = wasm:destroy(I)
     end || Wat <- [Self, Three, Table]],
    ok.

%% A call in a process of its own, killed past 8 M words or 10 seconds, so a
%% generator that lost its depth check fails this suite instead of taking the
%% machine's memory.
bounded_call(I, Name, Args) ->
    {Pid, Ref} = spawn_opt(fun() -> exit({done, wasm:call(I, Name, Args)}) end,
                           [monitor, {max_heap_size, #{size => 8000000,
                                                       kill => true,
                                                       error_logger => false}}]),
    receive
        {'DOWN', Ref, process, Pid, {done, R}} -> R;
        {'DOWN', Ref, process, Pid, Why} -> {died, Why}
    after 10000 ->
            exit(Pid, kill),
            timeout
    end.

%% Inside a unit an i32 is held unsigned (`u32') in every slot and signed
%% (`canon') at every boundary. Each operation is checked with its operands in
%% each form: straight from the parameters (`u32'), from a division, whose
%% result `wasm_exec' gives `canon', and one of each.
every_i32_operation_agrees_in_either_form(_) ->
    Bin = [i32_add, i32_sub, i32_mul, i32_and, i32_or, i32_xor, i32_shl,
           i32_shr_u, i32_shr_s, i32_eq, i32_ne, i32_lt_s, i32_lt_u,
           i32_le_s, i32_le_u, i32_gt_s, i32_gt_u, i32_ge_s, i32_ge_u],
    Edge = [0, 1, -1, 2147483647, -2147483648, -7, 31, 32, 33],
    Pairs = [[A, B] || A <- Edge, B <- Edge],
    Canon = fun(L) -> ["local.get ", L, " i32.const 1 i32.div_s "] end,
    [begin
         W = wat_op(Op),
         Src = iolist_to_binary(
                 ["(func (export \"f\") (param i32 i32) (result i32 i32 i32)
                     local.get 0 local.get 1 ", W, " ",
                  Canon("0"), Canon("1"), W, " ",
                  Canon("0"), "local.get 1 ", W, ")"]),
         check(atom_to_list(Op), Src, Pairs, same)
     end || Op <- Bin],
    Unary = [{"i32.eqz", "i32", Edge},
             {"i64.extend_i32_u", "i64", Edge},
             {"i64.extend_i32_s", "i64", Edge},
             {"f64.convert_i32_u", "f64", Edge},
             {"f64.convert_i32_s", "f64", Edge}],
    [check(Op, iolist_to_binary(
                 ["(func (export \"f\") (param i32) (result ", R, " ", R, ")
                     local.get 0 ", Op, " ", Canon("0"), Op, ")"]),
           [[V] || V <- Vs], same)
     || {Op, R, Vs} <- Unary],
    check("i32.wrap_i64",
          ~"(func (export \"f\") (param i64) (result i32 i32)
              local.get 0 i32.wrap_i64
              local.get 0 i32.wrap_i64 i32.const 1 i32.add)",
          [[V] || V <- [0, -1, 4294967295, 4294967296, -4294967297,
                        9223372036854775807, -9223372036854775808]], same),
    ok.

wat_op(Op) -> string:replace(atom_to_list(Op), "_", ".").

%% Negative i32 values across each place a value changes form.
an_i32_crosses_every_boundary_unchanged(_) ->
    Vs = [[0], [1], [-1], [2147483647], [-2147483648], [-12345]],
    Cases =
        [{"a global, set and read back",
          ~"(global $g (mut i32) (i32.const 0))
            (func (export \"f\") (param i32) (result i32 i32)
              local.get 0 global.set $g global.get $g
              global.get $g i32.const 1 i32.add)", same},
         {"memory: a store, then every width of load",
          ~"(memory 1)
            (func (export \"f\") (param i32) (result i32 i32 i32 i32 i32)
              i32.const 8 local.get 0 i32.store
              i32.const 8 i32.load
              i32.const 8 i32.load8_s i32.const 8 i32.load8_u
              i32.const 8 i32.load16_s i32.const 8 i32.load16_u)", same},
         {"memory at an address held unsigned, in bounds and out",
          ~"(memory 1)
            (func (export \"f\") (param i32) (result i32 i32)
              local.get 0 local.get 0 i32.store offset=4
              local.get 0 i32.load offset=4
              local.get 0 i32.const 1 i32.add i32.load8_s offset=3)", same},
         {"memory.grow and memory.size answers",
          ~"(memory 1 2)
            (func (export \"f\") (param i32) (result i32 i32 i32)
              local.get 0 i32.const 1 i32.and memory.grow
              i32.const 70000 memory.grow
              memory.size)", fresh},
         {"a call to a function the compiler refused, both ways",
          ~"(table 1 funcref)
            (func $out (param i32) (result i32)
              i32.const 0 table.get 0 drop local.get 0 i32.const 1 i32.sub)
            (func (export \"f\") (param i32) (result i32 i32)
              local.get 0 call $out
              local.get 0 call $out i32.const -1 i32.lt_s)", same},
         {"a call through a table, both ways",
          ~"(type $t (func (param i32) (result i32)))
            (table 1 funcref) (elem (i32.const 0) $neg)
            (func $neg (param i32) (result i32)
              i32.const 0 local.get 0 i32.sub)
            (func (export \"f\") (param i32) (result i32 i32)
              local.get 0 i32.const 0 call_indirect (type $t)
              local.get 0 i32.const 0 call_indirect (type $t)
              i32.const 0 i32.lt_s)", same},
         {"a call inside the unit, several results",
          ~"(func $two (param i32) (result i32 i32)
              local.get 0 i32.const -1 i32.xor local.get 0)
            (func (export \"f\") (param i32) (result i32 i32 i32)
              local.get 0 call $two i32.lt_s
              local.get 0 call $two)", same},
         {"select between the two forms",
          ~"(func (export \"f\") (param i32) (result i32 i32)
              local.get 0 local.get 0 i32.const 1 i32.div_s local.get 0
              select
              local.get 0 i32.const 1 i32.div_s local.get 0 i32.const 0
              select)", same},
         {"br_table on a negative index takes the default",
          ~"(func (export \"f\") (param i32) (result i32)
              block block block
                local.get 0 br_table 0 1 2
              end i32.const 10 return
              end i32.const 11 return
              end i32.const 12)", same},
         {"a block's result and a loop's locals",
          ~"(func (export \"f\") (param i32) (result i32 i32)
              (local $i i32) (local $acc i32)
              block (result i32)
                local.get 0 i32.const -3 i32.mul
              end
              i32.const 4 local.set $i
              loop $l
                local.get $acc local.get 0 i32.sub local.set $acc
                local.get $i i32.const 1 i32.sub local.tee $i
                br_if $l
              end
              local.get $acc)", same},
         {"SIMD lanes take and give i32",
          ~"(func (export \"f\") (param i32) (result i32 i32 i32)
              local.get 0 i32x4.splat i32x4.extract_lane 2
              v128.const i32x4 0 0 0 0 local.get 0 i32x4.replace_lane 1
              i32x4.extract_lane 1
              local.get 0 i32x4.splat i32x4.bitmask)", same}],
    [check(Name, Src, Vs ++ [[0], [8], [65528], [65529]], How)
     || {Name, Src, How} <- Cases],
    ok.

%% The point of holding an i32 unsigned: the generated `fib' wraps each
%% result with one `band' and never compares against 2^31, the bound of the
%% signed form. Fails on a generator that holds i32 signed.
fib_compiles_to_one_mask_per_result(_) ->
    Fib = ~"(module (func $fib (export \"f\") (param i32) (result i32)
          local.get 0 i32.const 2 i32.lt_u
          if (result i32) local.get 0
          else local.get 0 i32.const 1 i32.sub call $fib
               local.get 0 i32.const 2 i32.sub call $fib i32.add end))",
    {I, _, _, _} = unit_of(Fib),
    Text = unicode:characters_to_list(wasm_jit:dump(I)),
    ok = wasm:destroy(I),
    {match, [Body]} = re:run(Text, "'wasm_f_0'/2 =(.*)",
                             [dotall, {capture, all_but_first, list}]),
    ?assertEqual(nomatch, string:find(Body, "2147483648")),
    ?assertEqual(3, length(string:split(Body, "4294967295", all)) - 1),
    check_module(fib, Fib, [[0], [1], [2], [10], [20]]).

%% A block, loop or `if' parameter or result of type i32 is held `u32', and
%% every other type `canon': each shape, each type, branches from inside, and
%% values that change form on the way in.
a_frame_holds_its_values_in_the_form_their_type_needs(_) ->
    Vs = [[0], [1], [-1], [2147483647], [-2147483648], [-12345], [7]],
    Cases =
        [{"block results of every type, by branch and by falling out",
          ~"(func (export \"f\") (param i32) (result i32 i64 f64 i32)
              block (result i32 i64 f64)
                local.get 0 local.get 0 i64.extend_i32_s
                local.get 0 f64.convert_i32_s
                local.get 0 i32.const 7 i32.eq br_if 0
                drop drop drop
                local.get 0 i32.const -2 i32.mul
                local.get 0 i64.extend_i32_u
                f64.const -0.5
              end
              local.get 0 i32.const 3 i32.add)", same},
         {"block parameters, one from a division (signed form)",
          ~"(type $p (func (param i32 i32) (result i32 i32)))
            (func (export \"f\") (param i32) (result i32 i32)
              local.get 0 local.get 0 i32.const 1 i32.div_s
              block (type $p)
                i32.const 3 i32.mul
              end)", same},
         {"a loop with i32 and i64 parameters",
          ~"(type $l (func (param i32 i64) (result i32 i64)))
            (func (export \"f\") (param i32) (result i32 i64)
              (local $n i32)
              i32.const 5 local.set $n
              local.get 0 local.get 0 i64.extend_i32_s
              loop (type $l)
                i64.const -3 i64.add
                swap_i32_i64
                i32.const 7 i32.sub
                swap_i64_i32
                local.get $n i32.const 1 i32.sub local.tee $n
                br_if 0
              end)", same},
         {"a signed value through a frame, then read by unsigned operations",
          ~"(type $q (func (param i32) (result i32)))
            (func (export \"f\") (param i32) (result i64 i32 i32)
              (local $t i32)
              local.get 0 i32.const 1 i32.div_s
              block (type $q) end
              local.set $t
              local.get $t i64.extend_i32_u
              local.get $t i32.const 1 i32.shr_u
              local.get $t i32.const 5 i32.lt_u)", same},
         {"if results of i32 and f64, both arms, then used",
          ~"(func (export \"f\") (param i32) (result i32 f64 i32)
              local.get 0 i32.const 0 i32.lt_s
              if (result i32 f64)
                local.get 0 i32.const -1 i32.xor f64.const 1.5
              else
                local.get 0 i32.const 1 i32.div_s f64.const -2.5
              end
              local.get 0 i32.const 100 i32.add)", same}],
    [check(Name, swaps(Src), Vs, How) || {Name, Src, How} <- Cases],
    ok.

%% WebAssembly has no swap; a loop case needs one, so the two helper
%% functions are spelled out where it is used.
swaps(Src) ->
    S1 = string:replace(Src, "swap_i32_i64", "call $si", all),
    S2 = string:replace(S1, "swap_i64_i32", "call $is", all),
    iolist_to_binary(
      [S2, "(func $si (param i32 i64) (result i64 i32)"
           " local.get 1 local.get 0)"
           "(func $is (param i64 i32) (result i32 i64)"
           " local.get 1 local.get 0)"]).

%% A block's i32 result reaches the code after it unconverted: the
%% continuation takes it `u32', so nothing compares against 2^31, the bound of
%% the signed form. Fails on a generator whose frames carry `canon' values.
a_block_result_is_not_converted_on_its_way_out(_) ->
    Wat = ~"(module (func (export \"f\") (param i32) (result i32)
          block (result i32)
            local.get 0 i32.const 3 i32.add
            local.get 0 br_if 0
            i32.const 1 i32.sub
          end
          i32.const 5 i32.mul))",
    {I, _, _, _} = unit_of(Wat),
    Text = unicode:characters_to_list(wasm_jit:dump(I)),
    ok = wasm:destroy(I),
    {match, [Body]} = re:run(Text, "'wasm_f_0'/1 =(.*)",
                             [dotall, {capture, all_but_first, list}]),
    ?assertEqual(nomatch, string:find(Body, "2147483648")),
    check_module(block_result, Wat, [[0], [1], [-1], [-2147483648]]).

%% Every i32 load width and sign, over bytes whose top bit is set, at an
%% aligned address (the inline path) and one straddling a word (the helper),
%% in memory 0 (through the translation cache) and through a loop that misses
%% it. Each value is read by operations that depend on its form: an unsigned
%% load is held `u32', a signed one `canon', and a value in the wrong form
%% answers wrongly here even where returning it would hide that.
an_i32_load_gives_its_value_in_the_form_its_readers_need(_) ->
    Loads = ["i32.load", "i32.load8_u", "i32.load16_u", "i32.load8_s",
             "i32.load16_s"],
    [check(Load, iolist_to_binary(
                   ["(memory 1) (data (i32.const 0) ",
                    "\"\\ff\\fe\\80\\81\\7f\\80\\00\\ff",
                    "\\fd\\fc\\fb\\fa\")
                     (func (export \"f\") (param i32)
                       (result i64 i32 i32 i32 i64)
                       (local $v i32) (local $n i32)
                       local.get 0 ", Load, " local.tee $v
                       i64.extend_i32_u
                       local.get $v i32.const 3 i32.shr_u
                       local.get $v i32.const 5 i32.lt_u
                       local.get $v i32.const -1 i32.lt_s
                       i32.const 3 local.set $n
                       loop $l
                         local.get 0 local.get $n i32.add ", Load, "
                         local.get $v i32.add local.set $v
                         local.get $n i32.const 1 i32.sub local.tee $n
                         br_if $l
                       end
                       local.get $v i64.extend_i32_u)"]),
           [[0], [1], [2], [3], [4], [5], [6], [7]], same)
     || Load <- Loads],
    ok.

%% f64 add, sub, mul, div and the six comparisons are inline when both
%% operands are floats below a bound that keeps overflow out of reach, and
%% call the helper otherwise. Each is checked on both sides of its bound, at
%% the largest double, at zeros of both signs and subnormals, and against the
%% infinities and NaNs, which only the helper handles. `=:=' tells -0.0 from
%% 0.0, so the answers agree bit for bit.
f64_arithmetic_agrees_inline_and_through_the_helper(_) ->
    Ops = ["f64.add", "f64.sub", "f64.mul", "f64.div", "f64.eq", "f64.ne",
           "f64.lt", "f64.gt", "f64.le", "f64.ge"],
    Edge = [0.0, -0.0, 1.0, -1.5, 0.999, 1.0e-310, -2.5e-320,
            1.7976931348623157e308, -1.7976931348623157e308,
            4.49423283715579e307, 4.4942328371557905e307,
            6.703903964971299e153, 6.7039039649713e153, 3.0e200, -7.0e-200,
            %% Past each bound by enough to overflow: two of these add, or
            %% two of the next multiply, past the largest double.
            9.0e307, -9.0e307, 1.0e155],
    Pairs = [[A, B] || A <- Edge, B <- Edge],
    Specials = ["inf", "-inf", "nan", "-nan", "nan:0x1234"],
    [begin
         Arith = ["f64.add", "f64.sub", "f64.mul", "f64.div"],
         R = case lists:member(Op, Arith) of
                 true -> "f64";
                 false -> "i32"
             end,
         Src = iolist_to_binary(
                 ["(func (export \"f\") (param f64 f64) (result ", R, " ", R,
                  " ", R, ")
                     local.get 0 local.get 1 ", Op,
                  [[" local.get 0 f64.const ", Sp, " ", Op] || Sp <- ["inf"]],
                  [[" f64.const ", Sp, " local.get 1 ", Op]
                   || Sp <- ["nan:0x1234"]],
                  ")"]),
         check(Op, Src, Pairs, same),
         SrcS = iolist_to_binary(
                  ["(func (export \"f\") (param f64) (result",
                   [[" ", R, " ", R] || _ <- Specials], ")",
                   [[" local.get 0 f64.const ", Sp, " ", Op,
                     " f64.const ", Sp, " local.get 0 ", Op] || Sp <- Specials],
                   ")"]),
         check(Op ++ " specials", SrcS, [[V] || V <- Edge], same)
     end || Op <- Ops],
    ok.

%% `call_indirect' to each kind of function a table can hold: one of the unit
%% in each convention, one the compiler refused, and the three traps (an
%% empty slot, a slot past the end, a function of the wrong type), with i32
%% values of both signs and two results.
a_table_call_reaches_every_kind_of_target(_) ->
    Src = ~"(type $t (func (param i32) (result i32 i64)))
            (type $u (func (param f64) (result f64)))
            (global $g (mut i32) (i32.const 0))
            (table 6 funcref)
            (elem (i32.const 0) $pure $calls $state $refused)
            (elem (i32.const 5) $other)
            (func $pure (param i32) (result i32 i64)
              local.get 0 i32.const -3 i32.mul local.get 0 i64.extend_i32_s)
            (func $calls (param i32) (result i32 i64)
              local.get 0 i32.const 1 i32.add call $pure)
            (func $state (param i32) (result i32 i64)
              global.get $g local.get 0 i32.add global.set $g
              global.get $g local.get 0 i64.extend_i32_u)
            (func $refused (param i32) (result i32 i64)
              i32.const 0 table.get 0 drop
              local.get 0 i32.const 1 i32.sub local.get 0 i64.extend_i32_u)
            (func $other (param f64) (result f64) local.get 0)
            (func (export \"f\") (param i32 i32) (result i32 i64 i32)
              local.get 1 local.get 0 call_indirect (type $t)
              local.get 1 local.get 0 call_indirect (type $t) drop
              i32.const 0 i32.lt_s)",
    Args = [[Slot, V] || Slot <- [0, 1, 2, 3, 4, 5, 6, -1],
                         V <- [0, 5, -1, -2147483648, 2147483647]],
    check("call_indirect", Src, Args, fresh).

%% A table imported from another instance holds that instance's function, so
%% the call is foreign and still goes through `indirect_out/9': the same
%% answer compiled as interpreted.
a_table_call_to_another_instance_still_crosses(_) ->
    Owner = build(~"(module
        (table (export \"t\") 1 funcref) (elem (i32.const 0) $neg)
        (func $neg (param i32) (result i32) i32.const 0 local.get 0 i32.sub))"),
    User = build(~"(module
        (type $t (func (param i32) (result i32)))
        (import \"o\" \"t\" (table 1 funcref))
        (func $mine (param i32) (result i32) local.get 0)
        (func (export \"f\") (param i32) (result i32 i32)
          local.get 0 i32.const 0 call_indirect (type $t)
          local.get 0 call $mine))"),
    {ok, O} = wasm:instantiate(Owner, #{}),
    {ok, T} = wasm:extern(O, ~"t"),
    Imports = #{{~"o", ~"t"} => T},
    Opts = #{compile => true, compile_whole => true, compile_sync => true,
             compile_after => 1},
    {ok, Ic} = wasm:instantiate(User, Imports, Opts),
    {ok, Ii} = wasm:instantiate(User, Imports, #{}),
    _ = wasm:call(Ic, ~"f", [1]),
    [begin
         E0 = maps:get(entered, wasm_jit:counts()),
         Got = wasm:call(Ic, ~"f", [V]),
         ?assert(maps:get(entered, wasm_jit:counts()) > E0),
         ?assertEqual(wasm:call(Ii, ~"f", [V]), Got)
     end || V <- [0, 7, -1, -2147483648]],
    ok = wasm:destroy(Ic), ok = wasm:destroy(Ii), ok = wasm:destroy(O).

%% A callee in another instance that only reads leaves that instance's stored
%% state alone, from an interpreted caller (`foreign_call/5') and from a
%% compiled one (`indirect_out/9'). Storing it anyway was an ETS insert and a
%% version bump on every crossing, and the bump made every other process that
%% holds the callee reload its state. Fails on a write-back that runs whether
%% or not the call changed anything.
a_read_only_call_into_another_instance_stores_nothing(_) ->
    {O, Ic, Ii} = crossing_pair(~"(func $f (param i32) (result i32)
                                    i32.const 0 local.get 0 i32.sub)"),
    Stores = fun(Inst) ->
                 _ = wasm:call(Inst, ~"f", [1]),
                 1 = erlang:trace_pattern({wasm_instance, set_mut, 2}, true,
                                          [call_count]),
                 {ok, [-7]} = wasm:call(Inst, ~"f", [7]),
                 {call_count, N} = erlang:trace_info({wasm_instance, set_mut, 2},
                                                     call_count),
                 1 = erlang:trace_pattern({wasm_instance, set_mut, 2}, false,
                                          [call_count]),
                 N
             end,
    E0 = maps:get(entered, wasm_jit:counts()),
    ?assertEqual(0, Stores(Ic)),
    ?assert(maps:get(entered, wasm_jit:counts()) > E0),
    ?assertEqual(0, Stores(Ii)),
    ok = wasm:destroy(Ic), ok = wasm:destroy(Ii), ok = wasm:destroy(O).

%% And a callee that changes its own state still keeps the change: each call
%% sees the one before, whichever way it was reached, and so does the owner.
a_call_that_changes_another_instance_stores_its_state(_) ->
    {O, Ic, Ii} = crossing_pair(~"(global $n (mut i32) (i32.const 0))
        (func $f (param i32) (result i32)
          global.get $n local.get 0 i32.add global.set $n global.get $n)
        (func (export \"n\") (result i32) global.get $n)"),
    _ = wasm:call(Ic, ~"f", [0]),
    E0 = maps:get(entered, wasm_jit:counts()),
    ?assertEqual({ok, [5]}, wasm:call(Ic, ~"f", [5])),
    ?assert(maps:get(entered, wasm_jit:counts()) > E0),
    ?assertEqual({ok, [7]}, wasm:call(Ii, ~"f", [2])),
    ?assertEqual({ok, [10]}, wasm:call(Ic, ~"f", [3])),
    ?assertEqual({ok, [10]}, wasm:call(O, ~"n", [])),
    ok = wasm:destroy(Ic), ok = wasm:destroy(Ii), ok = wasm:destroy(O).

%% An exported mutable global is a cell, and a function that reads and writes
%% one compiles. The sum crosses the sign bit, so a cell that held an i32 in
%% another form would answer differently from the interpreter.
a_function_that_uses_a_shared_global_compiles(_) ->
    M = build(~"(module
        (global $g (export \"g\") (mut i32) (i32.const 2147483646))
        (func (export \"f\") (param i32) (result i32)
          global.get $g local.get 0 i32.add global.set $g global.get $g))"),
    Opts = #{compile => true, compile_whole => true, compile_sync => true,
             compile_after => 1},
    {ok, Ic} = wasm:instantiate(M, #{}, Opts),
    {ok, Ii} = wasm:instantiate(M, #{}, #{}),
    _ = wasm:call(Ic, ~"f", [0]),
    _ = wasm:call(Ii, ~"f", [0]),
    E0 = maps:get(entered, wasm_jit:counts()),
    Compiled = [wasm:call(Ic, ~"f", [N]) || N <- [1, 1, 5, -9]],
    ?assert(maps:get(entered, wasm_jit:counts()) > E0),
    Interpreted = [wasm:call(Ii, ~"f", [N]) || N <- [1, 1, 5, -9]],
    ?assertEqual(Interpreted, Compiled),
    ?assertMatch([{ok, [2147483647]}, {ok, [-2147483648]} | _], Compiled),
    ?assertEqual(wasm:get_global(Ii, ~"g"), wasm:get_global(Ic, ~"g")),
    ok = wasm:destroy(Ic), ok = wasm:destroy(Ii).

%% The cell is one value: a write made by compiled code is what its importer
%% reads, and the reverse, with both sides compiled.
a_shared_global_is_one_value_across_compiled_instances(_) ->
    Exporter = build(~"(module
        (global $g (export \"g\") (mut i32) (i32.const 7))
        (func (export \"get\") (result i32) global.get $g)
        (func (export \"set\") (param i32) local.get 0 global.set $g))"),
    Importer = build(~"(module
        (global $g (import \"env\" \"g\") (mut i32))
        (func (export \"get\") (result i32) global.get $g)
        (func (export \"set\") (param i32) local.get 0 global.set $g))"),
    Opts = #{compile => true, compile_whole => true, compile_sync => true,
             compile_after => 1},
    {ok, A} = wasm:instantiate(Exporter, #{}, Opts),
    {ok, Ext} = wasm:extern(A, ~"g"),
    {ok, B} = wasm:instantiate(Importer, #{{~"env", ~"g"} => Ext}, Opts),
    {ok, [7]} = wasm:call(A, ~"get", []),
    {ok, [7]} = wasm:call(B, ~"get", []),
    {ok, []} = wasm:call(A, ~"set", [7]),
    {ok, []} = wasm:call(B, ~"set", [7]),
    E0 = maps:get(entered, wasm_jit:counts()),
    {ok, []} = wasm:call(B, ~"set", [-42]),
    ?assertEqual({ok, [-42]}, wasm:call(A, ~"get", [])),
    {ok, []} = wasm:call(A, ~"set", [99]),
    ?assertEqual({ok, [99]}, wasm:call(B, ~"get", [])),
    ?assert(maps:get(entered, wasm_jit:counts()) >= E0 + 4),
    ?assertMatch({ok, [99]}, wasm:get_global(A, ~"g")),
    ok = wasm:destroy(B), ok = wasm:destroy(A).

%% An owner that exports a table holding `$f', and two users that call it
%% through that table: one compiled, one interpreted.
crossing_pair(Callee) ->
    Owner = build(<<"(module (table (export \"t\") 1 funcref) (elem (i32.const 0) $f) ",
                    Callee/binary, ")">>),
    User = build(~"(module
        (type $t (func (param i32) (result i32)))
        (import \"o\" \"t\" (table 1 funcref))
        (func (export \"f\") (param i32) (result i32)
          local.get 0 i32.const 0 call_indirect (type $t)))"),
    {ok, O} = wasm:instantiate(Owner, #{}),
    {ok, T} = wasm:extern(O, ~"t"),
    Imports = #{{~"o", ~"t"} => T},
    Opts = #{compile => true, compile_whole => true, compile_sync => true,
             compile_after => 1},
    {ok, Ic} = wasm:instantiate(User, Imports, Opts),
    {ok, Ii} = wasm:instantiate(User, Imports, #{}),
    {O, Ic, Ii}.

%% A target in the unit is reached through the module's dispatcher for its
%% signature, a local call, and the crossing is only the fallback for a
%% foreign target. Fails on a generator that sends every table call through
%% `indirect_out/9'.
a_table_call_into_the_unit_is_a_local_dispatch(_) ->
    Wat = ~"(module (type $t (func (param i32) (result i32)))
        (table 1 funcref) (elem (i32.const 0) $fib)
        (func $fib (export \"f\") (param i32) (result i32)
          local.get 0 i32.const 2 i32.lt_u
          if (result i32) local.get 0
          else local.get 0 i32.const 1 i32.sub i32.const 0
               call_indirect (type $t)
               local.get 0 i32.const 2 i32.sub i32.const 0
               call_indirect (type $t) i32.add end))",
    {I, _, _, _} = unit_of(Wat),
    Text = unicode:characters_to_list(wasm_jit:dump(I)),
    ok = wasm:destroy(I),
    ?assertNotEqual(nomatch, string:find(Text, "'wasm_i_1'/5 =")),
    ?assertNotEqual(nomatch, string:find(Text, "apply 'wasm_i_1'/5")),
    check_module(fibi, Wat, [[0], [1], [2], [10], [20]]).

%% A table nothing can change after instantiation (not imported or
%% exported, never written, filled by constant segments) is static: a call
%% through it reads its target from a literal, with no lookup at run time.
%% The same table made writable, or exported, is not, and goes through
%% `wasm_exec:indirect_index_checked/5'. Answers agree with the interpreter either
%% way, including an empty slot, a slot past the end and a wrong type, and a
%% slot rewritten before the call.
a_table_nothing_can_change_is_resolved_when_compiled(_) ->
    Body = fun(Extra) -> iolist_to_binary([~"
        (type $t (func (param i32) (result i32)))
        (type $u (func (param i64) (result i64)))
        (table $tb 4 funcref)
        (elem (table $tb) (i32.const 0) func $dbl $neg)
        (elem (table $tb) (i32.const 3) func $wide)
        (func $dbl (param i32) (result i32) local.get 0 i32.const 2 i32.mul)
        (func $neg (param i32) (result i32) i32.const 0 local.get 0 i32.sub)
        (func $wide (param i64) (result i64) local.get 0)
        (func (export \"f\") (param i32 i32) (result i32)
          local.get 1 local.get 0 call_indirect (type $t))", Extra]) end,
    Static = Body(~""),
    %% A writer anywhere in the module is enough, called or not.
    Written = Body(~"(func $w i32.const 1 ref.func $dbl table.set $tb)"),
    Exported = iolist_to_binary([Body(~""), ~"(export \"tb\" (table $tb))"]),
    Args = [[Slot, V] || Slot <- [0, 1, 2, 3, 4, -1],
                         V <- [5, -1, -2147483648]],
    Dump = fun(Src) ->
                   Wat = iolist_to_binary(["(module ", Src, ")"]),
                   {I, _, _, _} = unit_of(Wat),
                   T = unicode:characters_to_list(wasm_jit:dump(I)),
                   ok = wasm:destroy(I),
                   T
           end,
    ?assertEqual(nomatch, string:find(Dump(Static), "indirect_index_checked")),
    ?assertNotEqual(nomatch, string:find(Dump(Written), "indirect_index_checked")),
    ?assertNotEqual(nomatch, string:find(Dump(Exported), "indirect_index_checked")),
    [check(Name, Src, Args, same)
     || {Name, Src} <- [{"static", Static}, {"written", Written},
                        {"exported", Exported}]],
    ok.

even_odd(OddExtra) ->
    iolist_to_binary([~"(module
        (global $g (mut i32) (i32.const 0))
        (func $even (export \"f\") (param i32) (result i32)
          local.get 0 i32.eqz if (result i32) i32.const 1
          else local.get 0 i32.const 1 i32.sub call $odd end)
        (func $odd (param i32) (result i32) ", OddExtra, ~"
          local.get 0 i32.eqz if (result i32) i32.const 0
          else local.get 0 i32.const 1 i32.sub call $even end))"]).

%% Position => arity of every generated function head, from the Core
%% `wasm_jit:dump/1' prints for the whole compilable unit.
heads(Wat) ->
    {I, _, _, _} = unit_of(Wat),
    Text = unicode:characters_to_list(wasm_jit:dump(I)),
    ok = wasm:destroy(I),
    {match, Ms} = re:run(Text, "'wasm_f_([0-9]+)'/([0-9]+) =",
                         [global, {capture, all_but_first, list}]),
    maps:from_list([{list_to_integer(P), list_to_integer(A)} || [P, A] <- Ms]).

%% `check/4' over a whole module rather than a list of functions.
check_module(Name, Wat, ArgSets) ->
    <<"(module", Rest/binary>> = Wat,
    Src = binary:part(Rest, 0, byte_size(Rest) - 1),
    check(Name, Src, ArgSets, fresh).
