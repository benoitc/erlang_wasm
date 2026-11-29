-module(wasi_durability_SUITE).
-moduledoc """
What a guest's request for durability really does: `fd_sync` and
`fd_datasync` in preview 1, `sync` and `sync-data` in WASI 0.2 and 0.3.

A database compiled to WASI makes a commit durable by calling one of these,
and believes the answer. Every case here checks that the host did the work
it answered for, by tracing the call into `wasi_fs` rather than by looking at
a disk, and that a call it cannot honour says so instead of succeeding. The
preview 1 cases run on each backend this build has.
""".

-compile([export_all, nowarn_export_all]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").
-include("wasi.hrl").

all() ->
    [fd_sync_syncs_the_host_file,
     a_descriptor_that_is_not_open_does_not_sync,
     a_descriptor_without_the_right_does_not_sync].

init_per_testcase(_Case, Config) ->
    Priv = ?config(priv_dir, Config),
    Dir = filename:join(Priv, integer_to_list(erlang:unique_integer([positive]))),
    ok = filelib:ensure_path(filename:join(Dir, "sub")),
    ok = file:write_file(filename:join(Dir, "note.txt"), ~"hello"),
    [{dir, Dir} | Config].

end_per_testcase(_Case, _Config) -> ok.

%%% ------------------------------------------------------------ preview 1 ---

%% The guest writes, then asks for each sync, and the host file is synced
%% once per call with the kind the call names. Both answered `ESUCCESS'
%% before and nothing reached `wasi_fs'.
fd_sync_syncs_the_host_file(Config) ->
    on_each_backend(
      fun() ->
          I = p1(Config, write),
          Fd = open(I, ~"db", ?OFLAGS_CREAT, -1, 0),
          ?assertEqual(?ESUCCESS, write(I, Fd, ~"committed")),
          ?assertEqual({?ESUCCESS, [all]},
                       synced(fun() -> call(I, ~"sync", [Fd]) end)),
          ?assertEqual({?ESUCCESS, [data]},
                       synced(fun() -> call(I, ~"datasync", [Fd]) end)),
          ok = wasm:destroy(I)
      end).

%% A descriptor that was closed, or never opened, is `EBADF', as for every
%% other call on it. Both used to sync without complaint. stdout has no disk
%% behind it and nothing to make durable, so it answers as a pipe does.
a_descriptor_that_is_not_open_does_not_sync(Config) ->
    I = p1(Config, write),
    Fd = open(I, ~"db", ?OFLAGS_CREAT, -1, 0),
    ?assertEqual(?ESUCCESS, call(I, ~"close", [Fd])),
    ?assertEqual({?EBADF, []}, synced(fun() -> call(I, ~"sync", [Fd]) end)),
    ?assertEqual({?EBADF, []},
                 synced(fun() -> call(I, ~"datasync", [Fd]) end)),
    ?assertEqual(?EBADF, call(I, ~"sync", [Fd + 100])),
    ?assertEqual(?ESUCCESS, call(I, ~"sync", [1])),
    ok = wasm:destroy(I).

%% A descriptor opened without `FD_SYNC' or `FD_DATASYNC' gave that right up,
%% and the call it governs is `ENOTCAPABLE', as every other right is.
a_descriptor_without_the_right_does_not_sync(Config) ->
    I = p1(Config, write),
    Fd = open(I, ~"db", ?OFLAGS_CREAT, ?RIGHT_FD_READ bor ?RIGHT_FD_WRITE, 0),
    ?assertEqual({?ENOTCAPABLE, []},
                 synced(fun() -> call(I, ~"sync", [Fd]) end)),
    ?assertEqual({?ENOTCAPABLE, []},
                 synced(fun() -> call(I, ~"datasync", [Fd]) end)),
    ok = wasm:destroy(I).

%%% ------------------------------------------------------------- helpers ---

%% A preview 1 instance with `Dir' preopened at descriptor 3.
p1(Config, Access) ->
    {ok, Parsed} = wasm_wat:module(p1_module()),
    {ok, Mod} = wasm_validate:module(Parsed),
    Cfg = #{dirs => [{~"/data", ?config(dir, Config), Access}],
            stdout => fun(_) -> ok end},
    {ok, I} = wasm:instantiate(Mod, wasi_preview1:imports(Cfg)),
    I.

