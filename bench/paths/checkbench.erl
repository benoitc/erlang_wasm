-module(checkbench).
-moduledoc """
What one component call costs, for a change to what `wasm_component:call/4`
does before it lowers its arguments, such as checking them.

Each arm calls one export of a committed fixture again and again, in the
process that made the instance, and prints the cost of one call:

| arm | the call |
| --- | --- |
| `record` | `echo-point` of `vectors`, a record of two `s32` both ways |
| `string` | `echo-string` of `vectors`, a 15 KiB string of one- and two-byte characters both ways |
| `strings` | `echo-list-string` of `vectors`, 64 strings of 64 bytes both ways |
| `host` | `read-add` of `hostcall`, two `u32` in and out, and one host function the guest calls, whose `u32` result goes back to the guest |

```sh
rebar3 compile
erlc -o bench/paths bench/paths/checkbench.erl
ERL_LIBS=_build/default/lib erl -noshell -pa bench/paths \
    -run checkbench main record
```

It makes 200 calls to warm up, then `ROUNDS` rounds (default 7) of `CALLS`
calls each (default per arm), checks every answer, and prints one line:
`RESULT arm=record per_call_ns=N calls=C rounds=R load_start=L0
load_end=L1`, where `per_call_ns` is the fastest round divided by its calls
and the loads are the 5-minute load average at the start and the end. Run
each side in a fresh emulator, as `docs/contributing/measuring.md` says;
`test/audit/raw/component-check/gates.py` does.
""".
-export([main/1]).

main([Arm]) ->
    main([Arm, "7"]);
main([Arm, Rounds]) ->
    main([Arm, Rounds, integer_to_list(calls(Arm))]);
main([Arm, Rounds0, Calls0]) ->
    L0 = load(),
    {ok, _} = application:ensure_all_started(wasm),
    {Inst, Call} = setup(Arm),
    Rounds = list_to_integer(Rounds0),
    Calls = list_to_integer(Calls0),
    ok = repeat(Call, 200),
    Ns = [round_ns(Call, Calls) || _ <- lists:seq(1, Rounds)],
    ok = wasm_component:destroy(Inst),
    io:format("RESULT arm=~s per_call_ns=~b calls=~b rounds=~b "
              "load_start=~.2f load_end=~.2f~n",
              [Arm, lists:min(Ns) div Calls, Calls, Rounds, L0, load()]),
    erlang:halt(0).

calls("record") -> 20000;
calls("string") -> 400;
calls("strings") -> 200;
calls("host") -> 20000.

setup("record") ->
    Point = {record, [{<<"x">>, s32}, {<<"y">>, s32}]},
    V = #{<<"x">> => -12345, <<"y">> => 678910},
    echo("vectors", <<"echo-point">>, Point, V);
setup("string") ->
    S = binary:copy(<<"h", 16#C3, 16#A9, "llo, w", 16#C3, 16#B6, "rld ">>,
                    1024),
    echo("vectors", <<"echo-string">>, string, S);
setup("strings") ->
    L = [binary:copy(<<"abcdefgh">>, 8) || _ <- lists:seq(1, 64)],
    echo("vectors", <<"echo-list-string">>, {list, string}, L);
setup("host") ->
    Add = wasm_component:import_fun({[u32, u32], u32},
                                    fun([A, B]) -> A + B end),
    Now = wasm_component:import_fun({[], u64}, fun([]) -> 0 end),
    {ok, Inst} = wasm_component:instantiate(
                   fixture("hostcall"),
                   #{{<<"example:host/clock">>, <<"now">>} => Now,
                     {<<"example:host/clock">>, <<"add">>} => Add}),
    Sig = {[u32, u32], u32},
    {Inst, fun() ->
                   {ok, 4000000000} =
                       wasm_component:call(Inst, <<"read-add">>, Sig,
                                           [3000000000, 1000000000]),
                   ok
           end}.

echo(Fixture, Export, Desc, Value) ->
    {ok, Inst} = wasm_component:instantiate(fixture(Fixture)),
    Sig = {[Desc], Desc},
    {Inst, fun() ->
                   {ok, Value} = wasm_component:call(Inst, Export, Sig,
                                                     [Value]),
                   ok
           end}.

repeat(_Call, 0) -> ok;
repeat(Call, N) -> ok = Call(), repeat(Call, N - 1).

round_ns(Call, Calls) ->
    T0 = erlang:monotonic_time(),
    ok = repeat(Call, Calls),
    erlang:convert_time_unit(erlang:monotonic_time() - T0, native,
                             nanosecond).

fixture(Name) ->
    {ok, Bin} = file:read_file(filename:join(["test", "fixtures", "component",
                                              Name ++ ".component.wasm"])),
    Bin.

%% The 5-minute load average: `sysctl' prints `{ 1min 5min 15min }'.
load() ->
    [_, L | _] = string:lexemes(os:cmd("sysctl -n vm.loadavg"), " {}"),
    list_to_float(L).
