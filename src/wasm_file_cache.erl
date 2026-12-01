-module(wasm_file_cache).
-moduledoc """
What both on-disk caches share: a directory of files bounded by total size,
the check that decides whether a directory can be trusted, and a write that
no other writer can see half done.

The two caches are generated code in `wasm_code_cache` and snapshot images in
`wasm_snapshot_storage_file`. Each of the three was written once for one of
them and is here so there is one copy and one set of cases:

- **The bound** (`sweep_and_evict/4`, `purge/2`, `touch/1`): the oldest files
  go first once the directory is past its size. It was written for the code
  cache and copied nowhere, which left the snapshot directory growing without
  bound.
- **The directory check** (`dir_verdict/2`): a directory is used only when it
  is owned by this node's user and nobody else can write it, nor any
  directory above it; under the `private` rule, which the default snapshot
  directory is held to, nobody else may read it either. A missing level is
  made `0700`.
- **The write** (`write_atomic/2`): to a temporary file created for that
  write alone, readable by its owner only, then renamed into place, so two
  nodes writing one path never share a temporary and a reader never sees half
  a file. `wasm:save_snapshot/2` writes through it too.

## The bound

Plain module code, called from whichever process is storing. No server, no
lock, no timer. **Eviction happens on a store and nowhere else**: a directory
only grows when something is written to it, so that is the only moment it can
need shrinking. A node that stores nothing never evicts, and a directory
already over its cap stays over it until the next store.

### What "oldest" means

Least recently **used**, not least recently written, because a reader calls
`touch/1` on a hit. That is the only thing separating the two, and it is worth
knowing that without it eviction still looks correct: it stays under the cap,
it just throws away the entries being used.

### What it does when something goes wrong

Nothing raises and nothing is reported. An unreadable directory answers no
entries and so evicts nothing. A failed delete is ignored, and `drop/3`
subtracts the size it expected to free either way, so a file that will not go
cannot make the loop spin. Two processes evicting at once both enumerate, both
delete, and the second delete fails with `enoent`: the result is over-eviction
rather than corruption, and over-eviction costs a recompile or a recapture.
""".

-export([sweep_and_evict/4, purge/2, touch/1, entries/2]).
-export([write_atomic/2, dir_verdict/2]).
-export_type([rule/0]).

%% The validation policy, reachable from the suites and from nowhere else.
-ifdef(TEST).
-export([leaf_ok/3, ancestor_ok/2, write_atomic/3]).
-endif.

-include_lib("kernel/include/file.hrl").

-define(UID, {?MODULE, uid}).
%% A temporary name another writer holds is drawn again this many times. Eight
%% random bytes make a second collision far less likely than the disk failing.
-define(WRITE_ATTEMPTS, 8).

-doc """
How private a directory must be. `shared` is the code cache's rule: owned by
this node's user, writable by nobody else. `private` adds that nobody else may
read or enter it, for files that can hold what a guest read.
""".
-type rule() :: shared | private.

%% A temp older than this belongs to a process that is not coming back: a node
%% killed between the write and the rename leaves one, and nothing else would
%% ever remove it. Far longer than any write takes, short enough that a crash
%% loop does not fill a disk.
-define(TEMP_AGE, 3600).

-doc """
Sweep stale temporaries, then drop oldest entries until the total fits.

`Suffix` selects the entries, `".img"` or `".beam"`. Temporaries are always
`*.tmp`, are swept by age, and are counted as neither entries nor bytes.

`Keep` is a path that must not be dropped whatever its age, which a caller
passes for the entry it has just written. Without it a store larger than the
whole cap writes a file and immediately deletes it, and the caller is left
believing it filed something.
""".
-spec sweep_and_evict(file:filename(), string(), non_neg_integer(),
                      file:filename() | undefined) -> ok.
