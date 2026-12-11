-module(wasm_store).
-moduledoc """
Owns every long-lived ETS table, and does nothing else.

The tables outlive the processes that use them. `wasm_keeper`'s registry decides
whether pages ever come back, `wasm_engine`'s store holds every table's
contents and every shared global's value, and `wasm_code_slots`' tables say
which generated module names are in use. A server that created its own would
take that state down with it on every restart and come back believing the node
held nothing.

They used to belong to `wasm_sup`, which gave them the right lifetime against a
*child* crash and the wrong one against anything else: the root supervisor is
also the process every subsystem hangs off, so it is the process most likely to
be restarted, and it took the registry with it. This module is the owner
instead, so the tables survive any subsystem's supervisor being restarted, and
`wasm_sup` goes back to supervising.

## Why the heir is the supervisor

`wasm_store_sup` is named as each table's heir. It is found by name rather than
passed in, because a supervisor registers its name before it starts any child,
so it is already resolvable from here and there is nothing to thread through
`wasm_sup`'s child specs.

Naming it as heir means this process crashing hands the tables over rather than
destroying them. The supervisor then owns them,
which is exactly the arrangement that worked before, and the replacement
`wasm_store` finds them already there: every `ensure_*` function it calls is a
no-op on an existing table, so it simply leaves them where they are. There is no
give-away dance and nothing to get wrong on the way back.

The cost is one `"Supervisor received unexpected message"` error report per
transfer, because an OTP supervisor has no `handle_info` for `ETS-TRANSFER`.
That is the right trade: this process holds tables and runs no logic, so it does
not crash on its own, and one noisy report beats losing the node's resource
accounting.

## What it deliberately does not cover

Nothing inside a supervision tree survives the root of that tree dying. If
`wasm_sup` goes, the heir goes with it and the tables go too. That case is made
*harmless* rather than impossible, by `wasm_keeper` reconciling the page counter
against the registry when it starts: a lost registry then reads as a clean
reset instead of a permanent leak. See `wasm_keeper:init/1`.
""".
-behaviour(gen_server).

-export([start_link/0, tables/0]).
-export([vm_code/1, vm_code_put/3, vm_code_drop/1, vm_code_bytes/1]).
-export([init/1, handle_call/3, handle_cast/2, handle_info/2]).

-include("wasm.hrl").
-include("wasm_snapshot_budget.hrl").

%% Named rather than derived, because a table this does not know about is one
%% nothing gives a lifetime to. Adding a long-lived table means adding it here.
-define(TABLES, [wasm_holders, wasm_tables, wasm_waiters,
                 wasm_code_slots, wasm_code_calls, wasm_code_diag,
                 wasm_code_cache_paths, wasm_actors, wasm_vm_code]).

-spec start_link() -> {ok, pid()}.
start_link() ->
    gen_server:start_link({local, ?MODULE}, ?MODULE, [], []).

-doc "The tables this owns. For diagnostics and for the architecture suite.".
-spec tables() -> [atom()].
tables() -> ?TABLES.

%%% ------------------------------------------------- engine code objects ---
%%
%% The native engine's code object for a module, one per module identity, with
%% what it occupies. Kept here, below both, so `wasm_vm' can write a row and
%% `wasm_module_cache' can count and drop it without either calling the other:
%% a row lives as long as the cache entry for the same module, and is counted
%% in its byte budget.

-doc "The code object kept for a module identity, or `none`.".
-spec vm_code(term()) -> term().
vm_code(Id) ->
    case ets:lookup(wasm_vm_code, Id) of
        [{_, Entry, _}] -> Entry;
        [] -> none
    end.

-doc """
Keep `Entry`, of `Bytes` bytes, for a module identity, unless one is kept
already; answers the one kept. Two first callers race, and the second takes the
first's.
""".
-spec vm_code_put({sha256, binary()}, term(), non_neg_integer()) -> term().
vm_code_put({sha256, Hash} = Id, Entry, Bytes) ->
    _ = ets:insert_new(wasm_vm_code, {Id, Entry, Bytes}),
    %% The module may have left the cache while this was built. The cache
    %% erases its key before it drops the row, so either that drop found the
    %% row, or this finds the key gone and takes the row back: an evicted
    %% module never keeps one.
    case persistent_term:get(?CACHED_MODULE_KEY(Hash), undefined) of
        undefined ->
            true = ets:delete_object(wasm_vm_code, {Id, Entry, Bytes}),
            Entry;
        _ ->
            case ets:lookup(wasm_vm_code, Id) of
                [{_, Kept, _}] -> Kept;
                %% Dropped between the two: this caller still has a use for
                %% what it built.
                [] -> Entry
            end
    end.

-doc "Forget the code object of a module identity. A call running it keeps it.".
-spec vm_code_drop(term()) -> ok.
vm_code_drop(Id) ->
    true = ets:delete(wasm_vm_code, Id),
    ok.

-doc "The bytes the code object of a module identity occupies, 0 if none.".
-spec vm_code_bytes(term()) -> non_neg_integer().
vm_code_bytes(Id) ->
    case ets:lookup(wasm_vm_code, Id) of
        [{_, _, Bytes}] -> Bytes;
        [] -> 0
    end.

init([]) ->
    %% Each of these is idempotent and each belongs to the module that reads it,
    %% so the knowledge of what a table holds stays there and only the lifetime
    %% is decided here.
    ok = wasm_keeper:ensure_table(),
    ok = wasm_engine:ensure_store(),
    ok = wasm_engine:ensure_waiter_table(),
    ok = wasm_code_slots:ensure_table(),
    ok = wasm_actor_registry:ensure_table(),
    %% The engine's code objects, one per module identity (`wasm_vm').
    %% Created here because the engine's modules sit above this one.
    _ = case ets:whereis(wasm_vm_code) of
            undefined ->
                ets:new(wasm_vm_code, [named_table, public, set,
                                       {read_concurrency, true}]);
            _ ->
                wasm_vm_code
        end,
    ok = ensure_snapshot_counter(),
    Heir = whereis(wasm_store_sup),
    _ = [bequeath(T, Heir) || T <- ?TABLES, is_pid(Heir)],
    {ok, Heir}.

%% The node-wide snapshot byte budget. Seeded here, once, so `charge/1' never
%% races two lazy creations against each other; `wasm_snapshot_owner' only
%% reads it. A counter this version wrote is kept across a restart with its live
%% charges; a counter an older build left is not overwritten, and reads as
%% untrusted there.
ensure_snapshot_counter() ->
    case persistent_term:get(?SNAPSHOT_BUDGET_KEY, undefined) of
        {snapshot_counter, ?SNAPSHOT_BUDGET_VERSION, _Ref} ->
            ok;
        undefined ->
            _ = persistent_term:put(
                  ?SNAPSHOT_BUDGET_KEY,
                  {snapshot_counter, ?SNAPSHOT_BUDGET_VERSION,
                   atomics:new(1, [])}),
            ok;
        _Legacy ->
            ok
    end.

%% Only a table this process actually created. After a transfer the supervisor
%% owns them and setting an heir from here would fail, which is the ordinary
%% case on every restart after the first crash.
bequeath(Tab, Heir) ->
    case ets:info(Tab, owner) of
        Owner when Owner =:= self() ->
            true = ets:setopts(Tab, {heir, Heir, ?MODULE}),
            ok;
        _ ->
            ok
    end.

handle_call(_Req, _From, State) -> {reply, {error, unknown_call}, State}.
handle_cast(_Msg, State) -> {noreply, State}.
handle_info(_Info, State) -> {noreply, State}.
