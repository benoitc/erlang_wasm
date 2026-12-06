-module(kunit).
-moduledoc """
The build of the kernel's unit: every function of a hot list, at full quality.
usage: erl ... -run kunit main WASM HOTFILE [KIND]
""".
-export([main/1]).

main([Wasm, Hot | Rest]) ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, H} = wasm:load_file(Wasm),
    {ok, Bin} = file:read_file(Hot),
    Fs = [binary_to_integer(L) || L <- binary:split(Bin, <<"\n">>, [global, trim_all])],
    Opts = case Rest of
               [] -> #{functions => Fs, quality => full};
               [Kind] -> #{functions => Fs, quality => full, memory => list_to_atom(Kind)}
           end,
    T0 = erlang:monotonic_time(millisecond),
    {ok, Unit, Info} = wasm:precompile(H, Opts),
    io:format("build_ms ~b unit_bytes ~b ~p~n",
              [erlang:monotonic_time(millisecond) - T0, byte_size(Unit), Info]),
    halt(0).
