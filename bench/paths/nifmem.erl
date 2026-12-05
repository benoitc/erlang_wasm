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
         st32_raise/3, st32_oob/3, st32_relaxed/3, st8_oob/3]).
-nifs([new/1, nop/2, ld32_raise/2, ld32_oob/2, ld32_relaxed/2, ld8_oob/2,
       st32_raise/3, st32_oob/3, st32_relaxed/3, st8_oob/3]).
-on_load(init/0).

-define(WORDS, 1024).
-define(ROUNDS, 5).
-define(SMALL, 16#0000000100000002).
-define(HIGH, 16#FFEEDDCCBBAA9988).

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
     {"i8 store, NIF, answers oob, either sign", Nif(?HIGH), fun store8_oob/2}].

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
