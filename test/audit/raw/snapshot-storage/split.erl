-module(split).
-export([main/1]).
%% In a fresh emulator: how long the interpreter's module load takes, and how
%% long the library key takes, each alone, in the order given.
main([Fix, Order]) ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, Bytes} = file:read_file(filename:join(Fix, "py_reactor.wasm")),
    Lib = filename:join(Fix, "py_reactor_lib"),
    Load = fun() -> {ok, _} = wasm:load(Bytes) end,
    Key = fun() -> {ok, A} = wasm_python:artifact(#{path => filename:join(Fix, "py_reactor.wasm"), lib => Lib}), A end,
    Fs = case Order of "load" -> [{load, Load}, {artifact_after_load, Key}];
                       "key" -> [{artifact_first, Key}, {load_after, Load}] end,
    io:format("~p~n", [[{N, element(1, timer:tc(F)) div 1000} || {N, F} <- Fs]]),
    halt().
