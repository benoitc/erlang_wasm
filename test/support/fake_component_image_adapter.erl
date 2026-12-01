-module(fake_component_image_adapter).
-moduledoc """
A component worker whose image is filed, for the component image suite.

The options name the fixture, the bindings its capture runs with and those a
request runs with, what initialisation calls, what a request calls, and the
compatibility key. A request may carry `bindings` of its own, to be restored
with other imports than the worker's.

Bindings are named rather than given, so the options stay a value:

- `none`: no imports.
- `logs`: `choosepath`'s log import.
- `base`: that and its `base`, answering 7, which the host then gives.
- `{bases, Names}`: `logs`, and `base` from `test:choose/dep-Name` for each
  name, which `composedpaths`' two components import.
- `{config, Grant}`: a WASI command's imports with `config => Grant`.
- `stdio`: a WASI command's imports with nothing granted.

A request with `remake => true` restores with `host_remake`, which an image
that keeps stdio needs.

The key is a value, `undefined`, or `grant`: a digest of the capture's
config grant, the identity of what an initialisation reading it keeps.

The result is `#{value => N}`.
""".

-behaviour(wasm_worker_adapter).

-export([artifact/1, requirements/2, prepare/3, decode/2, cleanup/1,
         capabilities/1, conformance_fixtures/1, classify/2,
         snapshot_capability/1]).
-export([captures/0, reset_captures/0]).

-define(COUNT, {?MODULE, captures}).

artifact(Opts) ->
    Name = maps:get(fixture, Opts),
    {ok, Bin} = file:read_file(
                  filename:join([code:lib_dir(wasm), "..", "..", "..", "..",
                                 "test", "fixtures", "component",
                                 Name ++ ".component.wasm"])),
    {ok, Opts#{component => Bin}}.

requirements(Request, _Artifact) when is_map(Request) ->
    {ok, #{min_timeout => 1000, min_memory_pages => 1,
           request_bytes => erlang:external_size(Request),
           staged_bytes => 0, staged_files => 0, mounts => #{}}};
requirements(_Request, _Artifact) ->
    {error, wasm_worker_error:adapter(adapter_failure, ~"request is not a map",
                                      #{})}.

prepare(Request, #{component := Bin, invoke := Export} = A, _Env) ->
    Spec = maps:get(bindings, Request, maps:get(request, A)),
    Remake = case maps:get(remake, Request, false) of
                 true -> #{host_remake => wasi_preview2:host_remake(#{})};
                 false -> #{}
             end,
    {ok, #{mode => reactor, runtime => component, module => Bin,
           imports => maps:merge(import_set(Spec, A), Remake),
           invoke => [{call, Export, {[], u32}, []}]},
     undefined}.

snapshot_capability(#{component := Bin, capture := Spec} = A) ->
    #{version => maps:get(version, A, ~"fake-component-image-1"),
      runtime => component, module => Bin,
      imports => import_set(Spec, A),
      init => [{call, E, {[], none}, []} || E <- maps:get(init, A, [])],
      validate => fun(_Inst) -> counted() end,
      post_restore => fun(_Inst, _Info) -> ok end}.

import_set(Spec, A) ->
    #{bindings => bindings(Spec),
      snapshot_hooks => maps:merge(#{~"test:choose/log" => stateless,
                                     ~"test:choose/dep" => stateless,
                                     ~"test:choose/dep-a" => stateless,
                                     ~"test:choose/dep-b" => stateless},
                                   wasi_preview2:snapshot_hooks()),
      compatibility_key => key(A)}.

bindings(none) -> #{};
bindings(logs) ->
    #{{~"test:choose/log", ~"log"} =>
          wasm_component:import_fun({[u32], none}, fun([_]) -> ok end)};
bindings(base) ->
    (bindings(logs))#{{~"test:choose/dep", ~"base"} =>
                          fun(_Ctx, []) -> {ok, [7]} end};
bindings({bases, Names}) ->
    maps:merge(bindings(logs),
               maps:from_list([{{<<"test:choose/dep-", N/binary>>, ~"base"},
                                fun(_Ctx, []) -> {ok, [7]} end}
                               || N <- Names]));
bindings({config, Grant}) ->
    wasi_preview2:command(#{config => Grant});
bindings(stdio) ->
    wasi_preview2:command(#{}).

key(#{key := grant, capture := {config, Grant}}) ->
    {~"grant", crypto:hash(sha256,
                           term_to_binary(lists:sort(maps:to_list(Grant))))};
key(#{key := Key}) ->
    Key;
key(_A) ->
    ~"fake-component-image-1".

counted() ->
    persistent_term:put(?COUNT, captures() + 1),
    ok.

captures() -> persistent_term:get(?COUNT, 0).

reset_captures() -> persistent_term:put(?COUNT, 0).

decode(#{outcome := returned, values := [Value]}, _State) ->
    {ok, #{value => Value}};
decode(#{outcome := trapped, error := E}, _State) ->
    {error, wasm_worker_error:runtime(E)};
decode(#{outcome := exited, exit := Code}, _State) ->
    {error, wasm_worker_error:adapter(exit, ~"exited", #{code => Code})}.

cleanup(_State) -> ok.

capabilities(A) ->
    #{execution => reactor,
      input_channels => [typed_args],
      result_channels => [typed_result],
      snapshots => #{version => maps:get(version, A,
                                         ~"fake-component-image-1")},
      wasi => false}.

conformance_fixtures(_Artifact) ->
    #{base => #{}, by_capability => #{}}.

classify({ok, _}, _State)    -> continue;
classify({error, _}, _State) -> {stop, trapped}.
