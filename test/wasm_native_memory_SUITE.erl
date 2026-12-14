%% @doc The native memory library on its own, before the runtime uses it.
%%
%% `wasm_mem_nif' keeps the bytes of a linear memory in one reserved mapping
%% and checks the bounds of every access in C. A mistake there is not an
%% exception: it is a read of somebody else's memory or a dead node. So each
%% case here asks the library directly, at the edges a guest can reach: the
%% last byte and the one after it, an address that wraps 64 bits, a handle that
%% is not a memory, an access that races the memory's release.
%%
%% Everything is compared with a plain binary, which cannot be wrong in the
%% same way. The `native' group skips when the library did not build.
-module(wasm_native_memory_SUITE).

-compile([export_all, nowarn_export_all]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").
-include_lib("proper/include/proper.hrl").

-define(PAGE, 65536).
-define(MAX64, 16#FFFFFFFFFFFFFFFF).
-define(NUMTESTS, 300).

suite() -> [{timetrap, {seconds, 120}}].

all() -> [{group, loading}, {group, native}].

groups() ->
    [{loading, [], [available_says_what_a_call_finds,
                    the_native_cases_skip_without_the_library,
                    no_guest_byte_is_moved_by_a_plain_copy]},
     {native, [],
      [every_width_is_bounded_at_the_size,
       an_address_that_wraps_is_out_of_bounds,
       unaligned_accesses_match_a_binary,
       random_operations_match_a_binary_model,
       the_top_bit_is_a_sign_only_for_a_signed_load,
       two_loads_in_one_call_answer_what_two_calls_answer,
       a_store_keeps_the_low_bits_of_its_value,
       a_value_outside_64_bits_is_the_callers_mistake,
       what_is_not_a_memory_is_out_of_bounds,
       new_refuses_sizes_it_cannot_map,
       a_reservation_the_host_cannot_give_is_halved,
       a_dropped_memory_is_unmapped,
       a_staged_growth_is_reachable_once_published,
       an_unstaged_growth_leaves_the_bounds_where_they_were,
       a_later_stage_survives_an_earlier_unstage,
       a_published_growth_is_not_unstaged,
       a_memory_can_start_empty,
       a_memory_that_can_hold_nothing_answers_oob,
       bulk_operations_are_bounded_at_the_size,
       a_fill_matches_a_binary_on_either_scheduler,
       a_copy_between_overlapping_ranges_matches_a_binary,
       a_copy_between_two_memories_matches_a_binary,
       every_alignment_of_a_copy_or_fill_matches_a_binary,
       reads_and_writes_match_a_binary_on_either_scheduler,
       atomic_operations_answer_the_old_value,
       atomic_operations_check_bounds_then_alignment,
       two_processes_share_one_memory,
       an_aligned_word_never_tears_in_a_bulk_access,
       only_a_retired_memory_is_released,
       an_access_racing_a_release_answers_a_value_or_oob,
       a_release_gives_the_pages_back,
       a_release_does_not_hold_up_mapping]}].

init_per_group(native, Config) ->
    case wasm_mem_nif:available() of
        true -> Config;
        false -> {skip, "the memory NIF is not built"}
    end;
init_per_group(_Group, Config) ->
    Config.

end_per_group(_Group, _Config) -> ok.

%%% -------------------------------------------------------------- loading ---

%% The module loads whether or not the library did, and `available/0' is the
%% truth about it: with the library a call works, and without it every call
%% raises the same error instead of an `undef' or a crash at load.
available_says_what_a_call_finds(_Config) ->
    ?assertEqual({module, wasm_mem_nif}, code:ensure_loaded(wasm_mem_nif)),
    case wasm_mem_nif:available() of
        true ->
            ?assertMatch({ok, _}, wasm_mem_nif:new(0, 0));
        false ->
            Why = {nif_not_loaded, wasm_mem_nif},
            ?assertError(Why, wasm_mem_nif:new(0, 0)),
            ?assertError(Why, wasm_mem_nif:size(none)),
            ?assertError(Why, wasm_mem_nif:ld8(none, 0)),
            ?assertError(Why, wasm_mem_nif:st64(none, 0, 0)),
            ?assertError(Why, wasm_mem_nif:read(none, 0, 0)),
            ?assertError(Why, wasm_mem_nif:retire(none))
    end.

%% The skip is decided by `available/0' alone, so it is checked with the flag
%% turned off rather than with the library unloaded, which nothing can do.
the_native_cases_skip_without_the_library(_Config) ->
    Available = wasm_mem_nif:available(),
    try
        persistent_term:put({wasm_mem_nif, available}, false),
        ?assertMatch({skip, _}, init_per_group(native, []))
    after
        persistent_term:put({wasm_mem_nif, available}, Available)
    end,
    ?assertEqual(Available, wasm_mem_nif:available()).

%%% --------------------------------------------------------------- bounds ---

%% The last place a width fits is `Size - N'. One byte further the access
%% straddles the end, and it is refused whole: a store there writes none of
%% the bytes that were in bounds.
every_width_is_bounded_at_the_size(_Config) ->
    Size = 2 * ?PAGE,
    [begin
         M = mem(2, 4),
         Last = Size - N,
         ?assertEqual({N, 0}, {N, Ld(M, Last)}),
         ?assertEqual({N, 0}, {N, LdS(M, Last)}),
         ?assertEqual({N, ok}, {N, St(M, Last, 1)}),
         [begin
              ?assertEqual({N, A, oob}, {N, A, Ld(M, A)}),
              ?assertEqual({N, A, oob}, {N, A, LdS(M, A)}),
              ?assertEqual({N, A, oob}, {N, A, St(M, A, ?MAX64)})
          end || A <- [Last + 1, Size, Size + 1, Size + ?PAGE, 1 bsl 40]],
         ?assertEqual({N, <<1:(N * 8)/little>>},
                      {N, wasm_mem_nif:read(M, Last, N)})
     end || {N, Ld, LdS, St} <- widths()],
    ok.

%% `Addr + N' is never computed in C, because it wraps: 8 bytes at
%% `2^64 - 4' end at 4, which is inside any memory. Addresses near 2^64 are
%% out of bounds, and so is what is not an address at all: one past 64 bits,
%% a negative one, a term of another type. None of them raises.
an_address_that_wraps_is_out_of_bounds(_Config) ->
    M = mem(1, 1),
    ok = wasm_mem_nif:fill(M, 0, 16#5A, ?PAGE),
    Wild = [?MAX64 - K || K <- lists:seq(0, 16)]
        ++ [1 bsl 63, (1 bsl 63) - 1, 1 bsl 64, (1 bsl 64) + 8, 1 bsl 70,
            -1, -8, -(1 bsl 63), -(1 bsl 70), 0.0, zero, <<0>>],
    [begin
         [begin
              ?assertEqual({N, A, oob}, {N, A, Ld(M, A)}),
              ?assertEqual({N, A, oob}, {N, A, LdS(M, A)}),
              ?assertEqual({N, A, oob}, {N, A, St(M, A, 0)}),
              ?assertEqual({N, A, oob}, {N, A, wasm_mem_nif:aload(M, A, N)}),
              ?assertEqual({N, A, oob},
                           {N, A, wasm_mem_nif:astore(M, A, N, 0)}),
              ?assertEqual({N, A, oob},
                           {N, A, wasm_mem_nif:cmpxchg(M, A, N, 0, 1)}),
              ?assertEqual({N, A, oob},
                           {N, A, wasm_mem_nif:rmw(M, A, N, add, 1)})
          end || {N, Ld, LdS, St} <- widths()],
         [?assertEqual({A, Len, oob}, {A, Len, R})
          || Len <- [0, 1, 8],
             R <- [wasm_mem_nif:read(M, A, Len),
                   wasm_mem_nif:write(M, A, binary:copy(<<1>>, Len)),
                   wasm_mem_nif:fill(M, A, 1, Len),
                   wasm_mem_nif:copy(M, A, M, 0, Len),
                   wasm_mem_nif:copy(M, 0, M, A, Len)]]
     end || A <- Wild],
    %% The same for a length: 8 plus `2^64 - 7' is 1.
    [?assertEqual({Len, oob}, {Len, R})
     || Len <- [?MAX64, ?MAX64 - 7, ?MAX64 - 8, 1 bsl 63, 1 bsl 64, -1, len],
        R <- [wasm_mem_nif:read(M, 8, Len),
              wasm_mem_nif:fill(M, 8, 1, Len),
              wasm_mem_nif:copy(M, 8, M, 0, Len),
              wasm_mem_nif:copy(M, 0, M, 8, Len)]],
    ?assert(binary:copy(<<16#5A>>, ?PAGE) =:= wasm_mem_nif:read(M, 0, ?PAGE)).

%% Every width at every offset from a word, read in both signs and written,
%% against the same bytes in a binary.
unaligned_accesses_match_a_binary(_Config) ->
    M = mem(1, 1),
    Bin = list_to_binary([(I * 151 + 89) band 255 || I <- lists:seq(0, 63)]),
    ok = wasm_mem_nif:write(M, 0, Bin),
    [begin
         Bits = N * 8,
         <<_:A/binary, U:Bits/little-unsigned, _/binary>> = Bin,
         <<_:A/binary, S:Bits/little-signed, _/binary>> = Bin,
         ?assertEqual({N, A, U}, {N, A, Ld(M, A)}),
         ?assertEqual({N, A, S}, {N, A, LdS(M, A)})
     end || {N, Ld, LdS, _} <- widths(), A <- lists:seq(0, 16)],
    V = 16#F1E2D3C4B5A69788,
    [begin
         Before = wasm_mem_nif:read(M, 0, 64),
         ?assertEqual(ok, St(M, A, V)),
         ?assertEqual({N, A, splice(Before, A, <<V:(N * 8)/little>>)},
                      {N, A, wasm_mem_nif:read(M, 0, 64)})
     end || {N, _, _, St} <- widths(), A <- lists:seq(20, 36)],
    ok.

%% Random sequences of loads, stores, fills, copies, reads and writes over two
%% memories, each answer and the bytes left behind compared with two binaries.
%% Addresses and lengths lean on the end of the memory and on the end of 64
%% bits, and lengths go past 64 KiB, so both schedulers run.
random_operations_match_a_binary_model(_Config) ->
    Size = 2 * ?PAGE,
    Zero = binary:copy(<<0>>, Size),
    run(?FORALL(
           Ops, list(op(Size)),
           begin
               Mems = #{a => mem(2, 2), b => mem(2, 2)},
               {Model, Wrong} =
                   lists:foldl(
                     fun(Op, {Model0, Wrong0}) ->
                             {Want, Model1} = model(Op, Model0),
                             case real(Op, Mems) of
                                 Want -> {Model1, Wrong0};
                                 Got -> {Model1, [{Op, brief(Got),
                                                   brief(Want)} | Wrong0]}
                             end
                     end, {#{a => Zero, b => Zero}, []}, Ops),
               ?WHENFAIL(
                  ct:pal("wrong answers, last first:~n~p", [Wrong]),
                  Wrong =:= []
                  andalso lists:all(
                            fun(K) ->
                                    wasm_mem_nif:read(maps:get(K, Mems), 0,
                                                      Size)
                                        =:= maps:get(K, Model)
                            end, [a, b]))
           end)).

op(Size) ->
    oneof([{st, which(), width(), addr(Size), word()},
           {ld, which(), width(), addr(Size)},
           {lds, which(), width(), addr(Size)},
           {fill, which(), addr(Size), word(), len(Size)},
           {copy, which(), addr(Size), which(), addr(Size), len(Size)},
           {read, which(), addr(Size), len(Size)},
           {write, which(), addr(Size), bytes(Size)}]).

which() -> oneof([a, b]).

width() -> oneof([1, 2, 4, 8]).

addr(Size) ->
    frequency([{6, range(0, Size)},
               {3, ?LET(K, range(0, 16), Size - K)},
               {1, ?LET(K, range(1, 64), Size + K)},
               {1, ?LET(K, range(0, 16), ?MAX64 - K)}]).

len(Size) ->
    frequency([{6, range(0, 64)},
               {2, range(0, Size)},
               {1, ?LET(K, range(0, 16), Size - K)},
               {1, ?LET(K, range(0, 16), ?MAX64 - K)}]).

%% In either sign, and wider than any width it is stored at.
word() -> oneof([range(-(1 bsl 63), ?MAX64), range(-256, 511)]).

bytes(Size) ->
    oneof([binary(),
           ?LET({B, L}, {byte(), range(0, Size + 16)},
                binary:copy(<<B>>, L))]).

real({st, K, N, A, V}, Mems) ->
    {N, _, _, St} = lists:keyfind(N, 1, widths()),
    St(maps:get(K, Mems), A, V);
real({ld, K, N, A}, Mems) ->
    {N, Ld, _, _} = lists:keyfind(N, 1, widths()),
    Ld(maps:get(K, Mems), A);
real({lds, K, N, A}, Mems) ->
    {N, _, LdS, _} = lists:keyfind(N, 1, widths()),
    LdS(maps:get(K, Mems), A);
real({fill, K, A, B, Len}, Mems) ->
    wasm_mem_nif:fill(maps:get(K, Mems), A, B, Len);
real({copy, DK, D, SK, S, Len}, Mems) ->
    wasm_mem_nif:copy(maps:get(DK, Mems), D, maps:get(SK, Mems), S, Len);
real({read, K, A, Len}, Mems) ->
    wasm_mem_nif:read(maps:get(K, Mems), A, Len);
real({write, K, A, Bin}, Mems) ->
    wasm_mem_nif:write(maps:get(K, Mems), A, Bin).

%% What the operation answers and the binaries it leaves. Integers here are
%% unbounded, so `A + Len' is the sum and not what 64 bits make of it.
model({st, K, N, A, V}, Model) ->
    put_bytes(K, A, <<V:(N * 8)/little>>, Model);
model({ld, K, N, A}, Model) ->
    case get_bytes(K, A, N, Model) of
        oob -> {oob, Model};
        <<V:(N * 8)/little-unsigned>> -> {V, Model}
    end;
model({lds, K, N, A}, Model) ->
    case get_bytes(K, A, N, Model) of
        oob -> {oob, Model};
        <<V:(N * 8)/little-signed>> -> {V, Model}
    end;
model({fill, K, A, B, Len}, Model) ->
    case A + Len =< byte_size(maps:get(K, Model)) of
        true -> put_bytes(K, A, binary:copy(<<B>>, Len), Model);
        false -> {oob, Model}
    end;
model({copy, DK, D, SK, S, Len}, Model) ->
    case get_bytes(SK, S, Len, Model) of
        oob -> {oob, Model};
        Bytes -> put_bytes(DK, D, Bytes, Model)
    end;
model({read, K, A, Len}, Model) ->
    {get_bytes(K, A, Len, Model), Model};
model({write, K, A, Bin}, Model) ->
    put_bytes(K, A, Bin, Model).

get_bytes(K, A, Len, Model) ->
    Bin = maps:get(K, Model),
    case A + Len =< byte_size(Bin) of
        true -> binary:part(Bin, A, Len);
        false -> oob
    end.

put_bytes(K, A, Bytes, Model) ->
    Bin = maps:get(K, Model),
    case A + byte_size(Bytes) =< byte_size(Bin) of
        true -> {ok, Model#{K := splice(Bin, A, Bytes)}};
        false -> {oob, Model}
    end.

%% Enough of an answer to read in a log.
brief(B) when is_binary(B), byte_size(B) > 32 ->
    {bytes, byte_size(B), binary:part(B, 0, 32)};
brief(Other) ->
    Other.

run(Prop) ->
    case proper:quickcheck(Prop, [{numtests, ?NUMTESTS}, {to_file, user}]) of
        true -> ok;
        Other -> ct:fail({property_failed, Other})
    end.

%%% --------------------------------------------------------------- values ---

%% An unsigned load never answers a negative, and a signed one answers the
%% value two's complement gives the bytes. All ones is -1 at every width,
%% `ld64s' included.
the_top_bit_is_a_sign_only_for_a_signed_load(_Config) ->
    M = mem(1, 1),
    [begin
         Bits = N * 8,
         Ones = (1 bsl Bits) - 1,
         Top = 1 bsl (Bits - 1),
         [begin
              ok = wasm_mem_nif:write(M, A, <<U:Bits/little>>),
              ?assertEqual({N, A, U}, {N, A, Ld(M, A)}),
              ?assertEqual({N, A, S}, {N, A, LdS(M, A)})
          end || {U, S} <- [{Ones, -1}, {Top, -Top}, {Top + 1, 1 - Top},
                            {Top - 1, Top - 1}, {1, 1}, {0, 0}],
                 A <- [64, 65]]
     end || {N, Ld, LdS, _} <- widths()],
    ok.

%% `ld64s_2' answers the two values `ld64s' answers, in the order asked, at
%% aligned and unaligned addresses, the same address twice and the last eight
%% bytes included. It answers `oob' for both when either address is out of
%% bounds, wraps, or is not an address, and when the memory is not a memory or
%% holds fewer than eight bytes.
two_loads_in_one_call_answer_what_two_calls_answer(_Config) ->
    M = mem(1, 1),
    Size = 65536,
    ok = wasm_mem_nif:write(M, 0, crypto:strong_rand_bytes(256)),
    ok = wasm_mem_nif:write(M, Size - 16, crypto:strong_rand_bytes(16)),
    ok = wasm_mem_nif:st64(M, 40, -1),
    ok = wasm_mem_nif:st64(M, 48, 1 bsl 63),
    In = [0, 8, 13, 40, 48, 51, 248, Size - 16, Size - 9, Size - 8],
    [?assertEqual({A1, A2, [wasm_mem_nif:ld64s(M, A1) | wasm_mem_nif:ld64s(M, A2)]},
                  {A1, A2, wasm_mem_nif:ld64s_2(M, A1, A2)})
     || A1 <- In, A2 <- In],
    Out = [Size - 7, Size - 1, Size, Size + 1, 1 bsl 32, ?MAX64 - 7, ?MAX64,
           1 bsl 64, -1, -8, a, 1.0],
    [begin
         ?assertEqual({A, oob}, {A, wasm_mem_nif:ld64s_2(M, A, 0)}),
         ?assertEqual({A, oob}, {A, wasm_mem_nif:ld64s_2(M, 0, A)}),
         ?assertEqual({A, oob}, {A, wasm_mem_nif:ld64s_2(M, A, A)})
     end || A <- Out],
    [?assertEqual(oob, wasm_mem_nif:ld64s_2(Not, 0, 8))
     || Not <- [make_ref(), self(), 0, [], <<>>]],
    Empty = mem(0, 1),
    ?assertEqual(oob, wasm_mem_nif:ld64s_2(Empty, 0, 0)).

%% A store takes its value in either sign and keeps the low bits: a negative
%% one is its two's complement, and one wider than the width loses the rest.
%% The bytes on either side are not touched. At 64 bits a value above 2^63
%% and a negative one read back as the bits they were.
a_store_keeps_the_low_bits_of_its_value(_Config) ->
    M = mem(1, 1),
    Values = [-1, -2, -128, -129, -(1 bsl 31), -(1 bsl 63), 16#1FF, 16#10000,
              16#123456789ABCDEF0, (1 bsl 63) + 5, ?MAX64, 1 bsl 32],
    [begin
         Bits = N * 8,
         ok = wasm_mem_nif:fill(M, 0, 16#AA, 32),
         ?assertEqual(ok, St(M, A, V)),
         Kept = V band ((1 bsl Bits) - 1),
         ?assertEqual({N, V, Kept}, {N, V, Ld(M, A)}),
         ?assertEqual({N, V, splice(binary:copy(<<16#AA>>, 32), A,
                                    <<Kept:Bits/little>>)},
                      {N, V, wasm_mem_nif:read(M, 0, 32)})
     end || {N, Ld, _, St} <- widths(), V <- Values, A <- [8, 13]],
    ok = wasm_mem_nif:st64(M, 0, (1 bsl 63) + 5),
    ?assertEqual((1 bsl 63) + 5, wasm_mem_nif:ld64(M, 0)),
    ?assertEqual(5 - (1 bsl 63), wasm_mem_nif:ld64s(M, 0)),
    ok = wasm_mem_nif:st64(M, 0, -3),
    ?assertEqual(?MAX64 - 2, wasm_mem_nif:ld64(M, 0)),
    ?assertEqual(-3, wasm_mem_nif:ld64s(M, 0)).

%% Generated code never has a value outside 64 bits in either sign, or one
%% that is not an integer, so that one is an exception, and writes nothing.
a_value_outside_64_bits_is_the_callers_mistake(_Config) ->
    M = mem(1, 1),
    [begin
         ?assertError(badarg, St(M, 0, V)),
         ?assertError(badarg, wasm_mem_nif:astore(M, 0, N, V)),
         ?assertError(badarg, wasm_mem_nif:cmpxchg(M, 0, N, V, 0)),
         ?assertError(badarg, wasm_mem_nif:cmpxchg(M, 0, N, 0, V)),
         ?assertError(badarg, wasm_mem_nif:rmw(M, 0, N, add, V))
     end || {N, _, _, St} <- widths(),
            V <- [1 bsl 64, -(1 bsl 63) - 1, 1.0, one, <<1>>]],
    ?assertError(badarg, wasm_mem_nif:fill(M, 0, 1 bsl 64, 8)),
    ?assertError(badarg, wasm_mem_nif:write(M, 0, [1, 2, 3])),
    ?assertEqual(<<0:128>>, wasm_mem_nif:read(M, 0, 16)).

%%% -------------------------------------------------------------- handles ---

%% An access through a term that is not a memory answers `oob', as one past
%% the end does, so the code that makes it has one refusal to handle. The
%% calls the runtime makes with its own terms raise instead.
what_is_not_a_memory_is_out_of_bounds(_Config) ->
    M = mem(1, 1),
    NotMems = [not_a_memory, make_ref(), 42, <<"memory">>, self(), {ok, M},
               atomics:new(1, [])],
    [begin
         [begin
              ?assertEqual({X, oob}, {X, Ld(X, 0)}),
              ?assertEqual({X, oob}, {X, LdS(X, 0)}),
              ?assertEqual({X, oob}, {X, St(X, 0, 1)}),
              ?assertEqual({X, oob}, {X, wasm_mem_nif:aload(X, 0, N)}),
              ?assertEqual({X, oob}, {X, wasm_mem_nif:astore(X, 0, N, 1)}),
              ?assertEqual({X, oob}, {X, wasm_mem_nif:cmpxchg(X, 0, N, 0, 1)}),
              ?assertEqual({X, oob}, {X, wasm_mem_nif:rmw(X, 0, N, add, 1)})
          end || {N, Ld, LdS, St} <- widths()],
         [?assertEqual({X, Len, oob}, {X, Len, R})
          || Len <- [0, 8, 2 * ?PAGE],
             R <- [wasm_mem_nif:read(X, 0, Len),
                   wasm_mem_nif:write(X, 0, binary:copy(<<1>>, Len)),
                   wasm_mem_nif:fill(X, 0, 1, Len),
                   wasm_mem_nif:copy(X, 0, M, 0, Len),
                   wasm_mem_nif:copy(M, 0, X, 0, Len)]],
         ?assertError(badarg, wasm_mem_nif:size(X)),
         ?assertError(badarg, wasm_mem_nif:reserved(X)),
         ?assertError(badarg, wasm_mem_nif:grow_stage(X, ?PAGE)),
         ?assertError(badarg, wasm_mem_nif:grow_publish(X, ?PAGE)),
         ?assertError(badarg, wasm_mem_nif:grow_unstage(X, 1)),
         ?assertError(badarg, wasm_mem_nif:retire(X)),
         ?assertError(badarg, wasm_mem_nif:finish_release(X))
     end || X <- NotMems],
    ?assertEqual(<<0:128>>, wasm_mem_nif:read(M, 0, 16)).

%%% ------------------------------------------------------------------ new ---

new_refuses_sizes_it_cannot_map(_Config) ->
    ?assertEqual({error, badarg}, wasm_mem_nif:new(2 * ?PAGE, ?PAGE)),
    ?assertEqual({error, badarg}, wasm_mem_nif:new(1, ?PAGE)),
    ?assertEqual({error, badarg}, wasm_mem_nif:new(0, ?PAGE + 1)),
    ?assertError(badarg, wasm_mem_nif:new(-1, ?PAGE)),
    ?assertError(badarg, wasm_mem_nif:new(0, 1 bsl 64)),
    ?assertError(badarg, wasm_mem_nif:new(none, ?PAGE)),
    ?assertError(badarg, wasm_mem_nif:new(0, 1.0)).

%% No host has 2^62 bytes of address space to reserve. The memory is made all
%% the same, over the largest half that fits, and what it reserved is the
%% bound on its growth, not what was asked for.
a_reservation_the_host_cannot_give_is_halved(_Config) ->
    {ok, M} = wasm_mem_nif:new(?PAGE, 1 bsl 62),
    Reserved = wasm_mem_nif:reserved(M),
    ?assert(Reserved < 1 bsl 62),
    ?assert(Reserved >= ?PAGE),
    ?assertEqual(?PAGE, wasm_mem_nif:size(M)),
    ?assertEqual(ok, wasm_mem_nif:st8(M, ?PAGE - 1, 1)),
    ?assertEqual(oob, wasm_mem_nif:grow_stage(M, Reserved + ?PAGE)),
    ?assertEqual(oob, wasm_mem_nif:grow_stage(M, 1 bsl 62)).

%% A memory nothing refers to gives its reservation back. Reservations of
%% 64 GiB, made and dropped until they add up to more address space than a
%% process has: were one of them kept, a later one would be halved.
%%
%% Not a terabyte at a time. Under ThreadSanitizer a process has a few
%% terabytes of address space in fixed windows, and a reservation that takes a
%% sixth of one stops fitting after a handful of rounds although each was
%% given back: the job failed here at the tenth, with no report.
a_dropped_memory_is_unmapped(_Config) ->
    Max = 1 bsl 36,
    Reserved = reservation(Max),
    Times = min(((1 bsl 48) div Reserved) + 1, 20_000),
    [begin
         erlang:garbage_collect(),
         ?assertEqual({I, Reserved}, {I, reservation(Max)})
     end || I <- lists:seq(1, Times)],
    ok.

%% What a memory asked to reserve `Max' did reserve. The memory is garbage
%% when this returns.
reservation(Max) ->
    {ok, M} = wasm_mem_nif:new(0, Max),
    wasm_mem_nif:reserved(M).

%%% --------------------------------------------------------------- growth ---

%% Staging maps pages and makes nothing reachable; publishing makes them
%% reachable, zeroed, with the old bytes where they were. The maximum can be
%% reached and not passed.
a_staged_growth_is_reachable_once_published(_Config) ->
    M = mem(1, 4),
    ?assertEqual(4 * ?PAGE, wasm_mem_nif:reserved(M)),
    ok = wasm_mem_nif:st8(M, ?PAGE - 1, 5),
    {ok, T1} = wasm_mem_nif:grow_stage(M, 2 * ?PAGE),
    ?assertEqual(?PAGE, wasm_mem_nif:size(M)),
    ?assertEqual(oob, wasm_mem_nif:ld8(M, ?PAGE)),
    ?assertEqual(oob, wasm_mem_nif:st8(M, ?PAGE, 1)),
    ?assertEqual(ok, wasm_mem_nif:grow_publish(M, 2 * ?PAGE)),
    ?assertEqual(2 * ?PAGE, wasm_mem_nif:size(M)),
    ?assert(binary:copy(<<0>>, ?PAGE) =:= wasm_mem_nif:read(M, ?PAGE, ?PAGE)),
    ?assertEqual(ok, wasm_mem_nif:st64(M, 2 * ?PAGE - 8, 16#0102030405060708)),
    ?assertEqual(16#0102030405060708, wasm_mem_nif:ld64(M, 2 * ?PAGE - 8)),
    ?assertEqual(5, wasm_mem_nif:ld8(M, ?PAGE - 1)),
    ?assertEqual(oob, wasm_mem_nif:ld8(M, 2 * ?PAGE)),
    %% Publishing never moves the size down.
    ?assertEqual(ok, wasm_mem_nif:grow_publish(M, ?PAGE)),
    ?assertEqual(2 * ?PAGE, wasm_mem_nif:size(M)),
    {ok, T2} = wasm_mem_nif:grow_stage(M, 4 * ?PAGE),
    ?assert(T2 > T1),
    ?assertEqual(ok, wasm_mem_nif:grow_publish(M, 4 * ?PAGE)),
    ?assertEqual(ok, wasm_mem_nif:st8(M, 4 * ?PAGE - 1, 9)),
    ?assertEqual(9, wasm_mem_nif:ld8(M, 4 * ?PAGE - 1)),
    ?assertEqual(oob, wasm_mem_nif:grow_stage(M, 5 * ?PAGE)),
    ?assertEqual(unmapped, wasm_mem_nif:grow_publish(M, 5 * ?PAGE)),
    ?assertEqual(4 * ?PAGE, wasm_mem_nif:size(M)),
    ?assertEqual(oob, wasm_mem_nif:ld8(M, 4 * ?PAGE)),
    ?assertError(badarg, wasm_mem_nif:grow_stage(M, 1)).

%% A growth the caller was refused after its pages were mapped. The size was
%% never published, so the bounds are where they were, and the pages went
%% back: publishing them now is refused rather than answered as success.
an_unstaged_growth_leaves_the_bounds_where_they_were(_Config) ->
    M = mem(1, 4),
    {ok, T} = wasm_mem_nif:grow_stage(M, 3 * ?PAGE),
    ?assertEqual(ok, wasm_mem_nif:grow_unstage(M, T)),
    ?assertEqual(?PAGE, wasm_mem_nif:size(M)),
    ?assertEqual(oob, wasm_mem_nif:ld8(M, ?PAGE)),
    ?assertEqual(oob, wasm_mem_nif:st8(M, ?PAGE, 1)),
    ?assertEqual(unmapped, wasm_mem_nif:grow_publish(M, 2 * ?PAGE)),
    ?assertEqual(?PAGE, wasm_mem_nif:size(M)),
    %% And the next growth is an ordinary one.
    {ok, _} = wasm_mem_nif:grow_stage(M, 2 * ?PAGE),
    ?assertEqual(ok, wasm_mem_nif:grow_publish(M, 2 * ?PAGE)),
    ?assertEqual(ok, wasm_mem_nif:st8(M, 2 * ?PAGE - 1, 7)),
    ?assertEqual(7, wasm_mem_nif:ld8(M, 2 * ?PAGE - 1)).

%% Two stages, the second relying on pages the first mapped. Unstaging the
%% first leaves them, and publishing past what was staged is refused.
a_later_stage_survives_an_earlier_unstage(_Config) ->
    M = mem(1, 8),
    {ok, T1} = wasm_mem_nif:grow_stage(M, 3 * ?PAGE),
    {ok, _T2} = wasm_mem_nif:grow_stage(M, 2 * ?PAGE),
    ok = wasm_mem_nif:grow_unstage(M, T1),
    ?assertEqual(ok, wasm_mem_nif:grow_publish(M, 2 * ?PAGE)),
    ?assertEqual(ok, wasm_mem_nif:st8(M, 2 * ?PAGE - 1, 9)),
    ?assertEqual(unmapped, wasm_mem_nif:grow_publish(M, 4 * ?PAGE)),
    ?assertEqual(2 * ?PAGE, wasm_mem_nif:size(M)).

%% Unstaging gives back only what lies past the published size: three pages
%% staged and two published lose the third, and the second keeps its bytes.
a_published_growth_is_not_unstaged(_Config) ->
    M = mem(1, 4),
    {ok, T} = wasm_mem_nif:grow_stage(M, 3 * ?PAGE),
    ok = wasm_mem_nif:grow_publish(M, 2 * ?PAGE),
    ok = wasm_mem_nif:st8(M, 2 * ?PAGE - 1, 3),
    ?assertEqual(ok, wasm_mem_nif:grow_unstage(M, T)),
    ?assertEqual(2 * ?PAGE, wasm_mem_nif:size(M)),
    ?assertEqual(3, wasm_mem_nif:ld8(M, 2 * ?PAGE - 1)),
    ?assertEqual(unmapped, wasm_mem_nif:grow_publish(M, 3 * ?PAGE)).

a_memory_can_start_empty(_Config) ->
    M = mem(0, 2),
    ?assertEqual(0, wasm_mem_nif:size(M)),
    ?assertEqual(2 * ?PAGE, wasm_mem_nif:reserved(M)),
    ?assertEqual(oob, wasm_mem_nif:ld8(M, 0)),
    ?assertEqual(<<>>, wasm_mem_nif:read(M, 0, 0)),
    {ok, _} = wasm_mem_nif:grow_stage(M, ?PAGE),
    ok = wasm_mem_nif:grow_publish(M, ?PAGE),
    ?assertEqual(ok, wasm_mem_nif:st32(M, 0, 16#DEADBEEF)),
    ?assertEqual(16#DEADBEEF, wasm_mem_nif:ld32(M, 0)).

%% A maximum of zero reserves nothing, so the memory has no base at all.
%% Every access is out of bounds, a bulk operation on no bytes at offset 0 is
%% in bounds and touches nothing, and one at offset 1 is out of bounds.
a_memory_that_can_hold_nothing_answers_oob(_Config) ->
    {ok, M} = wasm_mem_nif:new(0, 0),
    Other = mem(1, 1),
    ?assertEqual(0, wasm_mem_nif:size(M)),
    ?assertEqual(0, wasm_mem_nif:reserved(M)),
    [begin
         ?assertEqual({N, oob}, {N, Ld(M, 0)}),
         ?assertEqual({N, oob}, {N, LdS(M, 0)}),
         ?assertEqual({N, oob}, {N, St(M, 0, 1)}),
         ?assertEqual({N, oob}, {N, wasm_mem_nif:aload(M, 0, N)}),
         ?assertEqual({N, oob}, {N, wasm_mem_nif:astore(M, 0, N, 1)}),
         ?assertEqual({N, oob}, {N, wasm_mem_nif:cmpxchg(M, 0, N, 0, 1)}),
         ?assertEqual({N, oob}, {N, wasm_mem_nif:rmw(M, 0, N, add, 1)})
     end || {N, Ld, LdS, St} <- widths()],
    ?assertEqual(<<>>, wasm_mem_nif:read(M, 0, 0)),
    ?assertEqual(ok, wasm_mem_nif:write(M, 0, <<>>)),
    ?assertEqual(ok, wasm_mem_nif:fill(M, 0, 7, 0)),
    ?assertEqual(ok, wasm_mem_nif:copy(M, 0, M, 0, 0)),
    ?assertEqual(ok, wasm_mem_nif:copy(M, 0, Other, 8, 0)),
    ?assertEqual(ok, wasm_mem_nif:copy(Other, 8, M, 0, 0)),
    ?assertEqual(oob, wasm_mem_nif:read(M, 1, 0)),
    ?assertEqual(oob, wasm_mem_nif:write(M, 1, <<>>)),
    ?assertEqual(oob, wasm_mem_nif:fill(M, 1, 7, 0)),
    ?assertEqual(oob, wasm_mem_nif:copy(M, 1, M, 0, 0)),
    ?assertEqual(oob, wasm_mem_nif:copy(M, 0, M, 1, 0)),
    ?assertEqual(oob, wasm_mem_nif:copy(Other, 0, M, 1, 0)),
    ?assertEqual(oob, wasm_mem_nif:read(M, 0, 1)),
    ?assertEqual(oob, wasm_mem_nif:write(M, 0, <<1>>)),
    ?assertEqual(oob, wasm_mem_nif:fill(M, 0, 7, 1)),
    ?assertEqual(oob, wasm_mem_nif:copy(Other, 0, M, 0, 1)),
    ?assertEqual(oob, wasm_mem_nif:copy(M, 0, Other, 0, 1)),
    ?assertMatch({ok, _}, wasm_mem_nif:grow_stage(M, 0)),
    ?assertEqual(ok, wasm_mem_nif:grow_publish(M, 0)),
    ?assertEqual(oob, wasm_mem_nif:grow_stage(M, ?PAGE)),
    ?assertEqual(unmapped, wasm_mem_nif:grow_publish(M, ?PAGE)),
    %% Nothing to give back, so nothing to finish.
    ?assertEqual(done, wasm_mem_nif:retire(M)),
    ?assertEqual(ok, wasm_mem_nif:finish_release(M)),
    ?assertEqual(gone, wasm_mem_nif:grow_stage(M, 0)),
    ?assertEqual(<<>>, wasm_mem_nif:read(M, 0, 0)).

%%% ----------------------------------------------------------------- bulk ---

%% A range may end at the size and not past it, whatever its length, and a
%% refused write leaves every byte as it was. An empty range is in bounds up
%% to the size itself and out of bounds one further.
bulk_operations_are_bounded_at_the_size(_Config) ->
    Size = 4 * ?PAGE,
    M = mem(4, 4),
    Src = mem(4, 4),
    ok = wasm_mem_nif:fill(M, 0, 16#11, Size),
    ok = wasm_mem_nif:fill(Src, 0, 16#22, Size),
    Was = binary:copy(<<16#11>>, Size),
    [begin
         At = Size - Len,
         Ones = binary:copy(<<16#11>>, Len),
         ?assertEqual({Len, ok}, {Len, wasm_mem_nif:fill(M, At, 16#11, Len)}),
         ?assertEqual({Len, ok}, {Len, wasm_mem_nif:write(M, At, Ones)}),
         ?assertEqual({Len, ok}, {Len, wasm_mem_nif:copy(M, At, M, 0, Len)}),
         ?assertEqual({Len, ok}, {Len, wasm_mem_nif:copy(M, 0, M, At, Len)}),
         ?assert(Ones =:= wasm_mem_nif:read(M, At, Len)),
         [?assertEqual({Len, A, oob}, {Len, A, R})
          || A <- [At + 1, Size + 1, Size + ?PAGE],
             R <- [wasm_mem_nif:fill(M, A, 16#33, Len),
                   wasm_mem_nif:write(M, A, binary:copy(<<16#33>>, Len)),
                   wasm_mem_nif:copy(M, A, Src, 0, Len),
                   wasm_mem_nif:copy(M, 0, Src, A, Len),
                   wasm_mem_nif:read(M, A, Len)]],
         ?assert(Was =:= wasm_mem_nif:read(M, 0, Size), {changed, Len})
     end || Len <- [0, 1, 8, ?PAGE, ?PAGE + 1, 2 * ?PAGE]],
    ok.

%% A fill of the low eight bits of its value, at lengths that run where they
%% are called and at lengths that move to a dirty scheduler, with the bytes
%% around it left alone.
a_fill_matches_a_binary_on_either_scheduler(_Config) ->
    Size = 8 * ?PAGE,
    M = mem(8, 8),
    Seed = seed(Size, 1),
    [begin
         ok = wasm_mem_nif:write(M, 0, Seed),
         ?assertEqual(ok, wasm_mem_nif:fill(M, At, B, Len)),
         Want = splice(Seed, At, binary:copy(<<B>>, Len)),
         ?assert(Want =:= wasm_mem_nif:read(M, 0, Size), {fill, At, B, Len})
     end || Len <- lengths(), At <- [0, ?PAGE + 3],
            B <- [16#AB, 0, 16#1FF, -1]],
    ok.

%% `memory.copy' reads its source as it was before the copy, whichever way the
%% ranges overlap: forward, backward, and onto themselves.
a_copy_between_overlapping_ranges_matches_a_binary(_Config) ->
    Size = 8 * ?PAGE,
    M = mem(8, 8),
    Seed = seed(Size, 2),
    S = 3 * ?PAGE + 3,
    [begin
         ok = wasm_mem_nif:write(M, 0, Seed),
         ?assertEqual(ok, wasm_mem_nif:copy(M, D, M, S, Len)),
         Want = splice(Seed, D, binary:part(Seed, S, Len)),
         ?assert(Want =:= wasm_mem_nif:read(M, 0, Size), {copy, D, S, Len})
     end || Len <- lengths(),
            D <- [S + max(1, Len div 3), S - max(1, Len div 3), S]],
    ok.

a_copy_between_two_memories_matches_a_binary(_Config) ->
    Size = 8 * ?PAGE,
    Dst = mem(8, 8),
    Src = mem(8, 16),
    SeedD = seed(Size, 3),
    SeedS = seed(Size, 4),
    ok = wasm_mem_nif:write(Src, 0, SeedS),
    [begin
         ok = wasm_mem_nif:write(Dst, 0, SeedD),
         ?assertEqual(ok, wasm_mem_nif:copy(Dst, D, Src, S, Len)),
         Want = splice(SeedD, D, binary:part(SeedS, S, Len)),
         ?assert(Want =:= wasm_mem_nif:read(Dst, 0, Size), {copy, D, S, Len})
     end || Len <- lengths(), {D, S} <- [{0, 0}, {5, ?PAGE + 1}, {?PAGE, 7}]],
    ?assert(SeedS =:= wasm_mem_nif:read(Src, 0, Size)).

%% A copy moves words when its two ends share an alignment and joins two
%% source words into each destination word when they do not, with short
%% copies, blocks of 64 bytes and tails each moved their own way. Every
%% pairing of the eight offsets of each end, the four ways two ranges can lie
%% (clear of each other either way, overlapping either way), and lengths
%% around each of those boundaries; and fills at every offset.
every_alignment_of_a_copy_or_fill_matches_a_binary(_Config) ->
    M = mem(1, 1),
    Seed = crypto:strong_rand_bytes(4096),
    Lens = [1, 2, 3, 5, 7, 8, 9, 15, 16, 17, 24, 63, 64, 65, 100, 127, 128,
            129, 300],
    Bad = [{copy, D, S, Len}
           || DO <- lists:seq(0, 7), SO <- lists:seq(0, 7),
              {DB, SB} <- [{1024, 2048}, {2048, 1024}, {1024, 1030},
                           {1030, 1024}],
              Len <- Lens,
              D <- [DB + DO], S <- [SB + SO],
              not copies_as_a_binary(M, Seed, D, S, Len)]
        ++ [{fill, At, Len}
            || At <- lists:seq(1000, 1007), Len <- Lens,
               not fills_as_a_binary(M, Seed, At, Len)],
    ?assertEqual([], Bad).

copies_as_a_binary(M, Seed, D, S, Len) ->
    ok = wasm_mem_nif:write(M, 0, Seed),
    ok = wasm_mem_nif:copy(M, D, M, S, Len),
    splice(Seed, D, binary:part(Seed, S, Len))
        =:= wasm_mem_nif:read(M, 0, 4096).

fills_as_a_binary(M, Seed, At, Len) ->
    ok = wasm_mem_nif:write(M, 0, Seed),
    ok = wasm_mem_nif:fill(M, At, 16#A5, Len),
    splice(Seed, At, binary:copy(<<16#A5>>, Len))
        =:= wasm_mem_nif:read(M, 0, 4096).

%% A read answers a binary that is the caller's own: writing over the range
%% afterwards does not change it. 64 and 65 bytes are either side of where a
%% binary leaves the process heap.
reads_and_writes_match_a_binary_on_either_scheduler(_Config) ->
    Size = 8 * ?PAGE,
    M = mem(8, 8),
    Seed = seed(Size, 5),
    [begin
         ok = wasm_mem_nif:fill(M, 0, 0, Size),
         Bytes = binary:part(Seed, 100, Len),
         ?assertEqual(ok, wasm_mem_nif:write(M, At, Bytes)),
         Got = wasm_mem_nif:read(M, At, Len),
         ?assert(Bytes =:= Got, {read, At, Len}),
         ?assert(splice(binary:copy(<<0>>, Size), At, Bytes)
                 =:= wasm_mem_nif:read(M, 0, Size), {write, At, Len}),
         ok = wasm_mem_nif:fill(M, 0, 16#FF, Size),
         ?assert(Bytes =:= Got, {kept, At, Len})
     end || Len <- [64, 65 | lengths()], At <- [0, ?PAGE + 3]],
    ok.

%% Nothing, a little, the last length that runs where it is called, the first
%% that moves to a dirty scheduler, and several pages.
lengths() -> [0, 1, 7, 4096, ?PAGE, ?PAGE + 1, 3 * ?PAGE + 5].

%%% -------------------------------------------------------------- atomics ---

%% Each operation at each width: a value in either sign cut to the width, a
%% compare-exchange that misses and one that hits, and every read-modify-write
%% answering what was there and leaving what the operation makes of it,
%% wrapping at the width.
atomic_operations_answer_the_old_value(_Config) ->
    M = mem(1, 1),
    ok = wasm_mem_nif:fill(M, 0, 16#AA, 256),
    Ops = [{add, 16#20, fun erlang:'+'/2}, {sub, 16#131, fun erlang:'-'/2},
           {'and', 16#3C, fun erlang:'band'/2},
           {'or', 16#81, fun erlang:'bor'/2},
           {'xor', -1, fun erlang:'bxor'/2}, {add, 16#3D, fun erlang:'+'/2},
           {xchg, 7, fun(_, X) -> X end}],
    [begin
         Mask = (1 bsl (N * 8)) - 1,
         A = 64 + N * 8,
         ?assertEqual(ok, wasm_mem_nif:astore(M, A, N, -2)),
         ?assertEqual(Mask - 1, wasm_mem_nif:aload(M, A, N)),
         ?assertEqual(Mask - 1, wasm_mem_nif:cmpxchg(M, A, N, 5, 6)),
         ?assertEqual(Mask - 1, wasm_mem_nif:aload(M, A, N)),
         ?assertEqual(Mask - 1, wasm_mem_nif:cmpxchg(M, A, N, -2, 16#F0)),
         ?assertEqual(16#F0, wasm_mem_nif:aload(M, A, N)),
         Last = lists:foldl(
                  fun({Op, X, F}, Old) ->
                          ?assertEqual({N, Op, Old},
                                       {N, Op, wasm_mem_nif:rmw(M, A, N, Op,
                                                                X)}),
                          New = F(Old, X) band Mask,
                          ?assertEqual({N, Op, New},
                                       {N, Op, wasm_mem_nif:aload(M, A, N)}),
                          New
                  end, 16#F0, Ops),
         ?assertEqual(7, Last),
         %% The bytes on either side are not part of the cell.
         ?assertEqual(<<16#AA, 7:(N * 8)/little, 16#AA>>,
                      wasm_mem_nif:read(M, A - 1, N + 2))
     end || N <- [1, 2, 4, 8]],
    ok.

%% Bounds are checked first: an address that is both past the end and
%% unaligned is out of bounds, as the specification has it. An unaligned one
%% inside the memory is refused as that, and nothing is written.
atomic_operations_check_bounds_then_alignment(_Config) ->
    Size = ?PAGE,
    M = mem(1, 1),
    All = fun(A, N) ->
                  [wasm_mem_nif:aload(M, A, N),
                   wasm_mem_nif:astore(M, A, N, ?MAX64),
                   wasm_mem_nif:cmpxchg(M, A, N, 0, ?MAX64),
                   wasm_mem_nif:rmw(M, A, N, add, 1)]
          end,
    [begin
         [?assertEqual({N, A, unaligned}, {N, A, R})
          || N > 1, A <- [1, N - 1, N + 1, Size - N - 1], R <- All(A, N)],
         [?assertEqual({N, A, oob}, {N, A, R})
          || A <- [Size, Size + 1, Size - N + 1, Size + N, Size + N + 1],
             R <- All(A, N)],
         ?assertEqual({N, 0}, {N, wasm_mem_nif:aload(M, Size - N, N)})
     end || N <- [1, 2, 4, 8]],
    ?assertEqual(0, wasm_mem_nif:aload(M, 1, 1)),
    ?assert(binary:copy(<<0>>, Size) =:= wasm_mem_nif:read(M, 0, Size)),
    ?assertError(badarg, wasm_mem_nif:aload(M, 0, 3)),
    ?assertError(badarg, wasm_mem_nif:astore(M, 0, 16, 1)),
    ?assertError(badarg, wasm_mem_nif:rmw(M, 0, 4, nand, 1)).

%%% ---------------------------------------------------------- concurrency ---

%% Two processes on one memory. Each owns a page, where it reads back what it
%% wrote; both add to one counter, which loses no addition; and both store,
%% fill and copy over the same shared bytes, where an access may tear but
%% answers a value all the same.
two_processes_share_one_memory(_Config) ->
    M = mem(6, 6),
    Rounds = 20_000,
    Self = self(),
    Ws = [spawn_link(fun() -> Self ! {done, self(), hammer(M, K, Rounds)} end)
          || K <- [1, 2]],
    Bad = [receive {done, W, B} -> B end || W <- Ws],
    ?assertEqual([[], []], Bad),
    ?assertEqual(2 * Rounds, wasm_mem_nif:aload(M, 0, 8)).

hammer(M, K, Rounds) ->
    lists:append([hammer_once(M, K, I) || I <- lists:seq(1, Rounds)]).

%% What was not the expected answer, as `{What, Got}'.
hammer_once(M, K, I) ->
    Own = K * ?PAGE + (I rem 1000) * 8 + 1,
    Shared = 3 * ?PAGE,
    Bulk = case I rem 512 of
               0 ->
                   [{fill, wasm_mem_nif:fill(M, Shared, K, 2 * ?PAGE + 1)},
                    {copy, wasm_mem_nif:copy(M, Shared + ?PAGE, M, Shared,
                                             ?PAGE + 9)},
                    {bytes, strays(wasm_mem_nif:read(M, Shared,
                                                     2 * ?PAGE + 1))}];
               _ ->
                   []
           end,
    Scalar = [{own, wasm_mem_nif:st64(M, Own, I)},
              {own, case wasm_mem_nif:ld64(M, Own) of I -> ok; V -> V end},
              {count, int(wasm_mem_nif:rmw(M, 0, 8, add, 1))},
              {word, wasm_mem_nif:st32(M, 64, I)},
              {word, int(wasm_mem_nif:ld32(M, 64))},
              {torn, wasm_mem_nif:st16(M, 73, I)},
              {torn, int(wasm_mem_nif:ld16s(M, 73))}],
    [R || {_, Got} = R <- Scalar ++ Bulk, Got =/= ok].

int(V) when is_integer(V) -> ok;
int(V) -> V.

%% The shared bytes are only ever filled with 1 or 2 over zeros.
strays(Bin) when is_binary(Bin) ->
    case [B || <<B>> <= Bin, B > 2] of
        [] -> ok;
        Strays -> {strays, length(Strays)}
    end;
strays(Other) ->
    Other.

%% A bulk read, fill or copy moves a guest's aligned words with one atomic
%% access each, so a word another process stores whole is read whole, and
%% copied whole, never half one value and half another. One process stores
%% words of all zeros or all ones over the first page while another reads
%% it, on the normal scheduler and on a dirty one, and copies it to the
%% second page, and every aligned word it sees is one or the other.
an_aligned_word_never_tears_in_a_bulk_access(_Config) ->
    M = mem(4, 4),
    Writer = spawn_link(fun() -> store_words(M, 0) end),
    Torn = lists:sum([torn_words(M, I) || I <- lists:seq(1, 400)]),
    unlink(Writer),
    exit(Writer, kill),
    ?assertEqual(0, Torn).

store_words(M, I) ->
    ok = wasm_mem_nif:st64(M, (I rem 8192) * 8,
                           case I band 1 of 0 -> 0; 1 -> ?MAX64 end),
    store_words(M, I + 1).

torn_words(M, I) ->
    Small = wasm_mem_nif:read(M, 0, 4096),
    Large = wasm_mem_nif:read(M, 0, ?PAGE),
    ok = wasm_mem_nif:copy(M, ?PAGE + (I rem 2) * ?PAGE, M, 0, ?PAGE),
    Copied = wasm_mem_nif:read(M, ?PAGE + (I rem 2) * ?PAGE, ?PAGE),
    lists:sum([length([W || <<W:64>> <= B, W =/= 0, W =/= ?MAX64])
               || B <- [Small, Large, Copied]]).

%%% -------------------------------------------------------------- release ---

%% Giving pages back is for a memory that was retired. Before that it changes
%% nothing; after it the memory stays empty, and a second retire or a second
%% finish has nothing left to do.
only_a_retired_memory_is_released(_Config) ->
    M = mem(1, 2),
    ok = wasm_mem_nif:st8(M, 0, 9),
    ?assertEqual(ok, wasm_mem_nif:finish_release(M)),
    ?assertEqual(9, wasm_mem_nif:ld8(M, 0)),
    ?assertEqual(?PAGE, wasm_mem_nif:size(M)),
    ?assertMatch({ok, _}, wasm_mem_nif:grow_stage(M, 2 * ?PAGE)),
    ?assertEqual(remap, wasm_mem_nif:retire(M)),
    %% Retired is unreachable already, before any page went back.
    released(M),
    ?assertEqual(done, wasm_mem_nif:retire(M)),
    ?assertEqual(ok, wasm_mem_nif:finish_release(M)),
    ?assertEqual(ok, wasm_mem_nif:finish_release(M)),
    ?assertEqual(done, wasm_mem_nif:retire(M)),
    released(M).

%% Readers, writers and growers keep at a memory while it is retired and its
%% pages are given back by another process. Each access answers what is there
%% or `oob'; none sees anything else, and nothing faults. The pages are given
%% back by a process of its own, as the runtime will do it, so what is said
%% about the memory afterwards waits for that process to end.
an_access_racing_a_release_answers_a_value_or_oob(_Config) ->
    Size = 16 * ?PAGE,
    M = mem(16, 32),
    ok = wasm_mem_nif:fill(M, 0, 7, Size),
    Page = binary:copy(<<5>>, ?PAGE + 1),
    Work = [fun(I) -> wasm_mem_nif:ld32(M, (I * 4096) rem Size) end,
            fun(I) -> wasm_mem_nif:ld64s(M, (I * 4096 + 3) rem Size) end,
            fun(I) -> wasm_mem_nif:st64(M, (I * 8) rem Size, I) end,
            fun(I) -> wasm_mem_nif:st16(M, (I * 8 + 5) rem Size, I) end,
            fun(I) -> wasm_mem_nif:rmw(M, (I * 4) rem ?PAGE, 4, add, 1) end,
            fun(I) -> wasm_mem_nif:read(M, (I * 512) rem ?PAGE, 16 bsl 10) end,
            %% Long enough to run on a dirty scheduler, and to overlap the
            %% others for the whole of a call.
            fun(I) -> wasm_mem_nif:read(M, (I * 512) rem ?PAGE, 4 * ?PAGE) end,
            fun(I) -> wasm_mem_nif:write(M, (I * 64) rem ?PAGE, Page) end,
            fun(I) -> wasm_mem_nif:fill(M, 0, I, 8 * ?PAGE) end,
            fun(_) -> wasm_mem_nif:copy(M, 8 * ?PAGE, M, 0, 4 * ?PAGE) end,
            fun(I) ->
                    To = (17 + I rem 16) * ?PAGE,
                    case wasm_mem_nif:grow_stage(M, To) of
                        {ok, _} -> wasm_mem_nif:grow_publish(M, To);
                        Refused -> Refused
                    end
            end],
    Self = self(),
    Ws = [spawn_link(fun() -> Self ! {done, self(), race(F, 0, Self)} end)
          || F <- Work, _ <- [1, 2]],
    %% Every one of them is at work before the memory goes.
    [receive {at_work, W} -> ok end || W <- Ws],
    timer:sleep(50),
    ?assertEqual(remap, wasm_mem_nif:retire(M)),
    {Finisher, Ref} =
        spawn_monitor(fun() -> ok = wasm_mem_nif:finish_release(M) end),
    receive
        {'DOWN', Ref, process, Finisher, Reason} ->
            ?assertEqual(normal, Reason)
    end,
    Seen = [receive {done, W, R} -> R end || W <- Ws],
    ct:log("accesses answered before the release: ~p", [[N || {N, _} <- Seen]]),
    ?assertEqual([], [Bad || {_, Bad} <- Seen, Bad =/= none]),
    ?assertEqual([], [N || {N, _} <- Seen, N =:= 0]),
    released(M).

%% Until the memory is gone: how many accesses answered a value, and the
%% first answer that was neither a value nor that refusal. The parent is told
%% once the first access has answered.
race(F, N, Parent) ->
    Answer = try F(N) catch Class:Reason -> {raised, Class, Reason} end,
    N =:= 0 andalso (Parent ! {at_work, self()}),
    case Answer of
        oob -> {N, none};
        gone -> {N, none};
        V when is_integer(V); is_binary(V); V =:= ok; V =:= unmapped ->
            race(F, N + 1, Parent);
        Other -> {N, Other}
    end.

%% Every way into a memory that was retired answers out of bounds, and it
%% cannot grow again.
released(M) ->
    ?assertEqual(0, wasm_mem_nif:size(M)),
    [begin
         ?assertEqual({N, oob}, {N, Ld(M, 0)}),
         ?assertEqual({N, oob}, {N, LdS(M, 0)}),
         ?assertEqual({N, oob}, {N, St(M, 0, 1)}),
         ?assertEqual({N, oob}, {N, wasm_mem_nif:aload(M, 0, N)}),
         ?assertEqual({N, oob}, {N, wasm_mem_nif:astore(M, 0, N, 1)}),
         ?assertEqual({N, oob}, {N, wasm_mem_nif:cmpxchg(M, 0, N, 0, 1)}),
         ?assertEqual({N, oob}, {N, wasm_mem_nif:rmw(M, 0, N, add, 1)})
     end || {N, Ld, LdS, St} <- widths()],
    [?assertEqual({Len, oob}, {Len, R})
     || Len <- [1, 16, 2 * ?PAGE],
        R <- [wasm_mem_nif:read(M, 0, Len),
              wasm_mem_nif:write(M, 0, binary:copy(<<1>>, Len)),
              wasm_mem_nif:fill(M, 0, 1, Len),
              wasm_mem_nif:copy(M, 0, M, 0, Len)]],
    ?assertEqual(gone, wasm_mem_nif:grow_stage(M, ?PAGE)),
    ?assertEqual(gone, wasm_mem_nif:grow_publish(M, ?PAGE)),
    ?assertEqual(ok, wasm_mem_nif:grow_unstage(M, 1)),
    ?assertEqual(0, wasm_mem_nif:size(M)).

%% The pages go back to the operating system when the release is finished,
%% not when a garbage collection drops the last reference: the memory is
%% still referred to when the resident size is read. 64 MiB is given back on
%% a dirty scheduler. Under a sanitizer the sizes are reported only: its own
%% allocations move the resident size as much as the case measures, and at
%% 1.18 GB resident it fell by 4 MB while 64 MiB were filled.
a_release_gives_the_pages_back(_Config) ->
    case rss() of
        unknown -> {skip, "no ps to read the resident size with"};
        _ -> pages_go_back(64 bsl 20)
    end.

pages_go_back(Bytes) ->
    {ok, M} = wasm_mem_nif:new(Bytes, Bytes),
    Empty = rss(),
    ok = wasm_mem_nif:fill(M, 0, 1, Bytes),
    Full = rss(),
    ?assertEqual(remap, wasm_mem_nif:retire(M)),
    ?assertEqual(ok, wasm_mem_nif:finish_release(M)),
    After = rss(),
    ?assertEqual(0, wasm_mem_nif:size(M)),
    ct:pal("resident: empty ~b, full ~b, released ~b", [Empty, Full, After]),
    case os:getenv("WASM_NIF_SANITIZE") of
        false ->
            ?assert(Full - Empty > Bytes div 2, {not_resident, Empty, Full}),
            ?assert(Full - After > Bytes div 2, {not_given_back, Full, After});
        _ ->
            ok
    end.

%% Giving a large region back holds up nothing else. Linux holds the
%% process's mapping lock for writing while a remap frees the old pages, and
%% every thread mapping memory or faulting a page in waits behind it,
%% schedulers included: a gigabyte given back at once held them for the
%% whole of it. Another process maps and touches memory throughout, and
%% never waits half the time the release takes, where it waited nearly all
%% of it before the release went a slice at a time. Only Linux: macOS takes
%% no such lock. Under a sanitizer the times are reported only.
a_release_does_not_hold_up_mapping(_Config) ->
    case os:type() of
        {unix, linux} -> release_beside_mapping(1 bsl 30);
        _ -> {skip, "only Linux holds its mapping lock across a remap"}
    end.

release_beside_mapping(Bytes) ->
    {ok, M} = wasm_mem_nif:new(Bytes, Bytes),
    ok = wasm_mem_nif:fill(M, 0, 1, Bytes),
    Self = self(),
    Mapper = spawn_link(fun() -> map_until_told(Self, 0, []) end),
    timer:sleep(20),
    ?assertEqual(remap, wasm_mem_nif:retire(M)),
    {Release, ok} = timer:tc(wasm_mem_nif, finish_release, [M]),
    Mapper ! {stop, Self},
    Worst = receive {worst, Mapper, W} -> W end,
    ct:pal("release ~b us; longest map beside it ~b us", [Release, Worst]),
    case os:getenv("WASM_NIF_SANITIZE") of
        false -> ?assert(Worst * 2 < Release, {held_up, Worst, Release});
        _ -> ok
    end.

%% A memory of one page mapped and its first page faulted in, again and
%% again, the longest of them kept. Each memory is held until the end: one
%% dropped would be unmapped by its destructor whenever this process
%% collected, inside a timed iteration.
map_until_told(Parent, Worst, Held) ->
    receive
        {stop, Parent} -> Parent ! {worst, self(), Worst}
    after 0 ->
            T0 = erlang:monotonic_time(microsecond),
            {ok, M} = wasm_mem_nif:new(?PAGE, ?PAGE),
            ok = wasm_mem_nif:st8(M, 0, 1),
            T = erlang:monotonic_time(microsecond) - T0,
            map_until_told(Parent, max(Worst, T), [M | Held])
    end.

%%% -------------------------------------------------------------- helpers ---

%% A memory of `Init' pages that can grow to `Max'.
mem(Init, Max) ->
    {ok, M} = wasm_mem_nif:new(Init * ?PAGE, Max * ?PAGE),
    M.

%% Each width with its unsigned load, its signed load and its store.
widths() ->
    [{1, fun wasm_mem_nif:ld8/2, fun wasm_mem_nif:ld8s/2,
      fun wasm_mem_nif:st8/3},
     {2, fun wasm_mem_nif:ld16/2, fun wasm_mem_nif:ld16s/2,
      fun wasm_mem_nif:st16/3},
     {4, fun wasm_mem_nif:ld32/2, fun wasm_mem_nif:ld32s/2,
      fun wasm_mem_nif:st32/3},
     {8, fun wasm_mem_nif:ld64/2, fun wasm_mem_nif:ld64s/2,
      fun wasm_mem_nif:st64/3}].

%% `Bin' with `Bytes' written over it at `At'.
splice(Bin, At, Bytes) ->
    <<Pre:At/binary, _:(byte_size(Bytes))/binary, Post/binary>> = Bin,
    <<Pre/binary, Bytes/binary, Post/binary>>.

%% `Size' bytes that do not repeat, the same on every run.
seed(Size, N) ->
    {Bytes, _} = rand:bytes_s(Size, rand:seed_s(exsss, {N, N, N})),
    Bytes.

%% Resident memory of this operating-system process, in bytes.
rss() ->
    Out = os:cmd("ps -o rss= -p " ++ os:getpid()),
    case string:to_integer(string:trim(Out)) of
        {KiB, []} when is_integer(KiB) -> KiB * 1024;
        _ -> unknown
    end.

%% Every access to a guest's bytes is atomic: a plain `memcpy', `memmove' or
%% `memset' racing another process on the same bytes is undefined in C11,
%% whatever WebAssembly lets the access do. None of the C may give one a
%% guest's memory, which is `base' plus an offset, and nothing may tell
%% ThreadSanitizer to look away. Fail-first: on the parent every bulk access
%% was such a copy, under `GUEST_BYTES'.
no_guest_byte_is_moved_by_a_plain_copy(_Config) ->
    Dir = filename:join(source_root(), "c_src"),
    Files = filelib:wildcard(filename:join(Dir, "*.[ch]")),
    ?assertNotEqual([], Files),
    Plain = [{filename:basename(F), N, string:trim(L)}
             || F <- Files,
                {N, L} <- numbered(F),
                is_plain_guest_copy(L)],
    ?assertEqual([], Plain).

is_plain_guest_copy(Line) ->
    re:run(Line, "GUEST_BYTES") =/= nomatch
        orelse re:run(Line, "\\bmem(cpy|move|set)\\s*\\([^;]*->base")
               =/= nomatch.

numbered(F) ->
    {ok, Bin} = file:read_file(F),
    Ls = binary:split(Bin, <<"\n">>, [global]),
    lists:zip(lists:seq(1, length(Ls)), Ls).

%% The checkout the suite runs from: Common Test runs in its log directory,
%% so nothing relative is assumed.
source_root() ->
    Root = filename:absname(filename:join([code:lib_dir(wasm),
                                           "..", "..", "..", ".."])),
    true = filelib:is_regular(filename:join(Root, "rebar.config")),
    Root.
