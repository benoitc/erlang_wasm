-module(codesize).
-export([main/1]).
%% Bytes of generated BEAM code one copy of a snippet adds: the compiled tier's
%% module for K = 1 and K = 21 copies, compiled from the Core it produced.
main([Snip]) ->
    {ok, _} = application:ensure_all_started(wasm),
    {module, compile} = code:ensure_loaded(compile),
    [S1, S21] = [size_for(Snip, K) || K <- [1, 21]],
    io:format("CODESIZE ~.1f bytes/copy (~b, ~b)~n", [(S21 - S1) / 20, S1, S21]),
    halt().
size_for(Snip, K) ->
    Self = self(),
    Tracer = spawn(fun() -> wait(Self) end),
    1 = erlang:trace_pattern({compile, forms, 2}, true, [global]),
    _ = erlang:trace(all, true, [call, {tracer, Tracer}]),
    Src = iolist_to_binary(
            ["(module (memory 1)\n (func (export \"bench\") (param $n i32) (result i32)\n",
             "  (local $i i32) (local $t i32) (local $u i64)\n",
             "  (block $done (loop $l\n",
             "    (br_if $done (i32.ge_u (local.get $i) (local.get $n)))\n",
             lists:duplicate(K, [Snip, "\n"]),
             "    (local.set $i (i32.add (local.get $i) (i32.const 1)))\n",
             "    (br $l)))\n  (local.get $t)))\n"]),
    {ok, P} = wasm_wat:module(Src),
    {ok, M} = wasm_validate:module(P),
    {ok, I} = wasm:instantiate(M, #{}, #{compile => true, compile_sync => true,
                                         compile_after => 1, compile_whole => true}),
    _ = wasm:call(I, ~"bench", [1]),
    Core = receive {core, C} -> C after 60000 -> error(no_compile) end,
    _ = erlang:trace(all, false, [call]),
    {ok, _, Bin} = compile:forms(Core, [from_core, binary, return_errors]),
    ok = wasm:destroy(I),
    byte_size(Bin).
wait(Owner) ->
    receive
        {trace, _, call, {compile, forms, [Core | _]}} -> Owner ! {core, Core};
        _ -> wait(Owner)
    end.
