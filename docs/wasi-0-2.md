# WASI 0.2

WASI 0.2 (`wasm32-wasip2`) is the version of WASI for the Component Model. The
guest is a *component*: a binary that holds core WebAssembly modules and
describes typed interfaces (see [Components](components.md)). It imports
interfaces such as `wasi:cli`, `wasi:io`, `wasi:filesystem`, `wasi:clocks`,
`wasi:sockets`, `wasi:random` and `wasi:http`. Read this page when your
toolchain targets `wasm32-wasip2` or produces a component. It shows how to run
the component, how to decide what it may reach, and which interfaces the host
provides. For a core module built for `wasm32-wasip1`, read
[WASI preview 1](wasi.md) instead.

The host is `wasi_preview2`. It answers every import from Erlang, with the
same code as Preview 1: paths go through `wasi_fs`, address checks through
`wasi_net`, and random bytes come from `crypto:strong_rand_bytes/1`. The
sandbox and grant rules in [WASI preview 1](wasi.md) apply here without change.

## Run a command component

Pass the component bytes, the bytes to feed its stdin, and an options map. You
get back the exit code and everything it wrote:

```erlang
{ok, Bin} = file:read_file("app.component.wasm"),
{ok, #{exit_code := Code, stdout := Out, stderr := Err}} =
    wasi_preview2:run_command(Bin, <<"input bytes">>,
                              #{args     => [~"app", ~"--flag"],
                                env      => [{~"MODE", ~"prod"}],
                                preopen  => "/srv/app/data",
                                writable => false}).
```

`run_command/3` instantiates the component with `command/1`, calls its
`wasi:cli/run` export and collects stdout and stderr. It always destroys the
instance, also on errors. A component without a `wasi:cli/run` export returns
`{error, no_run_export}`. Pass `compile => true` to build its core modules in
the calling process instead of through the module cache, which limits how
many modules it loads a second. Without `compile => true`, `run_command/3`
always uses the cache: if the `wasm` application is not started, it answers
`{error, #{kind := cache_unavailable}}`.

