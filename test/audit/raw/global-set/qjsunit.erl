-module(qjsunit).
%% QuickJS's warm `_start' on compiled code built ahead of time, so that a
%% timed launch does not first compile QuickJS cold. The program and its
%% expected output are qjsbench's (test/audit/raw/i64-small-values/). One VM
%% per phase:
%%
%%   build QJS FS UNIT   the tier compiles the hot set from a cold start; its
%%                       function set goes to FS, and a unit of it to UNIT
%%   unit QJS FS UNIT    a unit of the set in FS, on this build
%%   warm QJS UNIT       preload UNIT, then three `_start' runs, each in a
%%                       fresh instance; nothing may compile on this node
%%
%% Each phase prints one Erlang term and exits 0, or prints `failed' and
%% exits 1.
-export([main/1]).

-define(EXPECTED, <<"864318946\n">>).

main([Mode, Qjs | Rest]) ->
    {ok, _} = application:ensure_all_started(wasm),
    R = try run(Mode, Qjs, Rest)
        catch C:E:S -> #{failed => {C, E, S}}
        end,
    io:format("~p.~n", [R#{mode => Mode}]),
    halt(case R of #{failed := _} -> 1; _ -> 0 end).

run("build", Qjs, [FsFile, Unit]) ->
    {H, Cfg} = qjs(Qjs),
    Opts = #{compile => true, compile_after => 1},
    T0 = erlang:monotonic_time(millisecond),
    ok = in_process(fun() ->
        {ok, I} = wasm:instantiate(H, imports(Cfg, self()), Opts),
        {ok, _} = wasm:call(I, ~"_start", []),
        {ok, J} = wasm:instantiate(H, imports(Cfg, self()), Opts),
        ok = wasm_jit:await(J, 900000),
        ok = check_output(),
        ok = wasm:destroy(J), ok = wasm:destroy(I)
    end),
    Cold = erlang:monotonic_time(millisecond) - T0,
    {ok, Fs} = wasm_jit:compiled_functions(H),
    ok = file:write_file(FsFile, term_to_binary(Fs)),
    (unit(H, Fs, Unit))#{cold_ms => Cold};
run("unit", Qjs, [FsFile, Unit]) ->
    {H, _Cfg} = qjs(Qjs),
    {ok, B} = file:read_file(FsFile),
    unit(H, binary_to_term(B), Unit);
run("warm", Qjs, [Unit]) ->
    {H, Cfg} = qjs(Qjs),
    ok = wasm:preload(Unit),
    ok = wasm_jit:reset_counts(),
    Warm = [in_process(fun() ->
                {ok, I} = wasm:instantiate(H, imports(Cfg, self()),
                                           #{compile => true}),
                T0 = erlang:monotonic_time(),
                {ok, _} = wasm:call(I, ~"_start", []),
                T1 = erlang:monotonic_time(),
                ok = check_output(),
                ok = wasm:destroy(I),
                T1 - T0
            end) || _ <- [1, 2, 3]],
    #{compiled := C, entered := E, reentered := Re} = wasm_jit:counts(),
    {ok, Bin} = file:read_file(Unit),
    {ok, #{beam := Beam}} = wasm_unit_file:decode(Bin),
    #{warm_us => [erlang:convert_time_unit(T, native, microsecond)
                  || T <- Warm],
      beam_bytes => byte_size(Beam), compiled_here => C,
      entered => E + Re}.

unit(H, Fs, Unit) ->
    T0 = erlang:monotonic_time(millisecond),
    {ok, Bin, Info} = wasm:precompile(H, #{functions => Fs}),
    Ms = erlang:monotonic_time(millisecond) - T0,
    ok = file:write_file(Unit, Bin),
    {ok, #{beam := Beam}} = wasm_unit_file:decode(Bin),
    #{functions => length(Fs), info => Info, precompile_ms => Ms,
      beam_bytes => byte_size(Beam)}.

qjs(Path) ->
    {ok, B} = file:read_file(Path),
    {ok, H} = wasm:load(B),
    Dir = filename:join(["/tmp", "wasm-realbench"]),
    ok = filelib:ensure_path(Dir),
    ok = file:write_file(filename:join(Dir, "bench.js"),
                         <<"var a=0; for (var i=0;i<30000;i++) "
                           "{ a=(a+i*3)^(a>>>7); } print(a);">>),
    {H, #{args => [~"qjs", ~"/s/bench.js"], env => #{},
          dirs => [{~"/s", Dir, read}],
          clocks => [monotonic, realtime], random => strong,
          stderr => fun(_) -> ok end}}.

%% The guest's standard output, collected in the process that runs it.
imports(Cfg, Pid) ->
    wasi_preview1:imports(Cfg#{stdout => fun(B) -> Pid ! {out, B}, ok end}).

check_output() ->
    case iolist_to_binary(drain([])) of
        ?EXPECTED -> ok;
        Got -> erlang:error({output, Got})
    end.

drain(Acc) ->
    receive {out, B} -> drain([Acc, B]) after 0 -> Acc end.

in_process(F) ->
    Self = self(), Ref = make_ref(),
    {_, Mon} = spawn_monitor(fun() -> Self ! {Ref, F()} end),
    receive
        {Ref, R} -> demonitor(Mon, [flush]), R;
        {'DOWN', Mon, _, _, Why} -> erlang:error({run_died, Why})
    end.
