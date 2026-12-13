-module(wasi_file_nif).
-moduledoc """
Optional native file access that closes the WASI path race.

Changing the C means running it under a sanitizer; `docs/contributing/nif.md`
says how, and why AddressSanitizer alone is not enough for it.

You never call this; `wasi_fs` picks it when it built. Call `wasi_fs:backend/0`
to find out whether you have it. `wasi_path` resolves a path and then opens it,
and a component can be swapped for a symlink in between. `filelib:safe_relative_path/2` closes every lexical
and static symlink escape, but Erlang exposes neither `openat` nor
`O_NOFOLLOW`, so the race itself cannot be closed from Erlang.

This module walks a path one component at a time with `openat(..., O_NOFOLLOW)`
relative to the previously opened directory, so each name is resolved exactly
once and the kernel follows no symlink at any depth. A link is followed by
the walk itself, inside the preopen, eight at most in a whole path.

## Optional by construction

If the shared object is missing or fails to load, `available/0` returns `false`
and `wasi_path` falls back to the pure-Erlang resolver with the race documented.
Building this project never requires a C compiler.

## Scope

File I/O only. No WebAssembly semantics cross the boundary: capability
decisions, rights masking and errno mapping stay in Erlang. Every call into
the library is O(1) or bounded by an explicit length or count, a listing
included, which is read in batches; all of them run on dirty I/O schedulers
because they block.
""".

-export([available/0, open_at/4, open_dir/1, dup/1, pread/3, pwrite/3,
         pwrite_append/2, fstat/1,
         futimes/2,
         readdir/3, readdir_names/1, readdir_types/1, readdir_batch/4,
         path_op/4, path_op2/5,
         ftruncate/2, allocate/3, fsync/2, close/1]).
-export([fail_next_shrink/0]).
-on_load(init/0).

