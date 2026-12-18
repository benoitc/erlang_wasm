-module(wasi_fs).
-moduledoc """
File access for WASI, over whichever backend is available.

Call `backend/0` if you need to know which one you got, because the weaker one
carries a documented race. There are two implementations of the same six
operations:

- **native**, via `wasi_file_nif`, which walks each path component with
  `openat(..., O_NOFOLLOW)` so a name is never resolved twice and no symlink is
  ever followed. This closes the time-of-check-to-time-of-use window.
- **fallback**, via `file` plus `wasi_path`, which refuses every escape it can
  detect lexically and through `filelib:safe_relative_path/2`, but resolves the
  path and opens it as two separate steps.

The backend is chosen once, at open time, and recorded in the handle, so a
descriptor is always used with the backend that produced it.

A native handle is safe to share between processes. Each one carries its own
lock, so a close cannot land between another operation testing the descriptor
and using it; without that, closing while a read was in flight returned the
descriptor number to the kernel, the next open anywhere in the VM was handed it
back, and the read in flight read whatever that now was.

You do not choose between them. `wasi_preview1` asks for a path beneath a
preopen and gets a handle back; which mechanism enforced the boundary is this
module's business.
## Where things are

| you want | look at |
| --- | --- |
| opening a path below a preopen | `open/3`, `preopen/1` |
| reading and writing at an offset | `pread/3`, `pwrite/3`, `pwrite_all/3` |
| reserving space in a file | `allocate/3` |
| making a file or a directory durable | `sync/2`, `sync_dir/2`; `sync/1` is a stream flush |
| the stat shapes, by path and by descriptor | `stat/2`, `stat/3`, `stat_fd/1` |
| opening a directory below a preopen, and sharing a handle | `open_dir_at/2`, `dup/1` |
| appending | `append/2` |
| reading a directory | `list_dir/2`, `list/1`, `list_types/1`, `readdir/3` |
| the other path operations | `mkdir/2`, `unlink/2`, `rmdir/2`, `symlink/3`, `rename/4`, `link/4` |
| which backend a build got | `backend/0` |

**Rights are not here.** `wasi_preview1` owns the descriptor table and the
rights mask; this module owns the two backends and the lock that makes a native
handle safe to share. The path sandbox is `wasi_path`, and a descriptor with
the right to read may still be refused a path that escapes its preopen.
""".

-export([open/3, pread/3, pwrite/3, pwrite_all/3, append/2, size/1, stat_fd/1,
         close/1,
         list_dir/2, backend/0]).
-export([truncate/2, allocate/3, sync/1, sync/2, sync_dir/2, preopen/1,
         forget/1, list/1, readdir/3]).
-export([open_dir_at/2, dup/1, list_types/1]).
-export([mkdir/2, unlink/2, rmdir/2, symlink/3, readlink/2, stat/2,
         set_times/4, set_times/5, set_times_fd/3,
         stat/3, rename/4, link/4]).

-include("wasi.hrl").
-include_lib("kernel/include/file.hrl").

%% What `wasi_file_nif:fsync/2' is asked to make durable, as the NIF numbers
%% them: a plain `fsync(2)', the data, or the data and the metadata.
-define(SYNC_PLAIN, 0).
-define(SYNC_DATA, 1).
-define(SYNC_ALL, 2).

