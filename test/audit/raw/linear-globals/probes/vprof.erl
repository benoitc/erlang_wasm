-module(vprof).
-export([main/1]).
main([F]) ->
    {ok, B} = file:read_file(F),
    {ok, M} = wasm_decode:module(B),
    {ok, _} = wasm_validate:module(M),
    eprof:start(),
    {ok, _} = eprof:profile([], fun() -> wasm_validate:module(M) end),
    eprof:analyze(total, [{filter, [{time, 3000.0}]}]),
    halt().
