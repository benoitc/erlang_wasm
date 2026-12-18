-module(wasm_async).
-moduledoc """
The async Canonical ABI runtime (Component Model async, not a WASI
version).

The async ABI lets a component export or import an `async func` and carry typed
`future<T>`/`stream<T>` values, with structured concurrency built from tasks,
waitable-sets and subtasks. wit-bindgen compiles even a synchronous-looking async fn
into a component that imports the async built-ins (`task.return`, `context.get/set`,
`waitable-set.*`, `stream.*`/`future.*`, `waitable.join`) and exports an
`[async-lift]` function with a callback, so the whole substrate has to exist.

The BEAM makes the executor cheap: the process running the call is the task, a wait
is a selective `receive`, and readiness arrives as a message from a producer.
`wasm_component_link` binds each async canon built-in to `builtin/2` here, and
`wasm_component:call_async/4` drives an `[async-lift]` export: it calls the core
function, decodes the status, and on WAIT waits on the named waitable-set and re-enters
the guest through its callback until it returns EXIT.

The runtime separates three concerns (like wasmtime): a **pending operation** (a
blocked read records its destination), the **data state** a producer message ingests
into (a future's value, a stream's buffered bytes, a close - retained regardless of
whether a read is pending yet), and **event delivery** (an operation is deliverable
only when it has a pending read AND its data can satisfy it, at which point the copy
into guest memory happens and exactly one event is produced). A WAIT never manufactures
a completion; it delivers only from ingested state.

i32 sentinels are signed: BLOCKED is `-1`, since the operand stack holds
signed Erlang integers.

## Where its state lives

It is in the process dictionary of the process that owns the component
instance: the frame (the tasks, handles, waitable-sets and producers of the
calls into the instance), the frames set aside by a task started inside
another, and each component instance's cooperative threads. A fiber's or an
explicit thread's own process keeps only the keys that say whom it serves.
Every key is `{wasm_async, ...}`, and each is declared as a macro near the
top of this file with a line saying what it holds.

It is there because the async built-ins are host functions. `builtin/2`
answers a `fun(Ctx, Flats)` that the interpreter calls in that process and
that returns only its results, so nothing carries a frame from one built-in
call to the next; the process is the task. `wasm_resources` keeps its handle
tables, and `wasm_component` its host resource table, in the same process
for the same reason. The consequence is the one `wasm_component:destroy/1`
states: one live component instance per process, destroyed from that
process.

## Where things are

The banners divide the file in this order.

| banner | what is there |
| --- | --- |
| `%%% task frame` | opening, joining and closing a frame: `begin_task/2`, `leave_call/0`, `end_task/0`, `close_frame/0`, `nested/1`, `take_return/0`, `resolved/0` |
| `%%% host-created ends` | a stream or future the host makes for a call: `new_future_readable/2`, `new_stream_readable/2`, `new_future_channel/1`, `new_stream_channel/1,2`, `new_stream_pull/2`, `register_producer/2,3`, `deliver_before/2`; and `backpressure/1` |
| `%%% built-ins` | `builtin/2`: what each async canon built-in does |
| `%%% copies` | `stream.read`, `stream.write`, `future.read` and `future.write` into and out of guest memory |
| `%%% subtasks` | an async-lowered import called as a subtask: `async_lower/2,3`, `subtask.cancel`, `fiber_waiting/1`, `take_produced/1` |
| `%%% wait (executor) side` | `wait_on_set/1`: blocking until a waitable-set has an event, then delivering it |
| `%%% waitable-set state` | which set each waitable is in |
| `%%% producers` | the processes that feed a read, and stopping them |
| `%%% tasks after their call` | a task that runs on after its call returned: `suspend_task/4`, `pending/0`, `pump/1` |
| `%%% fibers` | a stackful task run in a fiber process: `owner_side/1`, `reenter/1`, `start_fiber/1`, `suspend_fiber/1` |
| `%%% cooperative threads` | the thread built-ins and their scheduler: `quiet/1`, `drop_threads/1`, `guest_call/1` |
| `%%% host ends` | the host's side of a stream or future: `host_reader/1`, `host_sink/2,3`, `host_stream/1`, `host_future/1`, `on_end/2`, `host_write/3`, `host_close/1`, `host_future_resolve/2`, `host_read/3`, `host_future_await/2` |
| `%%% buffers` | a stream's buffered values, as a binary for `stream<u8>` and a list otherwise |
| `%%% helpers` | `sync_call/3`, which lets a synchronous call use the built-ins; `handle_counter/0`, `raise_handle_counter/1` |
""".

%% What a call into an async export uses: the built-ins the linker binds, the
%% task frame `wasm_component' opens around the call, the streams and futures
%% the host makes for it, and the wait.
-export([builtin/2, begin_task/2, end_task/0, take_return/0, task_ref/0, waits/0,
         new_future_readable/2, new_stream_readable/2,
         new_future_channel/1, new_stream_channel/1, new_stream_channel/2,
         new_stream_pull/2,
         register_producer/2, register_producer/3, deliver_before/2, wait_on_set/1, take_produced/1,
         async_lower/2, async_lower/3, sync_lower/3, backpressure/1]).
%% Tasks that outlive the call that started them, and the host's side of the
%% streams and futures they use.
-export([resolved/0, suspend_task/4, leave_call/0, pending/0, pump/1, close_frame/0,
         nested/1, owner_side/1, thread_side/1, take_owner_keys/0,
         forget_owner_funs/1, fresh_context/1, fiber_waiting/1, reenter/1, start_fiber/1, suspend_fiber/1,
         guest_call/1, sync_call/3, drop_threads/1, quiet/1,
         handle_counter/0, raise_handle_counter/1,
         host_reader/1, host_sink/2, host_sink/3, host_stream/1, host_future/1,
         on_end/2,
         host_write/3, host_close/1, host_future_resolve/2,
         host_read/3, host_future_await/2]).

%% The callee (export/callback) status low nibble: exited (result ready), yielded, or
%% waiting on the waitable-set packed in the high bits (`code | (set << 4)`).
-define(EXIT, 0).
-define(YIELD, 1).
-define(WAIT, 2).

%% CopyResult (low 4 bits of a read/write return); a stream packs the element count in
%% the high bits (`result | (progress << 4)`). BLOCKED is a distinguished i32, held
%% signed (`-1`) because the operand stack is signed.
-define(COMPLETED, 0).
-define(DROPPED, 1).
-define(CANCELLED, 2).
-define(BLOCKED, -1).

%% Caller-side subtask status (low 4 bits of an async-lowered call's return, packed
%% `state | (subtask << 4)`): the callee has started (will complete later) or already
%% returned.
-define(SUBTASK_STARTED, 1).
-define(SUBTASK_RETURNED, 2).
-define(SUBTASK_CANCELLED, 4).                 % CANCELLED_BEFORE_RETURNED

%% EventCode delivered through the callback (param 0).
-define(EV_NONE, 0).
-define(EV_SUBTASK, 1).
-define(EV_STREAM_READ, 2).
-define(EV_STREAM_WRITE, 3).
-define(EV_FUTURE_READ, 4).
-define(EV_FUTURE_WRITE, 5).

%% How many queued messages a poll drains at most.
-define(POLL_DRAIN, 1024).

%% How many elements a stream holds between a writer and a reader that has not
%% taken them; a write past it waits for room. A copy moves at most `MAX_COPY'
%% elements, the specification's limit on a copy's progress.
-define(STREAM_BUFFER, 1024).
-define(MAX_COPY, 16#FFFFFFF).

%% `backpressure.inc' traps at 2^16, as the specification has it.
-define(BACKPRESSURE_MAX, 65536).

-define(TASK_RETURN, {?MODULE, task_return}).
-define(TASK_INST, {?MODULE, task_instance}).
%% The component instance the running task belongs to, which owns the stream
%% and future ends it makes or is given.
-define(TASK_COMP, {?MODULE, task_component}).
-define(TASK_REF, {?MODULE, task_ref}).
-define(WAIT_HOOK, {?MODULE, wait_hook}).
-define(WAITS, {?MODULE, waits}).
-define(OUTER, {?MODULE, outer}).
%% The tag on a producer's monitor: its `DOWN' arrives as `{?DOWN(Ref), ...}'.
-define(DOWN(Ref), {?MODULE, down, Ref}).
-define(PRODUCERS, {?MODULE, producers}).
-define(CTX(Slot), {?MODULE, context, Slot}).
-define(WAITABLE(H), {?MODULE, waitable, H}).
-define(WSET(Set), {?MODULE, wset, Set}).
-define(WSET_OF(H), {?MODULE, wset_of, H}).
-define(ERRCTX(H), {?MODULE, error_context, H}).
-define(BACKPRESSURE(Inst), {?MODULE, backpressure, Inst}).
-define(NEXT, {?MODULE, next_handle}).
%% Tasks still running after the call that started them returned, by id, and
%% the host's own ends, which keep the frame open as long as they are held.
-define(TASKS, {?MODULE, tasks}).
-define(HOST_ENDS, {?MODULE, host_ends}).
%% How many callback turns a pending task gets, as `call_async' gives a task.
%% How many guest calls are running in this process: the host-end calls run
%% tasks, which must not start inside a guest call.
-define(RUNNING, {?MODULE, running}).
%% How the running call hands a returned stream to the host: read whole when
%% the task finishes (`finish'), or read as it is written (`start').
-define(MODE, {?MODULE, mode}).
%% How many calls into the frame are in progress: a call is begun by
%% `begin_task/2' and over at `end_task/0', or at `suspend_task/4' when its
%% task runs on after it. The frame is never torn down while one is.
-define(ACTIVE, {?MODULE, active}).
%% Set while the frame is being torn down, so the hooks it runs cannot start
%% another teardown.
-define(TEARING, {?MODULE, tearing}).
%% The most subtasks waiting at once: each has a producer, a process.
-define(LIMIT, {?MODULE, resource_limit}).
%% How many calls from one component into another are in progress: each joins
%% the frame of the call that made it (`nested/1').
-define(NESTED, {?MODULE, nested}).
%% Set by `task.return': the running task has resolved (its value may be
%% `undefined', for a function with no result).
-define(RESOLVED, {?MODULE, resolved}).
%% In a fiber: `{Owner, Ref}'. In the owner, while it serves one: `{Pid, Ref}'.
-define(FIBER, {?MODULE, fiber}).
-define(SERVING, {?MODULE, serving}).
%% The frame's fibers, `[{Pid, Mon}]', and the tag on their monitors.
-define(FIBERS, {?MODULE, fibers}).
-define(FIBER_DOWN, {?MODULE, fiber_down}).
%% Calls into a component instance whose fiber waits, started once it returns:
%% `[{Comp, Subtask, Start, Finish}]', oldest first.
-define(DEFERRED, {?MODULE, deferred}).

%% Cooperative threads, per component instance: the table, `#{Index =>
%% Thread}', and the next index to give out.
-define(THREADS(Comp), {?MODULE, threads, Comp}).
-define(THREAD_NEXT(Comp), {?MODULE, thread_next, Comp}).
%% The thread a process runs for a component instance: the owner's own guest
%% code, a fiber's, or an explicit thread's.
-define(THREAD_OF(Pid, Comp), {?MODULE, thread_of, Pid, Comp}).
%% The component instance an explicit thread's process belongs to.
-define(THREAD_COMP(Pid), {?MODULE, thread_comp, Pid}).
%% A component instance's threads that are ready to run, oldest first.
-define(READY(Comp), {?MODULE, ready_threads, Comp}).
%% In an explicit thread's process.
-define(IN_THREAD, {?MODULE, in_thread}).
%% A host function a thread asks its owner to run, kept here, in the owner,
%% under the key its wrapper carries: the thread names it and never sends it.
-define(OWNER_FUN(Key), {?MODULE, owner_fun, Key}).
%% The keys made since `take_owner_keys/0' last took them: those of the
%% component being linked.
-define(OWNER_KEYS, {?MODULE, owner_keys}).
%% A cancellation asked of the stackful task a fiber runs: `requested', then
%% `delivered' once a cancellable wait has reported it.
-define(CANCEL(Pid), {?MODULE, cancel, Pid}).
%% Set by `task.cancel': the running task resolves as cancelled.
-define(TASK_CANCELLED, {?MODULE, task_cancelled}).

%%% --------------------------------------------------------------- task frame ---

-doc """
Start a task frame for the current process. `Inst` is the instance that owns the guest
memory the built-ins read and write (the lift core's, which `Ctx` does not expose when
that core imports its memory). `Opts` may carry `wait_hook => Pid`, notified each time
the task enters `wait_on_set` (so a test can release a producer only after the owner is
provably waiting). Mints a fresh task reference so a producer that outlives its call
cannot bleed messages into the next.
""".
-spec begin_task(wasm:instance(), map()) -> ok.
begin_task(Inst, Opts) ->
    case open_with_work() orelse joining() of
        true ->
            %% A frame with tasks still running or ends the host holds: this
            %% task joins it, so it shares their handles. Its own context
            %% slots start empty.
            erase_ctx(),
            put(?TASK_INST, Inst),
            put_comp(Opts);
        false ->
            %% A task started inside another, from a host function the outer
            %% task called, sets the outer frame aside rather than clearing
            %% it: clearing it lost the outer producers, and nothing stopped
            %% them afterwards.
            save_outer(),
            clear_frame(),
            put(?TASK_INST, Inst),
            put_comp(Opts),
            put(?TASK_REF, make_ref()),
            put(?WAITS, 0),
            put(?PRODUCERS, [])
    end,
    case maps:get(wait_hook, Opts, undefined) of
        undefined -> ok;
        Pid       -> put(?WAIT_HOOK, Pid)
    end,
    put(?MODE, maps:get(mode, Opts, finish)),
    put(?LIMIT, maps:get(resource_limit, Opts, infinity)),
    put(?ACTIVE, active() + 1),
    ok.

active() -> case get(?ACTIVE) of undefined -> 0; N -> N end.

