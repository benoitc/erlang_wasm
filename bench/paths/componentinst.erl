-module(componentinst).
-moduledoc """
What preparing and instantiating a real component costs.

Use this to price a change to what `wasm_component:prepare/1` reads from a
component, or to what the linker does for each core on every instantiation.
One launch measures one component on one build:

    rebar3 compile
    erlc -o bench/paths -pa _build/default/lib/wasm/ebin bench/paths/componentinst.erl
    ERL_LIBS=_build/default/lib erl -noshell -pa bench/paths \\
        -run componentinst main instantiate filewrite
    ERL_LIBS=_build/default/lib erl -noshell -pa bench/paths \\
        -run componentinst main prepare filewrite

The component is `test/fixtures/component/NAME.component.wasm`; `filewrite`
is a Rust WASI 0.2 command of three cores and fifty core imports.

`instantiate` prepares it once, then times rounds of 50
`wasm_component:instantiate/3` and `destroy/1` with the imports
`wasi_preview2:command/1` gives, each round in a fresh process; `prepare`
times rounds of 50 `wasm_component:prepare/1` the same way. Each prints the
microseconds per call of the fastest of seven rounds, and the 5-minute load
average at the start and the end.
""".
-export([main/1]).

-define(ROUNDS, 7).
-define(CALLS, 50).

main([Mode, Name]) ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, Bin} = file:read_file(filename:join(["test", "fixtures", "component",
                                              Name ++ ".component.wasm"])),
    L0 = load(),
    Us = lists:min([round_us(Mode, Bin) || _ <- lists:seq(1, ?ROUNDS)]),
    io:format("~p.~n", [#{mode => Mode, component => Name, us_per_call => Us,
                          load_start => L0, load_end => load()}]),
    init:stop().

round_us("instantiate", Bin) ->
    {ok, Prepared} = wasm_component:prepare(Bin),
    in_fresh_process(
      fun() ->
              Imports = wasi_preview2:command(#{}),
              {T, ok} = timer:tc(fun() -> instances(Prepared, Imports, ?CALLS) end),
              T / ?CALLS
      end);
round_us("prepare", Bin) ->
    in_fresh_process(
      fun() ->
              {T, ok} = timer:tc(fun() -> prepares(Bin, ?CALLS) end),
              T / ?CALLS
      end).

instances(_Prepared, _Imports, 0) ->
    ok;
instances(Prepared, Imports, N) ->
    {ok, I} = wasm_component:instantiate(Prepared, Imports, #{}),
    ok = wasm_component:destroy(I),
    instances(Prepared, Imports, N - 1).

prepares(_Bin, 0) ->
    ok;
prepares(Bin, N) ->
    {ok, _} = wasm_component:prepare(Bin),
    prepares(Bin, N - 1).

in_fresh_process(F) ->
    Self = self(),
    {Pid, Ref} = spawn_monitor(fun() -> Self ! {self(), F()} end),
    receive
        {Pid, R} -> demonitor(Ref, [flush]), R;
        {'DOWN', Ref, process, Pid, Why} -> erlang:error({round_died, Why})
    end.

load() ->
    [_, Five | _] = string:lexemes(os:cmd("sysctl -n vm.loadavg"), " {}\n"),
    list_to_float(Five).
