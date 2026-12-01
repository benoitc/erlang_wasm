-module(wasm_snapshot_store).
-moduledoc """
Snapshot images kept by key, in the storage the `snapshot_storage` setting
names, so a worker's next start reads its image instead of capturing it.

```erlang
%% sys.config
[{wasm, [{snapshot_storage, {wasm_snapshot_storage_file,
                             #{dir => "/var/cache/wasm/images"}}}]}].
```

The storage is a `wasm_snapshot_storage` backend: `{Module, Opts}`, or `none`
to keep nothing. It is read on every call, so a change counts from the next
one. Unset, it is `wasm_snapshot_storage_file`: files in the directory
`snapshot_dir` names, or, with that unset too, in a directory of this user's
cache that nobody else can read. A setting of another shape warns once and
answers the default.

Every failure of a lookup is a miss, a store always answers `ok`, and a
backend that raises or answers another shape is caught, logged once, and
counted as a miss or a failed store. A worker never fails because its storage
did. The bytes a backend holds are checked against the module before any is
used (`wasm:decode_snapshot/2`), and **the storage is as trusted as your
release**: anyone who can write it can choose what a restored instance
believes. The checks contain that; they do not authenticate the writer.

## What the key covers, and the one thing it deliberately does not

An image is a runtime after `init()` ran **against a particular environment**,
so the key has to cover the environment and not only the module. It is the
module hash, the format's own ABI, the adapter's version, and the adapter's
compatibility key -- and that last one is where a preopened directory, an
argument list or a set of environment variables has to be accounted for. An
adapter that leaves it `undefined` cannot be cached, because there would be
nothing distinguishing two images captured from different worlds.

It does **not** cover the OTP release, the emulator flavour or the machine's
architecture, all three of which `wasm_code_cache:key/6` includes. That is the
difference between the two artifacts rather than an oversight: a `.beam` is
genuinely specific to an emulator, while an image is bytes, integers and
indices, and one that would not load on another machine could not be moved.
""".

-export([dir/0, key/4, lookup/2, store/3, delete/1, purge/0, max_bytes/0]).
-export([storage/0]).

-define(DEFAULT, {wasm_snapshot_storage_file, #{}}).
-define(WARNED, {?MODULE, warned}).

-doc """
The storage in force: `{Module, Opts}`, or `none`. A setting of another shape
answers the default and warns once.
""".
-spec storage() -> none | {module(), term()}.
storage() ->
    case application:get_env(wasm, snapshot_storage, ?DEFAULT) of
        none -> none;
        {Mod, _Opts} = S when is_atom(Mod) -> S;
        Bad -> warn_once({setting, Bad}, Bad), ?DEFAULT
    end.

-doc """
Where the file storage keeps images, or `undefined` when images are not kept
in files or the directory named cannot be a path.
""".
-spec dir() -> undefined | file:filename().
dir() ->
    case storage() of
        {wasm_snapshot_storage_file, Opts} when is_map(Opts) ->
            wasm_snapshot_storage_file:dir(Opts);
        _ ->
            undefined
    end.

-doc """
The key an image is filed under.

`undefined` when the adapter supplied no compatibility key, which the caller
must read as "do not cache this" rather than as a key of its own.
""".
-spec key(binary(), binary(), term(), term()) -> binary() | undefined.
key(_Hash, _Version, undefined, _Abi) ->
    undefined;
key(Hash, Version, CompatKey, Abi) ->
    crypto:hash(sha256, term_to_binary({Hash, Version, CompatKey, Abi})).

-doc """
The image filed under this key, for a module or a component the caller names:
a module handle for an image of an instance, a component's bytes or what
`wasm_component:prepare/1` gave for a component image.

**Every failure is a miss.** No storage, no entry, bytes that do not decode,
bytes from another build or for another module: none of them is an error,
because the caller's answer to all of them is the same and it is to capture
instead.
""".
-spec lookup(binary() | undefined,
             wasm:module_() | binary() | wasm_component:prepared()) ->
          {ok, wasm:snapshot() | wasm_component:image()} | miss.
lookup(undefined, _Handle) ->
    miss;
lookup(Key, Handle) ->
    case call(get, [Key]) of
        {ok, Bin} when is_binary(Bin) ->
            case decode(Bin, Handle) of
                {ok, Image} -> {ok, Image};
                {error, _} -> miss
            end;
        miss ->
            miss;
        {failed, _} ->
            miss;
        Other ->
            warn_once({answer, get, storage()}, Other),
            miss
    end.

-doc """
File an image, or do nothing.

Answers `ok` whatever happens, because a store that failed is a miss next time
and there is nothing a caller could usefully do about it. Storage that refuses
should not fail a worker that has a perfectly good image in memory.
""".
-spec store(binary() | undefined, wasm:snapshot() | wasm_component:image(),
            term()) -> ok.
store(undefined, _Image, _Meta) ->
    ok;
store(Key, Image, _Meta) ->
    case storage() of
        none ->
            ok;
        _ ->
            case encode(Image) of
                {ok, Bin} -> _ = call(put, [Key, Bin]), ok;
                {error, _} -> ok
            end
    end.

-doc "Forget the image filed under this key, if there is one.".
-spec delete(binary() | undefined) -> ok.
delete(undefined) ->
    ok;
delete(Key) ->
    _ = call(delete, [Key]),
    ok.

-doc """
Forget every image.

For tests, and for a release that wants a clean start -- and for an operator
who has just lowered `max_snapshot_dir_bytes` and wants the directory to shrink
now rather than at the next store.
""".
-spec purge() -> ok.
purge() ->
    _ = call(purge, []),
    ok.

-doc """
The file storage's size cap in force, in bytes, read on every store. A value
that cannot be a size answers the default and warns once.
""".
-spec max_bytes() -> non_neg_integer().
max_bytes() ->
    case storage() of
        {wasm_snapshot_storage_file, Opts} when is_map(Opts) ->
            wasm_snapshot_storage_file:max_bytes(Opts);
        _ ->
            wasm_snapshot_storage_file:max_bytes(#{})
    end.

encode(#{component_image := _} = Image) ->
    wasm_component:encode_snapshot(Image);
encode(Image) -> wasm:encode_snapshot(Image).

decode(Bin, {wasm_module, _} = Handle) -> wasm:decode_snapshot(Bin, Handle);
decode(Bin, Component) -> wasm_component:decode_snapshot(Bin, Component).

%% One callback of the storage in force, with its own `Opts' last. Whatever it
%% raises is caught: a cache is an optimisation, and its failure is the caller's
%% miss, never its crash.
call(Fun, Args) ->
    case storage() of
        none ->
            miss;
        {Mod, Opts} = S ->
            try apply(Mod, Fun, Args ++ [Opts])
            catch
                Class:Reason ->
                    warn_once({raised, Fun, S}, {Class, Reason}),
                    {failed, Reason}
            end
    end.

%% Once per kind of complaint, storage setting and node: storage that fails on
%% every call would otherwise fill a log with the same line, and a setting
%% changed to another that fails is said again.
warn_once(What, Detail) ->
    Key = {?WARNED, What},
    case persistent_term:get(Key, false) of
        true ->
            ok;
        false ->
            persistent_term:put(Key, true),
            logger:warning("wasm: snapshot storage: ~p: ~p", [What, Detail])
    end.
