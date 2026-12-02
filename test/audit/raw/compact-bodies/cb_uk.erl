-module(cb_uk).
%% unkernel_beam on one erlang_wasm build, in a fresh node:
%%   boot OUT        the boot to the shell prompt, in ms
%%   machines MAX OUT  boot machines one after another, each running `true',
%%                   appending a line per machine to OUT as it comes up, so
%%                   a node that aborts leaves its count behind
-export([main/1]).

main(["boot", Out]) ->
    {ok, _} = application:ensure_all_started(unkernel_beam),
    T0 = erlang:monotonic_time(millisecond),
    {ok, _Vm} = unkernel_beam:boot(#{output => self()}),
    ok = prompt(<<>>),
    Ms = erlang:monotonic_time(millisecond) - T0,
    ok = file:write_file(Out, io_lib:format("boot_ms ~b~n", [Ms]), [append]),
    erlang:halt(0);
main(["machines", Max, Out]) ->
    {ok, _} = application:ensure_all_started(unkernel_beam),
    machines(1, list_to_integer(Max), Out).

machines(N, Max, Out) when N > Max ->
    ok = file:write_file(Out, io_lib:format("all ~b up~n", [Max]), [append]),
    erlang:halt(0);
machines(N, Max, Out) ->
    {ok, Vm} = unkernel_beam:boot(#{}),
    {ok, _} = unkernel_beam:exec(Vm, "true", [], #{timeout => 120000}),
    ok = file:write_file(Out, io_lib:format("machine ~b up~n", [N]), [append]),
    machines(N + 1, Max, Out).

prompt(Acc) ->
    receive
        {unkernel_output, _, B} ->
            Acc1 = <<Acc/binary, B/binary>>,
            case binary:match(Acc1, <<"~ # ">>) of
                nomatch -> prompt(Acc1);
                _ -> ok
            end
    after 120000 ->
        erlang:error(no_prompt)
    end.
