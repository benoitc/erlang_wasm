#!/usr/bin/env escript
%% Measurement only. G3-L: lowering a whole guest for the engine, as the
%% first native call does (`wasm_vm_lower:lower/1', then the loader), timed
%% inside one emulator; run under `/usr/bin/time -l' for its peak size.
%%
%%   lower.escript WASM
-mode(compile).

main([Wasm]) ->
    {ok, _} = application:ensure_all_started(wasm),
    logger:set_primary_config(level, error),
    {ok, H} = wasm:load_file(Wasm),
    Stub = fun(_, _) -> {ok, [0]} end,
    Imports = (wasi_preview1:imports(#{}))#{
                {~"worker", ~"result"} => fun(_, _) -> {ok, []} end,
                {~"worker", ~"context"} => Stub,
                {~"worker", ~"context_size"} => Stub},
    {ok, I} = wasm:instantiate(H, Imports, #{execution => native}),
    {TL, {ok, Bin, Info}} = timer:tc(wasm_vm_lower, lower, [I]),
    {TV, {ok, _Code}} = timer:tc(wasm_mem_nif, vm_load, [Bin]),
    io:format("lower_us ~b~nload_us ~b~ntotal_us ~b~nbytecode_bytes ~b~n"
              "info ~p~n", [TL, TV, TL + TV, byte_size(Bin), Info]),
    halt().
