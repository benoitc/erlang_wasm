#!/usr/bin/env escript
%% The linear-globals gates, one launch:
%%
%%   escript lgk.escript FIXTURES MAX
%%
%% For CPython (`python.wasm') and QuickJS (`qjs.wasm') in FIXTURES:
%% validating the decoded module, and instantiating the validated module
%% with WASI imports then destroying it, each the minimum of seven rounds,
%% in microseconds. Then, when MAX is not 0, modules of n immutable i32
%% globals, each read from the one before, for n from 10,000 up to MAX:
%% decoding, validating and instantiating each once, in milliseconds.
-mode(compile).

main([Dir, Max]) ->
    {ok, _} = application:ensure_all_started(wasm),
    Imports = wasi_preview1:imports(#{args => [~"x"], env => #{}}),
    _ = [real(Name, filename:join(Dir, F), Imports)
         || {Name, F} <- [{cpython, "python.wasm"}, {quickjs, "qjs.wasm"}]],
    _ = [scale(N) || N <- [10000, 20000, 40000, 100000, 1000000],
                     N =< list_to_integer(Max)],
    ok.

real(Name, Path, Imports) ->
    {ok, Bin} = file:read_file(Path),
    {ok, Parsed} = wasm_decode:module(Bin),
    V = best(fun() -> {ok, _} = wasm_validate:module(Parsed) end),
    {ok, Mod} = wasm_validate:module(Parsed),
    I = best(fun() ->
                     {ok, Inst} = wasm:instantiate(Mod, Imports),
                     ok = wasm:destroy(Inst)
             end),
    io:format("validate:~s ~b~ninstantiate:~s ~b~n", [Name, V, Name, I]).

best(F) ->
    _ = F(),
    lists:min([element(1, timer:tc(F)) || _ <- lists:seq(1, 7)]).

scale(N) ->
    Bin = globals_module(N),
    {D, {ok, Parsed}} = timer:tc(wasm_decode, module, [Bin]),
    {V, {ok, Mod}} = timer:tc(wasm_validate, module, [Parsed]),
    {I, {ok, Inst}} = timer:tc(wasm, instantiate, [Mod, #{}]),
    {ok, [1]} = wasm:call(Inst, ~"last", []),
    ok = wasm:destroy(Inst),
    io:format("scale:~b decode ~b validate ~b instantiate ~b ms~n",
              [N, D div 1000, V div 1000, I div 1000]).

%% `N' immutable i32 globals, the first 1 and each other read from the one
%% before, and `last' answering the last.
globals_module(N) ->
    Sec = fun(Id, C) -> <<Id, (leb(byte_size(C)))/binary, C/binary>> end,
    Gs = [<<16#7F, 0, 16#41, 1, 16#0B>>
          | [<<16#7F, 0, 16#23, (leb(I - 1))/binary, 16#0B>>
             || I <- lists:seq(1, N - 1)]],
    Body = <<0, 16#23, (leb(N - 1))/binary, 16#0B>>,
    iolist_to_binary(
      [<<0, "asm", 1, 0, 0, 0>>,
       Sec(1, <<1, 16#60, 0, 1, 16#7F>>),
       Sec(3, <<1, 0>>),
       Sec(6, iolist_to_binary([leb(N) | Gs])),
       Sec(7, <<1, 4, "last", 0, 0>>),
       Sec(10, <<1, (leb(byte_size(Body)))/binary, Body/binary>>)]).

leb(N) when N < 128 -> <<N>>;
leb(N) -> <<(N band 127 bor 128), (leb(N bsr 7))/binary>>.
