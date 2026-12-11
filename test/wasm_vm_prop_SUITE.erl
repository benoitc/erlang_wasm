%% Generated programs, run by the interpreter and by the native engine
%% (`execution => native'), compared.
%%
%% The programs are `wasm_core_prop_SUITE''s: expression trees over every
%% operation the compiled tier claims, of all four value types, passed through
%% calls, a table, globals, memory, locals and blocks; and statement programs
%% of blocks, loops, `if's and branch tables over a few locals. Each is run on
%% a default instance and on a native one, and the two answers must be the
%% same term (an error's whole context included), as must the globals each
%% left. A program the engine never entered compared the interpreter with
%% itself, and fails.
%%
%% Gate C2-P of the engine's RFC: the properties hold, no call raises, and the
%% atom table does not grow while guest values run through the engine.
-module(wasm_vm_prop_SUITE).

-compile([export_all, nowarn_export_all]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").
-include_lib("proper/include/proper.hrl").
-include_lib("wasm/include/wasm_exec.hrl").

%% Fewer under ThreadSanitizer, which looks for races these runs one after
%% another cannot have, and runs each several times slower.
-define(NUMTESTS, case os:getenv("WASM_NIF_SANITIZE") of
                      "thread" -> 50;
                      _ -> 500
                  end).
-define(GEN, wasm_core_prop_SUITE).

all() ->
    [trees_agree, control_flow_agrees, no_atoms_are_made].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(wasm),
    case wasm_vm:available() of
        true -> Config;
        false -> {skip, "the native engine is not built on this node"}
    end.

%% The properties load as fast as the cache admits, so the last second they
%% ran is spent: the suite after this one would find the node's load rate
%% used up and be refused. Wait for the next second.
end_per_suite(_) ->
    timer:sleep(1000 - erlang:monotonic_time(millisecond) rem 1000 + 50).

%%% ----------------------------------------------------------------- cases ---

trees_agree(_) ->
    run_prop(?FORALL({Tree, Args},
                     {oneof([?GEN:tree(4, T) || T <- [i32, i64, f32, f64]]),
                      args()},
                     agrees(?GEN:wat(Tree), Args))).

control_flow_agrees(_) ->
    run_prop(?FORALL({Program, A}, {?GEN:program(), ?GEN:int32()},
                     agrees(?GEN:program_wat(Program), [A]))).

%% Guest values go into the engine and come back as terms: none of them may
%% become an atom. Measured after a first run, so atoms the code itself makes
%% once (module loading, the first trap of each kind) are already there.
no_atoms_are_made(_) ->
    Prop = ?FORALL({Tree, Args},
                   {oneof([?GEN:tree(4, T) || T <- [i32, i64, f32, f64]]),
                    args()},
                   agrees(?GEN:wat(Tree), Args)),
    ?assert(proper:quickcheck(Prop, [{numtests, 100}, quiet])),
    Before = erlang:system_info(atom_count),
    ?assert(proper:quickcheck(Prop, [{numtests, ?NUMTESTS}, quiet])),
    ?assertEqual(Before, erlang:system_info(atom_count)).

%% The generator's arguments, the f32 one rounded to an f32. A double that is
%% not one is no f32 value: the engine rounds it on the way in, where the
%% interpreter carries the double until an operation rounds it, so the two
%% would differ on what the caller got wrong.
args() ->
    ?LET([A, B, C, D], ?GEN:args(), [A, B, f32(C), D]).

f32(F) ->
    <<R:32/float>> = <<F:32/float>>,
    R.

%%% ------------------------------------------------------------- the check ---

%% A program loaded through the cache, as the engine requires, and given back
%% to it after, so the cache never fills.
agrees(Wat, Args) ->
    case load(Wat) of
        {error, E} ->
            ct:pal("generated invalid module:~n~s~n~p", [Wat, E]),
            false;
        {ok, M} ->
            try compare(M, Args, Wat)
            after
                ok = wasm:unload(M)
            end
    end.

%% The cache admits so many loads a second; past that, wait for the next.
load(Wat) ->
    case wasm:load({wat, Wat}) of
        {error, {load_rate_exceeded, _}} ->
            timer:sleep(20),
            load(Wat);
        Other ->
            Other
    end.

compare(M, Args, Wat) ->
    Interpreted = run(M, #{memory_opts => #{0 => #{kind => native}}}, Args),
    {Native, Runs} = entries(fun() -> run(M, #{execution => native}, Args) end),
    case {Interpreted =:= Native, Runs > 0} of
        {true, true} ->
            true;
        {false, _} ->
            ct:pal("MISMATCH~n~s~nargs ~p~ninterpreted ~p~nnative ~p",
                   [Wat, Args, Interpreted, Native]),
            false;
        {_, false} ->
            ct:pal("NOT IN THE ENGINE~n~s", [Wat]),
            false
    end.

%% The answer and the globals it left, or what it raised: a raise is a
%% failure of the property, never of the run.
run(M, Opts, Args) ->
    {ok, I} = wasm:instantiate(M, #{}, Opts),
    try
        R = wasm:call(I, ~"f", Args),
        Globals = [wasm_global:value(G)
                   || G <- tuple_to_list((wasm_instance:mut(I))#mut.globals)],
        {comparable(R), Globals}
    catch
        Class:Reason -> {raised, Class, Reason}
    after
        ok = wasm:destroy(I)
    end.

comparable({error, #{} = E}) -> {error, maps:remove(stacktrace, E)};
comparable(R) -> R.

entries(Fun) ->
    MFA = {wasm_mem_nif, vm_start, 8},
    {module, _} = code:ensure_loaded(wasm_mem_nif),
    1 = erlang:trace_pattern(MFA, true, [call_count]),
    _ = erlang:trace_pattern(MFA, restart, [call_count]),
    R = Fun(),
    {call_count, N} = erlang:trace_info(MFA, call_count),
    _ = erlang:trace_pattern(MFA, false, [call_count]),
    {R, N}.

run_prop(P) ->
    ?assert(proper:quickcheck(P, [{numtests, ?NUMTESTS}, {to_file, user}])).
