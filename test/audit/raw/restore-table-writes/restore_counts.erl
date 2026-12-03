-module(restore_counts).
-export([main/1]).

main([Path]) ->
    {ok, _} = application:ensure_all_started(wasm_tools),
    {ok, C} = wasm_tools:load({file, Path}, #{snapshot => true}),
    Multiply = fun() -> {ok, 42} = wasm_tools:call(
        C, <<"multiply">>, #{<<"a">> => 6, <<"b">> => 7}) end,
    Multiply(),
    S = trace:session_create(?MODULE, self(), []),
    Funs = [{wasm_table, set, 3}, {wasm_table, set_many, 2},
            {wasm_engine, table_put, 2}],
    Traced = [F || F <- Funs, trace:function(S, F, true, [call_count]) =:= 1],
    Multiply(),
    [io:format("~p ~p~n", [F, trace:info(S, F, call_count)]) || F <- Traced],
    trace:session_destroy(S),
    ok = wasm_tools:unload(C),
    halt().
