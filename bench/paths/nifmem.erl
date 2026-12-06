-module(nifmem).
-moduledoc """
What one load or store costs through a NIF that owns the bytes, against the
`atomics` path generated code takes today.

A go or no-go for a NIF-backed linear memory, before any of it is wired. A NIF
call costs more than an `atomics` call, and a sub-word access on a word at or
past 2^59 costs more than either, because `atomics:get/2` answers a bignum
and the shift and the mask run on it. So each access is priced on words of
small integers and on words with their high bits set.

Build the library beside this module, then run in a fresh emulator:

    cc -O2 -fPIC -dynamiclib -undefined dynamic_lookup \\
        -I "$(erl -noshell -eval 'io:put_chars(code:root_dir())' -s init stop)/usr/include" \\
        -o bench/paths/nifmem.so bench/paths/nifmem.c        # Linux: -shared
    erlc -o bench/paths bench/paths/nifmem.erl
    erl -noshell -pa bench/paths -run nifmem main [CALLS]

CALLS is ten million unless given. Each arm runs five rounds, each in a fresh
process, and reports the fastest, in nanoseconds a call, with the empty loop's
round taken off.

The `atomics` arms are the shape `wasm_core` generates for a hit, written out:
one `get`, a shift and a mask for a load, and a read-modify-write for a store
narrower than the word. They leave out the bounds and cache tests around it,
which the NIF does in C, so they are a floor for the path they stand for.
""".
-export([main/1]).
-export([new/1, nop/2, ld32_raise/2, ld32_oob/2, ld32_relaxed/2, ld8_oob/2,
         st32_raise/3, st32_oob/3, st32_relaxed/3, st8_oob/3,
         ld8_u64/2, ld8_uint/2, ld16_u64/2, ld16_uint/2, ld32_u64/2, ld32_uint/2,
         ld8s_i64/2, ld8s_int/2, ld16s_i64/2, ld16s_int/2, ld32s_i64/2, ld32s_int/2,
         ld64s/2, st64/3, res/2, resaddr/2, ld64_2/3, ld64_2c/3, st64_2/5, add64/3]).
-nifs([new/1, nop/2, ld32_raise/2, ld32_oob/2, ld32_relaxed/2, ld8_oob/2,
       st32_raise/3, st32_oob/3, st32_relaxed/3, st8_oob/3,
       ld8_u64/2, ld8_uint/2, ld16_u64/2, ld16_uint/2, ld32_u64/2, ld32_uint/2,
       ld8s_i64/2, ld8s_int/2, ld16s_i64/2, ld16s_int/2, ld32s_i64/2, ld32s_int/2,
       ld64s/2, st64/3, res/2, resaddr/2, ld64_2/3, ld64_2c/3, st64_2/5, add64/3]).
%% Exported so the compiler knows nothing of the values they are called with:
%% known to be constants, the 25 would not be values at all.
-export([ld2_two_p/28, ld2_tuple_p/28, ld2_cons_p/28, st2_two_p/27, st2_one_p/27,
         rmw_two_p/27, rmw_one_p/27, join_fun/28, join_k/29, join_case/28]).
-on_load(init/0).

