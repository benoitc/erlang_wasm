-module(cross).
%% Measurement only. The calls from one unit of a group into another, per
%% request: a trace counter on each unit's exported functions counts the
%% calls that came through the export, and only another unit calls a
%% function that way (`invoke/6' excluded).
-export([start/0, stop/1]).

start() ->
    Mods = [M || {H, _, _} <- wasm_code_slots:resident(),
                 M <- [H | wasm_code_slots:followers(H)]],
    MFAs = [{M, F, A} || M <- Mods, {F, A} <- erlang:get_module_info(M, exports),
                         F =/= invoke, F =/= module_info],
    [erlang:trace_pattern(MFA, true, [call_count]) || MFA <- MFAs],
    MFAs.

stop(MFAs) ->
    Cs = lists:reverse(lists:sort(
           [{C, MFA} || MFA <- MFAs,
                        {call_count, C} <- [erlang:trace_info(MFA, call_count)],
                        is_integer(C), C > 0])),
    N = lists:sum([C || {C, _} <- Cs]),
    Top = lists:sublist(Cs, 25),
    io:format("called ~b of ~b; top 25 take ~.1f%:~n~p~n",
              [length(Cs), length(MFAs),
               100 * lists:sum([C || {C, _} <- Top]) / max(N, 1), Top]),
    [erlang:trace_pattern(MFA, false, [call_count]) || MFA <- MFAs],
    N.
