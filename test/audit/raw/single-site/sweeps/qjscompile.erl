-module(qjscompile).
-moduledoc """
The compile of QuickJS's hot set, as an embedder waits for it: one interpreted
run to make the functions hot, then the wait for the background compiler.
Run from the tree's root, in a fresh emulator.
""".
-export([main/0, main/1]).

main() -> main([]).

main(_) ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, B} = file:read_file("test/fixtures/lang/qjs.wasm"),
    {ok, M} = wasm:compile(B),
    Dir = filename:join(["/tmp", "wasm-qjscompile"]),
    ok = filelib:ensure_path(Dir),
    ok = file:write_file(filename:join(Dir, "bench.js"),
                         ~"var a=0; for (var i=0;i<30000;i++) { a=(a+i*3)^(a>>>7); } print(a);"),
    Cfg = #{args => [~"qjs", ~"/s/bench.js"], env => #{},
            dirs => [{~"/s", Dir, read}],
            clocks => [monotonic, realtime], random => strong,
            stdout => fun(_) -> ok end, stderr => fun(_) -> ok end},
    Opts = #{compile => true, compile_after => 1},
    T0 = erlang:monotonic_time(millisecond),
    {ok, I} = wasm:instantiate(M, wasi_preview1:imports(Cfg), Opts),
    {ok, _} = wasm:call(I, ~"_start", []),
    T1 = erlang:monotonic_time(millisecond),
    {ok, J} = wasm:instantiate(M, wasi_preview1:imports(Cfg), Opts),
    ok = wasm_jit:await(J, 900000),
    T2 = erlang:monotonic_time(millisecond),
    io:format("first_run_ms ~b wait_ms ~b total_ms ~b~n", [T1 - T0, T2 - T1, T2 - T0]),
    io:format("~p~n", [wasm_jit:counts()]),
    halt(0).
