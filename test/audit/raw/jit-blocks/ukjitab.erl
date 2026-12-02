-module(ukjitab).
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

counted() ->
    [{MFA, element(2, erlang:trace_info(MFA, call_count))} || MFA <- ?COUNTED].

run(Mode, Work) ->
    {ok, _} = application:ensure_all_started(unkernel_beam),
    {ok, Vm} = unkernel_beam:boot(#{jit => Mode =:= "jit"}),
    {ok, _} = unkernel_beam:exec(Vm, "true", [], #{timeout => 600000}),
    {Cmd, Want} = work(Work),
    get(count) =:= true andalso counting(),
    {Us, {ok, #{stdout := Out, exit_code := 0}}} =
        timer:tc(fun() -> unkernel_beam:exec(Vm, "sh", ["-c", Cmd], #{timeout => 3600000}) end),
    true = binary:match(Out, Want) =/= nomatch,
    io:format("RESULT ~0p~n", [#{mode => Mode, work => Work, ms => Us div 1000,
                                 code_mb => erlang:memory(code) div 1048576,
                                 jit => uk_jit:stats(Vm), tier => wasm_jit:counts()}]),
    get(count) =:= true andalso
        io:format("COUNTS ~0p~nDIAG ~0p~n", [counted(), wasm_jit:diagnostics()]),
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
