-module(guestcross).
-export([main/1, kernel/0, block/1, diagnose/2]).
-include_lib("wasm/include/wasm_exec.hrl").

%% A synthetic round trip. The kernel and its block read the same memory,
%% and the kernel can replace slot 1 without recompiling its caller.
main([Quality, Mode]) ->
    {ok, _} = application:ensure_all_started(wasm),
    Q = list_to_existing_atom(Quality),
    Opts = #{compile => true, compile_quality => Q, compile_after => 0},
    {ok, KM} = wasm:compile({wat, kernel()}),
    {ok, K} = wasm:instantiate(KM, #{}, Opts),
    ok = wait(K),
    {ok, Mem} = wasm:extern(K, <<"memory">>),
    {ok, Tab} = wasm:extern(K, <<"table">>),
    Im = #{{<<"env">>, <<"memory">>} => Mem, {<<"env">>, <<"table">>} => Tab},
    Bin = fun(D) ->
                  {ok, M} = wasm_wat:module(block(D)),
                  {ok, B} = wasm:encode(M), B
          end,
    Tracer = case Mode of "phases" -> phases(); _ -> undefined end,
    Rows = [install(Bin(D), D, K, Im, Opts, Mode) || D <- [1,2,3,4,5]],
    finish_phases(Tracer),
    io:format("~s ~s ~s~n", [Quality, Mode, lists:join(" ", [
        integer_to_list(lists:min([element(I, R) || R <- Rows]))
        || I <- lists:seq(1, 4)])]),
    ok = wasm:destroy(K),
    halt().

install(Bin, D, K, Imports, Opts, Mode) ->
    {Validate, {ok, M}} = timer:tc(wasm, compile, [Bin]),
    {ok, B} = wasm:instantiate(M, Imports, Opts#{compile_after => 1,
                                                  link => K}),
    %% The first crossing asks for background compilation on its return.
    First = fun() -> wasm:call(K, <<"drive">>, [1]) end,
    {Cold, {ok, [D]}} = case Mode of
        "profile" -> timer:tc(fun() ->
            {R, Diag} = diagnose(B, First),
            io:format("cold ~w~n", [Diag]), R
        end);
        _ -> timer:tc(First)
    end,
    {Compile, ok} = timer:tc(fun() -> wait(B) end),
    N = 20000,
    Expect = D * N,
    {Warm, {ok, [Expect]}} = timer:tc(wasm, call, [K, <<"drive">>, [N]]),
    case Mode of
        "profile" -> profile(K, B, D);
        _ -> ok
    end,
    ok = wasm:destroy(B),
    {Validate, Compile, Cold, Warm}.

wait(I) -> wait(I, erlang:monotonic_time(millisecond) + 10000).
wait(I, End) ->
    case wasm_instance:code_slot(I) of
        undefined ->
            erlang:monotonic_time(millisecond) < End orelse error(no_unit),
            erlang:yield(),
            wait(I, End);
        _ -> ok
    end.

