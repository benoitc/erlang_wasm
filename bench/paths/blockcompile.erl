-module(blockcompile).
-moduledoc """
Where the compile of one small module goes, stage by stage.

Use this to price a change to the compiled tier's path for small modules, the
blocks a guest's own JIT makes: one function, a few thousand instructions,
importing a memory and a table. One launch compiles one module once, through
the public path: `wasm:compile/1`, then `wasm:instantiate/3` with
`compile => true, compile_after => 0`, which asks for the compile at once, then
a wait until the instance has its slot.

    rebar3 compile
    erlc -o bench/paths -pa _build/default/lib/wasm/ebin bench/paths/blockcompile.erl
    ERL_LIBS=_build/default/lib erl -noshell -pa bench/paths \\
        -run blockcompile main fixture baseline traced
    ERL_LIBS=_build/default/lib erl -noshell -pa bench/paths \\
        -run blockcompile main path/to/block.wasm baseline untraced

The first argument is a `.wasm` file whose imports are a memory and a table,
or `fixture`, a module of that shape built here (`fixture/0`). The second is
`baseline` or `full`. The third is `traced`, `untraced` or `run`.

`run` compiles as `untraced` does and then times what the compiled code
costs: 20,000 calls of the fixture's `f(0, 1, 2, 3)`, five times, and prints
the median in `run_us`. Only for `fixture`, whose arguments are known.

Before the module is timed, another one is compiled through the same path, so
what is measured is a node's second compile, not its first, which also loads
the OTP compiler.

`traced` timestamps the call and return of each stage in `?STAGES`, in every
process, so the stages are times from inside the one compile: the decode and
validation (`wasm:compile/1`), instantiation, starting the compiler process,
claiming a slot, lowering (`wasm_jit:unit/2`), Core Erlang
(`wasm_core:forms/10`), the OTP compiler (`compile:forms/2`, inside
`wasm_core:run_compiler/4`, which also counts its process), loading
(`code:load_binary/3`), publishing and adopting. A trace message carries the
return value, so each stage that returns a large term pays a copy; the
`untraced` total, which is the same compile with no trace, says how much that
adds. Both print `total_us`, from the call of `wasm:compile/1` to the moment
the instance has its slot.
""".
-export([main/1]).

-define(STAGES, [{wasm, compile, 1}, {wasm, instantiate, 3},
                 {wasm_jit, start_compiler, 0}, {wasm_jit, compile, 4},
                 {wasm_code_slots, claim_loading, 3}, {wasm_jit, unit, 2},
                 {wasm_core, forms, 10}, {wasm_core, run_compiler, 4},
                 {compile, forms, 2}, {code, load_binary, 3},
                 {wasm_code_slots, publish, 2}, {wasm_jit, adopt, 2}]).

main([File, Quality, Mode]) ->
    {ok, _} = application:ensure_all_started(wasm),
    Bin = case File of
              "fixture" -> encoded(fixture());
              _ -> {ok, B} = file:read_file(File), B
          end,
    Imports = imports(),
    Opts = #{compile => true, compile_after => 0,
             compile_quality => list_to_atom(Quality)},
    %% The node's first compile, not timed.
    {_, _} = compile_once(encoded(fixture(4)), Imports, Opts),
    Tracer = case Mode of
                 "traced" -> trace_stages();
                 _ -> undefined
             end,
    {Us, I} = compile_once(Bin, Imports, Opts),
    Stages = stages(Tracer),
    Core = core_nodes(I),
    Run = case Mode of
              "run" -> #{run_us => run(I)};
              _ -> #{}
          end,
    io:format("~p.~n", [Run#{file => File, quality => Quality, mode => Mode,
                             wasm_bytes => byte_size(Bin), core_nodes => Core,
                             total_us => Us, stages_us => Stages,
                             counts => wasm_jit:counts()}]),
    erlang:halt(0).

%% The compiled fixture's `f', 20,000 calls a batch, the median of five.
run(I) ->
    {ok, [_]} = wasm:call(I, ~"f", [0, 1, 2, 3]),
    Ts = [element(1, timer:tc(fun() -> calls(I, 20000) end))
          || _ <- lists:seq(1, 5)],
    lists:nth(3, lists:sort(Ts)).

calls(_I, 0) -> ok;
calls(I, N) ->
    {ok, [_]} = wasm:call(I, ~"f", [0, 1, 2, 3]),
    calls(I, N - 1).

compile_once(Bin, Imports, Opts) ->
    T0 = erlang:monotonic_time(),
    {ok, M} = wasm:compile(Bin),
    {ok, I} = wasm:instantiate(M, Imports, Opts),
    ok = until_compiled(I, T0),
    {erlang:convert_time_unit(erlang:monotonic_time() - T0, native,
                              microsecond), I}.

