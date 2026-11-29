-module(ukmc).
-export([main/1]).
main(_) ->
    wasm_memcount:init(),
    {ok, _} = application:ensure_all_started(unkernel_beam),
    Self = self(),
    T0 = erlang:monotonic_time(millisecond),
    Log = spawn_link(fun() -> watch(Self, <<>>) end),
    {ok, _Vm} = unkernel_beam:boot(#{output => Log}),
    receive {prompt, Tp} -> ok after 3600000 -> Tp = error(no_prompt) end,
    io:format("PROMPT ~b ms~n", [Tp - T0]),
    wasm_memcount:report(),
    erlang:halt(0).
watch(Main, Buf) ->
    receive
        {unkernel_output, _, Bytes} ->
            All = <<Buf/binary, Bytes/binary>>,
            case binary:match(All, <<"~ # ">>) of
                nomatch -> ok;
                _ -> Main ! {prompt, erlang:monotonic_time(millisecond)}
            end,
            watch(Main, binary:part(All, max(0, byte_size(All) - 128), min(128, byte_size(All))))
    end.
