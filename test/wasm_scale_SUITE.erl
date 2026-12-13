%% @doc What only goes wrong at size.
%%
%% Every other module in this repository is small, and that is exactly why a
%% real 1.8 MB one aborted the emulator the first time it was tried: a function
%% reference carried its whole instance, a table held a thousand of them, and
%% `ets:insert' copies without preserving sharing. Nineteen gigabytes from a
%% file under two megabytes.
%%
%% The cost was table entries times module size, so it needed both to be large
%% before it showed. These cases make both large, from text, so they run
%% anywhere with nothing to download.
-module(wasm_scale_SUITE).

-compile([export_all, nowarn_export_all]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").
-include("wasm_exec.hrl").

all() ->
    [a_big_table_does_not_multiply_the_instance,
     table_size_does_not_drive_memory,
     a_large_module_defers_its_lowering,
     a_deferred_body_runs_the_same,
     a_caller_that_never_instantiates_is_still_swept,
     fuse_is_part_of_the_function_cache,
     {group, globals}].

groups() ->
    [{globals, [],
      [an_initialiser_reads_earlier_globals_and_imports,
       an_initialiser_cannot_read_a_later_global,
       an_initialiser_cannot_read_a_mutable_global,
       a_table_initialiser_reads_only_imports,
       validating_is_linear_in_globals,
       instantiating_is_linear_in_globals,
       instantiating_is_linear_in_segments]}].

%% A memory is charged to the page keeper, which the application runs.
init_per_group(globals, Config) ->
    {ok, Started} = application:ensure_all_started(wasm),
    [{started, Started} | Config].

end_per_group(globals, Config) ->
    _ = [application:stop(A) || A <- lists:reverse(?config(started, Config))],
    ok.

%%% --------------------------------------------------------------- fixtures ---

%% A module with `Funcs' functions of some bulk each, and a table of `Entries'
%% references to one of them. Kept under the deferral threshold so the instance
%% really does hold lowered code, which is what made the original defect bite.
source(Funcs, Entries) ->
    Bodies = [io_lib:format("(func $f~p (result i32) ~s (i32.const ~p))",
                            [N, filler(), N])
              || N <- lists:seq(1, Funcs)],
    Elems = lists:duplicate(Entries, " $f1"),
    iolist_to_binary(
      ["(module (table ", integer_to_list(Entries), " funcref)\n",
       "(elem (i32.const 0)", Elems, ")\n",
       Bodies,
       "(func (export \"go\") (result i32) (call $f1))\n",
       "(func (export \"ind\") (param i32) (result i32)\n",
       "  (call_indirect (type 0) (local.get 0))))"]).

%% Enough instructions that a lowered body is worth something, so that copying
%% one per table entry would be unmistakable.
filler() ->
    lists:duplicate(200, "(drop (i32.const 1)) ").

compiled(Funcs, Entries) ->
    {ok, Parsed} = wasm_wat:module(source(Funcs, Entries)),
    {ok, Mod} = wasm_validate:module(Parsed),
    Mod.

