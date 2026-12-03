-module(restore_bench).
-export([main/1]).

main([Path]) ->
    {ok, _} = application:ensure_all_started(wasm_tools),
    Fresh = calls(Path, false),
    timer:sleep(1100),
    Restored = calls(Path, true),
    io:format("fresh_us=~b restored_us=~b~n", [Fresh, Restored]),
    halt().

calls(Path, Snapshot) ->
    {ok, C} = wasm_tools:load({file, Path}, #{snapshot => Snapshot}),
    Multiply = fun() ->
        {ok, 42} = wasm_tools:call(C, <<"multiply">>, #{<<"a">> => 6,
                                                       <<"b">> => 7})
    end,
    Multiply(),
    Times = [element(1, timer:tc(Multiply)) || _ <- lists:seq(1, 9)],
    ok = wasm_tools:unload(C),
    lists:nth(5, lists:sort(Times)).
