-module(wasm_global).
-moduledoc """
Mutable globals held outside an instance's state: cells, which two instances
can share, and slots, which hold what nothing else can see.

Read this when you link modules that share a global. Module A exports a mutable
global, module B imports it, and a `global.set` in either has to be visible to
the other. A value copied into each instance's state
cannot do that: the two would silently diverge, which is the same defect
imported tables had before 0.2.0.

## Why not every global

A cell is an ETS row, and reading one measured 17.7 ns against 1.9 ns for the
`element/2` read of an inline value. `global.get` is hot in real compiler
output, where the shadow stack pointer is a mutable global read on nearly every
function entry, so paying that on every global would be a poor trade for a
feature only dynamic linking uses.

So a global becomes a cell only when it is mutable *and* either imported or
exported, which is exactly when sharing is observable. That is decided from the
module alone, and `wasm_instance` resolves it into the instruction when the IR
is built, so an ordinary `global.get` still reads a tuple element.

## A global nothing else can see

A mutable i32 or i64 global that is neither imported nor exported, such as a
Rust or C guest's stack pointer, is held in a *slot*: one word of the
instance's counter array, `#inst.version`, written in place. Both tiers read
and write the word itself: the instruction carries its index
(`global_get_slot` and `global_set_slot`). `get/1` and `set/2` reach it
through the handle in `#mut.globals`, for a snapshot, a restore and a
constant expression.

It used to be a value in the instance's mutable state, `#mut{}`, which a call
threads through execution and stores when it ends. A trap does not undo what
the computation did, and that state goes with the stack the trap unwinds, so
every `global.set` also wrote the new state to the process dictionary, where a
trap, a host function and a nested call could find it: a new state term and a
dictionary write for each one, and a stack pointer is set on entry to and exit
from most functions. A slot is written where everything reads it, so a trap,
a host function that calls back in, a call into another instance and the end
of the call all find the last write, and nothing is copied.

Only integers: `atomics` holds nothing else. A float, vector or reference
global that nothing else can see stays a value in `#mut{}`. A slot holds an
i32 as the interpreter does, between -2^31 and 2^31 - 1.

## Lifetime

A cell is held by whoever can reach it: the instance that created it, and every
instance that imported it. It goes when the last of them lets go, so an
exported global outlives the instance that created it. Nothing for you to
release.

It was not so. The cell was tied to the creating process alone, so an exported
global vanished the moment that process exited and the importer's `global.get`
found nothing.
""".

-export([new/1, new/2, get/1, set/2, is_global/1]).
-export([acquire/3, release/2, resource/1]).
-export([slot/2, held/1, value/1]).
%% `get/1' is this module's, read through a cell or a slot.
-compile({no_auto_import, [get/1]}).

-doc "An opaque, shareable handle to one mutable global.".
-nominal global() :: {wasm_global, reference()}.
-doc "One word of an instance's counter array, holding a global's value.".
-nominal slot() :: {wasm_slot, atomics:atomics_ref(), pos_integer()}.
-export_type([global/0, slot/0]).

-spec new(term()) -> global().
new(Value) -> new(Value, #{}).

-doc """
Create a cell, saying who holds it.

`holder` is a `{Token, Owner}` pair naming the registry entry to create and the
process whose death removes it. An instance passes its own token, so the cell
lives as long as anything that imported it.
""".
-spec new(term(), map()) -> global().
new(Value, Opts) ->
    {Token, Owner} = maps:get(holder, Opts, {{process, self()}, self()}),
    Id = case wasm_keeper:reserve(0, cell, Token, Owner) of
             {ok, Res} -> Res;
             {error, Why} -> wasm_error:exhaustion(global_unavailable,
                                                   #{reason => Why})
         end,
    ok = wasm_engine:cell_put(Id, Value),
    {wasm_global, Id}.

-doc "Add a holder, for an instance importing this global.".
-spec acquire(global(), wasm_keeper:token(), pid() | none) ->
          ok | {error, gone | keeper_unavailable}.
acquire({wasm_global, Id}, Token, Owner) ->
    wasm_keeper:acquire(Id, Token, Owner).

-doc "Remove a holder. The cell goes when the last one lets go.".
-spec release(global(), wasm_keeper:token()) -> ok.
release({wasm_global, Id}, Token) -> wasm_keeper:release(Id, Token).

-doc "This cell's registry identity.".
-spec resource(global()) -> wasm_keeper:resource().
resource({wasm_global, Id}) -> Id.

-spec get(global() | slot()) -> term().
get({wasm_global, Id}) -> wasm_engine:cell_get(Id);
get({wasm_slot, Ref, Ix}) -> atomics:get(Ref, Ix).

-spec set(global() | slot(), term()) -> ok.
set({wasm_global, Id}, Value) -> wasm_engine:cell_put(Id, Value);
set({wasm_slot, Ref, Ix}, Value) -> atomics:put(Ref, Ix, Value).

-doc """
A slot: word `Ix` of `Ref`, the instance's counter array. It needs no holder
and nothing to release, because the array goes with the instance.
""".
-spec slot(atomics:atomics_ref(), pos_integer()) -> slot().
slot(Ref, Ix) -> {wasm_slot, Ref, Ix}.

-doc """
Whether an entry of `#mut.globals` holds a handle, a cell or a slot, rather
than the global's value.
""".
-spec held(term()) -> boolean().
held({wasm_slot, Ref, Ix}) -> is_reference(Ref) andalso is_integer(Ix);
held(G) -> is_global(G).

-doc """
The value an entry of `#mut.globals` stands for: read through a cell or a
slot, or the entry itself.
""".
-spec value(term()) -> term().
value(G) ->
    case held(G) of
        true -> get(G);
        false -> G
    end.

-doc """
Whether a term is a global cell.

This doubles as the mutability check across an import boundary: an export hands
over a cell for a mutable global and a bare value for an immutable one, so a
module that declared the wrong mutability is refused rather than linked.
""".
-spec is_global(term()) -> boolean().
is_global({wasm_global, Id}) -> is_reference(Id);
is_global(_) -> false.
