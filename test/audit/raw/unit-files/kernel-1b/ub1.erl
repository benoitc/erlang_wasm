-module(ub1).
%% Step 1b (scratch): the unkernel kernel compiled. One boot per VM.
%%   collect SETFILE           boot interpreted; write the union of what every
%%                             task lowered, one function index per line
%%   build SETFILE CACHEDIR    compile that set before `_start', store it
%%   boot SETFILE CACHEDIR     load it from the cache before `_start', boot,
%%                             show a parked task in generated code
%%   interp                    boot interpreted, as the base side
%% Each prints one RESULT line. uk_vm is the scratch one: wasm:load/1 and a
%% `before_start' hook; the 32 MiB task floor as committed.
-export([main/1]).
-include_lib("wasm/include/wasm.hrl").
-include_lib("wasm/include/wasm_exec.hrl").

main([Mode | Args]) ->
    {ok, _} = application:ensure_all_started(wasm),
    Wasm = os:getenv("UK_WASM"),
    R = run(list_to_atom(Mode), Args, Wasm),
    io:format("RESULT mode=~s ~s load=~s~n", [Mode, R, load()]),
    erlang:halt(0).

run(collect, [SetFile], Wasm) ->
    {Tp, Vm} = boot(Wasm, #{}),
    #{inst := Inst} = persistent_term:get({uk_vm, context}),
    Id = Inst#inst.id,
    Ps = [P || P <- element(2, process_info(Vm, links)), is_pid(P)],
    Sets = [case process_info(P, {dictionary, {wasm_ir_keys, Id}}) of
                {{dictionary, {wasm_ir_keys, Id}}, undefined} -> [];
                {{dictionary, {wasm_ir_keys, Id}}, Ks} -> Ks;
                _ -> []
            end || P <- [Vm | Ps]],
    Set = lists:usort(lists:append(Sets)),
    ok = file:write_file(SetFile, [[integer_to_list(I), $\n] || I <- Set]),
    fmt("prompt_ms=~b processes=~b functions=~b", [Tp, length(Ps) + 1, length(Set)]);
run(build, [SetFile, Dir], Wasm) ->
    ok = application:set_env(wasm, code_cache_dir, Dir),
    Set = read_set(SetFile),
    Self = self(),
    Hook = fun(Inst) ->
               Peak = spawn(fun() -> peak(0) end),
               T0 = erlang:monotonic_time(millisecond),
               R = wasm_jit:compile(Inst, maps:merge(Inst#inst.limits, opts()), Set,
                                    generate),
               T1 = erlang:monotonic_time(millisecond),
               Peak ! {done, self()},
               P = receive {peak, X} -> X end,
               Self ! {built, R, T1 - T0, P},
               ok
           end,
    _ = boot_async(Wasm, #{before_start => Hook, compile => true}),
    receive
        {built, R, Ms, Peak} ->
            Bytes = lists:sum([filelib:file_size(F)
                               || F <- filelib:wildcard(filename:join(Dir, "*"))]),
            fmt("result=~0p compile_ms=~b peak_mib=~b cache_bytes=~b functions=~b",
                [short(R), Ms, Peak div 1048576, Bytes, length(Set)])
    after 3600000 -> "result=timeout"
    end;
run(boot, [SetFile, Dir], Wasm) ->
    ok = application:set_env(wasm, code_cache_dir, Dir),
    Set = read_set(SetFile),
    Self = self(),
    Hook = fun(Inst) ->
               T0 = erlang:monotonic_time(millisecond),
               R = wasm_jit:compile(Inst, maps:merge(Inst#inst.limits, opts()), Set,
                                    generate),
               Self ! {loaded, short(R), erlang:monotonic_time(millisecond) - T0},
               ok
           end,
    {Tp, Vm} = boot(Wasm, #{before_start => Hook, compile => true}),
    {loaded, R, LoadMs} = receive {loaded, _, _} = L -> L after 0 -> {loaded, none, 0} end,
    Ps = [P || P <- element(2, process_info(Vm, links)), is_pid(P)],
    InCode = [P || P <- Ps,
                   {current_stacktrace, St} <- [process_info(P, current_stacktrace)],
                   lists:any(fun({M, _, _, _}) ->
                                 lists:prefix("wasm_code_", atom_to_list(M))
                             end, St)],
    fmt("result=~0p load_ms=~b prompt_ms=~b tasks=~b tasks_in_generated_code=~b "
        "counts=~0p", [R, LoadMs, Tp, length(Ps), length(InCode), wasm_jit:counts()]);
run(diag, [SetFile, Dir, Secs], Wasm) ->
    ok = case Dir of
             "none" -> ok;
             _ -> application:set_env(wasm, code_cache_dir, Dir)
         end,
    Set = read_set(SetFile),
    Hook = fun(Inst) ->
               T0 = erlang:monotonic_time(millisecond),
               R = wasm_jit:compile(Inst, maps:merge(Inst#inst.limits, opts()), Set,
                                    generate),
               io:format(standard_error, "HOOK ~0p in ~b ms; slot ~0p~n",
                         [short(R), erlang:monotonic_time(millisecond) - T0,
                          wasm_instance:code_slot(Inst)]),
               ok
           end,
    Tracer = spawn(fun() -> tracer(0) end),
    {module, _} = code:ensure_loaded(wasm_exec),
    erlang:trace_pattern({wasm_exec, indirect_out, 9},
                         [{['_', '_', 11, '_', '_', '_', '_', '_', '_'], [], []}], [global]),
    erlang:trace_pattern({wasm_exec, indirect_index, 5},
                         [{[11, '_', '_', '_', '_'], [], []}], [global]),
    erlang:trace(all, true, [call, {tracer, Tracer}]),
    Vm = boot_async(Wasm, #{before_start => Hook, compile => true}),
    T0 = erlang:monotonic_time(millisecond),
    diag_loop(Vm, T0, T0 + 1000 * list_to_integer(Secs)),
    "diag=done";
run(interp, [], Wasm) ->
    {Tp, _} = boot(Wasm, #{}),
    fmt("prompt_ms=~b", [Tp]).

opts() -> #{compile => true, compile_quality => baseline, compile_shards => 1}.

short({ok, _} = R) -> R;
short(R) when is_atom(R) -> R;
short(R) -> element(1, R).

read_set(F) ->
    {ok, B} = file:read_file(F),
    [binary_to_integer(L) || L <- binary:split(B, <<"\n">>, [global, trim_all])].

boot(Wasm, Opts) ->
    T0 = erlang:monotonic_time(millisecond),
    Vm = boot_async(Wasm, Opts),
    Tp = receive {prompt, B} -> B - T0 after 1800000 -> error(no_prompt) end,
    {Tp, Vm}.

boot_async(Wasm, Opts) ->
    Self = self(),
    Log = spawn_link(fun() -> watch(Self, <<>>, false) end),
    {ok, Vm} = unkernel_beam:boot(Opts#{output => Log, module => Wasm}),
    Vm.

watch(Main, Buf, Seen) ->
    receive
        {unkernel_output, _, Bytes} ->
            All = <<Buf/binary, Bytes/binary>>,
            S = Seen orelse (binary:match(All, <<"~ # ">>) =/= nomatch andalso
                             (Main ! {prompt, erlang:monotonic_time(millisecond)}) =/= x),
            watch(Main, binary:part(All, max(0, byte_size(All) - 64),
                                    min(64, byte_size(All))), S)
    end.

peak(Max) ->
    receive {done, From} -> From ! {peak, Max}
    after 100 -> peak(max(Max, erlang:memory(total)))
    end.

fmt(F, A) -> lists:flatten(io_lib:format(F, A)).

tracer(N) when N >= 6 -> receive _ -> tracer(N) end;
tracer(N) ->
    receive
        {trace, Pid, call, {wasm_exec, F, Args}} ->
            {Inst, I, CallArgs} =
                case F of
                    indirect_out -> {lists:nth(1, Args), lists:nth(5, Args), lists:nth(6, Args)};
                    indirect_index -> {lists:nth(4, Args), lists:nth(3, Args), none}
                end,
            Check = case CallArgs of
                        [P0 | _] ->
                            Ld = fun(A) -> case wasm:read_memory(Inst, A band 16#FFFFFFFF, 8) of
                                               {ok, <<V:64/little-signed>>} -> V;
                                               E -> E
                                           end end,
                            Ptr = Ld(P0 + 40),
                            Fp = case is_integer(Ptr) of true -> Ld(Ptr + 40); false -> x end,
                            #{p0 => P0, ptr => Ptr, fnptr => Fp};
                        _ -> none
                    end,
            io:format(standard_error, "TRACE ~p ~s index=~p args=~0p mem=~0p~n",
                      [Pid, F, I, CallArgs, Check]),
            tracer(N + 1);
        _ -> tracer(N)
    end.

diag_loop(Vm, T0, End) ->
    receive
        {prompt, _} -> io:format(standard_error, "PROMPT~n", []), erlang:halt(0);
        {unkernel_exit, _, Code, Why} ->
            io:format(standard_error, "EXIT code ~p~n~P~n", [Code, Why, 60]),
            erlang:halt(0)
    after 3000 -> ok
    end,
    Now = erlang:monotonic_time(millisecond),
    Ps = [P || P <- element(2, process_info(Vm, links)), is_pid(P)],
    io:format(standard_error, "T+~b ms vm=~0p tasks=~b counts=~0p~n",
              [Now - T0, element(2, process_info(Vm, current_function)), length(Ps),
               wasm_jit:counts()]),
    [io:format(standard_error, "  ~p ~0p q=~b ~0p~n",
               [P, element(2, process_info(P, status)),
                element(2, process_info(P, message_queue_len)),
                lists:sublist(element(2, process_info(P, current_stacktrace)), 4)])
     || P <- lists:sublist(Ps, 6), is_process_alive(P)],
    case Now < End of true -> diag_loop(Vm, T0, End); false -> ok end.
load() -> lists:nth(2, string:tokens(os:cmd("sysctl -n vm.loadavg"), " {}")).