%% ETS memory attributable to one instantiation, in bytes. Taken as a delta
%% around it, with the instance released afterwards so the measurement does not
%% accumulate across cases.
ets_cost(Mod) ->
    _ = erlang:garbage_collect(),
    Before = erlang:memory(ets),
    {ok, Inst} = wasm:instantiate(Mod, #{}),
    After = erlang:memory(ets),
    ok = wasm:destroy(Inst),
    After - Before.

%%% ------------------------------------------------------------------ cases ---

%% The case that would have caught it. Before the fix this instantiation wrote
%% one copy of the instance per table entry; the emulator aborted trying to
%% allocate the result.
a_big_table_does_not_multiply_the_instance(_Config) ->
    Mod = compiled(200, 1024),
    Cost = ets_cost(Mod),
    ct:pal("1024 entries over 200 functions: ~p KB of ETS", [Cost div 1024]),
    %% Generous: the instance is a few hundred kilobytes, so a per-entry copy
    %% would be hundreds of megabytes. Anything near the bound is the defect
    %% back, not drift.
    ?assert(Cost < 16 * 1024 * 1024).

%% The property behind it, stated as scaling rather than as a bound: sixteen
%% times the table must not cost sixteen times the module. A reference is a
%% small term now, so the difference is the entries themselves.
table_size_does_not_drive_memory(_Config) ->
    Small = ets_cost(compiled(200, 64)),
    Large = ets_cost(compiled(200, 1024)),
    ct:pal("64 entries: ~p KB, 1024 entries: ~p KB", [Small div 1024, Large div 1024]),
    %% 960 extra references, each a three-element tuple. Even at a hundred
    %% bytes apiece that is under 100 KB, where copying the instance again
    %% would be measured in hundreds of megabytes.
    ?assert(Large - Small < 4 * 1024 * 1024).

%% Above the threshold a module keeps its bodies undecoded until something
%% calls them, which is what makes a real language runtime instantiable at all.
a_large_module_defers_its_lowering(_Config) ->
    Deferred = compiled(300, 8),
    Eager = compiled(8, 8),
    ?assert(lowered_later(Deferred)),
    ?assertNot(lowered_later(Eager)).

%% Reaches into the instance rather than timing it, because a timing test for
%% this on a loaded box proves nothing.
lowered_later(Mod) ->
    {ok, Inst} = wasm:instantiate(Mod, #{}),
    Deferred = lists:any(fun(#fn{body = {lazy, _}}) -> true;
                            (_) -> false
                         end, tuple_to_list(Inst#inst.funcs)),
    ok = wasm:destroy(Inst),
    Deferred.

%% Lowered bodies and instance state are cached per process, and the process
%% doing the caching is whichever one *calls*, which need not be the one that
%% instantiated. The sweep that empties those caches used to be reachable only
%% from `remember/1', which a pure caller never reaches, so a long-lived caller
%% grew by a module's worth of lowered code per instance, for instances that
%% had already been destroyed, with nothing that would ever free it.
a_caller_that_never_instantiates_is_still_swept(_Config) ->
    Mod = compiled(300, 8),
    Self = self(),
    Caller = spawn_link(fun caller/0),
    Rounds = 4 * 128,          % several sweep intervals
    [begin
         {ok, I} = wasm:instantiate(Mod, #{}),
         Caller ! {call, I, Self},
         receive done -> ok after 30000 -> ct:fail(slow) end,
         ok = wasm:destroy(I)
     end || _ <- lists:seq(1, Rounds)],
    Ir = ir_entries(Caller),
    %% Each round lowers a handful of bodies, so leaking would leave one set
    %% per round. Bounded by the sweep interval instead, which is a fraction of
    %% the rounds, is the property.
    ?assert(Ir < Rounds, {ir_entries, Ir, rounds, Rounds}).

%% What the caller holds when nothing sweeps it: the control for the case
%% above, so a bound that passes for the wrong reason is visible.
ir_entries(Pid) ->
    {dictionary, D} = process_info(Pid, dictionary),
    length([1 || {{wasm_ir, _, _}, _} <- D]).

caller() ->
    receive
        {call, I, From} ->
            {ok, [1]} = wasm:call(I, ~"go", []),
            {ok, [1]} = wasm:call(I, ~"ind", [0]),
            From ! done,
            caller()
    end.

%% Deferring is an implementation detail and must stay one: the answer, the
%% traps and the indirect calls are the same either way.
a_deferred_body_runs_the_same(_Config) ->
    Deferred = compiled(300, 8),
    Eager = compiled(8, 8),
    [begin
         {ok, I} = wasm:instantiate(Mod, #{}),
         ?assertEqual({ok, [1]}, wasm:call(I, ~"go", [])),
         ?assertEqual({ok, [1]}, wasm:call(I, ~"ind", [0])),
         %% Twice, so the second call takes the cached path.
         ?assertEqual({ok, [1]}, wasm:call(I, ~"go", [])),
         ?assertMatch({error, _}, wasm:call(I, ~"ind", [8])),
         ok = wasm:destroy(I)
     end || Mod <- [Deferred, Eager]].

%% A module this small is lowered at instantiation and its function table is
%% cached per process, and the cache was keyed on the module alone. So an
%% instance built with `fuse => false' handed its unfused bodies to the next
%% one built with fusion on, and the other way round.
fuse_is_part_of_the_function_cache(_Config) ->
    {ok, P} = wasm_wat:module(~"(module (func (export \"f\") (param i32)
                                  (result i32)
                                  local.get 0 i32.const 5 i32.add))"),
    {ok, Mod} = wasm_validate:module(P),
    Body = fun(Opts) ->
                   {ok, I} = wasm:instantiate(Mod, #{}, Opts),
                   #fn{body = B} = element(1, I#inst.funcs),
                   ok = wasm:destroy(I),
                   B
           end,
    Fresh = fun(F) ->
                    Self = self(),
                    spawn(fun() -> Self ! {body, F()} end),
                    receive {body, B} -> B after 30000 -> ct:fail(slow) end
            end,
    Fused = Fresh(fun() -> Body(#{}) end),
    Unfused = Fresh(fun() -> Body(#{fuse => false}) end),
    ?assertNotEqual(Fused, Unfused),
    %% Both orders in one process, each against what a clean process builds.
    ?assertEqual({Unfused, Fused},
                 Fresh(fun() -> {Body(#{fuse => false}), Body(#{})} end)),
    ?assertEqual({Fused, Unfused},
                 Fresh(fun() -> {Body(#{}), Body(#{fuse => false})} end)).

%%% ---------------------------------------------------------------- globals ---

%% A global's initialiser reads the imports and the globals declared before
%% it, a segment's offset any immutable global, and the values are the ones
%% those initialisers made: `b' is (20 + 1) * 2 and the byte goes to 42.
an_initialiser_reads_earlier_globals_and_imports(_Config) ->
    {ok, Mod} = load(~"(module
      (import \"env\" \"base\" (global $base i32))
      (global $a i32 (i32.add (global.get $base) (i32.const 1)))
      (global $b i32 (i32.mul (global.get $a) (i32.const 2)))
      (memory 1)
      (data (global.get $b) \"!\")
      (func (export \"b\") (result i32) (global.get $b))
      (func (export \"at\") (param i32) (result i32)
        (i32.load8_u (local.get 0))))"),
    {ok, I} = wasm:instantiate(Mod, #{{~"env", ~"base"} => 20}),
    ?assertEqual({ok, [42]}, wasm:call(I, ~"b", [])),
    ?assertEqual({ok, [$!]}, wasm:call(I, ~"at", [42])),
    ok = wasm:destroy(I).

%% Nor a global declared after it, or itself.
an_initialiser_cannot_read_a_later_global(_Config) ->
    ?assertMatch({error, #{kind := unknown_global}},
                 load(~"(module
                   (global $a i32 (global.get $b))
                   (global $b i32 (i32.const 1)))")),
    ?assertMatch({error, #{kind := unknown_global}},
                 load(~"(module
                   (global $a i32 (global.get $a)))")).

%% Nor a mutable one, declared or imported: what it read would depend on
%% when.
an_initialiser_cannot_read_a_mutable_global(_Config) ->
    ?assertMatch({error, #{kind := constant_expression_required}},
                 load(~"(module
                   (global $m (mut i32) (i32.const 1))
                   (global $b i32 (global.get $m)))")),
    ?assertMatch({error, #{kind := constant_expression_required}},
                 load(~"(module
                   (import \"env\" \"m\" (global $m (mut i32)))
                   (global $b i32 (global.get $m)))")).

%% A table's initialiser sees the imports only: the module's own globals
%% come after the tables.
a_table_initialiser_reads_only_imports(_Config) ->
    {ok, _} = load(~"(module
      (import \"env\" \"f\" (global $f funcref))
      (table 1 funcref (global.get $f)))"),
    ?assertMatch({error, #{kind := unknown_global}},
                 load(~"(module
                   (global $g funcref (ref.null func))
                   (table 1 funcref (global.get $g)))")).

%% Validating a module of n globals is linear in n: each initialiser is
%% checked against a bound on the globals it may read, where it was given a
%% copy of them. Counted in reductions, which a busy machine does not move:
%% doubling n at most doubles them, with room for what does not grow, where a
%% quadratic step makes it four times. Fail-first: on the parent the ratio was
%% about four.
validating_is_linear_in_globals(_Config) ->
    linear(validate, 2000, fun(N) ->
                                   {ok, Parsed} =
                                       wasm_wat:module(globals_source(N, 0)),
                                   fun() ->
                                           {ok, _} =
                                               wasm_validate:module(Parsed)
                                   end
                           end).

%% Instantiating one is linear in n too: each initialiser reads the values
%% before it from a map that grows by one, where every global before it was
%% read again into a new tuple. Fail-first: on the parent the ratio was about
%% four.
instantiating_is_linear_in_globals(_Config) ->
    linear(instantiate, 2000, fun(N) -> instantiation(N, 0) end).

%% And in its segments: each active segment's offset was read from every
%% global dereferenced again, n globals for each of n segments. Doubling both
%% at most doubles the work now. Fail-first: on the parent the ratio was
%% about four.
instantiating_is_linear_in_segments(_Config) ->
    linear(segments, 1000, fun(N) -> instantiation(N, N) end).

%% A module of `N' globals and `Segments' data segments, instantiated and
%% destroyed.
instantiation(N, Segments) ->
    {ok, Mod} = load(globals_source(N, Segments)),
    fun() ->
            {ok, I} = wasm:instantiate(Mod, #{}),
            {ok, [1]} = wasm:call(I, ~"last", []),
            ok = wasm:destroy(I)
    end.

%% A module from its text, validated, without the module cache.
load(Text) ->
    {ok, Parsed} = wasm_wat:module(Text),
    wasm_validate:module(Parsed).

%% A module of `N' i32 globals, each but the first read from the one before,
%% and `Segments' one-byte data segments.
globals_source(N, Segments) ->
    iolist_to_binary(
      ["(module (memory 1) (global $g0 i32 (i32.const 1))",
       [io_lib:format("(global $g~b i32 (global.get $g~b))", [I, I - 1])
        || I <- lists:seq(1, N - 1)],
       [io_lib:format("(data (i32.const ~b) \"x\")", [K rem 65536])
        || K <- lists:seq(1, Segments)],
       "(func (export \"last\") (result i32) (global.get $g",
       integer_to_list(N - 1), ")))"]).

%% The reductions of `Prepare(N)'s answer and of `Prepare(2 * N)'s, each in a
%% process of its own so nothing else is counted, and the second at most two
%% and a half times the first.
linear(What, N, Prepare) ->
    R1 = reductions(Prepare(N)),
    R2 = reductions(Prepare(2 * N)),
    ct:pal("~p: ~b at ~b, ~b at ~b, x~.2f", [What, R1, N, R2, 2 * N, R2 / R1]),
    ?assert(R2 < 2.5 * R1, {not_linear, What, N, R1, R2}).

reductions(Fun) ->
    Self = self(),
    {Pid, Ref} = spawn_monitor(
                   fun() ->
                           {reductions, R0} = process_info(self(), reductions),
                           _ = Fun(),
                           {reductions, R1} = process_info(self(), reductions),
                           Self ! {self(), R1 - R0}
                   end),
    receive
        {Pid, R} -> erlang:demonitor(Ref, [flush]), R;
        {'DOWN', Ref, process, Pid, Why} -> error({not_measured, Why})
    end.
