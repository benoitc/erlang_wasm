-module(ukaot).
%% One unkernel boot to the prompt through unkernel_beam:boot/1, as an
%% embedder does it: whether the banner said compiled, the prompt time, and
%% how many parked tasks are in generated code at the prompt.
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
    io:format("RESULT mode=~s prompt_ms=~b tasks=~b in_generated_code=~b load=~s~n",
              [Mode, Tp - T0, length(Ps), length(InCode),
               lists:nth(2, string:tokens(os:cmd("sysctl -n vm.loadavg"), " {}"))]),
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
            watch(Main, binary:part(All, max(0, byte_size(All) - 128), min(128, byte_size(All))), S3)
    end.

mark(Main, All, Needle, Msg, Seen) ->
    case maps:is_key(Msg, Seen) orelse binary:match(All, Needle) =:= nomatch of
        true -> Seen;
        false -> Main ! Msg, Seen#{Msg => true}
    end.
