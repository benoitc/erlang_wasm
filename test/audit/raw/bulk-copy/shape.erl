%% The shape of one bulk operation on a three-page memory: its atomics:get/2
%% and atomics:put/3 calls, its reductions and the heap words wasm_memory,
%% erlang and binary allocated while it ran, for words that are small
%% integers (bytes of 7) and for words that are mostly bignums (random
%% bytes). Counts, not times: no clock is read. The memory is observable, so
%% each operation's count of gets includes one read of its size.
%%
%%   erlc -o OUT shape.erl
%%   ERL_LIBS=TREE/_build/default/lib erl -noshell -pa OUT -run shape main x
-module(shape).
-export([main/1]).

main(_) ->
    {ok, _} = application:ensure_all_started(wasm),
    Cases = [{"read_memory 4096 @0", fun(M) -> wasm_memory:load_bytes(M, 0, 4096) end},
             {"read_memory 64 @0", fun(M) -> wasm_memory:load_bytes(M, 0, 64) end},
             {"read_memory 1001 @8", fun(M) -> wasm_memory:load_bytes(M, 8, 1001) end},
             {"read_memory 1000 @3", fun(M) -> wasm_memory:load_bytes(M, 3, 1000) end},
             {"write_memory 4096 @0", fun(M) -> wasm_memory:store_bytes(M, 0, page()) end},
             {"write_memory 64 @0", fun(M) -> wasm_memory:store_bytes(M, 0, binary:part(page(), 0, 64)) end},
             {"write_memory 1030 @0", fun(M) -> wasm_memory:store_bytes(M, 0, binary:part(page(), 0, 1030)) end},
             {"fill 4096 @0 zero", fun(M) -> wasm_memory:fill(M, 0, 0, 4096) end},
             {"fill 252 @1 zero", fun(M) -> wasm_memory:fill(M, 1, 0, 252) end},
             {"copy 4096 aligned", fun(M) -> wasm_memory:copy(M, 65536, 0, 4096) end},
             {"copy 4096 misaligned", fun(M) -> wasm_memory:copy(M, 65537, 0, 4096) end},
             {"copy 1000 misaligned d1 s8", fun(M) -> wasm_memory:copy(M, 65537, 8, 1000) end},
             {"copy 128 aligned", fun(M) -> wasm_memory:copy(M, 65536, 0, 128) end},
             {"copy 124 misaligned d4 s0", fun(M) -> wasm_memory:copy(M, 65540, 0, 124) end},
             {"copy 4096 overlap down misaligned", fun(M) -> wasm_memory:copy(M, 3, 0, 4096) end},
             {"copy 4096 overlap down aligned", fun(M) -> wasm_memory:copy(M, 8, 0, 4096) end}],
    io:format("~-36s ~-6s ~8s ~8s ~8s ~8s~n",
              ["case", "data", "gets", "puts", "reds", "words"]),
    [begin
         {G, P, R, W} = probe(Kind, F),
         io:format("~-36s ~-6s ~8b ~8b ~8b ~8b~n", [Name, Kind, G, P, R, W])
     end || {Name, F} <- Cases, Kind <- [small, big]],
    halt().

page() -> persistent_term:get({?MODULE, page}).

pattern(small) -> binary:copy(<<7>>, 3 * 65536);
pattern(big) ->
    rand:seed(exsss, {1, 2, 3}),
    << <<(rand:uniform(256) - 1)>> || _ <- lists:seq(1, 3 * 65536) >>.

probe(Kind, F) ->
    Self = self(),
    Pat = pattern(Kind),
    persistent_term:put({?MODULE, page}, binary:part(Pat, 0, 4096)),
    {Pid, Ref} = spawn_monitor(fun() ->
        {ok, M} = wasm_memory:new(3),
        ok = wasm_memory:store_bytes(M, 0, Pat),
        _ = page(),
        erlang:trace_pattern({atomics, get, 2}, true, [call_count]),
        erlang:trace_pattern({atomics, put, 3}, true, [call_count]),
        erlang:trace_pattern({wasm_memory, '_', '_'}, true, [call_memory]),
        erlang:trace_pattern({erlang, '_', '_'}, true, [call_memory]),
        erlang:trace_pattern({binary, '_', '_'}, true, [call_memory]),
        erlang:trace(self(), true, [call]),
        {reductions, R0} = process_info(self(), reductions),
        _ = F(M),
        {reductions, R1} = process_info(self(), reductions),
        erlang:trace(self(), false, [call]),
        {call_count, G} = erlang:trace_info({atomics, get, 2}, call_count),
        {call_count, P} = erlang:trace_info({atomics, put, 3}, call_count),
        Words = lists:sum([Wd || {Mod, _} <- [{wasm_memory, x}, {erlang, x}, {binary, x}],
                                 {Fn, Ar} <- Mod:module_info(functions),
                                 {call_memory, Rows} <- [erlang:trace_info({Mod, Fn, Ar}, call_memory)],
                                 is_list(Rows),
                                 {_, _, Wd} <- Rows]),
        erlang:trace_pattern({'_', '_', '_'}, false, [call_count, call_memory]),
        Self ! {self(), {n(G), n(P), R1 - R0, Words}}
    end),
    receive
        {Pid, Res} -> demonitor(Ref, [flush]), Res;
        {'DOWN', Ref, process, Pid, Why} -> error(Why)
    end.

n(false) -> 0;
n(N) -> N.
