-module(blockmem).
%% What one compiled block costs to keep loaded: for each `.wasm' given, in
%% one node, compiled through the public path as `blockcompile' does, the
%% growth of `erlang:memory/1' code and system, and of the atom count, from
%% just before its compile to just after its slot is published. Every
%% instance stays alive, so no slot is reused: give at most 12 files a node.
%% One compile before them loads the compiler and is not measured.
%%
%%     erl -noshell -pa . -pa _build/default/lib/*/ebin -run blockmem main F...
-export([main/1]).

main(Files) ->
    {ok, _} = application:ensure_all_started(wasm),
    Imports = imports(),
    Opts = #{compile => true, compile_after => 0, compile_quality => baseline},
    %% The node's first compile loads the OTP compiler, its code and atoms:
    %% done once here, not measured.
    {ok, W} = wasm:compile({wat, ~"(module (import \"env\" \"memory\" (memory 1))
        (func (export \"f\") (param i64) (result i64)
          (block (result i64) (loop (result i64)
            local.get 0 i64.const 1 i64.add))))"}),
    {ok, WI} = wasm:instantiate(W, maps:with([{~"env", ~"memory"}], Imports), Opts),
    ok = until_compiled(WI, erlang:monotonic_time()),
    put(warm, WI),
    _ = [measure(F, Imports, Opts) || F <- Files],
    erlang:halt(0).

measure(File, Imports, Opts) ->
    {ok, Bin} = file:read_file(File),
    garbage(),
    C0 = erlang:memory(code),
    S0 = erlang:memory(system),
    A0 = erlang:system_info(atom_count),
    {ok, M} = wasm:compile(Bin),
    {ok, I} = wasm:instantiate(M, Imports, Opts),
    ok = until_compiled(I, erlang:monotonic_time()),
    garbage(),
    io:format("~0p.~n", [#{file => File, wasm_bytes => byte_size(Bin),
                           code => erlang:memory(code) - C0,
                           system => erlang:memory(system) - S0,
                           atoms => erlang:system_info(atom_count) - A0}]),
    put({keep, File}, I).

%% Lets the compiler's process exit and every process collect, so that what
%% is left is what the loaded code holds.
garbage() ->
    timer:sleep(200),
    _ = [erlang:garbage_collect(P) || P <- processes()],
    ok.

until_compiled(I, T0) ->
    case wasm_instance:code_slot(I) of
        undefined ->
            Waited = erlang:convert_time_unit(erlang:monotonic_time() - T0,
                                              native, second),
            Waited < 120 orelse erlang:error(not_compiled),
            timer:sleep(5),
            until_compiled(I, T0);
        _ ->
            ok
    end.

imports() ->
    {ok, P} = wasm:compile({wat, ~"(module (memory (export \"memory\") 1)
                                   (table (export \"table\") 1 funcref))"}),
    {ok, PI} = wasm:instantiate(P, #{}, #{}),
    {ok, Mem} = wasm:extern(PI, ~"memory"),
    {ok, Tab} = wasm:extern(PI, ~"table"),
    #{{~"env", ~"memory"} => Mem, {~"env", ~"table"} => Tab}.