sweep_and_evict(Dir, Suffix, Max, Keep) ->
    sweep_temps(Dir),
    Files = [{filelib:last_modified(F), filelib:file_size(F), F}
             || F <- entries(Dir, Suffix)],
    case lists:sum([S || {_, S, _} <- Files]) of
        Total when Total =< Max ->
            ok;
        Total ->
            %% `Keep` is out of the candidates but still in the total, so the
            %% others make room for it rather than being spared alongside it.
            drop([F || {_, _, P} = F <- lists:sort(Files), P =/= Keep],
                 Total, Max)
    end.

drop([], _Total, _Max) -> ok;
drop(_Files, Total, Max) when Total =< Max -> ok;
drop([{_T, Size, F} | Rest], Total, Max) ->
    %% The size is subtracted whether or not the delete worked. A file that
    %% cannot be removed would otherwise be retried for ever.
    _ = file:delete(F),
    drop(Rest, Total - Size, Max).

-doc "Every entry, oldest not first. `[]` for a directory that cannot be read.".
-spec entries(file:filename(), string()) -> [file:filename()].
entries(Dir, Suffix) -> filelib:wildcard(filename:join(Dir, "*" ++ Suffix)).

temps(Dir) -> filelib:wildcard(filename:join(Dir, "*.tmp")).

sweep_temps(Dir) ->
    Cutoff = calendar:gregorian_seconds_to_datetime(
               calendar:datetime_to_gregorian_seconds(calendar:local_time())
               - ?TEMP_AGE),
    _ = [file:delete(F) || F <- temps(Dir), stale(F, Cutoff)],
    ok.

%% `filelib:last_modified/1` answers the integer `0` for a file it cannot stat,
%% and `0 < {{Y,M,D},{H,Mi,S}}` is **true** in Erlang term order, so without
%% this an unreadable file is swept as though it were ancient.
stale(F, Cutoff) ->
    case filelib:last_modified(F) of
        0    -> false;
        When -> When < Cutoff
    end.

-doc "Remove every entry and every temporary. For tests, and for a clean start.".
-spec purge(file:filename(), string()) -> ok.
purge(Dir, Suffix) ->
    _ = [file:delete(F) || F <- entries(Dir, Suffix) ++ temps(Dir)],
    ok.

-doc """
Note that an entry was used, so eviction can tell which ones are.

The result is dropped: a read-only directory degrades to least-recently-written
rather than failing a lookup that otherwise worked.
""".
-spec touch(file:filename()) -> ok.
touch(Path) ->
    _ = file:change_time(Path, calendar:local_time()),
    ok.

%%% ------------------------------------------------------- atomic writes ---

-doc """
Write `Bin` to `Path` so that no reader ever sees part of it, and only this
node's user can read it.

The bytes go to a temporary file beside `Path`, opened `exclusive` so that no
two writers ever share one, in this VM or another: a name drawn from eight
random bytes, and drawn again when another writer holds it. Its mode is `0600`
before a byte is written, and a rename then puts it in place. A rename is
atomic, so a reader sees the old file or the new one. That is crash safety for
the node, not for the host: there is no `fsync`.
""".
-spec write_atomic(file:filename_all(), iodata()) ->
          ok | {error, {write | rename, term()}}.
write_atomic(Path, Bin) ->
    write_atomic(Path, Bin, fun temp_name/1).

%% `Name` draws a temporary name for `Path`. It is an argument so that the
%% suite can hand out a name another writer already holds, which random bytes
%% never would.
write_atomic(Path, Bin, Name) ->
    write_atomic(Path, Bin, Name, ?WRITE_ATTEMPTS).

write_atomic(_Path, _Bin, _Name, 0) ->
    {error, {write, eexist}};
write_atomic(Path, Bin, Name, N) ->
    Tmp = Name(Path),
    case file:open(Tmp, [write, exclusive, raw, binary]) of
        {error, eexist} ->
            write_atomic(Path, Bin, Name, N - 1);
        {error, Why} ->
            {error, {write, Why}};
        {ok, Fd} ->
            Wrote = fill(Tmp, Fd, Bin),
            case Wrote of
                ok ->
                    case file:rename(Tmp, Path) of
                        ok -> ok;
                        {error, Why} ->
                            _ = file:delete(Tmp),
                            {error, {rename, Why}}
                    end;
                {error, Why} ->
                    _ = file:delete(Tmp),
                    {error, {write, Why}}
            end
    end.

