#!/usr/bin/env escript
%% Measurement only. Build a hot-set unit with wasm:precompile/2 and save
%% every Core module the generator hands to compile:forms/2, plus the unit.
%%
%% usage: capture.escript WASM HOTFILE KIND QUALITY OUTDIR
%%   KIND words64 | native, QUALITY full | baseline
%% Run from a tree whose _build holds the wasm under test (ERL_LIBS).
-mode(compile).

main([Wasm, HotFile, Kind, Quality, Out]) ->
    ok = filelib:ensure_path(Out),
    {ok, _} = application:ensure_all_started(wasm),
    {ok, H} = wasm:load_file(Wasm),
    Fs = hot(HotFile),
    Self = self(),
    Tracer = spawn(fun() -> collect(Self, []) end),
    {module, compile} = code:ensure_loaded(compile),
    1 = erlang:trace_pattern({compile, forms, 2}, true, [global]),
    _ = erlang:trace(all, true, [call, {tracer, Tracer}]),
    Opts = #{functions => Fs, quality => list_to_atom(Quality),
             memory => list_to_atom(Kind)},
    {Us, {ok, Unit, Info}} = timer:tc(wasm, precompile, [H, Opts]),
    _ = erlang:trace(all, false, [call]),
    Ref = erlang:trace_delivered(all),
    receive {trace_delivered, all, Ref} -> ok end,
    Tracer ! {done, self()},
    Cores = receive {cores, Cs} -> Cs end,
    ok = file:write_file(filename:join(Out, "unit.bin"), Unit),
    [ok = file:write_file(filename:join(Out, io_lib:format("core-~b.bin", [N])),
                          term_to_binary(C))
     || {N, C} <- lists:zip(lists:seq(1, length(Cores)), Cores)],
    io:format("functions ~b unit ~b bytes cores ~b precompile ~.1f s~n~p~n",
              [length(Fs), byte_size(Unit), length(Cores), Us / 1.0e6, Info]),
    halt().

hot(File) ->
    {ok, B} = file:read_file(File),
    [binary_to_integer(string:trim(L))
     || L <- binary:split(B, <<"\n">>, [global, trim_all]),
        string:trim(L) =/= <<>>].

collect(Owner, Acc) ->
    receive
        {trace, _, call, {compile, forms, [Core | _]}} ->
            collect(Owner, [Core | Acc]);
        {done, _} -> Owner ! {cores, lists:reverse(Acc)};
        _ -> collect(Owner, Acc)
    end.