%% Polled rather than through `wasm_jit:await/2', which sleeps 20 ms between
%% looks: the stage this measures can be shorter than that.
until_compiled(I, T0) ->
    case wasm_instance:code_slot(I) of
        undefined ->
            Waited = erlang:convert_time_unit(erlang:monotonic_time() - T0,
                                              native, second),
            Waited < 120 orelse erlang:error(not_compiled),
            erlang:yield(),
            until_compiled(I, T0);
        _ ->
            ok
    end.

%% The size of the generated Core Erlang, in syntax tree nodes. Its text is
%% no measure: the printer indents each nested `let`, so the bytes grow with
%% the square of a long function's nesting.
core_nodes(I) ->
    Text = unicode:characters_to_list(iolist_to_binary(wasm_jit:dump(I))),
    {ok, Toks, _} = core_scan:string(Text),
    {ok, Core} = core_parse:parse(Toks),
    cerl_trees:size(Core).

%% A memory and a table from an instance that exports them, as a guest's
%% kernel would give them.
imports() ->
    {ok, P} = wasm:compile({wat, ~"(module (memory (export \"memory\") 1)
                                   (table (export \"table\") 1 funcref))"}),
    {ok, PI} = wasm:instantiate(P, #{}, #{}),
    {ok, Mem} = wasm:extern(PI, ~"memory"),
    {ok, Tab} = wasm:extern(PI, ~"table"),
    #{{~"env", ~"memory"} => Mem, {~"env", ~"table"} => Tab}.

encoded(Wat) ->
    {ok, M} = wasm_wat:module(Wat),
    {ok, Bin} = wasm:encode(M),
    Bin.

%%% --------------------------------------------------------------- trace ---

trace_stages() ->
    Tracer = spawn(fun() -> stamps(#{}, #{}) end),
    [{module, _} = code:ensure_loaded(M) || {M, _, _} <- ?STAGES],
    [1 = erlang:trace_pattern(MFA, [{'_', [], [{return_trace}]}], [local])
     || MFA <- ?STAGES],
    Flags = [call, arity, monotonic_timestamp, {tracer, Tracer}],
    _ = erlang:trace(self(), true, Flags),
    _ = erlang:trace(new_processes, true, Flags),
    Tracer.

stages(undefined) ->
    #{};
stages(Tracer) ->
    _ = erlang:trace(self(), false, [call]),
    _ = erlang:trace(new_processes, false, [call]),
    Ref = erlang:trace_delivered(all),
    receive {trace_delivered, all, Ref} -> ok end,
    Tracer ! {done, self()},
    receive {stamps, S} -> S end.

%% Durations per stage, summed over its calls, from call and return stamps in
%% the same process.
stamps(Open, Done) ->
    receive
        {trace_ts, Pid, call, {M, F, A}, Ts} ->
            stamps(Open#{{Pid, {M, F, A}} => Ts}, Done);
        {trace_ts, Pid, return_from, MFA, _, Ts} ->
            case maps:take({Pid, MFA}, Open) of
                {T0, Open1} ->
                    Us = erlang:convert_time_unit(Ts - T0, native, microsecond),
                    stamps(Open1, maps:update_with(name(MFA),
                                                   fun(U) -> U + Us end, Us,
                                                   Done));
                error ->
                    stamps(Open, Done)
            end;
        {done, Owner} ->
            Owner ! {stamps, Done};
        _ ->
            stamps(Open, Done)
    end.

name({M, F, A}) ->
    list_to_atom(lists:flatten(io_lib:format("~s:~s/~b", [M, F, A]))).

%%% ------------------------------------------------------------- fixture ---

%% The shape of a kwemu block, from the instructions the blocks it makes
%% hold: one function of four i64 arguments and 64 i64 locals, most of it
%% local reads and writes, i64 constants and arithmetic and a branch per step,
%% with an i64 load and store at an address computed from an argument every
%% fourth step. 50 steps, sized by what compiling it costs rather than by its
%% instruction count: about what a 5.6 KB block of about 2,750 instructions
%% costs, which has half as many branches per instruction.
fixture() -> fixture(50).

fixture(Steps) ->
    Locals = lists:duplicate(64, " i64"),
    Body = [step(N) || N <- lists:seq(1, Steps)],
    iolist_to_binary(
      ["(module
         (import \"env\" \"memory\" (memory 0))
         (import \"env\" \"table\" (table 0 funcref))
         (func (export \"f\") (param i64 i64 i64 i64) (result i64)
           (local", Locals, ")\n",
       Body,
       "local.get 4))\n"]).

step(N) when N rem 4 =:= 0 ->
    R = 4 + N rem 60,
    Off = (N rem 32) * 8,
    [io_lib:format("  local.get 0 i32.wrap_i64 i64.load offset=~b local.set ~b~n",
                   [Off, R]),
     alu(N),
     io_lib:format("  local.get 0 i32.wrap_i64 local.get ~b i64.store offset=~b~n",
                   [4 + (N * 7) rem 60, Off])];
step(N) ->
    alu(N).

alu(N) ->
    R = 4 + N rem 60,
    S = 4 + (N * 7) rem 60,
    io_lib:format(
      "  local.get ~b i64.const ~b i64.shl local.get ~b i64.const 255 i64.and
         i64.or local.get 1 i64.add local.set ~b
         local.get ~b i64.const ~b i64.shr_u local.get 3 i64.xor local.set ~b
         local.get ~b i64.eqz
         if local.get 2 i64.const ~b i64.shr_u local.set ~b
         else local.get ~b i64.const ~b i64.add local.set ~b end~n",
      [R, N rem 63, S, S, R, N rem 61, R, R, N rem 13, R, S, N, S]).
