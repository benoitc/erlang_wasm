-module(crossbench).
-moduledoc """
What a call into another instance through a table costs.

Use this to price a change to `wasm_exec:foreign_call/5`,
`wasm_exec:indirect_out/9` or what they call. Instance A exports a table and a
function `drive(N)` that calls slot 0 of the table N times; instance B imports
the table and puts `inc(X) -> X + 1` in slot 0. One launch measures one arm:

    rebar3 compile
    erlc -o bench/paths -pa _build/default/lib/wasm/ebin bench/paths/crossbench.erl
    ERL_LIBS=_build/default/lib erl -noshell -pa bench/paths \\
        -run crossbench main interp 100000

The arms: `interp`, neither instance compiles, so the interpreter crosses
(`foreign_call/5`); `compiled`, A runs compiled and B interprets, so generated
code crosses (`indirect_out/9`); `both`, A and B compiled. Each instance that
compiles is compiled by one call of its own before anything is timed. It
prints the median of seven calls of `drive(N)`, in milliseconds, all in one
process.
""".
-export([main/1]).

main([Arm, N0]) ->
    {ok, _} = application:ensure_all_started(wasm),
    N = list_to_integer(N0),
    Compile = #{compile => true, compile_after => 1, compile_sync => true,
                compile_shards => 1},
    {OptsA, OptsB} = case Arm of
                         "interp" -> {#{}, #{}};
                         "compiled" -> {Compile, #{}};
                         "both" -> {Compile, Compile}
                     end,
    {ok, MA} = wasm:compile({wat, a_wat()}),
    {ok, MB} = wasm:compile({wat, b_wat()}),
    {ok, A} = wasm:instantiate(MA, #{}, OptsA),
    {ok, T} = wasm:extern(A, ~"t"),
    {ok, B} = wasm:instantiate(MB, #{{~"env", ~"t"} => T}, OptsB#{link => A}),
    {ok, [1]} = wasm:call(B, ~"inc", [0]),
    {ok, [1]} = wasm:call(A, ~"drive", [1]),
    Ts = [begin
              {Us, {ok, [N]}} = timer:tc(fun() -> wasm:call(A, ~"drive", [N]) end),
              Us
          end || _ <- lists:seq(1, 7)],
    io:format("cross ~s ~.3f ms ~p~n",
              [Arm, lists:nth(4, lists:sort(Ts)) / 1000,
               maps:with([entered, reentered], wasm_jit:counts())]),
    init:stop().

a_wat() ->
    ~"(module
        (type $ii (func (param i32) (result i32)))
        (table (export \"t\") 1 funcref)
        (func (export \"drive\") (param $n i32) (result i32)
          (local $acc i32)
          (block $done
            (loop $next
              local.get $n i32.eqz br_if $done
              local.get $acc i32.const 0 call_indirect (type $ii)
              local.set $acc
              local.get $n i32.const 1 i32.sub local.set $n
              br $next))
          local.get $acc))".

b_wat() ->
    ~"(module
        (type $ii (func (param i32) (result i32)))
        (import \"env\" \"t\" (table $t 1 funcref))
        (elem (table $t) (i32.const 0) func $inc)
        (func $inc (export \"inc\") (param i32) (result i32)
          local.get 0 i32.const 1 i32.add))".
