#!/usr/bin/env escript
%% Measurement only. Preview 1 `fd_write' of one buffer, as
%% `raw/wasi-fs-io/wfs.escript''s W1, for the four measures of gates.md.
%%
%%   p2.escript DIR     scratch files go in DIR
%%
%% Prints one line of key=value: each number is the median of ten timed
%% rounds of 1,000 calls after three untimed, in nanoseconds a call. Run with
%% ERL_LIBS pointing at the tree under test.
-mode(compile).

-define(CREAT, 1).
-define(TRUNC, 8).
-define(CALLS, 1000).

main([Dir]) ->
    {ok, _} = application:ensure_all_started(wasm),
    logger:set_primary_config(level, error),
    true = wasi_file_nif:available(),
    true = wasm_mem_nif:available(),
    native = wasi_fs:backend(),
    Own = filename:join(Dir, "p2-" ++ os:getpid()),
    ok = filelib:ensure_path(Own),
    Ms = [{Name, write(Own, Size, Kind)}
          || {Name, Size, Kind} <- [{"w4d", 4096, words64},
                                    {"w4n", 4096, native},
                                    {"w64d", 65536, words64},
                                    {"w64n", 65536, native}]],
    io:format("~s~n", [lists:join(" ", [[K, "=", integer_to_list(V)]
                                         || {K, V} <- Ms])]),
    _ = file:del_dir_r(Own),
    halt().

%% One buffer of `Size' at 4096, written 1,000 times a round from the start
%% of the file.
write(Dir, Size, Kind) ->
    I = instance(Dir, Kind),
    ok = wasm:write_memory(I, 4096, crypto:strong_rand_bytes(Size)),
    Fd = open_p1(I, ~"w.bin", ?CREAT bor ?TRUNC, 0),
    ok = wasm:write_memory(I, 64, <<4096:32/little, Size:32/little>>),
    R = per_call(fun() -> ok = rewind(I, Fd) end,
                 fun() -> call(I, ~"writes", Fd, 1) end),
    ok = wasm:destroy(I),
    R.

per_call(Reset, Calls) ->
    Round = fun() ->
                    Reset(),
                    {T, ok} = timer:tc(Calls, nanosecond),
                    T div ?CALLS
            end,
    [Round() || _ <- lists:seq(1, 3)],
    median([Round() || _ <- lists:seq(1, 10)]).

median(L) -> lists:nth((length(L) + 1) div 2, lists:sort(L)).

instance(Dir, Kind) ->
    {ok, Parsed} = wasm_wat:module(module()),
    {ok, Mod} = wasm_validate:module(Parsed),
    Cfg = #{dirs => [{~"/data", Dir, write}], stdout => fun(_) -> ok end},
    Opts = case Kind of
               words64 -> #{};
               native -> #{memory_opts => #{0 => #{kind => native}}}
           end,
    {ok, I} = wasm:instantiate(Mod, wasi_preview1:imports(Cfg), Opts),
    I.

open_p1(I, Name, OFlags, FdFlags) ->
    ok = wasm:write_memory(I, 32, Name),
    Rights = 16#1FFFFFFF,
    {ok, [0]} = wasm:call(I, ~"open", [32, byte_size(Name), OFlags, Rights,
                                       FdFlags]),
    {ok, [Fd]} = wasm:call(I, ~"fd", []),
    Fd.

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
  (memory (export "memory") 2)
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
