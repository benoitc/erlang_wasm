%% What the redb guest's bulk memory operations are: every
%% wasm_memory:copy/4, copy/5, fill/4, load_bytes/3 and store_bytes/3 call
%% during random gets and durable commits, by length and alignment, per
%% operation. Counts, not times: the guest runs interpreted, and the
%% operations it asks for are the same in either tier.
%%
%% DIR gets a database of NKEYS keys of 1000 bytes (made on the first run) and
%% the guest opens it with a cache of CACHE_KIB KiB, small enough that gets
%% miss it. The lib directory holds links to the wasm application under test
%% and to wasm_redb, wasm_storage and wasm_sqlite from a built wasm_storage.
%%
%%   erlc -o OUT census.erl
%%   ERL_LIBS=LIB erl -noshell -pa OUT -run census main DIR 3000 512
-module(census).
-export([main/1]).

-define(T, <<"t">>).
-define(V, 1000).

main([Dir, NKeys0, CacheKiB0]) ->
    N = list_to_integer(NKeys0),
    Cache = list_to_integer(CacheKiB0) * 1024,
    ok = filelib:ensure_path(Dir),
    {ok, _} = application:ensure_all_started(wasm_redb),
    logger:set_primary_config(level, error),
    io:format("wasm ~s~n", [code:which(wasm_memory)]),
    Path = filename:join(Dir, "census.redb"),
    New = not filelib:is_file(Path),
    I0 = engine(Path, Cache),
    I = case New of
            true ->
                V = binary:copy(<<7>>, ?V),
                [{ok, ok} = call(I0, wasm_redb_proto:batch(
                                       0, [{put, ?T, key(K), V}
                                           || K <- lists:seq(B, min(N, B + 1000) - 1)]))
                 || B <- lists:seq(0, N - 1, 1000)],
                close(I0),
                engine(Path, Cache);
            false -> I0
        end,
    {ok, R} = call(I, wasm_redb_proto:begin_read()),
    Rand = rand_keys(N, 400),
    [{ok, _} = call(I, wasm_redb_proto:get(R, ?T, key(K))) || K <- Rand],
    census("400 random gets", 400, fun() ->
        [{ok, _} = call(I, wasm_redb_proto:get(R, ?T, key(K))) || K <- Rand]
    end),
    {ok, ok} = call(I, wasm_redb_proto:abort(R)),
    V2 = binary:copy(<<7>>, ?V),
    {ok, ok} = call(I, wasm_redb_proto:put(0, <<"w">>, key(0), V2)),
    census("40 durable commits of one put", 40, fun() ->
        [{ok, ok} = call(I, wasm_redb_proto:put(0, <<"w">>, key(K), V2))
         || K <- lists:seq(1, 40)]
    end),
    close(I),
    halt(0).

