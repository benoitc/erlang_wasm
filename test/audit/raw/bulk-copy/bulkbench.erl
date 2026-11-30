-module(bulkbench).
%% The bulk copy arms: host copies through `wasm:read_memory/3' and
%% `wasm:write_memory/3', and `memory.copy' and `memory.fill' in compiled
%% code, each through the call a user makes. One launch measures every arm on
%% the build it runs on and prints one term: for each arm the nanoseconds per
%% operation, the lowest of ?ROUNDS rounds, each round in a fresh process with
%% a fresh instance. Every round checks what the arm did against a binary
%% model, and a launch with a failed check, or whose guest arms did not run
%% compiled, exits 1.
%%
%% The memory holds bytes that do not repeat, so most words are at or above
%% 2^59 and are bignums, the case a database page of text or hashes is in.
%%
%%   erlc -o DIR test/audit/raw/bulk-copy/bulkbench.erl
%%   erl -noshell -pa TREE/_build/default/lib/*/ebin -pa DIR \
%%       -run bulkbench main TAG
%%
%% `main TAG check' runs every arm once, one round, and prints no time: it
%% says whether the arms work on a build, without measuring it.
-export([main/1]).

-define(ROUNDS, 5).
-define(HOST_ITER, 2000).
-define(GUEST_ITER, 400).
-define(PAGE, 65536).

-define(WAT, ~"(module (memory (export \"m\") 4)
  (func (export \"copy\") (param $d i32) (param $s i32) (param $n i32)
                          (param $k i32)
    (loop $l
      (memory.copy (local.get $d) (local.get $s) (local.get $n))
      (local.set $k (i32.sub (local.get $k) (i32.const 1)))
      (br_if $l (local.get $k))))
  (func (export \"fill\") (param $d i32) (param $b i32) (param $n i32)
                          (param $k i32)
    (loop $l
      (memory.fill (local.get $d) (local.get $b) (local.get $n))
      (local.set $k (i32.sub (local.get $k) (i32.const 1)))
      (br_if $l (local.get $k)))))").

%% {Name, Kind, Args}. The redb shapes come from a census of the redb guest's
%% bulk operations: a get copies a 1000-byte value to an odd address and the
%% host reads a 1001-byte response; a commit makes short copies between
%% ranges aligned differently and fills odd ranges with zeros.
arms() ->
    [{read_4k, read, {0, 4096}},
     {read_64, read, {0, 64}},
     {read_1001, read, {8, 1001}},
     {write_4k, write, {0, 4096}},
     {write_64, write, {0, 64}},
     {copy_4k_aligned, copy, {?PAGE, 0, 4096}},
     {copy_4k_misaligned, copy, {?PAGE + 1, 0, 4096}},
     {copy_1000_misaligned, copy, {?PAGE + 1, 8, 1000}},
     {copy_22_misaligned, copy, {?PAGE + 1, 2, 22}},
     {fill_4k, fill, {0, 0, 4096}},
     {fill_127_odd, fill, {1, 0, 127}}].

main([Tag]) ->
    main([Tag, "time"]);
main([Tag, Mode]) ->
    L0 = load(),
    {ok, _} = application:ensure_all_started(wasm),
    {Rounds, Iter} = case Mode of
                         "time" -> {?ROUNDS, 1};
                         "check" -> {1, 0}
                     end,
    persistent_term:put(bulkbench_iter, Iter),
    R = try run(Rounds)
        catch C:E:S -> #{failed => {C, E, S}}
        end,
    io:format("~p.~n", [R#{tag => Tag, load_start => L0, load_end => load(),
                           memory_beam => beam_md5()}]),
    halt(case R of #{failed := _} -> 1; _ -> 0 end).

%% The 5-minute load average: `sysctl' prints `{ 1min 5min 15min }'.
load() ->
    [_, L | _] = string:lexemes(os:cmd("sysctl -n vm.loadavg"), " {}"),
    list_to_float(L).

beam_md5() ->
    {wasm_memory, Bin, _} = code:get_object_code(wasm_memory),
    binary:encode_hex(erlang:md5(Bin)).

run(Rounds) ->
    {ok, M} = wasm:compile({wat, ?WAT}),
    Opts = #{compile => true, compile_after => 1, compile_force => true,
             fuel => infinity},
    ok = warm(M, Opts),
    Ns = maps:from_list(
           [{Name, lists:min([round_ns(M, Opts, Kind, Args)
                              || _ <- lists:seq(1, Rounds)])}
            || {Name, Kind, Args} <- arms()]),
    case persistent_term:get(bulkbench_iter) of
        1 -> #{ns_per_op => Ns, counts => wasm_jit:counts()};
        0 -> #{checked => [Name || {Name, _, _} <- arms()],
               counts => wasm_jit:counts()}
    end.

