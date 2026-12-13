#!/usr/bin/env escript
%% Measurement only. Build a unit file of WASM from a list of functions.
%%   build.escript WASM HOT OUT SHARDS     SHARDS auto, or a count
%%   build.escript words WASM UNIT         IR words (flat size) per unit
-mode(compile).
-include_lib("wasm/include/wasm_exec.hrl").
main(["words", Wasm, File]) ->
    {ok, _} = application:ensure_all_started(wasm),
    logger:set_primary_config(level, error),
    {ok, H} = wasm:load_file(Wasm),
    {ok, M} = wasm_module_cache:get(H),
    View = wasm_instance:compile_view(M),
    ByIdx = maps:from_list([{F#fn.idx, F} || F <- tuple_to_list(View#inst.funcs),
                                             is_record(F, fn)]),
    {ok, Bin} = file:read_file(File),
    {ok, #{units := Us}} = wasm_unit_file:decode(Bin),
    Words = [lists:sum([erts_debug:flat_size(
                          wasm_instance:compiler_ir(maps:get(I, ByIdx), View))
                        || I <- Fs]) || #{functions := Fs} <- Us],
    io:format("words units=~b per_unit=~w total=~b~n",
              [length(Us), Words, lists:sum(Words)]),
    halt();
main([Wasm, Hot, Out, Shards]) ->
    {ok, _} = application:ensure_all_started(wasm),
    logger:set_primary_config(level, error),
    {ok, H} = wasm:load_file(Wasm),
    {ok, B} = file:read_file(Hot),
    Fs = [binary_to_integer(L)
          || L <- binary:split(B, <<"\n">>, [global, trim_all])],
    Opts = case Shards of
               "auto" -> #{functions => Fs};
               N -> #{functions => Fs, compile_shards => list_to_integer(N)}
           end,
    {T, {ok, Unit, Info}} = timer:tc(wasm, precompile, [H, Opts]),
    ok = file:write_file(Out, Unit),
    Units = case wasm_unit_file:decode(Unit) of
                {ok, #{units := Us}} ->
                    [{S, length(F), byte_size(Bm)}
                     || #{slot := S, functions := F, beam := Bm} <- Us];
                {ok, #{slot := S, functions := F, beam := Bm}} ->
                    [{S, length(F), byte_size(Bm)}]
            end,
    io:format("build us=~b bytes=~b units=~b detail=~w info=~0p~n",
              [T, byte_size(Unit), length(Units), Units, Info]),
    halt().