engine(Path, Cache) ->
    {ok, Mod} = wasm_storage_guest:module(wasm_redb, "wasm_redb.wasm"),
    {ok, H} = wasm_storage:open({wasm_storage_file, Path}, #{create => true}),
    ok = wasm_storage_host:add_device(0, H),
    {ok, I} = wasm:instantiate(Mod, wasm_storage_host:imports(),
                               #{compile => false, fuel => infinity,
                                 max_host_calls => infinity,
                                 max_depth => 8192}),
    erase(buf),
    {ok, _} = call(I, wasm_redb_proto:open(#{cache_size => Cache})),
    I.

close(I) ->
    _ = call(I, wasm_redb_proto:close()),
    wasm:destroy(I),
    case wasm_storage_host:device(0) of
        {ok, H} ->
            _ = wasm_storage:close(H),
            wasm_storage_host:remove_device(0);
        error ->
            ok
    end.

call(I, {Op, Payload}) ->
    Bin = iolist_to_binary(Payload),
    Len = byte_size(Bin),
    Ptr = case get(buf) of
              {P, Have} when Have >= Len -> P;
              _ ->
                  {ok, [P0]} = wasm:call(I, <<"wsg_buffer">>, [Len]),
                  P = P0 band 16#FFFFFFFF,
                  put(buf, {P, Len}),
                  P
          end,
    ok = case Len of 0 -> ok; _ -> wasm:write_memory(I, Ptr, Bin) end,
    {ok, [Packed]} = wasm:call(I, <<"wsg_call">>, [Op, Len]),
    {ok, Resp} = wasm:read_memory(I, (Packed bsr 32) band 16#FFFFFFFF,
                                  Packed band 16#FFFFFFFF),
    case Resp of
        <<0, Body/binary>> -> {ok, wasm_redb_proto:decode(Op, Body)};
        <<1>> -> not_found;
        <<2, Code:16/little, _, Msg/binary>> -> error({guest, Code, Msg})
    end.

%%% The census.

census(Name, Ops, F) ->
    Self = self(),
    Tracer = spawn(fun() -> collect([]) end),
    erlang:trace(Self, true, [call, {tracer, Tracer}]),
    MFAs = [{wasm_memory, copy, 4}, {wasm_memory, copy, 5},
            {wasm_memory, fill, 4}, {wasm_memory, load_bytes, 3},
            {wasm_memory, store_bytes, 3}],
    [1 = erlang:trace_pattern(MFA, true, [local]) || MFA <- MFAs],
    F(),
    erlang:trace(Self, false, [call]),
    [erlang:trace_pattern(MFA, false, [local]) || MFA <- MFAs],
    Tracer ! {done, Self},
    Calls = receive {calls, Cs} -> Cs end,
    io:format("~n== ~s~n", [Name]),
    report(Ops, Calls).

collect(Acc) ->
    receive
        {trace, _, call, {wasm_memory, F, Args}} ->
            collect([shape(F, Args) | Acc]);
        {done, P} ->
            P ! {calls, lists:reverse(Acc)}
    end.

%% The integers of each call, not the handle.
shape(copy, [_M, D, S, L]) -> {copy, D, S, L};
shape(copy, [_DM, D, _SM, S, L]) -> {copy_across, D, S, L};
shape(fill, [_M, D, B, L]) -> {fill, D, B, L};
shape(load_bytes, [_M, A, L]) -> {load_bytes, A, L};
shape(store_bytes, [_M, A, Bin]) -> {store_bytes, A, byte_size(Bin)}.

report(Ops, Calls) ->
    Rows = lists:foldl(fun(C, Acc) ->
                               K = class(C),
                               {N, B} = maps:get(K, Acc, {0, 0}),
                               maps:put(K, {N + 1, B + len(C)}, Acc)
                       end, #{}, Calls),
    Total = lists:sum([B || {_, B} <- maps:values(Rows)]),
    io:format("~-58s ~10s ~12s ~7s~n",
              ["class", "calls/op", "bytes/op", "bytes%"]),
    [io:format("~-58s ~10.2f ~12.1f ~6.1f%~n",
               [io_lib:format("~p", [K]), N / Ops, B / Ops,
                100 * B / max(1, Total)])
     || {K, {N, B}} <- lists:sort(maps:to_list(Rows))],
    %% Byte operations the current code would do one at a time: the head
    %% and tail of every range whose ends are not word aligned.
    io:format("total bytes/op ~.1f~n", [Total / Ops]).

len({_, _, _, L}) -> L;
len({_, _, L}) -> L.

class({copy, D, S, L}) ->
    Al = case (D - S) band 7 of 0 -> aligned_alike; _ -> misaligned end,
    Ov = case D =< S orelse D >= S + L of
             true -> up;
             false -> overlap_down
         end,
    {copy, Al, Ov, bucket(L), {dst_mod8, D band 7}, {len_mod8, L band 7}};
class({copy_across, _D, _S, L}) -> {copy_across, bucket(L)};
class({fill, D, B, L}) ->
    {fill, case B of 0 -> zero; _ -> nonzero end, bucket(L),
     {dst_mod8, D band 7}, {len_mod8, L band 7}};
class({Op, A, L}) -> {Op, bucket(L), {addr_mod8, A band 7}, {len_mod8, L band 7}}.

bucket(0) -> '0';
bucket(L) when L < 8 -> '1..7';
bucket(L) when L < 32 -> '8..31';
bucket(L) when L < 256 -> '32..255';
bucket(L) when L < 1024 -> '256..1023';
bucket(L) when L < 4096 -> '1024..4095';
bucket(4096) -> '4096';
bucket(_) -> '>4096'.

key(I) -> iolist_to_binary(io_lib:format("k~8..0B", [I])).

rand_keys(N, Count) -> rand_keys(N, Count, 88172645463325252, []).
rand_keys(_N, 0, _X, Acc) -> lists:reverse(Acc);
rand_keys(N, C, X0, Acc) ->
    M = 16#FFFFFFFFFFFFFFFF,
    X1 = (X0 bxor (X0 bsl 13)) band M,
    X2 = (X1 bxor (X1 bsr 7)) band M,
    X3 = (X2 bxor (X2 bsl 17)) band M,
    rand_keys(N, C - 1, X3, [X3 rem N | Acc]).
