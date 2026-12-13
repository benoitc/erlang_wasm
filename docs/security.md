# Security model

This page tells you what the runtime protects you against, and what you must
handle yourself. Read it before a module you did not write handles requests
from users. Start with the checklist in "Run untrusted code". After it, the
list in "What you are still responsible for" is the important one.

**Do you need this?** Yes, before you run any module you did not write.

## The words on this page

| word | what it means here |
| --- | --- |
| **sandbox** | the limits that keep a guest module away from everything you did not give it. |
| **linear memory** | the guest's own memory: one array of bytes, stored in `atomics`, outside any process heap. |
| **object store** | where garbage-collected guest objects (structs and arrays) live: rows in an ETS table. |
| **atom table** | the node-wide table of Erlang atoms. An atom is never freed. |
| **trap** | the guest stopped on an error the specification defines. You get it as a value. |
| **page budget** | the node-wide limit on linear-memory pages, set with `wasm_engine:set_page_limit/1`. |
| **fuel** | a work budget: the guest stops when it has done that much work. |
| **worker** | a process that owns an instance and can be killed when a call takes too long. See [Using workers](worker.md). |
| **grant** | a permission you give a WASI guest, such as a directory or an address. See [WASI preview 1](wasi.md). |

More terms are in the [glossary](concepts.md#glossary).

## Run untrusted code

```erlang
{ok, Mod} = wasm:load_file("plugin.wasm"),
{ok, W}   = wasm_instance_worker:start_link(Mod, #{limits => wasm_limits:untrusted(),
                                          isolation => fresh,
                                          imports => MinimalImports}),
{ok, R}   = wasm_instance_worker:call(W, ~"handle", [Req], 500).
```

The runtime's limits are opted into: an instance made with no limits has
unlimited fuel and depth. Before you run code you do not trust, set all of
these:

- **The limits.** `wasm_limits:untrusted()` on the worker, as above. See
  [What limits bound](#what-limits-bound).
- **A deadline that kills.** `wasm_instance_worker:call/4` with a timeout,
  which kills the worker rather than only stopping waiting for it, and
  `isolation => fresh`, so no state survives a request.
- **The node's budgets.** `wasm_engine:set_page_limit/1` for the node, and a
  bounded pool of workers, so concurrency is capped.
- **Module size.** `max_module_bytes` (64 MiB by default). If you accept
  modules from outside, also limit how many you compile at the same time.
- **The smallest imports.** Only the imports the module needs, narrow file
  preopens, and the native file backend: `wasi_fs:backend()` answers `native`,
  and `require_native_fs` set so that a missing NIF means no file access.
  The fallback has a race between checking a path and opening it; see
  [What you are still responsible for](#what-you-are-still-responsible-for).
- **Narrow network grants.** Name the addresses and ports a module may reach.
  Never grant `0.0.0.0/0` to code you do not trust: it includes loopback,
  private networks and cloud metadata addresses.
- **HTTP.** `http_max_body_bytes` (8 MiB by default) bounds every HTTP body
  the host holds. Keep `wasi_http_listener` on loopback, its default, unless
  a proxy in front of it limits requests. For a component that only makes
  HTTP requests, grant `http` rather than `network`, and name the hosts it
  may call in `http_authorize`: the component then gets no socket and no
  name lookup of its own. See
  [Grant HTTP by host name](http.md#grant-http-by-host-name).
- **Inference.** The `nn` grant names the models a guest may load; every
  other name answers `not-found`. A guest brings a model of its own only in
  a format you list in `encodings`, and a native engine then parses that
  file: list none for a guest you do not trust. `max_tensor_bytes` (16 MiB
  by default) bounds the tensors the host holds. See [wasi-nn](wasi-nn.md).
- **Trusted directories.** `snapshot_dir`, or the storage
  `snapshot_storage` names, and `code_cache_dir` writable only by the node's
  user; see
  [Snapshot images are trusted the same way](#snapshot-images-are-trusted-the-same-way)
  and the section before it. A unit file you preload is code as well; see
  [A unit file is code you ship](#a-unit-file-is-code-you-ship).
- **Snapshots shared across tenants.** An image keeps every random value and
  clock reading the guest took before the capture, such as CPython's hash
  seed, so every tenant restored from it sees the same values. Capture only
  from trusted initialisation, and give each tenant its own image when they
  must not share these values. See
  [What an image freezes](snapshots.md#what-an-image-freezes) and
  [Snapshots are deterministic](design-principles.md#snapshots-are-deterministic).
- **Separate processes for separate trust.** Tenants that must not affect
  each other at all, including through timing, belong in separate operating
  system processes or containers. One node shares its memory, its schedulers
  and its page budget.

## What holds the boundary

A module cannot reach outside its sandbox, for six reasons:

- **Validation** proves, before anything runs, that every instruction has the
  right types and every index is in range. The interpreter does not check
  these things again.
- **Every access to linear memory is checked against its size.** The check
  uses Erlang's unlimited-size integers. So an address near 2^32 plus a large
  offset cannot wrap around to a valid address.
- **Imports are the only way out.** A module can only compute, unless you give
  it a function.
- **Nothing a guest supplies becomes an atom.** Not the module bytes, and not
  the strings it passes to WASI: host names, service names and paths. The atom
  table is shared by the whole node and is never freed. A guest that can create
  one atom per call leaks memory forever, and finally stops the node. No limit
  on this page can prevent that. Both cases are tested, because for a time only
  the first was true: `sock_getaddrinfo` converted a service name chosen by the
  guest with `binary_to_atom/2`, while the property test for the decoder
  passed. `wasm_prop_SUITE` now tests both. It checks that the number of atoms
  does not grow with the number of different strings a guest sends.
- **Nothing a guest supplies makes a call raise.** Malformed input, ill-typed
  modules, traps and exhausted limits all come back as values. Property tests
  check this on random binaries, and on valid modules changed one byte at a
  time. A few mistakes on the host side do raise, such as a malformed network
  grant;
  [Design principles](design-principles.md#failures-are-values-at-the-guest-boundary)
  lists them.
- **A path is the whole name the guest gave.** A WASI path is bytes with a
  length, and the native file backend passes it to C, where a NUL byte ends
  a string. So a path with a NUL in it is refused with `EINVAL` (`invalid` in
  WASI 0.2 and 0.3) in every WASI version and on both backends, instead of
  acting on the part before the NUL. `wasi_nul_path_SUITE` checks every path
  operation.

None of this depends on processes. A call in your own process is in the same
sandbox as a call inside a worker.

## What limits bound

| limit | bounds |
| --- | --- |
| `fuel` | execution work, counted at each call and each jump back to the start of a loop |
| `max_depth` | WebAssembly call depth |
| `max_heap_words` | Erlang terms on the owning process's own heap, applied by it. Not linear memory, not the object store |
| `max_host_calls` | calls out through an import, per invocation |
| `max_memory_pages` | every memory one instance can reach, imports included, and the object store it shares |
| node page budget | linear memory and object stores across every instance; for a restored memory, its page table and the pages it has written |
| `max_rec_groups` | distinct recursive type groups stored for the whole node |
| `max_module_bytes` | the size of one module's input, binary or text, checked before it is decoded or hashed; 64 MiB by default |
| `max_resident_module_bytes` | the memory the module cache holds across all its modules, as measured when each is stored; 2 GiB by default, and at most half the literal area: 512 MiB unless you start the node with `+MIscs` |

`max_memory_pages` counts an imported memory, because a module that imports a
memory can use every page of it. A memory is counted once, even if several
imports name it. When two instances share a memory, it can grow only up to the
lower of their two limits.

`max_memory_pages` counts the garbage-collected object store in the same way.
A struct or an array is a row in ETS, and ETS is not on any process heap. So
`max_heap_words` cannot see it, and neither can the BEAM. The runtime
*measures* the size of a store, so the count follows what the store really
holds. Linked instances share one store, and the lower of their limits
applies. Because of this, `pages_in_use` can be a little above the node
budget: pages already used are counted even when the budget is exceeded. While
it is over, every new request for pages is refused.

When a guest asks for more than `max_memory_pages` allows, `memory.grow`
answers -1 and the guest goes on. The limit is not a trap: a guest may handle
the refusal. Most allocators abort instead, and the call ends in a trap of
the guest's making, such as `unreachable`. That trap's `ctx` then carries
`memory_limit => #{max_pages, requested}`, and the same for any error that
ends a call in which a grow was refused, so a log can say the guest ran out
of memory rather than that it crashed. A grow refused by a memory's own
declared maximum, or by the node page budget, adds nothing.

`max_memory_pages` does not count tables. A table's contents are rows in ETS,
outside any memory page and outside the owning process's heap, so neither
`max_memory_pages` nor `max_heap_words` sees them. A table is bounded by the
maximum its module declares, and its rows are freed with the instance.

`max_module_bytes` is an application setting. A module larger than it is
refused with `module_too_large` by `wasm:compile/1` and `wasm:load/1`, and so
is a core module inside a component, before anything reads it. It does not
limit how many modules your callers decode at the same time with
`wasm:compile/1`; if you accept modules from outside, limit that yourself.

`max_resident_module_bytes` is an application setting too. Once the modules the
cache holds reach it, `wasm:load/1` of a new module is refused with
`{module_cache_full, Max}` until some are unloaded. The limit counts the terms
the cache holds; a module's code and its data segments are binaries the cache
shares, held beside it and not counted. CPython 3.12 is 26 MB of input, about
9 MB of terms in the cache and 13 MB of binaries.

The cache also stays inside the node's literal area, where `persistent_term`
keeps what it holds. That area is 1 GiB unless you start the node with
`+MIscs <MB>`, and a node whose literal area fills up aborts. So the cache
holds at most half of it, whatever `max_resident_module_bytes` says, and a
load that would not fit is refused with `{module_cache_full, Max}` instead.
Start the node with a larger `+MIscs` to cache more.

`max_rec_groups` limits a table whose rows can never be removed. A type id is
compared by `ref.eq` and when imports are matched. If a row were removed, two
different types could become the same for a module that still uses them. A
module that would take the node past the limit is refused with
`too_many_rec_groups`. The default is 100,000. A real module declares a few
tens.

`fuel`, `max_depth` and `max_host_calls` count for the whole call that the
embedder started, not for each entry into the interpreter. A guest can call
out through an import, and the import can call back into the guest. This
recursion uses the same budget as direct recursion.

In compiled code, `max_depth` counts only the calls that can recurse. A chain
of calls that cannot recurse is not counted, so the real depth can exceed
`max_depth` by at most the number of functions compiled together. The bound
still holds: a guest cannot recurse without limit.

## What you are still responsible for

Many people think: "each instance is in a process, so it is isolated". This
is wrong. A process is a boundary for **failures and lifetime**, not a
security boundary.

1. **Neither linear memory nor the object store is on any process heap, so
   `max_heap_size` limits neither.** Linear memory is `atomics`. A struct or
   an array is a row in ETS. A module can use up the node's memory while its
   process heap does not grow. So `wasm_engine` counts both itself, and
   `max_memory_pages` and the node page budget limit that count. Set the
   budget with `wasm_engine:set_page_limit/1`. Before the object store was
   counted, a guest that filled an array of twenty million elements used
   1.8 GB, and every limit showed zero. A snapshot's image is stored in
   binaries outside the heap, shared by every instance restored from it, and
   limited by `max_snapshot_bytes`. An instance never writes to them. Its
   first write to a page copies that page into its own memory. So one
   tenant's writes never reach another tenant restored from the same image.

2. **Limits on one instance do not limit how many run at once.** No single
   instance can keep a scheduler for itself, because the interpreter can be
   paused: every step is an Erlang function call and uses a reduction. But ten
   thousand well-behaved instances will still keep every scheduler busy. Limit
   that with a pool.

3. **Host functions are where attacks happen.** Limits apply to WebAssembly,
   not to the Erlang functions you give as imports. A host function that reads
   any file, allocates without limit, or blocks forever is outside all of
   these protections. Your imports are part of your sandbox, and the runtime
   cannot check them for you.

4. **`fuel` limits work, not time.** A blocking host call uses no fuel. You
   also need a timeout, and a timeout needs a process to enforce it. The same
   is true for a guest that waits in `memory.atomic.wait` with a negative
   timeout. The specification says this waits forever. It uses no fuel, and
   nothing in the runtime will interrupt it.

5. **When a start function traps, its instance stays.** The specification
   requires this: the store keeps what instantiation wrote. So a module that
   fills an imported memory and then traps must leave those bytes there. The
   pages, tables and globals it took stay in use. A long-lived process that
   instantiates many modules is at risk: a hostile module can do this again
   and again until the node budget is used up.

   The error contains the instance, so you can destroy it when you know that
   nothing else uses it:

   ```erlang
   case wasm:instantiate(Mod, Imports) of
       {ok, Inst} ->
           {ok, Inst};
       {error, #{ctx := #{instance := Inst}} = Error} ->
           ok = wasm:destroy(Inst),
           {error, Error};
       {error, Error} ->
           {error, Error}
   end.
   ```

   Do not destroy it if another instance imported something from it and may
   still use what it wrote. The other solution is to instantiate each module
   in its own short-lived process, as `docs/worker.md` recommends.

6. **Timing and microarchitectural side channels are not handled.** Nothing
   here stops a module from measuring how the CPU cache behaves when other
   modules run beside it. A shared BEAM node does not protect against this
   kind of attack. Only separation by the operating system or the hardware
   does.

7. **A call in your own process cannot be interrupted.** `wasm:call/3` runs in
   your process. A module that loops forever with `fuel => infinity` blocks
   your process, and you cannot kill it without killing your process. Use a
   worker for any code you do not trust.

8. **Without the NIF, WASI path resolution still has a race.** On the
   `fallback` backend, someone can replace a path component with a symlink
   between the check and the open. Check `wasi_fs:backend()`. On `fallback`,
   do not use a preopen on a directory that a hostile party can write to at
   the same time. To make it a rule, set the `require_native_fs` application
   setting: on the fallback, no directory is then granted at all, and the
   refusal is logged once.

   On the native backend, a preopen is a directory, not a name. It is opened
   once, when you grant it. So if someone replaces the host directory while an
   instance runs, the instance's paths still point to the original directory.
   A guest's `path_open` goes through `wasi_fs` and gets this protection.
   `wasi_SUITE` tests it with a behaviour that only the native backend has.

9. **Nothing locks a file.** No WASI version has a lock call, and the host
   takes no lock of its own. Two instances, two nodes or another program can
   open the same database file at once, and two writers corrupt it. Give each
   instance that writes its own directory, or send every write through one
   process. If the runtime gains locking, it will be a capability you grant,
   not something a guest gets without asking. See
   [Two writers on one file](wasi.md#two-writers-on-one-file).

10. **A `native` memory is bounded by C code.** A memory you create with
    `kind => native` keeps its bytes in the optional memory library, and the
    bounds of each access to it are checked there. No memory is of that kind
    unless you ask. A defect in that check could read or write outside the
    guest's memory, or crash the node, where a defect in the default kind
    raises in one process. See
    [A native memory](memory.md#a-native-memory) before you use it for a
    guest you do not trust.

11. **The native engine is C code running the guest.** An instance made
    with `execution => native` runs in the optional memory library's
    interpreter, not in Erlang. Its bytecode is checked before it runs and
    every memory access is bounded, and CI runs it under AddressSanitizer,
    UndefinedBehaviorSanitizer and ThreadSanitizer, but a defect in it could
    crash the node, where a defect in the Erlang interpreter raises in one
    process. Nothing runs in it unless you ask. See
    [The native engine](native-engine.md#short-notes) before you use it for
    a guest you do not trust.

## What a network grant does not cover

A `net` grant says which addresses an instance may reach. It says nothing
more. A module can still do harm over the network, and you must prevent that
yourself.

1. **An allowed peer receives whatever the module sends.** The grant filters
   addresses, not protocols. Nothing reads, limits or understands the bytes. If
   a module can reach a host, it can send that host any data it has, including
   data it read from a preopened directory.

2. **Nothing is denied unless you deny it.** `~"0.0.0.0/0"` really includes
   loopback, link-local addresses, RFC 1918 private addresses and the cloud
   metadata endpoint at `169.254.169.254`. This is intended. A hidden deny list
   would make a grant mean something other than what it says, and when that
   list is incomplete, someone who relies on it is exposed. Name exactly what
   you mean, and use a CIDR rather than a wildcard. `wasi_net_escape_SUITE`
   tests this, so if the behaviour changes, this page must change too.

3. **Nothing here authenticates an incoming connection.** A `listen` grant
   opens a socket, and anyone with a network route to it can connect. The peer
   address is reported, but never checked against the `connect` rules, because
   incoming and outgoing connections are different things. Your module or your
   network must do the authentication.

4. **A blocking socket call uses no fuel.** This is point 4 above, but more
   dangerous: a module that waits in `sock_recv` does no work. The `timeout` in
   the grant limits one call, not a series of calls. So a module that
   reconnects in a loop can wait forever, one timeout at a time. Use a worker
   with a timeout for any code you do not trust.

5. **The number of sockets is limited, the bandwidth is not.** `max_sockets`
   limits how many sockets an instance holds at the same time. Nothing limits
   how much it sends through them, how fast it opens and closes them, or how
   many instances you run.

6. **Resolving a name gives no permission.** `resolve => allow` lets a module
   send questions to your resolver. This is a kind of outgoing access: it
   reaches your DNS servers, and they see the names it asks for. But it cannot
   extend a `connect` grant, because grants name addresses, and `sock_connect`
   checks the address it receives.

7. **The socket extension is not part of the specification.** Preview 1
   defines four socket calls. Every other call a client needs is a WasmEdge
   extension, under the same module name. WasmEdge decides its data layouts.
   They are implemented from WasmEdge's headers, and they can change there.
   See [wasi.md](wasi.md).

## The compiled tier's artifact cache is executable code

`code_cache_dir` holds generated BEAM modules. To use one, the runtime calls
`code:load_binary/3` on bytes from a file. **Anyone who can write into that
directory can run code in your node.** Protect it exactly as you protect the
release itself. This is why the cache is off unless you set it.

What the runtime checks before it will use one:

- the path is absolute, with no `.` or `..`
- the directory is owned by the node's user and has no group or other write bit
- every directory above it is owned by root or by that user, and has no group
  or other write bit either. A parent directory owned by someone else can
  replace what is below it, whatever the mode of the cache directory itself
- nothing on the path is a symlink, and an entry is a regular file
- the entry's own checksum matches, before any byte of it is loaded

Every failure is a cache miss and a line in the log, never an exception. A
cache that cannot be trusted only makes the node slower, never broken.

**What this does not do.** The checksum detects damage (a partial write, a bad
disk, a crash). It does **not** detect a writer who puts a well-formed entry
there. Also, checking the path and then opening a file in it are two separate
steps, so the path can change between them. Neither gap is closed, and with
this model neither needs to be. When every parent directory is owned by root
or by the node's user, and nobody else can write to it, only those two users
can change where the path leads. Both of them can already run code in the
node. The checks catch configuration mistakes (a cache under `/tmp`, a
directory that someone else can rename). They do not stop an attacker who is
already inside.

If you need to trust files written by someone who may **not** run code in
your node, this is not enough. You would need to authenticate the files, and
this runtime does not do that.

## A unit file is code you ship

`wasm:preload/1` loads compiled code built ahead of time, a unit file, from a
path you name, with `code:load_binary/3`. **Loading a unit file runs what is in
it.** Trust it as you trust the `.beam` files of your release: build it with
the release, ship it inside the release's own directories, and do not load one
from a place another user can write.

The runtime checks the file's frame and its checksum, which catch a damaged or
truncated file, and that it was built for this runtime, its OTP release, its
emulator and its machine. Nothing in the file becomes an atom. It does **not**
check who wrote the file or the path it came from: unlike `code_cache_dir`,
whose directory the runtime picks files from, a unit file is a path you chose,
as a `.beam` file is. Every refusal is `{miss, Reason}`, and the module then
runs interpreted.

## Snapshot images are trusted the same way

Workers keep saved images of started guests: by default as files in your
user's cache, in `snapshot_dir` if you name one, or in the storage
`snapshot_storage` names. An image is not code for the node, but a restored
image is a guest's whole starting state: its memory, globals and tables. Its
bytes are checksummed, which detects damage, not a writer who puts a
well-formed image there. Anyone who can write the storage can choose the state
every restored guest starts from. A directory must be writable only by the
node's user, as `code_cache_dir` must, or the runtime does not use it.

An image also holds what the guest read while it started, configuration
included, so the default directory must be readable by nobody else either,
and every image file is readable by its owner only. A storage of your own
holds the same bytes: protect it as you would the configuration itself. A
component image is no different: its file holds each core's state and the
handles the guest held, and is checked against the component you name, not
against who wrote it.

## Reporting

Report a vulnerability privately, through the repository's **Security** tab,
never in a public issue. [SECURITY.md](../SECURITY.md) says how, and what
counts as one.

## Read this next

[WASI preview 1](wasi.md), for the capabilities you grant.
