-module(storebench).
%% A worker start from a stored image, in a fresh emulator: what a restart
%% costs. One run, one adapter, one setting:
%%
%%     erl -noshell -pa BUILD/_build/default/lib/*/ebin -pa . \
%%         -run storebench main py_reactor dir:/path/to/images FIXTURES
%%     erl ... -run storebench main qjs_reactor default FIXTURES
%%     erl ... -run storebench digest FIXTURES
%%
%% `dir:Path' sets `snapshot_dir'; `default' sets nothing. A run prints the
%% first start, a second start while the first worker holds the image, and
%% exits if either took longer than a capture could be mistaken for.
-export([main/1, digest/1]).

main([Adapter, Setting, Fix]) ->
    {ok, _} = application:ensure_all_started(wasm),
    case Setting of
        "default" -> ok;
        "dir:" ++ D -> ok = filelib:ensure_path(D),
                       ok = application:set_env(wasm, snapshot_dir, D)
    end,
    Root = "/tmp/storebench_root",
    _ = os:cmd("rm -rf " ++ Root),
    ok = filelib:ensure_path(Root),
    {ok, _} = wasm_worker_reaper:start_link(#{scratch => Root}),
    {Mod, Opts} = arm(Adapter, Fix),
    {First, W1} = timed(fun() -> wasm_script_worker:start_link(Mod, Opts) end),
    {Second, W2} = timed(fun() -> wasm_script_worker:start_link(Mod, Opts) end),
    ok = wasm_script_worker:stop(W2),
    ok = wasm_script_worker:stop(W1),
    io:format("~s ~s first_us ~w second_us ~w~n",
              [Adapter, Setting, First, Second]),
    case First > ceiling(Adapter) of
        true -> io:format("captured~n"), halt(2);
        false -> halt(0)
    end.

%% The library digest's cost: an artifact load over the shipped library
%% against the same load over an empty one, median of nine each, after one of
%% each to warm the module cache.
digest([Fix]) ->
    {ok, _} = application:ensure_all_started(wasm),
    Path = filename:join(Fix, "py_reactor.wasm"),
    Lib = filename:join(Fix, "py_reactor_lib"),
    Empty = "/tmp/storebench_emptylib",
    ok = filelib:ensure_path(Empty),
    Load = fun(L) -> {ok, _} = wasm_python:artifact(#{path => Path, lib => L}) end,
    _ = Load(Lib), _ = Load(Empty),
    Med = fun(L) -> lists:nth(5, lists:sort([element(1, timer:tc(fun() -> Load(L) end))
                                             || _ <- lists:seq(1, 9)])) end,
    io:format("digest real_us ~w empty_us ~w~n", [Med(Lib), Med(Empty)]),
    halt(0).

timed(F) ->
    T0 = erlang:monotonic_time(microsecond),
    {ok, W} = F(),
    {erlang:monotonic_time(microsecond) - T0, W}.

arm("py_reactor", Fix) ->
    {wasm_python,
     #{path => filename:join(Fix, "py_reactor.wasm"),
       lib => filename:join(Fix, "py_reactor_lib"),
       capture_timeout => 300_000, root => scratch,
       limits => #{timeout => 600_000, max_memory_pages => 4096,
                   max_host_calls => 1_000_000,
                   max_heap_words => 16 * 1024 * 1024,
                   fuel => 4_000_000_000}}};
arm("qjs_reactor", Fix) ->
    {wasm_javascript,
     #{path => filename:join(Fix, "qjs_reactor.wasm"), root => scratch,
       limits => #{timeout => 300_000, max_memory_pages => 2048,
                   max_host_calls => 100_000}}}.

ceiling("py_reactor") -> 20_000_000;
ceiling("qjs_reactor") -> 5_000_000.
