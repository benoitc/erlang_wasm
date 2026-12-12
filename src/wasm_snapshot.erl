-module(wasm_snapshot).
-moduledoc """
Initialized runtime snapshots: an immutable copy of an already-started guest.

Captured after a runtime's `init()` has returned and while no call is running,
and restored into a **fresh instance** at that point, so interpreter startup is
skipped and one-instance-per-request isolation is kept exactly as it was.

Call it an initialized runtime snapshot or an instance snapshot, and not a heap
snapshot: `wasm_heap` here already means the garbage-collected object store,
which is a narrower thing and is in fact one of the states a snapshot refuses
to carry.

## What it holds

Every linear memory's bytes, size and limits; mutable globals; table contents;
and the dropped data and element segment sets. Nothing else, and the omissions
are the design:

**Ownership metadata is exactly what must not be captured.** Keeper resource
ids, holder tokens, owner pids and live handles are identities of *this*
instance in *this* node at *this* moment, and an image carrying them would
restore into references to something already destroyed. Restore mints fresh
ones, reserving through `wasm_keeper` as instantiation does. What enters the
image is only what can be reconstructed from it.

**Host and operating-system resources are reconstructed per request**, never
serialised: open files and directories, sockets, clocks, random providers,
Erlang closures and processes, and whatever state an arbitrary host import
maintains. The caller builds those fresh for each restore.

## What it refuses

Loudly, and never half-applied:

| | why |
| --- | --- |
| an instance with no retained module handle | provenance cannot be proved |
| an imported memory, table or global | the aliasing an image cannot represent |
| a shared memory | the same, plus another thread may be writing it |
| a non-empty `wasm_heap` | references are ids into a store, not values |
| an external `funcref` or any `externref` | it names an instance that is not this one |

The first is the one that is easy to get wrong. An `identity` is a *name* and
`wasm:compile/2` lets a caller supply one, so loading module A under hash `H`
and compiling a different B with `identity => {sha256, H}` gives B a claim on
`H` that succeeds. A claim proves the cache holds *something* under that name,
never that this instance came from it, so `#inst.module_handle` is retained at
instantiation and capture requires it.

## Restore does not run the start function

Ordinary instantiation always does, and a start function is arbitrary guest
code with arbitrary host effects: running it during a restore would repeat,
against fresh imports, work the captured image already contains. This is the
single most important sentence here.
""".

-export([capture/3, restore/4, info/1, bytes/1, module_of/1]).
-export([owner/1, with_owner/2, build/2]).
-export([image_cost/1]).
-export([to_parts/1, from_parts/3, logical_bytes/1]).
%% One core of a component: its defined state only, sibling references kept.
-export([capture_part/3, restore_part/4, lay_siblings/3]).
-export([part_from_parts/5]).

-include("wasm.hrl").
-include("wasm_exec.hrl").

%% Deliberately not a map: a snapshot is matched on, and a record gives the
%% compiler something to check when a field is added later.
-record(snapshot, {
          id            :: reference(),
          handle        :: wasm_module_cache:handle(),
          version       :: binary(),
          key           :: term(),
          source        :: reference(),
          globals       :: tuple(),
          %% The **contents**, not the handles. A table is a handle exactly as
          %% a memory is, and capturing `#mut.tables` captured the source
          %% instance's tables: a restored instance then called through a table
          %% that had been freed with the instance it belonged to. Calling
          %% through the table is what caught it; comparing the tuples would
          %% have looked perfectly correct.
          %% A table of only nulls and this instance's own functions is
          %% packed, a 32-bit word per entry, so sending an image copies a
          %% binary reference rather than a list of tuples. Any other table
          %% stays the list it always was.
          tables        :: [table_image()],
          mems          :: [captured_mem()],
          dropped_elems :: map(),
          dropped_datas :: map(),
          %% What each import module's hook said to keep, by module name.
          hooks         :: #{binary() => portable()},
          bytes         :: non_neg_integer(),
          %% The keeper's record of the image's pages, which every memory
          %% restored from it names, and which keeps them charged for as long
          %% as one of those memories or a holder of the image remains.
          img_res       :: undefined | wasm_keeper:resource(),
          %% The process that holds this image's claim on its module and its
          %% share of the byte budget, and that knows who still wants it. An
          %% image is an Erlang term and the BEAM will collect it, but a term
          %% cannot say "I am gone", and two things have to be given back when
          %% it is.
          owner         :: undefined | pid(),
          %% `all' for an instance on its own. For one core of a component,
          %% how many memories, tables and globals it imports: those come
          %% from a sibling core at restore, so only what follows them is
          %% in `mems', `tables' and `globals'.
          imported = all :: all | {non_neg_integer(), non_neg_integer(),
                                   non_neg_integer()}
         }).

-doc """
What a hook may keep: no pid, port, reference or fun.

Restricted by construction *and* checked at capture, because a hook free to
return any term could quietly contradict the promise that host resources are
never captured.
""".
-type portable() :: binary() | number() | atom() | [portable()]
                  | tuple() | #{portable() => portable()}.

%% A memory as an image: one immutable binary per 64 KiB page, or `zero'. Off
%% disk, before the image is built, the runs the file carried.
-type captured_mem() :: #{pages := non_neg_integer(),
                          image => tuple(),
                          runs => [{non_neg_integer(), binary()}]}.

%% A table's elements: the list, or packed by `pack_table/3'.
-type table_image() :: [term()] | binary().

%% A packed entry that is `null' (`?NULL_FUNC_WORD', in `wasm.hrl').
%% `func_count/1' is far below it, so no function index can be mistaken for
%% it, and `pack/4' checks that anyway.
-define(NULL_WORD, ?NULL_FUNC_WORD).