put_comp(#{component := C}) when C =/= undefined -> put(?TASK_COMP, C);
put_comp(_) -> erase(?TASK_COMP).

comp() -> get(?TASK_COMP).

nested() -> case get(?NESTED) of undefined -> 0; N -> N end.

%% A call one component makes into another joins the frame of the call that
%% made it, which is still running.
joining() -> nested() > 0 andalso get(?TASK_REF) =/= undefined.

-doc """
Run `Fun`, a call from inside a guest call into another component's async
export, in the running call's frame: the two share their streams, futures and
tasks, so an end one hands the other is the same end. What the running call
keeps for itself (its instance, context slots and options) is put back after.
""".
-spec nested(fun(() -> T)) -> T.
nested(Fun) ->
    put(?NESTED, nested() + 1),
    try with_saved(Fun)
    after put(?NESTED, nested() - 1)
    end.

%% Run `Fun', which runs another task, and put back what the running one
%% keeps for itself: its instance, component, return, options and context
%% slots.
with_saved(Fun) ->
    Keys = [?TASK_INST, ?TASK_COMP, ?TASK_RETURN, ?RESOLVED, ?MODE, ?LIMIT,
            ?WAIT_HOOK],
    Saved = [{K, get(K)} || K <- Keys],
    Ctx = save_ctx(),
    try Fun()
    after
        restore_ctx(Ctx),
        lists:foreach(fun({K, undefined}) -> erase(K);
                         ({K, V}) -> put(K, V)
                      end, Saved)
    end.

call_over() -> put(?ACTIVE, max(0, active() - 1)), ok.

-doc """
End a started call whose task has finished, leaving the frame as it is: the
host may still read what the task returned, such as a response's body.
`pump/1` or `close_frame/0` tears it down once the host is done.
""".
-spec leave_call() -> ok.
leave_call() ->
    ok = call_over(),
    _ = erase(?TASK_RETURN),
    erase_ctx().

open_with_work() ->
    get(?TASK_REF) =/= undefined andalso
        (pending() =/= [] orelse host_ends() =/= []).

-doc "Tear the task frame down: stop producers, clear state, flush stale messages.".
-spec end_task() -> ok.
end_task() ->
    ok = call_over(),
    case open_with_work() orelse joining() of
        %% Other tasks still run in this frame, or the host holds an end:
        %% only this call's own state goes.
        true -> _ = erase(?TASK_RETURN), erase_ctx(), ok;
        false -> teardown()
    end.

teardown() ->
    %% The host is told about every stream still open, as if the guest had
    %% let go of it: a sink sees its end, a stream with an `on_end' hook runs
    %% it. Nothing a stream holds open (a connection) outlives the frame.
    put(?TEARING, true),
    _ = [end_hooks(E) || {?WAITABLE(_), E} <- get()],
    erase(?TEARING),
    stop_producers(),
    stop_fibers(),
    Ref = get(?TASK_REF),
    clear_frame(),
    _ = erase(?TASK_INST),
    _ = erase(?TASK_COMP),
    flush_stale(Ref),
    restore_outer(),
    ok.

-doc """
Tear the frame down whatever is still running in it: stop every producer, drop
every pending task and every end. `wasm_component:destroy/1` calls it.
""".
-spec close_frame() -> ok.
close_frame() ->
    case get(?TASK_REF) of
        undefined -> ok;
        _ -> teardown()
    end.

%% The enclosing task's frame, on a stack in the process dictionary.
save_outer() ->
    case get(?TASK_REF) of
        undefined -> ok;
        _ ->
            Frame = [{K, V} || {K, V} <- get(),
                               is_frame_key(K) orelse K =:= ?TASK_INST
                                   orelse K =:= ?TASK_COMP
                                   orelse K =:= ?TASK_RETURN],
            put(?OUTER, [Frame | outer()])
    end.

restore_outer() ->
    case outer() of
        [] -> ok;
        [Frame | Rest] ->
            [put(K, V) || {K, V} <- Frame],
            case Rest of
                [] -> erase(?OUTER);
                _ -> put(?OUTER, Rest)
            end,
            ok
    end.

outer() ->
    case get(?OUTER) of
        undefined -> [];
        L -> L
    end.

%% ?WAITS survives end_task (a test reads it right after the call); the next
%% begin_task resets it. Everything else per-task is a frame key.
clear_frame() ->
    _ = erase(?TASK_RETURN),
    _ = [erase(K) || K <- get_keys(), is_frame_key(K)],
    ok.

is_frame_key(?CTX(_))      -> true;
is_frame_key(?WAITABLE(_)) -> true;
is_frame_key(?WSET(_))     -> true;
is_frame_key(?WSET_OF(_))  -> true;
is_frame_key(?ERRCTX(_))   -> true;
is_frame_key(?TASK_REF)    -> true;
is_frame_key(?WAIT_HOOK)   -> true;
is_frame_key(?PRODUCERS)   -> true;
is_frame_key(?TASKS)       -> true;
is_frame_key(?HOST_ENDS)   -> true;
is_frame_key(?FIBERS)      -> true;
is_frame_key(?DEFERRED)    -> true;
is_frame_key(_)            -> false.

-doc "The value the task handed back through `task.return`, or `undefined`.".
-spec take_return() -> {ok, term()} | undefined.
take_return() ->
    case erase(?TASK_RETURN) of
        undefined -> undefined;
        Value     -> {ok, Value}
    end.

-doc """
The value the running task has handed to `task.return` so far, left in place,
or `undefined`. A task can resolve and keep running.
""".
-spec resolved() -> {ok, term()} | undefined.
resolved() ->
    case get(?TASK_RETURN) of
        undefined -> undefined;
        Value     -> {ok, Value}
    end.

-doc "The current task's reference (producers tag their messages with it).".
-spec task_ref() -> reference() | undefined.
task_ref() -> get(?TASK_REF).

-doc "How many times the task blocked in `wait_on_set` (reset per task).".
-spec waits() -> non_neg_integer().
waits() -> case get(?WAITS) of undefined -> 0; N -> N end.

%%% ---------------------------------------------------------- host-created ends ---

-doc """
Create the readable end of a future already holding `Value` (EAGER): the guest's
`future.read` completes at once, no wait. Used by `call_async` for a `future<T>`
parameter whose value is known up front.
""".
-spec new_future_readable(wasm_canon:desc(), term()) -> non_neg_integer().
new_future_readable(Desc, Value) ->
    new_reader(future, Desc, [Value], closed).

-doc """
Create the readable end of an EAGER `stream<T>` already holding `Elements`, its writer
already dropped. A `stream<u8>` takes a binary, any other element type a list.
""".
-spec new_stream_readable(wasm_canon:desc(), binary() | [term()]) -> non_neg_integer().
new_stream_readable(Desc, Elements) ->
    new_reader(stream, Desc, Elements, closed).

-doc """
Create the readable end of a CHANNEL future: no value yet, so `future.read` blocks
until a producer ingests `{value, V}` (via a message) and the executor delivers it.
""".
-spec new_future_channel(wasm_canon:desc()) -> non_neg_integer().
new_future_channel(Desc) ->
    new_reader(future, Desc, [], open).

-doc """
Create the readable end of a CHANNEL `stream<T>`: empty and open, so `stream.read`
blocks until a producer ingests `{data, Elements}` / `close` and the executor
delivers.
""".
-spec new_stream_channel(wasm_canon:desc()) -> non_neg_integer().
new_stream_channel(Desc) ->
    new_reader(stream, Desc, empty(Desc), open).

-doc """
As `new_stream_channel/1`, applying `Map` to each `{data, Items}` a producer
sends, in the owner's process, before the guest reads it. A producer can then
send what only the owner can turn into an element, such as a socket it
accepted, which becomes a resource handle in the owner's table.
""".
-spec new_stream_channel(wasm_canon:desc(), fun(([term()]) -> [term()])) ->
          non_neg_integer().
new_stream_channel(Desc, Map) ->
    H = new_stream_channel(Desc),
    update(H, fun(R) -> R#{map => Map} end),
    H.

-doc """
Create the readable end of a `stream<T>` the host fills only when it is
read. `Pull()` is called in the owner when a read finds nothing buffered and
the stream not ended, by a guest `stream.read`, by `host_read/3` and by a
host sink, and answers `{data, Elements}` (a binary for `stream<u8>`, never
empty), which is buffered, or `close`, which ends the stream. Nothing is
pulled before the first read, and nothing again until what was pulled has
been read, so a host can stream a file it reads one chunk at a time. Give it
an `on_end/2` hook to let go of what it reads from.
""".
-spec new_stream_pull(wasm_canon:desc(),
                      fun(() -> {data, binary() | [term()]} | close)) ->
          non_neg_integer().
new_stream_pull(Desc, Pull) ->
    H = new_stream_channel(Desc),
    update(H, fun(R) -> R#{pull => Pull} end),
    H.

%% A reader that fills itself, read with nothing buffered and its writer still
%% there, is asked once; any other reader is as it was.
pulled(H, #{pull := Pull, buf := Buf, writer := open} = R) ->
    case is_empty(Buf) of
        false ->
            R;
        true ->
            R1 = case Pull() of
                     {data, Items} -> R#{buf => cat(Buf, Items)};
                     close -> R#{writer => closed}
                 end,
            put(?WAITABLE(H), R1),
            R1
    end;
pulled(_H, R) ->
    R.

new_reader(Kind, Desc, Buf, Writer) ->
    H = next_handle(),
    put(?WAITABLE(H), #{'end' => read, kind => Kind, elem => Desc, buf => Buf,
                        writer => Writer, state => idle, host => false,
                        peer => undefined}),
    H.

-doc """
Spawn and monitor a producer for the channel end `Handle`. `PFun` is called in the new
process with `#{owner, task_ref, handle}` and sends `{async_ready, TaskRef, Handle,
Info}` (`Info` = `{value,V} | {data,Elements} | close`, or for an async import's
subtask `subtask_complete | {subtask_complete, Result}`) to the owner when it chooses.
A `Result` of `{in_owner, Make}` is made by `Make()` in the owner when the guest is
told, for a result that holds a resource handle.
""".
-spec register_producer(non_neg_integer(), fun((map()) -> any())) -> ok.
register_producer(Handle, PFun) ->
    register_producer(Handle, PFun, #{}).

-doc """
As `register_producer/2`, with `Extra` merged into the map the producer gets:
an async host import's producer is given the import's own result as `value`,
so a timer knows how long to wait.
""".
-spec register_producer(non_neg_integer(), fun((map()) -> any()), map()) -> ok.
register_producer(Handle, PFun, Extra) ->
    Owner = self(),
    Ref = task_ref(),
    Ctx = Extra#{owner => Owner, task_ref => Ref, handle => Handle},
    %% Bound to the owner: `end_task/0' stops producers, but an owner that is
    %% killed never runs it. The monitor is tagged with the task, so a
    %% producer's `DOWN' can be told from every other in the caller's mailbox:
    %% this runs in the embedder's own process, whose monitors are not ours.
    {Pid, Mon} = spawn_opt(fun() ->
                                   ok = wasm_lifetime:bind(Owner),
                                   PFun(Ctx)
                           end, [{monitor, [{tag, ?DOWN(Ref)}]}]),
    put(?PRODUCERS, [{Pid, Mon, Handle} | producers()]),
    ok.

-doc """
Queue a completion for `Handle` in the owner's own mailbox before the guest runs, so a
later `wait_on_set` finds it without blocking (the before-WAIT / retained-readiness
case). `Info` is as for `register_producer/2`.
""".
-spec deliver_before(non_neg_integer(), term()) -> ok.
deliver_before(Handle, Info) ->
    self() ! {async_ready, task_ref(), Handle, Info},
    ok.

-doc """
How far the guest instance `Inst` has raised backpressure (`backpressure.inc` less
`backpressure.dec`). While it is above zero the instance takes no new async call.
""".
-spec backpressure(wasm:instance()) -> non_neg_integer().
backpressure(Inst) ->
    case get(?BACKPRESSURE(Inst)) of undefined -> 0; N -> N end.

%%% ----------------------------------------------------------------- built-ins ---

-doc """
The core function a given async canon built-in binds to. Each returns
`fun(Ctx, Flats) -> {ok, Results} | {trap, Reason}` (the resource-intrinsic contract).
`Meta` carries what the built-in's encoding declares: `elem`, the element type of a
stream or future built-in, and `async`, whether a copy may return BLOCKED rather than
wait in place.
""".
-spec builtin(atom(), map()) -> function().
%% Every built-in traps while its instance runs a call that must not leave it
%% (a `realloc' or a `post-return'), as the specification has it. The context
%% slots are the exception: a toolchain keeps its stack pointer there, and a
%% `realloc' reads it.
builtin(Which, Meta) when Which =:= context_get; Which =:= context_set ->
    builtin_1(Which, Meta);
builtin(Which, Meta) ->
    F = builtin_1(Which, Meta),
    fun(Ctx, Flats) ->
        case wasm_canon:may_leave() of
            true -> F(Ctx, Flats);
            false -> {trap, cannot_leave}
        end
    end.

%% task.return: lift the result from the caller's memory and stash it for call_async.
builtin_1(task_return, #{result := Result}) ->
    fun(_Ctx, Flats) ->
        put(?TASK_RETURN, task_return_value(Result, Flats)),
        put(?RESOLVED, true),
        {ok, []}
    end;
%% The runtime never asks a task to cancel, and the specification traps a
%% `task.cancel' that answers no request.
builtin_1(task_cancel, _Meta) ->
    fun(_Ctx, _Flats) ->
        case get(?CANCEL(caller())) of
            undefined -> {trap, task_cancel_not_requested};
            _ ->
                put(?TASK_CANCELLED, true),
                put(?RESOLVED, true),
                {ok, []}
        end
    end;
%% context.get/set: a thread-local slot. wit-bindgen keeps its task pointer
%% there, and wasi-libc a thread's stack pointer and TLS base. An explicit
%% thread's slots are in its own process (`thread_side/1'), a task's implicit
%% thread's in the frame.
builtin_1(context_get, #{slot := Slot}) ->
    fun(_Ctx, _Flats) -> {ok, [get_context(Slot)]} end;
builtin_1(context_set, #{slot := Slot}) ->
    fun(_Ctx, [Value | _]) -> put(?CTX(Slot), Value), {ok, []} end;
%% thread.yield: let producers run, take what they sent, and report that the
%% task is not cancelled (0).
builtin_1(yield, #{cancellable := Cancellable}) ->
    fun(_Ctx, _Flats) ->
        Comp = thread_comp(),
        case get(?THREADS(Comp)) of
            undefined when Cancellable ->
                case take_cancel(caller()) of
                    true -> {ok, [1]};
                    false -> plain_yield(Cancellable)
                end;
            undefined ->
                plain_yield(Cancellable);
            _ ->
                thread_yield(Comp, Cancellable)
        end
    end;
builtin_1(backpressure_inc, _Meta) ->
    fun(_Ctx, _Flats) ->
        Key = ?BACKPRESSURE(task_instance()),
        case backpressure(task_instance()) + 1 of
            ?BACKPRESSURE_MAX -> {trap, backpressure_overflow};
            N -> put(Key, N), {ok, []}
        end
    end;
builtin_1(backpressure_dec, _Meta) ->
    fun(_Ctx, _Flats) ->
        case backpressure(task_instance()) of
            0 -> {trap, backpressure_underflow};
            1 -> erase(?BACKPRESSURE(task_instance())), {ok, []};
            N -> put(?BACKPRESSURE(task_instance()), N - 1), {ok, []}
        end
    end;
%% waitable-set: a set of waitables the guest waits on. Membership is guest-controlled.
builtin_1(waitable_set_new, _Meta) ->
    fun(_Ctx, _Flats) -> H = next_handle(), put(?WSET(H), []), {ok, [H]} end;
builtin_1(waitable_join, _Meta) ->
    fun(_Ctx, [W, Set | _]) -> join(W, Set), {ok, []} end;
builtin_1(waitable_set_drop, _Meta) ->
    fun(_Ctx, [Set | _]) ->
        case get(?WSET(Set)) of
            [_ | _] -> {trap, waitable_set_not_empty};
            _       -> erase(?WSET(Set)), {ok, []}
        end
    end;
%% waitable-set.poll(set, ptr): non-blocking. Deliver one ready event (writing its two
%% payload words at ptr, returning the event code) else NONE.
builtin_1(waitable_set_poll, _Meta) ->
    fun(_Ctx, [Set, Ptr | _]) -> wait_write(Set, Ptr, nonblocking) end;
%% waitable-set.wait(set, ptr): blocks until a member is deliverable, writes its
%% payload at ptr, returns the event code. A producer that fails, or a wait nothing
%% can ever end, traps.
builtin_1(waitable_set_wait, _Meta) ->
    fun(_Ctx, [Set, Ptr | _]) -> wait_write(Set, Ptr, blocking) end;
%% stream/future `new` mints a packed pair: reader in the LOW 32 bits, writer in the
%% high (per the ABI).
builtin_1(stream_new, Meta) ->
    fun(_Ctx, _Flats) -> {ok, [new_pair(stream, elem(Meta))]} end;
builtin_1(future_new, Meta) ->
    fun(_Ctx, _Flats) -> {ok, [new_pair(future, elem(Meta))]} end;
builtin_1(future_read, Meta) ->
    fun(_Ctx, [H, Ptr | _]) -> copy(read, future, Meta, H, Ptr, 1) end;
builtin_1(stream_read, Meta) ->
    fun(_Ctx, [H, Ptr, Count | _]) -> copy(read, stream, Meta, H, Ptr, Count) end;
builtin_1(future_write, Meta) ->
    fun(_Ctx, [W, Ptr | _]) -> copy(write, future, Meta, W, Ptr, 1) end;
builtin_1(stream_write, Meta) ->
    fun(_Ctx, [W, Ptr, Count | _]) -> copy(write, stream, Meta, W, Ptr, Count) end;
builtin_1(stream_cancel_read, _Meta) ->
    fun(_Ctx, [H | _]) -> cancel_copy(read, stream, H) end;
builtin_1(stream_cancel_write, _Meta) ->
    fun(_Ctx, [H | _]) -> cancel_copy(write, stream, H) end;
builtin_1(future_cancel_read, _Meta) ->
    fun(_Ctx, [H | _]) -> cancel_copy(read, future, H) end;
builtin_1(future_cancel_write, _Meta) ->
    fun(_Ctx, [H | _]) -> cancel_copy(write, future, H) end;
builtin_1(stream_drop_readable, _Meta) ->
    fun(_Ctx, [H | _]) -> drop_end(read, stream, H) end;
builtin_1(stream_forward, Meta) ->
    fun(_Ctx, [RI, WI]) -> forward(stream, elem(Meta), RI, WI) end;
builtin_1(future_forward, Meta) ->
    fun(_Ctx, [RI, WI]) -> forward(future, elem(Meta), RI, WI) end;
builtin_1(stream_drop_writable, _Meta) ->
    fun(_Ctx, [H | _]) -> drop_end(write, stream, H) end;
builtin_1(future_drop_readable, _Meta) ->
    fun(_Ctx, [H | _]) -> drop_end(read, future, H) end;
builtin_1(future_drop_writable, _Meta) ->
    fun(_Ctx, [H | _]) -> drop_end(write, future, H) end;
builtin_1(subtask_cancel, _Meta) ->
    fun(_Ctx, [H | _]) -> subtask_cancel(H) end;
builtin_1(subtask_drop, _Meta) ->
    fun(_Ctx, [H | _]) -> subtask_drop(H) end;
%% error-context.new(ptr, len): keep the guest's message under a fresh handle.
builtin_1(error_context_new, _Meta) ->
    fun(_Ctx, [Ptr, Len | _]) ->
        {[Msg], _} = wasm_canon:lift_params(task_instance(), [string], [Ptr, Len]),
        H = next_handle(),
        put(?ERRCTX(H), Msg),
        {ok, [H]}
    end;
%% error-context.debug-message(handle, ptr): the message, lowered as a string (through
%% the built-in's realloc) at ptr.
builtin_1(error_context_debug_message, _Meta) ->
    fun(_Ctx, [H, Ptr | _]) ->
        case get(?ERRCTX(H)) of
            undefined -> {trap, unknown_error_context};
            Msg ->
                ok = wasm_canon:store_value(task_instance(), string, Ptr, Msg),
                {ok, []}
        end
    end;
builtin_1(error_context_drop, _Meta) ->
    fun(_Ctx, [H | _]) ->
        case erase(?ERRCTX(H)) of
            undefined -> {trap, unknown_error_context};
            _ -> {ok, []}
        end
    end;
%% The cooperative thread built-ins: see "cooperative threads" below.
builtin_1(thread_index, _Meta) ->
    fun(_Ctx, _Flats) -> {ok, [current_thread(thread_comp())]} end;
builtin_1(thread_new_indirect, #{table := Table}) ->
    fun(_Ctx, [Fi, C]) -> new_thread(thread_comp(), Table, Fi, C) end;
builtin_1(thread_resume_later, _Meta) ->
    fun(_Ctx, [I]) -> resume_later(thread_comp(), I) end;
builtin_1(thread_suspend, #{cancellable := Cancellable}) ->
    fun(_Ctx, _Flats) -> suspend(thread_comp(), Cancellable) end;
builtin_1(thread_suspend_then_resume, #{cancellable := Cancellable}) ->
    fun(_Ctx, [I]) -> switch_to(thread_comp(), I, suspended, Cancellable) end;
builtin_1(thread_yield_then_resume, #{cancellable := Cancellable}) ->
    fun(_Ctx, [I]) -> switch_to(thread_comp(), I, ready, Cancellable) end;
builtin_1(thread_suspend_then_promote, #{cancellable := Cancellable}) ->
    fun(_Ctx, [I]) -> promote(thread_comp(), I, suspended, Cancellable) end;
builtin_1(thread_yield_then_promote, #{cancellable := Cancellable}) ->
    fun(_Ctx, [I]) -> promote(thread_comp(), I, ready, Cancellable) end;
builtin_1(Which, _Meta) ->
    fun(_Ctx, _Flats) -> {trap, {unsupported_async_builtin, Which}} end.

elem(Meta) -> maps:get(elem, Meta, u8).

%% The value the guest returned through `task.return`. A resolved descriptor is lifted
%% normally; a result that is still an unresolved canon type index (a `future<T>`/
%% `stream<T>` or resource the guest returns) is an i32 handle, captured directly - the
%% caller reads the produced value from that handle, and from then on the host is its
%% reader. A `none` result is `undefined`.
task_return_value(none, _Flats) ->
    undefined;
task_return_value({type, _Idx}, [Handle | _]) ->
    H = Handle band 16#FFFFFFFF,
    hand_to_host(H),
    H;
task_return_value({type, _Idx}, []) ->
    undefined;
task_return_value(Result, Flats) ->
    {Lifted, _} = wasm_canon:lift_params(task_instance(), [Result], Flats),
    hd(Lifted).

%% The host reads a returned stream to its end, so a guest writing to it never
%% waits for room.
hand_to_host(H) ->
    case {get(?WAITABLE(H)), get(?MODE)} of
        {#{'end' := read}, start} -> ok = host_reader(H);
        %% Returned to another component, which reads it as a guest.
        {_, nested} -> ok;
        {#{'end' := read} = R, _} -> put(?WAITABLE(H), R#{host => true}), refill(H);
        _ -> ok
    end.

%%% ------------------------------------------------------------------ copies ---

%% `stream.read`/`write', `future.read`/`write': the end must be of the right kind
%% and idle (a second read of a future, or a read after the end, traps). A copy that
%% cannot complete now records itself and returns BLOCKED, or, for a built-in
%% declared without `async', waits in place for its own event. What producers
%% have sent but a wait has not yet taken in does not count: a copy sees the
%% state the last wait left.
copy(Dir, Kind, Meta, H, Ptr, Count) ->
    case get(?WAITABLE(H)) of
        #{'end' := Dir, kind := Kind, state := idle} = E ->
            case start_copy(Dir, Kind, H, E, Ptr, Count) of
                blocked when map_get(async, Meta) =:= false -> wait_own(H);
                blocked -> {ok, [?BLOCKED]};
                Payload -> {ok, [Payload]}
            end;
        #{'end' := Dir, kind := Kind} -> {trap, copy_not_idle};
        undefined -> {trap, unknown_waitable};
        _ -> {trap, wrong_end}
    end.

start_copy(read, Kind, H, R0, Ptr, Count) ->
    %% Only the instance that holds an end can use it: the caller owns it.
    #{buf := Buf, writer := Writer} = R = (pulled(H, R0))#{owner => comp()},
    case is_empty(Buf) of
        false ->
            put(?WAITABLE(H), R#{state => {copying, Ptr, Count}}),
            {event, _, _, Payload} = try_deliver(H),
            Payload;
        true when Writer =:= closed ->
            put(?WAITABLE(H), R#{state => done}),
            result(Kind, ?DROPPED, 0);
        true ->
            put(?WAITABLE(H), R#{state => {copying, Ptr, Count}}),
            blocked
    end;
start_copy(write, Kind, W, #{reader := RH} = Wr, Ptr, Count) ->
    case get(?WAITABLE(RH)) of
        %% A future the host sinks: its one value goes to the sink as it is
        %% written, as a stream's writes do, before the writer's drop says
        %% `eof'.
        #{'end' := read, host := sink, sink := Sink} when Kind =:= future ->
            Value = load_elems(maps:get(elem, Wr), Ptr, 1, future),
            _ = Sink([Value]),
            put(?WAITABLE(W), Wr#{state => done}),
            ?COMPLETED;
        #{'end' := read} = R when Kind =:= future ->
            Value = load_elems(maps:get(elem, Wr), Ptr, 1, future),
            put(?WAITABLE(RH), R#{buf => [Value], writer => closed,
                                  src => comp()}),
            put(?WAITABLE(W), Wr#{state => done}),
            ?COMPLETED;
        #{'end' := read, host := sink, sink := Sink, sink_max := Max} ->
            N = min(Count, Max),
            Items = load_elems(maps:get(elem, Wr), Ptr, N, stream),
            case Sink(Items) of
                ok -> result(stream, ?COMPLETED, N);
                closed ->
                    put(?WAITABLE(W), Wr#{state => done}),
                    result(Kind, ?DROPPED, 0)
            end;
        #{'end' := read} = R ->
            case min(Count, room(R)) of
                0 when Count > 0 ->
                    put(?WAITABLE(W), Wr#{state => {copying, Ptr, Count},
                                          owner => comp()}),
                    blocked;
                N ->
                    append(RH, R#{src => comp()},
                           load_elems(maps:get(elem, Wr), Ptr, N, stream)),
                    result(stream, ?COMPLETED, N)
            end;
        _ ->
            put(?WAITABLE(W), Wr#{state => done}),
            result(Kind, ?DROPPED, 0)
    end.

%% How many more elements the reader's buffer takes: a host reader takes all.
room(#{host := true}) -> ?MAX_COPY;
room(#{buf := Buf}) -> max(0, ?STREAM_BUFFER - len(Buf)).

append(RH, R, Items) ->
    put(?WAITABLE(RH), R#{buf => cat(maps:get(buf, R), Items)}).

%% After a reader takes elements, move what a waiting writer still holds into the
%% room made, and give the writer its STREAM_WRITE event.
refill(RH) ->
    case get(?WAITABLE(RH)) of
        #{peer := W} = R when W =/= undefined ->
            case get(?WAITABLE(W)) of
                #{state := {copying, Ptr, Count}, elem := D} = Wr ->
                    case min(Count, room(R)) of
                        0 -> ok;
                        N ->
                            append(RH, R#{src => owner(Wr)},
                                   load_elems(D, Ptr, N, stream)),
                            put(?WAITABLE(W),
                                Wr#{state => idle,
                                    pending => result(stream, ?COMPLETED, N)})
                    end;
                _ -> ok
            end;
        _ -> ok
    end.

%% `{stream,future}.cancel-{read,write}': only a pending copy can be cancelled. If
%% what it waited for has already arrived, the copy completes and its result is
%% returned; otherwise it ends with CANCELLED and nothing copied.
cancel_copy(Dir, Kind, H) ->
    ingest_available(task_ref(), ?POLL_DRAIN),
    case get(?WAITABLE(H)) of
        #{'end' := Dir, kind := Kind, state := {copying, _, _}} = E ->
            case try_deliver(H) of
                {event, _, _, Payload} -> {ok, [Payload]};
                none ->
                    put(?WAITABLE(H), E#{state => idle}),
                    {ok, [result(Kind, ?CANCELLED, 0)]}
            end;
        #{'end' := Dir, kind := Kind} -> {trap, no_copy_to_cancel};
        undefined -> {trap, unknown_waitable};
        _ -> {trap, wrong_end}
    end.

%% Dropping an end while it copies traps, and so does dropping a future's writer
%% before it has written. A dropped reader leaves its writer's copies DROPPED; a
%% dropped writer lets its reader see the end.
drop_end(Dir, Kind, H) ->
    case get(?WAITABLE(H)) of
        #{'end' := Dir, kind := Kind, state := {copying, _, _}} ->
            {trap, drop_while_copying};
        %% Forwarded: no longer the guest's.
        #{state := forwarded} ->
            {trap, unknown_waitable};
        #{'end' := write, kind := future, state := State} when State =/= done ->
            {trap, future_dropped_before_write};
        #{'end' := Dir, kind := Kind} = E ->
            forget_waitable(H),
            ok = detach(E),
            %% Nothing reads it any more, so whatever was filling it stops,
            %% and its creator is told.
            ok = stop_producer(H),
            ok = run_on_end(E),
            {ok, []};
        undefined -> {trap, unknown_waitable};
        _ -> {trap, wrong_end}
    end.

%% `{stream,future}.forward': what reaches the readable end `RI' goes on to
%% the reader of the writable end `WI', and the end of `RI' ends it. Both
%% handles leave the guest. Forwarding a stream's readable end into its own
%% writable end, or into one nobody reads, drops both.
%%
%% `RI' becomes a host sink, so whatever feeds it, a guest writer, a producer
%% or nothing more, is taken as it already is for a host that reads a stream.
forward(Kind, Elem, RI, WI) ->
    case {get(?WAITABLE(RI)), get(?WAITABLE(WI))} of
        {#{'end' := read, kind := Kind, elem := Elem, state := idle} = R1,
         #{'end' := write, kind := Kind, elem := Elem, state := idle} = W2} ->
            case in_set(RI) orelse in_set(WI) of
                true -> {trap, forward_end_in_waitable_set};
                false -> forward_1(RI, R1, WI, W2)
            end;
        {#{'end' := read, kind := Kind, elem := Elem},
         #{'end' := write, kind := Kind, elem := Elem}} ->
            {trap, forward_end_not_idle};
        {#{'end' := read, kind := Kind}, #{'end' := write, kind := Kind}} ->
            {trap, forward_type_mismatch};
        {undefined, _} -> {trap, unknown_waitable};
        {_, undefined} -> {trap, unknown_waitable};
        _ -> {trap, wrong_end}
    end.

forward_1(RI, R1, WI, W2) ->
    case maps:get(peer, R1, undefined) =:= WI
         orelse maps:get(reader, W2, undefined) =:= undefined of
        true ->
            forget_waitable(RI),
            ok = detach(R1),
            ok = stop_producer(RI),
            %% Nothing reads it any more, as for a dropped end: its maker is
            %% told, so what it reads from is let go.
            ok = run_on_end(R1),
            forget_waitable(WI),
            ok = detach(W2),
            {ok, []};
        false ->
            put(?WAITABLE(WI), W2#{state => forwarded}),
            ok = host_sink(RI, fun(eof) -> end_forward(WI);
                                  (Items) -> forward_items(WI, Items)
                               end),
            update(RI, fun(R) -> R#{state => forwarded} end),
            {ok, []}
    end.

in_set(H) -> get(?WSET_OF(H)) =/= undefined.

%% What the forwarded stream carries, into `WI''s reader, as a guest writer's
%% would go: a host sink takes it on, a future keeps its one value.
forward_items(WI, Items) ->
    case get(?WAITABLE(WI)) of
        #{reader := RH} ->
            case get(?WAITABLE(RH)) of
                #{'end' := read, host := sink, sink := Sink} -> Sink(Items);
                #{'end' := read, kind := future} = R ->
                    put(?WAITABLE(RH), R#{buf => Items, writer => closed}),
                    ok;
                #{'end' := read} = R ->
                    append(RH, R, Items),
                    ok;
                _ -> closed
            end;
        _ -> closed
    end.

end_forward(WI) ->
    case get(?WAITABLE(WI)) of
        undefined -> ok;
        W2 -> forget_waitable(WI), detach(W2)
    end.

detach(#{'end' := read, peer := W}) when W =/= undefined ->
    update(W, fun(Wr) -> Wr#{reader => undefined} end);
detach(#{'end' := write, reader := RH}) when RH =/= undefined ->
    update(RH, fun(R) -> R#{writer => closed, peer => undefined} end),
    %% A sink has nothing left to take once the guest's writer is gone; it is
    %% told, so it can report how the whole stream went.
    case get(?WAITABLE(RH)) of
        #{host := sink, sink := Sink} ->
            forget_waitable(RH),
            ok = release_end(RH),
            _ = Sink(eof),
            ok;
        _ -> ok
    end;
detach(_) ->
    ok.

update(H, Fun) ->
    case get(?WAITABLE(H)) of
        undefined -> ok;
        E -> put(?WAITABLE(H), Fun(E)), ok
    end.

forget_waitable(H) ->
    join(H, 0),
    _ = erase(?WSET_OF(H)),
    _ = erase(?WAITABLE(H)),
    ok.

%% The packed copy result: a stream carries its progress in the high bits.
result(stream, Code, N) -> Code bor (N bsl 4);
result(future, Code, _N) -> Code.

%%% --------------------------------------------------------------- subtasks ---

%% `subtask.cancel': a subtask whose result has already been delivered, or one
%% already cancelled, or one in a waitable-set, traps. One that has returned but
%% not been told is told now (RETURNED); one still running is stopped
%% (CANCELLED_BEFORE_RETURNED).
subtask_cancel(H) ->
    ingest_available(task_ref(), ?POLL_DRAIN),
    case {get(?WAITABLE(H)), get(?WSET_OF(H))} of
        {#{'end' := subtask}, Set} when Set =/= undefined ->
            {trap, subtask_in_waitable_set};
        {#{'end' := subtask, state := ready}, _} ->
            {event, _, _, State} = try_deliver(H),
            {ok, [State]};
        {#{'end' := subtask, state := awaiting} = S, _} ->
            case maps:find(maps:get(task, S, undefined), tasks()) of
                {ok, #{status := fiber} = Task} -> cancel_fiber_task(Task);
                _ -> cancel_subtask(H, S)
            end;
        {#{'end' := subtask}, _} ->
            {trap, subtask_already_resolved};
        {undefined, _} ->
            {trap, unknown_waitable};
        _ ->
            {trap, wrong_end}
    end.

%% A stackful task is asked to cancel, and goes on until it reports it: the
%% caller learns the outcome from the subtask's event.
cancel_fiber_task(#{fiber := #{pid := Pid}}) ->
    case get(?CANCEL(Pid)) of
        undefined -> put(?CANCEL(Pid), requested);
        _ -> ok
    end,
    {ok, [?BLOCKED]}.

%% Any other subtask stops at once.
cancel_subtask(H, S) ->
    stop_producer(H),
    %% A linked task goes with it, unresolved: nothing waits for it.
    _ = case S of
            #{task := Id} -> put(?TASKS, maps:remove(Id, tasks()));
            _ -> ok
        end,
    put(?WAITABLE(H), S#{state => cancelled}),
    {ok, [?SUBTASK_CANCELLED]}.

%% `subtask.drop': only once the subtask has resolved and the guest knows it.
subtask_drop(H) ->
    case get(?WAITABLE(H)) of
        #{'end' := subtask, state := State} when State =:= returned;
                                                  State =:= cancelled ->
            forget_waitable(H),
            {ok, []};
        #{'end' := subtask} -> {trap, subtask_not_resolved};
        undefined -> {trap, unknown_waitable};
        _ -> {trap, wrong_end}
    end.

-doc """
The core function an async-lowered import (`canon lower` with the async option) binds
to. The guest calls it with the lowered arguments plus a return-area pointer, expecting
a subtask status back. `Sig` is the import's `{Params, Result}`; `Fun` the host
implementation. This synchronous form runs the host function inline, writes its result
into the return area, and reports RETURNED at once, with no subtask handle (as the
specification has it for a call that has already resolved).

The three-argument form is the suspending case: the host function's result is computed
but delivered later, unless the function answers `{returned, Value}`, which completes
the call at once. The lowered call records a pending subtask, spawns a producer
(`PFun`, given the subtask handle) that signals completion when it chooses, and reports
the subtask STARTED, so the guest suspends. When the completion arrives the executor
writes the result into the return area and delivers a SUBTASK event to resume the guest.
""".
-spec async_lower({[wasm_canon:desc()], wasm_canon:desc() | none},
                  fun(([term()]) -> term())) -> function().
async_lower({Params, Result}, Fun) ->
    fun(_Ctx, Flats) ->
        Inst = task_instance(),
        {Terms, Rest} = wasm_canon:lift_async_params(Inst, Params, Flats),
        case Fun(Terms) of
            %% A task of another component that has not resolved: the call
            %% is a subtask that completes when that task does.
            {pending_task, Id, Finish} ->
                link_subtask(Result, Rest, Id, Finish);
            %% The callee's instance is busy: the call starts later.
            {pending_start, Comp, Start, Finish} ->
                defer_subtask(Result, Rest, Comp, Start, Finish);
            {returned, V} ->
                write_return_area(Inst, Result, Rest, V),
                {ok, [?SUBTASK_RETURNED]};
            V ->
                write_return_area(Inst, Result, Rest, V),
                {ok, [?SUBTASK_RETURNED]}
        end
    end.

defer_subtask(Result, Rest, Comp, Start, Finish) ->
    H = new_subtask(Result, Rest),
    put(?DEFERRED, deferred() ++ [{Comp, H, Start, Finish}]),
    {ok, [(H bsl 4) bor ?SUBTASK_STARTED]}.

new_subtask(Result, Rest) ->
    RetPtr = case Rest of [P | _] -> P; [] -> undefined end,
    H = next_handle(),
    put(?WAITABLE(H), #{'end' => subtask, result => Result, ret_ptr => RetPtr,
                        value => undefined, state => awaiting,
                        inst => task_instance()}),
    H.

deferred() -> case get(?DEFERRED) of undefined -> []; L -> L end.

-doc "Whether a fiber of component instance `Comp` waits in the frame.".
-spec fiber_waiting(term()) -> boolean().
fiber_waiting(undefined) -> false;
fiber_waiting(Comp) ->
    lists:any(fun(#{status := fiber, comp := C}) -> C =:= Comp;
                 (_) -> false
              end, maps:values(tasks())).

%% A fiber of `Comp' has returned: the oldest call that waited for it starts,
%% and completes its subtask, now or once it returns in turn.
start_deferred(Comp) ->
    case lists:keytake(Comp, 1, deferred()) of
        {value, {Comp, H, Start, Finish}, Rest} ->
            put(?DEFERRED, Rest),
            case with_saved(Start) of
                {ok, V} ->
                    update(H, fun(S) -> S#{state => ready, value => Finish(V)} end),
                    start_deferred(Comp);
                {pending_task, Id} ->
                    put(?TASKS, maps:update_with(
                                  Id, fun(T) -> T#{link => {H, Finish}} end, tasks())),
                    progress;
                {busy, Comp} ->
                    put(?DEFERRED, [{Comp, H, Start, Finish} | Rest]),
                    progress;
                {error, _} = E -> E
            end;
        false -> progress
    end.

link_subtask(Result, Rest, Id, Finish) ->
    RetPtr = case Rest of [P | _] -> P; [] -> undefined end,
    H = next_handle(),
    put(?WAITABLE(H), #{'end' => subtask, result => Result, ret_ptr => RetPtr,
                        value => undefined, state => awaiting,
                        inst => task_instance(), task => Id}),
    put(?TASKS, maps:update_with(Id, fun(T) -> T#{link => {H, Finish}} end,
                                 tasks())),
    {ok, [(H bsl 4) bor ?SUBTASK_STARTED]}.

-spec async_lower({[wasm_canon:desc()], wasm_canon:desc() | none},
                  fun(([term()]) -> term()), fun((map()) -> any())) -> function().
async_lower({Params, Result}, Fun, PFun) ->
    fun(_Ctx, Flats) ->
        Inst = task_instance(),
        {Terms, Rest} = wasm_canon:lift_async_params(Inst, Params, Flats),
        case Fun(Terms) of
            %% Nothing to wait for: the call completes at once, as the
            %% two-argument form does.
            {returned, Value} ->
                write_return_area(Inst, Result, Rest, Value),
                {ok, [?SUBTASK_RETURNED]};
            Value ->
                start_subtask(Result, Rest, Value, PFun)
        end
    end.

-doc """
The core function a synchronous lower of an async host import binds to: a
`canon lower` without the async option, of a function whose type is async.
The guest passes its arguments as any synchronous call does and gets the
result back the same way, so the call blocks its thread until the host
function has resolved. `PFun` is the producer of the three-argument
`async_lower/3`, or `none`.
""".
-spec sync_lower({[wasm_canon:desc()], wasm_canon:desc() | none},
                 fun(([term()]) -> term()), fun((map()) -> any()) | none) ->
          function().
sync_lower({Params, Result}, Fun, PFun) ->
    fun(_Ctx, Flats) ->
        Inst = task_instance(),
        {Terms, Rest} = wasm_canon:lift_params(Inst, Params, Flats),
        case Fun(Terms) of
            {returned, Value} ->
                sync_result(Inst, Result, Rest, Value);
            %% A call into another component's task has no synchronous form
            %% here.
            {pending_task, _, _} -> {trap, sync_lower_of_pending_task};
            {pending_start, _, _, _} -> {trap, sync_lower_of_pending_task};
            Value when PFun =:= none ->
                sync_result(Inst, Result, Rest, Value);
            Value ->
                %% The producer's result is kept on the subtask, not written:
                %% a result returned flat has no return area.
                case start_subtask(none, [], Value, PFun) of
                    {ok, [Status]} ->
                        H = Status bsr 4,
                        wait_or_block(
                          fun() -> try_deliver(H) end, blocking,
                          fun({event, _, _, ?SUBTASK_RETURNED}) ->
                                  #{value := V} = get(?WAITABLE(H)),
                                  forget_waitable(H),
                                  sync_result(Inst, Result, Rest, V);
                             ({event, _, _, _}) ->
                                  forget_waitable(H),
                                  {trap, subtask_cancelled};
                             ({error, Reason}) ->
                                  {trap, Reason}
                          end);
                    Trap ->
                        Trap
                end
        end
    end.

%% A synchronous call's result: flat when it is one core value, else stored
%% at the return-area pointer the guest passed last.
sync_result(_Inst, none, _Rest, _Value) ->
    {ok, []};
sync_result(Inst, Result, Rest, Value) ->
    case wasm_canon:result_via_memory(Result) of
        true ->
            write_return_area(Inst, Result, Rest, Value),
            {ok, []};
        false ->
            ok = wasm_canon:check_host_result(Result, Value),
            {ok, wasm_canon:lower_value(Inst, Result, Value)}
    end.

start_subtask(Result, Rest, Value, PFun) ->
    case get(?LIMIT) of
        Limit when is_integer(Limit) ->
            case length(producers()) >= Limit of
                true -> {trap, resource_limit_reached};
                false -> start_subtask_1(Result, Rest, Value, PFun)
            end;
        _ -> start_subtask_1(Result, Rest, Value, PFun)
    end.

start_subtask_1(Result, Rest, Value, PFun) ->
    RetPtr = case Rest of [P | _] -> P; [] -> undefined end,
    H = next_handle(),
    %% The return area is in the memory of the instance that made the call,
    %% which need not be the one running when the result arrives.
    put(?WAITABLE(H), #{'end' => subtask, result => Result, ret_ptr => RetPtr,
                        value => Value, state => awaiting, inst => task_instance()}),
    ok = register_producer(H, PFun, #{value => Value}),
    {ok, [(H bsl 4) bor ?SUBTASK_STARTED]}.

write_return_area(_Inst, none, _Rest, _Value)      -> ok;
write_return_area(_Inst, _Result, [undefined | _], _V) -> ok;
write_return_area(Inst, Result, [RetPtr | _], V)   ->
    %% What a host function returns is checked before it reaches the guest's
    %% memory, as `wasm_component:import_fun/2' checks it.
    ok = wasm_canon:check_host_result(Result, V),
    wasm_canon:store_value(Inst, Result, RetPtr, V);
write_return_area(_Inst, _Result, [], _Value)      -> ok.

-doc """
The value a guest producer wrote to a future/stream it returned: the future's value,
or every element a stream received (a binary for `stream<u8>`, else a list).
`call_async` reads this from the returned handle before the task frame is torn down.
""".
-spec take_produced(non_neg_integer()) -> {ok, term()} | error.
take_produced(H) ->
    case get(?WAITABLE(H)) of
        #{'end' := read, kind := future, buf := [V]} -> {ok, V};
        #{'end' := read, kind := stream, buf := Buf} -> {ok, Buf};
        _ -> error
    end.

%%% ------------------------------------------------------- wait (executor) side ---

-doc """
Block the task until a member of waitable-set `Set` has a deliverable completion, then
perform the copy into guest memory and return `{event, EventCode, Waitable, ReturnCode}`
for the executor to hand to the callback. `{error, Reason}` when a producer fails
without supplying what a pending copy needs, or when nothing is left that could end
the wait. Called by `wasm_component:call_async/4` on a WAIT status.
""".
-spec wait_on_set(non_neg_integer()) ->
          {event, non_neg_integer(), non_neg_integer(), integer()} | {error, term()}.
wait_on_set(Set) ->
    bump_waits(),
    fire_wait_hook(Set),
    case wait_core(fun() -> deliver_first(Set) end, blocking) of
        {event, _, _, _} = Event -> Event;
        {error, _} = Error -> Error
    end.

%% A guest waitable-set.wait/poll: run the core, write the two payload words at Ptr,
%% return the event code (0 = NONE). A failure traps.
wait_write(_Set, Ptr, _Mode) when Ptr rem 4 =/= 0 ->
    {trap, unaligned_event_pointer};
wait_write(Set, Ptr, Mode) ->
    Finish = fun({event, EC, E1, E2}) ->
                     ok = wasm:write_memory(
                            task_instance(), Ptr,
                            <<E1:32/little, (E2 band 16#FFFFFFFF):32/little>>),
                     {ok, [EC]};
                (none) ->
                     ok = wasm:write_memory(task_instance(), Ptr, <<0:64>>),
                     {ok, [?EV_NONE]};
                ({error, Reason}) ->
                     {trap, Reason}
             end,
    wait_or_block(fun() -> deliver_first(Set) end, Mode, Finish).

%% A copy declared without `async' waits for its own end's event and returns its
%% payload, as the built-in's result.
wait_own(H) ->
    wait_or_block(fun() -> try_deliver(H) end, blocking,
                  fun({event, _, _, Payload}) -> {ok, [Payload]};
                     ({error, Reason}) -> {trap, Reason}
                  end).

%% A blocking wait the owner makes for a fiber does not block the owner: the
%% fiber waits instead, as a task of the frame, and `Finish' answers it once
%% `Ready' has its event (`serve_fiber/2').
wait_or_block(Ready, Mode, Finish) ->
    case {Mode, get(?SERVING)} of
        {blocking, {_, _}} ->
            case wait_core(Ready, nonblocking) of
                none -> throw({?MODULE, fiber_block, Ready, Finish});
                Event -> Finish(Event)
            end;
        {blocking, undefined} ->
            case other_threads() of
                false -> Finish(wait_core(Ready, Mode));
                {Comp, Me} ->
                    case wait_core(Ready, nonblocking) of
                        none -> Finish(block_thread(Comp, Me, Ready));
                        Event -> Finish(Event)
                    end
            end;
        _ ->
            Finish(wait_core(Ready, Mode))
    end.

%% The implicit thread's instance and index, when the instance has other
%% threads to run while this one waits.
other_threads() ->
    Comp = thread_comp(),
    case maps:size(threads(Comp)) of
        0 -> false;
        _ ->
            Me = current_thread(Comp),
            case maps:size(threads(Comp)) of
                1 -> false;
                _ -> {Comp, Me}
            end
    end.

%% The implicit thread `Me' waits for `Ready': the other threads run, here,
%% until it has its event.
block_thread(Comp, Me, Ready) ->
    {ok, T} = thread(Comp, Me),
    set_thread(Comp, Me, T#{state := waiting, wait => {Ready, fun(E) -> E end}}),
    ok = wasm_instance:commit_inflight(),
    Answer = run_threads(Comp, Me, undefined, false),
    ok = wasm_instance:refresh_inflight(),
    case Answer of
        {event, Event} -> Event;
        {trap, Reason} -> {error, Reason};
        %% Picked without its event: nothing resumes a waiting thread so.
        {ok, _} -> {error, thread_resumed_without_event}
    end.

%% Ingest what is already queued and deliver if `Ready' finds an event; otherwise
%% block for the next producer message, or report `none' when non-blocking.
wait_core(Ready, Mode) ->
    Ref = task_ref(),
    ingest_available(Ref, ?POLL_DRAIN),
    case Ready() of
        {event, _, _, _} = Event -> Event;
        none when Mode =:= nonblocking -> none;
        none -> block_wait(Ready, Ref)
    end.

%% Every completion comes from a producer; with none left, nothing can end the
%% wait, which would otherwise hang the task for ever.
block_wait(Ready, Ref) ->
    case run_other() of
        progress -> again(Ready, Ref);
        {error, _} = E -> E;
        none -> block_wait_1(Ready, Ref)
    end.

block_wait_1(Ready, Ref) ->
    case producers() of
        [] -> {error, async_deadlock};
        _ ->
            receive
                {async_ready, Ref, H, Info} ->
                    ingest(H, Info),
                    again(Ready, Ref);
                {?DOWN(Ref), _Mon, process, Pid, Reason} ->
                    on_producer_down(Pid, Reason, Ready, Ref)
            end
    end.

%% A waiter lets the frame's other tasks run: the one it waits for may be one
%% of them, such as a task of another component its subtask stands for.
%% Between guest calls any task may run. Inside one (a stackful wait), only
%% another component's: the waiting instance is never entered again.
run_other() ->
    case runnable(maps:to_list(tasks())) of
        [] -> none;
        Tasks ->
            with_saved(fun() ->
                               case ready_task(Tasks) of
                                   {Id, Args} -> run_task(Id, Args);
                                   none -> none
                               end
                       end)
    end.

runnable([]) -> [];
runnable(Tasks) ->
    case {running(), comp()} of
        {0, _} -> Tasks;
        {_, undefined} -> [];
        {_, Mine} -> [T || {_, #{comp := C}} = T <- Tasks,
                           C =/= undefined, C =/= Mine]
    end.

again(Ready, Ref) ->
    case Ready() of
        {event, _, _, _} = Event -> Event;
        none -> block_wait(Ready, Ref)
    end.

%% A monitored producer died. Its data messages (ordered before the DOWN) are already
%% ingested; if a copy is now deliverable, deliver it. A producer that ended normally
%% after sending all it had is done; one that failed with a copy still waiting on it
%% fails the wait.
on_producer_down(Pid, Reason, Ready, Ref) ->
    {value, {Pid, _Mon, H}} = lists:keysearch(Pid, 1, producers()),
    forget_producer(Pid),
    ingest_available(Ref, ?POLL_DRAIN),
    case Ready() of
        {event, _, _, _} = Event -> Event;
        none when Reason =:= normal -> block_wait(Ready, Ref);
        none -> failed(H, Reason, Ready, Ref)
    end.

%% A failed producer is fatal only to a copy that still needs it.
failed(H, Reason, Ready, Ref) ->
    case get(?WAITABLE(H)) of
        #{state := {copying, _, _}} -> {error, {producer_failed, Reason}};
        #{'end' := subtask, state := awaiting} -> {error, {producer_failed, Reason}};
        _ -> block_wait(Ready, Ref)
    end.

%% Drain up to N already-queued completion messages into data state (no blocking).
ingest_available(_Ref, 0) -> ok;
ingest_available(Ref, N) ->
    receive
        {async_ready, Ref, H, Info} -> ingest(H, Info), ingest_available(Ref, N - 1)
    after 0 ->
        ok
    end.

%% Apply a producer message to a waitable's data state. No delivery here.
ingest(H, {value, V}) ->
    update(H, fun(#{'end' := read, kind := future, buf := []} = R) ->
                      R#{buf => [V], writer => closed};
                 (E) -> E
              end);
%% A stream the host has taken as a sink passes what a producer sends straight
%% on, and its end, as it does what a guest writes.
ingest(H, Info) ->
    case {get(?WAITABLE(H)), Info} of
        {#{sink := Sink}, {data, Items}} ->
            _ = Sink(Items),
            ok;
        {#{sink := Sink}, close} ->
            forget_waitable(H),
            ok = release_end(H),
            _ = Sink(eof),
            ok;
        _ ->
            ingest_state(H, Info)
    end.

ingest_state(H, {data, Items}) ->
    update(H, fun(#{'end' := read, kind := stream, buf := Buf, map := Map} = R) ->
                      (maps:remove(src, R))#{buf => cat(Buf, Map(Items))};
                 (#{'end' := read, kind := stream, buf := Buf} = R) ->
                      (maps:remove(src, R))#{buf => cat(Buf, Items)};
                 (E) -> E
              end);
ingest_state(H, close) ->
    update(H, fun(#{'end' := read} = R) -> R#{writer => closed};
                 (E) -> E
              end);
ingest_state(H, subtask_complete) ->
    update(H, fun(#{'end' := subtask, state := awaiting} = S) -> S#{state => ready};
                 (E) -> E
              end);
%% The producer has the result, such as the datagram a receive waited for.
ingest_state(H, {subtask_complete, Value}) ->
    update(H, fun(#{'end' := subtask, state := awaiting} = S) ->
                      S#{state => ready, value => Value};
                 (E) -> E
              end).

%% Find the first member of `Set` with a pending copy its state can satisfy, perform
%% the copy, and return one event.
deliver_first(Set) ->
    deliver_scan(members(Set)).

deliver_scan([]) -> none;
deliver_scan([H | Rest]) ->
    case try_deliver(H) of
        none  -> deliver_scan(Rest);
        Event -> Event
    end.

try_deliver(H) ->
    case get(?WAITABLE(H)) of
        #{'end' := read, state := {copying, Ptr, Count}} = R ->
            deliver_read(H, R, Ptr, Count);
        #{'end' := write, pending := Payload} = W ->
            put(?WAITABLE(H), maps:remove(pending, W)),
            {event, write_event(W), H, Payload};
        #{'end' := write, state := {copying, _, _}, reader := undefined,
          kind := Kind} = W ->
            put(?WAITABLE(H), W#{state => done}),
            {event, write_event(W), H, result(Kind, ?DROPPED, 0)};
        #{'end' := subtask, state := ready, result := Result, ret_ptr := RetPtr,
          value := Value0} = S ->
            %% A producer that needs the owner to make its result, such as a
            %% resource only the owner's table can hold, sends a fun.
            Value = case Value0 of
                        {in_owner, Make} -> Make();
                        _ -> Value0
                    end,
            write_return_area(maps:get(inst, S, task_instance()), Result, [RetPtr],
                              Value),
            put(?WAITABLE(H), S#{state => returned, value => Value}),
            {event, ?EV_SUBTASK, H, ?SUBTASK_RETURNED};
        #{'end' := subtask, state := cancelled_ready} = S ->
            put(?WAITABLE(H), S#{state => cancelled}),
            {event, ?EV_SUBTASK, H, ?SUBTASK_CANCELLED};
        _ ->
            none
    end.

deliver_read(H, #{kind := Kind, elem := D, buf := Buf, writer := Writer} = R,
             Ptr, Count) ->
    case is_empty(Buf) of
        false ->
            ok = check_owners(R),
            {Taken, Rest, N} = take(Buf, Count),
            ok = store_elems(D, Ptr, Taken, Kind),
            Next = case Kind of future -> done; stream -> idle end,
            put(?WAITABLE(H), R#{buf => Rest, state => Next}),
            refill(H),
            {event, read_event(Kind), H, result(Kind, ?COMPLETED, N)};
        true when Writer =:= closed ->
            put(?WAITABLE(H), R#{state => done}),
            {event, read_event(Kind), H, result(Kind, ?DROPPED, 0)};
        true ->
            none
    end.

%% A copy between two ends one component instance owns traps unless what it
%% copies is a number: the specification's temporary same-instance stream and
%% future restriction (Canonical ABI, `End.copy'). An end is used only by the
%% instance that holds it, so its owner is the component whose task made the
%% read (`owner') or the write (`src'); the host owns no end.
check_owners(#{owner := O, src := O, elem := D}) when O =/= undefined ->
    case numeric(D) of
        true -> ok;
        false -> wasm_error:trap(intra_component_copy, #{})
    end;
check_owners(_) ->
    ok.

numeric(D) ->
    lists:member(D, [none, u8, u16, u32, u64, s8, s16, s32, s64, f32, f64]).

owner(E) -> maps:get(owner, E, undefined).

read_event(future) -> ?EV_FUTURE_READ;
read_event(stream) -> ?EV_STREAM_READ.

write_event(#{kind := future}) -> ?EV_FUTURE_WRITE;
write_event(#{kind := stream}) -> ?EV_STREAM_WRITE.

fire_wait_hook(Set) ->
    case get(?WAIT_HOOK) of
        undefined -> ok;
        Pid       -> Pid ! {async_wait, task_ref(), Set}, ok
    end.

bump_waits() -> put(?WAITS, waits() + 1), ok.

%%% --------------------------------------------------------- waitable-set state ---

%% Transfer `W` into `Set`: remove it from its previous set first (a waitable is in at
%% most one set); `Set == 0` just removes it.
join(W, Set) ->
    case get(?WSET_OF(W)) of
        undefined -> ok;
        Old       -> put(?WSET(Old), lists:delete(W, members(Old)))
    end,
    case Set of
        0 -> erase(?WSET_OF(W));
        _ -> put(?WSET(Set), lists:usort([W | members(Set)])),
             put(?WSET_OF(W), Set)
    end,
    ok.

members(Set) -> case get(?WSET(Set)) of undefined -> []; L -> L end.

%%% -------------------------------------------------------------- producers ---

producers() -> case get(?PRODUCERS) of undefined -> []; L -> L end.

forget_producer(Pid) ->
    put(?PRODUCERS, lists:keydelete(Pid, 1, producers())),
    ok.

%% Stop the producer feeding `H' (a cancelled subtask's), and drop what it sent.
stop_producer(H) ->
    case lists:keytake(H, 3, producers()) of
        {value, {Pid, Mon, H}, Rest} ->
            exit(Pid, kill),
            ok = dead(Mon),
            put(?PRODUCERS, Rest),
            ok;
        false ->
            ok
    end.

%% Killed, then waited for: a `kill' does not wait, and a producer still running
%% can send after it. Messages from one process arrive in the order it sent
%% them and its `DOWN' after the last, so once every `DOWN' is in, everything
%% the producers sent is in the mailbox for `flush_stale/1' to take. Without
%% the wait some arrived after it and stayed, tagged with a task nobody reads.
stop_producers() ->
    Ps = producers(),
    _ = [exit(Pid, kill) || {Pid, _Mon, _H} <- Ps],
    _ = [dead(Mon) || {_Pid, Mon, _H} <- Ps],
    ok.

%% A killed process cannot refuse to die, so this is short; it is bounded all
%% the same, so a teardown never hangs.
dead(Mon) ->
    receive
        {?DOWN(_), Mon, process, _, _} -> ok
    after 5000 ->
        erlang:demonitor(Mon, [flush]),
        ok
    end.

%% Drop any completion or producer `DOWN' left over for this task after
%% teardown. Only this task's: the caller's own monitors stay in its mailbox.
flush_stale(Ref) ->
    receive
        {async_ready, Ref, _, _}          -> flush_stale(Ref);
        {?DOWN(Ref), _, process, _, _}    -> flush_stale(Ref)
    after 0 ->
        ok
    end.

%%% ---------------------------------------------------- tasks after their call ---

-doc """
Keep the running task in the frame after its call returns: it has resolved
(`task.return`) and its callback asked to wait on `Set` (`Code` 2) or to be
called again (`Code` 1). `pump/1` and the host-end calls give it its turns.
""".
-spec suspend_task({wasm:instance(), binary()}, 1 | 2, non_neg_integer(),
                   non_neg_integer()) -> reference().
suspend_task(Callback, Code, Set, Budget) ->
    ok = call_over(),
    _ = erase(?TASK_RETURN),
    Status = case Code of 1 -> yield; 2 -> {wait, Set} end,
    Task = #{callback => Callback, status => Status, ctx => save_ctx(),
             budget => Budget, inst => task_instance(), comp => comp(),
             mode => get(?MODE)},
    Id = make_ref(),
    put(?TASKS, (tasks())#{Id => Task}),
    Id.

-doc "How many tasks still run in this process's frame.".
-spec pending() -> [reference()].
pending() -> maps:keys(tasks()).

tasks() -> case get(?TASKS) of undefined -> #{}; T -> T end.

host_ends() -> case get(?HOST_ENDS) of undefined -> []; L -> L end.

-doc """
Run the pending tasks until every one has finished (`finished`), none can make
progress (`idle`: each waits for something only the host can give, such as room
in a stream the host reads), or `Timeout` milliseconds pass (`timeout`).
Answers how it stopped and how many tasks remain, or `{error, Reason}` when a
task traps. Once nothing is pending and the host holds no end, the frame is
torn down. `{error, reentrant}` from inside a guest call.
""".
-spec pump(timeout()) -> {finished | idle | timeout, non_neg_integer()} |
                         {error, term()}.
pump(Timeout) ->
    outside_guest(fun() -> pump_loop(deadline(Timeout)) end).

outside_guest(Fun) ->
    case running() of
        0 -> Fun();
        _ -> {error, reentrant}
    end.

pump_loop(Deadline) ->
    case pending() of
        [] ->
            ok = maybe_teardown(),
            {finished, 0};
        Tasks ->
            case step(Deadline) of
                progress -> pump_loop(Deadline);
                idle -> {idle, length(Tasks)};
                timeout -> {timeout, length(Tasks)};
                {error, _} = E -> E
            end
    end.

%% Never inside a guest call, nor while a call is in progress: that call's own
%% `end_task/0' ends the frame. Nor from inside a teardown.
maybe_teardown() ->
    case get(?TASK_REF) =/= undefined andalso running() =:= 0 andalso active() =:= 0
             andalso get(?TEARING) =:= undefined andalso not open_with_work() of
        true -> teardown();
        false -> ok
    end.

deadline(infinity) -> infinity;
deadline(Ms) -> erlang:monotonic_time(millisecond) + Ms.

%% One unit of progress: a pending task that can take an event takes it, or a
%% producer message is taken in. `idle' when nothing can: no task can take an
%% event and no producer is left to send one.
step(Deadline) ->
    case get(?RUNNING) of
        N when is_integer(N), N > 0 -> {error, reentrant};
        _ -> step_1(Deadline)
    end.

step_1(Deadline) ->
    Ref = task_ref(),
    ingest_available(Ref, ?POLL_DRAIN),
    case ready_task(maps:to_list(tasks())) of
        {Id, Args} -> run_task(Id, Args);
        none ->
            case producers() of
                [] -> idle;
                _ -> block(Ref, Deadline)
            end
    end.

ready_task([]) -> none;
ready_task([{Id, #{status := fiber, fiber := #{ready := Ready}} = Task} | Rest]) ->
    put(?TASK_INST, maps:get(inst, Task)),
    put_comp(#{component => maps:get(comp, Task, undefined)}),
    case Ready() of
        {event, _, _, _} = E -> {Id, {fiber_event, E}};
        none -> ready_task(Rest)
    end;
ready_task([{Id, #{status := yield}} | _]) -> {Id, [0, 0, 0]};
%% Delivering an event copies into the waiting task's memory, so its instance
%% is current first: tasks of two composed components wait in one frame.
ready_task([{Id, #{status := {wait, Set}} = Task} | Rest]) ->
    put(?TASK_INST, maps:get(inst, Task)),
    put_comp(#{component => maps:get(comp, Task, undefined)}),
    case deliver_first(Set) of
        {event, EC, E1, E2} -> {Id, [EC, E1, E2 band 16#FFFFFFFF]};
        none -> ready_task(Rest)
    end.

block(Ref, Deadline) ->
    Left = case Deadline of
               infinity -> infinity;
               _ -> max(0, Deadline - erlang:monotonic_time(millisecond))
           end,
    receive
        {async_ready, Ref, H, Info} ->
            ingest(H, Info),
            progress;
        {?DOWN(Ref), _Mon, process, Pid, Reason} ->
            {value, {Pid, _, H}} = lists:keysearch(Pid, 1, producers()),
            forget_producer(Pid),
            ingest_available(Ref, ?POLL_DRAIN),
            case Reason =:= normal orelse not needed(H) of
                true -> progress;
                false -> {error, {producer_failed, Reason}}
            end
    after Left ->
        timeout
    end.

needed(H) ->
    case get(?WAITABLE(H)) of
        #{state := {copying, _, _}} -> true;
        #{'end' := subtask, state := awaiting} -> true;
        _ -> false
    end.

%% Give task `Id' one callback turn.
run_task(Id, {fiber_event, Event}) ->
    run_fiber(Id, maps:get(Id, tasks()), Event);
run_task(Id, Args) ->
    #{callback := {CbInst, CbName}, ctx := Ctx, budget := Budget,
      inst := Inst} = Task = maps:get(Id, tasks()),
    case Budget of
        0 -> {error, async_budget_exhausted};
        _ ->
            restore_ctx(Ctx),
            put(?TASK_INST, Inst),
            put_comp(Task#{component => maps:get(comp, Task, undefined)}),
            put_mode(Task),
            _ = erase(?RESOLVED),
            Result = guest_call(fun() -> wasm:call(CbInst, CbName, Args) end),
            Task1 = resolve_link(Task),
            %% A task resolves once; anything it hands back again is dropped.
            _ = erase(?TASK_RETURN),
            _ = erase(?RESOLVED),
            Saved = save_ctx(),
            case Result of
                {ok, [Status]} ->
                    Bits = Status band 16#FFFFFFFF,
                    case {Bits band 16#F, Bits bsr 4} of
                        {0, _} -> finished(Id, Task1);
                        {1, _} -> next(Id, Task1, yield, Saved), progress;
                        {2, Set} -> next(Id, Task1, {wait, Set}, Saved), progress
                    end;
                {ok, _} -> {error, async_bad_result};
                {error, _} = E -> put(?TASKS, maps:remove(Id, tasks())), E
            end
    end.

put_mode(#{mode := M}) when M =/= undefined -> put(?MODE, M);
put_mode(_) -> ok.

%% A linked task that has resolved completes the subtask that stands for it
%% in its caller, with the value the caller gets (`Finish'). It no longer
%% stands for one: anything it resolves to again is dropped.
resolve_link(#{link := {H, Finish}} = Task) ->
    case {get(?TASK_CANCELLED), get(?RESOLVED)} of
        %% `task.cancel': the caller sees the subtask cancelled.
        {true, _} ->
            update(H, fun(#{'end' := subtask, state := awaiting} = S) ->
                              S#{state => cancelled_ready};
                         (E) -> E
                      end),
            maps:remove(link, Task);
        {_, true} ->
            V = Finish(get(?TASK_RETURN)),
            update(H, fun(#{'end' := subtask, state := awaiting} = S) ->
                              S#{state => ready, value => V};
                         (E) -> E
                      end),
            maps:remove(link, Task);
        _ -> Task
    end;
resolve_link(Task) ->
    Task.

%% A linked task that ends without resolving leaves its caller waiting for
%% ever: the call fails instead.
finished(Id, #{link := _}) ->
    put(?TASKS, maps:remove(Id, tasks())),
    {error, task_never_resolved};
finished(Id, _Task) ->
    put(?TASKS, maps:remove(Id, tasks())),
    progress.

%%% ------------------------------------------------------------------ fibers ---

-doc """
As `owner_side/1`, for a built-in that acts on the calling thread alone (a
context slot): an explicit thread runs it in its own process.
""".
-spec thread_side(function()) -> function().
thread_side(F) ->
    Owned = owner_side(F),
    fun(Ctx, Flats) ->
        case get(?IN_THREAD) of
            true -> F(Ctx, Flats);
            undefined -> Owned(Ctx, Flats)
        end
    end.

-doc """
Wrap a core function the host provides to a guest (an import, an async
built-in, a resource intrinsic): run in a fiber, it is run by the owner, which
holds the frame and the host's resources, and its answer, or what it raised,
comes back to the fiber.
""".
-spec owner_side(function()) -> function().
owner_side(F) ->
    %% Made where the instance is linked, which is its owner: the function
    %% stays there, and a thread asks for it by key. A call's context holds
    %% the whole instance, and a function may too, so sending either to the
    %% owner copies all of it, for every call (measured: 250 MB and 0.38 s a
    %% call for a 5.6 MB module).
    Key = erlang:unique_integer([positive]),
    put(?OWNER_FUN(Key), F),
    put(?OWNER_KEYS, [Key | owner_keys()]),
    fun(Ctx, Flats) ->
        case get(?FIBER) of
            undefined -> F(Ctx, Flats);
            {Owner, Ref} ->
                case get(?IN_THREAD) of
                    undefined ->
                        fiber_call(Owner, Ref, fun() -> F(Ctx, Flats) end);
                    true ->
                        %% Another thread of the same instances may run before
                        %% this call returns: it sees what this one did, and
                        %% this one, after, what it did.
                        ok = wasm_instance:commit_inflight(),
                        try thread_call(Owner, Ref, Key, F, Ctx, Flats)
                        after ok = wasm_instance:refresh_inflight()
                        end
                end
        end
    end.

thread_call(Owner, Ref, Key, F, #{instance := Inst} = Ctx, Flats) ->
    Id = wasm_instance:id(Inst),
    Small = maps:without([instance, mut], Ctx),
    case fiber_call(Owner, Ref, fun() -> owner_call(Key, Id, Small, Flats) end) of
        %% An owner that did not link the instance (it was handed over) has
        %% no function under the key: it is sent, the slow way.
        owner_fun_unknown ->
            fiber_call(Owner, Ref, fun() -> F(Ctx, Flats) end);
        Answer ->
            Answer
    end;
thread_call(Owner, Ref, _Key, F, Ctx, Flats) ->
    fiber_call(Owner, Ref, fun() -> F(Ctx, Flats) end).

%% In the owner: the context is rebuilt from its own copy of the instance,
%% whose state the thread has just committed.
owner_call(Key, Id, Small, Flats) ->
    case {get(?OWNER_FUN(Key)), wasm_instance:lookup(Id)} of
        {F, {ok, Inst}} when is_function(F) ->
            F(Small#{instance => Inst, mut => wasm_instance:mut(Inst)}, Flats);
        _ ->
            owner_fun_unknown
    end.

owner_keys() -> case get(?OWNER_KEYS) of undefined -> []; L -> L end.

-doc """
The keys of the host functions `owner_side/1` has kept since the last call:
`wasm_component` takes them when it has linked an instance, and gives them to
`forget_owner_funs/1` when it destroys it.
""".
-spec take_owner_keys() -> [pos_integer()].
take_owner_keys() ->
    Keys = owner_keys(),
    _ = erase(?OWNER_KEYS),
    Keys.

-doc "Forget the host functions kept under `Keys` (`take_owner_keys/0`).".
-spec forget_owner_funs([pos_integer()]) -> ok.
forget_owner_funs(Keys) ->
    lists:foreach(fun(Key) -> erase(?OWNER_FUN(Key)) end, Keys).

%% While it waits, the fiber runs what the owner sends back into the guest
%% (an allocation for a result), since the guest's call is here.
fiber_call(Owner, Ref, Fun) ->
    Owner ! {fiber_call, Ref, self(), Fun},
    fiber_wait(Owner, Ref).

fiber_wait(Owner, Ref) ->
    receive
        {fiber_reply, Ref, Answer} -> unwrap(Answer);
        {fiber_reenter, Ref, G} ->
            Owner ! {fiber_reentered, Ref, protect(G)},
            fiber_wait(Owner, Ref)
    end.

protect(G) ->
    try {value, G()}
    catch Class:Reason:Stack -> {raise, Class, Reason, Stack}
    end.

unwrap({value, V}) -> V;
unwrap({raise, Class, Reason, Stack}) -> erlang:raise(Class, Reason, Stack).

-doc """
Run `Fun`, a call back into a guest, where the guest's call is: in the fiber
the owner is serving, if it is serving one, else here.
""".
-spec reenter(fun(() -> T)) -> T.
reenter(Fun) ->
    case get(?SERVING) of
        undefined -> Fun();
        {Pid, Ref} ->
            Pid ! {fiber_reenter, Ref, Fun},
            receive {fiber_reentered, Ref, Answer} -> unwrap(Answer) end
    end.

-doc """
Run `Call`, a stackful task's whole guest call, in a fiber of its own, and
serve it until it ends (`{done, Result}`) or waits (`{waiting, Fiber}`, for
`suspend_fiber/2`). Its stack is its own, so while it waits the caller below
it goes on.
""".
-spec start_fiber(fun(() -> term())) -> {done, term()} | {waiting, map()} |
                                        {error, term()}.
start_fiber(Call) ->
    Owner = self(),
    Ref = make_ref(),
    {Pid, Mon} = spawn_opt(
                   fun() ->
                           ok = wasm_lifetime:bind(Owner),
                           put(?FIBER, {Owner, Ref}),
                           Owner ! {fiber_done, Ref, protect(Call)}
                   end, guest_spawn_opts()),
    put(?FIBERS, [{Pid, Mon} | fibers()]),
    serve_fiber(#{pid => Pid, mon => Mon, ref => Ref}).

fibers() -> case get(?FIBERS) of undefined -> []; L -> L end.

%% A fiber or a thread runs guest code for this process, so it takes this
%% process's heap floor and ceiling. Spawned with neither, it started at the
%% emulator's default floor and with no ceiling: a worker's `max_heap_words'
%% bounded nothing a guest ran in a thread.
guest_spawn_opts() ->
    [{min_heap_size, Min}, {max_heap_size, Max}] =
        process_info(self(), [min_heap_size, max_heap_size]),
    [{monitor, [{tag, ?FIBER_DOWN}]}, {min_heap_size, Min},
     {max_heap_size, Max}].

%% Answer the fiber's calls, one at a time, as a guest call of this process,
%% until it ends or waits.
serve_fiber(#{pid := Pid, ref := Ref} = F) ->
    put(?SERVING, {Pid, Ref}),
    put(?RUNNING, running() + 1),
    try serve_loop(F)
    after
        put(?RUNNING, running() - 1),
        erase(?SERVING)
    end.

serve_loop(#{pid := Pid, mon := Mon, ref := Ref} = F) ->
    receive
        {fiber_call, Ref, Pid, Fun} ->
            try Fun() of
                V -> Pid ! {fiber_reply, Ref, {value, V}}, serve_loop(F)
            catch
                throw:{?MODULE, fiber_block, Ready, Finish} ->
                    {waiting, F#{ready => Ready, finish => Finish}};
                Class:Reason:Stack ->
                    Pid ! {fiber_reply, Ref, {raise, Class, Reason, Stack}},
                    serve_loop(F)
            end;
        {fiber_done, Ref, Answer} ->
            forget_fiber(Pid),
            receive {?FIBER_DOWN, Mon, process, Pid, _} -> ok end,
            case Answer of
                {value, V} -> {done, V};
                {raise, _, Reason, _} -> {error, {fiber_failed, Reason}}
            end;
        {?FIBER_DOWN, Mon, process, Pid, Reason} ->
            forget_fiber(Pid),
            {error, {fiber_failed, Reason}}
    end.

forget_fiber(Pid) ->
    _ = erase(?CANCEL(Pid)),
    put(?FIBERS, lists:keydelete(Pid, 1, fibers())).

-doc """
Keep a waiting fiber as a task of the frame, as `suspend_task/4` keeps a
callback task: the executor resumes it once its wait has an event.
""".
-spec suspend_fiber(map()) -> reference().
suspend_fiber(F) ->
    ok = call_over(),
    _ = erase(?TASK_RETURN),
    Task = #{fiber => F, status => fiber, ctx => save_ctx(), budget => ?MAX_COPY,
             inst => task_instance(), comp => comp(), mode => get(?MODE)},
    Id = make_ref(),
    put(?TASKS, (tasks())#{Id => Task}),
    Id.

%% Answer the fiber's wait and serve it again, until it ends or waits again.
run_fiber(Id, #{fiber := #{pid := Pid, ref := Ref, finish := Finish} = F} = Task,
          Event) ->
    restore_ctx(maps:get(ctx, Task)),
    put(?TASK_INST, maps:get(inst, Task)),
    put_comp(Task#{component => maps:get(comp, Task, undefined)}),
    put_mode(Task),
    _ = erase(?RESOLVED),
    %% Finishing the wait may run the fiber's other threads first, as the
    %% fiber's own call is answered, and they may all wait again.
    put(?SERVING, {Pid, Ref}),
    Reply = try {value, Finish(Event)}
            catch
                throw:{?MODULE, fiber_block, Ready1, Finish1} -> {block, Ready1, Finish1};
                Class:Reason:Stack -> {raise, Class, Reason, Stack}
            after erase(?SERVING)
            end,
    case Reply of
        {block, R1, F1} ->
            put(?TASKS, (tasks())#{Id => Task#{fiber => F#{ready => R1, finish => F1},
                                               ctx => save_ctx()}}),
            progress;
        _ ->
            Pid ! {fiber_reply, Ref, Reply},
            run_fiber_1(Id, Task, F)
    end.

run_fiber_1(Id, Task, F) ->
    Outcome = serve_fiber(maps:without([ready, finish], F)),
    Task1 = resolve_link(Task),
    _ = erase(?TASK_RETURN),
    _ = erase(?RESOLVED),
    _ = erase(?TASK_CANCELLED),
    case Outcome of
        {waiting, F1} ->
            put(?TASKS, (tasks())#{Id => Task1#{fiber => F1, ctx => save_ctx()}}),
            progress;
        %% The fiber's call ended in a trap or another error: so does the
        %% task, with it.
        {done, {error, _} = E} ->
            put(?TASKS, maps:remove(Id, tasks())),
            E;
        {done, _} ->
            case finished(Id, Task1) of
                progress -> start_deferred(maps:get(comp, Task1, undefined));
                Other -> Other
            end;
        {error, _} = E -> put(?TASKS, maps:remove(Id, tasks())), E
    end.

%%% ------------------------------------------------------ cooperative threads ---
%%
%% A component instance's threads take turns: one runs, the others are
%% suspended (only another thread resumes them), ready (the scheduler may run
%% them) or waiting (for an event). The implicit thread of a task runs where
%% the task runs, in this process or in a fiber, and is a `stack' thread: when
%% it stops, the built-in it called runs the others here, and returns once it
%% is picked again. An explicit thread, made by `thread.new-indirect', is a
%% `remote' thread: a process of its own, which calls its built-ins here, as a
%% fiber does, and stops by waiting for the answer to one.

%% The component instance a thread built-in acts for.
thread_comp() ->
    case get(?SERVING) of
        {Pid, _} ->
            case get(?THREAD_COMP(Pid)) of
                undefined -> comp();
                C -> C
            end;
        undefined ->
            case wasm_resources:current() of
                undefined -> comp();
                Id -> Id
            end
    end.

%% The process whose guest code made the call being answered.
caller() ->
    case get(?SERVING) of
        {Pid, _} -> Pid;
        undefined -> self()
    end.

threads(Comp) -> case get(?THREADS(Comp)) of undefined -> #{}; M -> M end.

thread(Comp, I) -> maps:find(I, threads(Comp)).

set_thread(Comp, I, T) -> put(?THREADS(Comp), (threads(Comp))#{I => T}).

add_thread(Comp, T) ->
    I = case get(?THREAD_NEXT(Comp)) of undefined -> 1; N -> N end,
    put(?THREAD_NEXT(Comp), I + 1),
    set_thread(Comp, I, T),
    I.

drop_thread(Comp, I, Pid) ->
    put(?THREADS(Comp), maps:remove(I, threads(Comp))),
    _ = erase(?THREAD_OF(Pid, Comp)),
    _ = erase(?THREAD_COMP(Pid)),
    ok.

-doc """
Whether the component instance `Comp` holds nothing an image cannot keep: no
task frame open with work in it (a pending task, a host-held end) and no
thread. A snapshot of it is refused otherwise.
""".
-spec quiet(term()) -> ok | {error, async_frame_open | threads_live}.
quiet(Comp) ->
    case {open_with_work(), maps:size(threads(Comp))} of
        {true, _} -> {error, async_frame_open};
        {false, 0} -> ok;
        {false, _} -> {error, threads_live}
    end.

-doc """
Stop every thread of the component instance `Comp` and forget its threads
table. `wasm_component:destroy/1` calls it.
""".
-spec drop_threads(term()) -> ok.
drop_threads(Comp) ->
    lists:foreach(
      fun({I, T}) ->
              case T of
                  #{kind := remote, pid := Pid, mon := Mon} ->
                      exit(Pid, kill),
                      receive {?FIBER_DOWN, Mon, process, Pid, _} -> ok
                      after 5000 -> erlang:demonitor(Mon, [flush])
                      end,
                      forget_fiber(Pid);
                  _ -> ok
              end,
              drop_thread(Comp, I, maps:get(pid, T, undefined))
      end, maps:to_list(threads(Comp))),
    _ = erase(?THREADS(Comp)),
    _ = erase(?THREAD_NEXT(Comp)),
    _ = erase(?READY(Comp)),
    ok.

%% The running thread: the caller's, made the first time it asks.
current_thread(Comp) ->
    Pid = caller(),
    case get(?THREAD_OF(Pid, Comp)) of
        undefined ->
            I = add_thread(Comp, #{kind => stack, pid => Pid, state => running}),
            put(?THREAD_OF(Pid, Comp), I),
            I;
        I -> I
    end.

push_ready(Comp, I) ->
    put(?READY(Comp), ready(Comp) ++ [I]).

ready(Comp) -> case get(?READY(Comp)) of undefined -> []; L -> L end.

pop_ready(Comp) ->
    case ready(Comp) of
        [] -> none;
        [I | Rest] -> put(?READY(Comp), Rest), I
    end.

new_thread(Comp, Table, Fi, C) ->
    _ = current_thread(Comp),
    case wasm_exec:table_func(Table, Fi, {functype, [i32], []}) of
        {ok, FInst, F} ->
            {ok, [add_thread(Comp, #{kind => remote, state => suspended,
                                     start => {FInst, F, C}})]};
        {trap, _} = T ->
            T
    end.

resume_later(Comp, I) ->
    case thread(Comp, I) of
        {ok, #{state := suspended} = T} ->
            set_thread(Comp, I, T#{state := ready}),
            push_ready(Comp, I),
            {ok, []};
        {ok, _} -> {trap, thread_not_suspended};
        error -> {trap, unknown_thread}
    end.

suspend(Comp, Cancellable) ->
    stop(Comp, current_thread(Comp), suspended, undefined, Cancellable).

thread_yield(Comp, Cancellable) ->
    stop(Comp, current_thread(Comp), ready, undefined, Cancellable).

%% `thread.yield' in an instance with no threads. A stackful task's lets its
%% caller run: its fiber waits, ready at once.
plain_yield(Cancellable) ->
    case get(?SERVING) of
        {Pid, _} ->
            throw({?MODULE, fiber_block,
                   fun() -> {event, 0, 0, 0} end,
                   fun(_) -> {ok, [cancelled(Pid, Cancellable)]} end});
        undefined ->
            erlang:yield(),
            ingest_available(task_ref(), ?POLL_DRAIN),
            {ok, [0]}
    end.

%% What a cancellable wait reports: 1 once, for a cancellation asked of the
%% task, else 0.
cancelled(Pid, true) -> case take_cancel(Pid) of true -> 1; false -> 0 end;
cancelled(_Pid, false) -> 0.

take_cancel(Pid) ->
    case get(?CANCEL(Pid)) of
        requested -> put(?CANCEL(Pid), delivered), true;
        _ -> false
    end.

%% `-then-resume': run `I', which must be suspended. A cancellation pending
%% for a cancellable one is reported first, whatever `I' is doing, as wasmtime
%% does.
switch_to(Comp, I, MyState, Cancellable) ->
    case Cancellable andalso take_cancel(caller()) of
        true -> {ok, [1]};
        false -> switch_to_1(Comp, I, MyState, Cancellable)
    end.

switch_to_1(Comp, I, MyState, Cancellable) ->
    Me = current_thread(Comp),
    case thread(Comp, I) of
        {ok, #{state := suspended}} when I =/= Me ->
            stop(Comp, Me, MyState, I, Cancellable);
        {ok, _} -> {trap, thread_not_suspended};
        error -> {trap, unknown_thread}
    end.

%% `-then-promote': run `I' if it is ready, else just stop.
promote(Comp, I, MyState, Cancellable) ->
    case Cancellable andalso take_cancel(caller()) of
        true -> {ok, [1]};
        false -> promote_1(Comp, I, MyState, Cancellable)
    end.

promote_1(Comp, I, MyState, Cancellable) ->
    case current_thread(Comp) of
        I -> {trap, thread_promotes_itself};
        Me ->
            case thread(Comp, I) of
                {ok, #{state := ready}} ->
                    put(?READY(Comp), ready(Comp) -- [I]),
                    stop(Comp, Me, MyState, I, Cancellable);
                {ok, _} -> stop(Comp, Me, MyState, undefined, Cancellable);
                error -> {trap, unknown_thread}
            end
    end.

%% The running thread `Me' stops, `suspended' or `ready', and `Target' (or
%% the oldest ready thread) runs.
%% A cancellable stop with a cancellation pending reports it instead.
stop(Comp, Me, MyState, Target, Cancellable) ->
    case Cancellable andalso take_cancel(caller()) of
        true -> {ok, [1]};
        false -> stop_1(Comp, Me, MyState, Target, Cancellable)
    end.

stop_1(Comp, Me, MyState, Target, Cancellable) ->
    {ok, T} = thread(Comp, Me),
    set_thread(Comp, Me, T#{state := MyState}),
    MyState =:= ready andalso push_ready(Comp, Me),
    case T of
        #{kind := remote} ->
            throw({?MODULE, thread_block, Target});
        #{kind := stack} ->
            %% Its state goes where the next thread reads it, from the process
            %% its guest code runs in, and comes back from there after.
            ok = reenter(fun wasm_instance:commit_inflight/0),
            Answer = run_threads(Comp, Me, Target, Cancellable),
            ok = reenter(fun wasm_instance:refresh_inflight/0),
            case Answer of
                {ok, [0]} -> {ok, [cancelled(caller(), Cancellable)]};
                _ -> Answer
            end
    end.

%% Run threads until `Waiter' is picked.
run_threads(Comp, Waiter, Target, Cancellable) ->
    case pick(Comp, Target) of
        {run, Waiter} ->
            {ok, T} = thread(Comp, Waiter),
            set_thread(Comp, Waiter, T#{state := running}),
            {ok, [0]};
        none ->
            stalled(Comp, Waiter, Cancellable);
        %% The waiter is the implicit thread, in a wait of its own
        %% (`block_thread/3'): it goes on with its event.
        {resume, Waiter, _Finish, Event} ->
            {ok, T} = thread(Comp, Waiter),
            set_thread(Comp, Waiter,
                       maps:without([wait, event], T#{state := running})),
            {event, Event};
        {run, I} ->
            case thread(Comp, I) of
                {ok, #{kind := remote, pid := _} = T} ->
                    {switch, Next} = run_remote(Comp, I, T, {value, {ok, [0]}}),
                    run_threads(Comp, Waiter, Next, Cancellable);
                {ok, #{kind := remote} = T} ->
                    {switch, Next} = run_remote(Comp, I, T, start),
                    run_threads(Comp, Waiter, Next, Cancellable);
                _ ->
                    %% Another task's implicit thread, below this one on the
                    %% stack: it runs once this one has returned.
                    {trap, thread_not_reachable}
            end;
        {resume, I, Finish, Event} ->
            {ok, T} = thread(Comp, I),
            {switch, Next} = run_remote(Comp, I, maps:without([wait, event], T),
                                        {finish, Finish, Event}),
            run_threads(Comp, Waiter, Next, Cancellable)
    end.

%% The thread to run: the target, else the oldest ready thread, else a
%% waiting thread whose event has come.
pick(_Comp, I) when is_integer(I) -> {run, I};
pick(Comp, undefined) ->
    case pop_ready(Comp) of
        none -> waiting_event(Comp);
        I ->
            %% A thread that only yields is always ready: one whose event has
            %% come runs before it, or would never run.
            ingest_available(task_ref(), ?POLL_DRAIN),
            case waiting_event(Comp) of
                none -> {run, I};
                Resume -> put(?READY(Comp), [I | ready(Comp)]), Resume
            end
    end.

waiting_event(Comp) ->
    Waiting = lists:sort([{I, T} || {I, #{state := waiting} = T} <- maps:to_list(threads(Comp))]),
    waiting_event(Comp, Waiting).

waiting_event(_Comp, []) ->
    none;
waiting_event(Comp, [{I, #{wait := {Ready, Finish}} = T} | Rest]) ->
    %% `Ready' takes the event it finds, so a found one is kept until used.
    case maps:get(event, T, none) of
        none ->
            case Ready() of
                {event, _, _, _} = E ->
                    set_thread(Comp, I, T#{event => E}),
                    {resume, I, Finish, E};
                none -> waiting_event(Comp, Rest)
            end;
        E -> {resume, I, Finish, E}
    end.

%% Nothing of `Comp' can run while `Waiter' waits. A fiber's task gives its
%% caller the turn, and goes on once one of its threads can; this process
%% waits for an event, if a thread waits for one.
stalled(Comp, Waiter, Cancellable) ->
    {ok, #{pid := WPid}} = thread(Comp, Waiter),
    Ready = fun() ->
                    case runnable(Comp, WPid, Cancellable) of
                        true -> {event, 0, 0, 0};
                        false -> none
                    end
            end,
    case WPid =:= self() of
        false ->
            Finish = fun(_) ->
                             Answer = resume_waiter(Comp, Waiter, WPid, Cancellable),
                             ok = reenter(fun wasm_instance:refresh_inflight/0),
                             Answer
                     end,
            throw({?MODULE, fiber_block, Ready, Finish});
        true ->
            case [1 || #{state := waiting} <- maps:values(threads(Comp))] of
                [] -> {trap, async_deadlock};
                _ ->
                    case wait_core(Ready, blocking) of
                        {event, _, _, _} -> resume_waiter(Comp, Waiter, WPid, Cancellable);
                        {error, R} -> {trap, R}
                    end
            end
    end.

runnable(Comp, WPid, Cancellable) ->
    ready(Comp) =/= []
        orelse (Cancellable andalso get(?CANCEL(WPid)) =:= requested)
        orelse waiting_event(Comp) =/= none.

resume_waiter(Comp, Waiter, WPid, Cancellable) ->
    case Cancellable andalso take_cancel(WPid) of
        true ->
            {ok, T} = thread(Comp, Waiter),
            set_thread(Comp, Waiter, T#{state := running}),
            {ok, [1]};
        false ->
            run_threads(Comp, Waiter, undefined, Cancellable)
    end.

%% Start or resume the explicit thread `I', and answer its calls until it
%% stops.
run_remote(Comp, I, #{pid := Pid, ref := Ref} = T, How) ->
    set_thread(Comp, I, T#{state := running}),
    serve_thread(Comp, I, T,
                 fun() ->
                         Reply = case How of
                                     {value, V} -> {value, V};
                                     {finish, Finish, Event} ->
                                         protect(fun() -> Finish(Event) end)
                                 end,
                         Pid ! {fiber_reply, Ref, Reply}
                 end);
run_remote(Comp, I, #{start := {FInst, F, C}} = T, start) ->
    Owner = self(),
    Ref = make_ref(),
    %% The thread calls through tables that name the component's other cores
    %% (wit-component's shim holds the imports), so it knows every instance
    %% its owner does.
    Known = [Inst || {{wasm_inst, _}, Inst} <- get()],
    {Pid, Mon} = spawn_opt(
                   fun() ->
                           ok = wasm_lifetime:bind(Owner),
                           put(?FIBER, {Owner, Ref}),
                           put(?IN_THREAD, true),
                           lists:foreach(fun wasm_instance:remember/1, Known),
                           ok = wasm_instance:remember(FInst),
                           Owner ! {fiber_done, Ref,
                                    protect(fun() -> wasm:call_func(FInst, F, [C]) end)}
                   end, guest_spawn_opts()),
    put(?FIBERS, [{Pid, Mon} | fibers()]),
    put(?THREAD_OF(Pid, Comp), I),
    put(?THREAD_COMP(Pid), Comp),
    T1 = maps:remove(start, T#{pid => Pid, ref => Ref, mon => Mon, state := running}),
    set_thread(Comp, I, T1),
    serve_thread(Comp, I, T1, fun() -> ok end).

serve_thread(Comp, I, #{pid := Pid, ref := Ref} = T, First) ->
    Prev = get(?SERVING),
    put(?SERVING, {Pid, Ref}),
    try
        First(),
        thread_loop(Comp, I, T)
    after
        case Prev of
            undefined -> erase(?SERVING);
            _ -> put(?SERVING, Prev)
        end
    end.

thread_loop(Comp, I, #{pid := Pid, ref := Ref, mon := Mon} = T) ->
    receive
        {fiber_call, Ref, Pid, Fun} ->
            try Fun() of
                V -> Pid ! {fiber_reply, Ref, {value, V}}, thread_loop(Comp, I, T)
            catch
                throw:{?MODULE, thread_block, Target} -> {switch, Target};
                %% It waits for an event: other threads run meanwhile.
                throw:{?MODULE, fiber_block, Ready, Finish} ->
                    {ok, T1} = thread(Comp, I),
                    set_thread(Comp, I, T1#{state := waiting, wait => {Ready, Finish}}),
                    {switch, undefined};
                Class:Reason:Stack ->
                    Pid ! {fiber_reply, Ref, {raise, Class, Reason, Stack}},
                    thread_loop(Comp, I, T)
            end;
        {fiber_done, Ref, Answer} ->
            forget_fiber(Pid),
            receive {?FIBER_DOWN, Mon, process, Pid, _} -> ok end,
            ok = drop_thread(Comp, I, Pid),
            case Answer of
                {value, {ok, _}} -> {switch, undefined};
                %% A thread that traps fails the thread that ran it.
                {value, {error, E}} -> throw({wasm_error, E});
                {raise, Class, Reason, Stack} -> erlang:raise(Class, Reason, Stack)
            end;
        {?FIBER_DOWN, Mon, process, Pid, Reason} ->
            forget_fiber(Pid),
            ok = drop_thread(Comp, I, Pid),
            wasm_error:trap({host_error, {thread_failed, Reason}}, #{})
    end.

%% Teardown: a fiber still waiting is killed, and waited for, as producers are.
stop_fibers() ->
    Fs = fibers(),
    _ = [exit(Pid, kill) || {Pid, _} <- Fs],
    _ = [receive {?FIBER_DOWN, Mon, process, _, _} -> ok
         after 5000 -> erlang:demonitor(Mon, [flush])
         end || {_, Mon} <- Fs],
    erase(?FIBERS),
    ok.

next(Id, #{budget := B} = Task, Status, Ctx) ->
    put(?TASKS, (tasks())#{Id => Task#{status => Status, ctx => Ctx,
                                       budget => B - 1}}),
    ok.

-doc """
Run `Fun`, a call into the guest, counted as running: the host-end calls answer
`{error, reentrant}` meanwhile instead of running tasks inside it.
""".
-spec guest_call(fun(() -> T)) -> T.
guest_call(Fun) ->
    put(?RUNNING, running() + 1),
    try Fun()
    after
        put(?RUNNING, running() - 1)
    end.

running() -> case get(?RUNNING) of undefined -> 0; N -> N end.

-doc """
Run `Fun`, a `realloc` the host calls in the guest, as the specification has
it run: in a thread of its own, whose context slots start at zero. The
caller's slots are put back after. wasi-libc relies on it: its `cabi_realloc`
runs on a stack of its own and leaves slot 0, the stack pointer, at zero.
""".
-spec fresh_context(fun(() -> T)) -> T.
fresh_context(Fun) ->
    Saved = save_ctx(),
    erase_ctx(),
    try Fun()
    after restore_ctx(Saved)
    end.

%% A task's context slots (`context.get'/`set') are its own.
save_ctx() -> maps:from_list([{K, V} || {?CTX(_) = K, V} <- get()]).

restore_ctx(Ctx) ->
    erase_ctx(),
    maps:foreach(fun(K, V) -> put(K, V) end, Ctx).

erase_ctx() ->
    _ = [erase(K) || {?CTX(_) = K, _} <- get()],
    ok.

%%% --------------------------------------------------------------- host ends ---

hold_end(H) ->
    case lists:member(H, host_ends()) of
        true -> ok;
        false -> put(?HOST_ENDS, [H | host_ends()]), ok
    end.

release_end(H) ->
    put(?HOST_ENDS, lists:delete(H, host_ends())),
    ok.

-doc """
Take the guest's readable end `H` as the host's: from now on the host reads it,
with `host_read/3`, while the guest writes. Its buffer is bounded as between
two guest ends, so a writer waits until the host reads.
""".
-spec host_reader(non_neg_integer()) -> ok | {error, term()}.
host_reader(H) ->
    case get(?WAITABLE(H)) of
        #{'end' := read} = R ->
            put(?WAITABLE(H), R#{host => reading}),
            hold_end(H);
        _ -> {error, unknown_end}
    end.

-doc """
Take the guest's readable end `H` as the host's and hand everything the guest
writes to it to `Sink`, as it is written: `Sink(Elements)` answers `ok`, or
`closed` to drop the end so the guest's next write sees it gone. When the guest
drops its writer, `Sink(eof)` is called once. Suits a destination that takes
data at once, such as stdout or a file.
""".
-spec host_sink(non_neg_integer(), fun((binary() | [term()] | eof) -> ok | closed)) ->
          ok | {error, term()}.
host_sink(H, Sink) ->
    host_sink(H, Sink, infinity).

-doc """
As `host_sink/2`, taking at most `Max` elements from each write: a larger write
completes with `Max` written, and the guest writes the rest again. A file's sink
uses it, so a guest learns the host does not take writes of any size at once.
""".
-spec host_sink(non_neg_integer(), fun((binary() | [term()] | eof) -> ok | closed),
                pos_integer() | infinity) -> ok | {error, term()}.
host_sink(H, Sink, Max) ->
    case get(?WAITABLE(H)) of
        #{'end' := read, pull := _} = R ->
            ok = hold_end(H),
            sink_pulled(H, R, Sink, Max);
        #{'end' := read, buf := Buf} = R ->
            put(?WAITABLE(H), R#{host => sink, sink => Sink, sink_max => Max,
                                 buf => empty_like(Buf)}),
            ok = hold_end(H),
            _ = case is_empty(Buf) of true -> ok; false -> Sink(Buf) end,
            case R of
                %% The guest ended the stream before the sink took it: what it
                %% wrote is in, so the end comes now.
                #{writer := closed} ->
                    forget_waitable(H),
                    ok = release_end(H),
                    _ = Sink(eof),
                    ok;
                _ -> sink_waiting_writer(R, Sink, Max)
            end;
        _ -> {error, unknown_end}
    end.

%% A stream that fills itself when read, read to its end into the sink now:
%% nothing else would ever read it. What was buffered goes first, then each
%% pull, until the stream ends or the sink stops taking it. Either way its
%% maker is told, so what it reads from is let go.
sink_pulled(H, #{buf := Buf} = R, Sink, Max) ->
    Taken = sink_in(Sink, Buf, Max),
    R1 = R#{buf => empty_like(Buf)},
    case Taken of
        closed ->
            end_pulled(H, R1);
        ok ->
            case pulled(H, R1) of
                #{writer := closed} = R2 ->
                    _ = Sink(eof),
                    end_pulled(H, R2);
                R2 ->
                    sink_pulled(H, R2, Sink, Max)
            end
    end.

%% At most `Max' elements to each call, as a guest's write to a sink is cut.
sink_in(Sink, Items, Max) ->
    case is_empty(Items) of
        true -> ok;
        false ->
            {Now, Rest, _} = take(Items, case Max of
                                             infinity -> len(Items);
                                             _ -> Max
                                         end),
            case Sink(Now) of
                ok -> sink_in(Sink, Rest, Max);
                closed -> closed
            end
    end.

end_pulled(H, R) ->
    forget_waitable(H),
    ok = release_end(H),
    run_on_end(R).

%% A write that was waiting for room when the sink took over completes into it.
sink_waiting_writer(#{peer := W}, Sink, Max) when W =/= undefined ->
    case get(?WAITABLE(W)) of
        #{state := {copying, Ptr, Count}, elem := D} = Wr ->
            N = min(Count, Max),
            Status = case Sink(load_elems(D, Ptr, N, stream)) of
                         ok -> result(stream, ?COMPLETED, N);
                         closed -> result(stream, ?DROPPED, 0)
                     end,
            put(?WAITABLE(W), Wr#{state => idle, pending => Status}),
            ok;
        _ -> ok
    end;
sink_waiting_writer(_R, _Sink, _Max) ->
    ok.

-doc """
Run `Fun()` once, in the owner, when nobody reads the readable end `H` any
more: the guest drops it, the host closes it with `host_close/1`, a host sink
has read it to its end, a forward drops it, or the frame is torn down with it
still open. The host that made a stream learns it, as a socket's receive
stream must, and a file stream closes its descriptor.
""".
-spec on_end(non_neg_integer(), fun(() -> any())) -> ok | {error, term()}.
on_end(H, Fun) ->
    case get(?WAITABLE(H)) of
        #{'end' := read} = R -> put(?WAITABLE(H), R#{on_end => Fun}), ok;
        _ -> {error, unknown_end}
    end.

run_on_end(#{on_end := Fun}) -> _ = Fun(), ok;
run_on_end(_) -> ok.

%% At teardown: a sink's end, and a stream's on_end hook. A hook that fails
%% does not stop the others, nor the teardown.
end_hooks(#{'end' := read, host := sink, sink := Sink} = E) ->
    quietly(fun() -> Sink(eof) end),
    quietly(fun() -> run_on_end(E) end);
end_hooks(#{'end' := read} = E) ->
    quietly(fun() -> run_on_end(E) end);
end_hooks(_) ->
    ok.

quietly(Fun) ->
    try Fun() of _ -> ok
    catch _:_ -> ok
    end.

-doc """
A new stream of `Desc` elements the host writes and the guest reads:
`{Reader, Writer}`. Give the guest `Reader` (an import result or argument);
write with `host_write/3` and end it with `host_close/1`.
""".
-spec host_stream(wasm_canon:desc()) -> {non_neg_integer(), non_neg_integer()}.
host_stream(Desc) ->
    Packed = new_pair(stream, Desc),
    {R, W} = {Packed band 16#FFFFFFFF, Packed bsr 32},
    ok = hold_end(W),
    {R, W}.

-doc "As `host_stream/1`, for a future: resolve it with `host_future_resolve/2`.".
-spec host_future(wasm_canon:desc()) -> {non_neg_integer(), non_neg_integer()}.
host_future(Desc) ->
    Packed = new_pair(future, Desc),
    {R, W} = {Packed band 16#FFFFFFFF, Packed bsr 32},
    ok = hold_end(W),
    {R, W}.

-doc """
Write `Items` (a binary for `stream<u8>`, else a list) to the host's writer
`W`, running the pending tasks while the guest's buffer is full. `ok` once all
is written; `{error, dropped}` if the guest dropped its end; `{error, timeout}`
past `Timeout` milliseconds.
""".
-spec host_write(non_neg_integer(), binary() | [term()], timeout()) ->
          ok | {error, term()}.
host_write(W, Items, Timeout) ->
    write_loop(W, Items, deadline(Timeout)).
%% (Writing within the room is allowed inside a guest call; only waiting for
%% room runs tasks, and `step/1' refuses that there.)

write_loop(W, Items, Deadline) ->
    case get(?WAITABLE(W)) of
        #{'end' := write, reader := undefined} -> {error, dropped};
        #{'end' := write, reader := RH} ->
            R = get(?WAITABLE(RH)),
            case take(Items, room(R)) of
                {_, _, 0} when Items =/= <<>>, Items =/= [] ->
                    case step(Deadline) of
                        progress -> write_loop(W, Items, Deadline);
                        idle -> {error, async_deadlock};
                        timeout -> {error, timeout};
                        {error, _} = E -> E
                    end;
                {Taken, Rest, _} ->
                    append(RH, maps:remove(src, R), Taken),
                    case is_empty(Rest) of
                        true -> ok;
                        false -> write_loop(W, Rest, Deadline)
                    end
            end;
        _ -> {error, unknown_end}
    end.

-doc "End the host's writer `W`: the guest's reader sees the end of the stream.".
-spec host_close(non_neg_integer()) -> ok.
host_close(H) ->
    case get(?WAITABLE(H)) of
        #{'end' := write} = E -> forget_waitable(H), ok = detach(E);
        %% The host lets go of a stream it read: its maker is told, as when
        %% a guest drops one.
        #{'end' := read} = E ->
            forget_waitable(H), ok = detach(E), ok = run_on_end(E);
        _ -> ok
    end,
    release_end(H),
    maybe_teardown().

-doc "Resolve the host's future writer `W` with `Value`.".
-spec host_future_resolve(non_neg_integer(), term()) -> ok | {error, term()}.
host_future_resolve(W, Value) ->
    case get(?WAITABLE(W)) of
        #{'end' := write, kind := future, reader := RH} = Wr when RH =/= undefined ->
            update(RH, fun(R) -> R#{buf => [Value], writer => closed} end),
            put(?WAITABLE(W), Wr#{state => done}),
            host_close(W);
        #{'end' := write, kind := future} ->
            host_close(W);
        _ -> {error, unknown_end}
    end.

-doc """
Read at most `Max` elements from the host's reader `H`, running the pending
tasks until there are some: `{ok, Elements}`, `eof` once the guest has dropped
its writer and everything was read, `{error, timeout}` past `Timeout`
milliseconds, or the error that stopped a task.
""".
-spec host_read(non_neg_integer(), pos_integer(), timeout()) ->
          {ok, binary() | [term()]} | eof | {error, term()}.
host_read(H, Max, Timeout) ->
    outside_guest(fun() -> read_loop(H, Max, deadline(Timeout)) end).

read_loop(H, Max, Deadline) ->
    ingest_available(task_ref(), ?POLL_DRAIN),
    case get(?WAITABLE(H)) of
        #{'end' := read} = R0 ->
            #{buf := Buf, writer := Writer} = R = pulled(H, R0),
            case is_empty(Buf) of
                false ->
                    {Taken, Rest, _} = take(Buf, Max),
                    put(?WAITABLE(H), R#{buf => Rest}),
                    refill(H),
                    {ok, Taken};
                true when Writer =:= closed ->
                    ok = release_end(H),
                    eof;
                true ->
                    case step(Deadline) of
                        progress -> read_loop(H, Max, Deadline);
                        idle -> {error, async_deadlock};
                        timeout -> {error, timeout};
                        {error, _} = E -> E
                    end
            end;
        _ -> {error, unknown_end}
    end.

-doc """
Wait for the guest to resolve the future whose reader the host holds:
`{ok, Value}`, `{error, dropped}` if the guest dropped its writer first, or as
`host_read/3`.
""".
-spec host_future_await(non_neg_integer(), timeout()) -> {ok, term()} | {error, term()}.
host_future_await(H, Timeout) ->
    case host_read(H, 1, Timeout) of
        {ok, [V]} -> {ok, V};
        eof -> {error, dropped};
        {error, _} = E -> E
    end.

%%% ------------------------------------------------------------------ buffers ---

%% A `stream<u8>' buffer is a binary, any other a list of values.
empty_like(Bin) when is_binary(Bin) -> <<>>;
empty_like(_) -> [].

empty(u8) -> <<>>;
empty(_) -> [].

is_empty(<<>>) -> true;
is_empty([]) -> true;
is_empty(_) -> false.

len(Bin) when is_binary(Bin) -> byte_size(Bin);
len(L) -> length(L).

cat(Buf, Items) when is_binary(Buf), is_binary(Items) -> <<Buf/binary, Items/binary>>;
cat(Buf, Items) when is_binary(Buf) -> <<Buf/binary, (list_to_binary(Items))/binary>>;
cat(Buf, Items) when is_binary(Items) -> Buf ++ binary_to_list(Items);
cat(Buf, Items) -> Buf ++ Items.

take(Bin, Count) when is_binary(Bin) ->
    N = min(Count, byte_size(Bin)),
    <<Taken:N/binary, Rest/binary>> = Bin,
    {Taken, Rest, N};
take(L, Count) ->
    N = min(Count, length(L)),
    {Taken, Rest} = lists:split(N, L),
    {Taken, Rest, N}.

%% Elements to and from guest memory, each at its element size. A future holds one
%% value (`none' for a `future' with no payload type).
store_elems(none, _Ptr, _Items, _Kind) -> ok;
store_elems(D, Ptr, [V], future) -> wasm_canon:store_value(task_instance(), D, Ptr, V);
store_elems(_D, _Ptr, <<>>, stream) -> ok;
store_elems(u8, Ptr, Bin, stream) -> wasm:write_memory(task_instance(), Ptr, Bin);
store_elems(D, Ptr, Items, stream) ->
    {Size, _} = wasm_canon:size_align(D),
    Inst = task_instance(),
    _ = lists:foldl(fun(V, P) -> ok = wasm_canon:store_value(Inst, D, P, V), P + Size end,
                    Ptr, Items),
    ok.

load_elems(none, _Ptr, _N, future) -> undefined;
load_elems(D, Ptr, 1, future) -> wasm_canon:load_value(task_instance(), D, Ptr);
load_elems(_D, _Ptr, 0, stream) -> [];
load_elems(u8, Ptr, N, stream) ->
    {ok, Bin} = wasm:read_memory(task_instance(), Ptr, N),
    Bin;
load_elems(D, Ptr, N, stream) ->
    {Size, _} = wasm_canon:size_align(D),
    Inst = task_instance(),
    [wasm_canon:load_value(Inst, D, Ptr + I * Size) || I <- lists:seq(0, N - 1)].

%%% -------------------------------------------------------------------- helpers ---

task_instance() -> get(?TASK_INST).

-doc """
Run `Fun`, a call into a synchronously lifted export, with `Inst`, the lift's
core, and `Comp`, its component instance, as those the async built-ins it calls
act on: a synchronous task may wait, read and write streams as an async one.
""".
-spec sync_call(wasm:instance(), term(), fun(() -> T)) -> T.
sync_call(Inst, Comp, Fun) ->
    PrevInst = get(?TASK_INST),
    PrevComp = get(?TASK_COMP),
    put(?TASK_INST, Inst),
    put_comp(#{component => Comp}),
    try Fun()
    after
        restore_key(?TASK_INST, PrevInst),
        restore_key(?TASK_COMP, PrevComp)
    end.

restore_key(K, undefined) -> _ = erase(K), ok;
restore_key(K, V) -> put(K, V), ok.

%% A fresh (readable, writable) pair, reader in the LOW 32 bits, writer in the high.
%% Each end knows the other: a guest writes to the writer and keeps or returns the
%% reader.
new_pair(Kind, Elem) ->
    R = new_reader(Kind, Elem, case Kind of future -> []; stream -> empty(Elem) end,
                   open),
    W = next_handle(),
    put(?WAITABLE(W), #{'end' => write, kind => Kind, elem => Elem, reader => R,
                        state => idle}),
    update(R, fun(E) -> E#{peer => W} end),
    (W bsl 32) bor R.

get_context(Slot) ->
    case get(?CTX(Slot)) of undefined -> 0; Value -> Value end.

next_handle() ->
    N = case get(?NEXT) of undefined -> 1; V -> V end,
    put(?NEXT, N + 1),
    N.

-doc "The next stream, future or waitable handle this process gives out.".
-spec handle_counter() -> pos_integer().
handle_counter() -> case get(?NEXT) of undefined -> 1; V -> V end.

-doc """
Make sure no handle below `N` is given out again, as a restored instance's
guest may hold or have dropped one: the counter never goes down.
""".
-spec raise_handle_counter(pos_integer()) -> ok.
raise_handle_counter(N) -> put(?NEXT, max(handle_counter(), N)), ok.