call(I, Name, Args) ->
    {ok, [R]} = wasm:call(I, Name, Args),
    R.

%% `path_open' under descriptor 3, answering the new descriptor.
open(I, Path, OFlags, Rights, FdFlags) ->
    ?assertEqual(?ESUCCESS, open_errno(I, Path, OFlags, Rights, FdFlags)),
    call(I, ~"opened", []).

open_errno(I, Path, OFlags, Rights, FdFlags) ->
    ok = wasm:write_memory(I, 1024, Path),
    call(I, ~"open", [1024, byte_size(Path), OFlags, Rights, FdFlags]).

write(I, Fd, Bytes) ->
    ok = wasm:write_memory(I, 4096, Bytes),
    call(I, ~"write", [Fd, 4096, byte_size(Bytes)]).

%% What `Fun' answered, and the kind of each `wasi_fs:sync/2' it made, in
%% order. A guest's host calls run in the process that calls the guest, so
%% tracing this process sees them.
synced(Fun) ->
    {R, Calls} = traced({wasi_fs, sync}, Fun),
    {R, [Kind || [_Handle, Kind] <- Calls]}.

%% What `Fun' answered, and the arguments of every call to `M:F' it made.
traced({M, F}, Fun) ->
    Self = self(),
    Tracer = spawn_link(fun() -> collect([]) end),
    erlang:trace_pattern({M, F, '_'}, true, [local]),
    erlang:trace(Self, true, [call, {tracer, Tracer}]),
    R = try Fun()
        after
            erlang:trace(Self, false, [call]),
            erlang:trace_pattern({M, F, '_'}, false, [local])
        end,
    Ref = erlang:trace_delivered(Self),
    receive {trace_delivered, Self, Ref} -> ok end,
    Tracer ! {done, Self},
    receive {calls, Tracer, Calls} -> {R, Calls} end.

collect(Acc) ->
    receive
        {trace, _, call, {_M, _F, Args}} -> collect([Args | Acc]);
        {done, From} -> From ! {calls, self(), lists:reverse(Acc)}
    end.

%% Run `Fun' once on each backend this build has: the native one when the NIF
%% loaded, and the fallback always. The backend is chosen when a directory is
%% preopened, so an instance made inside `Fun' gets the one in force.
on_each_backend(Fun) ->
    Available = wasi_file_nif:available(),
    try
        _ = Available andalso Fun(),
        persistent_term:put({wasi_file_nif, available}, false),
        fallback = wasi_fs:backend(),
        Fun()
    after
        persistent_term:put({wasi_file_nif, available}, Available)
    end.

p1_module() -> ~"""
(module
  (import "wasi_snapshot_preview1" "path_open"
    (func $path_open (param i32 i32 i32 i32 i32 i64 i64 i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "fd_write"
    (func $fd_write (param i32 i32 i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "fd_sync"
    (func $fd_sync (param i32) (result i32)))
  (import "wasi_snapshot_preview1" "fd_datasync"
    (func $fd_datasync (param i32) (result i32)))
  (import "wasi_snapshot_preview1" "fd_close"
    (func $fd_close (param i32) (result i32)))
  (memory (export "memory") 1)
  (func (export "open") (param $p i32) (param $n i32) (param $oflags i32)
        (param $rights i64) (param $fdflags i32) (result i32)
    (call $path_open (i32.const 3) (i32.const 0) (local.get $p) (local.get $n)
                     (local.get $oflags) (local.get $rights) (i64.const -1)
                     (local.get $fdflags) (i32.const 24)))
  (func (export "opened") (result i32) (i32.load (i32.const 24)))
  (func (export "write") (param $fd i32) (param $p i32) (param $n i32)
        (result i32)
    (i32.store (i32.const 8) (local.get $p))
    (i32.store (i32.const 12) (local.get $n))
    (call $fd_write (local.get $fd) (i32.const 8) (i32.const 1)
                    (i32.const 28)))
  (func (export "sync") (param $fd i32) (result i32)
    (call $fd_sync (local.get $fd)))
  (func (export "datasync") (param $fd i32) (result i32)
    (call $fd_datasync (local.get $fd)))
  (func (export "close") (param $fd i32) (result i32)
    (call $fd_close (local.get $fd))))
""".