%% Iterations of an arm: as defined, or one in a check.
iter(N) ->
    case persistent_term:get(bulkbench_iter) of
        1 -> N;
        0 -> 1
    end.

%% Compile the module once, so every round's instance adopts the code.
warm(M, Opts) ->
    in_process(fun() ->
        {ok, I} = wasm:instantiate(M, #{}, Opts),
        {ok, []} = wasm:call(I, ~"copy", [8, 0, 8, 1], Opts),
        {ok, []} = wasm:call(I, ~"fill", [0, 0, 8, 1], Opts),
        ok = wasm_jit:await(I, 120_000),
        ok = wasm:destroy(I)
    end).

round_ns(M, Opts, Kind, Args) ->
    in_process(fun() ->
        {ok, I} = wasm:instantiate(M, #{}, Opts),
        Model = noise(4 * ?PAGE),
        ok = wasm:write_memory(I, 0, Model),
        E0 = maps:get(entered, wasm_jit:counts()),
        {Ns, Want} = timed(I, Opts, Kind, Args, Model),
        ok = compiled(Kind, E0),
        {ok, Got} = wasm:read_memory(I, 0, 4 * ?PAGE),
        Got =:= Want orelse erlang:error({wrong_memory, Kind, Args}),
        ok = wasm:destroy(I),
        Ns
    end).

timed(I, _Opts, read, {A, L}, Model) ->
    Want = binary:part(Model, A, L),
    K = iter(?HOST_ITER),
    T = time(fun() -> reads(I, A, L, Want, K) end),
    {T / K, Model};
timed(I, _Opts, write, {A, L}, Model) ->
    Bin = binary:part(noise(4 * ?PAGE + 4096), 4 * ?PAGE, L),
    K = iter(?HOST_ITER),
    T = time(fun() -> writes(I, A, Bin, K) end),
    {T / K, put_bytes(Model, A, Bin)};
timed(I, Opts, copy, {D, S, L}, Model) ->
    K = iter(?GUEST_ITER),
    T = time(fun() -> wasm:call(I, ~"copy", [D, S, L, K], Opts) end),
    {T / K, put_bytes(Model, D, binary:part(Model, S, L))};
timed(I, Opts, fill, {D, B, L}, Model) ->
    K = iter(?GUEST_ITER),
    T = time(fun() -> wasm:call(I, ~"fill", [D, B, L, K], Opts) end),
    {T / K, put_bytes(Model, D, binary:copy(<<B>>, L))}.

reads(_I, _A, _L, _Want, 0) -> ok;
reads(I, A, L, Want, K) ->
    {ok, Want} = wasm:read_memory(I, A, L),
    reads(I, A, L, Want, K - 1).

writes(_I, _A, _Bin, 0) -> ok;
writes(I, A, Bin, K) ->
    ok = wasm:write_memory(I, A, Bin),
    writes(I, A, Bin, K - 1).

%% The guest arms must have run generated code.
compiled(Kind, E0) when Kind =:= copy; Kind =:= fill ->
    case maps:get(entered, wasm_jit:counts()) of
        E when E > E0 -> ok;
        _ -> erlang:error({not_compiled, Kind})
    end;
compiled(_Kind, _E0) ->
    ok.

time(F) ->
    T0 = erlang:monotonic_time(),
    ok = case F() of {ok, []} -> ok; Ok -> Ok end,
    T1 = erlang:monotonic_time(),
    erlang:convert_time_unit(T1 - T0, native, nanosecond).

put_bytes(Model, Addr, Bin) ->
    Len = byte_size(Bin),
    <<Pre:Addr/binary, _:Len/binary, Post/binary>> = Model,
    <<Pre/binary, Bin/binary, Post/binary>>.

%% Bytes from a multiplicative hash of their position, as the suites use.
noise(N) ->
    << <<(((I * 2654435761) bsr 16) band 255)>> || I <- lists:seq(0, N - 1) >>.

in_process(F) ->
    Self = self(),
    Ref = make_ref(),
    {_, Mon} = spawn_monitor(fun() -> Self ! {Ref, F()} end),
    receive
        {Ref, R} -> erlang:demonitor(Mon, [flush]), R;
        {'DOWN', Mon, _, _, Why} -> erlang:error({round_died, Why})
    end.
