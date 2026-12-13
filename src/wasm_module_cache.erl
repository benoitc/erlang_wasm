-module(wasm_module_cache).
-moduledoc """
Compiled modules, cached node-wide and keyed by content hash.

You reach this through `wasm:load/1` and `wasm:load_file/1`. Decoding and
validating is the expensive part of the pipeline, about 20 ms for a 100 KB Rust
binary against 15 us to instantiate one, and a plugin host or a
request-per-instance service compiles a small stable set of modules and
instantiates them constantly. So the compile belongs behind a cache and the
instantiate does not.

## Why `persistent_term`

A compiled module is immutable and read on every instantiation, which is
exactly what `persistent_term` is for: reads do not copy, however large the
term. ETS would copy the whole intermediate representation into the reading
process every time, and that IR is megabytes for a real module.

The cost is on the other side: every `put` and `erase` triggers a global scan.
That is fine here precisely because loading is rare and instantiating is not,
but it does mean you should not call `load/1` in a loop, and it makes anyone who
can drive repeated load and unload cycles a denial of service. Hence the rate
limit and the resident cap below, enforced here rather than left to you to
remember.

## What is published beside a module

The validation context and the module's own function table are published with
the module in one term. Its size, including the table, counts against the
resident byte budget. The table contains the default fused bodies for small
modules and deferred bodies for larger ones. Keeping it in the module's
entry also shares the source instructions the functions refer back to. The
native engine's code object for a module, made by its first native call,
counts against the same budget (`vm_code_publish/2`).

And the bodies requests actually lower, under `{wasm_ir_shared, Hash, Fuse}`.
Those are not known at load, so the first instance destroyed publishes them,
and the key is new, which starts no global scan. It publishes only when
`wasm_literal_area:fits/1` says the literal area has room: a `persistent_term`
put that finds the area full aborts the node. The cache itself holds at most
half of that area, whatever `max_resident_module_bytes` says.

And what processes sharing one instance lower, as a kernel's tasks or a
component's threads do: they publish it as they go, under generations
`{wasm_ir_shared, Hash, Fuse, N}`, at most `?SHARED_IR_GENERATIONS` of them,
each a new key; `wasm_instance:body_of/2` has the rule. Every one of these is
erased with the module, and each erase is a scan, which is what the cap on
generations bounds. `stats/0` reports how much they hold.

## Identity is the content hash

Load the same bytes from two places and you get the same handle and share one
compiled artefact, with no coordination. It also means either of you can call
`unload/1` safely: the module stays resident until the last holder drops it.
""".

-behaviour(gen_server).

-export([start_link/0]).
-export([load/1, load/2, unload/1, get/1, resident/0, stats/0]).
-export([claim_for/2, unclaim_for/2, claims/1]).
-export([publish_ir/2]).
-export([vm_code_publish/2]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

-include("wasm.hrl").

-define(SERVER, ?MODULE).
-define(PT_KEY(Hash), ?CACHED_MODULE_KEY(Hash)).
-define(IR_KEY(Hash, Fuse), ?SHARED_IR_KEY(Hash, Fuse)).

%% Node-wide ceilings. Both exist to bound the `persistent_term` global scans
%% that loading and unloading trigger.
-define(DEFAULT_MAX_RESIDENT, 256).
-define(DEFAULT_MAX_LOADS_PER_SECOND, 50).
%% The total the resident modules may take, as measured when each is stored:
%% the terms `persistent_term' holds, not the binaries they share. CPython
%% 3.12, the largest module this project runs, is about 9 MB stored, with 13
%% MB of code and data beside it as binaries.
-define(DEFAULT_MAX_RESIDENT_BYTES, 2 * 1024 * 1024 * 1024).

%% Every call here is a map update; nothing expensive happens inside the
%% server any more, so a timeout means the node is in trouble rather than that
%% somebody is loading something large.
-define(CALL_TIMEOUT, 30000).

-doc "An opaque handle to a cached module.".
-nominal handle() :: {wasm_module, binary()}.
-export_type([handle/0]).

-record(state, {
    %% hash => #{holders := non_neg_integer(), size := non_neg_integer()}
    resident = #{} :: map(),
    %% hash => {pid(), [gen_server:from()]}: who is compiling it, and who is
    %% waiting for them to finish. A second caller for the same bytes waits
    %% here rather than compiling them again, which is how it keeps its claim.
    compiling = #{} :: map(),
    %% pid => #{hash => count}: what each process holds. A holder that dies
    %% without unloading gives its claims back, which is why they are recorded
    %% per process rather than only as a total.
    claims = #{} :: map(),
    monitors = #{} :: map(),
    window_start = 0 :: integer(),
    window_count = 0 :: non_neg_integer(),
    max_resident :: pos_integer(),
    max_resident_bytes :: pos_integer(),
    max_rate :: pos_integer(),
    %% {hash, fuse} => {pending, pid()} | stored: who is publishing a module's
    %% lowered bodies, or that they are published. See `publish_ir/2'.
    ir = #{} :: map()
}).