To run the command's code compiled, pass `profile`, and `compile_quality`
or `compile_after` if you want to set them yourself. The runner gives them
to every core module, as `wasm:instantiate/3` takes them; see
[The compiled tier](compiled-tier.md#choose-a-profile-instead-of-setting-each-option):

```erlang
{ok, #{exit_code := 0}} =
    wasi_preview2:run_command(Bin, <<>>, #{profile => script}).
```

What you get depends on the profile and on how long the run is:

- **`script` on a short run** interprets the whole run, then compiles the
  code it ran in the background. Later runs of the same component on this
  node use that code from their first instruction.
- **A run that never returns**, such as a language runtime that boots and
  then waits, is never compiled by the tier, because the tier asks for a
  compile only when a call returns. Load a unit file for it and pass
  `profile => plugin`: see
  [Build compiled code ahead of time](compiled-tier.md#build-compiled-code-ahead-of-time).

Leave `compile => true` out when you pass a profile. It does not turn the
tier on: it only picks how the core modules are built, and modules built
that way are new for each run, so no run can use another run's compiled
code or a unit file.

To keep the guest's memory in the native memory library, pass
`memory => native`; the default is `words64`. It is the same option
`wasm:precompile/2` takes, and it sets the kind of each core module's first
memory. Read [A native memory](memory.md#a-native-memory) before you use it:
it suits a guest that works on 64-bit values, and it is refused for a
shared memory and on a node where the library is not built. Any other
value is `{error, #{kind := bad_memory}}`:

```erlang
{ok, #{exit_code := 0}} =
    wasi_preview2:run_command(Bin, <<>>, #{memory => native}).
```

To run the guest's code in the optional native engine, pass
`execution => native`; the default is `erlang`. It goes to every core module,
as `wasm:instantiate/3` takes it, and each core's first memory is then a
native memory. Read [The native engine](native-engine.md) before you use it
for a guest you do not trust. The core modules are loaded through the module
cache whatever `compile` says, since the engine needs that and takes the
compiled tier's place. Before anything is built, a value other than `erlang`
or `native` is refused with `{error, #{kind := native_execution}}`, so is
`native` with `memory => words64`, and on a node without the engine `native`
is `{error, #{kind := native_unavailable}}`:

```erlang
{ok, #{exit_code := 0}} =
    wasi_preview2:run_command(Bin, <<>>, #{execution => native}).
```

The exit code is 0 when `run` returns `ok` and 1 when it returns `err`.
`wasi:cli/exit.exit` works the same way. `exit-with-code` reports the code
it was given. A trap that is not an exit is `{error, Reason}`.

## Grant capabilities

The options are grants, plus three options for outgoing HTTP. If you leave a
grant out, the component does not get that capability.

| key | grants | left out |
| --- | --- | --- |
| `args` | the command line, `argv[0]` included | zero arguments |
| `env` | variables, as `{Name, Value}` binaries | none, never the node's |
| `initial_cwd` | the `initial-cwd` answer | `none` |
| `preopen` | one host directory, at guest `/` | **no filesystem** |
| `writable` | `true` makes `preopen` writable | read-only |
| `preopens` | mounts, as `{Name, HostDir, Writable}` | `preopen`, if any |
| `network` | `wasi:sockets`, and outbound `wasi:http` unless `http` is given | no network |
| `http` | outbound `wasi:http` alone, by host name; see [HTTP](http.md#grant-http-by-host-name) | `network`, for `wasi:http` |
| `http_authorize` | a `fun(Request) -> allow \| deny` asked for each outbound request, by host name and then by address | every request the grant admits |
| `http_transport` | the module that performs outbound HTTP | `wasi_http_h1` |
| `http_tls` | `ssl` client options for `https` | verify against system CAs |
| `http_max_body_bytes` | the largest HTTP body the host holds: a response an outbound request reads, and a body the guest writes | 8 MiB |
| `nn` | `wasi:nn`: a backend and the model names the guest may load; see [wasi-nn](wasi-nn.md) | no `wasi:nn` |
| `config` | `wasi:config/store`: the values the guest may read, as a map of UTF-8 binaries; see [below](#give-a-component-configuration-values) | no `wasi:config` |

`args` is returned exactly as you pass it. Nothing is added in front.

`run_command/3` supplies stdin from its second argument and collects stdout and
stderr itself. When you build the imports with `command/1` yourself, `stdin` is
a binary, and `stdout` and `stderr` are funs of type `fun((binary()) -> ok)`
that receive the output. By default, output is thrown away.

### Mount directories

One directory at the root:

```erlang
#{preopen => "/srv/app/data", writable => true}
```

Several, each with its own writability:

```erlang
#{preopens => [{~"/data", "/srv/app/data", false},
               {~"/scratch", "/tmp/app-1234", true}]}
```

When `preopens` is present, `preopen` and `writable` are ignored. An attempt
to write on a read-only mount fails with the `read-only` error code. The guest
path goes to `wasi_fs:open/3`, the same call Preview 1 uses, so the escapes
listed in [WASI preview 1](wasi.md) are refused here too.

### Make writes durable

A guest makes what it wrote survive a power loss with `sync` or `sync-data`,
on a file or on a directory. Each does what `fd_sync` and `fd_datasync` do
in preview 1, including the full flush on macOS; see
[Make writes durable](wasi.md#make-writes-durable).

- `open-at` refuses `file-integrity-sync`, `data-integrity-sync` and
  `requested-write-sync` with `unsupported`, as wasmtime does.
- A write to a file stream writes every byte it is given, or fails.
- A flush of a file stream calls `fsync(2)`. Call `sync` when the write must
  survive a power loss.
- Nothing locks a file, so two writers on one database corrupt it; see
  [Two writers on one file](wasi.md#two-writers-on-one-file).

### Grant a network

`network` takes the same grant as the Preview 1 `net` key: `connect` and
`listen` rules of `{Proto, Addr, Port}`, `resolve`, `max_sockets` and `timeout`.
Two more keys, `tcp` and `udp`, are booleans. `false` forbids creating any
socket of that kind. Both default to `true`.

```erlang
#{network => #{connect => [{tcp, ~"10.0.0.0/8", {8000, 8099}}],
               listen  => [{tcp, ~"127.0.0.1", 8080}],
               resolve => allow,
               udp     => false}}
```

Without `network`, the component gets no `wasi:sockets` imports. A component
that does not import them still links. `ip-name-lookup` resolves names only
when the grant says `resolve => allow`. That flag also lets `wasi:http` reach
a host by name, so to allow HTTP by name without giving the guest sockets or
name lookups, grant `http` instead: see
[HTTP](http.md#grant-http-by-host-name). Sockets go through `wasi_sock2`, which
uses OTP's `socket` module. So a TCP socket can be bound before it connects or
listens, and can report the port it was given.

## Options from preview 1

The 0.2 and 0.3 hosts grant the same capabilities as preview 1, with other
names and shapes. `wasi_preview3:run_command/3` takes the same options as
`wasi_preview2:run_command/3`. Translate a preview 1 map like this:

| capability | preview 1: `wasi:run/2`, `wasi:imports/1` | 0.2 and 0.3: `run_command/3`, `command/1` |
| --- | --- | --- |
| arguments | `args => [Arg]` | `args => [Arg]`, the same |
| environment | `env => #{Name => Value}`, a map | `env => [{Name, Value}]`, a list of pairs |
| directories | `dirs => [{GuestPath, HostDir, read \| write}]` | `preopen => HostDir` and `writable => true \| false` for one mount at guest `/`, or `preopens => [{GuestPath, HostDir, true \| false}]` |
| working directory | none | `initial_cwd => Path` |
| network | `net => Grant` | `network => Grant`: the same grant, plus `tcp` and `udp` booleans |
| clocks | `clocks => [monotonic, realtime]`, both by default | no option: both clocks, always |
| random bytes | `random => strong \| {seed, N} \| none`, `strong` by default | no option: always strong |
| stdin | `stdin => Binary \| Fun` | the second argument of `run_command/3`; `stdin => Binary` for `command/1` |
| stdout, stderr | `wasi:run/2` collects them; for `imports/1`, a pid, fun or io device | `run_command/3` collects them; for `command/1`, `fun((binary()) -> ok)` |
| fuel and limits | none on `wasi:run/2`: call `wasm:instantiate/3` with `wasi:imports/1` and a limits map | `fuel`, `max_depth`, `max_memory_pages`, `max_heap_words`, `max_host_calls` in the same map, and `resource_limit` |
| how core modules are built | your choice before the call: `wasm:load_file/1` (the cache) or `wasm:compile/1` | `compile => true` builds them in the calling process; without it, the module cache |
| compiled tier | none on `wasi:run/2`: call `wasm:instantiate/3` with `profile` | `profile`, `compile_quality`, `compile_after` in the same map, given to every core module |
| kind of memory | none on `wasi:run/2`: make the memory with `wasm_memory:new/3` and import it | `memory => words64 \| native` in the same map, for each core module's first memory |
| native engine | none on `wasi:run/2`: call `wasm:instantiate/3` with `execution => native` | `execution => erlang \| native` in the same map, given to every core module |
| directory listing | `readdir_batch_bytes`, `readdir_fallback` | none |
| outgoing HTTP | none | `http`, `http_authorize`, `http_transport`, `http_tls`, `http_max_body_bytes` |

`wasm_component:instantiate/3` names the same choice differently:
`loader => compile` or `loader => load`, and without it, it picks `load`
while the `wasm` application runs and `compile` when it does not. The
`run_command/3` and `run_serve/3` runners take `compile => true` and never
pick by themselves. So with the runners, pass `compile => true` whenever the
application may not be started; with `instantiate/3`, leave `loader` out.

## Which interfaces are provided

| interface | built by |
| --- | --- |
| `wasi:random` (`random`, `insecure`, `insecure-seed`) | `random/0` |
| `wasi:clocks` (`monotonic-clock`, `wall-clock`) | `clocks/0` |
| `wasi:cli/environment` | `environment/0`, `environment/3` |
| `wasi:io` streams, `error` and `poll` | `io/0`, `io/1` |
| `wasi:cli` stdio, exit, terminals (no tty) | `command/1` |
| `wasi:filesystem`, read-only or writable per mount | `filesystem/1`, in `wasi_p2_filesystem` |
| `wasi:sockets`: TCP, UDP, name lookup | `sockets/1`, in `wasi_p2_sockets` |
| `wasi:http` types and `outgoing-handler` | `wasi_http:http/1` |
| one `wasi:http/incoming-handler` request | `run_serve/3` |
| `wasi:nn`, when the `nn` option is given | `wasi_nn:imports/1` |
| `wasi:config/store`, when the `config` option is given | `wasi_config:imports/1` |

`command/1` puts all of these in one import map, limited by the grants in its
options. Pass that map to `wasm_component:instantiate/2` when you want to
manage the instance yourself:

```erlang
Imports = wasi_preview2:command(#{args    => [~"app"],
                                  preopen => "/srv/app/data"}),
{ok, Inst} = wasm_component:instantiate(Bin, Imports).
```

`imports/0` is a smaller map with only the interfaces that keep no state
(random, clocks, environment, io). Use it for a component that needs nothing
else.

`wasi:filesystem` and `wasi:http` are always present in `command/1`, so a
component that imports them links with no mount and no network. It then sees
no directories, and its HTTP requests are denied.

## Give a component configuration values

A component that imports `wasi:config/store` reads named values, such as an
endpoint or a token, from the host rather than from its environment. Give
the values with the `config` option:

```erlang
Opts = #{config => #{~"endpoint" => ~"https://api.example.com",
                     ~"token" => Token}},
{ok, #{exit_code := 0}} = wasi_preview2:run_command(Bin, <<>>, Opts).
```

`get` answers a key in the map, and `none` for any other key, so the guest
reads nothing you did not give it. `get-all` answers every pair, sorted by
key. Keys and values are UTF-8 binaries; any other term raises `badarg` when
the imports are built, before the guest runs. Without the option, a
component that imports `wasi:config/store` is refused when you instantiate
it. The host serves `wasi:config@0.2.0-rc.1`, the version wasmtime 48 serves
and Wassette's examples import, and answers no `error`: a value is in the
map or it is not.

`wasi_preview2:snapshot_hooks/0` declares the interface, so a component that
imports it can be captured with the standard hooks. An instance restored from
the image answers from the grant it is restored with; what the guest read
before the capture is in its memory, and stays.

## Versioned imports

A component imports names with a version, such as `wasi:io/streams@0.2.0`. The
host uses the name without the version (`wasi:io/streams`) as its key.
`wasm_component` removes the `@version` suffix when it looks up an import. So
one host answers every `0.2.x` component. In your own import map, also write
keys without the version. The lookup uses the name without the version, so a
key with a version never matches.

WASI 0.3 is the one exception. Its interfaces reuse 0.2's names with other
functions, and one component can import both. So an import at `0.3.x` is looked
up as `Interface@0.3`, for example `wasi:cli/stdout@0.3`, and never as the bare
0.2 key.

## Call a typed export

A component that exports functions, not a command, is instantiated and then
called by function name, with the function's type (see
[Pass data in and out](passing-data.md)):

```erlang
{ok, Inst} = wasm_component:instantiate(Bin),
{ok, Result} = wasm_component:call(Inst, ~"run",
                                   {[{list, u8}], {list, u8}}, [~"hi"]),
ok = wasm_component:destroy(Inst).
```

## Check it against the conformance suites

```sh
rebar3 ct --suite=test/wasm_wasi2_conformance_SUITE
rebar3 ct --suite=test/wasm_wasi2_testsuite_SUITE
```

The first suite runs unmodified `wasm32-wasip2` Rust programs. When
`wasmtime` is on the path, it also compares their output with wasmtime's
output. The second suite runs the official `wasi-testsuite` cases through the
adapter that turns a preview 1 module into a preview 2 component. It skips if
the checkout, `wasm-tools` or the adapter is missing. Its baseline lists how
many cases are known to fail in each directory. The suite header explains each
one.

## WASI 0.3

A component built for WASI 0.3 uses `stream` and `future` from the async
Canonical ABI (see the [glossary](concepts.md#glossary)). Run it with
`wasi_preview3`, which hosts 0.3 beside this 0.2 host; see
[WASI 0.3](wasi-0-3.md).

## Short notes

- `stdout` and `stderr` never reach the node's own standard output unless you
  pass a sink that writes there.
- The environment is only what you pass. The node's real environment is never
  read.
- `wasi:cli/terminal-*` report no terminal, so a guest writes plain text
  without terminal codes.
- `read-via-stream` reads the file a chunk at a time as the guest reads the
  stream, on both backends, through a copy of the descriptor: the stream
  keeps working after the guest drops the descriptor, and dropping the stream
  closes the copy. On the fallback backend the copy shares the file the
  descriptor opened and never opens the name again, so a file or link put in
  its place since is not read.
- `read-directory` gives each entry the type a stat of it gives without
  following a symlink: a FIFO, a socket or a device is `unknown`. On the
  native backend the type comes with the listing, read 256 entries a call,
  so a directory of 500 entries is two calls rather than 501.

## Read this next

[Run a WASI 0.2 component](examples/run-a-wasi-2-component.md), the runnable
version of this page, or [HTTP](http.md) for `wasi:http`.
