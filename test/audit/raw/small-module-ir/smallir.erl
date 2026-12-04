-module(smallir).
-export([main/1]).

main([Fixtures]) ->
    ok = application:load(wasm),
    ok = application:set_env(wasm, max_module_loads_per_second, 100000),
    {ok, _} = application:ensure_all_started(wasm_tools),
    [core(N) || N <- [25, 200]],
    [component(Name, Fixtures) || Name <- ["calculator", "data_transform"]],
    halt().

core(N) ->
    Bin = binary_module(N),
    New = fun() -> {ok, H} = wasm:load(Bin), H end,
    Trial = fun() ->
                    {Load, Handle} = timed(New),
                    First = time(fun() -> request(Handle) end),
                    ok = wasm:unload(Handle),
                    {Load, First}
            end,
    _ = [Trial() || _ <- lists:seq(1, 3)],
    {Loads, Firsts} = lists:unzip([Trial() || _ <- lists:seq(1, 31)]),
    Before = literal_bytes(),
    H = New(),
    Loaded = literal_bytes() - Before,
    Req = fun() -> request(H) end,
    Warm = warm(Req),
    #{bytes := Bytes, ir_bytes := IR} = wasm_module_cache:stats(),
    io:format("core ~b ~b ~b ~b ~b ~b ~b ~b~n",
              [N, median(Loads), median(Firsts), Warm, Bytes, IR,
               Loaded, literal_bytes() - Before]),
    ok = wasm:unload(H).

request(H) ->
    Parent = self(),
    {Pid, Ref} = spawn_monitor(fun() ->
        {ok, I} = wasm:instantiate(H, #{}),
        {ok, [42]} = wasm:call(I, <<"go">>, [42]),
        ok = wasm:destroy(I),
        Parent ! {self(), done}
    end),
    receive
        {Pid, done} -> demonitor(Ref, [flush]), ok;
        {'DOWN', Ref, process, Pid, Why} -> error(Why)
    end.

%% Each body contains sixteen additions. The literal depends on its index.
%% The first function adds zero and returns its input.
binary_module(N) ->
    Fs = [iolist_to_binary([<<16#20, 0>>,
                            lists:duplicate(16, [16#41, wasm_asm:sleb(I),
                                                 16#6A]), 16#0B])
          || I <- lists:seq(0, N - 1)],
    wasm_asm:module([wasm_asm:type_section([{[16#7F], [16#7F]}]),
                     wasm_asm:func_section(lists:duplicate(N, 0)),
                     wasm_asm:export_section([{<<"go">>, 0, 0}]),
                     wasm_asm:code_section(Fs)]).

component(Name, Dir) ->
    File = filename:join(Dir, Name ++ ".component.wasm"),
    {ok, H} = wasm_tools:load({file, File}),
    F = case Name of
            "calculator" ->
                fun() -> {ok, 42} = wasm_tools:call(H, <<"add">>,
                              #{<<"a">> => 20, <<"b">> => 22}) end;
            "data_transform" ->
                P = #{<<"name">> => <<" Ada ">>, <<"age">> => 36,
                      <<"email">> => {some, <<"ADA@x.org">>},
                      <<"tags">> => [<<"b">>, <<"a">>]},
                fun() ->
                    {ok, {ok, #{<<"name">> := <<"Ada">>}}} =
                        wasm_tools:call(H, <<"normalize">>, #{<<"p">> => P})
                end
        end,
    io:format("component ~s ~b~n", [Name, warm(F)]),
    ok = wasm_tools:unload(H).

warm(F) ->
    [F() || _ <- lists:seq(1, 300)],
    median([time(F) || _ <- lists:seq(1, 2000)]).

time(F) -> element(1, timed(F)).
timed(F) ->
    T = erlang:monotonic_time(nanosecond),
    Result = F(),
    {erlang:monotonic_time(nanosecond) - T, Result}.
median(Ts) ->
    S = lists:sort(Ts),
    (lists:nth((length(S) + 1) div 2, S) +
     lists:nth((length(S) + 2) div 2, S)) div 2.
literal_bytes() -> maps:get(memory, persistent_term:info()).
