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
     a_descriptor_without_the_right_does_not_sync,
     a_directory_syncs,
     a_component_syncs_a_file_as_preview_1_does,
     a_component_syncs_a_directory,
     a_0_3_sync_is_the_same_sync,
     sync_open_flags_are_refused,
     sync_descriptor_flags_are_refused,
     a_long_stream_write_reaches_the_file_whole,
     fd_allocate_reserves_the_space,
     fd_advise_checks_the_descriptor].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, Bin} = file:read_file(
                  filename:join([code:lib_dir(wasm), "..", "..", "..", "..",
                                 "test", "fixtures", "component",
                                 "wasifs.component.wasm"])),
    [{wasifs, Bin} | Config].

end_per_suite(_Config) -> ok.

init_per_testcase(_Case, Config) ->
    Priv = ?config(priv_dir, Config),
    Dir = filename:join(Priv,
                        integer_to_list(erlang:unique_integer([positive]))),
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

%% A directory is synced, which is what makes a file created, renamed or
%% removed in it survive a power loss: the preopen and a directory opened
%% beneath it alike. The fallback cannot open a directory to sync it and says
%% `ENOTSUP' rather than succeeding. Both answered `ESUCCESS' and synced
%% nothing. A read-only preopen does not grant the right.
a_directory_syncs(Config) ->
    on_each_backend(
      fun() ->
          Want = case wasi_fs:backend() of
                     native -> ?ESUCCESS;
                     fallback -> ?ENOTSUP
                 end,
          I = p1(Config, write),
          Sub = open(I, ~"sub", ?OFLAGS_DIRECTORY, ?RIGHTS_DIR_WRITE, 0),
          [begin
               ?assertEqual({Want, [all]},
                            dir_synced(fun() -> call(I, ~"sync", [Fd]) end)),
               ?assertEqual({Want, [data]},
                            dir_synced(fun() -> call(I, ~"datasync", [Fd]) end))
           end || Fd <- [3, Sub]],
          ok = wasm:destroy(I),
          RO = p1(Config, read),
          ?assertEqual(?ENOTCAPABLE, call(RO, ~"sync", [3])),
          ok = wasm:destroy(RO)
      end).