-define(NOT_LOADED, erlang:nif_error({nif_not_loaded, ?MODULE})).
%% Entries a listing asks for in each call: a batch is a few hundred
%% `readdir' calls and as many stats at most, well inside what a dirty I/O
%% scheduler should be held for.
-define(READDIR_BATCH, 256).

-doc "Whether the native backend loaded. `false` means the fallback is in use.".
-spec available() -> boolean().
available() ->
    %% The flag is set by init/0 rather than probed, so a partially loaded NIF
    %% cannot look available.
    persistent_term:get({?MODULE, available}, false).

-doc """
Open `RelPath` beneath `Dir`, one component at a time.

`Dir` is either a handle from a previous call or, for a preopen, the host root
as a string. `Flags` are raw `open(2)` flags.

`Follow` is 1 when the *final* component may be a symlink that gets followed
and 0 when it may not, which is what `LOOKUPFLAGS_SYMLINK_FOLLOW` decides.
Components before the last are always followed: that is what a path means.
""".
-spec open_at(term(), binary(), integer(), 0 | 1) ->
          {ok, term()} | {error, atom()}.
open_at(_Dir, _RelPath, _Flags, _Follow) -> ?NOT_LOADED.

-doc """
Open a preopen root by name, once.

The only place a path is resolved by name rather than component by component,
and it happens once per preopen rather than once per open, which is what
anchoring means.
""".
-spec open_dir(string()) -> {ok, term()} | {error, integer()}.
open_dir(_Path) -> ?NOT_LOADED.

-doc """
Duplicate a handle into an independent one.

The copy has its own descriptor, closed on its own, so a read stream taken from
a descriptor can outlive it. Both share the open file description, so the shared
offset does not matter to the positional `pread` a stream uses.
""".
-spec dup(term()) -> {ok, term()} | {error, integer()}.
dup(_H) -> ?NOT_LOADED.

-spec pread(term(), integer(), non_neg_integer()) ->
          {ok, binary()} | eof | {error, integer()}.
pread(_H, _Offset, _Len) -> ?NOT_LOADED.

%% Only a library built with `-DWASM_NIF_FAULTS' has it: the next `pread'
%% that reads less than it asked for then fails to shrink its binary, which
%% nothing else can make happen (`wasi_nif_SUITE').
-doc false.
-spec fail_next_shrink() -> ok.
fail_next_shrink() -> ?NOT_LOADED.

-spec pwrite(term(), integer(), binary()) -> {ok, non_neg_integer()} | {error, integer()}.
pwrite(_H, _Offset, _Data) -> ?NOT_LOADED.

-doc """
Write `Data` at the end of the file, and answer how much was written and at
what offset. Finding the end and writing are one step under the handle's
lock, without `O_APPEND`, so the descriptor still reads and writes at
positions. At most 1 MiB, as `pwrite/3`.
""".
-spec pwrite_append(term(), binary()) ->
          {ok, non_neg_integer(), non_neg_integer()} | {error, integer()}.
pwrite_append(_H, _Data) -> ?NOT_LOADED.

-spec fstat(term()) -> {ok, map()} | {error, integer()}.
fstat(_H) -> ?NOT_LOADED.

-doc """
Set an open descriptor's times, as two 64-bit second/nanosecond pairs.

`futimens`, because an open file has no name to walk: `fd_filestat_set_times`
cannot go through the path operations the way its `path_*` counterpart does.
""".
-spec futimes(term(), binary()) -> ok | {error, atom()}.
futimes(_H, _Spec) -> ?NOT_LOADED.

-doc """
One bounded `fd_readdir` batch, in the WASI wire format the guest reads.

`Cookie` is `0` to start (or restart) the listing, or the opaque token this
handle last emitted for its current stream. `BufLen` is the guest's buffer
size; the batch fills at most that many bytes, plus the single straddling entry
WASI needs so a guest with a too-small buffer can tell it must grow. A cookie
that is neither `0` nor the last-emitted token answers `EINVAL`.
""".
-spec readdir(term(), non_neg_integer(), non_neg_integer()) ->
          {ok, binary()} | {error, integer()}.
readdir(_H, _Cookie, _BufLen) -> ?NOT_LOADED.

-doc """
The whole of a directory as name binaries, `.` and `..` included.

Read in batches of 256 (`readdir_batch/4`), so no call into the library
holds a dirty I/O scheduler for the whole directory. The list is still the
whole directory.
""".
-spec readdir_names(term()) -> {ok, [binary()]} | {error, integer()}.
readdir_names(H) -> batches(H, 0, 0, []).

-doc """
The whole of a directory but `.` and `..`, each name with its type
(`directory`, `regular`, `symlink` or `other`) as a stat that does not follow
a symlink gives it. The type is the one the directory records for the entry;
an entry it records no type for is stated without following a symlink. Read
in batches, as `readdir_names/1` is.
""".
-spec readdir_types(term()) ->
          {ok, [{binary(), directory | regular | symlink | other}]}
        | {error, integer()}.
readdir_types(H) -> batches(H, 1, 0, []).

batches(H, Typed, Cookie, Acc) ->
    case readdir_batch(H, Cookie, ?READDIR_BATCH, Typed) of
        {ok, Entries, eof} ->
            {ok, lists:append(lists:reverse([Entries | Acc]))};
        {ok, Entries, Next} -> batches(H, Typed, Next, [Entries | Acc]);
        {error, _} = E -> E
    end.

-doc """
At most `Max` entries of a directory from `Cookie` (`0` to start), and the
cookie of the next batch or `eof`: names, or with `Typed` set to 1, names
and types without `.` and `..`. The stream is the handle's own, so a listing
and an `fd_readdir` on one handle each seek to their own place.
""".
-spec readdir_batch(term(), non_neg_integer(), pos_integer(), 0 | 1) ->
          {ok, list(), pos_integer() | eof} | {error, integer()}.
readdir_batch(_H, _Cookie, _Max, _Typed) -> ?NOT_LOADED.

-doc """
Act on a name inside a directory, without resolving that name twice.

The walk stops one component short and the operation is a single `*at` call
against a descriptor nobody can substitute, which is what closes the window
between checking a path and acting on it. `Op` is a small integer because
choosing it is `wasi_fs`'s business and no WebAssembly meaning crosses this
boundary.
""".
-spec path_op(term(), binary(), integer(), binary()) ->
          ok | {ok, term()} | {error, integer()}.
path_op(_Dir, _Rel, _Op, _Arg) -> ?NOT_LOADED.

-doc """
The two-place operations, rename and link.

Each end is resolved against its own directory. Resolving only one would let a
module move a file out of the sandbox by naming the destination carelessly.
""".
-spec path_op2(term(), binary(), term(), binary(), integer()) ->
          ok | {error, integer()}.
path_op2(_Dir1, _Rel1, _Dir2, _Rel2, _Op) -> ?NOT_LOADED.

-spec ftruncate(term(), non_neg_integer()) -> ok | {error, integer()}.
ftruncate(_H, _Len) -> ?NOT_LOADED.

-doc """
Reserve `Len` bytes from `Offset`, so that a later write there cannot fail for
want of space, growing the file when that is past its end.

`posix_fallocate(3)` where the system has it. On macOS, `fcntl(F_PREALLOCATE)`
for what lies past the end of the file, then `ftruncate(2)` over it, as
OTP's `file:allocate/3` does there; a hole inside the file is not filled.
`ENOTSUP` where the system has neither.
""".
-spec allocate(term(), non_neg_integer(), pos_integer()) ->
          ok | {error, atom()}.
allocate(_H, _Offset, _Len) -> ?NOT_LOADED.

-doc """
Flush this file or directory to disk.

`Kind` is `0` for a plain `fsync(2)`, `1` for the data only and `2` for the
data and the metadata. `1` is `fdatasync(2)` where the system has it. On
macOS `1` and `2` are `fcntl(F_FULLFSYNC)`, which also flushes the drive's
cache, and fall back to `fsync(2)` where the descriptor or the filesystem
cannot do that.

Answers `ok` for a descriptor that cannot be synced, such as a pipe. A guest
that calls `fd_sync` defensively should not be failed for holding something
that has nothing to flush. A regular file or a directory whose filesystem
cannot sync it answers the error: there the data is not durable, and saying
`ok` would tell the guest it is.
""".
-spec fsync(term(), 0 | 1 | 2) -> ok | {error, atom()}.
fsync(_H, _Kind) -> ?NOT_LOADED.

-spec close(term()) -> ok.
close(_H) -> ?NOT_LOADED.

%%% ----------------------------------------------------------------- load ---

init() ->
    Path = filename:join(priv_dir(), "wasi_file_nif"),
    case erlang:load_nif(Path, 0) of
        ok ->
            persistent_term:put({?MODULE, available}, true),
            ok;
        {error, _Reason} ->
            %% Deliberately not an error. The native backend is an optimisation
            %% of a security property, not a requirement: without it the pure
            %% Erlang resolver still refuses every escape it can detect, and
            %% only the time-of-check window remains.
            persistent_term:put({?MODULE, available}, false),
            ok
    end.

priv_dir() ->
    case code:priv_dir(wasm) of
        {error, bad_name} -> "priv";
        Dir -> Dir
    end.