-define(WORDS, 1024).
-define(ROUNDS, 5).
-define(SMALL, 16#0000000100000002).
-define(HIGH, 16#FFEEDDCCBBAA9988).
%% 25 values a function holds across its calls, as a continuation of the
%% kernel's emulator does: they are passed on, so they are live.
-define(L, L1, L2, L3, L4, L5, L6, L7, L8, L9, L10, L11, L12, L13, L14, L15,
        L16, L17, L18, L19, L20, L21, L22, L23, L24, L25).
-define(L0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15,
        16, 17, 18, 19, 20, 21, 22, 23, 24, 25).
%% Two addresses 8 apart, the second never past the end.
-define(A1(N), ((N band (?WORDS - 2)) bsl 3)).

init() ->
    erlang:load_nif(filename:join(filename:dirname(code:which(?MODULE)), "nifmem"), 0).

new(_Bytes) -> erlang:nif_error(nif_not_loaded).
nop(_M, _Ea) -> erlang:nif_error(nif_not_loaded).
ld32_raise(_M, _Ea) -> erlang:nif_error(nif_not_loaded).
ld32_oob(_M, _Ea) -> erlang:nif_error(nif_not_loaded).
ld32_relaxed(_M, _Ea) -> erlang:nif_error(nif_not_loaded).
ld8_oob(_M, _Ea) -> erlang:nif_error(nif_not_loaded).
st32_raise(_M, _Ea, _V) -> erlang:nif_error(nif_not_loaded).
st32_oob(_M, _Ea, _V) -> erlang:nif_error(nif_not_loaded).
st32_relaxed(_M, _Ea, _V) -> erlang:nif_error(nif_not_loaded).
st8_oob(_M, _Ea, _V) -> erlang:nif_error(nif_not_loaded).
ld8_u64(_M, _Ea) -> erlang:nif_error(nif_not_loaded).
ld8_uint(_M, _Ea) -> erlang:nif_error(nif_not_loaded).
ld16_u64(_M, _Ea) -> erlang:nif_error(nif_not_loaded).
ld16_uint(_M, _Ea) -> erlang:nif_error(nif_not_loaded).
ld32_u64(_M, _Ea) -> erlang:nif_error(nif_not_loaded).
ld32_uint(_M, _Ea) -> erlang:nif_error(nif_not_loaded).
ld8s_i64(_M, _Ea) -> erlang:nif_error(nif_not_loaded).
ld8s_int(_M, _Ea) -> erlang:nif_error(nif_not_loaded).
ld16s_i64(_M, _Ea) -> erlang:nif_error(nif_not_loaded).
ld16s_int(_M, _Ea) -> erlang:nif_error(nif_not_loaded).
ld32s_i64(_M, _Ea) -> erlang:nif_error(nif_not_loaded).
ld32s_int(_M, _Ea) -> erlang:nif_error(nif_not_loaded).
ld64s(_M, _Ea) -> erlang:nif_error(nif_not_loaded).
st64(_M, _Ea, _V) -> erlang:nif_error(nif_not_loaded).
res(_M, _Ea) -> erlang:nif_error(nif_not_loaded).
resaddr(_M, _Ea) -> erlang:nif_error(nif_not_loaded).
ld64_2(_M, _Ea1, _Ea2) -> erlang:nif_error(nif_not_loaded).
ld64_2c(_M, _Ea1, _Ea2) -> erlang:nif_error(nif_not_loaded).
st64_2(_M, _Ea1, _V1, _Ea2, _V2) -> erlang:nif_error(nif_not_loaded).
add64(_M, _Ea, _D) -> erlang:nif_error(nif_not_loaded).

main([]) -> main(["10000000"]);
main([Calls]) ->
    N = list_to_integer(Calls),
    io:format("nifmem: ~b calls an arm, best of ~b rounds, OTP ~s, ~s~n",
              [N, ?ROUNDS, erlang:system_info(otp_release),
               erlang:system_info(system_architecture)]),
    io:format("load start ~s", [os:cmd("sysctl -n vm.loadavg 2>/dev/null || cat /proc/loadavg")]),
    Empty = best(fun() -> empty(N, 0) end, N),
    io:format("~-44s ~7.2f ns~n", ["the loop alone", Empty]),
    [begin
         Ns = best(fun() -> F(Setup(), N) end, N),
         io:format("~-44s ~7.2f ns   less the loop ~6.2f~n", [Name, Ns, Ns - Empty])
     end || {Name, Setup, F} <- arms()],
    io:format("load end ~s", [os:cmd("sysctl -n vm.loadavg 2>/dev/null || cat /proc/loadavg")]),
    halt(0).

%% The fastest round, in nanoseconds a call. Each round in a process of its own.
best(Run, N) ->
    lists:min([benchlib:in_process(
                 fun() ->
                         T0 = erlang:monotonic_time(nanosecond),
                         _ = Run(),
                         (erlang:monotonic_time(nanosecond) - T0) / N
                 end) || _ <- lists:seq(1, ?ROUNDS)]).

arms() ->
    Nif = fun(Word) -> fun() -> nif_memory(Word) end end,
    Atm = fun(Word) -> fun() -> atomics_memory(Word) end end,
    [{"NIF call that does nothing", Nif(?SMALL), fun nop_loop/2},
     {"atomics:get", Atm(?SMALL), fun get_loop/2},
     {"atomics:put", Atm(?SMALL), fun put_loop/2},
     %% A four-byte load.
     {"i32 load, atomics, small words", Atm(?SMALL), fun load32_atomics/2},
     {"i32 load, atomics, high-bit words", Atm(?HIGH), fun load32_atomics/2},
     {"i32 load, NIF, raises out of bounds", Nif(?HIGH), fun load32_raise/2},
     {"i32 load, NIF, answers oob, tested", Nif(?HIGH), fun load32_oob/2},
     {"i32 load, NIF, size read relaxed", Nif(?HIGH), fun load32_relaxed/2},
     %% A one-byte load, the access a packed word costs most.
     {"i8 load, atomics, small words", Atm(?SMALL), fun load8_atomics/2},
     {"i8 load, atomics, high-bit words", Atm(?HIGH), fun load8_atomics/2},
     {"i8 load, NIF, answers oob, tested", Nif(?HIGH), fun load8_oob/2},
     %% A four-byte store into the high half of a word.
     {"i32 store, atomics, small words", Atm(?SMALL), fun store32_small/2},
     {"i32 store, atomics, high-bit words", Atm(?HIGH), fun store32_high/2},
     {"i32 store, NIF, raises, unsigned only", Nif(?HIGH), fun store32_raise/2},
     {"i32 store, NIF, answers oob, either sign", Nif(?HIGH), fun store32_oob/2},
     {"i32 store, NIF, size read relaxed", Nif(?HIGH), fun store32_relaxed/2},
     %% A one-byte store.
     {"i8 store, atomics, small words", Atm(?SMALL), fun store8_atomics/2},
     {"i8 store, atomics, high-bit words", Atm(?HIGH), fun store8_atomics/2},
     {"i8 store, NIF, answers oob, either sign", Nif(?HIGH), fun store8_oob/2},
     %% The steps of an access, one more in each.
     {"NIF: the resource read", Nif(?SMALL), fun res_loop/2},
     {"NIF: resource, address, bounds", Nif(?SMALL), fun resaddr_loop/2},
     %% A narrow answer built by the 64-bit maker or the 32-bit one.
     {"i8 load u, enif_make_uint64", Nif(?HIGH), fun(M, N) -> l8_u64(M, N, 0) end},
     {"i8 load u, enif_make_uint", Nif(?HIGH), fun(M, N) -> l8_uint(M, N, 0) end},
     {"i16 load u, enif_make_uint64", Nif(?HIGH), fun(M, N) -> l16_u64(M, N, 0) end},
     {"i16 load u, enif_make_uint", Nif(?HIGH), fun(M, N) -> l16_uint(M, N, 0) end},
     {"i32 load u, enif_make_uint64", Nif(?HIGH), fun(M, N) -> l32_u64(M, N, 0) end},
     {"i32 load u, enif_make_uint", Nif(?HIGH), fun(M, N) -> l32_uint(M, N, 0) end},
     {"i8 load s, enif_make_int64", Nif(?HIGH), fun(M, N) -> l8s_i64(M, N, 0) end},
     {"i8 load s, enif_make_int", Nif(?HIGH), fun(M, N) -> l8s_int(M, N, 0) end},
     {"i16 load s, enif_make_int64", Nif(?HIGH), fun(M, N) -> l16s_i64(M, N, 0) end},
     {"i16 load s, enif_make_int", Nif(?HIGH), fun(M, N) -> l16s_int(M, N, 0) end},
     {"i32 load s, enif_make_int64", Nif(?HIGH), fun(M, N) -> l32s_i64(M, N, 0) end},
     {"i32 load s, enif_make_int", Nif(?HIGH), fun(M, N) -> l32s_int(M, N, 0) end},
     %% Two accesses an iteration, as two calls or as one, in a function that
     %% holds nothing else and in one with 25 more values live across the calls.
     {"2 x i64 load, two calls", Nif(?SMALL), fun(M, N) -> ld2_two(M, N, 0) end},
     {"2 x i64 load, one call, tuple", Nif(?SMALL), fun(M, N) -> ld2_tuple(M, N, 0) end},
     {"2 x i64 load, one call, cons", Nif(?SMALL), fun(M, N) -> ld2_cons(M, N, 0) end},
     {"2 x i64 load, two calls, 25 live", Nif(?SMALL), fun(M, N) -> ld2_two_p(M, N, 0, ?L0) end},
     {"2 x i64 load, one call, tuple, 25 live", Nif(?SMALL), fun(M, N) -> ld2_tuple_p(M, N, 0, ?L0) end},
     {"2 x i64 load, one call, cons, 25 live", Nif(?SMALL), fun(M, N) -> ld2_cons_p(M, N, 0, ?L0) end},
     {"2 x i64 load, bignums, two calls, 25 live", Nif(?HIGH), fun(M, N) -> ld2_two_p(M, N, 0, ?L0) end},
     {"2 x i64 load, bignums, one call, 25 live", Nif(?HIGH), fun(M, N) -> ld2_tuple_p(M, N, 0, ?L0) end},
     {"2 x i64 store, two calls", Nif(?SMALL), fun st2_two/2},
     {"2 x i64 store, one call", Nif(?SMALL), fun st2_one/2},
     {"2 x i64 store, two calls, 25 live", Nif(?SMALL), fun(M, N) -> st2_two_p(M, N, ?L0) end},
     {"2 x i64 store, one call, 25 live", Nif(?SMALL), fun(M, N) -> st2_one_p(M, N, ?L0) end},
     {"i64 load, add, store: two calls", Nif(?SMALL), fun rmw_two/2},
     {"i64 load, add, store: one call", Nif(?SMALL), fun rmw_one/2},
     {"i64 load, add, store: two calls, 25 live", Nif(?SMALL), fun(M, N) -> rmw_two_p(M, N, ?L0) end},
     {"i64 load, add, store: one call, 25 live", Nif(?SMALL), fun(M, N) -> rmw_one_p(M, N, ?L0) end},
     %% Two loads with a two-way choice between them: the code after the choice
     %% as a function both arms call, as a continuation is, or in line.
     {"join after an if: a function, 25 live", Nif(?SMALL), fun(M, N) -> join_fun(M, N, 0, ?L0) end},
     {"join after an if: a case, 25 live", Nif(?SMALL), fun(M, N) -> join_case(M, N, 0, ?L0) end},
     {"join after an if: a function", Nif(?SMALL), fun(M, N) -> join_fun0(M, N, 0) end},
     {"join after an if: a case", Nif(?SMALL), fun(M, N) -> join_case0(M, N, 0) end}].

%% 8 KiB of one word repeated, in each representation.
atomics_memory(Word) ->
    A = atomics:new(?WORDS, [{signed, false}]),
    [atomics:put(A, I, Word) || I <- lists:seq(1, ?WORDS)],
    A.

nif_memory(Word) ->
    M = new(?WORDS * 8),
    [begin
         ok = st32_oob(M, I * 8, Word band 16#FFFFFFFF),
         ok = st32_oob(M, I * 8 + 4, Word bsr 32)
     end || I <- lists:seq(0, ?WORDS - 1)],
    M.

%% Every loop reads its address from the counter and folds what it read into
%% the accumulator, so no call is dead and none is hoisted.
empty(0, Acc) -> Acc;
empty(N, Acc) -> empty(N - 1, Acc bxor (N band (?WORDS - 1))).

nop_loop(_M, 0) -> ok;
nop_loop(M, N) -> ok = nop(M, (N band (?WORDS - 1)) bsl 3), nop_loop(M, N - 1).

get_loop(A, N) -> get_loop(A, N, 0).
get_loop(_A, 0, Acc) -> Acc;
get_loop(A, N, Acc) ->
    get_loop(A, N - 1, Acc bxor (atomics:get(A, (N band (?WORDS - 1)) + 1) band 255)).

put_loop(_A, 0) -> ok;
put_loop(A, N) -> ok = atomics:put(A, (N band (?WORDS - 1)) + 1, N), put_loop(A, N - 1).

%% The high half of a word: `(Word bsr 32) band 16#FFFFFFFF'.
load32_atomics(A, N) -> load32_atomics(A, N, 0).
load32_atomics(_A, 0, Acc) -> Acc;
load32_atomics(A, N, Acc) ->
    V = (atomics:get(A, (N band (?WORDS - 1)) + 1) bsr 32) band 16#FFFFFFFF,
    load32_atomics(A, N - 1, Acc bxor V).

load32_raise(M, N) -> load32_raise(M, N, 0).
load32_raise(_M, 0, Acc) -> Acc;
load32_raise(M, N, Acc) ->
    load32_raise(M, N - 1, Acc bxor ld32_raise(M, ((N band (?WORDS - 1)) bsl 3) + 4)).

load32_oob(M, N) -> load32_oob(M, N, 0).
load32_oob(_M, 0, Acc) -> Acc;
load32_oob(M, N, Acc) ->
    case ld32_oob(M, ((N band (?WORDS - 1)) bsl 3) + 4) of
        V when is_integer(V) -> load32_oob(M, N - 1, Acc bxor V);
        _ -> erlang:error(out_of_bounds)
    end.

load32_relaxed(M, N) -> load32_relaxed(M, N, 0).
load32_relaxed(_M, 0, Acc) -> Acc;
load32_relaxed(M, N, Acc) ->
    case ld32_relaxed(M, ((N band (?WORDS - 1)) bsl 3) + 4) of
        V when is_integer(V) -> load32_relaxed(M, N - 1, Acc bxor V);
        _ -> erlang:error(out_of_bounds)
    end.

%% Byte 1 of a word: `(Word bsr 8) band 255'.
load8_atomics(A, N) -> load8_atomics(A, N, 0).
load8_atomics(_A, 0, Acc) -> Acc;
load8_atomics(A, N, Acc) ->
    V = (atomics:get(A, (N band (?WORDS - 1)) + 1) bsr 8) band 255,
    load8_atomics(A, N - 1, Acc bxor V).

load8_oob(M, N) -> load8_oob(M, N, 0).
load8_oob(_M, 0, Acc) -> Acc;
load8_oob(M, N, Acc) ->
    case ld8_oob(M, ((N band (?WORDS - 1)) bsl 3) + 1) of
        V when is_integer(V) -> load8_oob(M, N - 1, Acc bxor V);
        _ -> erlang:error(out_of_bounds)
    end.

%% The high half of a word replaced, as `wasm_core:splice_at/4' writes it: the
%% low half kept by a mask, the value shifted in. The small value is under
%% 2^27, so the word it leaves is still a small integer; the other is not.
store32_small(_A, 0) -> ok;
store32_small(A, N) ->
    Ix = (N band (?WORDS - 1)) + 1,
    Old = atomics:get(A, Ix),
    ok = atomics:put(A, Ix, (Old band 16#FFFFFFFF) bor ((N band 16#FFFFF) bsl 32)),
    store32_small(A, N - 1).

store32_high(_A, 0) -> ok;
store32_high(A, N) ->
    Ix = (N band (?WORDS - 1)) + 1,
    Old = atomics:get(A, Ix),
    V = (N band 16#FFFFF) bor 16#FFE00000,
    ok = atomics:put(A, Ix, (Old band 16#FFFFFFFF) bor (V bsl 32)),
    store32_high(A, N - 1).

store32_raise(_M, 0) -> ok;
store32_raise(M, N) ->
    ok = st32_raise(M, ((N band (?WORDS - 1)) bsl 3) + 4, (N band 16#FFFFF) bor 16#FFE00000),
    store32_raise(M, N - 1).

store32_oob(_M, 0) -> ok;
store32_oob(M, N) ->
    ok = st32_oob(M, ((N band (?WORDS - 1)) bsl 3) + 4, (N band 16#FFFFF) bor 16#FFE00000),
    store32_oob(M, N - 1).

store32_relaxed(_M, 0) -> ok;
store32_relaxed(M, N) ->
    ok = st32_relaxed(M, ((N band (?WORDS - 1)) bsl 3) + 4, (N band 16#FFFFF) bor 16#FFE00000),
    store32_relaxed(M, N - 1).

%% Byte 1 of a word replaced, the same way: the bits above shifted out and
%% back, the byte below masked, so no mask is a bignum literal.
store8_atomics(_A, 0) -> ok;
store8_atomics(A, N) ->
    Ix = (N band (?WORDS - 1)) + 1,
    Old = atomics:get(A, Ix),
    ok = atomics:put(A, Ix, ((Old bsr 16) bsl 16) bor (Old band 255)
                                bor ((N band 255) bsl 8)),
    store8_atomics(A, N - 1).

store8_oob(_M, 0) -> ok;
store8_oob(M, N) ->
    ok = st8_oob(M, ((N band (?WORDS - 1)) bsl 3) + 1, N band 255),
    store8_oob(M, N - 1).

%%% ------------------------------------------- the steps of one access ---

res_loop(_M, 0) -> ok;
res_loop(M, N) -> ok = res(M, (N band (?WORDS - 1)) bsl 3), res_loop(M, N - 1).

resaddr_loop(_M, 0) -> ok;
resaddr_loop(M, N) -> ok = resaddr(M, (N band (?WORDS - 1)) bsl 3), resaddr_loop(M, N - 1).

%%% --------------------------------------------------- narrow answers ---

%% One loop a NIF, so each calls its own directly.
-define(LOADER(Name, Nif),
        Name(_M, 0, Acc) -> Acc;
        Name(M, N, Acc) ->
            case Nif(M, ((N band (?WORDS - 1)) bsl 3) + 4) of
                V when is_integer(V) -> Name(M, N - 1, Acc bxor V);
                _ -> erlang:error(out_of_bounds)
            end).

?LOADER(l8_u64, ld8_u64).
?LOADER(l8_uint, ld8_uint).
?LOADER(l16_u64, ld16_u64).
?LOADER(l16_uint, ld16_uint).
?LOADER(l32_u64, ld32_u64).
?LOADER(l32_uint, ld32_uint).
?LOADER(l8s_i64, ld8s_i64).
?LOADER(l8s_int, ld8s_int).
?LOADER(l16s_i64, ld16s_i64).
?LOADER(l16s_int, ld16s_int).
?LOADER(l32s_i64, ld32s_i64).
?LOADER(l32s_int, ld32s_int).

%%% ------------------------------------------ two accesses, one call ---

%% The calls here are remote, as the calls generated code makes are.

ld2_two(_M, 0, Acc) -> Acc;
ld2_two(M, N, Acc) ->
    A = ?A1(N),
    case ?MODULE:ld64s(M, A) of
        V1 when is_integer(V1) ->
            case ?MODULE:ld64s(M, A + 8) of
                V2 when is_integer(V2) -> ld2_two(M, N - 1, Acc bxor V1 bxor V2);
                _ -> erlang:error(out_of_bounds)
            end;
        _ -> erlang:error(out_of_bounds)
    end.

ld2_tuple(_M, 0, Acc) -> Acc;
ld2_tuple(M, N, Acc) ->
    A = ?A1(N),
    case ?MODULE:ld64_2(M, A, A + 8) of
        {V1, V2} -> ld2_tuple(M, N - 1, Acc bxor V1 bxor V2);
        _ -> erlang:error(out_of_bounds)
    end.

ld2_cons(_M, 0, Acc) -> Acc;
ld2_cons(M, N, Acc) ->
    A = ?A1(N),
    case ?MODULE:ld64_2c(M, A, A + 8) of
        [V1 | V2] -> ld2_cons(M, N - 1, Acc bxor V1 bxor V2);
        _ -> erlang:error(out_of_bounds)
    end.

ld2_two_p(_M, 0, Acc, ?L) -> {Acc, ?L};
ld2_two_p(M, N, Acc, ?L) ->
    A = ?A1(N),
    case ?MODULE:ld64s(M, A) of
        V1 when is_integer(V1) ->
            case ?MODULE:ld64s(M, A + 8) of
                V2 when is_integer(V2) -> ld2_two_p(M, N - 1, Acc bxor V1 bxor V2, ?L);
                _ -> erlang:error(out_of_bounds)
            end;
        _ -> erlang:error(out_of_bounds)
    end.

ld2_tuple_p(_M, 0, Acc, ?L) -> {Acc, ?L};
ld2_tuple_p(M, N, Acc, ?L) ->
    A = ?A1(N),
    case ?MODULE:ld64_2(M, A, A + 8) of
        {V1, V2} -> ld2_tuple_p(M, N - 1, Acc bxor V1 bxor V2, ?L);
        _ -> erlang:error(out_of_bounds)
    end.

ld2_cons_p(_M, 0, Acc, ?L) -> {Acc, ?L};
ld2_cons_p(M, N, Acc, ?L) ->
    A = ?A1(N),
    case ?MODULE:ld64_2c(M, A, A + 8) of
        [V1 | V2] -> ld2_cons_p(M, N - 1, Acc bxor V1 bxor V2, ?L);
        _ -> erlang:error(out_of_bounds)
    end.

st2_two(_M, 0) -> ok;
st2_two(M, N) ->
    A = ?A1(N),
    ok = ?MODULE:st64(M, A, N),
    ok = ?MODULE:st64(M, A + 8, N + 1),
    st2_two(M, N - 1).

st2_one(_M, 0) -> ok;
st2_one(M, N) ->
    A = ?A1(N),
    ok = ?MODULE:st64_2(M, A, N, A + 8, N + 1),
    st2_one(M, N - 1).

st2_two_p(_M, 0, ?L) -> {?L};
st2_two_p(M, N, ?L) ->
    A = ?A1(N),
    ok = ?MODULE:st64(M, A, N),
    ok = ?MODULE:st64(M, A + 8, N + 1),
    st2_two_p(M, N - 1, ?L).

st2_one_p(_M, 0, ?L) -> {?L};
st2_one_p(M, N, ?L) ->
    A = ?A1(N),
    ok = ?MODULE:st64_2(M, A, N, A + 8, N + 1),
    st2_one_p(M, N - 1, ?L).

rmw_two(_M, 0) -> ok;
rmw_two(M, N) ->
    A = ?A1(N),
    case ?MODULE:ld64s(M, A) of
        V when is_integer(V) -> ok = ?MODULE:st64(M, A, V + 1), rmw_two(M, N - 1);
        _ -> erlang:error(out_of_bounds)
    end.

rmw_one(_M, 0) -> ok;
rmw_one(M, N) ->
    ok = ?MODULE:add64(M, ?A1(N), 1),
    rmw_one(M, N - 1).

rmw_two_p(_M, 0, ?L) -> {?L};
rmw_two_p(M, N, ?L) ->
    A = ?A1(N),
    case ?MODULE:ld64s(M, A) of
        V when is_integer(V) -> ok = ?MODULE:st64(M, A, V + 1), rmw_two_p(M, N - 1, ?L);
        _ -> erlang:error(out_of_bounds)
    end.

rmw_one_p(_M, 0, ?L) -> {?L};
rmw_one_p(M, N, ?L) ->
    ok = ?MODULE:add64(M, ?A1(N), 1),
    rmw_one_p(M, N - 1, ?L).

%%% -------------------------------------------------- the join of an if ---

%% What `wasm_core' makes of an `if' with code after it: each arm ends by
%% calling the continuation with everything live. The same as a `case' that
%% answers the one value the arms differ in.
join_fun(_M, 0, Acc, ?L) -> {Acc, ?L};
join_fun(M, N, Acc, ?L) ->
    case ?MODULE:ld64s(M, ?A1(N)) of
        V when is_integer(V) ->
            case N band 1 of
                0 -> join_k(M, N, Acc, ?L, V + 1);
                _ -> join_k(M, N, Acc, ?L, V - 1)
            end;
        _ -> erlang:error(out_of_bounds)
    end.

join_k(M, N, Acc, ?L, X) ->
    case ?MODULE:ld64s(M, ?A1(N) + 8) of
        V2 when is_integer(V2) -> join_fun(M, N - 1, Acc bxor X bxor V2, ?L);
        _ -> erlang:error(out_of_bounds)
    end.

join_case(_M, 0, Acc, ?L) -> {Acc, ?L};
join_case(M, N, Acc, ?L) ->
    case ?MODULE:ld64s(M, ?A1(N)) of
        V when is_integer(V) ->
            X = case N band 1 of
                    0 -> V + 1;
                    _ -> V - 1
                end,
            case ?MODULE:ld64s(M, ?A1(N) + 8) of
                V2 when is_integer(V2) -> join_case(M, N - 1, Acc bxor X bxor V2, ?L);
                _ -> erlang:error(out_of_bounds)
            end;
        _ -> erlang:error(out_of_bounds)
    end.

join_fun0(_M, 0, Acc) -> Acc;
join_fun0(M, N, Acc) ->
    case ?MODULE:ld64s(M, ?A1(N)) of
        V when is_integer(V) ->
            case N band 1 of
                0 -> join_k0(M, N, Acc, V + 1);
                _ -> join_k0(M, N, Acc, V - 1)
            end;
        _ -> erlang:error(out_of_bounds)
    end.

join_k0(M, N, Acc, X) ->
    case ?MODULE:ld64s(M, ?A1(N) + 8) of
        V2 when is_integer(V2) -> join_fun0(M, N - 1, Acc bxor X bxor V2);
        _ -> erlang:error(out_of_bounds)
    end.

join_case0(_M, 0, Acc) -> Acc;
join_case0(M, N, Acc) ->
    case ?MODULE:ld64s(M, ?A1(N)) of
        V when is_integer(V) ->
            X = case N band 1 of
                    0 -> V + 1;
                    _ -> V - 1
                end,
            case ?MODULE:ld64s(M, ?A1(N) + 8) of
                V2 when is_integer(V2) -> join_case0(M, N - 1, Acc bxor X bxor V2);
                _ -> erlang:error(out_of_bounds)
            end;
        _ -> erlang:error(out_of_bounds)
    end.