%%% ----------------------------------------------------------------- api ---

start_link() ->
    gen_server:start_link({local, ?SERVER}, ?MODULE, [], []).

-doc """
Decode, validate and cache a module, returning a handle.

Load the same bytes twice and the second call is cheap: it finds the compiled
artefact already resident and only bumps its holder count.
""".
-spec load(binary()) -> {ok, handle()} | {error, term()}.
load(Binary) -> load(Binary, #{}).

-spec load(binary(), map()) -> {ok, handle()} | {error, term()}.
load(Binary, _Opts) when is_binary(Binary) ->
    %% Before the hash, which reads every byte.
    case wasm:check_module_bytes(byte_size(Binary)) of
        ok -> load_checked(Binary);
        {error, _} = Refused -> Refused
    end.

load_checked(Binary) ->
    Hash = crypto:hash(sha256, Binary),
    case call({acquire, Hash}) of
        {ok, already_resident} ->
            {ok, {wasm_module, Hash}};
        {ok, compile_it} ->
            %% Compiling outside the server keeps a large module from blocking
            %% every other loader for the duration.
            %% The hash is already computed, so hand it over as the module's
            %% identity rather than letting it be hashed again or given a
            %% reference. Two loads of the same bytes then agree, which is what
            %% lets anything derived from a module be shared between them.
            case wasm:compile(Binary, #{identity => {sha256, Hash}}) of
                {ok, Module} -> publish(Hash, Module);
                {error, _} = Error ->
                    _ = call({abandon, Hash, Error}),
                    Error
            end;
        {error, _} = Error ->
            Error
    end.

%% Published from here rather than from inside the server, so a module term
%% that is megabytes never enters the server's mailbox and the global scan
%% `persistent_term:put' triggers is paid by the loader instead of by everybody
%% waiting behind it.
publish(Hash, Module) ->
    %% The third element is the record of which functions any process has
    %% lowered, read by `wasm_jit:executed_functions/1'.
    Entry = {Module, prep_of(Module), wasm_instance:ran_table(Module)},
    %% `size_shared/1', not `size/1'. They answer the same question, and on a
    %% real 1.8 MB module `size/1' measured 24 s against 34 ms because it walks
    %% shared subterms once per reference.
    Size = erts_debug:size_shared(Entry) * erlang:system_info(wordsize),
    %% Measured before the `put', because the `put' is what would abort the
    %% node: see `wasm_literal_area'.
    case wasm_literal_area:fits(Size) of
        true ->
            persistent_term:put(?PT_KEY(Hash), Entry),
            case call({stored, Hash, Size}) of
                ok -> {ok, {wasm_module, Hash}};
                {error, _} = Error ->
                    persistent_term:erase(?PT_KEY(Hash)),
                    Error
            end;
        false ->
            Error = {error, {module_cache_full, max_bytes()}},
            _ = call({abandon, Hash, Error}),
            Error
    end.

%% The cache's budget, held under the literal area; see `wasm_literal_area'.
max_bytes() ->
    wasm_literal_area:share(application:get_env(wasm, max_resident_module_bytes,
                                                ?DEFAULT_MAX_RESIDENT_BYTES)).

%% The module has validated, so this does not fail; if it did, the module is
%% published without it and every instance builds its own, as before.
prep_of(Module) ->
    try wasm_instance:prep(Module)
    catch _:_ -> undefined
    end.

%% A server that is overloaded or absent is not the caller's fault, and a load
%% answers it as a value like every other failure here: the `gen_server' exit
%% becomes `cache_timeout' or `cache_unavailable'. The promise this keeps is in
%% docs/design-principles.md, "Failures are values at the guest boundary".
call(Request) ->
    try gen_server:call(?SERVER, Request, ?CALL_TIMEOUT)
    catch
        exit:{timeout, _} ->
            ok = gave_up(Request),
            {error, #{class => link, kind => cache_timeout,
                      msg => <<"module cache did not answer in time">>,
                      ctx => #{request => element(1, Request),
                               timeout_ms => ?CALL_TIMEOUT}}};
        exit:{noproc, _} ->
            {error, #{class => link, kind => cache_unavailable,
                      msg => <<"the wasm application is not running">>,
                      ctx => #{request => element(1, Request)}}};
        exit:Reason ->
            {error, #{class => link, kind => cache_unavailable,
                      msg => <<"module cache is unavailable">>,
                      ctx => #{request => element(1, Request),
                               reason => Reason}}}
    end.

