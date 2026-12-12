#!/usr/bin/env escript
%% Measurement only. One run, in this emulator, of one family of gates.md.
%%
%%   wfs.escript stream DIR     DIR holds big.bin, 4 MiB
%%   wfs.escript dir DIR        DIR holds d500/, 500 files
%%   wfs.escript p1 DIR         DIR holds r.bin, 4 MiB; scratch files go in a
%%                              directory of the run's own beneath it
%%   wfs.escript setup DIR      make what the three need
%%
%% Prints one line of key=value: each number is the median of its timed
%% rounds, in microseconds (`_us') or nanoseconds a call (`_ns'), then the
%% proof counts. Run from a tree built with TEST defined.
-mode(compile).

-define(BIG, 4 * 1024 * 1024).
-define(CHUNK, 65536).

main(Args) ->
    try run(Args) of
        Fields ->
            io:format("~s ok=1~n",
                      [lists:join(" ", [io_lib:format("~s=~w", [K, V])
                                        || {K, V} <- Fields])]),
            halt(0)
    catch C:E:S ->
            io:format("ok=0 why=~0p~n", [{C, E, hd(S ++ [none])}]),
            halt(1)
    end.

run(["setup", Dir]) ->
    ok = filelib:ensure_path(filename:join(Dir, "d500")),
    ok = file:write_file(filename:join(Dir, "big.bin"),
                         crypto:strong_rand_bytes(?BIG)),
    ok = file:write_file(filename:join(Dir, "r.bin"),
                         crypto:strong_rand_bytes(?BIG)),
    [ok = file:write_file(filename:join([Dir, "d500",
                                         io_lib:format("f~3..0b.txt", [K])]),
                          <<"x">>) || K <- lists:seq(1, 500)],
    [{made, 1}];
run(["stream", Dir]) ->
    start(),
    lists:append([stream(B, Dir) || B <- [native, fallback]]);
run(["dir", Dir]) ->
    start(),
    D = filename:join(Dir, "d500"),
    on(native, fun() -> dir_native(D) end)
        ++ on(fallback, fun() -> dir_fallback(D) end);
run(["p1", Dir]) ->
    start(),
    Own = filename:join(Dir, "p1-" ++ os:getpid()),
    ok = filelib:ensure_path(Own),
    {ok, _} = file:copy(filename:join(Dir, "r.bin"),
                        filename:join(Own, "r.bin")),
    try
        on(native, fun() -> p1_native(Own) end)
            ++ on(fallback, fun() -> p1_fallback(Own) end)
    after
        _ = file:del_dir_r(Own)
    end.

%%% -------------------------------------------------------------- stream ---

stream(Backend, Dir) ->
    on(Backend,
       fun() ->
               Mount = mount(Dir),
               Round = fun() ->
                               File = open(Mount, ~"big.bin"),
                               T0 = now_us(),
                               {S, F} = wasi_p3_filesystem:read_via_stream(
                                          File, 0),
                               {ok, First} = wasm_async:host_read(S, ?CHUNK,
                                                                  60000),
                               T1 = now_us(),
                               ?BIG = drain(S, byte_size(First)),
                               T2 = now_us(),
                               {ok, {ok, undefined}} =
                                   wasm_async:host_future_await(F, 60000),
                               ok = drop_stream(S),
                               ok = drop(File),
                               {T1 - T0, T2 - T0}
                       end,
               [Round() || _ <- lists:seq(1, 3)],
               Rs = [Round() || _ <- lists:seq(1, 20)],
               File = open(Mount, ~"big.bin"),
               {{S, _}, S0} = preads(fun() ->
                                             wasi_p3_filesystem:read_via_stream(
                                               File, 0)
                                     end),
               {{ok, _}, Read} = preads(fun() ->
                                                wasm_async:host_read(S, 64,
                                                                     60000)
                                        end),
               {ok, Dropped} = preads(fun() -> drop_stream(S) end),
               ok = drop(File),
               B = atom_to_list(Backend),
               [{"st_" ++ B ++ "_us", median([T || {_, T} <- Rs])},
                {"ttfb_" ++ B ++ "_us", median([T || {T, _} <- Rs])},
                {"s0_" ++ B, S0}, {"sp_" ++ B, S0 + Read + Dropped}]
       end).

drain(S, N) ->
    case wasm_async:host_read(S, ?CHUNK, 60000) of
        {ok, B} -> drain(S, N + byte_size(B));
        eof -> N
    end.

drop_stream(S) ->
    {ok, []} = (wasm_async:builtin(stream_drop_readable, #{elem => u8}))(
                 #{}, [S]),
    ok.

%%% ----------------------------------------------------------------- dir ---

dir_native(D) ->
    Mount = mount(D),
    List = fun() -> {ok, Es} = wasi_p2_filesystem:dir_entries(Mount),
                    500 = length(Es)
           end,
    Stream = fun() ->
                     {S, F} = wasi_p3_filesystem:read_directory(Mount),
                     500 = length(drain_entries(S, [])),
                     {ok, {ok, undefined}} =
                         wasm_async:host_future_await(F, 60000),
                     ok = drop_stream(S)
             end,
    DN = timed(List, 5, 50),
    D3 = timed(Stream, 5, 50),
    {_, NStats} = stats(List),
    {_, SStats} = stats(Stream),
    [{"dn_us", DN}, {"d3_us", D3}, {"dn_stats", NStats}, {"d3_stats", SStats}].

dir_fallback(D) ->
    Mount = mount(D),
    List = fun() -> {ok, Es} = wasi_p2_filesystem:dir_entries(Mount),
                    500 = length(Es)
           end,
    DF = timed(List, 5, 50),
    {_, Stats} = stats(List),
    [{"df_us", DF}, {"df_stats", Stats}].

drain_entries(S, Acc) ->
    case wasm_async:host_read(S, 1000, 60000) of
        {ok, Es} -> drain_entries(S, Acc ++ Es);
        eof -> Acc
    end.

%%% ------------------------------------------------------------------ p1 ---

-define(APPEND, 1).
-define(CREAT, 1).
-define(TRUNC, 8).
-define(CALLS, 1000).

p1_native(Dir) ->
    I = instance(Dir),
    ok = wasm:write_memory(I, 4096, crypto:strong_rand_bytes(4096)),
    W = open_p1(I, ~"w.bin", ?CREAT bor ?TRUNC, 0),
    Writes = [begin
                  ok = iovecs(I, N),
                  {"w" ++ integer_to_list(N) ++ "_ns",
                   per_call(fun() -> ok = rewind(I, W) end,
                            fun() -> call(I, ~"writes", W, N) end)}
              end || N <- [1, 4, 16]],
    Rd = open_p1(I, ~"r.bin", 0, 0),
    ok = iovecs(I, 16),
    R16 = per_call(fun() -> ok = rewind(I, Rd) end,
                   fun() -> call(I, ~"reads", Rd, 16) end),
    A = append(I, Dir),
    Writes ++ [{"r16_ns", R16}, {"a_ns", A}].

p1_fallback(Dir) ->
    I = instance(Dir),
    ok = wasm:write_memory(I, 4096, crypto:strong_rand_bytes(4096)),
    [{"a_fallback_ns", append(I, Dir)}].

append(I, Dir) ->
    Path = filename:join(Dir, "a.log"),
    Fd = open_p1(I, ~"a.log", ?CREAT bor ?TRUNC, ?APPEND),
    ok = iovecs(I, 1),
    per_call(fun() -> ok = file:write_file(Path, <<>>) end,
             fun() -> call(I, ~"writes", Fd, 1) end).

%% 3 untimed, then the median of 10 timed rounds of `?CALLS' calls, in
%% nanoseconds a call; `Reset' runs before each, untimed.
per_call(Reset, Calls) ->
    Round = fun() ->
                    Reset(),
                    {T, ok} = timer:tc(Calls, nanosecond),
                    T div ?CALLS
            end,
    [Round() || _ <- lists:seq(1, 3)],
    median([Round() || _ <- lists:seq(1, 10)]).

instance(Dir) ->
    {ok, Parsed} = wasm_wat:module(module()),
    {ok, Mod} = wasm_validate:module(Parsed),
    Cfg = #{dirs => [{~"/data", Dir, write}], stdout => fun(_) -> ok end},
    {ok, I} = wasm:instantiate(Mod, wasi_preview1:imports(Cfg)),
    I.

open_p1(I, Name, OFlags, FdFlags) ->
    ok = wasm:write_memory(I, 32, Name),
    Rights = 16#1FFFFFFF,
    {ok, [0]} = wasm:call(I, ~"open", [32, byte_size(Name), OFlags, Rights,
                                       FdFlags]),
    {ok, [Fd]} = wasm:call(I, ~"fd", []),
    Fd.

%% `N' contiguous iovecs over the 4 KiB at 4096, at 64.
iovecs(I, N) ->
    L = 4096 div N,
    wasm:write_memory(I, 64, iolist_to_binary(
                               [<<(4096 + K * L):32/little, L:32/little>>
                                || K <- lists:seq(0, N - 1)])).

call(I, Op, Fd, N) ->
    {ok, [0]} = wasm:call(I, Op, [Fd, 64, N, ?CALLS]),
    ok.

rewind(I, Fd) ->
    {ok, [0]} = wasm:call(I, ~"rewind", [Fd]),
    ok.

module() -> ~"""
(module
  (import "wasi_snapshot_preview1" "path_open"
    (func $path_open (param i32 i32 i32 i32 i32 i64 i64 i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "fd_write"
    (func $fd_write (param i32 i32 i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "fd_read"
    (func $fd_read (param i32 i32 i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "fd_seek"
    (func $fd_seek (param i32 i64 i32 i32) (result i32)))
  (memory (export "memory") 1)
  (func (export "open") (param $p i32) (param $n i32) (param $oflags i32)
        (param $rights i64) (param $fdflags i32) (result i32)
    (call $path_open (i32.const 3) (i32.const 0) (local.get $p) (local.get $n)
                     (local.get $oflags) (local.get $rights) (local.get $rights)
                     (local.get $fdflags) (i32.const 24)))
  (func (export "fd") (result i32) (i32.load (i32.const 24)))
  (func (export "writes") (param $fd i32) (param $iovs i32) (param $n i32)
        (param $k i32) (result i32)
    (local $e i32)
    (block $out
      (loop $l
        (br_if $out (i32.eqz (local.get $k)))
        (local.set $e (call $fd_write (local.get $fd) (local.get $iovs)
                                      (local.get $n) (i32.const 28)))
        (br_if $out (local.get $e))
        (local.set $k (i32.sub (local.get $k) (i32.const 1)))
        (br $l)))
    (local.get $e))
  (func (export "reads") (param $fd i32) (param $iovs i32) (param $n i32)
        (param $k i32) (result i32)
    (local $e i32)
    (block $out
      (loop $l
        (br_if $out (i32.eqz (local.get $k)))
        (local.set $e (call $fd_read (local.get $fd) (local.get $iovs)
                                     (local.get $n) (i32.const 28)))
        (br_if $out (local.get $e))
        (local.set $k (i32.sub (local.get $k) (i32.const 1)))
        (br $l)))
    (local.get $e))
  (func (export "rewind") (param $fd i32) (result i32)
    (call $fd_seek (local.get $fd) (i64.const 0) (i32.const 0)
                   (i32.const 16))))
""".

%%% ------------------------------------------------------------- helpers ---

start() ->
    {ok, _} = application:ensure_all_started(wasm),
    logger:set_primary_config(level, error).

on(Backend, Fun) ->
    Available = wasi_file_nif:available(),
    true = Available,
    persistent_term:put({wasi_file_nif, available}, Backend =:= native),
    Backend = wasi_fs:backend(),
    try Fun()
    after persistent_term:put({wasi_file_nif, available}, Available)
    end.

mount(Dir) ->
    [{D, _} | _] = wasi_p2_filesystem:get_directories([{~"/", Dir, false}]),
    D.

open(Mount, Name) ->
    {ok, File} = wasi_p2_filesystem:open_at(Mount, [], Name, [], [~"read"]),
    File.

drop(File) ->
    _ = wasi_p2_filesystem:fs_drop(File),
    ok.

timed(Fun, Warm, N) ->
    [Fun() || _ <- lists:seq(1, Warm)],
    median([element(1, timer:tc(Fun)) || _ <- lists:seq(1, N)]).

median(L) ->
    S = lists:sort(L),
    lists:nth((length(S) + 1) div 2, S).

now_us() -> erlang:monotonic_time(microsecond).

preads(Fun) -> counted({wasi_fs, pread, 3}, Fun).

stats(Fun) -> counted({wasi_fs, stat, 3}, Fun).

counted(MFA, Fun) ->
    {module, _} = code:ensure_loaded(element(1, MFA)),
    1 = erlang:trace_pattern(MFA, true, [call_count]),
    _ = erlang:trace_pattern(MFA, restart, [call_count]),
    try Fun() of
        R ->
            {call_count, N} = erlang:trace_info(MFA, call_count),
            {R, N}
    after
        _ = erlang:trace_pattern(MFA, false, [call_count])
    end.
