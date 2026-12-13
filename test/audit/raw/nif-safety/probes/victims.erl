-module(victims).
-export([main/1, globals_module/1, growth_module/2]).
-compile([nowarn_unused_function]).
main([V, N]) ->
    {ok, _} = application:ensure_all_started(wasm),
    {Bin, Imp} = case V of
        "globals" -> {globals_module(list_to_integer(N)), #{}};
        "zeroing" -> {zeroing_module(60000, list_to_integer(N)), #{}};
        "growth" -> {growth_module(30000, list_to_integer(N)), #{}};
        "calls_out" -> {calls_out_module(30000, list_to_integer(N)),
                        #{{<<"env">>, <<"ping">>} => fun(_C, []) -> {ok, []} end}}
    end,
    {TL, {ok, M}} = timer:tc(wasm, load, [Bin]),
    {TI, {ok, I}} = timer:tc(wasm, instantiate, [M, Imp, #{execution => native}]),
    Ts = [element(1, timer:tc(wasm, call, [I, <<"run">>, []])) || _ <- lists:seq(1, 8)],
    {_, R} = timer:tc(wasm, call, [I, <<"run">>, []]),
    io:format("~s ~s: load ~b us, inst ~b us, calls ~w us -> ~p~n", [V, N, TL, TI, Ts, R]),
    halt().

%% A module from its parts: types as {Params, Results} of value-type bytes,
%% imported functions as {Module, Name, Type}, functions as {Type, Locals,
%% Body}, `NGlobals' mutable i32 globals, and exported functions by index.
wasm_module(Types, Imports, Funcs, NGlobals, Exports) ->
    Sec = fun(_, []) -> <<>>;
             (Id, Items) ->
                  C = iolist_to_binary([leb(length(Items)) | Items]),
                  <<Id, (leb(byte_size(C)))/binary, C/binary>>
          end,
    Name = fun(B) -> [leb(byte_size(B)), B] end,
    Vec = fun(Ts) -> [leb(length(Ts)) | Ts] end,
    Globals = case NGlobals of
                  0 -> <<>>;
                  _ ->
                      One = <<16#7F, 1, 16#41, 0, 16#0B>>,
                      C = iolist_to_binary([leb(NGlobals),
                                            binary:copy(One, NGlobals)]),
                      <<6, (leb(byte_size(C)))/binary, C/binary>>
              end,
    iolist_to_binary(
      [<<0, "asm", 1, 0, 0, 0>>,
       Sec(1, [[16#60, Vec(P), Vec(R)] || {P, R} <- Types]),
       Sec(2, [[Name(Mod), Name(Nm), 0, leb(T)] || {Mod, Nm, T} <- Imports]),
       Sec(3, [leb(T) || {T, _, _} <- Funcs]),
       Globals,
       Sec(7, [[Name(Nm), 0, leb(F)] || {Nm, F} <- Exports]),
       Sec(10, [begin
                    B = iolist_to_binary([L, Body, 16#0B]),
                    [leb(byte_size(B)), B]
                end || {_, L, Body} <- Funcs])]).

sleb(N) when N >= -64, N < 64 -> <<(N band 127)>>;
sleb(N) -> <<(N band 127 bor 128), (sleb(N bsr 7))/binary>>.

%% `run' sets one of `N' globals.
globals_module(N) ->
    wasm_module([{[], []}], [],
                [{0, <<0>>, <<16#41, 1, 16#24, 0>>}], N, [{~"run", 0}]).

%% `run' counts `Work' down `Calls' times, calling `env.ping' after each.
calls_out_module(Work, Calls) ->
    Body = <<16#03, 16#40,
               16#41, (sleb(Work))/binary, 16#21, 1,
               16#03, 16#40,
                 16#20, 1, 16#41, 1, 16#6B, 16#22, 1, 16#0D, 0,
               16#0B,
               16#10, 0,
               16#20, 0, 16#41, 1, 16#6A, 16#22, 0,
               16#41, (sleb(Calls))/binary, 16#49, 16#0D, 0,
             16#0B>>,
    wasm_module([{[], []}], [{~"env", ~"ping", 0}],
                [{0, <<1, 2, 16#7F>>, Body}], 0, [{~"run", 1}]).

%% `run' calls `f(Times)', which has `Locals' i64 locals and calls itself in
%% tail position until its argument is 0.
zeroing_module(Locals, Times) ->
    Run = <<16#41, (sleb(Times))/binary, 16#10, 1>>,
    F = <<16#20, 0, 16#45, 16#04, 16#40, 16#0F, 16#0B,
          16#20, 0, 16#41, 1, 16#6B, 16#12, 1>>,
    wasm_module([{[], []}, {[16#7F], []}], [],
                [{0, <<0>>, Run},
                 {1, <<1, (leb(Locals))/binary, 16#7E>>, F}], 0,
                [{~"run", 0}]).

%% `run' calls `g(Depth)', which has `Locals' i64 locals and calls itself
%% until its argument is 0, `Depth' frames deep.
growth_module(Locals, Depth) ->
    Run = <<16#41, (sleb(Depth))/binary, 16#10, 1>>,
    G = <<16#20, 0, 16#04, 16#40,
            16#20, 0, 16#41, 1, 16#6B, 16#10, 1,
          16#0B>>,
    wasm_module([{[], []}, {[16#7F], []}], [],
                [{0, <<0>>, Run},
                 {1, <<1, (leb(Locals))/binary, 16#7E>>, G}], 0,
                [{~"run", 0}]).


leb(N) when N < 128 -> <<N>>;
leb(N) -> <<(N band 127 bor 128), (leb(N bsr 7))/binary>>.