%% Tell the server this caller is no longer waiting, so it is not given a claim
%% it has no handle for and will never release. Only `acquire' and `stored' can
%% leave one behind, and a failure here leaves exactly the behaviour that was
%% there before the message existed, so it is not worth raising over.
gave_up({acquire, Hash}) ->
    try gen_server:call(?SERVER, {gave_up, Hash}, 5000) of
        _ -> ok
    catch exit:_ -> ok
    end;
%% A `stored' that timed out may still be handled, and would claim for this
%% caller, which erases its publication and returns an error, so has no handle
%% to release. The same message drops that claim.
gave_up({stored, Hash, _Size}) ->
    gave_up({acquire, Hash});
gave_up(_Other) ->
    ok.

-doc """
Drop your claim. The module stays resident until the last holder goes.

Claims are per process: this drops one held by the calling process, and a
process that dies without calling it has its claims dropped for it.
""".
-spec unload(handle()) -> ok.
unload({wasm_module, Hash}) ->
    _ = call({release, Hash}),
    ok.

-doc """
Fetch a cached module. It reads without copying, so you can call it on every
instantiation.
""".
-spec get(handle()) -> {ok, #module{}} | {error, not_loaded}.
get({wasm_module, Hash}) ->
    case persistent_term:get(?PT_KEY(Hash), undefined) of
        undefined -> {error, not_loaded};
        {Module, _Prep, _Ran} -> {ok, Module}
    end.

-doc """
Publish a module's lowered bodies, once.

Called by `wasm:destroy/1`, with the bodies the instance lowered. The
server only decides who publishes: the first caller for a resident module is
told to go ahead and everybody after it is told no, so two instances destroyed
at once publish once. The `put` happens here, in the caller, for the reason
`publish/2` gives: the term is megabytes, and it stays out of the server's
mailbox and off everybody waiting behind it.

An eviction can land between the claim and the `put`. The server resolves it
when told the `put` happened, or when the publisher dies: a key published for
a module that is no longer resident is erased then.
""".
-spec publish_ir({wasm_ir_shared, binary(), term()}, map()) -> ok.
publish_ir({wasm_ir_shared, Hash, Fuse} = Key, IRs) ->
    case call({claim_ir, Hash, Fuse}) of
        ok ->
            %% Not published when the literal area cannot take it: the bodies
            %% stay with the processes that lowered them, which is correct and
            %% only costs sharing. A `put' that did not fit would abort the
            %% node; see `wasm_literal_area'.
            Size = erts_debug:size_shared(IRs) * erlang:system_info(wordsize),
            _ = wasm_literal_area:fits(Size) andalso
                try persistent_term:put(Key, IRs)
                catch error:_ -> false
                end,
            _ = call({ir_stored, Hash, Fuse}),
            ok;
        _NotUs ->
            ok
    end.

-doc """
Claim a resident module on another process's behalf.

Claims are per process and a process that dies has its claims dropped for it,
which is the right lifetime for a caller and the wrong one for anything that
must outlive the caller. An initialized runtime snapshot is exactly that: it
holds a module's layout, and without a claim of its own it would be restoring
over a module evicted underneath it.

So the claim is made *for* a process whose life matches the thing that needs
it. The owner is monitored as any other holder is, so a claim never outlives
the process it was made for, and an owner that dies invalidates the image
rather than pinning a module for the life of the node.
""".
-spec claim_for(handle(), pid()) -> ok | {error, not_loaded}.
claim_for({wasm_module, Hash}, Owner) when is_pid(Owner) ->
    call({claim_for, Hash, Owner}).

-doc "Give back a claim made by `claim_for/2`.".
-spec unclaim_for(handle(), pid()) -> ok.
unclaim_for({wasm_module, Hash}, Owner) when is_pid(Owner) ->
    call({unclaim_for, Hash, Owner}).

-doc """
The modules `Pid` holds claims on, each with how many.

Use it with `claim_for/2` to hand a short-lived process's claims to the one
that outlives it: claim for the survivor while the claims are still held,
then let the short-lived process exit.
""".
-spec claims(pid()) -> {ok, [{handle(), pos_integer()}]} | {error, term()}.
claims(Pid) when is_pid(Pid) ->
    call({claims, Pid}).

-doc """
Publish the native engine's code object for a cached module, as one step
with the cache's own checks: `{put, Entry, Bytes}` keeps it when the module
is still resident and the byte budget has room for `Bytes` more, and answers
the one kept (another caller's, when it was first); `{fits, Bytes}` asks
whether it would. `{error, no_room}` and `{error, not_resident}` keep
nothing: without room the caller runs that call interpreted and may try
again once there is room, and for a module the cache no longer holds it runs
on what it built and drops it.

`wasm` passes this to the engine (`wasm_jit:entry/4`), so the engine never
calls up into the cache.
""".
-spec vm_code_publish({sha256, binary()},
                      {put, term(), non_neg_integer()}
                    | {fits, non_neg_integer()}) ->
          {ok, term()} | ok | {error, no_room | not_resident}.
vm_code_publish({sha256, Hash}, Offer) ->
    gen_server:call(?SERVER, {vm_code, Hash, Offer}, ?CALL_TIMEOUT).

-spec resident() -> non_neg_integer().
resident() -> gen_server:call(?SERVER, resident).

-doc """
What the cache holds: how many modules and their bytes (the code objects of
the native engine included, and also given alone as `vm_code_bytes`), its
limits, and
`ir_bytes`, the lowered bodies published for those modules, both the set a
request's destroy publishes and the generations processes sharing one
instance publish as they go. Published bodies stay until their module is
evicted and are not counted against `max_resident_module_bytes`.

`ir_bytes` is their size as `erlang:external_size/1` counts it, which
under-counts what they occupy by a little.
""".
-spec stats() -> map().
stats() ->
    Stats = gen_server:call(?SERVER, stats),
    %% Sized here rather than in the server: it walks every published body,
    %% and every load would wait behind it there.
    Stats#{ir_bytes => ir_bytes()}.

%% Not `erts_debug:size_shared/1', which the module budget uses: it reports a
%% term `persistent_term' holds, a literal, as 0.
ir_bytes() ->
    lists:sum([erlang:external_size(V)
               || {K, V} <- persistent_term:get(), ir_key(K)]).

ir_key({wasm_ir_shared, _, _}) -> true;
ir_key({wasm_ir_shared, _, _, _}) -> true;
ir_key(_) -> false.

%%% ------------------------------------------------------------ callbacks ---

init([]) ->
    ok = purge(),
    {ok, #state{max_resident = application:get_env(wasm, max_resident_modules,
                                                   ?DEFAULT_MAX_RESIDENT),
                max_resident_bytes =
                    application:get_env(wasm, max_resident_module_bytes,
                                        ?DEFAULT_MAX_RESIDENT_BYTES),
                max_rate = application:get_env(wasm, max_module_loads_per_second,
                                               ?DEFAULT_MAX_LOADS_PER_SECOND)}}.

%% Everything a previous cache published, which this one has no record of.
%%
%% The state is a map of what is resident and it starts empty, but
%% `persistent_term' is node-wide and outlives the process. So after a restart
%% every module ever loaded was still published, with nothing tracking it:
%% `get/1' on an old handle succeeded, no claim was ever counted against it,
%% and no eviction would ever reach it. Modules are megabytes each, so a
%% restart loop held the node's memory for good while the cache believed it
%% held nothing.
%%
%% Handles that named those modules answer `not_loaded' now, which is a value
%% callers already have to handle and is what a cache that lost its state
%% honestly means.
%%
%% Reading the whole store does not copy the terms; that is the property the
%% cache is built on.
purge() ->
    _ = [persistent_term:erase(K)
         || {K, _} <- persistent_term:get(), ours(K)],
    %% The engine's code objects too: each belongs to a module this cache no
    %% longer has, and only this cache publishes or drops them.
    wasm_store:vm_code_clear().

