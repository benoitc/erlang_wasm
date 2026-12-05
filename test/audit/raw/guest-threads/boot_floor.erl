-module(boot_floor).
-export([run/1]).
%% One beam.wasm boot: wall time, the largest heap a spawned process starts
%% with, and the node's peak memory, sampled each second.
run(Floor) ->
    {ok, _} = application:ensure_all_started(wasm),
    Self = self(),
    Rec = spawn(fun() -> rec(0) end),
    Peak = spawn(fun() -> peak(0) end),
    T0 = erlang:monotonic_time(millisecond),
    spawn_opt(fun() ->
        erlang:trace(self(), true, [procs, set_on_spawn, {tracer, Rec}]),
        R = beam_on_beam:eval("io:format(\"~p~n\", [lists:sum(lists:seq(1,10))]), halt().", #{}),
        Self ! {done, R}
    end, [{min_heap_size, Floor}]),
    receive {done, R} ->
        Ms = erlang:monotonic_time(millisecond) - T0,
        Rec ! {get, self()}, Peak ! {get, self()},
        MaxStart = receive {rec, X} -> X end,
        PeakMB = receive {peak, P} -> P end,
        Ok = R =:= {ok, #{stdout => <<"55\n">>, stderr => <<>>, exit_code => 0}},
        io:format("RESULT ok=~p ms=~p max_start_heap=~p peak_mb=~p~n", [Ok, Ms, MaxStart, PeakMB])
    after 900000 -> io:format("RESULT timeout~n")
    end.
rec(Max) ->
    receive
        {trace, _, spawn, P, _} ->
            W = case process_info(P, heap_size) of {heap_size, H} -> H; undefined -> 0 end,
            rec(max(Max, W));
        {get, To} -> To ! {rec, Max};
        _ -> rec(Max)
    end.
peak(Max) ->
    receive {get, To} -> To ! {peak, Max}
    after 1000 -> peak(max(Max, erlang:memory(total) div 1048576))
    end.