-doc "An immutable image. Copyable between processes; see `wasm:acquire/1`.".
%% `portable/0` and `captured_mem/0` go out with `snapshot/0` because the
%% nominal below is over `#snapshot{}`, whose fields are typed with them: a
%% reader of the public type needs them visible, and ex_doc says so if they are
%% not. The comment belongs here rather than above the `-export_type', where
%% edoc would read it as that attribute's doc comment and exit.
-nominal snapshot() :: #snapshot{}.

-export_type([snapshot/0, portable/0, captured_mem/0, table_image/0]).

%%% -------------------------------------------------------------- capture ---

-doc """
Capture, given the module the instance was built from.

The caller resolves the handle rather than this module doing it, which keeps
`wasm_snapshot` out of the `wasm` and `wasm_module_cache` cycle:
`wasm_architecture_SUITE` documents exactly three, and a fourth member is a
change to the architecture rather than a detail.
""".
-spec capture(#inst{}, wasm_module_cache:handle(), map()) ->
          {ok, snapshot()} | {error, wasm_error:error()}.
capture(#inst{} = Inst, Handle, Opts) ->
    M = maps:get(module, Opts),
    eligible_then_capture(Inst, M, Handle, maps:remove(module, Opts)).

eligible_then_capture(Inst, M, Handle, Opts) ->
    case eligible(Inst, M) of
        {error, _} = E -> E;
        ok             -> do_capture(Inst, M, Handle, Opts)
    end.

%% Every refusal, checked before anything is copied so a rejection costs
%% nothing.
eligible(Inst, M) ->
    Checks = [fun() -> every_import_answers(Inst, M) end,
              fun() -> no_imported_state(M) end,
              fun() -> no_shared_memory(Inst) end,
              fun() -> empty_heap(Inst) end,
              fun() -> only_own_refs(Inst) end],
    lists:foldl(fun(_C, {error, _} = E) -> E;
                   (C, ok) -> C()
                end, ok, Checks).

%% **Silence means no.** A module in `bindings` with no entry in
%% `snapshot_hooks` refuses the capture, which is the only default that stays
%% correct when somebody adds a stateful import later and forgets this page. A
%% module holding nothing says `stateless` and means it.
every_import_answers(Inst, #module{imports = Imports}) ->
    Hooks = wasm_instance:snapshot_hooks(Inst),
    case [Mod || Mod <- import_modules(Imports), not maps:is_key(Mod, Hooks)] of
        [] -> ok;
        [Mod | _] ->
            refuse(import_not_snapshottable,
                   ~"this import module declares no snapshot hook",
                   #{import => Mod})
    end.

import_modules(Imports) ->
    lists:usort([Mod || #import{module = Mod} <- Imports]).

%% An imported memory, table or global aliases something another instance also
%% holds, and an image has no way to represent that: restoring would either
%% duplicate the state or silently share whatever the new imports happen to be.
no_imported_state(#module{imports = Imports}) ->
    case [D || #import{desc = D} <- Imports, is_state(D)] of
        [] -> ok;
        [D | _] ->
            refuse(imported_state_not_snapshottable,
                   ~"an imported memory, table or global cannot be captured",
                   #{import => element(1, D)})
    end.

is_state({mem, _})    -> true;
is_state({table, _})  -> true;
is_state({global, _}) -> true;
is_state(_)           -> false.

no_shared_memory(Inst) ->
    #mut{mems = Mems} = wasm_instance:mut(Inst),
    case [Mem || Mem <- tuple_to_list(Mems), wasm_memory:is_shared(Mem)] of
        [] -> ok;
        _  -> refuse(shared_memory_not_snapshottable,
                     ~"a shared memory cannot be captured", #{})
    end.

%% References are ids into a store, and the store is not in the image. A module
%% that never allocated has no heap at all, which is the case this supports.
empty_heap(#inst{heap = undefined}) -> ok;
empty_heap(#inst{heap = Heap}) ->
    case wasm_heap:size(Heap) of
        0 -> ok;
        N -> refuse(heap_not_snapshottable,
                    ~"a non-empty object store cannot be captured",
                    #{objects => N})
    end.

%% A `funcref' carries the instance it came from, and reading one whose
%% instance is gone traps. Self-references are relocated on restore; anything
%% else names something the image cannot speak for.
only_own_refs(#inst{id = Id} = Inst) ->
    #mut{globals = Gs0, tables = Ts} = wasm_instance:mut(Inst),
    %% The **values**, because those are what `do_capture/4` keeps. Checking
    %% the raw tuple would refuse every module that exports a mutable global,
    %% since that is a cell rather than a value.
    Gs = deref(Gs0),
    Values = tuple_to_list(Gs) ++ lists:append(contents(Ts)),
    case [V || V <- Values, not admissible(V, Id)] of
        [] -> ok;
        [V | _] ->
            refuse(foreign_reference_not_snapshottable,
                   ~"this value cannot be captured",
                   %% The shape, never the value: what is being refused here is
                   %% precisely a term with no meaning outside this node, and
                   %% putting it in an error is how it escapes anyway.
                   #{shape => shape_of(V)})
    end.

shape_of(T) when is_tuple(T), tuple_size(T) > 0 -> element(1, T);
shape_of(T) when is_tuple(T)  -> empty_tuple;
shape_of(T) when is_pid(T)    -> pid;
shape_of(T) when is_port(T)   -> port;
shape_of(T) when is_reference(T) -> reference;
shape_of(T) when is_function(T) -> function;
shape_of(T) when is_binary(T) -> binary;
shape_of(T) when is_atom(T)   -> T;
shape_of(T) when is_list(T)   -> list;
shape_of(T) when is_map(T)    -> map;
shape_of(_)                   -> other.

%% **An allowlist, not a list of things to refuse**, and the difference is why
%% this is written out. The refusal it replaced named `{externref, _}`, a term
%% nothing in `src/` constructs: a real external reference is `{extern, V}`
%% (`wasm_exec:789`) or a bare host term, since `heap_of/2` ends in
%% `heap_of(_, _St) -> extern`. So the catch-all admitted a pid into an image.
%% Adding a clause for `{extern, _}` would be the same mistake one address
%% along, because the next shape anyone adds falls through the same default.
%% Enumerating what may be captured refuses them all by construction.
admissible(V, _Id) when is_integer(V); is_float(V) -> true;
%% `wasm_num` keeps what an Erlang float cannot: the infinities as atoms and a
%% NaN with its payload bits.
admissible(infinity, _Id)           -> true;
admissible(neg_infinity, _Id)       -> true;
admissible({nan, _, _}, _Id)        -> true;
admissible(null, _Id)               -> true;
admissible({i31, V}, _Id)           -> is_integer(V);
%% A v128 lane vector.
admissible(B, _Id) when is_binary(B) -> byte_size(B) =:= 16;
%% Its own, and naming a function by index. A reference to another instance is
%% refused by `only_own_refs/1`'s error rather than silently carried.
admissible({funcref, Id, F}, Id)    -> is_integer(F);
admissible(_, _)                    -> false.

%% Each hook is asked twice: whether this instance is eligible at all, and then
%% what to keep. Whatever it keeps is **validated**, because a hook free to
%% return any term could quietly put a pid, a port, a reference or a fun into an
%% image and contradict the promise that host resources are never captured.
run_hooks(Inst, M) ->
    Hooks = wasm_instance:snapshot_hooks(Inst),
    lists:foldl(
      fun(_Mod, {error, _} = E) ->
              E;
         (Mod, {ok, Acc}) ->
              case maps:get(Mod, Hooks) of
                  stateless ->
                      {ok, Acc};
                  #{eligible := Eligible, capture := Capture} ->
                      run_hook(Inst, Mod, Eligible, Capture, Acc)
              end
      end, {ok, #{}}, import_modules(M#module.imports)).

run_hook(Inst, Mod, Eligible, Capture, Acc) ->
    case Eligible(Inst) of
        {error, E} ->
            {error, E};
        ok ->
            case Capture(Inst) of
                {error, E} ->
                    {error, E};
                {ok, Kept} ->
                    case portable(Kept) of
                        true  -> {ok, Acc#{Mod => Kept}};
                        false -> refuse(hook_capture_not_portable,
                                        ~"a hook kept something unportable",
                                        #{import => Mod})
                    end
            end
    end.

%% Restricted on purpose, and checked rather than trusted: no pid, port,
%% reference or fun may enter an image, because every one of them means
%% something only in this node at this moment.
portable(B) when is_binary(B) -> true;
portable(N) when is_number(N) -> true;
portable(A) when is_atom(A) -> true;
portable(L) when is_list(L) -> lists:all(fun portable/1, L);
portable(T) when is_tuple(T) -> portable(tuple_to_list(T));
portable(M) when is_map(M) ->
    portable(maps:keys(M)) andalso portable(maps:values(M));
portable(_) -> false.

do_capture(Inst, M, Handle, Opts) ->
    #mut{globals = Gs0, tables = Ts, mems = Mems,
         dropped_elems = DE, dropped_datas = DD} = wasm_instance:mut(Inst),
    %% **Values, not cells.** A mutable global the module exports is a
    %% `wasm_global` cell rather than a slot (`wasm_instance:932-934`), so
    %% capturing the tuple raw captured the *source instance's* cells: two
    %% restores then shared one global, and destroying the initialisation
    %% instance took the cell with it. Exactly the defect the `tables` field
    %% above records having fixed, left unfixed here.
    Gs = deref(Gs0),
    Captured = [capture_mem(Mem) || Mem <- tuple_to_list(Mems)],
    %% Packed after eligibility, never instead of it: `only_own_refs/1' has
    %% already admitted every value, and a table `pack_table/3' declines stays
    %% the list it was.
    NFuncs = func_count(M),
    Tables = [pack_table(T, Inst#inst.id, NFuncs) || T <- contents(Ts)],
    %% What is **retained**, which is what the budget charges and what
    %% `snapshot_info/1` answers: every page that is not zero, whole, and a word
    %% per page for the tuple that maps them.
    Bytes = image_cost(Captured),
    %% **No owner yet.** Holding an image's claim means calling the module
    %% cache, and the cache calls `wasm:compile/2` on a miss, so anything
    %% long-lived that holds one is inside the facade's cycle. `wasm` attaches
    %% an owner with `with_owner/2`, which keeps this module -- the mechanism,
    %% what a capture copies and a restore lays over -- out of it entirely.
    case run_hooks(Inst, M) of
        {error, _} = HookError -> HookError;
        {ok, Kept} -> captured(Inst, Handle, Opts, Gs, Tables, Captured,
                               DE, DD, Bytes, Kept)
    end.

captured(Inst, Handle, Opts, Gs, Tables, Captured, DE, DD, Bytes, Kept) ->
    {ok, #snapshot{id = make_ref(), handle = Handle,
                   version = maps:get(version, Opts, ~"1"),
                   key = maps:get(compatibility_key, Opts, undefined),
                   source = Inst#inst.id,
                   globals = Gs, tables = Tables, mems = Captured,
                   dropped_elems = DE, dropped_datas = DD, hooks = Kept,
                   bytes = Bytes, img_res = undefined, owner = undefined}}.

%% A slot as well as a cell: the image holds the value, and the instance a
%% restore builds has a slot of its own to put it in.
deref(Globals) ->
    list_to_tuple([wasm_global:value(G) || G <- tuple_to_list(Globals)]).

%% Every table's elements, in order. `wasm_table:to_list/1` is the only thing
%% that crosses from a handle to values.
contents(Tables) ->
    [wasm_table:to_list(T) || T <- tuple_to_list(Tables)].

%% **One binary instead of a list of tuples.** An image is copied into every
%% process it is sent to, and a binary over 64 bytes is copied as a reference
%% while CPython's tables were 426 KB of heap per send. Only a table holding
%% nothing but `null' and `{funcref, Id, F}' with `0 =< F < NFuncs' is packed;
%% anything else, including an index out of range, stays the list.
pack_table(Elems, Id, NFuncs) ->
    case pack(Elems, Id, NFuncs, <<>>) of
        declined -> Elems;
        Packed   -> Packed
    end.

pack([], _Id, _NFuncs, Acc) ->
    Acc;
pack([null | Rest], Id, NFuncs, Acc) ->
    pack(Rest, Id, NFuncs, <<Acc/binary, ?NULL_WORD:32>>);
pack([{funcref, Id, F} | Rest], Id, NFuncs, Acc)
  when is_integer(F), F >= 0, F < NFuncs, F < ?NULL_WORD ->
    pack(Rest, Id, NFuncs, <<Acc/binary, F:32>>);
pack(_Elems, _Id, _NFuncs, _Acc) ->
    declined.

%% The list a packed table stands for, naming the instance `Id'.
unpack_table(Packed, Id) ->
    [case W of
         ?NULL_WORD -> null;
         F          -> {funcref, Id, F}
     end || <<W:32>> <= Packed].

%% A table's elements as a list naming `To': unpacked, or relocated from
%% `From' as a list always was.
table_list(Packed, _From, To) when is_binary(Packed) ->
    unpack_table(Packed, To);
table_list(Elems, From, To) ->
    [reloc(V, From, To) || V <- Elems].

table_size(Packed) when is_binary(Packed) -> byte_size(Packed) div 4;
table_size(Elems)                         -> length(Elems).

%% Reconstructible properties only: size, limits, and the bytes. Not the
%% resource id, not the holder, not the owner.
%% **Runs, not the whole memory.** A started interpreter is mostly zero --
%% CPython's image is 41.9 MB and 88.5% of it is zero -- so keeping one flat
%% binary kept 37 MB of nothing and wrote it back on every restore.
%%
%% `limits` is gone with it: nothing read it, and it was an Erlang record, so
%% dropping it means an image holds no positional tuple over `wasm.hrl`.
capture_mem(Mem) ->
    #{pages => wasm_memory:size_pages(Mem), image => wasm_memory:image(Mem)}.

-doc """
What images cost the snapshot budget: every page that is not zero, whole, and
a word per page for the tuple that maps them. One non-zero byte in each of 640
pages is 40 MiB, because 640 pages are what is kept.
""".
-spec image_cost([captured_mem()]) -> non_neg_integer().
image_cost(Mems) ->
    lists:sum([65536 * nonzero_pages(M) + 8 * maps:get(pages, M) || M <- Mems]).

nonzero_pages(#{image := Image}) ->
    length([P || P <- tuple_to_list(Image), P =/= zero]);
nonzero_pages(#{runs := Runs}) ->
    length(lists:usort([P || {Off, Bin} <- Runs,
                             P <- lists:seq(Off div 65536,
                                            (Off + max(1, byte_size(Bin)) - 1)
                                            div 65536)])).

%% The runs a file holds for an image: per page, with today's alignment and
%% gap rules, and a run that ends where the next page's begins joined to it.
image_runs(Image) ->
    join_runs([{P * 65536 + Off, Run}
               || {P, Page} <- lists:enumerate(0, tuple_to_list(Image)),
                  Page =/= zero,
                  {Off, Run} <- runs(Page)]).

join_runs([{A, X}, {B, Y} | Rest]) when A + byte_size(X) =:= B ->
    join_runs([{A, <<X/binary, Y/binary>>} | Rest]);
join_runs([R | Rest]) ->
    [R | join_runs(Rest)];
join_runs([]) ->
    [].

%% Aligned **down** to 8 for the offset and **up** to 8 for the length, so a
%% write lands on `wasm_memory`'s word path rather than its read-modify-write
%% head and tail. Widening a run can only include bytes that were zero, which
%% the fill would have written anyway.
-define(ALIGN, 8).

runs(Bin) -> runs(Bin, 0, byte_size(Bin), []).

runs(_Bin, Off, Size, Acc) when Off >= Size ->
    lists:reverse(Acc);
runs(Bin, Off, Size, Acc) ->
    case nonzero_from(Bin, Off, Size) of
        none ->
            lists:reverse(Acc);
        Start0 ->
            Start = Start0 - (Start0 rem ?ALIGN),
            End0 = zero_from(Bin, Start0, Size),
            End = min(Size, End0 + ((?ALIGN - (End0 rem ?ALIGN)) rem ?ALIGN)),
            Len = End - Start,
            <<_:Start/binary, Run:Len/binary, _/binary>> = Bin,
            runs(Bin, End, Size, [{Start, Run} | Acc])
    end.

%% The first non-zero byte at or after `Off`, found by asking the binary
%% module for the next zero-free stretch rather than walking bytes.
nonzero_from(Bin, Off, Size) when Off < Size ->
    Len = Size - Off,
    <<_:Off/binary, Tail:Len/binary>> = Bin,
    case count_zeros(Tail, 0) of
        N when Off + N >= Size -> none;
        N                      -> Off + N
    end;
nonzero_from(_Bin, _Off, _Size) ->
    none.

count_zeros(<<0, R/binary>>, N) -> count_zeros(R, N + 1);
count_zeros(_, N)               -> N.

%% Where the non-zero stretch starting at `Off` ends. A short zero gap inside
%% one is not worth splitting a run for: a second `store_bytes/3` costs more
%% than carrying a few zero bytes along inside the first.
%%
%% The rationale used to count a fill as well, and there is no fill any more:
%% a restore writes the runs onto memory that is already zero. What is left is
%% the straight trade of one more call against up to 63 more bytes written, and
%% 64 is still on the right side of it. Lowering it would shrink an image and
%% lengthen its run list, which is a capture-side question and not this one.
-define(MIN_GAP, 64).

zero_from(Bin, Off, Size) when Off < Size ->
    Len = Size - Off,
    <<_:Off/binary, Tail:Len/binary>> = Bin,
    case run_end(Tail, 0) of
        N -> Off + N
    end;
zero_from(_Bin, Off, _Size) ->
    Off.

run_end(Bin, N) ->
    case Bin of
        <<_:N/binary, Rest/binary>> when Rest =/= <<>> ->
            case count_zeros(Rest, 0) of
                0 -> run_end(Bin, N + 1);
                Z when Z >= ?MIN_GAP -> N;
                Z -> run_end(Bin, N + Z)
            end;
        _ ->
            N
    end.

%%% -------------------------------------------------------------- restore ---

-doc """
Build a fresh instance at the captured point.

**The caller does not supply the module.** It comes from the handle the image
retained, which is why this takes a snapshot rather than being an option to
`instantiate/3`. That option reopened the forgery on the other side: capture
module A under `H`, then restore with an inline module B built with
`identity => {sha256, H}` and a matching key, and the image is laid over a
different module's layout. Taking the module from the image closes it by
construction, because there is no argument left to forge.
""".
-spec restore(snapshot(), #module{}, map(), map()) ->
          {ok, #inst{}} | {error, wasm_error:error()}
        | {error, wasm_error:error(), #inst{}}.
restore(#snapshot{handle = Handle, key = Key} = S, M, Bindings, Opts) ->
    case {maps:get(compatibility_key, Opts, undefined),
          image_mems(S, M, 0, Opts)} of
        {Key, {error, _} = Refused} ->
            Refused;
        {Key, {ok, MemOpts}} ->
            %% `wasm_instance:new/3' and **not** `wasm:instantiate/3`: the
            %% latter runs the start function, which is arbitrary guest code
            %% with arbitrary host effects, and the image already contains
            %% whatever it did.
            %% `segments => false`: every byte an active segment would write
            %% is overwritten by the image below, and the memory underneath is
            %% zero, from `atomics:new/2` or, for a native one, from the fresh
            %% region the image is copied into. Applying them would cost this
            %% restore twice, once to write and once to fill back to zero,
            %% which was 54% of a CPython restore. `wasm_instance` still makes
            %% their bounds decision, so a module that could not be
            %% instantiated is refused here exactly as it was.
            %% `execution => native' makes memory 0 native from its image as
            %% `wasm_instance' makes any memory 0 native for it.
            case wasm_instance:new(M, Bindings,
                                   maps:without([compatibility_key],
                                                Opts#{module_handle => Handle,
                                                      segments => false,
                                                      memory_opts => MemOpts})) of
                {error, _} = E -> E;
                {ok, Inst}     -> lay_over(S, Inst)
            end;
        {Other, _} ->
            %% Checked before anything is copied, so a mismatch costs nothing.
            refuse(snapshot_incompatible,
                   ~"the compatibility key does not match the image",
                   #{expected => Key, got => Other})
    end.

%% Each memory the image holds is made from it, of the kind the caller asked
%% in `memory_opts' (`wasm_memory:create/2'): the default kind is laid over
%% the image's pages, which it shares, and a `native' one is a copy of them.
%% Nothing else asked of a restored memory applies to it, since the image is
%% what says what is in it. A kind that cannot be had is refused by name
%% here, before anything is built, never dropped: one the runtime does not
%% have, a 64-bit memory asked to be native, and a native one where the
%% memory library is not built, in that order, so a contradiction is
%% refused alike on every node. `First' is the index of the image's first
%% memory in the instance, which follows the memories a component's core
%% imports.
image_mems(#snapshot{mems = Mems, img_res = Res}, #module{mems = Types},
           First, Opts) ->
    Asked = case maps:get(memory_opts, Opts, #{}) of
                MemOpts when is_map(MemOpts) -> MemOpts;
                _ -> #{}
            end,
    Each = [{First + I, maps:get(First + I, Asked, #{}), memtype(Types, I),
             Image}
            || {I, #{image := Image}} <- lists:enumerate(0, Mems)],
    case [R || {N, A, T, _} <- Each, {error, _} = R <- [kind_ok(N, A, T)]] of
        [Refused | _] ->
            Refused;
        [] ->
            {ok, maps:from_list(
                   [{N, (maps:with([kind], A))#{image => Image,
                                                image_res => Res}}
                    || {N, A, _, Image} <- Each])}
    end.

memtype(Types, I) when I < length(Types) -> lists:nth(I + 1, Types);
memtype(_Types, _I) -> undefined.

kind_ok(N, #{kind := Kind}, Type) ->
    case lists:member(Kind, wasm_memory:kinds()) of
        false ->
            refuse_kind(N, Kind, #{});
        true when Kind =:= words64 ->
            ok;
        true ->
            case Type of
                #memtype{limits = #limits{index_type = i64}} ->
                    refuse_kind(N, Kind, #{reason => memory64});
                _ ->
                    case wasm_mem_nif:available() of
                        true -> ok;
                        false -> refuse_kind(N, Kind, #{reason => unavailable})
                    end
            end
    end;
kind_ok(_N, _Asked, _Type) ->
    ok.

refuse_kind(I, Kind, Why) ->
    refuse(snapshot_memory_kind,
           ~"an image cannot be restored into a memory of this kind",
           Why#{memory => I, kind => Kind}).

lay_over(#snapshot{} = S, Inst) ->
    case wasm_error:capture(fun() -> do_lay_over(S, Inst) end) of
        {ok, ok} ->
            {ok, Inst};
        {error, E} ->
            %% A restore that fails at any point destroys what it had built and
            %% gives back what it had reserved. The half-built instance goes to
            %% the caller to be destroyed **in full**: releasing the state table
            %% here would leave this instance's claims on its memories, tables
            %% and globals held, and a full teardown belongs to `wasm`, which
            %% calling from here would put the mechanism in the facade's cycle.
            {error, E, Inst}
    end.

%% The **new** instance's hooks, not the image's: imports are reconstructed per
%% restore, and a hook restores only the guest-visible state its module owns.
restore_hooks(#snapshot{hooks = Kept}, Inst) ->
    Hooks = wasm_instance:snapshot_hooks(Inst),
    %% A hook that fails fails the restore, carrying **its own** error rather
    %% than a raise flattened into `internal`. `lay_over/2` then releases the
    %% half-built instance, so nothing escapes either way.
    maps:fold(
      fun(_Mod, _Capture, {error, _} = E) ->
              E;
         (Mod, Capture, {ok, ok}) ->
              case maps:get(Mod, Hooks, stateless) of
                  stateless          -> {ok, ok};
                  #{restore := Rest} -> hook_restored(Rest(Inst, Capture))
              end
      end, {ok, ok}, Kept).

hook_restored(ok)             -> {ok, ok};
hook_restored({error, _} = E) -> E.

do_lay_over(#snapshot{source = From} = S, #inst{id = To} = Inst) ->
    #mut{mems = Mems, tables = Tables} = Current = wasm_instance:mut(Inst),
    Restored = restore_mems(tuple_to_list(Mems), S#snapshot.mems),
    %% Into the **fresh** instance's own tables, element by element. The
    %% handles stay the ones instantiation made; only what they hold comes
    %% from the image.
    ok = restore_tables(tuple_to_list(Tables), S#snapshot.tables, From, To),
    %% Into the fresh instance's **own** cells and slots where it has them,
    %% exactly as the tables go into its own tables. Writing the image's tuple
    %% over `#mut.globals` would replace a cell this instance owns with a
    %% value, and an exported global would stop being reachable through
    %% `wasm:extern/2`; a slot replaced by a value would be read as a handle.
    Globals = restore_globals(element(#mut.globals, Current),
                              relocate(S#snapshot.globals, From, To)),
    ok = wasm_instance:set_mut(
           Inst, Current#mut{mems = list_to_tuple(Restored),
                             globals = Globals,
                             dropped_elems = S#snapshot.dropped_elems,
                             dropped_datas = S#snapshot.dropped_datas}),
    restore_hooks(S, Inst).

restore_globals(Fresh, Captured) ->
    list_to_tuple(
      [case wasm_global:held(G) of
           true  -> ok = wasm_global:set(G, V), G;
           false -> V
       end || {G, V} <- lists:zip(tuple_to_list(Fresh), tuple_to_list(Captured))]).

restore_tables([], [], _From, _To) ->
    ok;
restore_tables([T | Ts], [Elems | Es], From, To) ->
    %% Grown to fit, as memories already were. A guest that calls `table.grow`
    %% during `init()` captured fine and then could not be restored, because
    %% the fresh instance's table is at the module's declared minimum.
    %% `wasm_table:grow/3` is what respects the ceiling; `array:set` would not,
    %% since `wasm_table:89` creates the array `{fixed, false}` and extending
    %% it silently would walk past every limit `grow/3` enforces.
    ok = fit(T, wasm_table:size(T), table_size(Elems)),
    %% **One store, not one per element.** `wasm_table:set/3` writes the whole
    %% array back and bumps a version each time, so a thousand-entry table was
    %% a thousand whole-array writes. `init/3` folds and stores once, which is
    %% what `wasm_instance` already does for element segments.
    ok = laid(T, Elems, From, To),
    restore_tables(Ts, Es, From, To).

%% A packed table is built straight from its words, with no list of slots in
%% between; a list is relocated and laid as it always was.
laid(T, Packed, _From, To) when is_binary(Packed) ->
    wasm_table:init_funcrefs(T, Packed, To);
laid(T, Elems, From, To) ->
    wasm_table:init(T, 0, [reloc(V, From, To) || V <- Elems]).

fit(_T, Have, Want) when Have >= Want ->
    ok;
fit(T, Have, Want) ->
    case wasm_table:grow(T, Want - Have, null) of
        {ok, _} -> ok;
        {error, Why} -> erlang:error({snapshot_restore_table_grow_failed, Why})
    end.

restore_mems([], []) ->
    [];
restore_mems([Mem | Ms], [#{pages := Pages} | Cs]) ->
    Have = wasm_memory:size_pages(Mem),
    %% The fresh instance's memory is at the module's declared minimum, and the
    %% image may have grown past it. A refusal here is the node's page budget
    %% speaking, and it has to fail the restore rather than leave the image
    %% laid over a memory too small to hold it.
    %% `grow/2` answers a **new** record carrying the new chunks and size, and
    %% writing through the old one used the pre-grow page count. For a memory
    %% that is neither imported nor exported that count lives in the record
    %% rather than an atomics cell (`wasm_memory:275`), so the write tripped
    %% `check_bounds`. It survived only because reactors export their memory.
    %% The memory was made over the image, at the image's size, so there is
    %% nothing to grow and nothing to lay: its pages are read in place until
    %% something writes them. A memory of another size is an image that does
    %% not fit this module, refused by name rather than run.
    Grown = case Have =:= Pages of
                true -> Mem;
                false -> erlang:error({snapshot_restore_size, Have, Pages})
            end,
    %% **Only the runs are written, and the gaps are left alone.** Two things
    %% have to hold for that and each is enforced by something: `atomics:new/2`
    %% hands back zeroed memory, and `restore/4` asks `wasm_instance:new/3` not
    %% to apply the active data segments that would otherwise have dirtied it.
    %% `runs/1` captures every non-zero byte, aligned outward, so a memory that
    %% starts at zero and receives the runs **is** the image.
    %%
    %% The gaps were filled until this was measured, and they had to be while
    %% the segments were being applied: 25.2 ms of a 46.5 ms CPython restore
    %% went on zeroing memory that was already zero. A guest whose image is
    %% dense pays far less for it -- QuickJS's is 53.7% non-zero against
    %% CPython's 17.7% -- which is why it looked small on the guest the restore
    %% path was first measured on.
    %% The grown handle goes **back into `#mut.mems`**, not just written
    %% through. An observable memory keeps its size in an atomics cell, so the
    %% old record would still read the new size; an unexported one keeps it in
    %% the record, and the instance would go on believing the pre-grow size and
    %% trap on the first access past it.
    [Grown | restore_mems(Ms, Cs)].

%% A `funcref' names the instance it came from, and a restored one has a new
%% identity, so every self-reference is rewritten. **In globals as well as
%% tables**: a suite comparing only memories would not catch a global holding
%% one.
relocate(Tuple, From, To) ->
    list_to_tuple([reloc(V, From, To) || V <- tuple_to_list(Tuple)]).

reloc({funcref, From, F}, From, To) -> {funcref, To, F};
reloc(V, _From, _To)                -> V.

%%% ------------------------------------------------------- component parts ---

-doc """
Capture one core of a component: what it defines, not what it imports.

The component captures its cores together, under their leases, and checks
their imports itself, by where each function came from; so this checks no
import hook and refuses no imported memory, table or global, which a sibling
core defines and the component's link wires again at restore. A reference to
a sibling core's function, in a table or a global, is kept as
`{sibling, CoreIndex, Func}`, `cores` listing the component's core instances
in build order. Everything else is checked as for an instance on its own.

The part has no owner and no pages of its own: the component reserves once
for every part and builds each with `build/2` under that one record.
""".
-spec capture_part(#inst{}, wasm_module_cache:handle(),
                   #{module := #module{}, cores := [#inst{}]}) ->
          {ok, snapshot()} | {error, wasm_error:error()}.
capture_part(#inst{id = Id} = Inst, Handle, #{module := M, cores := Cores}) ->
    Sibs = maps:from_list([{C#inst.id, N} || {N, C} <- lists:enumerate(0, Cores),
                                             C#inst.id =/= Id]),
    {NM, NT, NG} = Imported = imported_counts(M),
    #mut{globals = Gs0, tables = Ts, mems = Mems,
         dropped_elems = DE, dropped_datas = DD} = wasm_instance:mut(Inst),
    Gs = defined(deref(Gs0), NG),
    Tables = lists:nthtail(NT, contents(Ts)),
    Checks = [fun() -> no_shared_memory(Inst) end,
              fun() -> empty_heap(Inst) end,
              fun() -> own_or_sibling(tuple_to_list(Gs) ++ lists:append(Tables),
                                      Id, Sibs) end],
    case lists:foldl(fun(_C, {error, _} = E) -> E; (C, ok) -> C() end, ok, Checks) of
        {error, _} = E ->
            E;
        ok ->
            Captured = [capture_mem(Mem) || Mem <- lists:nthtail(NM, tuple_to_list(Mems))],
            NFuncs = func_count(M),
            {ok, #snapshot{id = make_ref(), handle = Handle, version = ~"1",
                           key = undefined, source = Id,
                           globals = sibling_marks(Gs, Sibs),
                           tables = [pack_table(marks(T, Sibs), Id, NFuncs) || T <- Tables],
                           mems = Captured, dropped_elems = DE, dropped_datas = DD,
                           hooks = #{}, bytes = image_cost(Captured),
                           img_res = undefined, owner = undefined,
                           imported = Imported}}
    end.

imported_counts(#module{imports = Imports}) ->
    Count = fun(Tag) -> length([1 || #import{desc = D} <- Imports, element(1, D) =:= Tag]) end,
    {Count(mem), Count(table), Count(global)}.

defined(Tuple, N) -> list_to_tuple(lists:nthtail(N, tuple_to_list(Tuple))).

own_or_sibling(Values, Id, Sibs) ->
    case [V || V <- Values, not admissible(V, Id), not sibling_ref(V, Sibs)] of
        [] -> ok;
        [V | _] -> refuse(foreign_reference_not_snapshottable,
                          ~"this value cannot be captured", #{shape => shape_of(V)})
    end.

sibling_ref({funcref, Other, F}, Sibs) -> is_integer(F) andalso is_map_key(Other, Sibs);
sibling_ref(_, _Sibs) -> false.

marks(Elems, Sibs) -> [mark(V, Sibs) || V <- Elems].

sibling_marks(Tuple, Sibs) -> list_to_tuple(marks(tuple_to_list(Tuple), Sibs)).

mark({funcref, Other, F} = V, Sibs) ->
    case maps:find(Other, Sibs) of
        {ok, Core} -> {sibling, Core, F};
        error -> V
    end;
mark(V, _Sibs) -> V.

-doc """
Restore one core of a component over `M` with `Bindings`, which the
component's link built and which carry the imported state. Its sibling
references are left null and handed back, `[{table, Index, Slot, Core, Func}
| {global, Index, Core, Func}]`, for `lay_siblings/3` once every core exists:
one may name a core restored after this one.
""".
-spec restore_part(snapshot(), #module{}, map(), map()) ->
          {ok, #inst{}, list()} | {error, wasm_error:error()}
        | {error, wasm_error:error(), #inst{}}.
restore_part(#snapshot{imported = {NM, _, _}} = S, M, Bindings, Opts) ->
    case image_mems(S, M, NM, Opts) of
        {error, _} = Refused ->
            Refused;
        {ok, MemOpts} ->
            case wasm_instance:new(M, Bindings,
                                   Opts#{module_handle => S#snapshot.handle,
                                         segments => false,
                                         memory_opts => MemOpts}) of
                {error, _} = E -> E;
                {ok, Inst} ->
                    case wasm_error:capture(
                           fun() -> {laid, lay_part(S, Inst)} end) of
                        {laid, Pending} -> {ok, Inst, Pending};
                        {error, E} -> {error, E, Inst}
                    end
            end
    end.

lay_part(#snapshot{source = From, imported = {NM, NT, NG}} = S, #inst{id = To} = Inst) ->
    #mut{mems = Mems, tables = Tables, globals = Gs} = Current = wasm_instance:mut(Inst),
    {ImpMems, OwnMems} = lists:split(NM, tuple_to_list(Mems)),
    Restored = restore_mems(OwnMems, S#snapshot.mems),
    OwnTables = lists:nthtail(NT, tuple_to_list(Tables)),
    {Plain, TPending} = split_siblings(S#snapshot.tables, NT),
    ok = restore_tables(OwnTables, Plain, From, To),
    {ImpGs, OwnGs} = lists:split(NG, tuple_to_list(Gs)),
    Captured = tuple_to_list(S#snapshot.globals),
    GPending = [{global, NG + I, Core, F}
                || {I, {sibling, Core, F}} <- lists:enumerate(0, Captured)],
    Values = [case V of {sibling, _, _} -> null; _ -> reloc(V, From, To) end
              || V <- Captured],
    Globals = restore_globals(list_to_tuple(OwnGs), list_to_tuple(Values)),
    ok = wasm_instance:set_mut(
           Inst, Current#mut{mems = list_to_tuple(ImpMems ++ Restored),
                             globals = list_to_tuple(ImpGs ++ tuple_to_list(Globals)),
                             dropped_elems = S#snapshot.dropped_elems,
                             dropped_datas = S#snapshot.dropped_datas}),
    TPending ++ GPending.

%% The tables with each sibling reference null, and where those go.
split_siblings(Tables, NT) ->
    Indexed = lists:enumerate(NT, Tables),
    Plain = [case T of
                 B when is_binary(B) -> B;
                 L -> [case V of {sibling, _, _} -> null; _ -> V end || V <- L]
             end || {_, T} <- Indexed],
    Pending = [{table, TI, Slot, Core, F}
               || {TI, L} <- Indexed, is_list(L),
                  {Slot, {sibling, Core, F}} <- lists:enumerate(0, L)],
    {Plain, Pending}.

-doc """
Write the sibling references `restore_part/4` handed back, now that every
core exists: `Cores` maps a core index to its restored instance. Each goes
into the core's own table or global cell, so a core that imports it sees the
same one.
""".
-spec lay_siblings(#inst{}, list(), #{non_neg_integer() => #inst{}}) -> ok.
lay_siblings(_Inst, [], _Cores) ->
    ok;
lay_siblings(Inst, Pending, Cores) ->
    Ref = fun(Core, F) -> {funcref, (maps:get(Core, Cores))#inst.id, F} end,
    #mut{tables = Tables, globals = Gs} = Current = wasm_instance:mut(Inst),
    ByTable = maps:groups_from_list(
                fun({table, TI, _, _, _}) -> TI end,
                fun({table, _, Slot, Core, F}) -> {Slot, Ref(Core, F)} end,
                [E || {table, _, _, _, _} = E <- Pending]),
    maps:foreach(fun(TI, Sets) ->
                        ok = wasm_table:set_many(element(TI + 1, Tables), Sets)
                 end, ByTable),
    Gs1 = lists:foldl(
            fun({global, GI, Core, F}, Acc) ->
                    G = element(GI + 1, Acc),
                    case wasm_global:is_global(G) of
                        true -> ok = wasm_global:set(G, Ref(Core, F)), Acc;
                        false -> setelement(GI + 1, Acc, Ref(Core, F))
                    end;
               (_, Acc) -> Acc
            end, Gs, Pending),
    case Gs1 =:= Gs of
        true -> ok;
        false -> wasm_instance:set_mut(Inst, Current#mut{globals = Gs1})
    end.

%%% ----------------------------------------------------------------- info ---

-doc "Attach the process that holds this image's claim and its charge.".
-spec with_owner(snapshot(), pid()) -> snapshot().
with_owner(#snapshot{} = S, Owner) when is_pid(Owner) -> S#snapshot{owner = Owner}.

-doc "The process holding this image, or `undefined` before one is attached.".
-spec owner(snapshot()) -> undefined | pid().
owner(#snapshot{owner = Owner}) -> Owner.

-doc "Size, module and version, so a size has a way to be read.".
-spec info(snapshot()) -> #{bytes := non_neg_integer(),
                            module := wasm_module_cache:handle(),
                            version := binary()}.
info(#snapshot{bytes = B, handle = H, version = V}) ->
    #{bytes => B, module => H, version => V}.

-spec bytes(snapshot()) -> non_neg_integer().
bytes(#snapshot{bytes = B}) -> B.

-spec module_of(snapshot()) -> wasm_module_cache:handle().
module_of(#snapshot{handle = H}) -> H.

refuse(Kind, Msg, Ctx) ->
    {error, #{class => invalid, kind => Kind, msg => Msg, ctx => Ctx}}.

%%% ------------------------------------------------------------ on disk ---

-doc """
An image's contents, in the plain shape `wasm_snapshot_file` encodes.

**Self-references are normalised.** A `funcref` names its defining instance by
a `reference()`, which means nothing outside this node and nothing after a
restart, so every one is rewritten to the atom `self` on the way out and back
to a fresh identity on the way in. That is the same relocation `reloc/3` does
between two live instances, carried across a file.
""".
-spec to_parts(snapshot()) -> wasm_snapshot_file:parts().
to_parts(#snapshot{handle = {wasm_module, Hash}, source = Src} = S) ->
    #{hash => Hash,
      version => S#snapshot.version,
      key => S#snapshot.key,
      shape => shape(S),
      globals => [reloc(V, Src, self) || V <- tuple_to_list(S#snapshot.globals)],
      %% The same lists as before tables were packed, so the file format and
      %% every file already written are unchanged.
      tables => [table_list(T, Src, self) || T <- S#snapshot.tables],
      mems => [#{pages => P, runs => image_runs(I)}
               || #{pages := P, image := I} <- S#snapshot.mems],
      dropped => {S#snapshot.dropped_elems, S#snapshot.dropped_datas},
      hooks => S#snapshot.hooks}.

%% Cheap, and it turns every mismatch between an image and a module from a
%% `function_clause` somewhere inside a restore into a refusal by name.
shape(#snapshot{globals = Gs, tables = Ts, mems = Ms}) ->
    {tuple_size(Gs), [table_size(T) || T <- Ts],
     [maps:get(pages, M) || M <- Ms]}.

-doc """
An image from what a file held, bound to a module the caller resolved.

The caller supplies the handle rather than the file naming one it trusts: a
planted image would otherwise pick whichever resident module suits it, which is
the forgery `restore/3` closes on the live path by taking the module from the
image. Off disk the direction inverts, so the **caller** decides which module
an image is for and this refuses one that does not match.
""".
-spec from_parts(wasm_snapshot_file:parts(), wasm_module_cache:handle(),
                 #module{}) ->
          {ok, snapshot()} | {error, wasm_error:error()}.
from_parts(#{hash := Hash} = P, {wasm_module, Want} = Handle, M) ->
    case Hash of
        Want ->
            NFuncs = func_count(M),
            P1 = in_range(P, NFuncs),
            case restore_admissible(P1, M) of
                ok             -> built(P1, Handle, NFuncs);
                {error, _} = E -> E
            end;
        _    -> refuse(snapshot_wrong_module,
                       ~"this image was captured from another module",
                       #{expected => Want, found => Hash})
    end.

-doc """
One core of a component from what a file held, bound to the module the caller
resolved for it.

`Handle` and `M` are this core's; `NodeModules` is the module of every core of
its component, in the order the component builds them, and `Ordinal` this
core's place in that order. Checked as `from_parts/3` checks an image, but for
what a core of a component may hold and an instance on its own may not: it
may import a memory, table or global from a sibling, so its imports are not
refused, and a table slot or global may hold `{sibling, C, F}`, which must
name another core of the same component and one of that core's functions.
Each dropped segment must be one the module has.
""".
-spec part_from_parts(wasm_snapshot_file:parts(), wasm_module_cache:handle(),
                      #module{}, tuple(), non_neg_integer()) ->
          {ok, snapshot()} | {error, wasm_error:error()}.
part_from_parts(#{hash := Hash} = P, {wasm_module, Want} = Handle, M,
                NodeModules, Ordinal) ->
    case Hash of
        Want ->
            NFuncs = func_count(M),
            P1 = in_range(P, NFuncs),
            Sibling = fun(C, F) ->
                              is_integer(C) andalso C >= 0
                                  andalso C =/= Ordinal
                                  andalso C < tuple_size(NodeModules)
                                  andalso is_integer(F) andalso F >= 0
                                  andalso F < func_count(
                                                element(C + 1, NodeModules))
                      end,
            Checks = [fun() -> no_defined_shared_memory(M) end,
                      fun() -> shape_ok(P1, M) end,
                      fun() -> part_values_ok(P1, NFuncs, Sibling) end,
                      fun() -> mems_ok(P1, M) end,
                      fun() -> dropped_ok(P1, M) end],
            case lists:foldl(fun(_C, {error, _} = E) -> E;
                                (C, ok) -> C()
                             end, ok, Checks) of
                ok ->
                    {ok, S} = built(P1, Handle, NFuncs),
                    {ok, S#snapshot{imported = imported_counts(M)}};
                {error, _} = E ->
                    E
            end;
        _ ->
            refuse(snapshot_wrong_module,
                   ~"this part was captured from another module",
                   #{expected => Want, found => Hash})
    end.

%% As many globals and tables as the module defines, each table no smaller
%% than its minimum and no larger than its maximum, which a restore grows it
%% to and could not grow it past. A restore writes them one for one into what
%% the module declares, so any other count fails inside it.
shape_ok(#{globals := Gs, tables := Ts}, #module{globals = MGs, tables = MTs})
  when is_list(Gs), is_list(Ts), length(Gs) =:= length(MGs),
       length(Ts) =:= length(MTs) ->
    case lists:all(fun({T, #tabletype{limits = Limits}}) ->
                           table_form_ok(T) andalso
                               within(table_size(T), Limits)
                   end, lists:zip(Ts, MTs)) of
        true -> ok;
        false -> wrong_shape()
    end;
shape_ok(_P, _M) ->
    wrong_shape().

within(Size, #limits{min = Min, max = Max}) ->
    Size >= Min andalso (Max =:= undefined orelse Size =< Max).

wrong_shape() ->
    refuse(snapshot_wrong_shape,
           ~"the image's globals or tables do not match its module", #{}).

%% Every value one capture could have written for this core: what an image of
%% an instance on its own may hold, or a sibling's function.
part_values_ok(#{globals := Gs, tables := Ts}, NFuncs, Sibling) ->
    Values = Gs ++ lists:append([T || T <- Ts, is_list(T)]),
    case [V || V <- Values, not part_value_ok(V, NFuncs, Sibling)] of
        [] -> ok;
        [V | _] ->
            refuse(snapshot_invalid_value,
                   ~"the image holds a value that could not have been captured",
                   #{shape => shape_of(V)})
    end.

part_value_ok({sibling, C, F}, _NFuncs, Sibling) -> Sibling(C, F);
part_value_ok(V, NFuncs, _Sibling) -> restore_value_ok(V, NFuncs).

%% A dropped set names segments by index, each `true'; one the module does not
%% have is a file this node did not write.
dropped_ok(#{dropped := {DE, DD}}, #module{elems = Es, datas = Ds})
  when is_map(DE), is_map(DD) ->
    case segments_ok(DE, length(Es)) andalso segments_ok(DD, length(Ds)) of
        true -> ok;
        false -> dropped_malformed()
    end;
dropped_ok(_P, _M) ->
    dropped_malformed().

segments_ok(Set, N) ->
    lists:all(fun({I, true}) -> is_integer(I) andalso I >= 0 andalso I < N;
                 (_) -> false
              end, maps:to_list(Set)).

dropped_malformed() ->
    refuse(snapshot_corrupt, ~"the part's dropped segments are malformed", #{}).

%% A table the file decoder packed (`wasm_snapshot_file:untables/3') names
%% functions it could not range-check, since only the module knows how many
%% there are. One whose every word is `null' or below `NFuncs' stays packed;
%% any other goes back to the list it was on disk, so `restore_values_ok/2'
%% refuses it exactly as it refuses that list.
in_range(#{tables := Ts} = P, NFuncs) when is_list(Ts) ->
    P#{tables := [in_range_table(T, NFuncs) || T <- Ts]};
in_range(P, _NFuncs) ->
    P.

in_range_table(Packed, NFuncs) when is_binary(Packed),
                                    byte_size(Packed) rem 4 =:= 0 ->
    case words_below(Packed, NFuncs) of
        true  -> Packed;
        false -> unpack_table(Packed, self)
    end;
in_range_table(T, _NFuncs) ->
    T.

words_below(<<?NULL_WORD:32, R/binary>>, NFuncs) -> words_below(R, NFuncs);
words_below(<<F:32, R/binary>>, NFuncs) when F < NFuncs ->
    words_below(R, NFuncs);
words_below(<<>>, _NFuncs) -> true;
words_below(_R, _NFuncs) -> false.

%% A forged image, with a valid digest, must not be able to produce an instance
%% that capture could never have produced. Three things are re-checked off disk
%% that the live capture path guarantees: the module's own eligibility, that
%% every value is one the allowlist admits, and that the globals, tables and
%% memories are the module's. The values come first, so a table that is no
%% table at all is `snapshot_corrupt' rather than the wrong shape.
restore_admissible(P, M) ->
    Checks = [fun() -> no_imported_state(M) end,
              fun() -> no_defined_shared_memory(M) end,
              fun() -> restore_values_ok(P, M) end,
              fun() -> shape_ok(P, M) end,
              fun() -> mems_ok(P, M) end],
    lists:foldl(fun(_C, {error, _} = E) -> E;
                   (C, ok) -> C()
                end, ok, Checks).

no_defined_shared_memory(#module{mems = Mems}) ->
    case [shared || #memtype{limits = #limits{shared = true}} <- Mems] of
        [] -> ok;
        _  -> refuse(shared_memory_not_snapshottable,
                     ~"a shared memory cannot be restored", #{})
    end.

%% Every stored global and table entry is checked against the same allowlist
%% capture uses, so a planted image cannot inject an external reference (which
%% would later reach a host function as if the host had issued it) or a value
%% the format could not have produced. Funcrefs are also range-checked against
%% the module, since restore writes them straight into a table.
restore_values_ok(#{globals := Gs, tables := Ts}, M) when is_list(Gs),
                                                          is_list(Ts) ->
    case lists:all(fun table_form_ok/1, Ts) of
        true  -> restore_values_ok(Gs, Ts, func_count(M));
        false -> malformed_values()
    end;
restore_values_ok(_P, _M) ->
    malformed_values().

malformed_values() ->
    refuse(snapshot_corrupt, ~"the image's globals or tables are malformed",
           #{}).

%% A list, or the whole words `in_range/2' kept packed.
table_form_ok(T) when is_list(T)   -> true;
table_form_ok(T) when is_binary(T) -> byte_size(T) rem 4 =:= 0;
table_form_ok(_T)                  -> false.

restore_values_ok(Gs, Ts, NFuncs) ->
    Values = Gs ++ lists:append([T || T <- Ts, is_list(T)]),
    case [V || V <- Values, not restore_value_ok(V, NFuncs)] of
        [] -> ok;
        [V | _] ->
            refuse(snapshot_invalid_value,
                   ~"the image holds a value that could not have been captured",
                   #{shape => shape_of(V)})
    end.

%% Every memory the file describes, checked against the module before any page
%% is built: as many as the module defines, each within its declared limits and
%% the address space, its runs in order, apart, and inside it. What a capture
%% writes always passes; anything else is a file this node did not write.
mems_ok(#{mems := Ms}, #module{mems = Types}) when length(Ms) =:= length(Types) ->
    first_error([mem_ok(Mem, T) || {Mem, T} <- lists:zip(Ms, Types)]);
mems_ok(_P, _M) ->
    refuse(snapshot_wrong_shape,
           ~"the image's memories do not match the module's", #{}).

mem_ok(#{pages := Pages, runs := Runs},
       #memtype{limits = #limits{min = Min, max = Max, index_type = IT}}) ->
    Space = case IT of i32 -> ?MAX_PAGES_32; i64 -> ?MAX_PAGES_64 end,
    Ceiling = case Max of undefined -> Space; _ -> min(Max, Space) end,
    if
        Pages < Min; Pages > Ceiling ->
            refuse(snapshot_wrong_shape,
                   ~"an image memory is outside the module's limits",
                   #{pages => Pages, min => Min, max => Ceiling});
        %% A fixed ceiling on what the image's tuple alone may cost, which
        %% holds when `max_snapshot_bytes' is `infinity': 2^20 pages is 8 MiB
        %% of tuple for 64 GiB of address space.
        Pages > 1 bsl 20 ->
            {error, #{class => exhaustion, kind => snapshot_budget,
                      msg => ~"an image memory is too large to load",
                      ctx => #{pages => Pages, limit => 1 bsl 20}}};
        true ->
            runs_ok(Runs, 0, Pages * 65536)
    end.

runs_ok([], _From, _End) ->
    ok;
runs_ok([{Off, Bin} | Rest], From, End)
  when Off >= From, Off + byte_size(Bin) =< End ->
    runs_ok(Rest, Off + byte_size(Bin), End);
runs_ok(_Runs, _From, _End) ->
    refuse(snapshot_corrupt,
           ~"an image memory's runs overlap, are out of order or past its end",
           #{}).

first_error(Rs) ->
    case [E || {error, _} = E <- Rs] of
        [] -> ok;
        [E | _] -> E
    end.

%% On disk a funcref names its own instance as `self'; restore relocates it.
restore_value_ok({funcref, self, F}, NFuncs) ->
    is_integer(F) andalso F >= 0 andalso F < NFuncs;
restore_value_ok(V, _NFuncs) ->
    %% `self' as the id, because that is the placeholder the on-disk form uses;
    %% any other funcref shape falls through and is refused.
    admissible(V, self).

func_count(#module{imports = Imports, funcs = Funcs}) ->
    length([f || #import{desc = {func, _}} <- Imports]) + length(Funcs).

built(P, Handle, NFuncs) ->
    #{version := V, key := K, globals := Gs, tables := Ts, mems := Ms,
      dropped := {DE, DD}, hooks := Hooks} = P,
    %% A fresh identity per load, so two images read from the same file are as
    %% distinct as two captured in this node would be.
    Src = make_ref(),
    Bytes = image_cost(Ms),
    {ok, #snapshot{id = make_ref(), handle = Handle, version = V, key = K,
                   source = Src,
                   globals = list_to_tuple([reloc(G, self, Src) || G <- Gs]),
                   tables = [loaded_table(T, Src, NFuncs) || T <- Ts],
                   mems = Ms, dropped_elems = DE, dropped_datas = DD,
                   hooks = Hooks, bytes = Bytes, img_res = undefined,
                   owner = undefined}}.

%% A table the file decoder packed is kept, `in_range/2' having checked it; a
%% list is packed as a capture packs, from the file's `self' form, every
%% funcref in it range-checked by `restore_values_ok/2' before this runs.
loaded_table(Packed, _Src, _NFuncs) when is_binary(Packed) ->
    Packed;
loaded_table(T, Src, NFuncs) ->
    case pack_table(T, self, NFuncs) of
        Packed when is_binary(Packed) -> Packed;
        Elems -> [reloc(E, self, Src) || E <- Elems]
    end.

-doc """
The image's pages, built and registered under `ImgRes`.

A captured image already has its pages; one read from a file has runs, laid
here into a fresh binary per page that is not zero. Each page is copied, so
nothing in the image refers to the file it came from.
""".
-spec build(snapshot(), wasm_keeper:resource()) -> snapshot().
build(#snapshot{mems = Ms} = S, ImgRes) ->
    S#snapshot{mems = [built_mem(M) || M <- Ms], img_res = ImgRes}.

built_mem(#{image := _} = M) ->
    M;
built_mem(#{pages := Pages, runs := Runs}) ->
    ByPage = lists:foldl(fun({Off, Bin}, Acc) -> by_page(Off, Bin, Acc) end,
                         #{}, Runs),
    ok = build_hook(page),
    #{pages => Pages,
      image => list_to_tuple([page(maps:get(P, ByPage, [])) ||
                                 P <- lists:seq(0, Pages - 1)])}.

%% A run cut at page boundaries, each piece filed under its page.
by_page(_Off, <<>>, Acc) ->
    Acc;
by_page(Off, Bin, Acc) ->
    P = Off div 65536,
    In = min(byte_size(Bin), (P + 1) * 65536 - Off),
    <<Here:In/binary, Rest/binary>> = Bin,
    by_page(Off + In, Rest,
            Acc#{P => [{Off rem 65536, Here} | maps:get(P, Acc, [])]}).

-ifdef(TEST).
%% A test's way into a build half done: `{wasm, build_hook}' in the
%% application environment, a fun called before each memory is built.
build_hook(Point) ->
    case application:get_env(wasm, build_hook) of
        {ok, F} when is_function(F, 1) -> _ = F(Point), ok;
        _ -> ok
    end.
-else.
build_hook(_Point) -> ok.
-endif.

page([]) ->
    zero;
page(Pieces) ->
    {End, Parts} = lists:foldl(fun({Off, Bin}, {At, Acc}) ->
                                       {Off + byte_size(Bin),
                                        [Bin, <<0:((Off - At) * 8)>> | Acc]}
                               end, {0, []}, lists:reverse(Pieces)),
    Page = binary:copy(iolist_to_binary(
                         lists:reverse([<<0:((65536 - End) * 8)>> | Parts]))),
    %% Compared with a literal: matching the pattern `<<0:(65536 * 8)>>' builds
    %% that binary on every test, 31 us a page, which was most of a load.
    case Page =:= <<0:(65536 * 8)>> of
        true -> zero;
        false -> Page
    end.

-doc """
The address space an image covers, as against the `bytes` it retains.

`bytes` is what the budget charges and what an image holds; this is what a
restore will write into. They differ by about 6x on a started CPython, and a
decompression ceiling has to come from the second.
""".
-spec logical_bytes(snapshot()) -> non_neg_integer().
logical_bytes(#snapshot{mems = Ms}) ->
    lists:sum([maps:get(pages, M) * 65536 || M <- Ms]).
