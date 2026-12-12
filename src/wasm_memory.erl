-module(wasm_memory).
-moduledoc """
Linear memory backed by chunked `atomics` arrays.

You reach this through `wasm:read_memory/3` and `wasm:write_memory/3`; read the
module itself when you want to know what a store costs you. The representation
is the one the benchmarks chose. Per store, on this machine:

```text
  atomics, raw 64-bit word        6.1 ns
  atomics, masked i32 store      22.1 ns
  ETS, one row per word          41.6 ns
  ETS, 4 KB chunk rebuild       278   ns
  binary rebuild, 64 KiB       1201   ns
```

Binaries are immutable, so every store rebuilds the whole page. At 1.2 us per
store they are unusable as mutable memory however good they are at reads.
`atomics` is mutable in place, and it is an OTP built-in resource rather than
a NIF this project ships, so linear memory needs no native code of its own to
be viable. That is the single biggest reason a pure-Erlang runtime is
practical at all.

## Where things are

| you want | look at |
| --- | --- |
| a new memory, standalone or for an instance | `new/1`, `new/2`, `new_shared/1`, `create/2`, `create/4` |
| how large a chunk is | `chunk_shift/1`, `single_chunk_shift/2` |
| releasing a memory, and adding a holder | `free/1`, `acquire/3`, `release/2` |
| `memory.grow` | `grow/2`, `extend/3`, `grow_native/4` |
| a memory whose bytes the memory library holds | `kind/1`, `create_native/4`, `native_read/3`, `native_bytes/3` |
| scalar loads and stores | `load/3`, `store/4` |
| atomic access and `cmpxchg` | `atomic_load/3`, `atomic_store/4`, `atomic_rmw/5`, `atomic_cmpxchg/5` |
| byte ranges, as `wasm:read_memory/3` uses them | `load_bytes/3`, `store_bytes/3`, `to_binary/1` |
| `memory.fill`, `memory.copy`, `memory.init` | `fill/4`, `copy/4`, `copy/5`, `init/5` |
| restoring over an image without copying it | `with_image/4` |
| the first write to an image page | `ensure_private/2`, `fault/2` |
| capturing a memory as an image | `image/1` |

## How it is built

**Chunking.** Memory is a tuple of `atomics` arrays, so `memory.grow` appends
a chunk instead of reallocating and copying. A single flat array would make
growth O(size), and growing to 64 MiB one page at a time would copy about a
thousand times more than it allocates. A chunk is sized to the memory's
initial size, between one 64 KiB page and 1 MiB, rounded up to a power of two
(`chunk_shift/1`), so a one-page module does not pay for a megabyte. A memory
that can never grow, because its maximum is its size, is one chunk when that
size is a power of two above 1 MiB (`single_chunk_shift/2`): nothing is ever
appended to it, and compiled code then reaches all of it through one cache
entry.

**Restored memories.** A memory restored from a snapshot image does not copy
the image. Its lower region reads the image's immutable 64 KiB binaries,
shared by every memory restored from it, through a page table with one entry
per 4 KiB page. The first write to such a page copies those 4 KiB into a
private slot in an arena of `atomics` chunks and records the slot in the
table; later accesses go to the slot. Addresses above the image region use
ordinary chunks. `docs/snapshots.md` has the user's side.

**Alignment.** `atomics` granularity is 64 bits, so an aligned i64 store
is one `put` while an i32 store is a read-modify-write. Accesses that span
two words take a slower path again. The value is assembled little-endian
because that is what WebAssembly specifies, independent of host byte order.

**Accounting.** `atomics` memory is off-heap and invisible to `max_heap_size`,
so every page is reserved before it is allocated. Without that, a module could
exhaust your node without its owning process's heap ever growing. Reserving,
growing and releasing are `wasm_keeper` transactions, which is also what records
who holds the memory and releases it when they are all gone.

**Kinds.** Everything above is the default kind, `words64`. A `native` memory
keeps its bytes in a region `wasm_mem_nif` owns instead: it has no chunks, no
image and no size in its handle, and every function here that reads or writes
reaches the library after the same bounds check. One made from an image is a
copy of it, holding none of the image's pages. The keeper names the region
in the memory's row, makes a growth reachable when it commits it, and retires
the region with the last holder. `docs/memory.md` has the two sequences.
""".

-include("wasm.hrl").

-export([new/1, new/2, new/3, new_shared/1, create/2, size_pages/1, size_bytes/1,
         limits/1, free/1, acquire/3, release/2, resource/1]).
-export([is_mem/1, kind/1, kinds/0]).
-export_type([kind/0]).
-export([load/3, store/4]).
-export([atomic_load/3, atomic_store/4, atomic_rmw/5, atomic_cmpxchg/5]).
-export([is_shared/1, id/1]).
-export([load_bytes/3, store_bytes/3, fits/3]).
-export([field_indices/0, mask/1]).
-export([grow/2, fill/4, copy/4, copy/5, init/5]).
-export([single_chunk_shift/2]).
-export([to_binary/1]).
-export([store_r/4, refresh/1, image/1]).
-ifdef(TEST).
-export([image_of/1, faults/1, fault_hook/1]).
-endif.

%% A page of the image region: what one fault copies, and what one entry of
%% the page table maps.
-define(SLOT_SHIFT, 12).
-define(SLOT_BYTES, 4096).
-define(SLOT_WORDS, 512).

%% Zero pages as literals, compared with `=:='. Matching a page against the
%% pattern `<<0:(N * 8)>>' builds that zero binary afresh on every test, which
%% measured 31 us for 64 KiB; comparing with a literal is a memory compare.
-define(ZERO_SLOT, <<0:(?SLOT_BYTES * 8)>>).
-define(ZERO_PAGE, <<0:(?PAGE_SIZE * 8)>>).
%% A read of `LONG_READ' words or more, 512 bytes, is built by a binary
%% comprehension over the offsets of every fourth word of 64 KiB, as 16-bit
%% values: 0, 4, 8 up to 8188 (`run_bytes/3'). They are a literal, so a read
%% takes the ones it needs as a sub-binary and builds nothing to walk.
-define(O4(B), (B):16, (B + 4):16, (B + 8):16, (B + 12):16).
-define(O16(B), ?O4(B), ?O4(B + 16), ?O4(B + 32), ?O4(B + 48)).
-define(O64(B), ?O16(B), ?O16(B + 64), ?O16(B + 128), ?O16(B + 192)).
-define(O256(B), ?O64(B), ?O64(B + 256), ?O64(B + 512), ?O64(B + 768)).
-define(O1024(B), ?O256(B), ?O256(B + 1024), ?O256(B + 2048),
        ?O256(B + 3072)).
-define(OFFSETS, <<?O1024(0), ?O1024(4096)>>).
-define(OFFSET_WORDS, 8192).
-define(LONG_READ, 64).

%% 1 MiB per chunk: 16 pages, 131072 atomic words.
-define(CHUNK_BITS, 20).
-define(PAGE_SIZE_SHIFT, 16).      % 64 KiB
-define(CHUNK_BYTES, (1 bsl ?CHUNK_BITS)).
-define(CHUNK_WORDS, (?CHUNK_BYTES div 8)).
-define(PAGES_PER_CHUNK, (?CHUNK_BYTES div ?PAGE_SIZE)).

