-module(wasm_snapshot_storage).
-moduledoc """
Where snapshot images are kept between node restarts: a behaviour, so you can
keep them in a database, an object store or anywhere else.

A worker that captures an image files it under a key, and the next worker
started for the same guest and options, on this node or after a restart, reads
it instead of running the guest's initialisation again. `wasm_snapshot_store`
does the filing; this behaviour is the storage underneath it. Choose one with
the `snapshot_storage` application setting:

<!-- check: modules my_image_store -->
```erlang
%% sys.config
[{wasm, [{snapshot_storage, {my_image_store, #{table => images}}}]}].
```

`wasm_snapshot_storage_file` keeps images as files and is the default. `none`
keeps nothing.

## What a backend sees

Bytes and keys, nothing else. A key is a binary that names what makes an image
valid (the module, the adapter's version and compatibility key, the image
format). An image is the bytes `wasm:encode_snapshot/1` gives. A backend never
decodes them: the runtime checks every byte it reads back against the module
before it uses any, so a backend is trusted as much as a directory is, and no
more. Anyone who can write your storage can choose what a restored instance
believes; the checks contain that, they do not prevent it.

## The callbacks

`Opts` is the second element of the setting, handed over as it is.

- `get(Key, Opts)` answers `{ok, Bytes}` or `miss`. Any failure is a miss: the
  caller captures instead.
- `put(Key, Bytes, Opts)` keeps the bytes, replacing what the key held. It may
  answer `{error, Why}`; the caller goes on with the image it has in memory.
- `delete(Key, Opts)` forgets the key, and answers `ok` whether it was there.
- `purge(Opts)` forgets every key.

A callback that raises, or answers another shape, is caught and treated as a
miss or a failed store, and logged once. A worker never fails because its
storage did.

<!-- check: modules my_image_store -->
```erlang
-module(my_image_store).
-behaviour(wasm_snapshot_storage).
-export([get/2, put/3, delete/2, purge/1]).

get(Key, #{table := T}) ->
    case ets:lookup(T, Key) of
        [{Key, Bytes}] -> {ok, Bytes};
        [] -> miss
    end.

put(Key, Bytes, #{table := T}) -> true = ets:insert(T, {Key, Bytes}), ok.
delete(Key, #{table := T}) -> true = ets:delete(T, Key), ok.
purge(#{table := T}) -> true = ets:delete_all_objects(T), ok.
```
""".

-callback get(Key :: binary(), Opts :: term()) -> {ok, binary()} | miss.
-callback put(Key :: binary(), Image :: binary(), Opts :: term()) ->
    ok | {error, term()}.
-callback delete(Key :: binary(), Opts :: term()) -> ok.
-callback purge(Opts :: term()) -> ok.
