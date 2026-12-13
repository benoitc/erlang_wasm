# Memory

This page explains how the runtime stores a guest's linear memory, how a
restored memory shares its snapshot image, and how the runtime counts pages
for the whole node. Read it before you change `wasm_memory`, `wasm_keeper`,
`wasm_engine` or `wasm_snapshot`, or any code that reserves, grows or frees
pages. The storage format was chosen by measurement. The page counting is what
stops one guest from using all the memory of the node.

## The words on this page

| word | what it means here |
| --- | --- |
| **linear memory** | the array of bytes a WebAssembly guest reads and writes. It grows in **pages** of 64 KiB. |
| **chunk** | one `atomics` array holding part of a linear memory. |
| **snapshot** | a saved copy of an instance's state, taken so that new instances can start from it. See [Snapshots](snapshots.md). |
| **image** | what a capture produces: the guest's memories, globals and tables, kept in this node or in a file. This page is about its memory pages, which are read-only and shared by every memory restored from it. |
| **restore** | making a new instance from a snapshot instead of running the guest's start-up code again. |
| **page table** | a small `atomics` array, one entry per 4 KiB page, that says where each page of a restored memory is now: still in the image, or in a private copy. |
| **arena** | the private 4 KiB copies of the image pages that one memory has written to. |
| **slot** | one 4 KiB place in the arena. |
| **keeper** | `wasm_keeper`, the process that records which process holds each memory, table or image. |
| **holder** | something whose existence keeps a resource alive, written as a token such as `{instance, Id}`. |
| **page budget** | the maximum number of pages the whole node may use for memory the Erlang VM cannot see. |

## Memory is chunked atomics arrays

Linear memory is a tuple of `atomics` arrays, not a binary and, unless you
ask for the `native` kind, not a NIF.

- A binary cannot be mutated in place, so every store would copy the page.
- `atomics` is mutable in place and word-addressable,
  and it is an OTP built-in, so memory needs no native code of its own.
- Chunking keeps `memory.grow` from copying the whole memory: growth appends a
  chunk to the tuple.

The cost is that a narrow store is a read-modify-write: about 9.6 to 19
nanoseconds against 4.8 for a plain `atomics:get`. An aligned i64 store is one
`put`; an access spanning two words takes a slower path.

A bulk operation moves whole words. `wasm:read_memory/3`,
`wasm:write_memory/3`, `memory.copy`, `memory.fill` and `memory.init` make
one `atomics` call for each 8-byte word they read and one for each word they
write. A word that the range covers only in part, at either end, is read
once, changed and written once. A read of 512 bytes or more reads four
words at a time, so it may read up to three words more at each end, six at
most; it builds its binary with a binary comprehension, which OTP 29.1 and
29.2 both append to in place, four words at a time, and answers the part of
it the read asked for.
When the source and the destination of a copy are not aligned alike,
which means their addresses differ by a number of bytes that is not a
multiple of 8, the copy reads up to 4 KiB of the source into a binary, then
writes it out word by word.

Four cases check the bulk operations. Run them before you change one:

- `wasm_prop_SUITE:bulk_ops_match_model` and
  `wasm_paged_memory_SUITE:every_bulk_alignment_agrees_with_a_binary`
  compare every path, at every alignment, with a plain binary.
- `wasm_paged_memory_SUITE:a_bulk_operation_touches_each_word_once` counts
  the `atomics` calls, and fails when an operation reads a word it needs, or
  writes a word it changes, more than once, or when a long read reads more
  than six words past its ends.
- `wasm_paged_memory_SUITE:a_read_grows_its_binary_without_copying_it`
  fails when a read of 4 KiB or more makes binaries of more than 64 bytes
  beyond its length, or builds 64 heap words or more. A loop of
  `<<Acc/binary, ...>>` appends fails it on every OTP release: up to OTP
  29.1 its binary keeps room to grow, and OTP 29.2, which removed the
  compiler pass that appended to it in place, builds a binary term at each
  append. The suite runs the reads on a node of their own, because cover
  compiles the module in a way that builds each step of a comprehension
  separately.

