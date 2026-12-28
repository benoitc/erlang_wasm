-module(wasm_component_link_SUITE).
-moduledoc """
A component whose cores feed each other links core to core.

`twocore` is a hand-authored component with two cores: a small provider core that
exports `foo`, and a larger entry core that imports `foo` from it and exports
`run`. Its import is not a WASI name, so binding by host name (the single-core
path) cannot satisfy it (`unknown import {a, foo}`); only wiring one core's import
to another core's export runs it. This suite pins that: the entry returns the
value it got across the core boundary, every core is freed on destroy, a link that
fails partway frees the cores it had already built, and destroy closes the host
resources an instance still holds.

`reactorinit` is a reactor made a component as a toolchain makes one: its
`_initialize` is called by the start function of a second, small core. Its
export lifts from the entry core and it imports nothing, so building the entry
alone would answer every call; this suite pins that the other core is built
too, so `_initialize` runs once in every instance.
""".

-compile([export_all, nowarn_export_all]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

all() ->
    [links_a_cross_core_import,
     frees_every_core_on_destroy,
     an_unbound_host_import_is_named,
     a_failed_link_frees_the_cores_it_built,
     a_malformed_component_link_leaks_no_cores,
     an_unsupported_alias_is_a_named_error,
     an_unsupported_canon_builtin_is_a_named_error,
     the_thread_and_forward_builtins_are_parsed,
     async_lifts_are_checked_by_the_async_rule,
     an_instance_sort_alias_is_parsed,
     a_non_utf8_string_encoding_is_accepted,
     destroy_closes_host_resources_and_clears_the_tables,
     a_host_function_holding_a_large_term_links_as_fast,
     a_start_function_in_another_core_runs,
     a_core_import_of_any_kind_is_named,
     compact_core_imports_are_named].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(wasm),
    Config.

end_per_suite(_Config) -> ok.

%% The entry core's `run` calls `foo`, which lives in the other core; it returns
%% 42 only if the linker wired the two cores together.
links_a_cross_core_import(_Config) ->
    {ok, Inst} = wasm_component:instantiate(component(), #{}),
    ?assertEqual({ok, 42}, wasm_component:call(Inst, ~"run", {[], u32}, [])),
    ok = wasm_component:destroy(Inst).

%% Both cores are built, so both are freed.
frees_every_core_on_destroy(_Config) ->
    {ok, Inst} = wasm_component:instantiate(component(), #{}),
    ?assertEqual(2, length(maps:get(cores, Inst))),
    ok = wasm_component:destroy(Inst).

%% A real component needs its WASI imports supplied. Instantiated with none, the
%% error names an import that was left unbound (interface and method), rather than
%% a generic link failure, so the caller can see what to provide.
an_unbound_host_import_is_named(_Config) ->
    {ok, Bin} = file:read_file(real_path()),
    {error, {unresolved_import, {Iface, Method}}} =
        wasm_component:instantiate(Bin, #{}),
    ?assert(is_binary(Iface) andalso byte_size(Iface) > 0),
    ?assert(is_binary(Method) andalso byte_size(Method) > 0).

%% When a later core fails to instantiate, the cores the linker already built must
%% be freed, not leaked. `twocore_trap` builds its provider core, then traps in the
%% entry core's start function. A failed instantiate leaves its own instance table
%% behind (a property of wasm:instantiate, measured by `trapcore` alone), so the
%% test asserts the two-core link leaks no more than that single unavoidable table:
%% the provider core is freed. Before the fix the provider leaked too, so the
%% two-core link left one extra table and this fails.
a_failed_link_frees_the_cores_it_built(_Config) ->
    {ok, Core} = wasm:load(read(trapcore_path())),
    SelfLeak = leaked(fun() -> wasm:instantiate(Core, #{}) end),
    Comp = read(trap_path()),
    LinkLeak = leaked(fun() -> wasm_component:instantiate(Comp, #{}) end),
    ?assertEqual(SelfLeak, LinkLeak).

%% destroy/2 must be a complete teardown: close every OS handle a host resource
%% owns and clear the per-process tables. A gen_tcp socket is port-owned and is not
%% reclaimed by GC, so a leaked one stays open until the process dies. The test
%% mints a host resource holding a live socket, destroys with the WASI closer, and
%% asserts the port is gone and the tables are empty.
destroy_closes_host_resources_and_clears_the_tables(_Config) ->
    %% A connected TCP socket is a wasi_sock2 handle (the socket-module backend); a
    %% closed one has no sockname.
    {ok, Listen} = wasi_sock2:open(inet),
    ok = wasi_sock2:bind(Listen, {{127, 0, 0, 1}, 0}),
    {ok, {_, Port}} = wasi_sock2:sockname(Listen),
    ok = wasi_sock2:listen(Listen, 8),
    {ok, Sock} = wasi_sock2:open(inet),
    ok = wasi_sock2:connect(Sock, {{127, 0, 0, 1}, Port}, 2000),
    _ = wasm_component:host_new(tcp_socket, {connected, Sock}),
    _ = wasm_component:host_new(pollable, {clock, 0}),
    ?assertNotEqual([], wasm_component:host_live()),
    ok = wasm_component:destroy(#{cores => []},
                                fun wasi_preview2:close_resource/1),
    ?assertEqual([], wasm_component:host_live()),
    ?assertMatch({error, _}, wasi_sock2:sockname(Sock)),
    wasi_sock2:close(Listen).

%% A graph item that makes the linker raise after it has built a core must still
%% free that core. The two-core graph is parsed and a component-function alias to a
%% component instance that does not exist is appended; linking builds both cores and
%% then raises on the alias (a bad map key). Fail-first: without freeing on the
%% exception path, the two built cores leak.
a_malformed_component_link_leaks_no_cores(_Config) ->
    {ok, Decoded} = wasm_component:decode(component()),
    #{sec := Sec, entry_idx := EntryIdx} = Decoded,
    {ok, Graph} = wasm_component_link:parse(Sec),
    BadGraph = Graph ++ [{comp_func_alias, 99, <<"nope">>}],
    Before = live_instance_tables(),
    Result = wasm_component_link:link(BadGraph, EntryIdx, fun(_) -> #{} end, #{}),
    ?assertMatch({error, _}, Result),
    ?assertEqual(Before, live_instance_tables()).

%% An alias whose sort/target the linker does not recognise is a named link error, not
%% a raw crash the caller sees only as a generic internal failure. The alias parsers are
%% total. Fail-first: `alias_entry` ran off the end of its strict matches into a
%% function_clause, which `capture` could report only as `kind => internal`.
%% Section 6 (alias), a vec of one entry whose leading byte (0x07) matches no alias form.
an_unsupported_alias_is_a_named_error(_Config) ->
    Content = <<1, 16#07, 16#09>>,
    AliasSection = <<6, (byte_size(Content)), Content/binary>>,
    ?assertMatch({error, #{kind := unsupported_alias}},
                 wasm_error:capture(
                   fun() -> wasm_component_link:parse(AliasSection) end)).

%% A canon built-in the runtime does not implement is a named link error. The
%% shared-everything thread built-ins (0x40 to 0x42) are the ones a toolchain
%% emits today, and the error names which one it is. Fail-first: `canon/1`
%% raised, and `capture` could report it only as `kind => internal`; then the
%% error carried the opcode alone. Section 8 (canon), one entry `Op 00 00`;
%% 0x3F is an opcode no built-in has, and carries no name.
an_unsupported_canon_builtin_is_a_named_error(_Config) ->
    Refusal = fun(Op) ->
                  Content = <<1, Op, 16#00, 16#00>>,
                  Section = <<8, (byte_size(Content)), Content/binary>>,
                  {error, #{kind := unsupported_canon_builtin, ctx := Ctx}} =
                      wasm_error:capture(
                        fun() -> wasm_component_link:parse(Section) end),
                  Ctx
              end,
    ?assertEqual(#{opcode => 16#40, builtin => <<"thread.spawn-ref">>},
                 Refusal(16#40)),
    ?assertEqual(#{opcode => 16#41, builtin => <<"thread.spawn-indirect">>},
                 Refusal(16#41)),
    ?assertEqual(#{opcode => 16#42,
                   builtin => <<"thread.available-parallelism">>},
                 Refusal(16#42)),
    ?assertEqual(#{opcode => 16#3F}, Refusal(16#3F)).

%% The cooperative thread built-ins and the two forwards, with their operands,
%% in the bytes wasm-tools 1.256 writes for them (the forwards by the
%% specification's binary format, which it cannot write yet). Fail-first: each
%% was an unsupported opcode.
the_thread_and_forward_builtins_are_parsed(_Config) ->
    Entries = <<16#26, 16#27, 3, 1, 16#28, 16#29, 0, 16#29, 1, 16#0C, 1,
                16#2A, 1, 16#2B, 0, 16#2C, 1, 16#2D, 0, 16#2E, 4, 16#2F, 5>>,
    Content = <<12, Entries/binary>>,
    CanonSection = <<8, (byte_size(Content)), Content/binary>>,
    ?assertEqual(
       {ok, [{canon_async, thread_index, #{}},
             {canon_async, thread_new_indirect, #{core_type => 3, table => 1}},
             {canon_async, thread_resume_later, #{}},
             {canon_async, thread_suspend, #{cancellable => false}},
             {canon_async, thread_suspend, #{cancellable => true}},
             {canon_async, yield, #{cancellable => true}},
             {canon_async, thread_suspend_then_resume, #{cancellable => true}},
             {canon_async, thread_yield_then_resume, #{cancellable => false}},
             {canon_async, thread_suspend_then_promote, #{cancellable => true}},
             {canon_async, thread_yield_then_promote, #{cancellable => false}},
             {canon_async, stream_forward, #{type => 4}},
             {canon_async, future_forward, #{type => 5}}]},
       wasm_component_link:parse(CanonSection)).

%% An async lift's core function returns its callback status (i32), or nothing
%% when it has no callback, whatever the component function returns: the result
%% goes through task.return. Fail-first: the check applied the sync rule, so a
%% callback lift of a function with no result, and a stackful lift of one with
%% a u32 result, were both refused with invalid_lift_type.
async_lifts_are_checked_by_the_async_rule(_Config) ->
    {ok, Bin} = file:read_file(fixture("asynclifts.component.wasm")),
    {ok, Inst} = wasm_component:instantiate(Bin),
    ?assertEqual({ok, 7},
                 wasm_component:call_async(Inst, <<"stackful-u32">>, {[], u32}, [])),
    ok = wasm_component:destroy(Inst).

%% A composed component aliases one instance's interface export to wire it into another
%% instance's import. The instance-sort alias (0x05) parses to a `comp_instance_alias`
%% item. Fail-first: `alias_entry` had no clause for sort 0x05, so it was reported as an
%% unsupported alias. Section 6 (alias), one entry `05 00 inst=0 name="host:math/ops"`.
an_instance_sort_alias_is_parsed(_Config) ->
    Name = <<"host:math/ops">>,
    Entry = <<16#05, 16#00, 0, (byte_size(Name)), Name/binary>>,
    Content = <<1, Entry/binary>>,
    AliasSection = <<6, (byte_size(Content)), Content/binary>>,
    ?assertEqual({ok, [{comp_instance_alias, 0, Name}]},
                 wasm_component_link:parse(AliasSection)).

%% A canon def declaring a non-UTF-8 string encoding is refused at link time. This
%% runtime marshals strings as UTF-8, the encoding every WASI toolchain emits, so a
%% utf16 or latin1+utf16 lift/lower is a named error, not silent mis-decoding. The
%% encoding is read from the binary (parse) and acted on (link). Fail-first: before
%% the guard the flag was skipped, so the utf16 lift linked as UTF-8 and this failed.
a_non_utf8_string_encoding_is_accepted(_Config) ->
    %% A canon section (id 8) with a single lift whose opts set string-encoding=utf16:
    %% count 1, lift `00 00`, core func 0, opts vec {count 1, flag 01=utf16}, ft 0.
    Utf16Lift = <<8, 7, 1, 16#00, 16#00, 0, 1, 16#01, 0>>,
    %% A lift item carries the string encoding, its (here absent) realloc/post-return, and
    %% the declared component function-type index (0 here).
    ?assertEqual({ok, [{canon_lift, 0, utf16, sync, none, none, 0}]},
                 wasm_component_link:parse(Utf16Lift)),
    %% utf16 and latin1+utf16 are no longer refused: the link fails only for the unrelated
    %% reason that this bare graph has no entry core, exactly as the UTF-8 default does.
    %% (Fail-first: the encodings used to return {unsupported_string_encoding, _}.)
    ?assertEqual({error, no_entry_core},
                 wasm_component_link:link([{canon_lift, 0, utf16, sync, none, none, 0}], 0,
                                          fun(_) -> #{} end, #{})),
    ?assertEqual({error, no_entry_core},
                 wasm_component_link:link([{canon_lift, 0, latin1_utf16, sync, none, none, 0}],
                                          0, fun(_) -> #{} end, #{})),
    ?assertEqual({error, no_entry_core},
                 wasm_component_link:link([{canon_lift, 0, utf8, sync, none, none, 0}], 0,
                                          fun(_) -> #{} end, #{})).

%% The linker records where each lowered import came from. It keyed that record
%% by the lowered function, a closure over the host function and the guest
%% instance, and a map of more than 32 keys hashes its keys: every insert and
%% every lookup walked all those closures held, in one BIF that does not yield.
%% A component that embeds an interpreter, with a large guest instance and many
%% imports, never finished linking. `manylower' lowers 40 host functions; here
%% each one holds 128 MiB, so a hash of one costs tens of milliseconds and
%% linking took seconds where it takes milliseconds.
a_host_function_holding_a_large_term_links_as_fast(_Config) ->
    Bin = read(fixture("manylower.component.wasm")),
    Small = link_ms(Bin, <<"small">>),
    Big = link_ms(Bin, binary:copy(<<7>>, 128 * 1024 * 1024)),
    ct:pal("linking with a small term ~b ms, with 128 MiB ~b ms", [Small, Big]),
    ?assert(Big < Small + 1000).

%% `wasm-tools component new' calls a reactor's `_initialize' from the start
%% function of a core of its own, and TinyGo's runtime is set up there. The
%% entry core imports nothing and its export lifts from it, so the single-core
%% path built it alone and the start function never ran: TinyGo's exports all
%% trapped. Fail-first: `initialized' answered 0. From the bytes and from a
%% prepared component, which reads the path from what `prepare/1' derived.
a_start_function_in_another_core_runs(_Config) ->
    Bin = read(fixture("reactorinit.component.wasm")),
    {ok, Prepared} = wasm_component:prepare(Bin),
    lists:foreach(
      fun(Comp) ->
              {ok, Inst} = wasm_component:instantiate(Comp, #{}),
              ?assertEqual({ok, 1}, wasm_component:call(Inst, ~"initialized",
                                                        {[], u32}, [])),
              ok = wasm_component:destroy(Inst)
      end, [Bin, Prepared, Prepared]).

link_ms(Bin, Held) ->
    Host = wasm_component:import_fun(
             {[], none}, fun([]) -> byte_size(Held) > 0 end),
    Imports = maps:from_list(
                [{{~"test:many/host", <<"f", (integer_to_binary(I))/binary>>},
                  Host} || I <- lists:seq(0, 39)]),
    {T, {ok, Inst}} = timer:tc(fun() ->
                                       wasm_component:instantiate(Bin, Imports)
                               end),
    ?assertEqual({ok, 42}, wasm_component:call(Inst, ~"run", {[], u32}, [])),
    ok = wasm_component:destroy(Inst),
    T div 1000.

leaked(F) ->
    Before = live_instance_tables(),
    ?assertMatch({error, _}, F()),
    live_instance_tables() - Before.

live_instance_tables() ->
    length([T || T <- ets:all(), ets:info(T, name) =:= wasm_instance_store]).

read(P) ->
    {ok, Bin} = file:read_file(P),
    Bin.

component() ->
    read(path()).

real_path() ->
    filename:join([code:lib_dir(wasm), "..", "..", "..", "..",
                   "test", "fixtures", "component", "realupper.component.wasm"]).

path() -> fixture("twocore.component.wasm").
trap_path() -> fixture("twocore_trap.component.wasm").
trapcore_path() -> fixture("trapcore.wasm").

fixture(Name) ->
    filename:join([code:lib_dir(wasm), "..", "..", "..", "..",
                   "test", "fixtures", "component", Name]).

%% The linker names a core's imports to wire them. It used to read them itself
%% and knew only four kinds with 32-bit limits: a tag, a 64-bit memory or a
%% shared one stopped it with a crash.
a_core_import_of_any_kind_is_named(_Config) ->
    {ok, M} = wasm_wat:module(
                ~"""
                 (module
                   (import "m" "f" (func))
                   (import "m" "t" (table 1 funcref))
                   (import "m" "m64" (memory i64 1))
                   (import "m" "shared" (memory 1 2 shared))
                   (import "m" "g" (global i32))
                   (import "m" "e" (tag)))
                 """),
    {ok, Bin} = wasm_encode:module(M),
    ?assertEqual([{~"m", ~"f"}, {~"m", ~"t"}, {~"m", ~"m64"},
                  {~"m", ~"shared"}, {~"m", ~"g"}, {~"m", ~"e"}],
                 wasm_component_link:core_imports(Bin)).

%% The compact import section: one group of items each with its own type
%% (0x7F), and one of names sharing a type (0x7E), read as the imports they
%% stand for.
compact_core_imports_are_named(_Config) ->
    Bin = <<"\0asm", 1:32/little,
            1, 4, 1, 16#60, 0, 0,                  % (type (func))
            2, 25, 2,                              % import section, 2 groups
            1, $a, 0, 16#7F, 2,                    % "a": 2 typed items
            1, $f, 0, 0, 1, $g, 0, 0,
            1, $b, 0, 16#7E, 0, 0, 2,              % "b": 2 names, (func 0)
            1, $x, 1, $y>>,
    ?assertEqual([{~"a", ~"f"}, {~"a", ~"g"}, {~"b", ~"x"}, {~"b", ~"y"}],
                 wasm_component_link:core_imports(Bin)),
    {ok, M} = wasm_decode:module(Bin),
    ?assertEqual(wasm_component_link:core_imports(Bin), wasm_decode:imports(M)).