-record(mem, {
    %% This memory's identity in the holder registry, minted by `wasm_keeper'
    %% before the arrays exist so that reserving the pages and recording who
    %% they belong to are one step. Also what the wait queue is keyed by: it is
    %% created once per memory and copied into every handle on it.
    id        :: wasm_keeper:resource(),
    chunks    :: tuple(),                   % of atomics:atomics_ref()
    pages = 0 :: non_neg_integer(),         % current size in 64 KiB pages
    %% Set only for a memory another instance can observe, which is to say one
    %% that is imported or exported. Growth has to be visible through every
    %% handle, and the handle is an immutable record, so the page count for
    %% those lives in an `atomics' cell instead.
    %%
    %% Private memories keep `undefined' here and read the field above. That
    %% matters: the count is read on *every* access, and an `atomics:get'
    %% measured 6.0 ns against 1.9 ns for a record field.
    pages_ref :: undefined | atomics:atomics_ref(),
    %% Companion to `pages_ref'. Chunks are `atomics' arrays and so are already
    %% shared by reference; it is the *tuple* holding them that is per-record,
    %% so a holder that has not grown does not know about a chunk another
    %% holder added. This cell publishes the current tuple.
    chunks_ref :: undefined | reference(),
    max       :: undefined | non_neg_integer(),
    %% Declared `shared' by the module, which is the threads proposal's sense:
    %% more than one agent may reach it, so `memory.atomic.wait' is allowed.
    %% Distinct from `pages_ref', which marks a memory another *instance* can
    %% observe growing and is set for anything imported or exported.
    shared = false :: boolean(),
    %% The index type this memory is addressed by. It is not used on the access
    %% path (the width is resolved into each instruction when the IR is built),
    %% only when an importer checks that the memory it was handed matches what
    %% it declared.
    index_type = i32 :: i32 | i64,
    %% log2 of this memory's chunk size. Sized to the memory rather than fixed
    %% globally: a fixed 1 MiB chunk made a module declaring one 64 KiB page
    %% cost 1 MiB, a 16x over-allocation that dominated the per-instance
    %% footprint (1080 KB against 11 KB of process). Address decoding is still
    %% a shift and a mask, just against this value instead of a constant.
    shift     :: pos_integer(),
    %% The holder token this *handle* may remove, and the only thing `free/1'
    %% acting on it can do.
    %%
    %% `none' for a memory an instance created or imported: the instance holds
    %% the token, and `free/1' on a handle obtained through `wasm:extern/2'
    %% must not release memory that instance is still using. A standalone
    %% memory holds a `{process, Pid}' token, which its creator's exit also
    %% removes. A standalone *thread-shared* memory holds a `manual' token,
    %% which nothing but `free/1' removes: it exists to be used by agents other
    %% than the one that made it, so its creator exiting must not take it away.
    token     :: wasm_keeper:token() | none,
    %% **The image region**, for a memory restored from an image. Every field
    %% below is set once, when the memory is made, and never changes in any
    %% handle; only what the arrays hold changes. That is what keeps a handle
    %% taken before a write correct after it.
    %%
    %% `img_bytes' is the region's size: every address below it resolves
    %% through `tab', every address at or above it through `chunks' as for
    %% any memory. `0' for a memory with no image, which then has no other of
    %% these fields and costs one comparison per access.
    img_bytes = 0 :: non_neg_integer(),
    %% One immutable binary per 64 KiB page, or `zero' for a page of zeros,
    %% shared by every memory restored from the same image.
    image     :: undefined | tuple(),
    %% One entry per 4 KiB page of the region: 0 while the page is still the
    %% image's, else where its private slot is, set once by
    %% `compare_exchange': the arena chunk in the high bits and the slot within
    %% it in the low sixteen, so generated code finds the word with a shift
    %% and a mask. Two more entries follow the pages: the last slot claimed and
    %% the number of arena chunks published.
    tab       :: undefined | atomics:atomics_ref(),
    %% The arena chunks this handle has seen. Chunks are only ever appended,
    %% so a slot past this tuple is found in the published cell.
    arena = {} :: tuple(),
    arena_ref :: undefined | reference(),
    %% **How the bytes are held**, which is what generated code is built for:
    %% a compiled unit reads one kind inline and reaches any other through
    %% `wasm_exec'. `words64' is everything above. A handle of another kind
    %% keeps `pages' and `img_bytes' at 0, so the bounds test in code built
    %% for `words64' fails on it and the access takes the helper.
    kind = words64 :: kind(),
    %% The bytes of a `native' memory: a region `wasm_mem_nif' owns, which
    %% never moves, so every handle on the memory holds the same one for good.
    %% Its size is the region's, published in `pages_ref' as for any memory
    %% another instance can see. `undefined' in a handle of any other kind,
    %% which is what sends code built for `native' to the helper on it: the
    %% library answers `oob' for what is not a region.
    nif :: undefined | wasm_mem_nif:mem()
}).

-doc """
How a memory holds its bytes: `words64`, an `atomics` array of 64-bit words,
unless asked for. `native` is a region the optional memory library owns
(`wasm_mem_nif`), read and written a byte at a time, so that no access makes
a bignum of a word with its high bits set. It is for a memory with 32-bit
addresses that one agent writes at a time, and cannot be made where the
library is not built.
""".
-type kind() :: words64 | native.

-opaque mem() :: #mem{}.
-export_type([mem/0]).

%%% ------------------------------------------------------------ lifecycle ---

-doc """
A standalone memory, held by the calling process.

Observable, because a standalone memory exists to be handed to instances: two
of them importing it must see each other grow it, and a handle is an immutable
record that cannot learn a new size on its own. Only a memory an instance
defined and neither imports nor exports keeps its size in the handle, which is
the case the fast path was measured for.
""".
-spec new(non_neg_integer() | #limits{}) -> {ok, mem()} | {error, term()}.
new(Pages) when is_integer(Pages) -> new(#limits{min = Pages});
new(#limits{} = Limits) -> create(Limits, #{observable => true}).

-spec new(non_neg_integer(), undefined | non_neg_integer()) ->
          {ok, mem()} | {error, term()}.
new(Pages, Max) -> new(#limits{min = Pages, max = Max}).

-doc """
As `new/2`, with options. `kind` says how the bytes are held (`kind/0`).
""".
-spec new(non_neg_integer(), undefined | non_neg_integer(), #{kind => kind()}) ->
          {ok, mem()} | {error, term()}.
new(Pages, Max, Opts) when is_map(Opts) ->
    create(#limits{min = Pages, max = Max},
           (maps:with([kind], Opts))#{observable => true}).

-doc """
A memory whose size is visible to other instances.

Used for a memory that is imported or exported: growing it through one handle
has to be seen through all of them, and the handle is an immutable record.
""".
-spec new_shared(#limits{}) -> {ok, mem()} | {error, term()}.
new_shared(Limits) -> create(Limits, #{observable => true}).

%% A thread-shared memory is grown by whichever agent gets there first and the
%% proposal makes that visible to all of them, so its size can never live in
%% one agent's handle.
observable(#{observable := true}, _Shared) -> true;
observable(_Opts, Shared) -> Shared.

-doc """
Create a memory, saying who holds it and whether its size is observable.

`observable` is the linking sense: another instance can see this memory grow, so
its size and chunk tuple are published rather than kept in the handle. `holder`
is a `{Token, Owner}` pair naming the registry entry to create and the process
whose death removes it; leave it out and the memory belongs to the calling
process, or to nobody at all if it is thread-shared.
""".
-spec create(#limits{}, map()) -> {ok, mem()} | {error, term()}.
create(#limits{min = Min, shared = Shared} = Limits, Opts) ->
    Image = image_opt(Opts),
    Pages = case Image of
                undefined -> Min;
                _ -> max(Min, tuple_size(Image))
            end,
    case kind_opt(Opts, Shared) of
        {error, _} = E -> E;
        native -> create_native(Limits, Opts, Pages, Image);
        words64 -> create(Limits, Opts, Pages, Image)
    end.

%% A kind other than `words64' is for a memory one agent writes at a time: a
%% 64-bit atomic operation needs one word.
kind_opt(Opts, Shared) ->
    case maps:get(kind, Opts, words64) of
        words64 -> words64;
        Kind ->
            case lists:member(Kind, kinds()) of
                false -> {error, {memory_kind, Kind}};
                true when Shared -> {error, {memory_kind, Kind, shared}};
                true ->
                    case wasm_mem_nif:available() of
                        true -> native;
                        false -> {error, {memory_kind, native, unavailable}}
                    end
            end
    end.

%% A memory whose bytes the memory library holds. The whole range the memory
%% may grow to is reserved now, and costs nothing until it is written. The
%% region is made before the reservation, as the cells of any memory are, so
%% the registry row names it from the start: the keeper is what publishes its
%% growth and what retires it. A reservation the keeper refuses leaves a
%% region nothing names and nothing wrote, unmapped when it is collected.
%%
%% Made from an image, it is a copy: the image's pages are written into the
%% region once it is reserved, and the memory holds no claim on them, so it is
%% charged every page as any native memory is. An image the keeper no longer
%% holds is refused as it is for the default kind, before anything is made.
create_native(#limits{index_type = i64}, _Opts, _Pages, _Image) ->
    {error, {memory_kind, native, memory64}};
create_native(#limits{max = Max, index_type = IdxType}, Opts, Pages, Image) ->
    case image_live(Opts) of
        false ->
            {error, gone};
        true ->
            {Token, Owner} = maps:get(holder, Opts, default_holder(false)),
            Held = case maps:is_key(holder, Opts) of
                       true -> none;
                       false -> Token
                   end,
            Declared = case Max of undefined -> ?MAX_PAGES_32; _ -> Max end,
            Reserve = max(Pages, min(Declared, ?MAX_PAGES_32)),
            case wasm_mem_nif:new(Pages * ?PAGE_SIZE, Reserve * ?PAGE_SIZE) of
                {error, Why} ->
                    {error, {memory_kind, native, Why}};
                {ok, Nif} ->
                    PagesRef = atomics:new(1, [{signed, false}]),
                    ok = atomics:put(PagesRef, 1, Pages),
                    Meta = {memory, {native, Nif}, PagesRef, undefined,
                            undefined, {0, 1}},
                    case wasm_keeper:reserve(Pages, Meta, Token, Owner) of
                        {error, Why} ->
                            {error, page_error(Why)};
                        {ok, Res} ->
                            M = #mem{id = Res, chunks = {}, max = Max,
                                     index_type = IdxType,
                                     shift = ?PAGE_SIZE_SHIFT, token = Held,
                                     pages_ref = PagesRef, kind = native,
                                     nif = Nif},
                            copied(M, Res, Token, Image)
                    end
            end
    end.

%% The image's record, when there is one, is what says it may still be read:
%% the default kind's reservation asks the keeper the same question.
image_live(#{image := Image} = Opts) when Image =/= undefined ->
    case maps:get(image_res, Opts, undefined) of
        undefined -> true;
        Res -> wasm_keeper:image_live(Res)
    end;
image_live(_Opts) ->
    true.

%% The reservation is already recorded, and the caller may well catch what a
%% failed write raises, so it is given back here rather than left to the
%% holder's death.
copied(M, _Res, _Token, undefined) ->
    {ok, M};
copied(#mem{nif = Nif} = M, Res, Token, Image) ->
    try copy_image(Nif, Image) of
        ok -> {ok, M}
    catch
        Class:Reason:Stack ->
            ok = wasm_keeper:release(Res, Token),
            erlang:raise(Class, Reason, Stack)
    end.

%% Only the 4 KiB slots that hold something are written, each run of them in
%% one write of at most a page, which the library makes where it is called.
%% The region is zero until written, so a slot of zeros costs neither a write
%% nor, until the guest writes it, any memory: for CPython that leaves about
%% nine pages in ten of its image untouched.
copy_image(Nif, Image) ->
    copy_pages(Nif, Image, 1, tuple_size(Image)).

copy_pages(_Nif, _Image, P, N) when P > N ->
    ok;
copy_pages(Nif, Image, P, N) ->
    ok = case element(P, Image) of
             zero -> ok;
             Page -> copy_slots(Nif, (P - 1) * ?PAGE_SIZE, Page, 0, none)
         end,
    copy_pages(Nif, Image, P + 1, N).

%% `From' is the first slot of the run being gathered, or `none'.
copy_slots(Nif, At, Page, ?PAGE_SIZE div ?SLOT_BYTES = End, From) ->
    write_run(Nif, At, Page, From, End);
copy_slots(Nif, At, Page, S, From) ->
    case binary:part(Page, S * ?SLOT_BYTES, ?SLOT_BYTES) =:= ?ZERO_SLOT of
        true ->
            ok = write_run(Nif, At, Page, From, S),
            copy_slots(Nif, At, Page, S + 1, none);
        false when From =:= none ->
            copy_slots(Nif, At, Page, S + 1, S);
        false ->
            copy_slots(Nif, At, Page, S + 1, From)
    end.

write_run(_Nif, _At, _Page, none, _To) ->
    ok;
write_run(Nif, At, Page, From, To) ->
    Off = From * ?SLOT_BYTES,
    ok = wasm_mem_nif:write(Nif, At + Off,
                            binary:part(Page, Off, (To - From) * ?SLOT_BYTES)).

image_opt(Opts) -> maps:get(image, Opts, undefined).

create(#limits{max = Max, index_type = IdxType, shared = Shared}, Opts, Pages,
       Image) ->
    {Token, Owner} = maps:get(holder, Opts, default_holder(Shared)),
    %% A caller that named the holder holds it. The handle then carries no
    %% removable token, so `free/1' on a handle taken out with `wasm:extern/2'
    %% cannot release a memory the instance is still running on.
    Held = case maps:is_key(holder, Opts) of true -> none; false -> Token end,
    %% Both cells are made before the reservation, so the registry row can name
    %% them from the start: a memory whose pages were charged but whose
    %% published cell nothing knew about would leak that cell for good.
    {CRef, PagesRef} =
        case observable(Opts, Shared) of
            true -> {make_ref(), atomics:new(1, [{signed, false}])};
            false -> {undefined, undefined}
        end,
    Img = case Image of undefined -> 0; _ -> tuple_size(Image) end,
    Shift = case Img of
                0 -> chunk_shift(Pages, Max);
                _ -> image_shift(Img)
            end,
    %% The arena's cell, like the others, exists before the row that names it,
    %% so the keeper's reclaim is what forgets it whatever happens next.
    ARef = case Img of
               0 -> undefined;
               _ -> R = make_ref(), ok = wasm_engine:cell_put(R, {}), R
           end,
    Meta = {memory, CRef, PagesRef, ARef, maps:get(image_res, Opts, undefined),
            {Img, (1 bsl Shift) div ?PAGE_SIZE}},
    case wasm_keeper:reserve(Pages, Meta, Token, Owner) of
        {error, Why} ->
            ARef =:= undefined orelse wasm_engine:cell_forget(ARef),
            {error, page_error(Why)};
        {ok, Res} ->
            try
                NChunks = chunks_for(Pages, Shift),
                Mapped = chunks_for(Img, Shift),
                Chunks = list_to_tuple(
                           lists:duplicate(Mapped, image)
                           ++ [new_chunk(Shift)
                               || _ <- lists:seq(1, NChunks - Mapped)]),
                PagesRef =:= undefined orelse atomics:put(PagesRef, 1, Pages),
                CRef =:= undefined orelse wasm_engine:cell_put(CRef, Chunks),
                M = #mem{id = Res, chunks = Chunks, pages = Pages, max = Max,
                         index_type = IdxType, shift = Shift, token = Held,
                         pages_ref = PagesRef, chunks_ref = CRef,
                         shared = Shared},
                {ok, with_image(M, Image, Img, ARef)}
            catch
                %% The reservation is already recorded, and the caller may well
                %% catch what running out of `atomics' arrays throws. Dying is
                %% handled by the keeper's monitor; surviving is not.
                Class:Reason:Stack ->
                    ok = wasm_keeper:release(Res, Token),
                    erlang:raise(Class, Reason, Stack)
            end
    end.

%% The image region, laid over a memory whose chunk tuple already holds a
%% placeholder for every chunk the image covers. No page is copied here: a
%% restore costs the table, whatever the image's size.
with_image(M, _Image, 0, _ARef) ->
    M;
with_image(M, Image, Img, ARef) ->
    M#mem{img_bytes = Img * ?PAGE_SIZE, image = Image,
          tab = atomics:new(Img * 16 + 2, [{signed, false}]),
          arena = {}, arena_ref = ARef}.

%% The largest chunk, up to 1 MiB, that the image's size is a multiple of, so
%% the region ends exactly on a chunk boundary and growth appends whole chunks
%% after it.
image_shift(Img) ->
    image_shift(Img * ?PAGE_SIZE, ?CHUNK_BITS).

image_shift(Bytes, Shift) when Bytes band ((1 bsl Shift) - 1) =:= 0 -> Shift;
image_shift(Bytes, Shift) -> image_shift(Bytes, Shift - 1).

%% A thread-shared memory is made to be handed to other agents, so it is held
%% manually and released only by `free/1'. Anything else belongs to whoever
%% made it.
default_holder(true) -> {manual, none};
default_holder(false) -> {{process, self()}, self()}.

page_error(gone) -> gone;
page_error(limit) -> page_limit;
page_error(instance_limit) -> instance_limit;
%% The keeper is supervised and restarted, so this is a resource refusal for as
%% long as that takes rather than a fault. `memory.grow' has to see a value it
%% can turn into -1 either way.
page_error(keeper_unavailable) -> page_limit.

-doc """
The shift of a memory of `Pages` pages that may grow to `Max`, when it is one
chunk, and `undefined` when it is not.

A memory that can never grow, because its maximum is its size, is one chunk
when that size is a power of two above 1 MiB and at most 4 GiB. Nothing is
ever appended to it, so the reason for chunks does not apply. Compiled code
then covers the whole memory with one translation cache entry: `wasm_jit`
asks this of memory 0's declared type, and generated code uses the answer
when the memory it finds has that shift (`wasm_core`, `tag_bindings/4`).

The answer is above 20, and no chunk of any other memory is: `chunk_shift/1`
clamps at 1 MiB. So a shift above 20 means one chunk of exactly the memory's
size that nothing will ever append to, which is what generated code relies on.
""".
-spec single_chunk_shift(non_neg_integer(), undefined | non_neg_integer()) ->
          undefined | 21..32.
single_chunk_shift(Pages, Pages) when Pages > ?PAGES_PER_CHUNK,
                                      Pages =< ?MAX_PAGES_32,
                                      Pages band (Pages - 1) =:= 0 ->
    round_up_shift(?PAGE_SIZE_SHIFT, Pages * ?PAGE_SIZE);
single_chunk_shift(_Pages, _Max) ->
    undefined.

chunk_shift(Pages, Max) ->
    case single_chunk_shift(Pages, Max) of
        undefined -> chunk_shift(Pages);
        Shift -> Shift
    end.

%% Otherwise chunk size is the memory's initial size, clamped to between one
%% page and 1 MiB and rounded up to a power of two so decoding stays a shift.
%%
%% Small memories stop paying for large ones, and large memories keep a chunk
%% big enough that growth does not build an unreasonably long chunk tuple.
chunk_shift(Pages) ->
    Bytes = erlang:max(Pages * ?PAGE_SIZE, ?PAGE_SIZE),
    Clamped = erlang:min(Bytes, ?CHUNK_BYTES),
    round_up_shift(?PAGE_SIZE_SHIFT, Clamped).

round_up_shift(Shift, Target) when (1 bsl Shift) >= Target -> Shift;
round_up_shift(Shift, Target) -> round_up_shift(Shift + 1, Target).

%% `atomics' arrays start zeroed, which is exactly the specified initial state
%% of linear memory.
new_chunk(Shift) -> atomics:new((1 bsl Shift) div 8, [{signed, false}]).

chunks_for(0, _Shift) -> 0;
chunks_for(Pages, Shift) ->
    ChunkBytes = 1 bsl Shift,
    ((Pages * ?PAGE_SIZE) + ChunkBytes - 1) div ChunkBytes.

-doc """
Release this handle's claim on the memory.

Idempotent, and safe to call on a handle that holds no claim: a memory an
instance created or imported is released by destroying that instance, so
`free/1` on a handle you got from `wasm:extern/2` does nothing rather than
pulling the memory out from under it.

The pages that go back are the size the memory is *now*, taken from the
registry, not the size this handle was made at. A grown memory used to return
only its original pages and leave the rest charged for the life of the node.
""".
-spec free(mem()) -> ok.
free(#mem{token = none}) -> ok;
free(#mem{id = Res, token = Token}) -> wasm_keeper:release(Res, Token).

-doc """
Add a holder to this memory, for an instance importing it.

`{error, gone}` means the last holder released it first, which has to be a link
failure rather than a memory the importer goes on to use.
""".
-spec acquire(mem(), wasm_keeper:token(), pid() | none) ->
          ok | {error, gone | instance_limit | keeper_unavailable}.
acquire(#mem{id = Res}, Token, Owner) -> wasm_keeper:acquire(Res, Token, Owner).

-doc "Remove a named holder, whatever this handle's own token is.".
-spec release(mem(), wasm_keeper:token()) -> ok.
release(#mem{id = Res}, Token) -> wasm_keeper:release(Res, Token).

-doc "This memory's registry identity.".
-spec resource(mem()) -> wasm_keeper:resource().
resource(#mem{id = Res}) -> Res.

%% Inlined: this is read on every access, and the private clause has to stay a
%% record match rather than becoming a call.
-compile({inline, [size_pages/1, chunk/2, mask/1, mask_bits/1,
                   word/2, put_word/3, check_bounds/3, read/3, write/4,
                   prepare/3]}).

-spec size_pages(mem()) -> non_neg_integer().
size_pages(#mem{pages_ref = undefined, pages = P}) -> P;
size_pages(#mem{pages_ref = Ref}) -> atomics:get(Ref, 1).

-spec size_bytes(mem()) -> non_neg_integer().
size_bytes(M) -> size_pages(M) * ?PAGE_SIZE.

-doc """
Whether a term is a memory handle.

Needed because an embedder hands over bare terms: a module importing a memory
may be given a table, a function or a number, and that has to come back as a
link error rather than as a `function_clause` from inside the runtime.
""".
-spec is_mem(term()) -> boolean().
is_mem(#mem{}) -> true;
is_mem(_) -> false.

-doc "How this memory holds its bytes.".
-spec kind(mem()) -> kind().
kind(#mem{kind = Kind}) -> Kind.

-doc "Every kind a memory can be, the default first.".
-spec kinds() -> [kind()].
kinds() -> [words64, native].

-spec limits(mem()) -> #limits{}.
limits(#mem{max = M, index_type = T, shared = Shared} = Mem) ->
    #limits{min = size_pages(Mem), max = M, index_type = T, shared = Shared}.

%%% ----------------------------------------------------------------- grow ---

-doc """
Grow by `Delta` pages, returning the previous size.

Returns `{error, _}` rather than trapping: `memory.grow` is specified to
push -1 on failure, so refusal is a value the module observes, not a fault.

Growth is serialised per memory, in two stages. The keeper validates the
request against the *authoritative* size, reserves the budget and hands out the
right to grow; the caller allocates the chunks, which is the expensive half and
so must not happen inside the serialised callback; the keeper then publishes
the chunk tuple and the new size together. A `native` memory goes through the
same two stages: the caller maps the pages and the keeper publishes the size.

Two agents growing one shared memory used to each build a tuple from its own
view and publish both cells independently, so one could publish a size backed
by the other's shorter tuple. A single compare-and-exchange cannot fix that,
because there are two cells to move.
""".
-spec grow(mem(), non_neg_integer()) ->
          {ok, non_neg_integer(), mem()} | {error, term()}.
grow(#mem{id = Res, max = Max, index_type = IdxType} = M, Delta) ->
    %% The address space a 64-bit memory may occupy is far larger, though in
    %% practice the node-wide page budget refuses long before either ceiling.
    Space = case IdxType of i32 -> ?MAX_PAGES_32; i64 -> ?MAX_PAGES_64 end,
    Declared = case Max of undefined -> Space; _ -> Max end,
    Ceiling = erlang:min(Declared, Space),
    OpId = make_ref(),
    case keeper(fun() -> wasm_keeper:grow_begin(Res, OpId, Delta, Ceiling) end) of
        {error, exceeds_max} when Declared >= Space ->
            {error, exceeds_address_space};
        {error, Why} ->
            {error, grow_error(Why)};
        {done, _Lost} ->
            %% Settled before this process heard of it: the keeper took the
            %% growth back. A refused `memory.grow' is a legal -1.
            ok = wasm_keeper:ack(Res, OpId),
            {error, grow_error(gone)};
        {ok, Pages} when M#mem.kind =:= words64 ->
            New = Pages + Delta,
            try extend(M, Pages, New) of
                Chunks ->
                    Committed = keeper(fun() ->
                                           wasm_keeper:grow_commit(Res, OpId,
                                                                   Chunks)
                                       end),
                    ok = wasm_keeper:ack(Res, OpId),
                    case Committed of
                        {ok, Pages} ->
                            {ok, Pages, M#mem{chunks = Chunks, pages = New}};
                        %% A keeper restart found this growth's grower looking
                        %% dead, or found no such growth, and gave it back. The
                        %% extension is dropped with the record that would have
                        %% carried it.
                        _ ->
                            {error, grow_error(gone)}
                    end
            catch
                %% Dying here is handled by the keeper's monitor. Surviving a
                %% failure is not, so the growth has to be given back or every
                %% later grower on this memory queues behind one that ended.
                Class:Reason:Stack ->
                    ok = keeper(fun() -> wasm_keeper:grow_abort(Res, OpId) end),
                    ok = wasm_keeper:ack(Res, OpId),
                    erlang:raise(Class, Reason, Stack)
            end;
        {ok, Pages} when M#mem.kind =:= native ->
            grow_native(M, OpId, Pages, Pages + Delta)
    end.

%% The grower's half of a `native' growth: the pages are mapped here, which is
%% the system call, and the keeper makes them reachable when it commits. The
%% handle does not change: the region does not move and its size is published.
%% A growth the keeper gave back leaves pages mapped past the size, and they
%% go back unless a later growth already counts on them.
grow_native(#mem{id = Res, nif = Nif} = M, OpId, Pages, New) ->
    GiveBack = fun() ->
                       ok = keeper(fun() -> wasm_keeper:grow_abort(Res, OpId) end),
                       ok = wasm_keeper:ack(Res, OpId)
               end,
    Staged = try wasm_mem_nif:grow_stage(Nif, New * ?PAGE_SIZE)
             catch
                 Class:Reason:Stack ->
                     GiveBack(),
                     erlang:raise(Class, Reason, Stack)
             end,
    case Staged of
        {ok, Ticket} ->
            %% From here pages are mapped that only a commit makes reachable.
            %% Surviving a failure before the keeper's answer is read gives
            %% them back with the growth, as a refused commit does: a `try'
            %% does not cover its own `of', so the commit is inside this one.
            try
                Committed = keeper(fun() ->
                                       wasm_keeper:grow_commit(Res, OpId, {})
                                   end),
                ok = wasm_keeper:ack(Res, OpId),
                Committed
            of
                {ok, Pages} ->
                    {ok, Pages, M};
                _ ->
                    ok = wasm_mem_nif:grow_unstage(Nif, Ticket),
                    {error, grow_error(gone)}
            catch
                Class1:Reason1:Stack1 ->
                    %% Pages a commit published are not unstaged: the region
                    %% refuses, and they stay with the size that counts them.
                    _ = wasm_mem_nif:grow_unstage(Nif, Ticket),
                    GiveBack(),
                    erlang:raise(Class1, Reason1, Stack1)
            end;
        Refused ->
            GiveBack(),
            {error, stage_error(Refused)}
    end.

%% The host gave less address space than the maximum asks for, the memory was
%% released under the grower, or the host has no pages left. Each is a refusal
%% `memory.grow' reports as -1.
stage_error(oob) -> exceeds_address_space;
stage_error(gone) -> gone;
stage_error({error, Why}) -> Why.

%% A keeper transaction, asked again with the same operation id until a keeper
%% answers. There is no giving up: only the keeper knows whether the operation
%% was committed or undone, and answering anything without it would be a
%% guess. A caller that has to stop is stopped from outside, and the keeper
%% settles what it leaves.
keeper(F) ->
    case F() of
        {error, keeper_unavailable} ->
            receive after 10 -> keeper(F) end;
        R ->
            R
    end.

grow_error(limit) -> page_limit;
%% Refused because a holder would pass its own ceiling, which `memory.grow'
%% turns into -1 exactly as it does a node budget refusal.
grow_error(instance_limit) -> instance_limit;
grow_error(Why) -> Why.

%% Built against the published tuple rather than this handle's, because the
%% size the keeper just authorised may include chunks another holder added.
extend(#mem{shift = Shift} = M, _Pages, New) ->
    Current = current_chunks(M),
    Have = tuple_size(Current),
    Need = chunks_for(New, Shift),
    Extra = [new_chunk(Shift) || _ <- lists:seq(1, erlang:max(0, Need - Have))],
    list_to_tuple(tuple_to_list(Current) ++ Extra).

current_chunks(#mem{chunks_ref = undefined, chunks = Chunks}) -> Chunks;
current_chunks(#mem{chunks_ref = Ref}) -> wasm_engine:cell_get(Ref).

%%% ------------------------------------------------------- loads and stores ---

-doc """
Load `Nbytes` at `Addr` as an unsigned little-endian integer.

Bounds are checked against the whole access, and the addition is done in
Erlang's arbitrary-precision integers, so an offset near 2^32 cannot wrap
around into a valid address the way it would in C.
""".
-spec load(mem(), non_neg_integer(), 1..8) -> non_neg_integer().
load(M, Addr, Nbytes) ->
    Pages = size_pages(M),
    check_bounds(Addr, Nbytes, Pages),
    read(M, Addr, Nbytes).

-doc """
Whether a write of `Nbytes` at `Addr` would be in bounds, as a value.

For a caller that has to make the specification's bounds decision without
performing the write. `wasm_instance` uses it to keep an active data segment's
instantiation-time trap when a restore is about to overwrite whatever the
segment would have written.
""".
-spec fits(mem(), non_neg_integer(), non_neg_integer()) -> boolean().
fits(M, Addr, Nbytes) ->
    Addr >= 0 andalso Addr + Nbytes =< size_pages(M) * ?PAGE_SIZE.

-spec store(mem(), non_neg_integer(), 1..8, integer()) -> ok.
store(#mem{kind = words64} = M, Addr, Nbytes, Value) ->
    Pages = size_pages(M),
    check_bounds(Addr, Nbytes, Pages),
    write(M, Addr, Nbytes, Value band mask(Nbytes));
store(#mem{kind = native, nif = Nif} = M, Addr, Nbytes, Value) ->
    check_bounds(Addr, Nbytes, size_pages(M)),
    native_write(Nif, Addr, Nbytes, for_region(Value, Nbytes)).

-doc """
Atomic access.

An atomic load or store is naturally aligned, which validation enforces
exactly, so it never straddles two of the 64-bit words the memory is made of.
That makes a load one `atomics:get` and an aligned eight-byte store one
`atomics:put`.

Anything narrower is a *part* of a word, so writing it means reading the word,
replacing a field and writing it back. That is three operations and another
process can write the same word between them, so it goes through
`atomics:compare_exchange` and retries. A read-modify-write is the same loop
with the arithmetic inside it, which is what makes `i32.atomic.rmw.add` a
single indivisible step rather than a load and a store that usually work.
""".
-spec atomic_load(mem(), non_neg_integer(), 1..8) -> non_neg_integer().
atomic_load(#mem{kind = words64} = M, Addr, Nbytes) ->
    check_atomic(M, Addr, Nbytes),
    read(M, Addr, Nbytes);
atomic_load(#mem{kind = native, nif = Nif} = M, Addr, Nbytes) ->
    check_atomic(M, Addr, Nbytes),
    native_atomic(wasm_mem_nif:aload(Nif, Addr, Nbytes), Nif, Addr, Nbytes).

-spec atomic_store(mem(), non_neg_integer(), 1..8, integer()) -> ok.
atomic_store(#mem{kind = words64} = M, Addr, 8, Value) when Addr band 7 =:= 0 ->
    check_atomic(M, Addr, 8),
    put_word(M, Addr, Value);
atomic_store(#mem{kind = words64} = M, Addr, Nbytes, Value) ->
    check_atomic(M, Addr, Nbytes),
    _ = update_word(M, Addr, Nbytes, fun(_Old) -> Value band mask(Nbytes) end),
    ok;
atomic_store(#mem{kind = native, nif = Nif} = M, Addr, Nbytes, Value) ->
    check_atomic(M, Addr, Nbytes),
    native_atomic(wasm_mem_nif:astore(Nif, Addr, Nbytes,
                                      for_region(Value, Nbytes)),
                  Nif, Addr, Nbytes).

-doc "Apply `Fun` to the value at `Addr` indivisibly, answering the old value.".
-spec atomic_rmw(mem(), non_neg_integer(), 1..8, atom(), integer()) ->
          non_neg_integer().
atomic_rmw(#mem{kind = words64} = M, Addr, Nbytes, Op, Operand) ->
    check_atomic(M, Addr, Nbytes),
    update_word(M, Addr, Nbytes,
                fun(Old) -> rmw_apply(Op, Old, Operand, Nbytes) end);
atomic_rmw(#mem{kind = native, nif = Nif} = M, Addr, Nbytes, Op, Operand) ->
    check_atomic(M, Addr, Nbytes),
    native_atomic(wasm_mem_nif:rmw(Nif, Addr, Nbytes, Op,
                                   for_region(Operand, Nbytes)),
                  Nif, Addr, Nbytes).

-doc """
Replace the value at `Addr` only if it is `Expected`, answering what was there.

The answer is the old value either way, so a caller compares it with what it
expected to find out whether the exchange happened. That is the specified
interface, and it is why this cannot be built from a load and a store.
""".
-spec atomic_cmpxchg(mem(), non_neg_integer(), 1..8, integer(), integer()) ->
          non_neg_integer().
atomic_cmpxchg(#mem{kind = words64} = M, Addr, Nbytes, Expected, Replacement) ->
    check_atomic(M, Addr, Nbytes),
    Want = Expected band mask(Nbytes),
    update_word(M, Addr, Nbytes,
                fun(Old) when Old =:= Want -> Replacement band mask(Nbytes);
                   (Old) -> Old
                end);
atomic_cmpxchg(#mem{kind = native, nif = Nif} = M, Addr, Nbytes, Expected,
               Replacement) ->
    check_atomic(M, Addr, Nbytes),
    native_atomic(wasm_mem_nif:cmpxchg(Nif, Addr, Nbytes,
                                       for_region(Expected, Nbytes),
                                       for_region(Replacement, Nbytes)),
                  Nif, Addr, Nbytes).

rmw_apply(add, Old, X, N) -> (Old + X) band mask(N);
rmw_apply(sub, Old, X, N) -> (Old - X) band mask(N);
rmw_apply('and', Old, X, N) -> (Old band X) band mask(N);
rmw_apply('or', Old, X, N) -> (Old bor X) band mask(N);
rmw_apply('xor', Old, X, N) -> (Old bxor X) band mask(N);
rmw_apply(xchg, _Old, X, N) -> X band mask(N).

%% Replace one field of a word, retrying until no other writer intervened.
%% Answers the field's previous value.
update_word(M, Addr, Nbytes, Fun) ->
    Base = Addr band (bnot 7),
    Shift = (Addr band 7) * 8,
    Mask = mask(Nbytes) bsl Shift,
    cas_loop(M, Base, Shift, Mask, Nbytes, Fun).

cas_loop(M, Base, Shift, Mask, Nbytes, Fun) ->
    Word = word(M, Base),
    Old = (Word bsr Shift) band mask(Nbytes),
    New = Fun(Old),
    Updated = (Word band (bnot Mask)) bor ((New band mask(Nbytes)) bsl Shift),
    case Updated =:= Word of
        %% Nothing to write. Skipping the exchange is not just an optimisation:
        %% a `cmpxchg' that did not match must not count as a write.
        true -> Old;
        false ->
            case cas_word(M, Base, Word, Updated) of
                ok -> Old;
                _Changed -> cas_loop(M, Base, Shift, Mask, Nbytes, Fun)
            end
    end.

cas_word(#mem{img_bytes = IB} = M, Addr, Expected, Desired) when Addr < IB ->
    {C, I} = slot_word(M, ensure_private(M, Addr bsr ?SLOT_SHIFT), Addr),
    atomics:compare_exchange(C, I, Expected, Desired band 16#FFFFFFFFFFFFFFFF);
cas_word(#mem{shift = Shift} = M, Addr, Expected, Desired) ->
    Chunk = wchunk(M, Addr bsr Shift),
    Ix = ((Addr band ((1 bsl Shift) - 1)) bsr 3) + 1,
    atomics:compare_exchange(Chunk, Ix, Expected,
                             Desired band 16#FFFFFFFFFFFFFFFF).

%% Atomic accesses are bounds-checked like any other, and additionally must be
%% naturally aligned. Validation rejects a mis-declared alignment, but the
%% *address* is a run-time value, so an unaligned one traps here.
check_atomic(M, Addr, Nbytes) ->
    check_bounds(Addr, Nbytes, size_pages(M)),
    case Addr band (Nbytes - 1) of
        0 -> ok;
        _ -> wasm_error:trap(unaligned_atomic,
                             #{addr => Addr, size => Nbytes})
    end.

-doc """
A stable identity for this memory, for keying the wait queue.

Two handles on the same shared memory must agree, and a private memory must not
collide with anyone. The registry identity is both: minted once per memory and
copied into every handle on it.
""".
-spec id(mem()) -> term().
id(#mem{id = Id}) -> Id.

-doc "Whether this memory was declared shared, which `wait` requires.".
-spec is_shared(mem()) -> boolean().
is_shared(#mem{shared = S}) -> S.

%% One value in a region, unsigned, the caller having checked the bounds
%% against the size it read. The region checks again against its own, which a
%% release can have brought to nothing since: that is the same trap.
native_read(Nif, Addr, Nbytes) ->
    R = case Nbytes of
            1 -> wasm_mem_nif:ld8(Nif, Addr);
            2 -> wasm_mem_nif:ld16(Nif, Addr);
            4 -> wasm_mem_nif:ld32(Nif, Addr);
            8 -> wasm_mem_nif:ld64(Nif, Addr);
            _ ->
                case wasm_mem_nif:read(Nif, Addr, Nbytes) of
                    Bin when is_binary(Bin) -> binary:decode_unsigned(Bin, little);
                    Other -> Other
                end
        end,
    case is_integer(R) of
        true -> R;
        false -> native_gone(Nif, Addr, Nbytes)
    end.

native_write(Nif, Addr, Nbytes, Value) ->
    R = case Nbytes of
            1 -> wasm_mem_nif:st8(Nif, Addr, Value);
            2 -> wasm_mem_nif:st16(Nif, Addr, Value);
            4 -> wasm_mem_nif:st32(Nif, Addr, Value);
            8 -> wasm_mem_nif:st64(Nif, Addr, Value);
            _ -> wasm_mem_nif:write(Nif, Addr, <<Value:(Nbytes * 8)/little>>)
        end,
    case R of
        ok -> ok;
        _ -> native_gone(Nif, Addr, Nbytes)
    end.

%% A value as the region is handed it. The region cuts what it stores to the
%% width itself, so a value that is an immediate, which every value a guest
%% stores but a large i64 is, goes as it is: masking it first was a shift, a
%% subtraction and a `band', on bignums at eight bytes. Anything else is cut
%% here, as the other kind cuts it, because the region takes no integer past
%% 64 bits.
for_region(Value, _Nbytes)
  when Value >= -16#800000000000000, Value < 16#800000000000000 ->
    Value;
for_region(Value, Nbytes) ->
    Value band mask(Nbytes).

native_gone(Nif, Addr, Nbytes) ->
    wasm_error:trap(out_of_bounds_memory_access,
                    #{addr => Addr, size => Nbytes,
                      limit => wasm_mem_nif:size(Nif)}).

%% What an atomic operation on a region answered, the caller having checked
%% bounds and alignment (`check_atomic/3'). The region's own word on either
%% is the same trap.
native_atomic(ok, _Nif, _Addr, _Nbytes) -> ok;
native_atomic(V, _Nif, _Addr, _Nbytes) when is_integer(V) -> V;
native_atomic(unaligned, _Nif, Addr, Nbytes) ->
    wasm_error:trap(unaligned_atomic, #{addr => Addr, size => Nbytes});
native_atomic(oob, Nif, Addr, Nbytes) -> native_gone(Nif, Addr, Nbytes).

%% The bulk operations on a region, each after its caller's bounds check. The
%% library moves the bytes in one call, on a dirty scheduler above 64 KiB.
native_bytes(Nif, Addr, Len) ->
    case wasm_mem_nif:read(Nif, Addr, Len) of
        Bin when is_binary(Bin) -> Bin;
        oob -> native_gone(Nif, Addr, Len);
        %% The host has no room for the binary.
        {error, enomem} -> wasm_error:exhaustion(memory_limit, #{bytes => Len})
    end.

native_done(ok, _Nif, _Addr, _Len) -> ok;
native_done(oob, Nif, Addr, Len) -> native_gone(Nif, Addr, Len).

check_bounds(Addr, Nbytes, Pages) ->
    case Addr >= 0 andalso Addr + Nbytes =< Pages * ?PAGE_SIZE of
        true -> ok;
        false -> wasm_error:trap(out_of_bounds_memory_access,
                                 #{addr => Addr, size => Nbytes,
                                   limit => Pages * ?PAGE_SIZE})
    end.

%% An 8-byte access that is 8-byte aligned is a single `atomics:get', the 6 ns
%% case. Everything else assembles from one or two words.
read(#mem{kind = words64} = M, Addr, 8) when Addr band 7 =:= 0 ->
    word(M, Addr);
read(#mem{kind = native, nif = Nif}, Addr, Nbytes) ->
    native_read(Nif, Addr, Nbytes);
read(M, Addr, Nbytes) ->
    Shift = (Addr band 7) * 8,
    Base = Addr band (bnot 7),
    Low = word(M, Base) bsr Shift,
    Bits = Nbytes * 8,
    case Shift + Bits =< 64 of
        true ->
            Low band mask(Nbytes);
        false ->
            %% The access straddles two words; take the remainder from the next.
            High = word(M, Base + 8),
            ((High bsl (64 - Shift)) bor Low) band mask(Nbytes)
    end.

%% Words only: `store/4' hands a region its value itself.
write(M, Addr, 8, Value) when Addr band 7 =:= 0 ->
    put_word(M, Addr, Value);
write(M, Addr, Nbytes, Value) ->
    Shift = (Addr band 7) * 8,
    Base = Addr band (bnot 7),
    Bits = Nbytes * 8,
    case Shift + Bits =< 64 of
        true ->
            Old = word(M, Base),
            Keep = bnot (mask(Nbytes) bsl Shift),
            put_word(M, Base, (Old band Keep) bor (Value bsl Shift));
        false ->
            ok = prepare(M, Base, 16),
            LowBits = 64 - Shift, OldLow = word(M, Base),
            put_word(M, Base,
                     (OldLow band mask_bits(Shift)) bor
                     ((Value band mask_bits(LowBits)) bsl Shift)),
            HighBits = Bits - LowBits, OldHigh = word(M, Base + 8),
            put_word(M, Base + 8,
                     (OldHigh band (bnot mask_bits(HighBits))) bor
                     (Value bsr LowBits))
    end.

fill_run(_C, _I, _W, 0) -> ok;
fill_run(C, I, W, N) ->
    atomics:put(C, I, W),
    fill_run(C, I + 1, W, N - 1).

%% Four words per append rather than one, for a read under 512 bytes
%% (`words/4'). The append is amortised constant time but not free, and
%% reading is `atomics:get` at about 4.7 nanoseconds a word against nearly
%% twice that measured, so the difference was the appending rather than the
%% reading.
collect_run(C, I, N, Acc) when N >= 4 ->
    collect_run(C, I + 4, N - 4,
                <<Acc/binary,
                  (atomics:get(C, I)):64/little,
                  (atomics:get(C, I + 1)):64/little,
                  (atomics:get(C, I + 2)):64/little,
                  (atomics:get(C, I + 3)):64/little>>);
collect_run(_C, _I, 0, Acc) -> Acc;
collect_run(C, I, N, Acc) ->
    collect_run(C, I + 1, N - 1, <<Acc/binary, (atomics:get(C, I)):64/little>>).

%% Address decoding: chunk index, then word index inside the chunk. Both are
%% shifts and masks because the chunk size is a power of two. An address in the
%% image region goes through the page table instead.
word(#mem{img_bytes = IB} = M, Addr) when Addr < IB ->
    image_word(M, Addr);
word(#mem{shift = Shift} = M, Addr) ->
    Chunk = chunk(M, Addr bsr Shift),
    atomics:get(Chunk, ((Addr band ((1 bsl Shift) - 1)) bsr 3) + 1).

put_word(#mem{img_bytes = IB} = M, Addr, Value) when Addr < IB ->
    {C, I} = slot_word(M, ensure_private(M, Addr bsr ?SLOT_SHIFT), Addr),
    atomics:put(C, I, Value band 16#FFFFFFFFFFFFFFFF);
put_word(#mem{shift = Shift} = M, Addr, Value) ->
    Chunk = wchunk(M, Addr bsr Shift),
    atomics:put(Chunk, ((Addr band ((1 bsl Shift) - 1)) bsr 3) + 1,
                Value band 16#FFFFFFFFFFFFFFFF).

%% The fast path is a bounds test against the tuple this holder already has,
%% which is every access to a private memory and every access to a shared one
%% below the size it was last seen at. The slow path is reached only by reading
%% into territory another holder grew, and refreshes from the published tuple.
chunk(#mem{chunks = Chunks}, Idx) when Idx < tuple_size(Chunks) ->
    element(Idx + 1, Chunks);
chunk(#mem{chunks_ref = Ref}, Idx) when Ref =/= undefined ->
    element(Idx + 1, wasm_engine:cell_get(Ref)).

%% The chunk a write is about to change. Every write in this module resolves
%% its chunk here, which is the one place a write can be told apart from a
%% read.
wchunk(M, Idx) ->
    chunk(M, Idx).

-doc """
The all-ones mask for an access of `N` bytes.

Exported because `wasm_core` needs it at *generation* time to build the same
mask into compiled code, and one table of widths is the point: see
`wasm_exec:load_spec/1`, which is read the same way and for the same reason.
""".
-spec mask(pos_integer()) -> non_neg_integer().
mask(1) -> 16#FF;
mask(2) -> 16#FFFF;
mask(4) -> 16#FFFFFFFF;
mask(8) -> 16#FFFFFFFFFFFFFFFF;
mask(N) -> (1 bsl (N * 8)) - 1.

mask_bits(64) -> 16#FFFFFFFFFFFFFFFF;
mask_bits(N) -> (1 bsl N) - 1.

%%% ----------------------------------------------------------- bulk access ---

-doc """
Read a byte range as a binary, for host functions and WASI.

Costs one `atomics:get` for each 64-bit word the range touches, because the
bytes have to be assembled from atomic words. A range that does not start or
end on a word costs a word at each end, not a read per byte. A range of 512
bytes or more is read four words at a time, so it may cost up to three more
words at each end, six at most.
""".
-spec load_bytes(mem(), non_neg_integer(), non_neg_integer()) -> binary().
load_bytes(#mem{kind = words64} = M, Addr, Len) ->
    Pages = size_pages(M),
    check_bounds(Addr, Len, Pages),
    bytes(M, Addr, Len);
load_bytes(#mem{kind = native, nif = Nif} = M, Addr, Len) ->
    check_bounds(Addr, Len, size_pages(M)),
    native_bytes(Nif, Addr, Len).

%% The bytes of a range: the whole words that cover it, read into one binary,
%% and the range cut out of that. A word costs one `atomics:get' however few
%% of its bytes are wanted, so the ends cost a word each rather than a read
%% per byte. The memory's size is a whole number of words, so the words that
%% cover an in-bounds range are in bounds.
bytes(_M, _Addr, 0) ->
    <<>>;
%% Whole words, the common case, first: nothing to cut.
bytes(M, Addr, Len) when Addr band 7 =:= 0, Len band 7 =:= 0 ->
    words(M, Addr, Len bsr 3);
bytes(M, Addr, Len) when (Addr band 7) + Len =< 8 ->
    <<(read(M, Addr, Len)):Len/little-unit:8>>;
bytes(M, Addr, Len) ->
    Lo = Addr band (bnot 7),
    Words = words(M, Lo, (Addr + Len - Lo + 7) bsr 3),
    binary:part(Words, Addr - Lo, Len).

%% `N' whole words from the aligned `Addr', a run at a time: a run never
%% leaves its chunk or, in the image region, its page (`run_words/3'), so
%% its array and index are resolved once for the run.
%%
%% A read of 512 bytes or more builds each run with a binary comprehension
%% (`run_bytes/3'), which every OTP compiles to an append in place into a
%% binary of exactly the run's size, with no term built on the heap for each
%% step (`private_append', in the Efficiency Guide's "Constructing and
%% Matching Binaries"). A plain `<<Acc/binary, ...>>' loop is appended in
%% place only by a compiler pass that OTP 29.2 removed, and there it builds
%% a binary term at each append: 653 heap words for a 4 KiB read, against 30
%% here. Several runs are joined into one binary, and a lone part from the
%% image region is copied, so that what a read returns never refers to a
%% page of the image.
%%
%% A shorter read keeps the append loop (`words/4'): under 512 bytes the
%% comprehension's setup cost more than it saved on OTP 29.1.
%% `wasm_paged_memory_SUITE:a_read_grows_its_binary_without_copying_it'
%% fails if a change here copies the binary at each append, builds a term
%% for each step, or returns a binary with room to grow
%% (`test/audit/PERF.md', "Reads built by a comprehension").
words(M, Addr, N) when N < ?LONG_READ ->
    words(M, Addr, N, <<>>);
words(M, Addr, N) ->
    case long_words(M, Addr, N, []) of
        [Run] when is_binary(Run) -> Run;
        [[Part]] -> binary:copy(Part);
        Parts -> iolist_to_binary(lists:reverse(Parts))
    end.

%% Up to OTP 29.1 the compiler appends to `Acc' in place, building no term on
%% the heap, because it starts as `<<>>' in `words/3' and goes through
%% nothing but appends on its way back; a segment of variable width breaks
%% it (`collect_src/3').
words(_M, _Addr, 0, Acc) ->
    Acc;
words(M, Addr, N, Acc) ->
    R = run_words(M, N * 8, [Addr]),
    words(M, Addr + R * 8, N - R, collect_src(src_at(M, Addr), R, Acc)).

long_words(_M, _Addr, 0, Parts) ->
    Parts;
long_words(M, Addr, N, Parts) ->
    R = run_words(M, N * 8, [Addr]),
    long_words(M, Addr + R * 8, N - R,
               [src_bytes(src_at(M, Addr), R) | Parts]).

%% A run's bytes, or a list that `words/3' joins. A part from the image
%% region is a list, so that it is copied rather than returned.
src_bytes({at, C, I}, N) -> run_bytes(C, I, N);
src_bytes({bin, Bin, Off}, N) -> [binary:part(Bin, Off, N * 8)];
src_bytes(zero, N) -> [binary:part(?ZERO_SLOT, 0, N * 8)].

%% The `N' words of a run from word `I' of array `C', read four at a time,
%% from the multiple of four at or below the run's first word to the one at
%% or above its end, and cut to the run. Each array a run is in is a whole
%% number of four-word groups from its start: a chunk, a fixed memory's one
%% array, and each 512-word page of the image region's arena. A run stays
%% in its chunk or page, so what it reads past its ends is in that chunk or
%% page too, and only at the ends of the range: the runs between meet on a
%% group. A run longer than the offsets is read in two parts, the second
%% starting on a group.
run_bytes(C, I, N) when ((I - 1) band 3) + N > ?OFFSET_WORDS ->
    Take = ?OFFSET_WORDS - ((I - 1) band 3),
    [run_bytes(C, I, Take), run_bytes(C, I + Take, N - Take)];
run_bytes(C, I, N) ->
    Head = (I - 1) band 3,
    From = I - Head,
    Quads = (Head + N + 3) bsr 2,
    Body = << <<(atomics:get(C, From + K)):64/little,
                (atomics:get(C, From + K + 1)):64/little,
                (atomics:get(C, From + K + 2)):64/little,
                (atomics:get(C, From + K + 3)):64/little>>
              || <<K:16>> <= binary:part(?OFFSETS, 0, Quads * 2) >>,
    case Head =:= 0 andalso Quads * 4 =:= N of
        true -> Body;
        false -> binary:part(Body, Head * 8, N * 8)
    end.

-spec store_bytes(mem(), non_neg_integer(), binary()) -> ok.
store_bytes(#mem{kind = words64} = M, Addr, Bin) ->
    Pages = size_pages(M),
    check_bounds(Addr, byte_size(Bin), Pages),
    ok = prepare(M, Addr, byte_size(Bin)),
    scatter(M, Addr, Bin);
store_bytes(#mem{kind = native, nif = Nif} = M, Addr, Bin) ->
    check_bounds(Addr, byte_size(Bin), size_pages(M)),
    native_done(wasm_mem_nif:write(Nif, Addr, Bin), Nif, Addr, byte_size(Bin)).

%% Whole words a run at a time, and a word the range covers only in part
%% spliced: read once, changed and written once, rather than read and written
%% for each of its bytes.
scatter(_M, _Addr, <<>>) ->
    ok;
%% Whole words, the common case, first: a run of whole words inside one
%% chunk, with the chunk and the index resolved once for the run rather than
%% once per word. `put_word/3` also masks with `16#FFFFFFFFFFFFFFFF` on the way
%% in, which is a bignum literal doing nothing: the word came out of a 64-bit
%% binary field and is already in range.
scatter(M, Addr, Bin) when Addr band 7 =:= 0, byte_size(Bin) >= 8 ->
    N = run_words(M, byte_size(Bin), [Addr]),
    {C, I} = wword_at(M, Addr),
    %% Split once for the run, and let `scatter_run/3` consume its binary to
    %% exhaustion without ever *returning* a tail. Returning one costs a
    %% sub-binary per word: the first version of this did, and it made a 64 KB
    %% write 133 microseconds against 87.
    {Head, Tail} = split_binary(Bin, N * 8),
    ok = scatter_run(C, I, Head),
    scatter(M, Addr + N * 8, Tail);
scatter(M, Addr, Bin) when Addr band 7 =/= 0 ->
    K = min(8 - (Addr band 7), byte_size(Bin)),
    <<V:K/little-unit:8, Rest/binary>> = Bin,
    ok = splice(M, Addr, K, V),
    scatter(M, Addr + K, Rest);
scatter(M, Addr, Bin) ->
    splice(M, Addr, byte_size(Bin), binary:decode_unsigned(Bin, little)).

%% `N' bytes at `Addr', all inside one word, given as the little-endian
%% integer `V': written with one read and one write of that word, its other
%% bytes put back as they were. Integer arithmetic rather than binaries, so a
%% word that is a small integer allocates nothing. Like any narrow store this
%% is not atomic against another agent writing the same word (`write/4' is
%% the same read, change and write).
splice(M, Addr, N, V) ->
    Lo = (Addr band 7) * 8,
    Hi = Lo + N * 8,
    {C, I} = wword_at(M, Addr band (bnot 7)),
    Old = atomics:get(C, I),
    atomics:put(C, I, (Old band ((1 bsl Lo) - 1)) bor (V bsl Lo)
                      bor ((Old bsr Hi) bsl Hi)).

scatter_run(_C, _I, <<>>) -> ok;
scatter_run(C, I, <<W1:64/little, W2:64/little, W3:64/little, W4:64/little,
                    W5:64/little, W6:64/little, W7:64/little, W8:64/little,
                    Rest/binary>>) ->
    atomics:put(C, I, W1),
    atomics:put(C, I + 1, W2),
    atomics:put(C, I + 2, W3),
    atomics:put(C, I + 3, W4),
    atomics:put(C, I + 4, W5),
    atomics:put(C, I + 5, W6),
    atomics:put(C, I + 6, W7),
    atomics:put(C, I + 7, W8),
    scatter_run(C, I + 8, Rest);
scatter_run(C, I, <<W:64/little, Rest/binary>>) ->
    atomics:put(C, I, W),
    scatter_run(C, I + 1, Rest).

-doc """
Whole-memory snapshot. Diagnostics and tests only: it materialises the
entire memory as a binary.
""".
-spec to_binary(mem()) -> binary().
to_binary(M) -> load_bytes(M, 0, size_pages(M) * ?PAGE_SIZE).

%%% ----------------------------------------------------------- bulk memory ---

%% `memory.fill' and `memory.copy' check bounds before writing anything, so a
%% partially-completed operation is never observable after a trap.
-spec fill(mem(), non_neg_integer(), byte(), non_neg_integer()) -> ok.
%% Bounds come from `size_pages/1', not from the handle's own field. A holder
%% that has not itself grown a shared memory carries a stale count, and
%% checking against that trapped on addresses another agent had already made
%% valid.
fill(#mem{kind = words64} = M, Addr, Byte, Len) ->
    check_bounds(Addr, Len, size_pages(M)),
    ok = prepare(M, Addr, Len),
    fill_at(M, Addr, Byte, Len);
fill(#mem{kind = native, nif = Nif} = M, Addr, Byte, Len) ->
    check_bounds(Addr, Len, size_pages(M)),
    native_done(wasm_mem_nif:fill(Nif, Addr, Byte band 16#FF, Len),
                Nif, Addr, Len).

fill_at(_M, _Addr, _Byte, 0) -> ok;
fill_at(M, Addr, Byte, Len) ->
    B = Byte band 16#FF,
    fill_loop(M, Addr, B * 16#0101010101010101, B, Len).

%% As `scatter/3': whole words a run at a time, a word covered in part spliced.
fill_loop(_M, _Addr, _W, _B, 0) ->
    ok;
fill_loop(M, Addr, W, B, Len) when Addr band 7 =/= 0 ->
    K = min(8 - (Addr band 7), Len),
    ok = splice(M, Addr, K, repeat(B, K)),
    fill_loop(M, Addr + K, W, B, Len - K);
fill_loop(M, Addr, _W, B, Len) when Len < 8 ->
    splice(M, Addr, Len, repeat(B, Len));
fill_loop(M, Addr, W, B, Len) ->
    %% As `copy_run/5': one chunk resolution per run rather than per word.
    N = run_words(M, Len, [Addr]),
    {C, I} = wword_at(M, Addr),
    ok = fill_run(C, I, W, N),
    fill_loop(M, Addr + N * 8, W, B, Len - N * 8).

%% `K' bytes of `B', fewer than eight, as one integer, which is then small.
repeat(B, K) -> B * (((1 bsl (K * 8)) - 1) div 255).

%% Overlapping ranges copy backwards, matching memmove semantics, which the
%% specification requires.
-spec copy(mem(), non_neg_integer(), non_neg_integer(), non_neg_integer()) -> ok.
copy(M, Dst, Src, Len) ->
    Pages = size_pages(M),
    case Dst + Len > Pages * ?PAGE_SIZE orelse Src + Len > Pages * ?PAGE_SIZE of
        true -> wasm_error:trap(out_of_bounds_memory_access,
                                #{dst => Dst, src => Src, size => Len,
                                  limit => Pages * ?PAGE_SIZE});
        false when M#mem.kind =:= words64 ->
            ok = prepare(M, Dst, Len), copy_at(M, Dst, Src, Len);
        false when M#mem.kind =:= native ->
            Nif = M#mem.nif,
            native_done(wasm_mem_nif:copy(Nif, Dst, Nif, Src, Len),
                        Nif, Dst, Len)
    end.

copy_at(_M, _Dst, _Src, 0) -> ok;
%% Aligned differently, nothing ever lines a word of one up with a word of
%% the other, and the byte path was all that was left: a 64 KiB copy cost 37
%% times the reductions of an aligned one, and a short one three `atomics'
%% calls a byte. Such a copy goes through blocks instead, each read whole
%% before it is written, whatever its length.
copy_at(M, Dst, Src, Len) when (Dst - Src) band 7 =/= 0 ->
    case Dst =< Src orelse Dst >= Src + Len of
        true -> copy_blocks_up(M, Dst, Src, Len);
        false -> copy_blocks_down(M, Dst, Src, Len)
    end;
%% Backward copy is only needed when the ranges actually overlap with the
%% destination above the source. Testing `Dst =< Src' alone sent every
%% high-to-low copy down the byte-at-a-time path even when the ranges were
%% disjoint, which measured 0.01 GB/s against 0.4 GB/s for the word path: a
%% 40x penalty on the common case of copying between two separate buffers.
copy_at(M, Dst, Src, Len) when Dst =< Src; Dst >= Src + Len ->
    copy_fwd(M, Dst, Src, Len);
%% Overlapping with the destination above: from the top down, the middle a
%% word at a time.
copy_at(M, Dst, Src, Len) ->
    copy_down(M, Dst + Len, Src + Len, Len).

-doc """
Copy between two distinct memories.

There is no overlap to worry about, so the source range is read out as one
binary and written back as one binary. Both ranges are bounds-checked before
anything is written, which is what the specification requires: a `memory.copy`
that traps must leave the destination untouched.

**A zero-length copy is checked too.** Returning early on `Len = 0` looks
harmless and is not: the specification admits an address exactly at the end of
a memory and requires a trap one byte beyond it, whatever the length. The
same-memory `copy/4` above already checks before it looks at the length, and
`memory_copy1.wast` asserts both directions.
""".
-spec copy(mem(), non_neg_integer(), mem(), non_neg_integer(),
           non_neg_integer()) -> ok.
copy(DstMem, Dst, SrcMem, Src, Len) ->
    check_bounds(Dst, Len, size_pages(DstMem)),
    check_bounds(Src, Len, size_pages(SrcMem)),
    copy_across(DstMem, Dst, SrcMem, Src, Len).

copy_across(_DstMem, _Dst, _SrcMem, _Src, 0) -> ok;
%% Two regions: the library moves the bytes without a binary between them.
%% A region and a memory of another kind go through one, as two of that kind.
copy_across(#mem{kind = native, nif = DNif}, Dst,
            #mem{kind = native, nif = SNif}, Src, Len) ->
    native_done(wasm_mem_nif:copy(DNif, Dst, SNif, Src, Len), DNif, Dst, Len);
copy_across(DstMem, Dst, SrcMem, Src, Len) ->
    store_bytes(DstMem, Dst, load_bytes(SrcMem, Src, Len)).

%% Source and destination aligned alike: the bytes before the first word
%% boundary, whole words a run at a time, then the bytes after the last. A
%% word covered in part is spliced (`splice/4').
copy_fwd(_M, _D, _S, 0) ->
    ok;
copy_fwd(M, D, S, Len) when D band 7 =/= 0 ->
    K = min(8 - (D band 7), Len),
    ok = splice(M, D, K, read(M, S, K)),
    copy_fwd(M, D + K, S + K, Len - K);
copy_fwd(M, D, S, Len) when Len < 8 ->
    splice(M, D, Len, read(M, S, Len));
copy_fwd(M, D, S, Len) ->
    N = run_words(M, Len, [D, S]),
    {DC, DI} = wword_at(M, D),
    ok = copy_src(DC, DI, src_at(M, S), N),
    copy_fwd(M, D + N * 8, S + N * 8, Len - N * 8).

%% Aligned words moved without resolving the address again.
%%
%% This loop called `word/2' and `put_word/3' per eight bytes, and each of those
%% recomputes the chunk, the shift and the word index from the address. The
%% chunk changes only when a run crosses one, so it is resolved once per run and
%% the index is stepped. Two `atomics' operations per word is what the
%% representation costs and is the floor underneath this.
%%
%% Ascending, which is what makes it safe for the overlapping case `copy_at/4'
%% sends here: the destination is at or below the source.
copy_run(_DC, _DI, _SC, _SI, 0) -> ok;
copy_run(DC, DI, SC, SI, N) ->
    %% No mask on the way in: the value came from an unsigned array and is
    %% already a 64-bit word.
    atomics:put(DC, DI, atomics:get(SC, SI)),
    copy_run(DC, DI + 1, SC, SI + 1, N - 1).

%% Where a run of words to be read starts: an array and the index of its word,
%% or, for a page of the image no write has reached, the image's own bytes.
%% A run never leaves its page or its chunk (`run_words/3').
src_at(#mem{img_bytes = IB, tab = Tab, image = Image} = M, Addr)
  when Addr < IB ->
    case atomics:get(Tab, (Addr bsr ?SLOT_SHIFT) + 1) of
        0 ->
            case element((Addr bsr ?PAGE_SIZE_SHIFT) + 1, Image) of
                zero -> zero;
                Bin  -> {bin, Bin, Addr band (?PAGE_SIZE - 1)}
            end;
        S ->
            {C, I} = slot_word(M, S, Addr),
            {at, C, I}
    end;
src_at(#mem{shift = Shift} = M, Addr) ->
    {at, chunk(M, Addr bsr Shift), ((Addr band ((1 bsl Shift) - 1)) bsr 3) + 1}.

%% A run of zeros is cut from a literal page rather than written as one wide
%% integer: a segment of variable width is something the compiler cannot
%% append in place, up to OTP 29.1 (`words/4'), and a run in the image
%% region never leaves its page.
collect_src({at, C, I}, N, Acc) -> collect_run(C, I, N, Acc);
collect_src({bin, Bin, Off}, N, Acc) ->
    <<Acc/binary, (binary:part(Bin, Off, N * 8))/binary>>;
collect_src(zero, N, Acc) ->
    <<Acc/binary, (binary:part(?ZERO_SLOT, 0, N * 8))/binary>>.

copy_src(DC, DI, {at, SC, SI}, N) -> copy_run(DC, DI, SC, SI, N);
copy_src(DC, DI, {bin, Bin, Off}, N) ->
    scatter_run(DC, DI, binary:part(Bin, Off, N * 8));
copy_src(DC, DI, zero, N) -> fill_run(DC, DI, 0, N).

%% The array a run about to be written starts in and the index of its word. In
%% the image region the page is already private: every bulk write prepares its
%% whole destination first (`prepare/3').
wword_at(#mem{img_bytes = IB} = M, Addr) when Addr < IB ->
    slot_word(M, ensure_private(M, Addr bsr ?SLOT_SHIFT), Addr);
wword_at(#mem{shift = Shift} = M, Addr) ->
    {wchunk(M, Addr bsr Shift),
     ((Addr band ((1 bsl Shift) - 1)) bsr 3) + 1}.

%% How many aligned words can be moved before any of `Addrs' leaves its chunk,
%% or, in the image region, its page, and no more than `Len' allows.
run_words(#mem{shift = Shift, img_bytes = IB}, Len, Addrs) ->
    PerChunk = (1 bsl Shift) bsr 3,
    lists:min([Len bsr 3
               | [case A < IB of
                      true ->
                          ?SLOT_WORDS - ((A band (?SLOT_BYTES - 1)) bsr 3);
                      false ->
                          PerChunk - ((A band ((1 bsl Shift) - 1)) bsr 3)
                  end || A <- Addrs]]).

%% Blocks of about 4 KiB, each read whole (`bytes/3') and then written
%% (`scatter/3'), both of which move whole words and touch a word at each end
%% that the block covers in part. Going up is safe when the destination is
%% below the source or clear of it, and going down when it is above and
%% overlapping: either way a block's write can only land on source bytes
%% already read. Every block but the last ends its destination on a word
%% boundary, so no word is spliced by two blocks.
-define(COPY_BLOCK, 4096).

copy_blocks_up(_M, _D, _S, 0) -> ok;
copy_blocks_up(M, D, S, Len) ->
    B = min(?COPY_BLOCK - (D band 7), Len),
    ok = scatter(M, D, bytes(M, S, B)),
    copy_blocks_up(M, D + B, S + B, Len - B).

copy_blocks_down(_M, _D, _S, 0) -> ok;
copy_blocks_down(M, D, S, Len) ->
    B = min(?COPY_BLOCK - ((8 - ((D + Len) band 7)) band 7), Len),
    ok = scatter(M, D + Len - B, bytes(M, S + Len - B, B)),
    copy_blocks_down(M, D, S, Len - B).

%% A copy from the top down whose source and destination are aligned alike,
%% given the end of each, one past its last byte: the bytes above the last
%% word boundary, then whole words, descending, then the bytes below the
%% first. Descending is what makes it safe when the destination overlaps the
%% source from above, as ascending is for `copy_fwd/4'. The two are at least
%% a word apart, so a word spliced at either end is never one the copy has
%% yet to read.
copy_down(_M, _Dt, _St, 0) ->
    ok;
copy_down(M, Dt, St, Len) when Dt band 7 =/= 0 ->
    K = min(Dt band 7, Len),
    ok = splice(M, Dt - K, K, read(M, St - K, K)),
    copy_down(M, Dt - K, St - K, Len - K);
copy_down(M, Dt, St, Len) when Len < 8 ->
    splice(M, Dt - Len, Len, read(M, St - Len, Len));
copy_down(M, Dt, St, Len) ->
    N = run_words_down(M, Len, [Dt, St]),
    {DC, DI} = wword_at(M, Dt - 8),
    ok = copy_src_down(DC, DI, src_at(M, St - 8), N),
    copy_down(M, Dt - N * 8, St - N * 8, Len - N * 8).

%% How many aligned words, ending at each of `Tops' (exclusive), can be moved
%% before any of them leaves its chunk or, in the image region, its page,
%% counting down; no more than `Len' allows.
run_words_down(#mem{shift = Shift, img_bytes = IB}, Len, Tops) ->
    lists:min([Len bsr 3
               | [case T - 8 of
                      A when A < IB ->
                          ((A band (?SLOT_BYTES - 1)) bsr 3) + 1;
                      A ->
                          ((A band ((1 bsl Shift) - 1)) bsr 3) + 1
                  end || T <- Tops]]).

%% `N' words ending at the destination's index `DI', from the source run that
%% ends at the word `src_at/2' found.
copy_src_down(DC, DI, {at, SC, SI}, N) -> copy_run_down(DC, DI, SC, SI, N);
copy_src_down(DC, DI, {bin, Bin, Off}, N) ->
    scatter_run(DC, DI - N + 1, binary:part(Bin, Off - (N - 1) * 8, N * 8));
copy_src_down(DC, DI, zero, N) -> fill_run(DC, DI - N + 1, 0, N).

copy_run_down(_DC, _DI, _SC, _SI, 0) -> ok;
copy_run_down(DC, DI, SC, SI, N) ->
    atomics:put(DC, DI, atomics:get(SC, SI)),
    copy_run_down(DC, DI - 1, SC, SI - 1, N - 1).

-doc "`memory.init`: copy from a passive data segment.".
-spec init(mem(), non_neg_integer(), binary(), non_neg_integer(),
           non_neg_integer()) -> ok.
init(M, Dst, Segment, SrcOff, Len) ->
    Pages = size_pages(M),
    case SrcOff + Len =< byte_size(Segment)
         andalso Dst + Len =< Pages * ?PAGE_SIZE of
        false -> wasm_error:trap(out_of_bounds_memory_access,
                                 #{dst => Dst, src => SrcOff, size => Len});
        true ->
            <<_:SrcOff/binary, Slice:Len/binary, _/binary>> = Segment,
            store_bytes(M, Dst, Slice)
    end.

%%% ---------------------------------------------------------- image pages ---
%%
%% A memory restored from an image shares the image's bytes until it writes
%% them. A read of a page nothing has written reads the image; the first write
%% to a page copies its 4 KiB into a private slot, publishes the slot in the
%% page table, and writes there. Every later access to the page, from any
%% handle, finds the slot.
%%
%% Three orders make that safe, and each rests on the documented fact that
%% operations on `atomics' are mutually ordered: an arena chunk is published
%% before any slot in it is claimed, a slot is filled before it is published in
%% the table, and a reader acts only on a slot it found published.

%% The word at `Addr' in the image region.
image_word(#mem{tab = Tab, image = Image} = M, Addr) ->
    case atomics:get(Tab, (Addr bsr ?SLOT_SHIFT) + 1) of
        0 ->
            case element((Addr bsr ?PAGE_SIZE_SHIFT) + 1, Image) of
                zero ->
                    0;
                Bin ->
                    Off = Addr band (?PAGE_SIZE - 1),
                    <<_:Off/binary, W:64/little, _/binary>> = Bin,
                    W
            end;
        S ->
            {C, I} = slot_word(M, S, Addr),
            atomics:get(C, I)
    end.

%% Every page of the image region a write of `Len' bytes at `Addr' touches is
%% made private before the write changes a byte. A write the budget refuses part
%% of the way through has then changed nothing anyone can read: the pages it did
%% prepare hold exactly the image's bytes.
prepare(#mem{img_bytes = IB} = M, Addr, Len) when Addr < IB, Len > 0 ->
    Last = (min(Addr + Len, IB) - 1) bsr ?SLOT_SHIFT,
    prepare_pages(M, Addr bsr ?SLOT_SHIFT, Last);
prepare(_M, _Addr, _Len) ->
    ok.

prepare_pages(_M, P, Last) when P > Last -> ok;
prepare_pages(M, P, Last) ->
    _ = ensure_private(M, P),
    prepare_pages(M, P + 1, Last).

%% The slot holding page `P', making one if the page is still the image's.
ensure_private(#mem{tab = Tab} = M, P) ->
    case atomics:get(Tab, P + 1) of
        0 -> fault(M, P);
        S -> S
    end.

fault(#mem{tab = Tab} = M, P) ->
    E = located(claim(M)),
    ok = fill_slot(M, E, P),
    ok = fault_hook(fault),
    case atomics:compare_exchange(Tab, P + 1, 0, E) of
        ok -> E;
        %% Another writer published the page first. Its slot is the page from
        %% now on; this one is abandoned, which costs a slot and nothing else.
        Published -> Published
    end.

%% A slot number, taken only when the published arena already has room for
%% it, so a refused extension consumes nothing.
claim(#mem{tab = Tab} = M) ->
    Next = next_ix(M),
    N = atomics:get(Tab, Next),
    case N + 1 =< arena_slots(atomics:get(Tab, Next + 1)) of
        true ->
            case atomics:compare_exchange(Tab, Next, N, N + 1) of
                ok -> N + 1;
                _  -> claim(M)
            end;
        false ->
            ok = extend_arena(M, chunk_of(N + 1)),
            claim(M)
    end.

next_ix(#mem{img_bytes = IB}) -> (IB bsr ?SLOT_SHIFT) + 1.

%% The image's 4 KiB of page `P' into slot `S'. A page of zeros needs nothing:
%% a fresh arena chunk is zero.
fill_slot(#mem{image = Image} = M, S, P) ->
    case element((P bsr 4) + 1, Image) of
        zero ->
            ok;
        Bin ->
            Page = binary:part(Bin, (P band 15) * ?SLOT_BYTES, ?SLOT_BYTES),
            case Page =:= ?ZERO_SLOT of
                true ->
                    ok;
                false ->
                    {C, I} = slot_word(M, S, P bsl ?SLOT_SHIFT),
                    scatter_run(C, I, Page)
            end
    end.

%% Arena chunks double from 16 slots to 256 and stay there: a memory that
%% writes little pays little, and one that writes a lot is not made of
%% thousands of small arrays.
chunk_slots(K) when K < 5 -> 8 bsl K;
chunk_slots(_K) -> 256.

%% The slots in the first `K' chunks.
arena_slots(0) -> 0;
arena_slots(K) when K =< 4 -> 16 * ((1 bsl K) - 1);
arena_slots(K) -> 240 + 256 * (K - 4).

%% The chunk slot `S' is in, 1-based.
chunk_of(S) when S =< 16 -> 1;
chunk_of(S) when S =< 48 -> 2;
chunk_of(S) when S =< 112 -> 3;
chunk_of(S) when S =< 240 -> 4;
chunk_of(S) -> 5 + (S - 241) div 256.

%% Where slot `S' is, as a table entry: its chunk above bit sixteen, its index
%% in that chunk below. Never zero, since chunks count from one.
located(S) ->
    K = chunk_of(S),
    (K bsl 16) bor (S - 1 - arena_slots(K - 1)).

%% The array and word index of `Addr' within the slot a table entry names.
%% `wasm_core' computes the same two from the entry inline.
slot_word(#mem{arena = Arena, arena_ref = Ref}, E, Addr) ->
    K = E bsr 16,
    C = case K =< tuple_size(Arena) of
            true  -> element(K, Arena);
            false -> element(K, wasm_engine:cell_get(Ref))
        end,
    {C, (E band 16#FFFF) * ?SLOT_WORDS
        + ((Addr band (?SLOT_BYTES - 1)) bsr 3) + 1}.

%% Arena chunks up to `Target', charged to the node budget before any array
%% exists, unless another writer already published them. The count in the
%% table moves only after the cell holds the chunks, and only up.
extend_arena(#mem{id = Res, arena_ref = Ref, tab = Tab} = M, Target) ->
    Have = tuple_size(wasm_engine:cell_get(Ref)),
    case Have >= Target of
        true ->
            raise_count(Tab, next_ix(M) + 1, Have);
        false ->
            Pages = lists:sum([chunk_slots(K) * ?SLOT_BYTES div ?PAGE_SIZE
                               || K <- lists:seq(Have + 1, Target)]),
            OpId = make_ref(),
            case keeper(fun() ->
                                wasm_keeper:arena_begin(Res, OpId, Target,
                                                        {Have, Pages})
                        end) of
                covered ->
                    extend_arena(M, Target);
                {changed, _} ->
                    extend_arena(M, Target);
                {done, _} ->
                    ok = wasm_keeper:ack(Res, OpId),
                    extend_arena(M, Target);
                {error, _Why} ->
                    wasm_error:exhaustion(memory_limit, #{requested => Pages});
                {ok, Have} ->
                    New = arena_tuple(Ref, Have, Target, Res, OpId),
                    _ = keeper(fun() ->
                                       wasm_keeper:arena_commit(Res, OpId, New)
                               end),
                    ok = wasm_keeper:ack(Res, OpId),
                    extend_arena(M, Target)
            end
    end.

%% The published chunks and new ones after them. Allocating can fail; the
%% reservation is given back before the failure goes on.
arena_tuple(Ref, Have, Target, Res, OpId) ->
    try
        list_to_tuple(
          tuple_to_list(wasm_engine:cell_get(Ref))
          ++ [atomics:new(chunk_slots(K) * ?SLOT_WORDS, [{signed, false}])
              || K <- lists:seq(Have + 1, Target)])
    catch
        Class:Reason:Stack ->
            ok = keeper(fun() -> wasm_keeper:arena_abort(Res, OpId) end),
            ok = wasm_keeper:ack(Res, OpId),
            erlang:raise(Class, Reason, Stack)
    end.

raise_count(Tab, Ix, To) ->
    case atomics:get(Tab, Ix) of
        C when C >= To -> ok;
        C ->
            case atomics:compare_exchange(Tab, Ix, C, To) of
                ok -> ok;
                _  -> raise_count(Tab, Ix, To)
            end
    end.

-doc """
Store, and answer `ok`, or `{refresh, Mem}` when the write published arena
chunks this handle has not seen.

For the store paths that keep their handle: taking the refreshed one saves the
published cell's lookup on every later access to those chunks. Ignoring it is
always correct.
""".
-spec store_r(mem(), non_neg_integer(), 1..8, integer()) ->
          ok | {refresh, mem()}.
store_r(#mem{img_bytes = 0} = M, Addr, Nbytes, Value) ->
    store(M, Addr, Nbytes, Value);
store_r(M, Addr, Nbytes, Value) ->
    ok = store(M, Addr, Nbytes, Value),
    refresh(M).

-doc """
`ok`, or `{refresh, Mem}` when arena chunks were published that this handle
has not seen.

Any write can publish them, through this handle or another one on the same
memory: a bulk operation, a host function, `wasm:write_memory/3`. A handle
that has not seen a chunk still reads it correctly, through the published
cell, but generated code then leaves the inline path for every access to it.
""".
-spec refresh(mem()) -> ok | {refresh, mem()}.
refresh(#mem{img_bytes = 0}) ->
    ok;
refresh(#mem{tab = Tab, arena = Arena, arena_ref = Ref} = M) ->
    case atomics:get(Tab, next_ix(M) + 1) > tuple_size(Arena) of
        true  -> {refresh, M#mem{arena = wasm_engine:cell_get(Ref)}};
        false -> ok
    end.

-doc """
The memory as an image: one immutable binary per 64 KiB page, or `zero`.

A page of the image no write reached is the image's own binary, shared rather
than copied; every other page is read into a binary of its own. Nothing in the
answer refers to an array, so it cannot change when the memory does.
""".
-spec image(mem()) -> tuple().
image(M) ->
    list_to_tuple([image_page(M, P) || P <- lists:seq(0, size_pages(M) - 1)]).

image_page(#mem{img_bytes = IB, tab = Tab, image = Image} = M, P)
  when P * ?PAGE_SIZE < IB ->
    case lists:all(fun(Q) -> atomics:get(Tab, P * 16 + Q) =:= 0 end,
                   lists:seq(1, 16)) of
        true  -> element(P + 1, Image);
        false -> read_page(M, P)
    end;
image_page(M, P) ->
    read_page(M, P).

read_page(M, P) -> nonzero(load_bytes(M, P * ?PAGE_SIZE, ?PAGE_SIZE)).

nonzero(Bin) when is_binary(Bin) ->
    case Bin =:= ?ZERO_PAGE of
        true -> zero;
        false -> Bin
    end.

-ifdef(TEST).
-doc "An image of `Bin`, which must be a whole number of 64 KiB pages.".
-spec image_of(binary()) -> tuple().
image_of(Bin) when byte_size(Bin) rem ?PAGE_SIZE =:= 0 ->
    list_to_tuple([nonzero(binary:copy(binary:part(Bin, P * ?PAGE_SIZE,
                                                   ?PAGE_SIZE)))
                   || P <- lists:seq(0, byte_size(Bin) div ?PAGE_SIZE - 1)]).

-doc "The slots claimed so far, and how many pages are private.".
-spec faults(mem()) -> {non_neg_integer(), non_neg_integer()}.
faults(#mem{img_bytes = 0}) ->
    {0, 0};
faults(#mem{tab = Tab} = M) ->
    Pages = next_ix(M) - 1,
    {atomics:get(Tab, next_ix(M)),
     length([P || P <- lists:seq(1, Pages), atomics:get(Tab, P) =/= 0])}.

-doc """
A test's way into a fault between filling the slot and publishing it. The
process dictionary key `{wasm_memory, fault_hook}` holds a fun, called with
`fault`.
""".
-spec fault_hook(fault) -> ok.
fault_hook(Point) ->
    case get({?MODULE, fault_hook}) of
        undefined -> ok;
        F -> ok = F(Point)
    end.
-else.
fault_hook(_Point) -> ok.
-endif.

-doc """
Where each field of a memory handle lives, by index.

Generated code reads a handle directly rather than calling in for every access,
so it needs these, and a header of literals that silently disagreed with the
record would corrupt memory rather than fail. `wasm_core_SUITE` asserts this
answer equals `include/wasm_memory.hrl`, so adding a field breaks a test.
""".
-spec field_indices() -> #{atom() => pos_integer()}.
field_indices() ->
    #{chunks => #mem.chunks, pages => #mem.pages, pages_ref => #mem.pages_ref,
      chunks_ref => #mem.chunks_ref, shift => #mem.shift,
      img_bytes => #mem.img_bytes, image => #mem.image, tab => #mem.tab,
      arena => #mem.arena, kind => #mem.kind,
      nif => #mem.nif, size => record_info(size, mem)}.