ours({wasm_module, _}) -> true;
ours({wasm_ir_shared, _, _}) -> true;
ours({wasm_ir_shared, _, _, _}) -> true;
ours(_) -> false.

handle_call({acquire, Hash}, {Pid, _} = From, State) ->
    case maps:find(Hash, State#state.resident) of
        {ok, _Entry} ->
            {reply, {ok, already_resident}, add_claim(Pid, Hash, State)};
        error ->
            acquire_missing(Hash, From, State)
    end;

%% A waiter that gave up.
%%
%% `stored` claims for everybody in the waiting list that is still alive, and a
%% caller whose `gen_server:call/3` timed out is very much alive: it got an
%% error, has no handle, and will never release, so its claim pinned the module
%% for the life of the node. Being told is the only way the server can know, and
%% because it is a call into the same serialised process there are exactly two
%% orders and both end correctly: before `stored`, this takes the caller out of
%% the waiting list so no claim is made; after it, the claim is dropped.
%%
%% `drop_claim/3` is already a no-op for a process that claimed nothing, which
%% is what makes the first order safe.
handle_call({claim_for, Hash, Owner}, _From, State) ->
    case maps:is_key(Hash, State#state.resident) of
        false -> {reply, {error, not_loaded}, State};
        true  -> {reply, ok, claim_if_alive(Owner, Hash, State)}
    end;

handle_call({unclaim_for, Hash, Owner}, _From, State) ->
    {reply, ok, drop_claim(Owner, Hash, State)};

handle_call({claims, Pid}, _From, State) ->
    Mine = maps:get(Pid, State#state.claims, #{}),
    {reply, {ok, [{{wasm_module, H}, N} || {H, N} <- maps:to_list(Mine)]},
     State};

handle_call({gave_up, Hash}, {Pid, _}, State) ->
    Compiling =
        case maps:find(Hash, State#state.compiling) of
            {ok, {Compiler, Waiting}} ->
                maps:put(Hash, {Compiler, [W || {P, _} = W <- Waiting, P =/= Pid]},
                         State#state.compiling);
            error ->
                State#state.compiling
        end,
    {reply, ok, drop_claim(Pid, Hash, State#state{compiling = Compiling})};

handle_call({stored, Hash, Size}, {Pid, _}, State0) ->
    {_Compiler, Waiting} = maps:get(Hash, State0#state.compiling, {Pid, []}),
    State1 = State0#state{
               compiling = maps:remove(Hash, State0#state.compiling),
               resident = maps:put(Hash, #{holders => 0, size => Size},
                                   State0#state.resident)},
    %% One claim for whoever compiled it and one for everybody who waited,
    %% because every one of them asked for the module and expects a handle
    %% that stays valid until they drop it.
    %%
    %% Except the ones that are gone. A waiter can die at any point between
    %% asking and this reply, and its `DOWN' has already been handled by then:
    %% claiming for it afterwards puts back a claim nothing will ever remove,
    %% and the module stays resident for the life of the node. Anything that
    %% dies *after* this check is covered, because claiming monitors it.
    State2 = lists:foldl(fun({W, _}, S) -> claim_if_alive(W, Hash, S) end,
                         claim_if_alive(Pid, Hash, State1),
                         Waiting),
    _ = [gen_server:reply(W, {ok, already_resident}) || W <- Waiting],
    %% Nobody left to hold it: the loader was killed after sending this, and
    %% every waiter is gone too. Kept, the entry would be published, counted
    %% against the limit and never released, because no process holds a claim
    %% it could drop. `drop_holders/3' with nothing to drop evicts an entry
    %% with no holders and erases its publication.
    {reply, ok, drop_holders(Hash, 0, State2)};

handle_call({abandon, Hash, Error}, {Pid, _}, State) ->
    %% Everybody waiting on this compile asked for the same bytes, so they get
    %% the same answer rather than being left to time out.
    {_, Waiting} = maps:get(Hash, State#state.compiling, {Pid, []}),
    _ = [gen_server:reply(W, Error) || W <- Waiting],
    {reply, ok, unwatch(Pid, State#state{
                          compiling = maps:remove(Hash, State#state.compiling)})};

handle_call({release, Hash}, {Pid, _}, State) ->
    {reply, ok, drop_claim(Pid, Hash, State)};

handle_call({claim_ir, Hash, Fuse}, {Pid, _}, State) ->
    case maps:is_key(Hash, State#state.resident)
         andalso not maps:is_key({Hash, Fuse}, State#state.ir) of
        true ->
            Ir = maps:put({Hash, Fuse}, {pending, Pid}, State#state.ir),
            {reply, ok, watch(Pid, State#state{ir = Ir})};
        false ->
            {reply, taken, State}
    end;

handle_call({ir_stored, Hash, Fuse}, {Pid, _}, State) ->
    {reply, ok, unwatch(Pid, ir_settled(Hash, Fuse, Pid, State))};

handle_call(resident, _From, State) ->
    {reply, maps:size(State#state.resident), State};
handle_call({vm_code, Hash, Offer}, _From, State) ->
    {reply, vm_code(Hash, Offer, State), State};
handle_call(stats, _From, State) ->
    {reply, #{resident => maps:size(State#state.resident),
              bytes => resident_bytes(State),
              vm_code_bytes => vm_code_bytes(State),
              max_resident_bytes =>
                  wasm_literal_area:share(State#state.max_resident_bytes),
              max_resident => State#state.max_resident,
              max_loads_per_second => State#state.max_rate}, State};
handle_call(_Req, _From, State) ->
    {reply, {error, unknown_call}, State}.

handle_cast(_Msg, State) -> {noreply, State}.

%% A holder that exits gives its claims back. Without this a process that
%% loaded and then died kept the module resident for the life of the node, and
%% enough of them filled the resident cap until `load/1' refused everything.
handle_info({'DOWN', _Ref, process, Pid, _Reason}, State0) ->
    State1 = fail_ir(Pid, fail_compiles(Pid, State0)),
    Held = maps:get(Pid, State1#state.claims, #{}),
    State2 = State1#state{claims = maps:remove(Pid, State1#state.claims),
                          monitors = maps:remove(Pid, State1#state.monitors)},
    {noreply, maps:fold(fun(Hash, N, S) -> drop_holders(Hash, N, S) end,
                        State2, Held)};
handle_info(_Info, State) -> {noreply, State}.

%%% ---------------------------------------------------------------- claims ---

acquire_missing(Hash, {Pid, _} = From, State) ->
    case maps:find(Hash, State#state.compiling) of
        {ok, {Compiler, Waiting}} ->
            %% Somebody is already compiling these bytes. Waiting for them
            %% costs one reply and keeps both claims; compiling it too would
            %% mean the second `stored' overwrote the first one's.
            Compiling = maps:put(Hash, {Compiler, [From | Waiting]},
                                 State#state.compiling),
            {noreply, State#state{compiling = Compiling}};
        error ->
            case admit(State) of
                {ok, State1} ->
                    Compiling = maps:put(Hash, {Pid, []}, State1#state.compiling),
                    {reply, {ok, compile_it},
                     watch(Pid, State1#state{compiling = Compiling})};
                {error, _} = Error ->
                    {reply, Error, State}
            end
    end.

claim_if_alive({Pid, _Tag}, Hash, State) -> claim_if_alive(Pid, Hash, State);
claim_if_alive(Pid, Hash, State) ->
    case is_process_alive(Pid) of
        true -> add_claim(Pid, Hash, State);
        false -> State
    end.

add_claim(Pid, Hash, State) ->
    Mine = maps:get(Pid, State#state.claims, #{}),
    Held = maps:get(Hash, Mine, 0),
    Resident = maps:update_with(
                 Hash, fun(#{holders := N} = E) -> E#{holders => N + 1} end,
                 State#state.resident),
    watch(Pid, State#state{
                 resident = Resident,
                 claims = maps:put(Pid, maps:put(Hash, Held + 1, Mine),
                                   State#state.claims)}).

drop_claim(Pid, Hash, State) ->
    Mine = maps:get(Pid, State#state.claims, #{}),
    case maps:get(Hash, Mine, 0) of
        0 ->
            %% Releasing something this process never claimed. Not an error,
            %% and deliberately not a decrement either: taking somebody else's
            %% claim away is how a live holder loses its module.
            State;
        1 ->
            drop_holders(Hash, 1, forget(Pid, maps:remove(Hash, Mine), State));
        N ->
            drop_holders(Hash, 1, forget(Pid, maps:put(Hash, N - 1, Mine), State))
    end.

forget(Pid, Mine, State) when map_size(Mine) =:= 0 ->
    unwatch(Pid, State#state{claims = maps:remove(Pid, State#state.claims)});
forget(Pid, Mine, State) ->
    State#state{claims = maps:put(Pid, Mine, State#state.claims)}.

drop_holders(Hash, N, State) ->
    case maps:find(Hash, State#state.resident) of
        {ok, #{holders := H}} when H =< N ->
            persistent_term:erase(?PT_KEY(Hash)),
            %% Whether or not anything was published under them: erasing a key
            %% that is not there is a lookup, and one that is must go now.
            _ = [persistent_term:erase(?IR_KEY(Hash, F)) || F <- [true, false]],
            _ = [persistent_term:erase(?SHARED_IR_GEN_KEY(Hash, F, G))
                 || F <- [true, false],
                    G <- lists:seq(1, ?SHARED_IR_GENERATIONS)],
            %% The engine's code object for it goes too; a call still running
            %% it keeps it until the call ends (`wasm_vm').
            ok = wasm_store:vm_code_drop({sha256, Hash}),
            State#state{resident = maps:remove(Hash, State#state.resident),
                        ir = forget_stored_ir(Hash, State#state.ir)};
        {ok, #{holders := H} = Entry} ->
            State#state{resident = maps:put(Hash, Entry#{holders => H - N},
                                            State#state.resident)};
        error ->
            State
    end.

%%% ------------------------------------------------------ published bodies ---

%% A publish still in flight survives the eviction, so that its end can be
%% told the module went: the `put' may land after the erase above.
forget_stored_ir(Hash, Ir) ->
    maps:filter(fun({H, _}, stored) -> H =/= Hash;
                   (_, _) -> true
                end, Ir).

%% The publisher's `put' is done, or the publisher is dead and did whatever it
%% did. Either way the key is now in its final state, and the only question is
%% whether the module is still here to own it.
ir_settled(Hash, Fuse, Pid, State) ->
    Resident = maps:is_key(Hash, State#state.resident),
    Ir = State#state.ir,
    case maps:find({Hash, Fuse}, Ir) of
        {ok, {pending, Pid}} when Resident ->
            State#state{ir = maps:put({Hash, Fuse}, stored, Ir)};
        {ok, {pending, Pid}} ->
            persistent_term:erase(?IR_KEY(Hash, Fuse)),
            State#state{ir = maps:remove({Hash, Fuse}, Ir)};
        _NotThisOne ->
            State
    end.

%% A publisher that died. The `put' happened or it did not, and a key that
%% exists for a resident module is as good as one confirmed. One that does not
%% exist leaves the slot free, so the next destroy publishes instead.
fail_ir(Pid, State) ->
    Mine = [K || {K, {pending, P}} <- maps:to_list(State#state.ir), P =:= Pid],
    lists:foldl(
      fun({Hash, Fuse}, S) ->
              case maps:is_key(Hash, S#state.resident)
                   andalso persistent_term:get(?IR_KEY(Hash, Fuse),
                                               undefined) =:= undefined of
                  true -> S#state{ir = maps:remove({Hash, Fuse}, S#state.ir)};
                  false -> ir_settled(Hash, Fuse, Pid, S)
              end
      end, State, Mine).

%% A compiler that dies leaves everybody waiting on it with nothing to wait
%% for, so they are told rather than left to time out.
fail_compiles(Pid, State) ->
    Dead = [{H, W} || {H, {C, W}} <- maps:to_list(State#state.compiling),
                      C =:= Pid],
    Error = {error, #{class => link, kind => compile_abandoned,
                      msg => <<"the process compiling this module exited">>,
                      ctx => #{}}},
    _ = [gen_server:reply(W, Error) || {_, Ws} <- Dead, W <- Ws],
    %% `publish/2' puts the module before it sends `stored', so a compiler that
    %% dies between the two leaves a publication nothing tracks. Only this
    %% compiler could have published under these hashes.
    _ = [persistent_term:erase(?PT_KEY(H))
         || {H, _} <- Dead, not maps:is_key(H, State#state.resident)],
    State#state{compiling = maps:without([H || {H, _} <- Dead],
                                         State#state.compiling)}.

%% One monitor per process, however many modules it holds.
watch(Pid, #state{monitors = Ms} = State) ->
    case maps:is_key(Pid, Ms) of
        true -> State;
        false -> State#state{monitors = maps:put(Pid, erlang:monitor(process, Pid), Ms)}
    end.

unwatch(Pid, #state{monitors = Ms, claims = Claims, compiling = Compiling,
                    ir = Ir} = State) ->
    case maps:is_key(Pid, Claims) orelse compiling_for(Pid, Compiling)
         orelse publishing(Pid, Ir) of
        true -> State;
        false ->
            case maps:find(Pid, Ms) of
                {ok, Ref} ->
                    erlang:demonitor(Ref, [flush]),
                    State#state{monitors = maps:remove(Pid, Ms)};
                error -> State
            end
    end.

compiling_for(Pid, Compiling) ->
    lists:any(fun({C, _}) -> C =:= Pid end, maps:values(Compiling)).

publishing(Pid, Ir) ->
    lists:member({pending, Pid}, maps:values(Ir)).

%%% --------------------------------------------------------------- limits ---

%% Both ceilings guard the same thing: `persistent_term` writes trigger a
%% node-wide scan, so an attacker able to drive load and unload cycles could
%% otherwise spend the whole node's time scanning.
admit(State) ->
    %% Modules being compiled count: they are about to be resident, and without
    %% counting them enough concurrent first loads walk straight past the cap.
    InUse = maps:size(State#state.resident) + maps:size(State#state.compiling),
    case InUse >= State#state.max_resident of
        true ->
            {error, {too_many_modules, State#state.max_resident}};
        false ->
            %% The count bounded modules, not their size: 256 large ones held
            %% far more than a node has. A module is measured once stored, so
            %% the total can pass this by the one being compiled, itself
            %% bounded by `max_module_bytes'.
            %% Under half the literal area as well, which is where the
            %% modules live; see `wasm_literal_area'.
            Max = wasm_literal_area:share(State#state.max_resident_bytes),
            case resident_bytes(State) >= Max of
                true -> {error, {module_cache_full, Max}};
                false -> rate_limit(State)
            end
    end.

%% At most `max_resident' entries, so summing them is cheap and cannot drift
%% the way a running total can. A module the native engine runs counts its
%% code object too.
resident_bytes(State) ->
    lists:sum([maps:get(size, E) || E <- maps:values(State#state.resident)])
        + vm_code_bytes(State).

%% Run in the server, so the module cannot leave, and no other code object
%% or module be counted in, between the check and the insert.
vm_code(Hash, Offer, State) ->
    Id = {sha256, Hash},
    Max = wasm_literal_area:share(State#state.max_resident_bytes),
    case {maps:is_key(Hash, State#state.resident), wasm_store:vm_code(Id),
          Offer} of
        {false, _, _} ->
            {error, not_resident};
        {true, none, {fits, Bytes}} ->
            room(resident_bytes(State) + Bytes =< Max, ok);
        {true, none, {put, Entry, Bytes}} ->
            room(resident_bytes(State) + Bytes =< Max
                     andalso wasm_store:vm_code_insert(Id, Entry, Bytes),
                 {ok, Entry});
        {true, _Kept, {fits, _}} ->
            ok;
        {true, Kept, {put, _, _}} ->
            {ok, Kept}
    end.

room(true, Answer) -> Answer;
room(false, _Answer) -> {error, no_room}.

vm_code_bytes(State) ->
    lists:sum([wasm_store:vm_code_bytes({sha256, H})
               || H <- maps:keys(State#state.resident)]).

rate_limit(State) ->
    Now = erlang:monotonic_time(second),
    case Now =:= State#state.window_start of
        false ->
            {ok, State#state{window_start = Now, window_count = 1}};
        true when State#state.window_count < State#state.max_rate ->
            {ok, State#state{window_count = State#state.window_count + 1}};
        true ->
            {error, {load_rate_exceeded, State#state.max_rate}}
    end.