%% `DSYNC', `RSYNC' and `SYNC' ask for every write to be durable as it is
%% made, and nothing here does that. They were recorded and reported back by
%% `fd_fdstat_get' while the writes went on as before, so the guest was told
%% it had synchronous writes. They are refused, at open and later, and the
%% file a refused open names is not created.
sync_open_flags_are_refused(Config) ->
    I = p1(Config, write),
    [begin
         ?assertEqual(?ENOTSUP, open_errno(I, ~"f", ?OFLAGS_CREAT, -1, Flag)),
         ?assertEqual(?ENOTSUP,
                      open_errno(I, ~"f", ?OFLAGS_CREAT, -1,
                                 Flag bor ?FDFLAGS_APPEND))
     end || Flag <- [?FDFLAGS_DSYNC, ?FDFLAGS_RSYNC, ?FDFLAGS_SYNC]],
    ?assertNot(filelib:is_file(filename:join(?config(dir, Config), "f"))),
    Fd = open(I, ~"f", ?OFLAGS_CREAT, -1, 0),
    [?assertEqual(?ENOTSUP, call(I, ~"set_flags", [Fd, Flag]))
     || Flag <- [?FDFLAGS_DSYNC, ?FDFLAGS_RSYNC, ?FDFLAGS_SYNC]],
    ?assertEqual(?ESUCCESS, call(I, ~"set_flags", [Fd, ?FDFLAGS_APPEND])),
    ?assertEqual(?FDFLAGS_APPEND, fdflags(I, Fd)),
    ok = wasm:destroy(I).

%% `fd_allocate' promises that a later write in the range cannot fail for
%% want of space, so the space is reserved. It grew the file with `ftruncate'
%% alone, which leaves a hole: the size said 1 MiB and the disk held none of
%% it. The file still grows to the end of the range and never shrinks, and a
%% range that is empty or past the largest offset is refused.
fd_allocate_reserves_the_space(Config) ->
    MiB = 1024 * 1024,
    on_each_backend(
      fun() ->
          Name = atom_to_binary(wasi_fs:backend()),
          Path = filename:join(?config(dir, Config),
                               atom_to_list(wasi_fs:backend())),
          I = p1(Config, write),
          Fd = open(I, Name, ?OFLAGS_CREAT, -1, 0),
          ?assertEqual(?ESUCCESS, call(I, ~"allocate", [Fd, 0, MiB])),
          ?assertEqual(MiB, filelib:file_size(Path)),
          ?assert(allocated(Path) >= MiB),
          ?assertEqual(?ESUCCESS, call(I, ~"allocate", [Fd, 10, 10])),
          ?assertEqual(MiB, filelib:file_size(Path)),
          ?assertEqual(?EINVAL, call(I, ~"allocate", [Fd, 0, 0])),
          ?assertEqual(?EFBIG, call(I, ~"allocate", [Fd, -1, 1])),
          ok = wasm:destroy(I)
      end).

%% `fd_advise' is advice and changes nothing, but a descriptor that is not
%% open is `EBADF', as for every other call. It answered `ESUCCESS' for any
%% number at all.
fd_advise_checks_the_descriptor(Config) ->
    I = p1(Config, write),
    Fd = open(I, ~"db", ?OFLAGS_CREAT, -1, 0),
    ?assertEqual(?ESUCCESS, call(I, ~"advise", [Fd, 0, 100, 0])),
    ?assertEqual(?EBADF, call(I, ~"advise", [Fd + 100, 0, 100, 0])),
    ?assertEqual(?ESUCCESS, call(I, ~"close", [Fd])),
    ?assertEqual(?EBADF, call(I, ~"advise", [Fd, 0, 100, 0])),
    ok = wasm:destroy(I).

%% The bytes of disk a file holds, which a sparse file does not.
allocated(Path) ->
    [Kb | _] = string:lexemes(os:cmd("du -k '" ++ Path ++ "'"), " \t"),
    list_to_integer(Kb) * 1024.

%%% -------------------------------------------------------- 0.2 and 0.3 ---

%% `sync' and `sync-data' make the durable sync preview 1 makes, each with its
%% own kind. Both made the plain `fsync(2)' of a stream flush, which on macOS
%% leaves the data in the drive's cache.
a_component_syncs_a_file_as_preview_1_does(Config) ->
    on_each_backend(
      fun() ->
          I = p2(Config),
          ?assertEqual({~"ok", [all]},
                       synced(fun() -> p2_sync_file(I, ~"db", false) end)),
          ?assertEqual({~"ok", [data]},
                       synced(fun() -> p2_sync_file(I, ~"db", true) end))
      end).

%% A directory descriptor is synced, the preopen and one opened beneath it.
%% It answered `ok' and synced nothing; the fallback says `unsupported'.
a_component_syncs_a_directory(Config) ->
    on_each_backend(
      fun() ->
          Want = case wasi_fs:backend() of
                     native -> ~"ok";
                     fallback -> ~"unsupported"
                 end,
          I = p2(Config),
          [begin
               ?assertEqual({Want, [all]},
                            dir_synced(fun() -> p2_sync_dir(I, D, false) end)),
               ?assertEqual({Want, [data]},
                            dir_synced(fun() -> p2_sync_dir(I, D, true) end))
           end || D <- [~"", ~"sub"]]
      end).

