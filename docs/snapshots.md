# Initialized runtime snapshots

A snapshot is a copy of a guest, taken after its initialisation has finished.
The copy never changes. Restoring it builds a **new** instance that is already
initialized, so you skip the guest's startup and still give each request its
own instance. Use it when a guest takes seconds to start and milliseconds to
run. The main case is an interpreter that parses its standard library on every
request.

An image lives in this node while something holds it. A restart of the keeper
or of the module cache makes it invalid. Capturing it again costs one
`init()`, which for CPython is 90 seconds, so you can also keep an image in a
**file**: see "Keep images across restarts" below.

**Do you need this?** Yes, if a guest takes seconds to start and milliseconds
to run, such as an interpreter. No, for a plugin that starts in microseconds.

**Do you run scripts with `wasm_script_worker`?** Then the worker captures
and restores for you, and you never call the functions on this page. Your
adapter asks for it: see [Skip the startup, if your guest is a
reactor](worker-contract.md#skip-the-startup-if-your-guest-is-a-reactor).
Workers with the same options share one image: see [Run a pool from one
image](scripting.md#run-a-pool-from-one-image).

## The words on this page

| word | what it means here |
| --- | --- |
| **image** | what a capture produces: the guest's memories, globals and tables after initialisation, kept in this node or in a file. A snapshot is the idea; the image is the copy you hold and restore from. |
| **capture** | making an image from a running instance, with `wasm:snapshot/1` or `wasm:snapshot/2`. |
| **restore** | making a new instance from an image, with `wasm:restore/3`. |
| **reactor** | a guest that starts its runtime in one call and then returns, so you can call it again later. |
| **lease** | a mark that a running call holds on an instance. A capture checks that no lease is held, so it knows that no call is running. You never take one yourself. |
| **module claim** | a process's hold on a module in the module cache. While a claim is held, the module stays loaded. An image keeps one, so the module it needs is still there when you restore. |
| **holder** | a process that keeps an image alive. When the last holder is gone and no restored memory uses it, the image is freed. |
| **owner** | the `wasm_snapshot_owner` process that keeps an image's data while it has holders. |
| **keeper** | `wasm_keeper`, the node-wide process that records who holds which memory pages, and charges them to the budgets. |
| **page** | a block of memory. Guest memory grows in 64 KiB WebAssembly pages; a restore shares and copies in 4 KiB pages. |
| **page table** | the list a restored memory keeps of where each of its 4 KiB pages is: in the image, or in its own arena. |
| **arena** | the memory that belongs to one restored instance, where it copies the pages it writes. |
| **page budget** | the node-wide limit on guest memory pages. See [Memory](memory.md). |

Other terms are in the [glossary](concepts.md#glossary).

## Capture one

The guest must be a **reactor**. You cannot capture in the middle of a call,
so a WASI command that exports only `_start` cannot be captured.

```erlang
{ok, Handle} = wasm:load(Bytes),
{ok, Init} = wasm:instantiate(Handle, Imports, #{snapshotable => true}),
{ok, []} = wasm:call(Init, ~"init", []),
{ok, Image} = wasm:snapshot(Init),
ok = wasm:destroy(Init).
```

`snapshotable => true` makes the instance capturable. It creates the lease
counters that let a capture see that no call is running. Ask for it only on
the initialisation instance. An instance without it is refused, and an
ordinary request instance pays nothing for it.

Capture the image only from **trusted** initialisation. Every request restores
the same bytes, so anything that tenant code changed before the capture is
shared with every tenant after it.

`wasm:snapshot/2` takes a `version` and a `compatibility_key` as well: see
[Match an image to a configuration](#match-an-image-to-a-configuration).

## Restore per request

```erlang
{ok, Fresh} = wasm:restore(Image, FreshBindings, #{}),
{ok, Result} = wasm:call(Fresh, ~"handle", [Arg]),
ok = wasm:destroy(Fresh).
```

Build the imports again for each request. A restore rebuilds nothing on the
host side: you supply file descriptors, sockets, clocks and random providers,
and the image contains none of them.

`restore/3` takes no module argument. It uses the module handle the image
kept, so you cannot restore an image onto a different module by mistake. It
also does **not** run the module's start function, because the image already
contains what that function did.

**What a restore costs.** Nothing of the image is copied. A restored memory
reads the image's pages where they are, shared with every other instance
restored from the same image. The first write to a 4 KiB page copies that page
into the instance's own memory. So a restore costs a page table (one 8-byte
entry per 4 KiB of image), and a request costs the pages it writes. A CPython
restore takes about 0.23 ms. The cost moves to memory access: compiled code
finds each page through a lookup, so the guest time of a compiled request is
12% to 49% higher than on a memory of its own.

**Restoring into a native memory.** Ask for one with `memory_opts`, or run
the instance in the [native engine](native-engine.md), which makes memory 0
native for you:

```erlang
{ok, Fresh} = wasm:restore(Image, FreshBindings,
                           #{memory_opts => #{0 => #{kind => native}}}),
{ok, Native} = wasm:restore(Image, FreshBindings, #{execution => native}).
```

A native memory is a copy, not a page table: the restore writes the image's
4 KiB pages that hold data into a region of the instance's own, and shares
nothing. A CPython restore then takes 0.84 ms instead of 0.23, and each live
instance is charged all 640 of its pages and holds 4.5 to 8.5 MB of its own;
[Restore an image into it](native-engine.md#restore-an-image-into-it) has
the comparison. The image is the same either way: an image of an instance on
a native memory restores into a default one, and the other way round.

**Sending an image to another process copies almost nothing.** Its pages are
binaries, and a send shares binaries by reference. A function table that holds
only `null` and the module's own functions is packed into one binary, one
32-bit word per slot, at capture and at load. So it is shared in the same way,
and a restore builds the new table directly from those words. A table that
holds anything else stays a list. Packing changes nothing on disk: the file
holds the same lists as before, and files written earlier still load.

The restored instance is built without applying the module's active data
segments, because the image already contains what they wrote. Their bounds are
still checked against the module's declared minimum, so a module that could
not be instantiated is still refused.

If a write needs a new page and the node page budget cannot give one, the
write fails with `exhaustion` / `memory_limit` before it changes any byte, and
the instance stays usable.

## What an image freezes

Any random value or clock time the guest read before the capture is in the
image, and is shared by every request that restores it. For CPython this
includes the hash seed, which it reads from `random_get` during startup. You
cannot change the seed after the capture: string hashes are already stored
with the old value.

So to get a new seed, capture again. Anything a guest reads from the clock
before the capture is frozen in the same way. If tenants must not share these
values, give each tenant its own image. [Snapshots are
deterministic](design-principles.md#snapshots-are-deterministic) explains why
the runtime works this way.

## Keep an image after its creator exits

A holder is a process. `wasm:snapshot/1` makes the capturing process the first
holder. A holder is removed when its process dies.

```erlang
ok = wasm:acquire(Image),     %% from the process that should keep it
ok = wasm:release(Image).     %% drops this process's holder; always ok
```

Call `acquire` **before** the capturing process exits. In the other order, the
image may be freed first.
`wasm:snapshot_info/1` returns `#{bytes, module, version}`.

If the calling process is not a holder, `wasm:restore/3` makes it one for the
time of the restore and removes it when the restore returns. So N restores
leave no holders behind. Each restored memory keeps the image alive itself
until the memory is freed. That is why its pages stay readable after you
release the image.

## Keep images across restarts

An image lives in memory and is lost when the node stops. For a guest that
takes 90 seconds to start, that is a bad trade. Save it to a file and load it
again after a restart:

```erlang
ok = wasm:save_snapshot(Image, Path),
{ok, Handle} = wasm:load(Bytes),
{ok, Image2} = wasm:load_snapshot(Path, Handle).
```

You pass the module as an argument; the file does not name it. This is the
same protection `restore/3` has, from the other side. A file that does not
match is refused by name; the names are in [When a file is
refused](#when-a-file-is-refused).

If you move images yourself, `wasm:encode_snapshot/1` and
`wasm:decode_snapshot/2` give and read the same bytes without a file, with the
same checks.

Loading puts the file's runs into 64 KiB pages once, and packs its tables
while it decodes them. This takes about 21 ms for a started CPython and 1.0 ms
for QuickJS (`test/audit/PERF.md`, "One image for a pool"). Every restore
after that shares them.

A worker keeps its image for you. When it starts again, on this node or after
a restart, it reads the image instead of capturing. A CPython worker starts in
**under a second** from a stored image, against a hundred seconds when it
captures, and the file is 2.7 MB. The other numbers are in
`test/audit/PERF.md`.

By default the images are files in `images` under your user's cache directory,
`filename:basedir(user_cache, "erlang_wasm")`. To keep them somewhere else,
name a directory:

```erlang
application:set_env(wasm, snapshot_dir, "/var/cache/wasm/images").
```

To keep nothing, turn the storage off:

```erlang
application:set_env(wasm, snapshot_storage, none).
```

The runtime checks the directory before it uses it. A directory you name must
be owned by the node's user and writable by nobody else, and so must every
directory above it. The default directory must also be readable by nobody
else, because an image can hold what a guest read while it started,
configuration included; the runtime makes it that way. A directory that fails
is not used: the node says why once, and every worker captures. Each image
file is readable by its owner only, wherever it is.

The directory has a size limit. When it is full, the oldest files are removed
first:

```erlang
application:set_env(wasm, max_snapshot_dir_bytes, 2 * 1024 * 1024 * 1024).
```

The default is 512 MiB, about 197 CPython images of 2.7 MB each. "Oldest"
means least recently **used**, because reading a file updates its time.

**The directory is trimmed when an image is stored, and at no other time.**
There is no background cleaner. The directory grows only when something writes
to it, so that is the only time it may need trimming. This has two effects: a
node that starts no new worker never trims, and lowering the limit does
nothing until the next capture. `wasm_snapshot_store:purge/0` empties a
directory immediately.

None of this happens unless the adapter supplies a `compatibility_key`. There
is no default and no fallback. An image is a runtime after `init()` ran in a
**particular** environment, and the key is where you put that environment: a
preopened directory, an argument list, environment variables. Without it, two
deployments that differ only in what they preopened would share a file.

**Trust this directory as much as your release.** A snapshot is not code, but
it is guest state loaded into a live runtime. Anyone who can write the file can
choose what a restored instance believes. Every field is checked when it is
read, a table slot can only name a function the module has, and the
decompressed size is limited by the module, not by the file. These checks
contain damage; they do not prove who wrote the file.

## Keep images in a storage of your own

Files on one node's disk are the default. To keep images in a database or an
object store, so that nodes share them or a new machine starts warm, write a
module with the `wasm_snapshot_storage` behaviour and name it in the
`snapshot_storage` setting, with the options it takes:

<!-- check: modules my_image_store -->
```erlang
%% sys.config
[{wasm, [{snapshot_storage, {my_image_store, #{table => images}}}]}].
```

A storage sees keys and bytes, nothing else. It has four callbacks, and each
gets the options last:

- `get(Key, Opts)` answers `{ok, Bytes}` or `miss`.
- `put(Key, Bytes, Opts)` keeps the bytes, replacing what the key held, and
  answers `ok` or `{error, Why}`.
- `delete(Key, Opts)` forgets the key.
- `purge(Opts)` forgets every key.

This one keeps them in an ETS table, which is enough for a test:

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

A callback that raises, or answers another shape, counts as a miss or a
failed store, and the node says so once: a worker never fails because its
storage did. The runtime checks every byte it reads back against the module
before it uses any, so a storage is trusted exactly as much as a directory:
whoever can write it can choose what a restored guest believes.

## Declare what your imports hold

Every import module named in the bindings must have an entry in
`snapshot_hooks`, or the capture is refused. A module with no entry is
treated as unknown, and an unknown module is refused.

```erlang
Opts = #{snapshotable => true,
         snapshot_hooks =>
             #{~"env" => stateless,
               ~"wasi_snapshot_preview1" => wasi_preview1:snapshot_hook()}}.
```

Use `stateless` for a module that keeps no state. A module that keeps state
supplies a map of three funs, of this type:

```erlang
-type hooks() ::
        #{eligible := fun((wasm:instance()) -> ok | {error, wasm_error:error()}),
          capture  := fun((wasm:instance()) ->
                              {ok, Kept :: term()} | {error, wasm_error:error()}),
          restore  := fun((wasm:instance(), Kept :: term()) ->
                              ok | {error, wasm_error:error()})}.
```

`Kept` must be portable: binaries, numbers, atoms, lists, tuples, and maps of
those. A pid, port, reference or fun makes the capture fail, because it has a
meaning only in this node at this moment.

## Match an image to a configuration

An image is valid only with the imports and capabilities it was captured with.
Describe them with a key. A restore with a different key is refused before
anything is copied.

```erlang
{ok, Image} = wasm:snapshot(Init, #{version => ~"2",
                                    compatibility_key => Key}),
{ok, Fresh} = wasm:restore(Image, FreshBindings,
                           #{compatibility_key => Key}).
```

Build the key from values that are the same in two runs of the same
configuration: the module identity, the ABI, the name and type of every
import, and the capability configuration as declared. Do not use a closure, a
newly spawned pid or a path made for one request. These change every time, so
the key would never match itself.

Put in it, too, what the guest reads from its host while it initialises:
configuration, a file, an environment variable. The image holds what it read,
and a key without it lets an image captured with one configuration be
restored with another. A worker files its image under this key, so an adapter
that cannot name what its initialisation read gives `undefined`, and its
image is never filed; [Writing an
adapter](worker-contract.md#skip-the-startup-if-your-guest-is-a-reactor) says
the same.

## Limit their size

```erlang
application:set_env(wasm, max_snapshot_bytes, 512 * 1024 * 1024).
```

This limit is for the whole node, in bytes, charged once at capture or load.
The default is `infinity`, which means no limit (not that snapshots are off).

It charges the **retained** size, the middle row of [One image, three
sizes](#one-image-three-sizes): 64 KiB for every page that holds data, and 8
bytes for every page of address space. The charge stays while the image is
held, **or** while any memory restored from it still exists, including one
that another instance imported, because those memories read its pages.

It counts images, not workers. Workers started with the same adapter and
options share one image, charged once. A worker with other options loads its
own copy and is charged for it.

A restore is not charged again. What a restored memory allocates (its page
table and the pages it writes) is charged to the node page budget, and
`max_memory_pages` limits its size, as for any memory.

## Snapshot a component

A component is several core instances linked together, plus the host's
tables. `wasm_component:snapshot/2` captures all of its cores at once, and
`wasm_component:restore/3` builds the component again at that point: it
replays the same link, and lays each core from the image instead of
instantiating it. Use it the way you use a core snapshot, for a component
whose start is expensive.

Instantiate it with `snapshotable => true`, initialise it, then capture it.
Name every interface it imports from outside itself in `snapshot_hooks`:
an import nobody declared refuses the capture, as for a core snapshot.

```erlang
O1 = #{stdin => <<>>},
{ok, I} = wasm_component:instantiate(Bin, wasi_preview2:command(O1),
                                     #{snapshotable => true}),
{ok, Image} = wasm_component:snapshot(
                I, #{snapshot_hooks => wasi_preview2:snapshot_hooks()}),
ok = wasm_component:destroy(I).
```

Restore it for each request with that request's imports. If the guest took
its stdio streams or a preopened directory during init, give the request's
`host_remake`: it makes them again from the request's own configuration,
under the handles the guest holds.

```erlang
O2 = #{stdin => <<"hello">>, stdout => fun(_Bytes) -> ok end},
{ok, R} = wasm_component:restore(Image, wasi_preview2:command(O2),
                                 #{host_remake => wasi_preview2:host_remake(O2)}),
ok = wasm_component:destroy(R).
```

The image keeps the component's own resources and its handle counters, so a
handle the guest dropped before the capture is never given again. A composed
component is captured too: each nested component restores where the
composition instantiates it, and its bridges are built again. What a component
capture refuses is in [What a component capture
refuses](#what-a-component-capture-refuses).

### Keep a component image in a file

Save a component image and load it again after a restart, as a core image:

```erlang
ok = wasm_component:save_snapshot(Image, Path),
{ok, Image2} = wasm_component:load_snapshot(Path, Bin).
```

You pass the component, its bytes or what `wasm_component:prepare/1` gave; the
file does not name it, and another component's file is refused.
`encode_snapshot/1` and `decode_snapshot/2` give and read the same bytes
without a file, and a worker files a component's image in the storage the
`snapshot_storage` setting names, as it files a core image.

Loading builds each core again through the module cache and checks the image
against what this component builds before any page is laid:

- **The path.** A component's imports decide whether its entry core alone is
  built or every core is, through its link. The image records the path it was
  captured on, and `wasm_component:instantiation_paths/2` tells you which a
  set of imports chooses. A restore whose imports choose another path is
  refused with `snapshot_wrong_shape`, and one missing an import with the
  same `unresolved_import` instantiating would give.
- **Each core.** The image holds one part per core, in the order the path
  builds them; each part must be the module built in its place.
- **Each value.** Every value is checked as a core file's are, a reference to
  another core of the component included, and every resource type must be
  one the component defines.

A file holds only what it can say exactly. An image is refused at save, with
`snapshot_not_representable`, when it holds an option a component image does
not keep, a host entry whose origin is not a WASI stdio stream or preopen,
or a compatibility key holding an atom other than `true`, `false`,
`undefined` and the names the runtime's own values use, such as `null`.

**A worker checks the path at lookup too.** A worker files the image under its
adapter's key, and at its next start compares the paths of the image it finds
with the ones its capture would choose now. An image of other paths is
deleted and captured again, once, before any request; otherwise a request
whose imports choose the old paths would be served state no capture can make
any more. A request whose restore is refused gets its error, and the image
stays for the next one.

## Reference

### One image, three sizes

"The size of an image" can mean three things, and they differ by up to 15x.
This page always says which one it means. For a started CPython:

| | | what it is limited by, or used for |
| --- | ---: | --- |
| the address space it covers | 41.9 MB | what a restore writes into, limited by `max_memory_pages` |
| what it **retains** in memory | its pages that hold data | `max_snapshot_bytes`, and the `bytes` value of `wasm:snapshot_info/1` |
| the **file** on disk | 2.7 MB | `max_snapshot_dir_bytes` |

They differ because an image keeps only the 64 KiB pages of each memory that
are not all zeros, and a started interpreter is mostly zeros. The file keeps
only the non-zero runs of those pages, compressed.

### How an image moves

```text
  initialisation instance, snapshotable => true
        |
        | wasm:snapshot/1
        v
  image: memories, globals, tables         wasm:save_snapshot/2
    a wasm_snapshot_owner process  ----------------------------> file
    holds the module claim and              wasm:load_snapshot/2
    the keeper record of its pages <---------------------------- file
        |
        | wasm:restore/3, once per request, start function not run
        v
  fresh instance; its memory is a page table over the image
    untouched page   read from the image, shared by every restore
    written page     copied once into the instance's own arena
  or, for a native memory, a copy of the image's pages that hold data
        |
        | wasm:destroy/1
        v
  the private pages are freed; the image stays while anything holds it
```

The owner process lives as long as some process holds the image. The keeper
keeps the image's pages charged until the last memory restored from it is
freed. A worker does the file part for you, through `wasm_snapshot_store` and
the storage the `snapshot_storage` setting names.

### What a capture refuses

Each refusal is an error value of class `invalid`, except `busy`, which is
`link`, with the kind below.

| refused | kind | why |
| --- | --- | --- |
| an instance without `snapshotable => true` | `not_snapshotable` | nothing can prove that no call is running on it |
| an instance built from `wasm:compile/1` | `module_not_loaded` | the image needs the cache handle to know its module, and there is none |
| a call running on the instance, in any process | `busy` | an image cannot hold a call stack |
| an imported memory, table or global | `imported_state_not_snapshottable` | an image cannot record that it is shared with another instance |
| a shared memory | `shared_memory_not_snapshottable` | same |
| a non-empty object store | `heap_not_snapshottable` | GC state is not captured |
| a reference to another instance | `foreign_reference_not_snapshottable` | it would restore into something already gone |
| an import module with no hook | `import_not_snapshottable` | unknown means no |
| a WASI descriptor opened during `init()` | `wasi_descriptor_not_snapshottable` | a live file cannot be rebuilt |

The WASI hook allows exactly the starting set: stdio and the preopens the
configuration built. It sees open descriptors, not numbers a guest copied into
its own memory. So it guarantees that "nothing outside the starting set is
open", not that "the guest keeps no descriptor number".

On a snapshotable instance, `wasm:extern/2` is always refused, and
`wasm:write_memory/3` takes a lease, so neither can change an image while a
capture reads it. `wasm:destroy/1` during a capture still returns `ok`, and
takes effect when the capture finishes.

A restore is refused with `snapshot_incompatible` when its
`compatibility_key` differs from the image's, and with
`snapshot_invalidated` when the image's last holder is gone. A restored
memory is of the kind `memory_opts` asks for, the default unless you ask,
whichever kind the image was captured from. A kind that cannot be had is
refused with `snapshot_memory_kind` before anything is built: a kind the
runtime does not have, `native` for a 64-bit memory (reason `memory64`),
and `native` where the memory library is not built (reason
`unavailable`). A restore with `execution => native` is refused as
`wasm:instantiate/3` refuses it; see [The native
engine](native-engine.md#when-it-is-refused).

### What a component capture refuses

| What the instance holds | Kind |
| --- | --- |
| an import no hook declares, such as any `wasi:nn` import | `import_not_snapshottable` |
| a host resource with no origin: a file, a socket, an opened subdirectory | `host_resource_not_snapshottable` |
| a stream that changed since it was made, such as one with a write permit outstanding | `host_resource_not_snapshottable` |
| a resource the host holds | `resource_held_by_host` |
| a resource from another component | `remote_resource_not_snapshottable` |
| a task frame with work in it, or a thread | `async_frame_open`, `threads_live` |

### When a file is refused

`wasm:load_snapshot/2` refuses a file by name, among them
`snapshot_corrupt`, `snapshot_truncated`, `snapshot_wrong_module`,
`snapshot_wrong_shape`, `snapshot_too_large`, `snapshot_unknown_atom` and
`snapshot_abi_mismatch`. A worker treats all of them as "no image" and
captures.

`wasm_component:load_snapshot/2` refuses with the same names, and for its own
reasons: another component's file is `snapshot_wrong_module`, as is a part
that is not the module built in its place; an image built on another path,
or with another number of parts than its path builds, is
`snapshot_wrong_shape`; a file written under another component image ABI is
`snapshot_abi_mismatch`; and a resource of a type the component does not
define is `snapshot_invalid_value`. A save of what a file cannot hold is
refused with `snapshot_not_representable`.

A table that decodes to neither a list of entries nor whole 32-bit words is
`snapshot_corrupt`. A table that names a function the module does not have
is `snapshot_invalid_value`. A file with more or fewer globals or tables than
the module defines, or a table smaller than its minimum or larger than its
maximum, is `snapshot_wrong_shape`.

A file's memories are checked against the module before any page is built:
there must be as many as the module defines, each within its declared limits,
or the file is `snapshot_wrong_shape` too, and each memory's runs must be in
order, not overlapping, and inside the memory. An image over
`max_snapshot_bytes`, or a memory that maps more than 2^20 pages, is refused
as `exhaustion` / `snapshot_budget`. The node page budget is not used when
loading. A sparse image loads even on a node too small to hold its whole
address space, and its restores pay only for what they write.

## Read this next

[The compiled tier](compiled-tier.md), which makes a guest run faster, where
snapshots make it start faster.
