-module(wasm_memory_limit_SUITE).
-moduledoc """
A trap that follows a `memory.grow` refused by `max_memory_pages` says so.

Past the limit `memory.grow` answers -1, as the specification says, and a
Rust guest then aborts in its allocator: the caller saw
`#{class := trap, kind := unreachable}`, exactly like any panic, and could
not tell a memory limit from a bug. The trap's `ctx` now carries
`memory_limit => #{max_pages, requested}`; its class and kind stay the
guest's. The `limits` component's `grow: func(mib: u32) -> u32` allocates
and touches `mib` MiB, then answers the memory's size in pages; its source is
`test/fixtures/component/limits/`, built by
`scripts/build-component-fixture.sh`.
""".

-compile([export_all, nowarn_export_all]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

all() ->
    [a_grow_past_the_limit_says_so,
     the_same_call_under_a_larger_limit_returns,
     a_trap_with_no_refused_grow_has_no_memory_limit,
     a_core_module_trap_says_so,
     a_refused_grow_the_guest_handles_leaves_no_trace,
     only_max_memory_pages_counts,
     compiled_code_says_so_too].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(wasm),
    Config.

end_per_suite(_Config) -> ok.

-define(GROW, {[u32], u32}).

%%% --------------------------------------------------------------- cases ---

%% 64 pages is 4 MiB; the guest asks for 8 MiB.
a_grow_past_the_limit_says_so(_Config) ->
    with_limits(64, fun(I) ->
        {error, #{class := trap, kind := unreachable, ctx := Ctx}} =
            wasm_component:call(I, ~"grow", ?GROW, [8]),
        ?assertMatch(#{memory_limit := #{max_pages := 64, requested := _}},
                     Ctx),
        #{memory_limit := #{requested := Requested}} = Ctx,
        ?assert(Requested > 64)
    end).

the_same_call_under_a_larger_limit_returns(_Config) ->
    with_limits(1024, fun(I) ->
        {ok, Pages} = wasm_component:call(I, ~"grow", ?GROW, [8]),
        ?assert(Pages >= 128)
    end).

%% A panic is a trap with no `memory_limit', and a refused grow in one call
%% does not reach the next.
a_trap_with_no_refused_grow_has_no_memory_limit(_Config) ->
    with_limits(64, fun(I) ->
        {error, #{kind := unreachable, ctx := Boom}} =
            wasm_component:call(I, ~"boom", {[], none}, []),
        ?assertNot(maps:is_key(memory_limit, Boom)),
        {error, #{ctx := #{memory_limit := _}}} =
            wasm_component:call(I, ~"grow", ?GROW, [8]),
        {error, #{kind := unreachable, ctx := After}} =
            wasm_component:call(I, ~"boom", {[], none}, []),
        ?assertNot(maps:is_key(memory_limit, After)),
        ?assertMatch({ok, _}, wasm_component:call(I, ~"grow", ?GROW, [1]))
    end).

%% The same for a core module: the grow asks for 100 more pages of a
%% one-page memory under a limit of 10.
a_core_module_trap_says_so(_Config) ->
    {ok, I} = core(~"""
        (module
          (memory 1)
          (func (export "grow-then-trap")
            (drop (memory.grow (i32.const 100)))
            (unreachable))
          (func (export "trap") (unreachable)))
        """, #{max_memory_pages => 10}),
    ?assertMatch({error, #{class := trap, kind := unreachable,
                           ctx := #{memory_limit := #{max_pages := 10,
                                                      requested := 101}}}},
                 wasm:call(I, ~"grow-then-trap", [])),
    {error, #{ctx := Ctx}} = wasm:call(I, ~"trap", []),
    ?assertNot(maps:is_key(memory_limit, Ctx)),
    ok = wasm:destroy(I).

%% A guest that reads the -1 and carries on returns as it always did, and
%% the refusal it handled is not pinned on a later trap.
a_refused_grow_the_guest_handles_leaves_no_trace(_Config) ->
    {ok, I} = core(~"""
        (module
          (memory 1)
          (func (export "try-grow") (result i32)
            (memory.grow (i32.const 100)))
          (func (export "trap") (unreachable)))
        """, #{max_memory_pages => 10}),
    ?assertEqual({ok, [-1]}, wasm:call(I, ~"try-grow", [])),
    {error, #{ctx := Ctx}} = wasm:call(I, ~"trap", []),
    ?assertNot(maps:is_key(memory_limit, Ctx)),
    ok = wasm:destroy(I).

%% A grow past the memory's own declared maximum is refused too, and is not
%% `max_memory_pages': it says nothing.
only_max_memory_pages_counts(_Config) ->
    {ok, I} = core(~"""
        (module
          (memory 1 2)
          (func (export "grow-then-trap")
            (drop (memory.grow (i32.const 5)))
            (unreachable)))
        """, #{max_memory_pages => 100}),
    {error, #{kind := unreachable, ctx := Ctx}} =
        wasm:call(I, ~"grow-then-trap", []),
    ?assertNot(maps:is_key(memory_limit, Ctx)),
    ok = wasm:destroy(I).

%% Compiled code grows a memory through the interpreter's own
%% `wasm_exec:memory_grow_at/5', so a compiled call reports the same.
compiled_code_says_so_too(_Config) ->
    {ok, M} = wasm:compile({wat, ~"""
        (module
          (memory 1)
          (func (export "grow") (param i32) (result i32)
            (memory.grow (local.get 0)))
          (func (export "grow-then-trap")
            (drop (memory.grow (i32.const 100)))
            (unreachable)))
        """}),
    {ok, I} = wasm:instantiate(M, #{}, #{max_memory_pages => 10,
                                         compile => true,
                                         compile_after => 1}),
    {ok, [1]} = wasm:call(I, ~"grow", [0]),
    ok = wasm_jit:await(I, 60000),
    #{entered := Before} = wasm_jit:counts(),
    ?assertMatch({error, #{kind := unreachable,
                           ctx := #{memory_limit := #{max_pages := 10,
                                                      requested := 101}}}},
                 wasm:call(I, ~"grow-then-trap", [])),
    #{entered := After} = wasm_jit:counts(),
    ?assert(After > Before),
    ok = wasm:destroy(I).

%%% -------------------------------------------------------------- helpers ---

with_limits(MaxPages, Fun) ->
    {ok, Bin} = file:read_file(
                  filename:join([code:lib_dir(wasm), "..", "..", "..", "..",
                                 "test", "fixtures", "component",
                                 "limits.component.wasm"])),
    {ok, I} = wasm_component:instantiate(Bin, #{},
                                         #{max_memory_pages => MaxPages}),
    try Fun(I) after wasm_component:destroy(I) end.

core(Wat, Limits) ->
    {ok, M} = wasm:compile({wat, Wat}),
    wasm:instantiate(M, #{}, Limits).