%% Wall timestamps inside the public compile and the asynchronous worker.
%% Profile runs are separate from the timing set.
phases() ->
    P = spawn(fun() -> stamps(#{}) end),
    S = trace:session_create(guestphases, P, []),
    [1 = trace:function(S, M, [{'_',[],[{return_trace}]}], [local])
     || M <- [{wasm_validate,module,1}, {wasm_jit,compile,4},
              {wasm_core,forms,10}, {wasm_core,run_compiler,4},
              {compile,forms,2}, {code,load_binary,3}]],
    [trace:process(S, Target, true, [call,arity,monotonic_timestamp])
     || Target <- [self(),new_processes]],
    {S,P}.

finish_phases(undefined) -> ok;
finish_phases({S,P}) ->
    Ref = trace:delivered(S, all),
    receive {trace_delivered, all, Ref} -> ok end,
    trace:session_destroy(S),
    P ! {stop,self()},
    receive {done,P} -> ok end.

stamps(Ts) ->
    receive
        {trace_ts,P,call,M,T} -> stamps(Ts#{{P,M} => T});
        {trace_ts,P,return_from,M,_,T} ->
            {Start, Rest} = maps:take({P,M}, Ts),
            io:format("phase_us ~p ~b~n", [M,erlang:convert_time_unit(
                                                  T-Start,native,microsecond)]),
            stamps(Rest);
        {stop,P} -> P ! {done,self()}
    end.

%% Count table resolutions separately from the per-block diagnostics.
profile(K, B, D) ->
    S = trace:session_create(guestcross, self(), []),
    MFA = {wasm_exec, indirect_target, 5},
    try
        1 = trace:function(S, MFA, true, [call_count]),
        {R, Diag} = diagnose(B, fun() -> wasm:call(K, <<"drive">>, [20]) end),
        Expect = D * 20,
        {ok, [Expect]} = R,
        {call_count, N} = trace:info(S, MFA, call_count),
        io:format("warm resolutions ~b ~w~n", [N, Diag])
    after trace:session_destroy(S) end.

%% An opt-in probe for kwemu's one-function, stateful blocks. Run Fun in
%% the guest execution process. The match on the instance id excludes a
%% second instance using the same generated code. The function itself is
%% traced, so failed lease and stamp checks cannot count as compiled entry.
%% If the block compiles during Fun, repeat the probe once its slot exists.
diagnose(#inst{id = Id, funcs = {#fn{idx = F, nparams = NP} = Fn}} = B, Fun) ->
    IR = wasm_instance:compiler_ir(Fn, B),
    Verdict = wasm_core:can_compile(Fn, IR),
    SId = wasm_instance:code_slot(B),
    Collector = spawn(fun() -> collect(0, 0) end),
    S = trace:session_create(guestentry, Collector, []),
    I = #inst{id = Id, _ = '_'},
    try
        1 = trace:function(S, {wasm_exec, call, 5},
                           [{[I,'_',F,'_','_'],[],[]}], [local]),
        Armed = case SId of
            undefined -> false;
            _ ->
                Mod = wasm_code_slots:slot_module(SId),
                A = NP + 3,
                1 =:= trace:function(S, {Mod, wasm_f_0, A},
                         [{[I | lists:duplicate(A-1, '_')], [], []}], [local])
        end,
        1 = trace:process(S, self(), true, [call,arity]),
        Result = Fun(),
        1 = trace:process(S, self(), false, [call]),
        Ref = trace:delivered(S, self()),
        receive {trace_delivered, _, Ref} -> ok end,
        Collector ! {read, self()},
        receive {Collector, Compiled, Interp} ->
            {Result, #{slot_at_start => SId, eligibility => Verdict,
                       compiled_entries => case Armed of
                           true -> Compiled; false -> unobserved end,
                       interpreter_entries => Interp}}
        end
    after
        trace:session_destroy(S),
        Collector ! stop
    end.

collect(C, I) ->
    receive
        {trace, _, call, {wasm_exec,call,5}} -> collect(C, I+1);
        {trace, _, call, {_,wasm_f_0,_}} -> collect(C+1, I);
        {read, P} -> P ! {self(), C, I};
        stop -> ok
    end.

kernel() ->
    ~"(module
        (type $t (func (param i32) (result i32)))
        (memory (export \"memory\") 1)
        (table (export \"table\") 2 funcref)
        (elem (i32.const 0) func $helper)
        (func $helper (param i32) (result i32)
          local.get 0 i32.const 0 i32.load i32.add)
        (func (export \"drive\") (param $n i32) (result i32)
          (local $v i32)
          (block $end (loop $again
            local.get $n i32.eqz br_if $end
            local.get $v i32.const 1 call_indirect (type $t) local.set $v
            local.get $n i32.const 1 i32.sub local.set $n br $again))
          local.get $v))".

block(D) ->
    iolist_to_binary(["(module
      (type $t (func (param i32) (result i32)))
      (import \"env\" \"memory\" (memory 1))
      (import \"env\" \"table\" (table 2 funcref))
      (elem (i32.const 1) func $f)
      (func $f (export \"f\") (param i32) (result i32)
        i32.const 0 i32.const ", integer_to_list(D), " i32.store
        local.get 0 i32.const 0 call_indirect (type $t)))"]).
