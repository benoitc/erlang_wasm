-module(loadbench).
%% Reading a core image file, and a component worker's start, in a fresh
%% emulator:
%%
%%     erl -noshell -pa BUILD/_build/default/lib/*/ebin -pa . \
%%         -run loadbench core MODULE.wasm IMAGE.img
%%     erl -noshell -pa BUILD/_build/test/lib/*/ebin \
%%         -pa BUILD/_build/test/lib/wasm/test/support -pa . \
%%         -run loadbench component FIXTURE none|DIR
%%
%% `core' prints the median of nine reads; `component' the first worker
%% start, with no storage or with files in DIR.
-export([core/1, component/1]).

core([Wasm, Image]) ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, Bytes} = file:read_file(Wasm),
    {ok, H} = wasm:load(Bytes),
    Us = [begin
              T0 = erlang:monotonic_time(microsecond),
              {ok, I} = wasm:load_snapshot(Image, H),
              T = erlang:monotonic_time(microsecond) - T0,
              ok = wasm:release(I),
              T
          end || _ <- lists:seq(1, 9)],
    io:format("core_us ~w~n", [lists:nth(5, lists:sort(Us))]),
    halt(0).

component([Fixture, Where]) ->
    {ok, _} = application:ensure_all_started(wasm),
    ok = application:set_env(
           wasm, snapshot_storage,
           case Where of
               "none" -> none;
               Dir -> {wasm_snapshot_storage_file, #{dir => Dir}}
           end),
    Root = "/tmp/loadbench_root",
    _ = os:cmd("rm -rf " ++ Root),
    ok = filelib:ensure_path(Root),
    {ok, _} = wasm_worker_reaper:start_link(#{scratch => Root}),
    ok = fake_component_image_adapter:reset_captures(),
    Opts = #{root => scratch, fixture => Fixture, capture => stdio,
             request => stdio, invoke => ~"run"},
    T0 = erlang:monotonic_time(microsecond),
    {ok, W} = wasm_script_worker:start_link(fake_component_image_adapter, Opts),
    T = erlang:monotonic_time(microsecond) - T0,
    ok = wasm_script_worker:stop(W),
    io:format("component_us ~w captures ~w~n",
              [T, fake_component_image_adapter:captures()]),
    halt(0).