fill(Tmp, Fd, Bin) ->
    try
        case file:change_mode(Tmp, 8#600) of
            ok -> file:write(Fd, Bin);
            {error, _} = E -> E
        end
    after
        _ = file:close(Fd)
    end.

%% Beside the target, so the rename stays on one file system, and ending in
%% `.tmp`, so `sweep_and_evict/4` removes one a dead writer left.
temp_name(Path) ->
    Hex = binary:encode_hex(crypto:strong_rand_bytes(8), lowercase),
    case is_binary(Path) of
        true -> <<Path/binary, ".", Hex/binary, ".tmp">>;
        false -> unicode:characters_to_list(Path) ++ "." ++
                     binary_to_list(Hex) ++ ".tmp"
    end.

%%% ---------------------------------------------------- directory verdict ---

-doc """
Whether this node may keep files in `Dir`, after making it if asked.

`create` is `none` to judge only, `leaf` to make the last level when it is
missing (its parent must exist and pass), or `chain` to make every missing
level, one at a time, each `0700` and checked before the next. A directory
made here is empty when it is judged, or it is refused: `make_dir/1` respects
the umask, and something could have been put in it before the `chmod`.

Then the path must be absolute and spelled one way, the leaf a real directory
owned by this node's user under `Rule`, and every directory above it owned by
this user or root and writable by nobody else, up to the root. Anything else is
`{refused, Why}`. On a system without Unix modes and uids there is nothing to
check, so nothing is trusted.

The code cache calls it with `shared` and `leaf`; it moved here from there so
both caches judge a directory the same way.
""".
-spec dir_verdict(file:filename(),
                  #{rule := rule(), create := none | leaf | chain}) ->
          {ok, file:filename()} | {refused, term()}.
dir_verdict(Dir, #{rule := Rule, create := none}) ->
    check(Dir, Rule);
dir_verdict(Dir, #{rule := Rule, create := Create}) ->
    case shape(Dir) of
        {refused, _} = R ->
            R;
        ok ->
            case file:read_link_info(Dir, [{time, posix}]) of
                {error, enoent} -> create(Dir, Create, Rule);
                _ -> check(Dir, Rule)
            end
    end.

create(Dir, chain, Rule) ->
    Parent = filename:dirname(Dir),
    case Parent =/= Dir andalso file:read_link_info(Parent, [{time, posix}]) of
        {error, enoent} ->
            case create(Parent, chain, shared) of
                {ok, _} -> create(Dir, leaf, Rule);
                {refused, _} = R -> R
            end;
        _ ->
            create(Dir, leaf, Rule)
    end;
%% The leaf only. A missing ancestor is a refusal, because every directory made
%% here is one this code then has to secure in a umask window of its own.
create(Dir, leaf, Rule) ->
    case check_ancestors(filename:dirname(Dir)) of
        {refused, _} = R ->
            R;
        ok ->
            case file:make_dir(Dir) of
                %% Somebody else won the race: theirs is judged as ours.
                {error, eexist} -> check(Dir, Rule);
                {error, Why}    -> {refused, {cannot_create, Why}};
                ok              -> secure(Dir, Rule)
            end
    end.

secure(Dir, Rule) ->
    _ = file:change_mode(Dir, 8#700),
    case file:list_dir(Dir) of
        {ok, []} -> check(Dir, Rule);
        {ok, _}  -> {refused, created_but_not_empty};
        {error, Why} -> {refused, {cannot_list, Why}}
    end.

check(Dir, Rule) ->
    case os:type() of
        {unix, _} -> check_unix(Dir, Rule);
        Other     -> {refused, {not_posix, Other}}
    end.

check_unix(Dir, Rule) ->
    case shape(Dir) of
        {refused, _} = R -> R;
        ok               -> check_leaf(Dir, Rule)
    end.

%% The directory itself is held to more than its ancestors: they may belong to
%% root, it may not.
check_leaf(Dir, Rule) ->
    case stat(Dir) of
        {refused, _} = R ->
            R;
        {ok, Info} ->
            case leaf_ok(Info, uid(), Rule) of
                false -> {refused, {leaf, Dir}};
                true  -> check_above(Dir)
            end
    end.

check_above(Dir) ->
    case check_ancestors(filename:dirname(Dir)) of
        {refused, _} = R -> R;
        ok               -> {ok, Dir}
    end.

%% Absolute, and spelled one way: a relative path means something else after
%% `file:set_cwd/1', and a dot component lets one directory be judged twice.
shape(Dir) ->
    case filename:pathtype(Dir) of
        absolute ->
            case [C || C <- filename:split(Dir), C =:= "." orelse C =:= ".."] of
                [] -> ok;
                _  -> {refused, dot_component}
            end;
        _ ->
            {refused, not_absolute}
    end.

%% Up to the root: an ancestor owned by somebody else can rename what is under
%% it however tight the leaf's own mode is.
check_ancestors(Dir) ->
    case stat(Dir) of
        {refused, _} = R ->
            R;
        {ok, Info} ->
            case ancestor_ok(Info, uid()) of
                false -> {refused, {ancestor, Dir}};
                true ->
                    case filename:dirname(Dir) of
                        Dir  -> ok;
                        Up   -> check_ancestors(Up)
                    end
            end
    end.

stat(Dir) ->
    case file:read_link_info(Dir, [{time, posix}]) of
        {ok, Info}   -> {ok, Info};
        {error, Why} -> {refused, {cannot_stat, Dir, Why}}
    end.

-doc """
Whether a directory may hold files under `Rule`, and whether one may sit above
such a directory. Pure, and exported in the test profile only, so the policy
can be asserted without building a file system or holding a privilege.
""".
-spec leaf_ok(#file_info{}, non_neg_integer() | unknown, rule()) -> boolean().
leaf_ok(#file_info{type = directory, mode = Mode, uid = Uid}, Me, shared) ->
    Mode band 8#022 =:= 0 andalso Uid =:= Me;
leaf_ok(#file_info{type = directory, mode = Mode, uid = Uid}, Me, private) ->
    Mode band 8#077 =:= 0 andalso Uid =:= Me;
leaf_ok(_Info, _Me, _Rule) ->
    false.

-spec ancestor_ok(#file_info{}, non_neg_integer() | unknown) -> boolean().
ancestor_ok(#file_info{type = directory, mode = Mode, uid = Uid}, Me) ->
    Mode band 8#022 =:= 0 andalso (Uid =:= Me orelse Uid =:= 0);
ancestor_ok(_Info, _Me) ->
    false.

%% This node's effective uid, which Erlang exposes nowhere directly: a probe
%% file opened `exclusive', stat'ed through its descriptor so the answer is
%% the file this process holds.
uid() ->
    case persistent_term:get(?UID, undefined) of
        undefined ->
            Uid = probe_uid(),
            persistent_term:put(?UID, Uid),
            Uid;
        Uid ->
            Uid
    end.

probe_uid() ->
    Name = "wasm-uid-" ++ integer_to_list(erlang:unique_integer([positive])),
    Path = filename:join(tmp_dir(), Name),
    case file:open(Path, [exclusive, raw, write, binary]) of
        {ok, Fd} ->
            try
                case file:read_file_info(Fd, [{time, posix}]) of
                    {ok, #file_info{uid = Uid}} -> Uid;
                    {error, _}                  -> unknown
                end
            after
                _ = file:close(Fd),
                _ = file:delete(Path)
            end;
        {error, _} ->
            unknown
    end.

tmp_dir() ->
    case os:getenv("TMPDIR") of
        false -> "/tmp";
        ""    -> "/tmp";
        D     -> D
    end.
