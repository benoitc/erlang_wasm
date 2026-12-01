-module(wasm_snapshot_storage_file).
-moduledoc """
The default `wasm_snapshot_storage`: snapshot images as files in one
directory, one file per key, bounded by total size.

```erlang
%% sys.config
[{wasm, [{snapshot_storage, {wasm_snapshot_storage_file,
                             #{dir => "/var/cache/wasm/images"}}}]}].
```

The directory is `dir` in the options, else the `snapshot_dir` setting, else
`images` in this user's cache directory,
`filename:basedir(user_cache, "erlang_wasm")`. Files are written to a
temporary file created for that write alone and renamed
(`wasm_file_cache:write_atomic/2`), readable by this node's user only; past
`max_snapshot_dir_bytes` (512 MiB), or `max_bytes` in the options, the least
recently used go first, at a store and at no other time.

## Which directory it trusts

A directory is judged once per node before anything is read from it or written
to it (`wasm_file_cache:dir_verdict/2`): a missing level is made, `0700`; the
directory must be owned by this node's user and writable by nobody else, and
so must every directory above it, up to one owned by root. The default
directory is held to more: nobody else may even read it, because an image can
hold what a guest read while it initialised, configuration included. A
directory that fails is not used, with one warning naming the reason, and
every lookup is a miss. **It is still as trusted as your release**: anyone who
can write it can choose what a restored instance believes.
""".

-behaviour(wasm_snapshot_storage).

-export([get/2, put/3, delete/2, purge/1]).
-export([dir/1, max_bytes/1]).

-define(SUFFIX, ".img").
-define(MAX_BYTES, 512 * 1024 * 1024).
-define(WARNED, {?MODULE, warned_bad_max}).
%% The verdicts `wasm_code_slots' records, one per path and rule, for the life
%% of the node. The code cache reads the same table.
-define(PATHS, wasm_code_cache_paths).

-doc "The image filed under `Key`, or `miss`.".
-spec get(binary(), map()) -> {ok, binary()} | miss.
get(Key, Opts) ->
    case usable(Opts) of
        {ok, Dir} ->
            Path = path(Dir, Key),
            case file:read_file(Path) of
                {ok, Bin} ->
                    %% Least recently used rather than least recently written,
                    %% which is what makes the size cap evict the right thing.
                    ok = wasm_file_cache:touch(Path),
                    {ok, Bin};
                {error, _} ->
                    miss
            end;
        refused ->
            miss
    end.

-doc """
File `Bin` under `Key`, then drop the oldest files past the size cap. The file
just written is kept whatever its age, or a cap smaller than one image would
file it and delete it at once.
""".
-spec put(binary(), binary(), map()) -> ok | {error, term()}.
put(Key, Bin, Opts) ->
    case usable(Opts) of
        {ok, Dir} ->
            Path = path(Dir, Key),
            case wasm_file_cache:write_atomic(Path, Bin) of
                ok ->
                    wasm_file_cache:sweep_and_evict(Dir, ?SUFFIX,
                                                    max_bytes(Opts), Path);
                {error, _} = E ->
                    E
            end;
        refused ->
            {error, no_directory}
    end.

-doc "Forget `Key`.".
-spec delete(binary(), map()) -> ok.
delete(Key, Opts) ->
    case usable(Opts) of
        {ok, Dir} -> _ = file:delete(path(Dir, Key)), ok;
        refused -> ok
    end.

-doc """
Remove every image and every half-written one. A directory that does not exist
is left so: emptying it must not bring it into being.
""".
-spec purge(map()) -> ok.
purge(Opts) ->
    case dir(Opts) of
        undefined -> ok;
        Dir ->
            case filelib:is_dir(Dir) andalso usable(Opts) of
                {ok, D} -> wasm_file_cache:purge(D, ?SUFFIX);
                _ -> ok
            end
    end.

-doc """
The directory these options name, absolute: `dir`, else the `snapshot_dir`
setting, else the default. `undefined` for a value that cannot be a path.
""".
-spec dir(map()) -> file:filename() | undefined.
dir(Opts) ->
    case where(Opts) of
        {Dir, _Rule} -> Dir;
        undefined -> undefined
    end.

%% The directory and the rule it is held to. One you name is held to the code
%% cache's rule; the default, chosen for you, to the private one.
where(Opts) ->
    Setting = application:get_env(wasm, snapshot_dir, undefined),
    case maps:get(dir, Opts, Setting) of
        undefined ->
            {filename:join(filename:basedir(user_cache, "erlang_wasm"),
                           "images"), private};
        D when is_list(D); is_binary(D) ->
            case unicode:characters_to_list(D) of
                L when is_list(L) -> {filename:absname(L), shared};
                _ -> undefined
            end;
        _ ->
            undefined
    end.

-doc """
The size cap in force, in bytes: `max_bytes` in the options, else the
`max_snapshot_dir_bytes` setting, read on every store so a change counts from
the next one. A value that cannot be a size answers the default and warns once;
taking it literally would make a cap of `0` delete every image.
""".
-spec max_bytes(map()) -> non_neg_integer().
max_bytes(Opts) ->
    Setting = application:get_env(wasm, max_snapshot_dir_bytes, ?MAX_BYTES),
    Raw = maps:get(max_bytes, Opts, Setting),
    case Raw of
        N when is_integer(N), N >= 0 -> N;
        Bad -> warn_once(Bad), ?MAX_BYTES
    end.

warn_once(Bad) ->
    case persistent_term:get(?WARNED, false) of
        true ->
            ok;
        false ->
            persistent_term:put(?WARNED, true),
            logger:warning("wasm: max_snapshot_dir_bytes is ~p, which is not a "
                           "byte count; using ~p", [Bad, ?MAX_BYTES])
    end.

%%% ----------------------------------------------------------- the verdict ---

usable(Opts) ->
    case where(Opts) of
        undefined -> refused;
        {Dir, Rule} -> verdict(Dir, Rule)
    end.

%% Once per directory and rule, worked out inside `wasm_code_slots' so that two
%% processes never judge one half-made directory, and remembered for the life
%% of the node.
verdict(Dir, Rule) ->
    Key = {snapshot, Rule, Dir},
    case ets:info(?PATHS, name) of
        undefined ->
            refused;
        _ ->
            case ets:lookup(?PATHS, Key) of
                [{Key, {ok, _} = Ok}] -> Ok;
                [{Key, _Refused}] -> refused;
                [] -> judge(Key, Dir, Rule)
            end
    end.

judge(Key, Dir, Rule) ->
    Init = fun() ->
                   V = wasm_file_cache:dir_verdict(Dir, #{rule => Rule,
                                                          create => chain}),
                   ok = say(Dir, Rule, V),
                   V
           end,
    try wasm_code_slots:cache_verdict(Key, Init) of
        {ok, _} = Ok -> Ok;
        _ -> refused
    catch
        _:_ -> refused
    end.

say(_Dir, _Rule, {ok, _}) ->
    ok;
say(Dir, Rule, {refused, Why}) ->
    logger:warning("wasm: snapshot directory ~ts is not usable (~p); images "
                   "are not kept. It must be an absolute path owned by this "
                   "node's user, ~ts by nobody else, every directory above it "
                   "writable by nobody else, and nothing on the path a "
                   "symlink.",
                   [Dir, Why, case Rule of
                                  private -> "readable";
                                  shared -> "writable"
                              end]).

path(Dir, Key) ->
    filename:join(Dir, binary_to_list(binary:encode_hex(Key)) ++ ?SUFFIX).