A NIF is not the default. It puts the sandbox boundary in C, where a bug is a
node crash rather than a trap, and the pure Erlang version is what makes the
safety claims checkable. The optional `native` kind keeps a memory's bytes in
one; see [A native memory](#a-native-memory).
`wasm_prop_SUITE:memory_matches_model` runs random sequences of load, store,
fill, copy and grow against a plain binary model, and
`native_memory_matches_model` and `native_bulk_ops_match_model` run the same
sequences on a `native` memory.

## Chunk size

A chunk is sized to the memory, not fixed. `chunk_shift/1` takes the initial
size, clamps it to between one 64 KiB page and 1 MiB, and rounds up to a power
of two, so address decoding stays a shift and a mask against `#mem.shift`.

```text
  initial pages   chunk
  0 or 1          64 KiB
  3               256 KiB
  16 or more      1 MiB
```

A memory that can never grow, because its maximum is its size, is one chunk
when that size is a power of two above 1 MiB, up to 4 GiB:
`single_chunk_shift/2`.
Nothing is ever appended to it, and compiled code then reaches the whole
memory with one bounds test an access instead of a cache entry per 64 KiB
(for a memory the host hands in, one cache entry over all of it). Without
that, a guest that works across more than two 64 KiB blocks at a time, like
the emulator inside a kernel with a fixed amount of RAM, leaves the inline
path on half of its accesses. A memory the module keeps to itself, starts
within one chunk and never grows is reached the same way.

With a fixed 1 MiB chunk, a module that declared one page used 1 MiB. That is
16 times too much, and it was most of the memory one instance used (1080 KB,
against 11 KB for its process).

A restored memory takes its chunk size from the image instead. It uses the
largest chunk size, up to 1 MiB, that divides the image size exactly. So the
image region ends on a chunk boundary, and growth adds whole chunks after it.

Generated code reads `#mem{}` by literal field index.
`wasm_core_SUITE:the_memory_field_indices_match_the_record` pins those indices
to `wasm_memory:field_indices/0`. If you add a field to `#mem{}`, that test
fails, instead of memory being corrupted without any error.

## A native memory

`wasm_memory:kind/1` says how a memory holds its bytes. The default,
`words64`, is everything above. A `native` memory keeps its bytes in a region
the optional memory library owns (`wasm_mem_nif`), and every access goes
through that library. You get one only when you ask for it, and only where
the library is built. `rebar3 compile` builds it when there is a C compiler,
on Linux, macOS and the BSDs, as it builds the file NIF
([Check which backend you have](wasi.md#check-which-backend-you-have));
`WASM_NIF=off` leaves both out. `wasm_mem_nif:available/0` says whether this
node has it:

```erlang
{ok, Mem} = wasm_memory:new(1, 16, #{kind => native}),
native = wasm_memory:kind(Mem).
```

**When to use it.** For a guest that runs compiled, if you accept what it
trades, below. On the default kind a word at or past 2^59 is a bignum, and a
guest like an emulator pays for that on most accesses: unkernel_beam's
kernel ran an offline package lookup 10% faster on a `native` memory, in
0.6 GB of resident memory instead of 1.2 GB. Guests of 32-bit values gain
too, each run from a unit built for the kind: QuickJS ran a script in 0.70
of the time and SQLite answered a point select in 0.66 of it
(`test/audit/PERF.md`, "A native memory under QuickJS and SQLite").

**What you trade.** For this memory the bounds of an access are checked by C
code, and a defect in that code is a crashed node where a defect in
`wasm_memory` is a trap. The library is small, every access checks against the
published size without computing an end that can wrap, and it runs under
AddressSanitizer, UndefinedBehaviorSanitizer and ThreadSanitizer in CI. That
is still less than the default kind gives you, so keep the default for guests
you do not trust unless you have decided otherwise.

**A WASI command or handler.** `wasi_preview2:run_command/3` and
`run_serve/3`, and their 0.3 forms, take `memory => native` and make each
core module's first memory of that kind; see
[Run a command component](wasi-0-2.md#run-a-command-component). A guest
whose memory is shared is refused, as above.

**Compiled code.** A unit is built for one kind of memory. Build the one for
this kind with `wasm:precompile(Handle, #{memory => native})`, and name its
file with `wasm_unit_file:name/2`. A unit of one kind running on a memory of
the other still answers right, through the slower helper path. On a node
without the library, `wasm:preload/1` answers `{miss, no_memory_library}` for
a `native` unit.

**An instance that runs natively.** An instance made with
`execution => native` gets this kind for memory 0 without asking, because
the native engine reads the guest's memory directly; see
[The native engine](native-engine.md).

- The whole range up to the maximum is reserved when the memory is made, so
  the region never moves. Pages are mapped as the memory grows.
- It is refused, with `{error, {memory_kind, native, Why}}`, for a shared
  memory (`shared`), for a 64-bit memory (`memory64`) and where the library
  is not built (`unavailable`).
- Made from a snapshot image, it is a copy: the region starts as zeros, and
  only the image's 4 KiB pages that hold data are written into it. It holds
  none of the image's pages, so the keeper charges all its pages as for any
  native memory, where a default memory laid over the image shares them. A
  started CPython is 640 pages charged and 4.5 to 8.5 MB of memory of its
  own per live instance; see [Restore an image into
  it](native-engine.md#restore-an-image-into-it).
- `wasm_memory` checks the bounds of each access against the published size
  before it calls the library, so a trap carries the same `addr`, `size` and
  `limit` as on a default memory. The library checks again. An access that
  loses a race with the memory's release is the same trap.
- Its handle keeps no size and no chunks. The size is in a cell every handle
  reads, so a handle taken before a growth sees it.
- The keeper charges exactly its pages: one page for each page of the memory,
  no page table and no arena.

**Growth** is the same two stages as for any memory, and the keeper is what
makes the new pages reachable:

```text
  wasm_memory:grow/2, in the growing process
    wasm_keeper:grow_begin/4        check every limit, charge the pages
    wasm_mem_nif:grow_stage/2       map the pages; nothing is reachable yet
    wasm_keeper:grow_commit/3
      wasm_mem_nif:grow_publish/2   in the keeper: a lock and a store
      the size cell, then the end of the transaction in the row
```

A grower that dies before the commit leaves the size where it was. The keeper
gives the charge back, and the pages it mapped stay unreachable until a later
growth uses them or the memory is released. A keeper killed in the middle of
a commit leaves the growth in the row. A grower that is still alive asks the
next keeper again, and the growth completes. For a grower that is not, the
next keeper keeps the growth when the region is already at the new size, and
gives it back when it is not.

**Release** happens when the keeper drops the last holder:

```text
  wasm_keeper, dropping the last holder
    mark the row as retiring
    wasm_mem_nif:retire/1           the size is 0 from here on, in every handle
    spawn a process                 when there are pages to give back
      wasm_mem_nif:finish_release/1 give the pages to the operating system
    delete the row, give the charged pages back
```

Giving the pages of a large region back takes time, so it never runs in the
keeper. It gives them back 16 MiB at a time: on Linux the operating system
holds the node's memory-map lock while it frees pages, and every thread that
maps memory or touches a new page waits for it, schedulers included. A handle
you kept past the release reads a size of 0, and every access through it is
an out-of-bounds trap.

`wasm_native_kind_SUITE` checks all of this through `wasm_memory` and through
an interpreted instance. `wasm_native_memory_SUITE` checks the library alone.

## Atomic instructions and `wait`

The threads proposal's atomic instructions run on the same chunks. Read this
before you change `wasm_memory`'s atomic paths or `wasm_wait`. What the
proposal covers, and how you create agents, is in
[Features and conformance](features.md#threads).

**The storage was already atomic.** Linear memory is chunked `atomics` arrays,
so an eight-byte aligned atomic load is the same single `atomics:get` an
ordinary one is. Narrower accesses are a *field* of a 64-bit word, so writing
one means reading the word, replacing the field and writing it back; those go
through `atomics:compare_exchange` and retry. A read-modify-write is that same
loop with the arithmetic inside it, and this makes it one indivisible step,
not a load and a store that usually work.

**`wait` is a `receive`.** Other runtimes use a futex, which has a well-known
risk: a waiter must check a value and then sleep, and a notify that arrives
between those two steps wakes nobody. Here the waiter registers *before* it
re-reads the value, so a notify arriving afterwards lands in its mailbox and
`receive` finds it either way. A mailbox is a queue, not a signal that can be
missed. This is the one part of the proposal that the BEAM makes easier, not
harder.

**Nothing reorders.** `atomics` is sequentially consistent, so `atomic.fence`
has nothing to do and the relaxed memory model the proposal permits is not
exploited. An implementation that reordered would be faster, but ordering bugs
in guest programs could then not be reproduced.

## A restored memory shares its image

A memory restored from a snapshot has two regions. An address below
`img_bytes` is found through the page table over the image. An address at or
above it is found in the ordinary chunks that growth adds.

```text
  address 0                     img_bytes                       size
  |-------- image region ---------|-------- growth chunks --------|
     page table over the image       ordinary atomics chunks
```

The `#mem{}` fields involved:

| field | what it holds |
| --- | --- |
| `chunks` | the chunk tuple; chunks under the image are the atom `image` |
| `shift` | log2 of the chunk size |
| `img_bytes` | size of the image region; `0` for a memory with no image |
| `image` | one immutable 64 KiB binary per page, or `zero` |
| `tab` | the page table: one `atomics` entry per 4 KiB page, plus two |
| `arena` | the arena chunks this handle has seen |

Each image field is set once, when the memory is made, and never changes in
any handle. Only the contents of the arrays change. For a memory with no
image, all of this costs one extra comparison per access.

```text
  image (shared)        page table (per memory)       arena (per memory)
  +--------------+      +---+---+---+---+---+         +-------------------+
  | 0: <<64 KiB>>|<-----| 0 | 0 | E | 0 |...|         | chunk 1, 16 slots |
  | 1: zero      |      +---+---+-|-+---+---+         | chunk 2, 32 slots |
  | 2: <<64 KiB>>|                |                   | ...               |
  +--------------+                +------------------>| slot: 4 KiB copy  |
                                                      +-------------------+
  entry 0  page is still the image's: read its binary, or 0 for `zero`
  entry E  arena chunk E bsr 16, slot E band 16#FFFF
```

What happens on an access:

```text
  read in the image region
    entry = tab[page]
    0  -> bytes out of the image binary
    E  -> the slot in the arena

  first write to page P
    1. claim a slot; if the arena is full, extend it through the keeper
    2. copy the image's 4 KiB of P into the slot (skipped for zeros)
    3. compare_exchange(tab[P], 0, E)
         ok          P is private from now on
         another E'  another writer won; use E', this slot is abandoned
```

- **The image** is built once at capture or load and shared by every memory
  restored from it.
- **An entry goes from 0 to a slot once**, by `compare_exchange`, and never
  changes again.
- **The arena** grows in chunks of 64, 128, 256 and 512 KiB, then 1 MiB each.
  So a memory that writes little uses little memory, and a memory that writes
  a lot does not become thousands of small arrays. A CPython request writes
  256 pages: that needs five arena chunks, so five keeper transactions.
- **Three ordering rules make it safe.** They work because `atomics`
  operations are ordered with each other. An arena chunk is published before
  any slot in it is claimed. A slot is filled before it is published in the
  table. A reader only uses a slot that it found published.
- **A write is prepared first.** Every image page that a write touches is made
  private before any byte changes. So if the budget refuses the write part
  way, nothing that anyone can read has changed.
- **Nothing is invalidated.** A slot and a growth chunk never move.

Some writes can publish arena chunks: a host write, a bulk or vector
instruction, `wasm:write_memory/3`. They return an updated handle through
`wasm_memory:store_r/4` or `wasm_memory:refresh/1`. You may ignore it and keep
the old handle. The old handle still reads the new chunks through the
published cell, only more slowly.

The constants are fixed, not options. `test/audit/ATTEMPTS.md`, "Shared image
pages: what was left out, and the constants", has why each is what it is.

The page table replaced an older design, restore recycling. Recycling kept the
chunks of a destroyed instance in each process, and marked every store to know
which chunks to rewrite. The page table shares one image between all restores
in the node, copies only what a request writes, and adds no mark to stores.

A native version was also built and measured: it maps the image into memory
and lets the operating system copy a page when it is first written. It was
not adopted for now: `test/audit/ATTEMPTS.md`, "Restored memory in an
mmap region: B, deferred", has the numbers and what would reopen it.

## The translation cache

Generated code reaches memory 0 through a two-entry cache of translations,
so that an access does not find its chunk, or in a restored memory read the
page table, every time. An entry covers a 64 KiB block on a memory with no
image, which is every memory that was not restored, the whole memory when
that memory is one chunk, and a 4 KiB page on a restored one, whose untouched
pages sit in the page table one by one. A memory the module defines and that
is one array for its whole life has no cache: see [the internals
page](compiled-tier-internals.md#the-translation-cache). It only
caches translations to an array (a private slot or a growth chunk). Neither
of these ever moves, so no entry ever becomes wrong.
If you change the code generated for a memory access, read "The translation
cache" in [Compiled tier
internals](compiled-tier-internals.md#the-translation-cache).

## The keeper: who holds what

`atomics` arrays live outside the process heap, so `max_heap_size` cannot see
them. Every page is reserved before it is allocated, and `wasm_keeper` records
who holds it.

Each resource has a stable id and a **set of holder tokens**, not a count.
Removing a token that is not in the set does nothing, so releasing twice is
harmless. The resource is freed when the set is empty.

```text
  token            held by                      removed by
  {instance, Id}   an instance that created     wasm:destroy/1, or its
                   or imported it               builder exiting
  {process, Pid}   a standalone resource        wasm_memory:free/1, or Pid
                                                exiting
  manual           a standalone thread-shared   wasm_memory:free/1 only
                   memory
  {build, Ref}     an instantiation in          transfer/3 on success,
                   progress                     discard/1 on failure, or
                                                its builder exiting
  {snapshot, Id}   a snapshot image, through    the snapshot's last holder
                   its owner process            releasing it or exiting
```

```text
  keeper row: memory M
    logical 20 pages   charged {table, growth, arena}
    holders {instance, I1}  {instance, I2}

    destroy(I1)            drop {instance, I1}; set not empty, keep
    I2's builder killed    monitor fires; drop {instance, I2}
                           set empty: free M, give its charged pages back

  keeper row: image Img
    bytes N            holders {snapshot, Id}
    memories restored from Img, counted by the keeper

    reclaimed when {snapshot, Id} is gone AND no restored memory remains
```

- **When a process dies, its tokens are removed.** A process killed with
  `exit(Pid, kill)` runs no cleanup code, and a worker timeout kills this way.
  So every token names the process whose death removes it, and the keeper
  monitors that process.
- **One row, one write.** Every change to the pages a memory is charged is one
  `ets:insert` of its row. The row also records the change that is not
  finished yet: a growth or an arena extension, named by an operation id that
  the caller made. If the keeper is killed between two steps, the table holds
  either the old row or the new one. When the keeper restarts, it reads the
  row and finishes or undoes the change.
- **Growth has two stages.** First the keeper checks and reserves the pages
  (`wasm_keeper:grow_begin/4`). Then the growing process allocates the chunks,
  outside the keeper. Last, the keeper saves the chunk tuple and the size
  together. Two processes growing at the same time wait in turn instead of
  failing, because `memory.grow` must return -1 only when the budget is really
  used up.
- **The keeper's table decides the size.** `wasm_memory:free/1` gives back the
  size the memory has now, not the size it had when its handle was made.

The node page counter and the snapshot byte counter are only caches. The
keeper rebuilds them from the rows every time it starts.

The rows go when the `wasm` application stops, and an instance made before the
stop is no longer counted. So after the next start it cannot grow, and a call
that reaches its wasm tables or shared globals traps with `runtime_stopped`.
Its memory is freed when its owner drops it.

## Who owns what, and who frees it

A restored memory involves four things with different owners: the image, the
image's owner process, the memory's own arrays and the keeper's rows. This is
how they fit, and what each event frees:

```text
  wasm_snapshot_owner, one process per image
    holders: the process that captured or loaded the image, then every
             process that called wasm:acquire/1
    |
    | holds {snapshot, Id}
    v
  keeper row: image                         image (a term)
    Bytes, counted in max_snapshot_bytes      one binary per 64 KiB page,
    restored memories: N                      read in place, never written
         ^                                           ^
         | each restored memory counts once          | reads
         |                                           |
  keeper row: memory M                      memory M (one instance's)
    charged: page table + growth + arena      page table: one entry per
    holders: {instance, I}, ...                 4 KiB page
                                              arena: private 4 KiB copies
                                              chunks: growth past the image

  wasm:destroy(I), or the process that owns I exits
    -> the keeper drops {instance, I}. If M has no holder left, its
       charged pages go back to the node budget, and N goes down by one.
  the last process holding the image calls wasm:release/1, or exits
    -> the owner gives back its module claims, drops {snapshot, Id}
       and exits.
  no {snapshot, Id} left and N = 0
    -> the keeper removes the image row; Bytes go back to
       max_snapshot_bytes.
```

- **The image can outlive its owner.** A memory restored from it still reads
  its pages, so the keeper keeps the image row until the last such memory is
  gone. This is how a runner can finish a request after its worker stopped.
- **The keeper owns the counting, not the bytes.** The `atomics` arrays and
  the page binaries are freed by the Erlang VM when no process holds a term
  that refers to them. The keeper's rows decide what the node budget and the
  snapshot budget count.
- **A memory without an image** has no page table and no arena: only its
  chunks, charged to the node budget, and the same holder rule.

## The node page budget

`wasm_engine` holds the node-wide counter and the cap:

```erlang
wasm_engine:set_page_limit(16384),          % 1 GiB, the default
#{pages_in_use := N} = wasm_engine:stats().
```

- It counts the memory the BEAM cannot see that grows with the guest: linear
  memory and the object store of the garbage collector (see [GC](gc.md)).
  Tables are bounded by their declared maximum and `table_grow_limit`, not by
  the budget.
- It is for the whole node, not for each instance, because a thousand small
  instances are as dangerous as one large one.
- Reading it is a lock-free `atomics:get`. It changes only inside a keeper
  transaction, together with the row that says whose pages they are.
- It can show more than the limit. The object store is measured after its
  pages are already used, so `wasm_engine:charge_pages/1` records pages
  already spent. While the node is over the limit, every
  `wasm_engine:reserve_pages/1` is refused. The limit controls what a guest may
  take next, not what it has already taken.

## Charged pages and logical pages

A memory's keeper row keeps two numbers apart:

| | what it is | what bounds it |
| --- | --- | --- |
| logical pages | what the guest sees | `max_memory_pages`, declared max |
| charged pages | page table, growth chunks, arena | the node page budget |

For a memory restored from an image of `I` pages, the charge is:

```text
  table   ((I * 16 + 2) * 8) bytes, rounded up to whole 64 KiB pages
  growth  chunks allocated past the image, in pages
  arena   the arena chunks, reserved or published, in pages
```

The image's own pages are not charged to the node budget. They are counted
in bytes against `max_snapshot_bytes` instead.

A `native` memory restored from the same image is charged its logical pages,
all `I` of them and its growth, because it holds a copy rather than reading
the image's pages.

## The snapshot byte budget

An image has its own keeper row. When it is captured or loaded, its size in
bytes is counted against the application setting `max_snapshot_bytes`
(default `infinity`). If that goes over the limit, the capture fails with a
`snapshot_budget` exhaustion error.

```erlang
application:set_env(wasm, max_snapshot_bytes, 512 * 1024 * 1024).
```

The bytes stay counted until the snapshot's holder is gone and no memory
restored from it remains, because those memories still read its pages.

## Read this next

[Snapshots](snapshots.md) for how you use images and restores, and the
`wasm_memory` and `wasm_keeper` module docs for the code.