%% 0.3 serves the same descriptors through the 0.2 operations, so its `sync'
%% and `sync-data' are the same two calls, for a file and a directory.
a_0_3_sync_is_the_same_sync(Config) ->
    Imports = wasi_p3_filesystem:filesystem(#{preopen => ?config(dir, Config),
                                              writable => true}),
    Sync = p3_fun(Imports, ~"sync"),
    SyncData = p3_fun(Imports, ~"sync-data"),
    File = p3_file(Config, ~"db"),
    ?assertEqual({{ok, undefined}, [all]}, synced(fun() -> Sync([File]) end)),
    ?assertEqual({{ok, undefined}, [data]},
                 synced(fun() -> SyncData([File]) end)),
    Dir = p3_dir(Config),
    Want = case wasi_fs:backend() of
               native -> {ok, undefined};
               fallback -> {error, {~"unsupported", undefined}}
           end,
    ?assertEqual({Want, [all]}, dir_synced(fun() -> Sync([Dir]) end)).

%% `file-integrity-sync', `data-integrity-sync' and `requested-write-sync'
%% are refused with `unsupported', as wasmtime refuses them. They were
%% reported back by `get-flags' and did nothing. 0.3's `open-at' is the same
%% operation.
sync_descriptor_flags_are_refused(Config) ->
    I = p2(Config),
    [?assertEqual(~"unsupported", p2_open_with(I, ~"f", Bit))
     || Bit <- [1, 2, 4, 7]],
    ?assertNot(filelib:is_file(filename:join(?config(dir, Config), "f"))),
    %% `read' and `write', and nothing else.
    ?assertEqual(~"ok 3", p2_open_with(I, ~"f", 0)),
    Imports = wasi_p3_filesystem:filesystem(#{preopen => ?config(dir, Config),
                                              writable => true}),
    OpenAt = p3_fun(Imports, ~"open-at"),
    ?assertEqual({error, {~"unsupported", undefined}},
                 OpenAt([p3_dir(Config), [], ~"g", [~"create"],
                         [~"read", ~"write", ~"data-integrity-sync"]])).

%% One `blocking-write-and-flush' of 3 MiB to a file stream, at the start
%% and then at the end, and the file holds every byte of both. The native
%% backend writes at most 1 MiB per call, and the stream kept what one call
%% wrote and dropped the rest: the file held the first MiB and the guest was
%% told the write succeeded.
a_long_stream_write_reaches_the_file_whole(Config) ->
    on_each_backend(
      fun() ->
          I = p2(Config),
          A = crypto:strong_rand_bytes(3 * 1024 * 1024),
          B = crypto:strong_rand_bytes(3 * 1024 * 1024 + 7),
          File = filename:join(?config(dir, Config), "long"),
          ?assertEqual(~"ok", p2_stream_write(I, ~"long", A, false)),
          ?assertEqual(digest(A), digest(File)),
          ?assertEqual(~"ok", p2_stream_write(I, ~"long", B, true)),
          ?assertEqual(digest(<<A/binary, B/binary>>), digest(File))
      end).

%% The size and hash of some bytes or of a file, so a failure prints two
%% short terms rather than megabytes.
digest(Bytes) when is_binary(Bytes) ->
    {byte_size(Bytes), crypto:hash(sha256, Bytes)};
digest(File) ->
    {ok, Bytes} = file:read_file(File),
    digest(Bytes).

%%% ------------------------------------------------------------- helpers ---

%% The `wasifs' component over a writable mount of `Dir'.
p2(Config) ->
    Imports = maps:merge(
                wasi_preview2:filesystem(#{preopen => ?config(dir, Config),
                                           writable => true}),
                wasi_preview2:io()),
    {ok, I} = wasm_component:instantiate(?config(wasifs, Config), Imports),
    I.

p2_stream_write(I, Name, Data, Append) ->
    {ok, R} = wasm_component:call(I, ~"stream-write",
                                  {[string, {list, u8}, bool], string},
                                  [Name, Data, Append]),
    R.

p2_open_with(I, Name, Bits) ->
    {ok, R} = wasm_component:call(I, ~"open-with", {[string, u8], string},
                                  [Name, Bits]),
    R.