%% The largest offset a file can have: `off_t' is signed 64 bits.
-define(MAX_OFFSET, 16#7FFFFFFFFFFFFFFF).

-doc "An open file, tagged with the backend that opened it.".
%% The fallback carries the path it was opened from as well as the device.
%% Erlang has no `fstat', so answering `fd_filestat_get' on that backend means
%% stating the name again; the native handle needs no path because it has the
%% descriptor. It also carries its share of the device (`dup/1'): how many
%% handles hold it, and whether this one still does.
-nominal handle() :: {native, term()}
                   | {fallback, file:io_device(), string(),
                      {atomics:atomics_ref(), atomics:atomics_ref()}}.

-doc """
A directory that guest paths are resolved beneath.

On the native backend it is the directory itself, opened once, and every guest
path is resolved relative to that descriptor. Naming the root by path on each
open would leave it to be resolved again every time, so replacing or renaming
it between two opens would silently move the sandbox; anchoring means
operations continue against the directory that was opened, and a swapped
*child* is what gets refused.
""".
-nominal root() :: {native, term()} | {fallback, string()}.
-export_type([handle/0, root/0]).

-doc """
Open a preopen root, once, for every path that will be resolved under it.

With the `require_native_fs` application setting on, the fallback backend
grants nothing: this answers `ENOTCAPABLE`, so the guest gets no file system
rather than one whose paths are checked and opened in two steps.
""".
-spec preopen(file:filename_all()) -> {ok, root()} | {error, non_neg_integer()}.
preopen(Host) ->
    Str = unicode:characters_to_list(Host),
    case backend() of
        fallback ->
            case application:get_env(wasm, require_native_fs, false) of
                true -> refuse_fallback();
                _ -> {ok, {fallback, Str}}
            end;
        native ->
            case wasi_file_nif:open_dir(Str) of
                {ok, H} -> {ok, {native, H}};
                {error, E} -> {error, map_posix(E)}
            end
    end.

%% An embedder that set `require_native_fs' relied on paths being resolved in
%% one step, and a release whose NIF did not load would otherwise run without
%% it unnoticed. Logged once per node, so a pool of workers does not flood it.
refuse_fallback() ->
    case persistent_term:get({?MODULE, refused_logged}, false) of
        true ->
            ok;
        false ->
            persistent_term:put({?MODULE, refused_logged}, true),
            logger:error("wasm: require_native_fs is set and the native file "
                         "backend is not loaded, so no directory is granted; "
                         "build it with scripts/build-nif.sh")
    end,
    {error, ?ENOTCAPABLE}.

-doc "Release a root. A preopen holds one for the life of the instance.".
-spec forget(root()) -> ok.
forget({native, H}) -> wasi_file_nif:close(H), ok;
forget({fallback, _}) -> ok.

-doc """
Open directory `Guest` beneath `Root` as a new root.

A guest that opens a directory (rather than being granted a preopen) then does
path operations under it. The native backend uses the opened directory fd itself
as the root -- `openat` beneath a directory fd is exactly what a root does. The
fallback resolves the name through the sandbox and adopts the host path, the same
shape `preopen/1` produces. `forget/1` releases either.
""".
-spec open_dir_at(root(), binary()) -> {ok, root()} | {error, non_neg_integer()}.
open_dir_at(Root, Guest) ->
    case named(Guest) of
        ok -> open_dir_at_1(Root, Guest);
        Refused -> Refused
    end.

open_dir_at_1({native, _} = Root, Guest) ->
    open(Root, Guest, [read, follow]);
open_dir_at_1({fallback, Base}, Guest) ->
    case wasi_path:resolve(Base, Guest, true) of
        {error, E} ->
            {error, E};
        {ok, Full} ->
            case filelib:is_dir(Full) of
                true  -> {ok, {fallback, Full}};
                false -> {error, ?ENOTDIR}
            end
    end.

-doc "Which backend is in use. `fallback` still refuses every detectable escape.".
-spec backend() -> native | fallback.
backend() ->
    case wasi_file_nif:available() of
        true -> native;
        false -> fallback
    end.

-doc """
Open `Guest` beneath the preopened host directory `Root`.

Returns a WASI errno on failure, already mapped, so callers do not have to know
which backend produced it.
""".
-spec open(root(), binary(), [read | write | create | truncate | exclusive]) ->
          {ok, handle()} | {error, non_neg_integer()}.
open(Root, Guest, Modes) ->
    case named(Guest) of
        ok -> open_1(Root, Guest, Modes);
        Refused -> Refused
    end.

open_1({native, Dir}, Guest, Modes) -> open_native(Dir, Guest, Modes);
open_1({fallback, Root}, Guest, Modes) -> open_fallback(Root, Guest, Modes).

%% A guest path is bytes with a length, and the native backend hands it to C,
%% where the first NUL ends the string: `made\0suffix' acted on `made'. Preview
%% 1 refuses one when it reads a path, and WASI 0.2 and 0.3 only did so in
%% `open-at'. Refused here, where every path of every version passes, before
%% the backend is chosen, so both backends answer the same `EINVAL'. Every
%% function below that takes a guest path, or a symlink's target, goes through
%% `named/1' first, in `open/3', `open_dir_at/2', `op/4', `op2/6', `fb/5' and
%% the fallback `symlink/3'.
named(Path) ->
    case binary:match(Path, <<0>>) of
        nomatch -> ok;
        _ -> {error, ?EINVAL}
    end.

%% The native path does not consult `wasi_path` at all: the kernel enforces the
%% boundary component by component, which is stronger than resolving first and
%% trusting the result to still be true at open time.
open_native(Dir, Guest, Modes) ->
    Flags = native_flags(Modes),
    Follow = case lists:member(follow, Modes) of true -> 1; false -> 0 end,
    case wasi_file_nif:open_at(Dir, Guest, Flags, Follow) of
        {ok, H} -> {ok, {native, H}};
        {error, Errno} -> {error, map_posix(Errno)}
    end.

open_fallback(Root, Guest, Modes) ->
    MustExist = not lists:member(create, Modes),
    %% Before resolving, not after.
    %%
    %% Without `LOOKUPFLAGS_SYMLINK_FOLLOW' the final component may not be a
    %% symlink, and `ELOOP' is the answer Preview 1 wants. That has to be asked
    %% of the name the guest gave: `filelib:safe_relative_path/2' resolves links
    %% on the way to deciding a path is safe, so by the time it has answered
    %% there is no link left to notice. `read_link_info/1' does not follow the
    %% last component and does follow the ones before it, which is the rule.
    case lists:member(follow, Modes) orelse
         not is_symlink(filename:join(Root, Guest)) of
        false -> {error, ?ELOOP};
        true -> open_fallback_0(Root, Guest, MustExist, Modes)
    end.

open_fallback_0(Root, Guest, MustExist, Modes) ->
    case wasi_path:resolve(Root, Guest, MustExist) of
        {error, E} -> {error, E};
        {ok, Full} -> open_fallback_1(Root, Full, Modes)
    end.

%% `truncate' is not one of `file:open/2''s modes. It was passed as one for a
%% while and silently ignored, so `OFLAGS_TRUNC' did nothing on this backend and
%% a file opened to be overwritten kept whatever was in it past the new end.
%%
%% `file:truncate/1' cuts at the current position, so the position is set first.
truncate_if_asked(IoDev, Modes) ->
    case lists:member(truncate, Modes) of
        false -> ok;
        true ->
            {ok, _} = file:position(IoDev, bof),
            file:truncate(IoDev)
    end.

is_symlink(Path) ->
    case file:read_link_info(Path, [raw]) of
        {ok, #file_info{type = symlink}} -> true;
        _ -> false
    end.

open_fallback_1(Root, Full, Modes) ->
    case file:open(Full, fallback_modes(Modes)) of
        {ok, IoDev} ->
            ok = truncate_if_asked(IoDev, Modes),
            %% Re-verify after opening. This narrows the window; only the
            %% native backend closes it.
            case wasi_path:verify_within(Root, Full) of
                ok -> {ok, {fallback, IoDev, Full, {one(), one()}}};
                {error, E} -> _ = file:close(IoDev), {error, E}
            end;
        {error, Reason} -> {error, map_posix(Reason)}
    end.

-doc "Cut the file to `Len` bytes, or extend it with zeroes.".
-spec truncate(handle(), non_neg_integer()) -> ok | {error, non_neg_integer()}.
truncate(_H, Len) when Len > ?MAX_OFFSET ->
    %% Past what an `off_t' holds: the NIF would raise, and an `ftruncate(2)'
    %% given it answers EFBIG.
    {error, ?EFBIG};
truncate({native, H}, Len) ->
    case wasi_file_nif:ftruncate(H, Len) of
        ok -> ok;
        {error, E} -> {error, map_posix(E)}
    end;
truncate({fallback, IoDev, _, _}, Len) ->
    %% `file:truncate/1' cuts at the current position, so the position is what
    %% has to be set. Nothing else uses this descriptor's own offset, which is
    %% kept in the WASI descriptor rather than here.
    case file:position(IoDev, {bof, Len}) of
        {ok, _} -> to_error(file:truncate(IoDev));
        {error, R} -> {error, map_posix(R)}
    end.

-doc """
Reserve `Len` bytes of disk from `Offset`, so that a later write in that range
cannot fail for want of space, and grow the file to `Offset + Len` when it is
shorter. It never shrinks.

Both backends ask the system to reserve the space: the native one through
`posix_fallocate(3)`, the fallback through `file:allocate/3`. On macOS only
what lies past the end of the file can be reserved, so a hole already inside
it stays a hole. A system or filesystem that cannot reserve space answers
`ENOTSUP`, rather than a sparse file that looks reserved and is not.
""".
-spec allocate(handle(), non_neg_integer(), non_neg_integer()) ->
          ok | {error, non_neg_integer()}.
allocate(_H, _Offset, 0) ->
    %% As `posix_fallocate(3)': there is nothing to reserve.
    {error, ?EINVAL};
allocate(_H, Offset, Len) when Offset + Len > ?MAX_OFFSET ->
    {error, ?EFBIG};
allocate({native, H}, Offset, Len) ->
    case wasi_file_nif:allocate(H, Offset, Len) of
        ok -> ok;
        {error, E} -> {error, map_posix(E)}
    end;
allocate({fallback, IoDev, _, _}, Offset, Len) ->
    to_error(file:allocate(IoDev, Offset, Len)).

-doc """
Flush to disk as `fsync(2)` does, answering `ok` for anything with nothing to
flush, such as a pipe. A regular file the filesystem cannot sync answers the
error. This is what a stream flush asks for; a guest's own sync is `sync/2`.
""".
-spec sync(handle()) -> ok | {error, non_neg_integer()}.
sync({native, H}) -> native_sync(H, ?SYNC_PLAIN);
sync({fallback, IoDev, _, _}) -> to_error(file:sync(IoDev)).

-doc """
Make a file durable, as the guest asked: `all` for its data and metadata,
which is `fd_sync` and `sync`, or `data` for what reading it back needs,
which is `fd_datasync` and `sync-data`.

On macOS the native backend flushes the drive's cache as well
(`F_FULLFSYNC`), because `fsync(2)` there does not, and a guest asking for
durability has no other call to make. The fallback can only do what
`file:sync/1` and `file:datasync/1` do, which on macOS orders the writes
(`F_BARRIERFSYNC`) without flushing that cache.
""".
-spec sync(handle(), all | data) -> ok | {error, non_neg_integer()}.
sync({native, H}, all) -> native_sync(H, ?SYNC_ALL);
sync({native, H}, data) -> native_sync(H, ?SYNC_DATA);
sync({fallback, IoDev, _, _}, all) -> to_error(file:sync(IoDev));
sync({fallback, IoDev, _, _}, data) -> to_error(file:datasync(IoDev)).

-doc """
Make a directory durable: the names created, renamed or removed in it, which
a database that writes a journal or replaces a file needs to survive a power
loss. `Kind` is as for `sync/2`.

The native backend syncs the directory it holds open. The fallback cannot:
Erlang does not open a directory, so it answers `ENOTSUP` rather than
`ok` for a sync it did not make.
""".
-spec sync_dir(root(), all | data) -> ok | {error, non_neg_integer()}.
sync_dir({native, H}, all) -> native_sync(H, ?SYNC_ALL);
sync_dir({native, H}, data) -> native_sync(H, ?SYNC_DATA);
sync_dir({fallback, _Path}, _Kind) -> {error, ?ENOTSUP}.

native_sync(H, Kind) ->
    case wasi_file_nif:fsync(H, Kind) of
        ok -> ok;
        {error, E} -> {error, map_posix(E)}
    end.

to_error(ok) -> ok;
to_error({error, R}) -> {error, map_posix(R)}.

%%% ------------------------------------------------------- path operations ---
%%
%% Each of these acts on a name inside a directory. On the native backend the
%% walk stops one component short and the operation is a single `*at' call, so
%% the name is resolved once and by the kernel. On the fallback it is
%% `wasi_path' and `file', two steps with a window between them, which is the
%% same trade the fallback makes everywhere else.

-define(OP_MKDIR, 1).
-define(OP_UNLINK, 2).
-define(OP_RMDIR, 3).
-define(OP_SYMLINK, 4).
-define(OP_READLINK, 5).
-define(OP_STAT, 6).
-define(OP_SETTIMES, 8).
-define(OP_STAT_FOLLOW, 9).
-define(OP_SETTIMES_FOLLOW, 10).
-define(OP_RENAME, 7).
-define(OP_LINK, 8).

-spec mkdir(root(), binary()) -> ok | {error, non_neg_integer()}.
mkdir({native, D}, Guest) -> op(D, Guest, ?OP_MKDIR, <<>>);
mkdir({fallback, R}, Guest) -> fb(R, Guest, false, fun file:make_dir/1).

-spec unlink(root(), binary()) -> ok | {error, non_neg_integer()}.
unlink({native, D}, Guest) -> op(D, Guest, ?OP_UNLINK, <<>>);
unlink({fallback, R}, Guest) -> fb(R, Guest, true, fun file:delete/1).

-spec rmdir(root(), binary()) -> ok | {error, non_neg_integer()}.
rmdir({native, D}, Guest) -> op(D, Guest, ?OP_RMDIR, <<>>);
rmdir({fallback, R}, Guest) ->
    %% `file:del_dir/1' answers `eexist' for a directory that is not empty on
    %% some platforms, which is the one context where that atom means
    %% ENOTEMPTY rather than "it is already there".
    case fb(R, Guest, true, fun file:del_dir/1) of
        {error, ?EEXIST} -> {error, ?ENOTEMPTY};
        Other -> Other
    end.

-doc "Create a link holding `Target` verbatim. The target is never resolved.".
-spec symlink(root(), binary(), binary()) -> ok | {error, non_neg_integer()}.
symlink({native, D}, Guest, Target) -> op(D, Guest, ?OP_SYMLINK, Target);
symlink({fallback, R}, Guest, Target) ->
    case named(Target) of
        ok ->
            fb(R, Guest, false,
               fun(Full) ->
                   prim_file:make_symlink(unicode:characters_to_list(Target),
                                          Full)
               end);
        Refused ->
            Refused
    end.

-spec readlink(root(), binary()) -> {ok, binary()} | {error, non_neg_integer()}.
readlink({native, D}, Guest) -> op(D, Guest, ?OP_READLINK, <<>>);
readlink({fallback, R}, Guest) ->
    fb(R, Guest, true,
       fun(Full) ->
           case prim_file:read_link(Full) of
               {ok, T} -> {ok, unicode:characters_to_binary(T)};
               Err -> Err
           end
       end).

-doc "Stat a name without following it, which is what a link's own stat is.".
-spec stat(root(), binary()) -> {ok, map()} | {error, non_neg_integer()}.
stat(Root, Guest) -> stat(Root, Guest, nofollow).

-doc """
As `stat/2`, following the final component when asked.

`path_filestat_get` takes a lookup flag saying whether it is asking about a
symlink or about what it points at, and the two answers differ in every field.
Ignoring it reported the link for both, which upstream catches three ways:
`path_exists`, `symlink_filestat` and `fd_filestat_set`.

Only the *final* component is a choice. Everything before it is followed either
way, because that is what a path means.
""".
-spec stat(root(), binary(), follow | nofollow) ->
          {ok, map()} | {error, non_neg_integer()}.
stat({native, D}, Guest, follow) -> op(D, Guest, ?OP_STAT_FOLLOW, <<>>);
stat({native, D}, Guest, nofollow) -> op(D, Guest, ?OP_STAT, <<>>);
stat({fallback, R}, Guest, Mode) ->
    Read = case Mode of
               follow -> fun(F) -> file:read_file_info(F, [raw, {time, posix}]) end;
               nofollow -> fun(F) -> file:read_link_info(F, [raw, {time, posix}]) end
           end,
    fb(R, Guest, true,
       fun(Full) ->
           %% `posix' time, because `info_map/1' wants seconds since the epoch
           %% and the default is a local datetime tuple.
           case Read(Full) of
               {ok, Info} -> {ok, info_map(Info)};
               Err -> Err
           end
       end, Mode).

-doc """
Set a name's access and modification times, in nanoseconds.

`omit` for either leaves that stamp alone, which is what the WASI `fstflags`
bits ask for when they name only one of the two. The final component is not
followed, so this sets the times on a symlink itself rather than on its target,
which is what `path_filestat_set_times` without a follow flag means.
""".
-spec set_times(root(), binary(), non_neg_integer() | omit,
                non_neg_integer() | omit) -> ok | {error, non_neg_integer()}.
set_times(Root, Guest, Atime, Mtime) ->
    set_times(Root, Guest, Atime, Mtime, nofollow).

-doc """
As `set_times/4`, following the final component when asked.

`path_filestat_set_times` takes the same lookup flag `path_filestat_get` does,
and means the same thing by it: without it the symlink's own times are set, with
it the target's.

The fallback follows either way. `file:write_file_info/3` has no `lstat`
counterpart, so on that backend a symlink's own times cannot be set at all,
which is the same class of limitation as its path resolution.
""".
-spec set_times(root(), binary(), non_neg_integer() | omit,
                non_neg_integer() | omit, follow | nofollow) ->
          ok | {error, non_neg_integer()}.
set_times({native, D}, Guest, Atime, Mtime, follow) ->
    op(D, Guest, ?OP_SETTIMES_FOLLOW, times_spec(Atime, Mtime));
set_times({native, D}, Guest, Atime, Mtime, nofollow) ->
    op(D, Guest, ?OP_SETTIMES, times_spec(Atime, Mtime));
set_times({fallback, R}, Guest, Atime, Mtime, Mode) ->
    fb(R, Guest, true,
       fun(Full) ->
           %% No `utimensat', so anything left out has to be read back first.
           case file:read_link_info(Full, [raw, {time, posix}]) of
               {error, _} = E -> E;
               {ok, Info} ->
                   A = keep(Atime, Info#file_info.atime),
                   M = keep(Mtime, Info#file_info.mtime),
                   %% `file:write_file_info/3' follows whatever `Full' names, so
                   %% `nofollow' gets as far as naming the link and no further:
                   %% Erlang has no `lutimes'. That is the one upstream case
                   %% this backend cannot reach, and the NIF is what reaches it.
                   file:write_file_info(Full, Info#file_info{atime = A,
                                                            mtime = M},
                                        [raw, {time, posix}])
           end
       end, Mode).

%% A mask byte then the two stamps, seconds and nanoseconds each.
%%
%% The mask says which to set and the NIF fills the rest with `UTIME_OMIT'. That
%% constant used to be written here, and it is a platform value: on this one it
%% landed in the wrong field and set the access time to 2004 instead of leaving
%% it. Only `<sys/stat.h>' knows, so only C says it.
times_spec(Atime, Mtime) ->
    Mask = (case Atime of omit -> 0; _ -> 1 end)
        bor (case Mtime of omit -> 0; _ -> 2 end),
    <<Mask:8, (ts(Atime))/binary, (ts(Mtime))/binary>>.

ts(omit) -> <<0:64/little, 0:64/little>>;
ts(Nsec) -> <<(Nsec div 1000000000):64/little,
              (Nsec rem 1000000000):64/little>>.

keep(omit, Was) -> Was;
keep(Nsec, _) -> Nsec div 1000000000.

-doc "As `set_times/4`, for an open descriptor rather than a name.".
-spec set_times_fd(handle(), non_neg_integer() | omit,
                   non_neg_integer() | omit) -> ok | {error, non_neg_integer()}.
set_times_fd({native, H}, Atime, Mtime) ->
    case wasi_file_nif:futimes(H, times_spec(Atime, Mtime)) of
        ok -> ok;
        {error, E} -> {error, map_posix(E)}
    end;
set_times_fd({fallback, _D, Path, _}, Atime, Mtime) ->
    case file:read_link_info(Path, [raw, {time, posix}]) of
        {error, R} -> {error, map_posix(R)};
        {ok, Info} ->
            A = keep(Atime, Info#file_info.atime),
            M = keep(Mtime, Info#file_info.mtime),
            to_error(file:write_file_info(Path, Info#file_info{atime = A,
                                                              mtime = M},
                                          [raw, {time, posix}]))
    end.

-spec rename(root(), binary(), root(), binary()) ->
          ok | {error, non_neg_integer()}.
rename(From, A, To, B) ->
    %% As `rmdir/2': renaming onto a non-empty directory is `eexist' here and
    %% ENOTEMPTY everywhere the specification is written down.
    case op2(From, A, To, B, ?OP_RENAME, fun file:rename/2) of
        {error, ?EEXIST} -> {error, ?ENOTEMPTY};
        Other -> Other
    end.

-spec link(root(), binary(), root(), binary()) ->
          ok | {error, non_neg_integer()}.
link(From, A, To, B) -> op2(From, A, To, B, ?OP_LINK, fun file:make_link/2).

%% `Arg' is a symlink's target for `OP_SYMLINK', and checked as a name then. For
%% the set-times operations it is the packed timestamps, where zeros are data.
op(D, Guest, Op, Arg) ->
    Named = case Op of
                ?OP_SYMLINK -> [Guest, Arg];
                _ -> [Guest]
            end,
    case all_named(Named) of
        ok ->
            case wasi_file_nif:path_op(D, Guest, Op, Arg) of
                {error, E} -> {error, map_posix(E)};
                Other -> Other
            end;
        Refused ->
            Refused
    end.

all_named([]) -> ok;
all_named([P | Ps]) ->
    case named(P) of
        ok -> all_named(Ps);
        Refused -> Refused
    end.

op2(From, A, To, B, Op, Fb) ->
    case all_named([A, B]) of
        ok -> op2_1(From, A, To, B, Op, Fb);
        Refused -> Refused
    end.

op2_1({native, D1}, A, {native, D2}, B, Op, _Fb) ->
    case wasi_file_nif:path_op2(D1, A, D2, B, Op) of
        {error, E} -> {error, map_posix(E)};
        Other -> Other
    end;
op2_1({fallback, R1}, A, {fallback, R2}, B, _Op, Fb) ->
    %% The source must exist and the destination need not, and both are checked
    %% against their own root.
    %%
    %% Neither is followed. `link' and `rename' act on the name given: a hard
    %% link to a dangling symlink is a link to the *link*, and it is a case the
    %% specification suite checks. Following the source resolved it to nothing
    %% and answered `ENOENT'.
    case {wasi_path:resolve(R1, A, true, nofollow),
          wasi_path:resolve(R2, B, false, nofollow)} of
        {{ok, From}, {ok, To}} -> to_error(Fb(From, To));
        {{error, E}, _} -> {error, E};
        {_, {error, E}} -> {error, E}
    end.

fb(Root, Guest, MustExist, Fun) -> fb(Root, Guest, MustExist, Fun, nofollow).

%% `nofollow' for everything that acts on a *name*.
%%
%% Unlink, rmdir, symlink, readlink and a link's own stat all mean the last
%% component itself, not what it points at, and the resolver used to hand back
%% the target. So `readlink' answered `EINVAL' about a regular file and `unlink'
%% removed the wrong one. See `wasi_path:resolve/4'.
fb(Root, Guest, MustExist, Fun, Final) ->
    case named(Guest) of
        ok -> fb_1(Root, Guest, MustExist, Fun, Final);
        Refused -> Refused
    end.

fb_1(Root, Guest, MustExist, Fun, Final) ->
    case wasi_path:resolve(Root, Guest, MustExist, Final) of
        {error, E} -> {error, E};
        {ok, Full} ->
            case Fun(Full) of
                ok -> ok;
                {ok, _} = Ok -> Ok;
                {error, R} -> {error, map_posix(R)}
            end
    end.

%% By field name, not by position: `#file_info.type' is the fourth field of the
%% record and the fifth element of the tuple, and reading it positionally
%% picked up `access' instead, which never matches any of these.
%%
%% The same shape the native backend answers, so `wasi_preview1:filestat/1' does
%% not care which one produced it. `inode' used to be a hardcoded zero here and
%% the times were absent, which meant two files in a directory reported the same
%% inode and a guest that subtracted a timestamp it had just set underflowed.
%%
%% Read this with `read_file_info/2' or `read_link_info/2' in `posix' time
%% units, which is seconds; the WASI struct wants nanoseconds.
info_map(#file_info{size = Size, type = Type, inode = Inode, links = Links,
                    atime = A, mtime = M, ctime = C}) ->
    #{size => Size,
      type => case Type of
                  directory -> directory;
                  regular -> regular;
                  symlink -> symlink;
                  _ -> other
              end,
      inode => Inode,
      %% The fallback has no device number to offer. Nothing in Preview 1
      %% requires one to be meaningful, only that a file keeps the same one.
      dev => 0,
      nlink => Links,
      atim => secs_to_nsec(A), mtim => secs_to_nsec(M), ctim => secs_to_nsec(C)}.

secs_to_nsec(S) when is_integer(S) -> S * 1000000000;
%% `file:read_file_info/1' answers a datetime tuple unless asked for `posix'
%% time. Every caller here asks, so this is the belt on that braces.
secs_to_nsec(_) -> 0.

%%% ------------------------------------------------------------------ io ---

-spec pread(handle(), non_neg_integer(), non_neg_integer()) ->
          {ok, binary()} | eof | {error, non_neg_integer()}.
pread({native, H}, Offset, Len) ->
    case wasi_file_nif:pread(H, Offset, Len) of
        {error, E} -> {error, map_posix(E)};
        Other -> Other
    end;
pread({fallback, D, _, _}, Offset, Len) ->
    case file:pread(D, Offset, Len) of
        {error, R} -> {error, map_posix(R)};
        Other -> Other
    end.

-spec pwrite(handle(), non_neg_integer(), binary()) ->
          {ok, non_neg_integer()} | {error, non_neg_integer()}.
pwrite({native, H}, Offset, Data) ->
    case wasi_file_nif:pwrite(H, Offset, Data) of
        {error, E} -> {error, map_posix(E)};
        Other -> Other
    end;
pwrite({fallback, D, _, _}, Offset, Data) ->
    case file:pwrite(D, Offset, Data) of
        ok -> {ok, byte_size(Data)};
        {error, R} -> {error, map_posix(R)}
    end.

-doc """
Write `Data` at the end of the file, and answer how much was written and at
what offset. On the native backend finding the end and writing are one call,
in one step under the handle's lock; the fallback asks the size, then writes
there, as an append always did.
""".
-spec append(handle(), binary()) ->
          {ok, non_neg_integer(), non_neg_integer()}
        | {error, non_neg_integer()}.
append({native, H}, Data) ->
    case wasi_file_nif:pwrite_append(H, Data) of
        {error, E} -> {error, map_posix(E)};
        Other -> Other
    end;
append(H, Data) ->
    %% A handle that has gone writes at 0 and answers the write's errno.
    At = case ?MODULE:size(H) of
             {ok, Size} -> Size;
             _ -> 0
         end,
    case pwrite(H, At, Data) of
        {ok, N} -> {ok, N, At};
        {error, _} = E -> E
    end.

-doc """
Write all of `Data` at `Offset`, or answer the error that stopped it.

`pwrite/3` may write less than it is given, as `pwrite(2)` may, and the
native backend writes at most 1 MiB per call so that one call cannot hold a
dirty scheduler for long. A caller that can hand the guest a count, such as
`fd_write`, passes the short count on. A stream cannot, so a file stream
writes through this, and the rest of a long write is not dropped.
""".
-spec pwrite_all(handle(), non_neg_integer(), binary()) ->
          ok | {error, non_neg_integer()}.
pwrite_all(_H, _Offset, <<>>) ->
    ok;
pwrite_all(H, Offset, Data) ->
    case pwrite(H, Offset, Data) of
        {ok, N} when N > 0, N =< byte_size(Data) ->
            <<_:N/binary, Rest/binary>> = Data,
            pwrite_all(H, Offset + N, Rest);
        {ok, _} ->
            %% Nothing written and no error: asking again would loop for ever.
            {error, ?EIO};
        {error, _} = Error ->
            Error
    end.

-doc """
Everything the WASI filestat holds, for an open descriptor.

The same map `stat/2` answers for a name. `fd_filestat_get` used to report only
the size and the descriptor's own filetype and zero for the rest, which is what
made two files in a directory share an inode.

The fallback has no `fstat`, so it stats the path the descriptor was opened
from. That is a second resolution and therefore a window, which is the whole
reason the native backend exists; it is the fallback's existing bargain and not
a new one.
""".
-spec stat_fd(handle()) -> {ok, map()} | {error, non_neg_integer()}.
stat_fd({native, H}) ->
    case wasi_file_nif:fstat(H) of
        {ok, Info} -> {ok, Info};
        {error, E} -> {error, map_posix(E)}
    end;
stat_fd({fallback, _D, Path, _}) ->
    case file:read_link_info(Path, [raw, {time, posix}]) of
        {ok, Info} -> {ok, info_map(Info)};
        {error, R} -> {error, map_posix(R)}
    end.

-spec size(handle()) -> {ok, non_neg_integer()} | {error, non_neg_integer()}.
size({native, H}) ->
    case wasi_file_nif:fstat(H) of
        {ok, #{size := S}} -> {ok, S};
        {error, E} -> {error, map_posix(E)}
    end;
size({fallback, D, _, _}) ->
    case file:position(D, eof) of
        {ok, S} -> {ok, S};
        {error, R} -> {error, map_posix(R)}
    end.

-spec close(handle()) -> ok.
close({native, H}) -> wasi_file_nif:close(H);
%% A fallback handle gives up its share once, however often it is closed, and
%% the device closes with the last share.
close({fallback, D, _, {Refs, Held}}) ->
    case atomics:exchange(Held, 1, 0) of
        1 ->
            case atomics:sub_get(Refs, 1, 1) of
                0 -> _ = file:close(D), ok;
                _ -> ok
            end;
        _ ->
            ok
    end.

-doc """
Duplicate a handle into an independent one, closed on its own.

On the native backend it duplicates the open descriptor, so the copy owns its
own fd and reads positionally without touching the descriptor's offset, and
closing either does not affect the other. The fallback cannot duplicate an
`io_device`, and reopening by pathname would resolve the name a second time
and could follow a file or symlink swapped in since the descriptor was opened.
So the copy shares the device instead: each handle holds a share, and the
device closes with the last. A raw device can only be used by the process
that opened it, which is where a guest's host calls run. A handle already
closed is not copied: `EBADF`.
""".
-spec dup(handle()) -> {ok, handle()} | {error, non_neg_integer()}.
dup({native, H}) ->
    case wasi_file_nif:dup(H) of
        {ok, H2}       -> {ok, {native, H2}};
        {error, Errno} -> {error, map_posix(Errno)}
    end;
dup({fallback, D, Path, {Refs, Held}}) ->
    case atomics:get(Held, 1) =:= 1 andalso share(Refs) of
        true -> {ok, {fallback, D, Path, {Refs, one()}}};
        false -> {error, ?EBADF}
    end.

%% One more share, while the device is still held at all.
share(Refs) ->
    N = atomics:get(Refs, 1),
    N > 0 andalso case atomics:compare_exchange(Refs, 1, N, N + 1) of
                      ok -> true;
                      _ -> share(Refs)
                  end.

one() ->
    A = atomics:new(1, []),
    ok = atomics:put(A, 1, 1),
    A.

-spec list_dir(file:filename_all(), binary()) ->
          {ok, [binary()]} | {error, non_neg_integer()}.
-doc """
List the directory a root names, rather than one beneath it.

What `fd_readdir` needs: the descriptor already names the directory, and on the
native backend it *is* the directory, so there is no name to resolve. `.` and
`..` are filtered out here so both backends answer the same thing; the caller
puts them back, because a reader that counts entries expects them first.
""".
-spec list(root()) -> {ok, [binary()]} | {error, non_neg_integer()}.
list({native, H}) ->
    case wasi_file_nif:readdir_names(H) of
        {ok, Names} ->
            {ok, [N || N <- Names, N =/= ~".", N =/= ~".."]};
        {error, E} ->
            {error, map_posix(E)}
    end;
list({fallback, Path}) ->
    case prim_file:list_dir(Path) of
        {ok, Names} -> {ok, [unicode:characters_to_binary(N) || N <- Names]};
        {error, R} -> {error, map_posix(R)}
    end.

-doc """
List the directory a root names with each entry's type, as `stat/3` without
following a symlink types it: `directory`, `regular`, `symlink` or `other`.
`.` and `..` are left out.

On the native backend the types come with the listing, from what the
directory records for each entry, so a directory of 500 entries is two calls,
256 entries each, rather than 501. The fallback has no such record and states
each entry, as a listing always did.
""".
-spec list_types(root()) ->
          {ok, [{binary(), directory | regular | symlink | other}]}
        | {error, non_neg_integer()}.
list_types({native, H}) ->
    case wasi_file_nif:readdir_types(H) of
        {ok, Entries} -> {ok, Entries};
        {error, E} -> {error, map_posix(E)}
    end;
list_types({fallback, _} = Root) ->
    case list(Root) of
        {ok, Names} ->
            {ok, [{N, case stat(Root, N, nofollow) of
                          {ok, #{type := T}} -> T;
                          _ -> other
                      end} || N <- Names]};
        {error, _} = E ->
            E
    end.

list_dir(Root, Guest) ->
    case backend() of
        native ->
            case wasi_file_nif:open_at(unicode:characters_to_list(Root), Guest, 0, 1) of
                {error, E} -> {error, map_posix(E)};
                {ok, H} ->
                    Result = case wasi_file_nif:readdir_names(H) of
                                 {ok, Names} -> {ok, Names};
                                 {error, E2} -> {error, map_posix(E2)}
                             end,
                    ok = wasi_file_nif:close(H),
                    Result
            end;
        fallback ->
            case wasi_path:resolve(Root, Guest, true) of
                {error, E} -> {error, E};
                {ok, Full} ->
                    case prim_file:list_dir(Full) of
                        {ok, Names} ->
                            {ok, [unicode:characters_to_binary(N) || N <- Names]}; {error, R} -> {error, map_posix(R)}
                    end
            end
    end.

-doc """
One bounded `fd_readdir` batch on the descriptor's own directory, native only.

Returns the WASI wire bytes for the batch starting at `Cookie` (`0` to start),
filling at most `BufLen` bytes plus one straddling entry. The fallback backend
cannot stream a directory with a bounded buffer, so its listing is handled by
the caller.
""".
-spec readdir(root(), non_neg_integer(), non_neg_integer()) ->
          {ok, binary()} | {error, non_neg_integer()}.
readdir({native, H}, Cookie, BufLen) ->
    case wasi_file_nif:readdir(H, Cookie, BufLen) of
        {ok, Bin}  -> {ok, Bin};
        {error, E} -> {error, map_posix(E)}
    end.

%%% --------------------------------------------------------------- mapping ---

native_flags(Modes) ->
    %% Raw open(2) flags. Values differ per platform in principle; these are the
    %% ones every supported Unix agrees on.
    Base = case {lists:member(read, Modes), lists:member(write, Modes)} of
               {true, true} -> 2;      % O_RDWR
               {_, true} -> 1;         % O_WRONLY
               _ -> 0                  % O_RDONLY
           end,
    Base
        bor creat_flag(lists:member(create, Modes))
        bor trunc_flag(lists:member(truncate, Modes))
        bor excl_flag(lists:member(exclusive, Modes)).

%% O_CREAT, O_TRUNC and O_EXCL are not stable across platforms, so they are
%% taken from the host rather than hardcoded.
creat_flag(false) -> 0;
creat_flag(true) -> o_creat().
trunc_flag(false) -> 0;
trunc_flag(true) -> o_trunc().
excl_flag(false) -> 0;
excl_flag(true) -> o_excl().

o_creat() -> case os:type() of {unix, darwin} -> 16#0200; _ -> 16#40 end.
o_trunc() -> case os:type() of {unix, darwin} -> 16#0400; _ -> 16#200 end.
o_excl()  -> case os:type() of {unix, darwin} -> 16#0800; _ -> 16#80 end.

fallback_modes(Modes) ->
    [binary, raw, read]
        ++ [write || lists:member(write, Modes)]
        ++ [exclusive || lists:member(exclusive, Modes)].

%% One table for both backends.
%%
%% There used to be two: this one for the atoms `file:' answers and a second for
%% raw errno *numbers* from the NIF. The numbers are platform-specific and the
%% table was a mix of both, so one platform was always wrong: 63 is
%% ENAMETOOLONG on darwin and ENOSR on Linux, and 36 is the other way round.
%% The NIF names its errors now, so there is nothing left to guess.
%%
%% The catch-all was doing real damage too. Everything unlisted became EIO, so a
%% guest removing a non-empty directory was told "I/O error" rather than
%% ENOTEMPTY and could not tell the two apart.
%%
%% ENOTDIR and ELOOP report themselves. They were folded into ENOTCAPABLE on the
%% theory that any error code is an oracle for the host's layout, but they are
%% facts about a path the guest is allowed to name and can already stat.
%% ENOTCAPABLE stays for what it is for: a path the sandbox refuses, which is
%% `wasi_path:resolve/3' answering `unsafe' and the walk refusing an absolute
%% path or an escape.
%% The walk's own refusal, not a host error: an absolute path, `..' at the root,
%% or a symlink pointing out of the preopen. It is the one answer that says the
%% capability model refused rather than the filesystem.
map_posix(enotcapable) -> ?ENOTCAPABLE;
map_posix(enoent) -> ?ENOENT;
map_posix(eexist) -> ?EEXIST;
map_posix(eacces) -> ?EACCES;
map_posix(eisdir) -> ?EISDIR;
map_posix(enotdir) -> ?ENOTDIR;
map_posix(enotempty) -> ?ENOTEMPTY;
map_posix(eloop) -> ?ELOOP;
map_posix(eperm) -> ?EPERM;
map_posix(ebadf) -> ?EBADF;
map_posix(espipe) -> ?ESPIPE;
map_posix(einval) -> ?EINVAL;
map_posix(eagain) -> ?EAGAIN;
map_posix(efault) -> ?EFAULT;
map_posix(emfile) -> ?EMFILE;
map_posix(enfile) -> ?ENFILE;
map_posix(ebusy) -> ?EBUSY;
map_posix(efbig) -> ?EFBIG;
map_posix(enxio) -> ?ENXIO;
map_posix(enomem) -> ?ENOMEM;
map_posix(enospc) -> ?ENOSPC;
map_posix(enosys) -> ?ENOSYS;
map_posix(enotsup) -> ?ENOTSUP;
map_posix(epipe) -> ?EPIPE;
map_posix(erofs) -> ?EROFS;
map_posix(exdev) -> ?EXDEV;
map_posix(enametoolong) -> ?ENAMETOOLONG;
map_posix(_) -> ?EIO.
