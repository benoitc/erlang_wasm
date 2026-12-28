# WASI preview 1

WASI lets you run a program built for `wasm32-wasip1` (Rust, TinyGo, clang
with a WASI sysroot). You give it the files, environment, clocks and sockets
that you choose. Read this page when your guest is a complete program, not
only a set of exported functions, and when you must decide what it may reach.

**Do you need this?** Yes, if your guest was built for WASI (it has a `main`,
or it reads files or the clock), or if you give it access to anything. No, if
the module only computes over the memory you give it.

In this project, WASI is written in Erlang. It is not a separate WASI runtime
inside the node. Every syscall is an ordinary host function, so you can trace
it, replace it or refuse it. Erlang code makes every decision about what the
guest may do.

This page is WASI preview 1 (`wasm32-wasip1`), answered by `wasi_preview1`.
A component built for `wasm32-wasip2` is answered by `wasi_preview2`: read
[WASI 0.2](wasi-0-2.md), or go straight to
[Run a WASI 0.2 component](examples/run-a-wasi-2-component.md). A component
built for WASI 0.3 runs through `wasi_preview3`: read [WASI 0.3](wasi-0-3.md).
The sandbox rules on this page apply to all three.

## The words on this page

| word | what it means here |
| --- | --- |
| **syscall** | a WASI function the guest imports, such as `fd_read` or `path_open`. Here each one is an Erlang host function. |
| **capability** | a permission you give the guest, such as a directory or a network address. See the [glossary](concepts.md#glossary). |
| **grant** | the map entry that gives one capability, such as `dirs` or `net`. |
| **preopen** | a directory you open for the guest before it starts. The guest can only open files relative to one. |
| **descriptor** (fd) | a small number the guest uses to name an open file, directory or socket. |
| **backend** | how the host resolves file paths: `native` (with the optional file NIF) or `fallback` (pure Erlang). |
| **NIF** | native code loaded into the Erlang VM. The runtime has two, both small and optional: the file NIF this page is about, and one that holds the bytes of a [native memory](memory.md#a-native-memory). |
| **symlink** | a symbolic link: a file whose content is the path of another file. |

## Run a command

```erlang
{ok, Mod} = wasm:load_file("hello.wasm"),
{ok, Exit, Stdout, Stderr} =
    wasi:run(Mod, #{args   => [~"prog", ~"--verbose"],
                    env    => #{~"MODE" => ~"production"},
                    dirs   => [{~"/data", "/srv/app/data", read}],
                    clocks => [monotonic],
                    random => strong}).
```

For finer control, build the imports yourself and drive the instance:

```erlang
{ok, Inst} = wasm:instantiate(Mod, wasi_preview1:imports(Config)),
Result = wasm:call(Inst, ~"_start", []).
```

## Grant capabilities

If you leave a key out, the module does not get that capability, except
`clocks` and `random`, which default to both clocks and `strong`. A syscall
without its capability returns `ENOTCAPABLE`. This error is different from
`EACCES` on purpose. The module can tell "you did not get this permission"
apart from "the operating system refused".

| key | grants | leaving it out means |
| --- | --- | --- |
| `args` | `env::args()` | zero arguments |
| `env` | environment variables | zero variables, **not** the host's |
| `dirs` | preopened directories | **no filesystem at all** |
| `clocks` | `[monotonic]`, `[realtime]`, or both; `monotonic` counts nanoseconds since the node started | both; a clock missing from the list returns `ENOTCAPABLE` |
| `random` | `strong`, `{seed, N}` for reproducibility, or `none` | `strong`; `none` refuses `random_get` |
| `stdout`, `stderr` | a pid, fun, or io device | a write returns `ENOTCAPABLE` |
| `stdin` | a binary or a fun | a read returns `ENOTCAPABLE` |
| `net` | sockets, to the addresses named | **no network at all** |

Moving a guest to WASI 0.2 or 0.3? The same capabilities have other option
names there; [Options from preview 1](wasi-0-2.md#options-from-preview-1)
translates each one.

A `stdin` fun may block. A `stdout` pid or fun receives each write at the
moment it happens. With these two, a guest that runs for a long time can
exchange messages with you. [streams.md](streams.md) shows how.

`dirs` often surprises people. Without `dirs`, the module does not get the
working directory, and it does not get read-only access. It gets no
filesystem at all, and no descriptor to open anything from.

`{seed, N}` gives the same random bytes on every run for the same `N`. Inside
one run, each call gets *different* bytes: the generator is seeded once per
instance and keeps its state between calls. A seed is never the default. A
module that believes its random bytes are unpredictable when they are not is
in a worse position than a module that is told it has no randomness.

## Preopen a directory

```erlang
dirs => [{~"/data",   "/srv/app/data",  read},
         {~"/scratch", "/tmp/app-1234", write}]
```

Each entry maps a guest path to a host path. The module finds the entries
with `fd_prestat_get` and `fd_prestat_dir_name`. It learns only the guest
path. The host path stays hidden.

`read` allows opening, reading, listing and stat. `write` also allows
creating, renaming, unlinking and truncating. The host removes any right the
grant does not include from what the module asks for. So a `read` preopen
never gives a writable descriptor, whatever flags the module passes.

### What the sandbox refuses

Each way to escape below has its own test case. The host refuses each one
with `ENOTCAPABLE`, not `ENOENT`. So a module cannot use the error code to
learn how your directories are laid out:

| the module asks for | it gets |
| --- | --- |
| `note.txt`, `./note.txt` | opened |
| `../secret/key.txt` | refused |
| `/etc/passwd` | refused |
| `escape.txt`, a symlink out of the sandbox | refused |
| `outdir/key.txt`, through a symlinked directory | refused |
| `sub/../../secret/key.txt` | refused |
| `missing.txt` | `ENOENT` |

These cases were checked with Rust's own `std::fs`, not only with
hand-written test programs.

## Check which backend you have

The **backend** is how the host resolves a guest's file paths. There are two,
and the runtime picks one when it starts: `native` when the optional file NIF
(native code, built from `c_src/`) is loaded, `fallback` (pure Erlang) when it
is not. Ask which one you have:

```erlang
wasi_fs:backend().        %% native | fallback
```

| | `native`, with the NIF | `fallback`, pure Erlang |
| --- | --- | --- |
| how a path is opened | one component at a time with `openat(..., O_NOFOLLOW)`: the kernel resolves each name once and follows no link | checked with `filelib:safe_relative_path/2`, opened by name, and checked again after opening |
| a path changed between the check and the open | still refused: the time-of-check-to-time-of-use window (a race where an attacker changes a path between the check and the open) is closed | the window is smaller but still open, because Erlang gives access to neither `openat` nor `O_NOFOLLOW` |
| a preopen | a directory, opened once when you grant it: renaming or replacing the host directory later does not change what the guest sees | a name, resolved again on every open |
| a link's own timestamps, or a time finer than one second | set | not set |
| an append (`FDFLAGS_APPEND`) | the end of the file is found and written at in one step, under the descriptor's lock | the size is asked, then the write is made there |

Both refuse every escape listed above. With the fallback, do not grant a
directory that a hostile party can write to at the same time. To refuse file
access when the NIF is not loaded, set the `require_native_fs` application
setting to `true`: on the fallback, no directory is then granted, so a guest
has no file system rather than one whose paths are checked and opened in two
steps. The refusal is logged once.

Symlinks follow the same rules on both backends. The host follows a link in
the last component of a path only when the guest passes
`LOOKUPFLAGS_SYMLINK_FOLLOW`, as preview 1 says. Without the flag, opening a
link gives `ELOOP`, and `readlink`, stat on a link and unlink of a link act on
the link itself. Links in the other components are always followed. A
followed link is walked under the same rules as a literal path, at most eight
links in one path however they nest, so a cycle is an error and not a hang,
and a link whose text names other links many times over cannot multiply the
walk. A link that leaves the preopen is refused, like a `..` that climbs
above the root. On the native backend a `..` is also refused when it does not
land on the directory the walk came down from, which is what another agent on
the same preopen renaming a directory above the walk would cause.

The NIF is built by `rebar3 compile` on Linux, macOS and the BSDs when a C
compiler is there, with the memory NIF beside it. On Windows neither is
built, and `WASM_NIF=off rebar3 compile` builds without both anywhere. To
build the NIFs, or to change one, read [The file NIF](contributing/nif.md).

## Make writes durable

A write is **durable** when it survives a crash or a power loss: the data is
on the disk, not only in a cache. A database built for WASI makes a commit
durable by calling `fd_sync` or `fd_datasync`, and trusts the answer. Read
this section if you run such a guest, to know what the host does for each
call and where it cannot do what the guest asks.

| the guest calls | `native` | `fallback` |
| --- | --- | --- |
| `fd_sync` on a file | `fsync(2)`; on macOS `fcntl(F_FULLFSYNC)` | `file:sync/1` |
| `fd_datasync` on a file | `fdatasync(2)`; on macOS `fcntl(F_FULLFSYNC)` | `file:datasync/1` |
| `fd_sync` or `fd_datasync` on a directory | the same calls on the directory | `ENOTSUP` |
| `fd_allocate` | `posix_fallocate(3)`; on macOS `fcntl(F_PREALLOCATE)` | `file:allocate/3` |
| `path_open` or `fd_fdstat_set_flags` with `DSYNC`, `RSYNC` or `SYNC` | `ENOTSUP` | `ENOTSUP` |

- **A sync answers what really happened.** If the filesystem cannot sync a
  file or a directory, the guest gets the error, not `ESUCCESS`. stdout,
  stderr and sockets have nothing on a disk to sync, so a sync of one
  succeeds, as it does for a pipe.
- **Each call needs its right.** `fd_sync` needs `FD_SYNC` and `fd_datasync`
  needs `FD_DATASYNC`, otherwise the answer is `ENOTCAPABLE`. A `write`
  preopen passes both on to what the guest opens under it. A `read` preopen
  passes neither: nothing is written through it.
- **Sync the directory after you create, rename or remove a file in it.**
  That makes the change to the name durable, which a journal or a file
  replaced by a rename needs. Without the NIF, Erlang cannot open a
  directory, so the guest gets `ENOTSUP` and knows the change is not synced.
- **The sync open flags are refused.** They ask for every write to be
  durable as it is made, and the host does not do that. The guest gets
  `ENOTSUP`, as it does on wasmtime, and should call `fd_sync` instead.
- **`fd_allocate` reserves the space.** A later write in the range cannot
  fail for want of space, and the file grows to the end of the range. A
  filesystem that cannot reserve space answers `ENOTSUP`. On macOS only the
  part past the end of the file is reserved: a hole already in the file
  stays a hole.

### On macOS

On macOS, `fsync(2)` gives the data to the drive, which may keep it in its
own cache and lose it if the power fails. `fcntl(F_FULLFSYNC)` also asks the
drive to write its cache. So with the NIF, `fd_sync` and `fd_datasync` use
`F_FULLFSYNC`, as wasmtime does through Rust's `File::sync_all`, and as
SQLite does with `PRAGMA fullfsync`. A full flush waits until the drive has
written its cache. Where a filesystem cannot do a full flush, the host uses
`fsync(2)`, which is the most that filesystem offers.

Without the NIF, a sync is what `file:sync/1` does. On macOS that is
`fcntl(F_BARRIERFSYNC)`: it keeps the writes in order, but does not ask the
drive to write its cache. Build the NIF if a guest's commits must survive a
power loss on macOS.

On Linux, `fsync(2)` and `fdatasync(2)` already include the drive's cache,
on both backends.

### Writes through several buffers

`fd_write`, `fd_pwrite`, `fd_read` and `fd_pread` take an array of buffers,
iovecs. Buffers next to each other in the guest's memory are read or written
as one, which saved 4 to 10% of a 4 KiB write split across 4 or 16 touching
buffers. A buffer that runs past the end of memory is still empty for a
write and left unfilled for a read, while the others are done. A pointer to
the array itself out of bounds is `EFAULT`, and more than 1,024 buffers is
`EINVAL`.

Appends through one descriptor never land on each other: on the native
backend the end of the file is found and written at in one step. Two
descriptors opened on the same file can still interleave, as below, because
the host does not open files with `O_APPEND`, which would stop the same
descriptor from writing at a position.

### Two writers on one file

The host has no file locks. Preview 1 has no lock call, and the host does not
use `flock`, `fcntl` locks or `lockf` for the guest. So nothing stops two
instances, two nodes, or another program from opening the same database file
at the same time, and two writers will corrupt it.

Make sure that only one instance writes to a database:

- grant each instance its own directory;
- or send every write through one process that owns the instance.

## Grant a network

Name what may be reached, the way you name a directory:

```erlang
net => #{connect     => [{tcp, ~"10.0.0.0/8", {8000, 8099}}],
         listen      => [{tcp, ~"127.0.0.1", 8080}],
         resolve     => allow,
         max_sockets => 32,
         timeout     => 30000}
```

Write a rule as `{Proto, Addr, Port}`. `Proto` is `tcp` or `udp`, `Addr` is an
IP tuple, a binary address or a binary CIDR, and `Port` is a number, a
`{Lo, Hi}` range, or `any`.

Read these notes before you write your first grant:

- Without a `net` key there is no network. `#{net => #{}}` is the same. There
  is no default list, so a grant that names nothing allows nothing.
- `connect` and `listen` are separate. One does not include the other.
- `resolve` turns on `sock_getaddrinfo`. Its default is `deny`.
- A service name is looked up in a fixed table (`http`, `https`, `ssh`,
  `domain`, `postgresql` and about twenty more), **not** in your
  `/etc/services`. A numeric port always works. Any other name gives
  `EINVAL`. The system lookup needed `binary_to_atom/2` on a string the guest
  chose. Atoms are never freed and are shared by the whole node, so a guest
  must never be able to create one. If the table does not have your name, pass
  the port number.
- `max_sockets` limits how many socket descriptors one instance holds at the
  same time. `timeout` limits how long one blocking call may wait.
- A malformed rule raises `{bad_net_grant, _}` when you build the import map.
  It does not fail later by refusing everything. A sandbox that silently
  refuses everything looks exactly like one that works.

### Listen

If you name one address and one port, the host can open that socket, so it
does. The listening socket appears as a preopened descriptor after the
directories. The module accepts connections on it without naming an address:

```erlang
{ok, Inst} = wasm:instantiate(Mod, wasi:imports(
    #{net => #{listen => [{tcp, ~"127.0.0.1", 8080}]}})),
%% fd 3 is listening. sock_accept on it works; nothing else was granted.
```

If you name a range or a CIDR, the host opens nothing. The rule only allows
the module to bind an address inside it.

### Connect

```erlang
net => #{connect => [{tcp, ~"93.184.216.0/24", 443}], resolve => allow}
```

The module opens a socket with `sock_open`, then calls `sock_connect` with an
address. The host checks that address against your grant. Then it gives the
same address to the operating system. Nothing between the check and the
connect can change the destination.

Three behaviours to know:

- **Grants name addresses, never host names.** You cannot write a rule that
  says `example.com`. The host would have to resolve the name once to check
  it, and again to use it, and the two answers can differ.
  `sock_getaddrinfo` is a separate capability, and its answer gives no
  permission. A module may learn an address that it cannot reach.
  `sock_connect` then refuses that address.
- **`::ffff:127.0.0.1` is `127.0.0.1`.** The host converts an IPv4-mapped
  address to plain IPv4 before the check, and connects to the converted
  address. So the mapped form cannot get past an IPv4 rule. The old,
  deprecated IPv4-compatible form (`::1.2.3.4`) is not converted, because
  `::0.0.0.1` and `::1` are the same address. It needs an IPv6 rule.
- **Binding is checked against `listen`.** Binding takes a local address, and
  `listen` is the grant for local addresses. So a client that wants a specific
  source port needs a `listen` rule for it. A loopback grant does not allow
  binding `0.0.0.0`.

### What the network grant refuses

Every route out gets a case in `wasi_net_escape_SUITE`:

| attempt | result |
| --- | --- |
| a granted address and port | connected |
| the granted address, another port | `ENOTCAPABLE` |
| `::ffff:127.0.0.1` under a `127.0.0.0/8` grant | connected, over IPv4 |
| `::ffff:10.0.0.1` under a `127.0.0.0/8` grant | `ENOTCAPABLE` |
| `::127.0.0.1` under a `127.0.0.0/8` grant | `ENOTCAPABLE`, it is IPv6 |
| binding `0.0.0.0` under a loopback `listen` grant | `ENOTCAPABLE` |
| connecting to an address `sock_getaddrinfo` returned | checked as an address |
| a socket descriptor from another instance | `EBADF` |
| any socket call with no `net` key | `ENOTCAPABLE` or `EBADF` |

### Which socket calls you get

Preview 1 defines four socket calls: `sock_accept`, `sock_recv`, `sock_send`
and `sock_shutdown`. All four need a socket that already exists. This is why a
listening socket has to come from the host. Sockets also work with `fd_read`,
`fd_write`, `fd_close` and `fd_fdstat_get`. Rust's `TcpStream` uses these.

Every other call a client needs is an **extension**. WasmEdge defined these
calls, and they use the same `wasi_snapshot_preview1` module name:
`sock_open`, `sock_bind`, `sock_listen`, `sock_connect`, `sock_send_to`,
`sock_recv_from`, `sock_getlocaladdr`, `sock_getpeeraddr`,
`sock_getsockopt`, `sock_setsockopt` and `sock_getaddrinfo`. They are not
part of the specification, and WasmEdge may change their data layouts. From
Rust, use them through the `wasmedge_wasi_socket` crate.

The extension's `sock_accept` takes two arguments. Preview 1's takes three.
Both are implemented, so a module built against either one links.

### Poll for readiness

`poll_oneoff` waits for sockets to be readable or writable, and for clocks. A
read subscription reports how many bytes are waiting. It sets
`EVENTRWFLAGS_FD_READWRITE_HANGUP` when the peer has closed the connection.
So your module can tell "nothing yet" from "nothing ever again". Bytes that a
poll finds are kept for the next read. The poll does not consume them.
A regular file or a stdio stream is always ready, as POSIX says.

A clock subscription waits in real time, on the clock `clock_time_get`
reads: Erlang's monotonic time counted from node start, or the system time
for `realtime`. So if you replace `clock_time_get` in the import map, for
example to give the guest a simulated clock, replace `poll_oneoff` too.
Otherwise the guest sleeps in real time while its own clock does not move,
and a runtime that sleeps until a deadline, as Go's does, waits forever.

Set `FDFLAGS_NONBLOCK` through `fd_fdstat_set_flags` to make reads return
`EAGAIN` instead of waiting. It applies to sockets; files ignore it.

For the risks that socket support does not protect you from, see
[security.md](security.md).

## What is refused on purpose

- `RIFLAGS_RECV_PEEK` returns `ENOTSUP`. Peeking needs a socket that can put
  data back. Consuming data that the module asked to keep would lose it
  without any error.
- Socket options outside `SOL_SOCKET`, and options the host cannot apply,
  return `ENOPROTOOPT`. Otherwise a module could believe it set a timeout when
  it did not, and find out at the worst moment.
- `proc_raise` returns `ENOTSUP` for every signal. A guest here has no
  signals to send itself, and a trap would end it as if it had exited, with
  no exit status to report.

## Get the exit status

`proc_exit` stops the guest with a trap (a guest error returned as a value),
because a trap is the only way to unwind a WebAssembly stack. `wasi:run/2`
turns that trap back into an exit status. If you call `_start` yourself, do
it like this:

```erlang
case wasm:call(Inst, ~"_start", []) of
    {ok, _} -> 0;                              % returned without exiting
    {error, E} ->
        case wasi_preview1:exit_code(E) of
            {ok, Code} -> Code;
            error -> {trapped, E}              % a real trap, not an exit
        end
end.
```

## Read this next

[WASI 0.2](wasi-0-2.md), for components, or [Security](security.md) for what
the sandbox does not cover. The syscalls this host implements, and its result
on the official `wasi-testsuite`, are in
[Features](features.md#wasi-preview-1).