p2_sync_dir(I, Name, DataOnly) ->
    {ok, R} = wasm_component:call(I, ~"sync-dir", {[string, bool], string},
                                  [Name, DataOnly]),
    R.

p2_sync_file(I, Name, DataOnly) ->
    {ok, R} = wasm_component:call(I, ~"sync-file", {[string, bool], string},
                                  [Name, DataOnly]),
    R.

%% A 0.3 descriptor method, as the host serves it: it completes at once, so
%% its function is called here with the handles a guest would pass.
p3_fun(Imports, Method) ->
    {async_import, _Sig, Fun} =
        maps:get({~"wasi:filesystem/types@0.3",
                  <<"[method]descriptor.", Method/binary>>}, Imports),
    Fun.

p3_dir(Config) ->
    [{Dir, _} | _] = wasi_p2_filesystem:get_directories(
                       [{~"/", ?config(dir, Config), true}]),
    Dir.

%% A file opened for writing beneath the mount, as 0.3's `open-at' opens it.
p3_file(Config, Name) ->
    [{Dir, _} | _] = wasi_p2_filesystem:get_directories(
                       [{~"/", ?config(dir, Config), true}]),
    {ok, File} = wasi_p2_filesystem:open_at(Dir, [], Name, [~"create"],
                                            [~"read", ~"write"]),
    File.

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

%% The flags `fd_fdstat_get' reports for `Fd'.
fdflags(I, Fd) ->
    ?assertEqual(?ESUCCESS, call(I, ~"fdstat", [Fd])),
    {ok, <<_Type:8, 0:8, Flags:16/little>>} = wasm:read_memory(I, 64, 4),
    Flags.

write(I, Fd, Bytes) ->
    ok = wasm:write_memory(I, 4096, Bytes),
    call(I, ~"write", [Fd, 4096, byte_size(Bytes)]).

%% What `Fun' answered, and the kind of each `wasi_fs:sync/2' it made, in
%% order. A guest's host calls run in the process that calls the guest, so
%% tracing this process sees them.
synced(Fun) -> kinds({wasi_fs, sync}, Fun).

%% The same for `wasi_fs:sync_dir/2'.
dir_synced(Fun) -> kinds({wasi_fs, sync_dir}, Fun).

kinds(MF, Fun) ->
    {R, Calls} = traced(MF, Fun),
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
%% preopened, so an instance made inside `Fun' gets the one in force. Without
%% the NIF only the fallback runs, and the case's comment in the log says so.
on_each_backend(Fun) ->
    Available = wasi_file_nif:available(),
    Available orelse ct:comment("fallback only: the file NIF is not loaded"),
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
  (import "wasi_snapshot_preview1" "fd_allocate"
    (func $fd_allocate (param i32 i64 i64) (result i32)))
  (import "wasi_snapshot_preview1" "fd_advise"
    (func $fd_advise (param i32 i64 i64 i32) (result i32)))
  (import "wasi_snapshot_preview1" "fd_fdstat_get"
    (func $fd_fdstat_get (param i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "fd_fdstat_set_flags"
    (func $fd_fdstat_set_flags (param i32 i32) (result i32)))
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
    (call $fd_close (local.get $fd)))
  (func (export "allocate") (param $fd i32) (param $off i64) (param $len i64)
        (result i32)
    (call $fd_allocate (local.get $fd) (local.get $off) (local.get $len)))
  (func (export "advise") (param $fd i32) (param $off i64) (param $len i64)
        (param $advice i32) (result i32)
    (call $fd_advise (local.get $fd) (local.get $off) (local.get $len)
                     (local.get $advice)))
  (func (export "fdstat") (param $fd i32) (result i32)
    (call $fd_fdstat_get (local.get $fd) (i32.const 64)))
  (func (export "set_flags") (param $fd i32) (param $flags i32) (result i32)
    (call $fd_fdstat_set_flags (local.get $fd) (local.get $flags))))
""".
