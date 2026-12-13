%% @doc SIMD rules that are easy to get wrong, each named.
%%
%% Like `wasm_num_SUITE' and `wasm_memory64_SUITE', this duplicates coverage
%% the specification fixtures already give. The fixtures are generated rather
%% than committed, so a fresh clone skips them; and when they do run they say
%% *what* broke, not why the code is shaped the way it is. Every case here is a
%% rule that was got wrong once, or one whose correctness is not obvious from
%% reading the implementation.
-module(wasm_simd_SUITE).

-compile([export_all, nowarn_export_all]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

all() ->
    [lanes_wrap_rather_than_carry,
     shifts_are_taken_modulo_the_lane_width,
     comparisons_produce_all_ones_not_one,
     narrowing_reads_its_source_signed,
     pmin_is_not_min,
     nan_lanes_survive_a_round_trip,
     swizzle_out_of_range_yields_zero,
     bitmask_gathers_sign_bits_lane_zero_first,
     bitmask_reads_every_sign_bit,
     all_true_looks_at_every_byte_of_every_lane,
     a_scan_with_bitmask_and_all_true_allocates_only_its_match,
     splat_fills_every_lane,
     f32x4_lanes_round_once].

%%% ------------------------------------------------------------------ rule ---

%% Lane arithmetic wraps within the lane and never carries into its neighbour.
%%
%% This is free in bit syntax, which truncates each field to its declared
%% width, and is exactly what the 128-bit-integer representation would have
%% needed an explicit mask per lane to get right.
lanes_wrap_rather_than_carry(_Config) ->
    A = <<255:8, 255:8, 0:112>>,
    B = <<1:8, 1:8, 0:112>>,
    ?assertEqual(<<0:8, 0:8, 0:112>>, wasm_simd:binary_op(i8x16_add, A, B)),
    %% And the same at the top lane, where a carry would fall off the vector.
    Top = <<0:120, 255:8>>,
    ?assertEqual(<<0:128>>, wasm_simd:binary_op(i8x16_add, Top, <<0:120, 1:8>>)).

%% A shift count is reduced modulo the lane width, so no shift can fault and
%% none is a no-op merely because the count was large.
shifts_are_taken_modulo_the_lane_width(_Config) ->
    V = splat32(1),
    ?assertEqual(splat32(2), wasm_simd:shift(i32x4_shl, V, 1)),
    %% 33 mod 32 is 1, not 33: the result is the same as shifting by one.
    ?assertEqual(splat32(2), wasm_simd:shift(i32x4_shl, V, 33)),
    ?assertEqual(V, wasm_simd:shift(i32x4_shl, V, 32)),
    %% An arithmetic right shift keeps the sign; a logical one does not.
    Neg = splat32(16#FFFFFFFF),
    ?assertEqual(Neg, wasm_simd:shift(i32x4_shr_s, Neg, 4)),
    ?assertEqual(splat32(16#0FFFFFFF), wasm_simd:shift(i32x4_shr_u, Neg, 4)).

%% A lane comparison yields all-ones, not 1. That is what makes the result
%% usable directly as a mask for `v128.bitselect`.
comparisons_produce_all_ones_not_one(_Config) ->
    A = <<1:32/little, 2:32/little, 3:32/little, 4:32/little>>,
    B = <<1:32/little, 0:32/little, 3:32/little, 0:32/little>>,
    Eq = wasm_simd:binary_op(i32x4_eq, A, B),
    ?assertEqual(<<16#FFFFFFFF:32/little, 0:32, 16#FFFFFFFF:32/little, 0:32>>,
                 Eq),
    %% All-ones is what makes the result usable as a mask: `bitselect` takes a
    %% lane from its first operand where the mask is set and from its second
    %% where it is clear, which a mask of 1 rather than all-ones would mangle
    %% into a single bit of one lane.
    Mask = <<16#FFFFFFFF:32/little, 0:32, 0:32, 16#FFFFFFFF:32/little>>,
    ?assertEqual(<<1:32/little, 0:32/little, 3:32/little, 4:32/little>>,
                 wasm_simd:bitselect(A, B, Mask)).

%% `i8x16.narrow_i16x8_u` reads its source lanes *signed* even though it
%% produces unsigned ones, so -1 clamps to 0 rather than to 255.
%%
%% Reading the source unsigned would make -1 arrive as 65535 and clamp to 255,
%% which is the opposite answer.
narrowing_reads_its_source_signed(_Config) ->
    A = <<16#FFFF:16/little, 300:16/little, 0:96>>,   % -1, then 300
    B = <<0:128>>,
    <<L0:8, L1:8, _/binary>> = wasm_simd:binary_op(i8x16_narrow_i16x8_u, A, B),
    ?assertEqual(0, L0),
    ?assertEqual(255, L1),
    %% Signed narrowing clamps to the signed range instead.
    <<S0:8/signed, S1:8/signed, _/binary>> =
        wasm_simd:binary_op(i8x16_narrow_i16x8_s, A, B),
    ?assertEqual(-1, S0),
    ?assertEqual(127, S1).

%% `pmin` is not `min`. It is specified as "return the second operand if it
%% compares less than the first, otherwise the first", which propagates the
%% *first* operand when either is NaN and does not order -0.0 below +0.0.
pmin_is_not_min(_Config) ->
    Nan = wasm_num:f32_to_bits({nan, 0, 16#400000}),
    One = wasm_num:f32_to_bits(1.0),
    A = <<Nan:32/little, One:32/little, 0:64>>,
    B = <<One:32/little, Nan:32/little, 0:64>>,
    <<P0:32/little, P1:32/little, _/binary>> =
        wasm_simd:binary_op(f32x4_pmin, A, B),
    %% Neither lane is NaN-propagating in the usual sense: whichever operand is
    %% first wins whenever the comparison is not true, and a NaN comparison is
    %% never true.
    ?assertEqual(Nan, P0),
    ?assertEqual(One, P1),
    %% `min` in contrast is required to produce a NaN if either operand is one.
    <<M0:32/little, _/binary>> = wasm_simd:binary_op(f32x4_min, A, B),
    ?assert(wasm_num:is_nan(wasm_num:f32_from_bits(M0))).

%% A lane holding NaN or Infinity survives being read and written.
%%
%% This is the reason float lanes are not matched with a `:32/float` field:
%% Erlang cannot represent those values as floats, and the bit patterns do not
%% match a float field at all, so such a lane would raise rather than compare
%% unequal.
nan_lanes_survive_a_round_trip(_Config) ->
    Bits = wasm_num:f32_to_bits({nan, 1, 16#123456}),
    Inf = wasm_num:f32_to_bits(infinity),
    V = <<Bits:32/little, Inf:32/little, 0:64>>,
    ?assertEqual({nan, 1, 16#123456}, wasm_simd:extract(f32x4_extract_lane, 0, V)),
    ?assertEqual(infinity, wasm_simd:extract(f32x4_extract_lane, 1, V)),
    Rebuilt = wasm_simd:replace(f32x4_replace_lane, 3, V, {nan, 0, 16#7FFFFF}),
    ?assertEqual({nan, 0, 16#7FFFFF},
                 wasm_simd:extract(f32x4_extract_lane, 3, Rebuilt)),
    ?assertEqual(infinity, wasm_simd:extract(f32x4_extract_lane, 1, Rebuilt)).

%% `i8x16.swizzle` takes its indices at run time, so an index of 16 or more is
%% possible and must yield zero. `i8x16.shuffle` cannot hit this: its indices
%% are immediates and validation has already rejected anything above 31.
swizzle_out_of_range_yields_zero(_Config) ->
    Src = list_to_binary(lists:seq(1, 16)),
    Idx = <<0:8, 15:8, 16:8, 255:8, 0:96>>,
    <<L0:8, L1:8, L2:8, L3:8, _/binary>> = wasm_simd:swizzle(Src, Idx),
    ?assertEqual(1, L0),
    ?assertEqual(16, L1),
    ?assertEqual(0, L2),
    ?assertEqual(0, L3).

%% `bitmask` gathers the sign bit of each lane, lane 0 in bit 0.
bitmask_gathers_sign_bits_lane_zero_first(_Config) ->
    %% Lanes 0 and 2 negative, lanes 1 and 3 not.
    V = <<16#FFFFFFFF:32/little, 0:32, 16#80000000:32/little, 1:32/little>>,
    ?assertEqual(2#0101, wasm_simd:unary(i32x4_bitmask, V)),
    ?assertEqual(0, wasm_simd:unary(i32x4_bitmask, <<0:128>>)),
    All = binary:copy(<<16#FF>>, 16),
    ?assertEqual(16#FFFF, wasm_simd:unary(i8x16_bitmask, All)).

%% Every mask a vector can give: a lane's top bit is set exactly where the mask
%% has a 1, and the rest of the lane is drawn at random. All 65,536 for i8x16,
%% and every mask of the other shapes.
bitmask_reads_every_sign_bit(_Config) ->
    _ = rand:seed(exsss, {7, 11, 13}),
    [begin
         Lanes = 128 div Bits,
         [?assertEqual({Op, M},
                       {Op, wasm_simd:unary(Op, signed_lanes(Bits, Lanes, M))})
          || M <- lists:seq(0, (1 bsl Lanes) - 1)]
     end || {Op, Bits} <- [{i8x16_bitmask, 8}, {i16x8_bitmask, 16},
                           {i32x4_bitmask, 32}, {i64x2_bitmask, 64}]],
    ok.

%% A lane is zero only when every byte of it is, so `all_true' looks at each
%% byte of each lane: a lane whose only set bit is in its top byte is not zero,
%% and one zero lane anywhere makes the answer 0.
all_true_looks_at_every_byte_of_every_lane(_Config) ->
    [begin
         Bytes = Bits div 8,
         Lanes = 128 div Bits,
         %% Every lane has exactly one byte set, the same one in each.
         [?assertEqual({Op, B, 1},
                       {Op, B, wasm_simd:unary(Op, binary:copy(
                                                     one_byte(Bytes, B),
                                                     Lanes))})
          || B <- lists:seq(0, Bytes - 1)],
         %% One lane zero, wherever it is.
         [?assertEqual({Op, K, 0},
                       {Op, K, wasm_simd:unary(
                                 Op, << <<(case J of K -> 0; _ -> 1 end):Bits>>
                                        || J <- lists:seq(0, Lanes - 1) >>)})
          || K <- lists:seq(0, Lanes - 1)],
         ?assertEqual(0, wasm_simd:unary(Op, <<0:128>>))
     end || {Op, Bits} <- [{i8x16_all_true, 8}, {i16x8_all_true, 16},
                           {i32x4_all_true, 32}, {i64x2_all_true, 64}]],
    ok.

%% Scanning 64 KiB with `i8x16.bitmask' and `i8x16.all_true', as a string
%% search does, allocates only the match of each vector, five words a call:
%% neither builds its lanes as a list, and neither goes through the match of
%% the vector as two 64-bit words that most other operations share. Building
%% the lanes cost 86 and 54 words a call. Fails on the parent.
%%
%% Measured on a node of its own: cover compiles `wasm_simd' here, and the
%% module must be the one built (`wasm_paged_memory_SUITE' says why).
a_scan_with_bitmask_and_all_true_allocates_only_its_match(_Config) ->
    {ok, Peer, _} = peer:start_link(#{connection => standard_io,
                                      args => ["-pa" | code:get_path()]}),
    try
        {Calls, Words} = peer:call(Peer, ?MODULE, scan_words, [], 60000),
        ct:log("~b words for ~b calls", [Words, Calls]),
        ?assert(Words =< 8 * Calls, {words, Words, calls, Calls})
    after
        peer:stop(Peer)
    end.

%% Run on the peer: what one scan of 64 KiB allocates, vector by vector.
scan_words() ->
    {module, wasm_simd} = code:ensure_loaded(wasm_simd),
    Vs = [binary:copy(V) || <<V:16/binary>> <= crypto:strong_rand_bytes(65536)],
    {2 * length(Vs), allocated(fun() -> scan(Vs, 0) end)}.

scan([], Acc) ->
    Acc;
scan([V | Vs], Acc) ->
    scan(Vs, Acc + wasm_simd:unary(i8x16_bitmask, V)
             + wasm_simd:unary(i8x16_all_true, V)).

%% A splat puts its value in every lane, wrapped to the lane: as one value
%% repeated, whatever its sign and width.
splat_fills_every_lane(_Config) ->
    [?assertEqual({Op, X, binary:copy(<<X:Bits/little>>, 128 div Bits)},
                  {Op, X, wasm_simd:splat(Op, X)})
     || {Op, Bits} <- [{i8x16_splat, 8}, {i16x8_splat, 16},
                       {i32x4_splat, 32}, {i64x2_splat, 64}],
        X <- [0, 1, -1, 255, 256, -129, 16#7FFFFFFF, -16#80000000,
              16#123456789ABCDEF0]],
    [begin
         V = wasm_simd:splat(Op, F),
         <<Lane:Bytes/binary, Rest/binary>> = V,
         ?assertEqual({Op, binary:copy(Lane, 16 div Bytes - 1)}, {Op, Rest}),
         ?assertEqual({Op, F}, {Op, wasm_simd:extract(Extract, 0, V)})
     end || {Op, Extract, Bytes} <- [{f32x4_splat, f32x4_extract_lane, 4},
                                     {f64x2_splat, f64x2_extract_lane, 8}],
            F <- [0.0, 1.5, -2.25]],
    ok.

%% Converting to an f32 lane rounds once, from the integer, rather than going
%% through f64. The single-rounding theorem does not cover integer conversion,
%% which is the same rule `wasm_num_SUITE` pins for the scalar instruction.
f32x4_lanes_round_once(_Config) ->
    %% 16777217 is 2^24 + 1, the smallest integer f32 cannot represent.
    V = <<16777217:32/little, 0:96>>,
    <<L0:32/little, _/binary>> = wasm_simd:unary(f32x4_convert_i32x4_s, V),
    ?assertEqual(16777216.0, wasm_num:f32_from_bits(L0)),
    %% Saturating truncation clamps rather than trapping, and NaN becomes zero.
    Nan = wasm_num:f32_to_bits({nan, 0, 16#400000}),
    Big = wasm_num:f32_to_bits(1.0e30),
    F = <<Nan:32/little, Big:32/little, 0:64>>,
    <<T0:32/little-signed, T1:32/little-signed, _/binary>> =
        wasm_simd:unary(i32x4_trunc_sat_f32x4_s, F),
    ?assertEqual(0, T0),
    ?assertEqual(2147483647, T1).

%%% ---------------------------------------------------------------- helpers ---

splat32(X) -> binary:copy(<<X:32/little>>, 4).

%% `Lanes' lanes of `Bits', each with its top bit set where `Mask' has a 1 and
%% the bits below drawn at random.
signed_lanes(Bits, Lanes, Mask) ->
    << <<(rand:uniform(1 bsl (Bits - 1)) - 1
          + case Mask band (1 bsl K) of 0 -> 0; _ -> 1 bsl (Bits - 1) end)
        :Bits/little>> || K <- lists:seq(0, Lanes - 1) >>.

%% A lane of `Bytes' whose only set byte is the `B'th, in memory order.
one_byte(Bytes, B) ->
    <<0:(B * 8), 1:8, 0:((Bytes - 1 - B) * 8)>>.

%% The heap words `F' allocates in a process of its own, from its collection
%% trace (`bench/paths/allocwords.erl' says why, and validates the method).
allocated(F) ->
    Parent = self(),
    Pid = spawn(fun() ->
                        receive go -> ok end,
                        erlang:garbage_collect(),
                        R = F(),
                        erlang:garbage_collect(),
                        Parent ! {done, self(), R}
                end),
    erlang:trace(Pid, true, [garbage_collection]),
    Pid ! go,
    receive {done, Pid, _} -> ok after 60000 -> error(no_answer) end,
    Ref = erlang:trace_delivered(Pid),
    receive {trace_delivered, Pid, Ref} -> ok end,
    [Open | Rest] = gc_ends([]),
    Live = fun(I) -> proplists:get_value(heap_size, I, 0)
                         + proplists:get_value(old_heap_size, I, 0)
           end,
    Last = case Rest of [] -> Open; _ -> lists:last(Rest) end,
    lists:sum([proplists:get_value(wordsize, I, 0) || I <- Rest])
        + Live(Last) - Live(Open).

gc_ends(Acc) ->
    receive
        {trace, _, K, I} when K =:= gc_minor_end; K =:= gc_major_end ->
            gc_ends([I | Acc]);
        {trace, _, _, _} -> gc_ends(Acc)
    after 0 -> lists:reverse(Acc)
    end.
