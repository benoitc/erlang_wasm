# WASI 0.3

This page is about running a WASI 0.3 component: one that imports `wasi:cli`,
`wasi:clocks`, `wasi:random`, `wasi:filesystem`, `wasi:sockets` or `wasi:http`
at version `0.3.x`. WASI 0.3 drops `wasi:io`.
Data moves through the Component Model's own streams and futures, and a slow
call is an `async func`. You need this page when a toolchain builds your
program for 0.3, such as Rust's `wasip3` crate or a target that names
`wasi:cli/command@0.3.0`.

**Do you need this?** Yes, if `wasm-tools print your.wasm` shows imports
ending in `@0.3.0` (or another `0.3.x`), or your guest exports an
`async func` such as a 0.3 `wasi:http/handler`. No, if every WASI import ends
in `@0.2.x`: use [WASI 0.2](wasi-0-2.md), which is the smaller host. If you
are not sure, use `wasi_preview3`: its runners run a 0.2 component too, with
the 0.2 host alone.

**Which 0.3 releases.** Each WASI 0.3 release requires some Component Model
features of the runtime, whether or not its interfaces use them: async,
streams and futures from 0.3.0; the `map<K, V>` type and the `implements`
and `external-id` name attributes from 0.3.1; cooperative threads from
0.3.3. This runtime has all of them, so a component built for any release
up to 0.3.3 loads.

The host modules:

| module | what it serves |
| --- | --- |
| `wasi_preview3` | `wasi:cli`, `wasi:clocks` and `wasi:random` at 0.3, the runners `run_command/3` and `run_serve/3,4`, and `command/1`, which merges the 0.2 and 0.3 hosts into one imports map |
| `wasi_p3_filesystem` | `wasi:filesystem` at 0.3 |
| `wasi_p3_sockets` | `wasi:sockets` at 0.3 |
| `wasi_p3_http` | `wasi:http` at 0.3 |

