-module(timing).
-moduledoc "Scratch: time load_bytes and the packed decode, min of rounds.".
-export([main/1]).
-include("wasm.hrl").

main(_) ->
    {ok, _} = application:ensure_all_started(wasm),
    Bin = binary:copy(<<7>>, 2 * 65536),
    {ok, M} = wasm_memory:create(#limits{min = 2}, #{}),
    ok = wasm_memory:store_bytes(M, 0, Bin),
    T4 = best(fun() -> wasm_memory:load_bytes(M, 0, 4096) end, 2000),
    T64 = best(fun() -> wasm_memory:load_bytes(M, 0, 65536) end, 200),
    N = 20000,
    Table = [case I rem 3 of 0 -> null; _ -> {funcref, self, I} end
             || I <- lists:seq(1, N)],
    SB = wasm_snapshot_file:encode(
           #{hash => <<0:256>>, version => ~"1", key => ~"k",
             shape => undefined, globals => [], tables => [Table],
             mems => [], dropped => {#{}, #{}}, hooks => #{}}),
    {ok, Lim} = wasm_snapshot_file:limits(),
    TS = best(fun() -> wasm_snapshot_file:decode(SB, Lim) end, 50),
    io:format("load 4 KiB ~.2f us, load 64 KiB ~.1f us, decode 20k ~.1f us~n",
              [T4, T64, TS]),
    halt().

%% Minimum over 7 rounds of the mean of K calls, in microseconds.
best(F, K) ->
    lists:min([begin
                   {T, _} = timer:tc(fun() -> loop(F, K) end),
                   T / K
               end || _ <- lists:seq(1, 7)]).

loop(_F, 0) -> ok;
loop(F, K) -> _ = F(), loop(F, K - 1).
