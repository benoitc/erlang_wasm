-module(ukjitab_split).
%% One unkernel workload in a fresh node, as the jit-blocks prompt gives it:
%%
%%     erl -noshell -pa . -pa _build/default/lib/*/ebin -run ukjitab main jit sha
%%
%% A third argument, a directory, also writes the bytes of every module the
%% node compiles under 1 MiB (kwemu's blocks) there. Capture runs are not
%% timed runs: the trace is on for the whole node.
-export([main/1]).
main([Mode, Work]) ->
    run(Mode, Work);
main([Mode, Work, "count"]) ->
    put(count, true),
    run(Mode, Work);
main([Mode, Work, "split"]) ->
    put(count, split),
    run(Mode, Work);
main([Mode, Work, Dir]) ->
    capture(Dir),
    run(Mode, Work).

%% Call counts for where a crossing went: every crossing into an instance that
%% compiles, each entry into compiled code from one, every interpreted call
%% (crossings that did not enter compiled code, and the few outermost calls),
%% and each ask a crossing made.
-define(COUNTED, [{wasm_jit, crossing, 8}, {wasm_jit, cross_into, 9},
                  {wasm_exec, call, 5}, {wasm_jit, held_ask, 2}]).

counting() ->
    [{module, _} = code:ensure_loaded(M) || {M, _, _} <- ?COUNTED],
    [_ = erlang:trace_pattern(MFA, true, [call_count]) || MFA <- ?COUNTED],
    ok.

%% The split: block leases taken (lease_call/2: from a crossing only a block,
%% whose identity is a reference, leases that way) by call count; then, by a
%% call trace that carries arities and never the instance, the crossings that
%% invoked the kernel's code (a sha256 stamp) and the interpreted calls handed
%% a code_module, which only an `{error, not_compiled}' answer does, tallied
%% by function index.
splitting() ->
    counting(),
    {module, _} = code:ensure_loaded(wasm_code_slots),
    1 = erlang:trace_pattern({wasm_code_slots, lease_call, 2}, true, [call_count]),
    Tally = spawn(fun() -> tally(#{}) end),
    register(split_tally, Tally),
    1 = erlang:trace_pattern({wasm_jit, cross_invoke, 9},
                             [{['_', '$1', '_', '_', '$2', '_', '_', '_', '_'],
                               [{is_binary, '$1'}], [{message, {{kernel, '$2'}}}]}],
                             [local]),
    1 = erlang:trace_pattern({wasm_exec, call, 5},
                             [{['_', '_', '$1', '_', #{code_module => '_'}],
                               [], [{message, {{not_compiled, '$1'}}}]}],
                             [local]),
    _ = erlang:trace(all, true, [call, arity, {tracer, Tally}]),
    ok.

tally(Acc) ->
    receive
        {trace, _, call, _, {Kind, F}} ->
            tally(maps:update_with({Kind, F}, fun(N) -> N + 1 end, 1, Acc));
        {report, From} ->
            From ! {tally, Acc},
            tally(Acc);
        _ ->
            tally(Acc)
    end.

report() ->
    _ = erlang:trace(all, false, [call]),
    timer:sleep(2000),
    split_tally ! {report, self()},
    receive {tally, Acc} -> Acc end.

counted() ->
    [{MFA, element(2, erlang:trace_info(MFA, call_count))} || MFA <- ?COUNTED].

run(Mode, Work) ->
    {ok, _} = application:ensure_all_started(unkernel_beam),
    {ok, Vm} = unkernel_beam:boot(#{jit => Mode =:= "jit"}),
    {ok, _} = unkernel_beam:exec(Vm, "true", [], #{timeout => 600000}),
    {Cmd, Want} = work(Work),
    case get(count) of
        true -> counting();
        split -> splitting();
        _ -> ok
    end,
    {Us, {ok, #{stdout := Out, exit_code := 0}}} =
        timer:tc(fun() -> unkernel_beam:exec(Vm, "sh", ["-c", Cmd], #{timeout => 3600000}) end),
    true = binary:match(Out, Want) =/= nomatch,
    io:format("RESULT ~0p~n", [#{mode => Mode, work => Work, ms => Us div 1000,
                                 jit => uk_jit:stats(Vm), tier => wasm_jit:counts()}]),
    get(count) =:= true andalso
        io:format("COUNTS ~0p~nDIAG ~0p~n", [counted(), wasm_jit:diagnostics()]),
    get(count) =:= split andalso
        begin
            Acc = report(),
            Sum = fun(K) -> lists:sum([N || {{K1, _}, N} <- maps:to_list(Acc), K1 =:= K]) end,
            Top = fun(K) -> lists:sublist(lists:reverse(lists:keysort(2,
                      [{F, N} || {{K1, F}, N} <- maps:to_list(Acc), K1 =:= K])), 12) end,
            io:format("SPLIT ~0p~n", [counted() ++
                [{lease_call, element(2, erlang:trace_info({wasm_code_slots, lease_call, 2}, call_count))},
                 {kernel_invokes, Sum(kernel)}, {not_compiled, Sum(not_compiled)},
                 {kernel_functions_invoked, map_size(maps:filter(fun({K, _}, _) -> K =:= kernel end, Acc))},
                 {top_kernel, Top(kernel)}, {top_not_compiled, Top(not_compiled)}]])
        end,
    erlang:halt(0).

work("loop") -> {"i=0; while [ $i -lt 10000 ]; do i=$((i+1)); done; echo $i", <<"10000">>};
work("sha") -> {"head -c 1048576 /dev/zero | sha256sum", <<"30e14955">>};
work("sort") -> {"seq 20000 | sort -r | tail -n 1", <<"1">>}.

capture(Dir) ->
    ok = filelib:ensure_path(Dir),
    Tracer = spawn(fun() -> write_blocks(Dir, 0) end),
    {module, wasm} = code:ensure_loaded(wasm),
    1 = erlang:trace_pattern({wasm, compile, 1}, true, [global]),
    erlang:trace(all, true, [call, {tracer, Tracer}]),
    ok.

write_blocks(Dir, N) ->
    receive
        {trace, _Pid, call, {wasm, compile, [Bin]}}
          when is_binary(Bin), byte_size(Bin) < 1048576 ->
            Name = filename:join(Dir, io_lib:format("block-~4..0b.wasm", [N])),
            ok = file:write_file(Name, Bin),
            write_blocks(Dir, N + 1);
        _ ->
            write_blocks(Dir, N)
    end.
