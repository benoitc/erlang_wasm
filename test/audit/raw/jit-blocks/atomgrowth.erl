-module(atomgrowth).
%% Atoms the node gains compiling every block given, one after another in one
%% node, each instance destroyed once its code is published so slots are
%% reused, after one compile that loads the compiler. Prints the total and
%% the growth after each tenth of the list.
-export([main/1]).
main([Dir]) ->
    Files = lists:sort(filelib:wildcard(filename:join(Dir, "*/*.wasm"))),
    {ok, _} = application:ensure_all_started(wasm),
    {ok, P} = wasm:compile({wat, ~"(module (memory (export \"memory\") 1) (table (export \"table\") 1 funcref))"}),
    {ok, PI} = wasm:instantiate(P, #{}, #{}),
    {ok, Mem} = wasm:extern(PI, ~"memory"), {ok, Tab} = wasm:extern(PI, ~"table"),
    Imports = #{{~"env", ~"memory"} => Mem, {~"env", ~"table"} => Tab},
    Opts = #{compile => true, compile_after => 0, compile_quality => baseline},
    one(hd(Files), Imports, Opts),
    A0 = erlang:system_info(atom_count),
    {N, Failed} = lists:foldl(
        fun(F, {K, Fl}) ->
            R = one(F, Imports, Opts),
            K rem 25 =:= 24 andalso
                io:format("after ~b: +~b atoms~n", [K + 1, erlang:system_info(atom_count) - A0]),
            {K + 1, Fl + case R of ok -> 0; _ -> 1 end}
        end, {0, 0}, Files),
    io:format("RESULT ~0p~n", [#{blocks => N, not_compiled => Failed,
                                 atoms => erlang:system_info(atom_count) - A0}]),
    halt().

one(F, Imports, Opts) ->
    {ok, B} = file:read_file(F),
    {ok, M} = wasm:compile(B),
    {ok, I} = wasm:instantiate(M, Imports, Opts),
    R = wasm_jit:await(I, 120000),
    ok = wasm:destroy(I),
    R.