The options are those of 0.2; the table in
[Options from preview 1](wasi-0-2.md#options-from-preview-1) covers both.

## Run a 0.3 command

`wasi_preview3:run_command/3` runs a 0.2 or a 0.3 command, with the same
options and result as `wasi_preview2:run_command/3`:

```erlang
{ok, #{stdout := Out, exit_code := 0}} =
    wasi_preview3:run_command(Bin, <<>>, #{args => [~"prog"]}).
```

That includes the compiled tier's options, `profile`, `compile_quality` and
`compile_after`, and the kind of memory, `memory`, which go to every core
module; see
[Run a command component](wasi-0-2.md#run-a-command-component).

A 0.3 program built through the wasip1 adapter imports 0.2 interfaces as well.
`wasi_preview3:command/1` is both hosts in one imports map, and this runner
uses it.

## Serve a 0.3 handler

`wasi_preview3:run_serve/3` serves one request through a 0.2 or a 0.3 handler,
with the same request map and result as `wasi_preview2:run_serve/3`.
`wasi_http_listener` serves through `run_serve/4`, with its imports built once,
so a listener takes either kind:

```erlang
{ok, 200, _Headers, Body} =
    wasi_preview3:run_serve(Bin, #{method => ~"GET", path => ~"/",
                                   scheme => ~"http", authority => ~"localhost",
                                   headers => [], body => <<>>}, #{}).
```

A 0.3 request and response can carry *trailers*: header fields sent after the
body. Give the request's as `trailers`, a list of `{Name, Value}` pairs. A
handler that sets trailers on its response answers a 5-tuple:

```erlang
{ok, 200, _Headers, Body, [{~"fizz", ~"buzz"}]} =
    wasi_preview3:run_serve(Bin, #{method => ~"POST", path => ~"/",
                                   scheme => ~"http", authority => ~"localhost",
                                   headers => [], body => ~"hello",
                                   trailers => [{~"fizz", ~"buzz"}]}, #{}).
```

A response without trailers answers the 4-tuple, as before. The listener
passes the trailers a client sends to the handler, and sends the handler's
back: over HTTP/2 as a last `HEADERS` frame, over HTTP/1.1 after the last
chunk of a chunked body.

## What is there

| package | at 0.3 |
| --- | --- |
| `wasi:cli` | stdin, stdout and stderr through streams, the environment, exit, terminals (none) |
| `wasi:clocks` | the monotonic clock with async `wait-for` and `wait-until`, the system clock, a UTC timezone |
| `wasi:random` | the same functions as 0.2 |
| `wasi:filesystem` | the same mounts as 0.2: reads, writes, appends and directory listings through streams, every other call async |
| `wasi:sockets` | TCP and UDP under the same `network` grant as 0.2: a connection's data through `send` and `receive` streams, `listen` as a stream of accepted sockets, async `connect` and UDP `send` and `receive`, async name lookup |
| `wasi:http` | `fields`, `request`, `request-options` and `response`; `client.send` through the same transport, grant and `http_authorize` hook as 0.2; a `wasi:http/handler` export served by `run_serve/3` and the listener, alone or composed with a middleware that imports `wasi:http/handler` |

## Notes

- stdout and stderr take each write as the guest makes it.
- A file takes at most 64 KiB from one write. A larger write is short, and the
  guest writes the rest, as the specification allows.
- `read-via-stream` reads the file as the guest reads the stream: nothing
  when the stream is made, then 64 KiB whenever the guest finds it empty. A
  guest that reads the start of a large file and drops the stream has read
  one chunk. The stream reads through a copy of the descriptor, so it keeps
  working after the guest drops the descriptor, and the copy is closed at the
  end of the file, at an error, or when the guest drops the stream.
- The future `read-via-stream` returns resolves when the stream ends: `ok` at
  the end of the file or when the guest drops the stream early, the error
  code if a read fails. An offset no file can have, past 2^63 - 1, ends the
  stream with `invalid`.
- A file stream the guest forwards into a stream another component reads is
  read whole when it is forwarded, as every file stream was before. A stream
  the host writes somewhere, such as stdout, is read a chunk at a time.
- `read-directory` gives each entry the type a stat of it gives without
  following a symlink. On the native backend the type comes with the listing,
  with no stat of each entry.
- Mount files with `preopen`, `writable` and `preopens`, as for 0.2.
- `sync` and `sync-data`, on a file or a directory, and the sync flags
  `open-at` refuses, are as for 0.2; see
  [Make writes durable](wasi-0-2.md#make-writes-durable).
- Every HTTP body the host holds is limited by `http_max_body_bytes`, 8 MiB
  by default: a request body the guest sends, and a handler's response body
  read by `run_serve/3,4`, which fails with `HTTP-response-body-size` past it.
  The listener streams a handler's response instead of holding it, so the
  limit does not apply there.
- A request body must match its `content-length`: a write that would go past
  it is refused, and one that ends short fails with `HTTP-request-body-size`.
- A handler's response body is read whole before the answer is sent. What
  the guest still does after that gets at most 5 seconds, then the instance
  is destroyed.
- Grant the network with `network`, as for 0.2. Without it, creating a socket
  is refused with `access-denied`.
- Grant outbound HTTP alone with `http`, and refuse requests by name with
  `http_authorize`, as for 0.2: see
  [HTTP](http.md#grant-http-by-host-name). `client.send` runs in a process
  of its own, so the hook runs there, not in the instance's process.
- A TCP connection stays open while its `send` or `receive` stream is open,
  even after the guest drops the socket.
- Binding, connecting and listening are one call each. `connect` and `listen`
  on a socket that is not bound bind it to any address first, and so does a
  UDP `send` with an address.
- A wait that is already over, such as `wait-until(now)`, completes at once.
- `resource_limit` is the most host resource handles (open files, sockets,
  streams) a component may hold at once, and, at 0.3, also the most async
  calls it may have waiting at once. Past it, the call traps with
  `resource_limit_reached`. There is no limit unless you set one, in the
  runner's options or in those of `wasm_component:instantiate/3`. See the
  [glossary](concepts.md#runtime-terms).
- A 0.3 import is matched to host functions keyed `Interface@0.3`, never to
  the 0.2 ones of the same name. See [Versioned
  imports](wasi-0-2.md#versioned-imports).

## Check it against wasmtime's programs

`wasm_wasi3_p3_SUITE` runs wasmtime's own WASI 0.3 test programs through
`wasi_preview3:run_command/3` and `run_serve/3`. The programs are not in the
repository; build them once, then run the suite:

```sh
scripts/build-wasmtime-p2.sh
WASM_REQUIRE_WASMTIME_FIXTURES=1 rebar3 ct --suite=test/wasm_wasi3_p3_SUITE
```

Without the programs the suite skips, unless
`WASM_REQUIRE_WASMTIME_FIXTURES=1` is set. [Fixtures](contributing/fixtures.md)
says how they are built and pinned.

## Check it against the official tests

`wasm_wasi3_testsuite_SUITE` runs the 55 WASI 0.3 programs of the official
test suite, written by other people, the way the suite's own runner runs them
with wasmtime: as commands, as HTTP services, and as clients of HTTP servers
the runner stands up. Fetch the checkout once, then run it:

```sh
scripts/fetch-suites.sh
rebar3 ct --suite=test/wasm_wasi3_testsuite_SUITE
```

46 pass, every filesystem case among them. The other 9 are named in the
suite's `baseline/0`, each with what it shows: HTTP checks this host does not
make yet, and trailers it does not pass on. The suite fails when a case
outside that list fails, or when a case in it starts to pass.

## Follow a command as it runs

`run_command/3` collects what a command writes and returns it at the end. To
see it as it is written, pass `stdout` and `stderr` functions; to feed its
input as it reads, pass a function as stdin:

```erlang
Self = self(),
{ok, Fd} = file:open("input.txt", [read, binary]),
Stdin = fun(Want) -> file:read(Fd, Want) end,
{ok, #{exit_code := 0}} =
    wasi_preview3:run_command(
      Bin, Stdin,
      #{stdout => fun(Bytes) -> Self ! {out, Bytes}, ok end}).
```

The stdin function answers `{ok, Bytes}` or `eof`, as `file:read/2` does. It
is called from another process when the guest reads, so it may block until
input arrives, but it must not wait for a message sent to your own process.
The output functions are called with each write, and the output is still
returned.

## Read this next

[Components](components.md) for async exports and the host's ends of streams,
and [WASI 0.2](wasi-0-2.md) for the options both runners share.
