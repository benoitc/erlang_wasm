-module(load_peak).
-export([main/1]).

main([Path, Mode]) ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, Bin} = file:read_file(Path),
    {Cold, {ok, H}} = timer:tc(wasm, load, [Bin]),
    case Mode of
        "cold" ->
            io:format("~B~n", [Cold]);
        "warm" ->
            {Hit, {ok, H}} = timer:tc(wasm, load, [Bin]),
            ok = wasm:unload(H),
            ok = wasm:unload(H),
            {error, not_loaded} = wasm_module_cache:get(H),
            {Reload, {ok, H}} = timer:tc(wasm, load, [Bin]),
            io:format("~B ~B ~B~n", [Cold, Hit, Reload])
    end,
    halt().
