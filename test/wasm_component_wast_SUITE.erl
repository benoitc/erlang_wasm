-module(wasm_component_wast_SUITE).
-moduledoc """
wasmtime's test scripts for the Component Model's cooperative thread
built-ins, run against `wasm_component` by `wasm_component_wast`.

`test/fixtures/component/wast-threading/` holds each script as the JSON
command list `wasm-tools json-from-wast` makes, and one binary per component
(see its README). Every command of every script must pass: there is no
baseline.

An `assert_trap` names wasmtime's message, and must trap for the reason this
runtime gives the same trap: `trap_reason/1` maps each one. `host/0` gives
what wasmtime's runner gives its scripts to import.
""".

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

-export([all/0, init_per_suite/1, end_per_suite/1]).
-export([drop_subtask_on_separate_thread/1, many_threads_indexed/1,
         stackful_cancellation/1, subtask_drop_multithreaded/1,
         suspend_trap/1, thread_new_indirect_multi_table/1,
         threading_builtins/1, threading_trap_in_post_return/1,
         yield_cancellable/1]).

all() ->
    [drop_subtask_on_separate_thread, many_threads_indexed,
     stackful_cancellation, subtask_drop_multithreaded, suspend_trap,
     thread_new_indirect_multi_table, threading_builtins,
     threading_trap_in_post_return, yield_cancellable].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(wasm),
    Config.

end_per_suite(_Config) ->
    ok.

drop_subtask_on_separate_thread(_) -> script("drop-subtask-on-separate-thread").
many_threads_indexed(_) -> script("many-threads-indexed").
stackful_cancellation(_) -> script("stackful-cancellation").
subtask_drop_multithreaded(_) -> script("subtask-drop-multithreaded").
suspend_trap(_) -> script("suspend-trap").
thread_new_indirect_multi_table(_) -> script("thread-new-indirect-multi-table").
threading_builtins(_) -> script("threading-builtins").
threading_trap_in_post_return(_) -> script("threading-trap-in-post-return").
yield_cancellable(_) -> script("yield-cancellable").

%%% ------------------------------------------------------------- runner ---

script(Name) ->
    Report = wasm_component_wast:run(
               filename:join(dir(), Name ++ ".json"),
               #{host => host(), trap => fun trap/2, timeout => 60000}),
    ?assertEqual([], maps:get(failures, Report)).

%% wasmtime's message for a trap, and the reason this runtime gives it.
trap_reason(<<"cannot leave component instance">>) -> cannot_leave;
trap_reason(<<"cannot resume thread which is not suspended">>) ->
    thread_not_suspended;
trap_reason(<<"uninitialized">>) -> uninitialized_element.

%% A built-in's trap carries its reason in the context; a trap of the core
%% engine is its kind.
trap(Text, #{kind := host_error, ctx := #{reason := R}}) ->
    R =:= trap_reason(Text);
trap(Text, #{kind := Kind}) -> Kind =:= trap_reason(Text).

%% wasmtime's runner gives its scripts a `host' instance: `never-return'
%% starts an async call that never ends.
host() ->
    Never = fun(_) -> receive after infinity -> ok end end,
    #{{<<"host">>, <<"never-return">>} =>
          {async_import, {[], none}, fun([]) -> ok end, {producer, Never}}}.

dir() ->
    filename:join([code:lib_dir(wasm), "..", "..", "..", "..", "test",
                   "fixtures", "component", "wast-threading"]).
