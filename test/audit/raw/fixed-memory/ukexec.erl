-module(ukexec).
%% One compiled unkernel boot through unkernel_beam:boot/1: the prompt time,
%% the first exec/3 (which waits for the guest's terminal server), then three
%% programs timed together: `uname -s', `sha256sum' of 16 KiB, and a shell
%% loop of 300 iterations.
-export([main/1]).
main(_) ->
    {ok, _} = application:ensure_all_started(unkernel_beam),
    Self = self(),
    T0 = erlang:monotonic_time(millisecond),
    Log = spawn_link(fun() -> watch(Self, <<>>, #{}) end),
    {ok, Vm} = unkernel_beam:boot(#{output => Log}),
    receive {prompt, Tp} -> ok after 1800000 -> Tp = error(no_prompt) end,
    Mode = receive {mode, M} -> M after 0 -> unknown end,
    Ps = [P || P <- element(2, process_info(Vm, links)), is_pid(P)],
    InCode = [P || P <- Ps,
                   {current_stacktrace, St} <- [process_info(P, current_stacktrace)],
                   lists:any(fun({Mo, _, _, _}) -> lists:prefix("wasm_code_", atom_to_list(Mo)) end, St)],
    Wait = #{timeout => 600000},
    {First, {ok, #{exit_code := 0}}} = timer:tc(fun() -> unkernel_beam:exec(Vm, "true", [], Wait) end, millisecond),
    Input = binary:copy(<<"0123456789abcdef">>, 1024),
    {Work, [{ok, #{exit_code := 0}}, {ok, #{exit_code := 0, stdout := Sum}}, {ok, #{exit_code := 0}}]} =
        timer:tc(fun() ->
                     [unkernel_beam:exec(Vm, "uname", ["-s"], Wait),
                      unkernel_beam:exec(Vm, "sha256sum", [], Wait#{input => Input}),
                      unkernel_beam:exec(Vm, "sh", ["-c", "i=0; while [ $i -lt 300 ]; do i=$((i+1)); done"], Wait)]
                 end, millisecond),
    Want = binary:encode_hex(crypto:hash(sha256, Input), lowercase),
    true = binary:match(Sum, Want) =/= nomatch,
    io:format("RESULT mode=~s prompt_ms=~b first_exec_ms=~b work_ms=~b tasks=~b in_generated_code=~b~n",
              [Mode, Tp - T0, First, Work, length(Ps), length(InCode)]),
    erlang:halt(0).

watch(Main, Buf, Seen) ->
    receive
        {unkernel_output, _, Bytes} ->
            All = <<Buf/binary, Bytes/binary>>,
            S1 = mark(Main, All, <<"booting on erlang_wasm, compiled">>, {mode, compiled}, Seen),
            S2 = mark(Main, All, <<"booting on erlang_wasm, interpreted">>, {mode, interpreted}, S1),
            S3 = case maps:is_key(prompt, S2) orelse binary:match(All, <<"~ # ">>) =:= nomatch of
                     true -> S2;
                     false -> Main ! {prompt, erlang:monotonic_time(millisecond)}, S2#{prompt => true}
                 end,
            watch(Main, binary:part(All, max(0, byte_size(All) - 128), min(128, byte_size(All))), S3);
        _ ->
            watch(Main, Buf, Seen)
    end.

mark(Main, All, Needle, Msg, Seen) ->
    case maps:is_key(Msg, Seen) orelse binary:match(All, Needle) =:= nomatch of
        true -> Seen;
        false -> Main ! Msg, Seen#{Msg => true}
    end.
