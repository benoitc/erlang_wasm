#!/usr/bin/env escript
%% Measurement only. Step 3a, F3a: QuickJS, a fresh instance for every
%% _start, tier off; functions since load, and since a mark taken after the
%% first run.   f3a.escript QJS.wasm
-mode(compile).
main([Wasm]) ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, H} = wasm:load_file(Wasm),
    run(H),
    {ok, Load1} = wasm_jit:executed_functions(H),
    {ok, Mark} = wasm_jit:mark(H),
    [run(H) || _ <- lists:seq(1, 3)],
    {ok, Load} = wasm_jit:executed_functions(H),
    {ok, Since} = wasm_jit:executed_functions(H, #{since => Mark}),
    io:format("after the first run ~b, since load ~b, mark ~b, since the "
              "mark ~b, since load and not since the mark ~w~n",
              [length(Load1), length(Load), Mark, length(Since),
               Load -- Since]),
    halt().

run(H) ->
    {Pid, Ref} = spawn_monitor(fun() ->
        {ok, I} = wasm:instantiate(H, imports(), #{compile => false}),
        {ok, _} = wasm:call(I, ~"_start", []),
        ok = wasm:destroy(I)
    end),
    receive {'DOWN', Ref, process, Pid, normal} -> ok;
            {'DOWN', Ref, process, Pid, Why} -> error(Why)
    end.

imports() ->
    Dir = "/tmp/wasm-realbench",
    ok = filelib:ensure_path(Dir),
    ok = file:write_file(filename:join(Dir, "bench.js"),
                         <<"var a=0; for (var i=0;i<30000;i++) "
                           "{ a=(a+i*3)^(a>>>7); } print(a);">>),
    wasi_preview1:imports(
      #{args => [~"qjs", ~"/s/bench.js"], env => #{},
        dirs => [{~"/s", Dir, read}],
        clocks => [monotonic, realtime], random => strong,
        stdout => fun(_) -> ok end, stderr => fun(_) -> ok end}).
