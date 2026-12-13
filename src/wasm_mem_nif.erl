-module(wasm_mem_nif).
-moduledoc """
Optional native linear memory: the bytes of one memory in a reserved mapping.

You do not call this. `wasm_memory` keeps a memory of the `native` kind in
it, and `wasm_keeper` publishes that memory's growth and retires it; every
other memory is `atomics` arrays. `wasm_native_memory_SUITE` asks the library
directly. Changing the C means running it under a sanitizer;
`docs/contributing/nif.md` says how.

A memory reserves its whole address range when it is made and maps pages
inside it as it grows, so its base never moves, and every access is one bounds
test against the published size. Read `c_src/wasm_mem_nif.c` for what each
function does at the boundary.

The library also carries the optional engine (`c_src/wasm_vm.c`), the `vm_*`
functions here, because it reads memories of this library's resource type. No
WebAssembly runs in C unless an instance was made with `execution => native`;
`wasm_vm` is what calls them.

## Optional by construction

If the shared object is missing or fails to load, `available/0` and
`vm_available/0` return `false` and every other function raises
`{nif_not_loaded, wasm_mem_nif}`.
Building this project never requires a C compiler.

## What an access answers

Sizes and addresses are bytes. Loads, stores, the atomic operations and the
bulk operations never raise for what a guest can supply: an address past the
size, one that is not an unsigned 64-bit integer, and a first argument that is
not a memory all answer `oob`. A value that is not an integer of 64 bits in
either sign, a width that is not 1, 2, 4 or 8, and an unknown `rmw/5`
operation are the caller's mistakes and raise `badarg`, as a term of the wrong
type does in the calls below.

## Growing and releasing

Growth is `grow_stage/2`, then `grow_publish/2` once the caller has committed
it, or `grow_unstage/2` when it was refused. Release is `retire/1`, after
which nothing is reachable, then `finish_release/1` when `retire/1` answered
`remap`. The garbage collector only unmaps the empty reservation.
""".

-export([available/0, new/2, size/1, reserved/1,
         grow_stage/2, grow_publish/2, grow_unstage/2,
         retire/1, finish_release/1,
         ld8/2, ld16/2, ld32/2, ld64/2, ld8s/2, ld16s/2, ld32s/2, ld64s/2, ld64s_2/3,
         st8/3, st16/3, st32/3, st64/3,
         aload/3, astore/4, cmpxchg/5, rmw/5,
         fill/4, copy/5, read/3, write/3]).
-export([vm_available/0, vm_abi/0, vm_ops/0, vm_load/1, vm_start/8,
         vm_resume/4, vm_release/1]).

-nifs([new/2, size/1, reserved/1,
       grow_stage/2, grow_publish/2, grow_unstage/2,
       retire/1, finish_release/1,
       ld8/2, ld16/2, ld32/2, ld64/2, ld8s/2, ld16s/2, ld32s/2, ld64s/2, ld64s_2/3,
       st8/3, st16/3, st32/3, st64/3,
       aload/3, astore/4, cmpxchg/5, rmw/5,
       fill/4, copy/5, read/3, write/3,
       vm_abi/0, vm_ops/0, vm_load/1, vm_start/8, vm_resume/4,
       vm_release/1]).

-on_load(init/0).

-export_type([mem/0]).

-doc "A memory: a resource naming one reservation.".
-type mem() :: reference().
-type addr() :: non_neg_integer().
-type width() :: 1 | 2 | 4 | 8.

-define(NOT_LOADED, erlang:nif_error({nif_not_loaded, ?MODULE})).

-doc "Whether the library loaded. `false` means no function here works.".
-spec available() -> boolean().
available() ->
    %% Set by init/0 rather than probed, as `wasi_file_nif:available/0` is.
    persistent_term:get({?MODULE, available}, false).

-doc """
A memory of `Init` bytes that can grow to `Max`.

Both are multiples of the host's page size, which a WebAssembly page is, and
`Init` is at most `Max`; anything else is `{error, badarg}`. The reservation
is halved, down to `Init`, until the host can give it, so `reserved/1` is the
bound on growth and may be less than `Max`. A `Max` of 0 reserves nothing.
""".
-spec new(non_neg_integer(), non_neg_integer()) ->
          {ok, mem()} | {error, badarg | enomem}.
new(_Init, _Max) -> ?NOT_LOADED.

-doc "The bytes reachable now. 0 once the memory is retired.".
-spec size(mem()) -> non_neg_integer().
size(_M) -> ?NOT_LOADED.

-doc "The bytes reserved: how far the memory can grow.".
-spec reserved(mem()) -> non_neg_integer().
reserved(_M) -> ?NOT_LOADED.

-doc """
Map the region up to `Bytes`, answering a ticket for this stage.

Nothing becomes reachable. `oob` when `Bytes` is past the reservation, `gone`
once the memory is retired. Only the latest stage can be unstaged.
""".
-spec grow_stage(mem(), non_neg_integer()) ->
          {ok, pos_integer()} | oob | gone | {error, enomem}.
grow_stage(_M, _Bytes) -> ?NOT_LOADED.

-doc """
Make the region reachable up to `Bytes`.

`ok` when it is now at least that size, `unmapped` when those pages were never
staged. A lock and a store: no system call.
""".
-spec grow_publish(mem(), non_neg_integer()) -> ok | unmapped | gone.
grow_publish(_M, _Bytes) -> ?NOT_LOADED.

-doc """
Give back the pages staged past the size, unless a stage was made since
`Ticket`.
""".
-spec grow_unstage(mem(), pos_integer()) -> ok.
grow_unstage(_M, _Ticket) -> ?NOT_LOADED.

-doc """
Make nothing reachable, at once: the size is 0 from here on.

`remap` when there are pages to give back, which is `finish_release/1`; `done`
when there are none, or the memory was retired before.
""".
-spec retire(mem()) -> remap | done.
retire(_M) -> ?NOT_LOADED.

-doc """
Give the pages of a retired memory back to the operating system.

Runs on a dirty scheduler when the region is above 64 KiB. Does nothing to a
memory that was not retired, or whose pages another call is giving back.
""".
-spec finish_release(mem()) -> ok.
finish_release(_M) -> ?NOT_LOADED.

-spec ld8(mem(), addr()) -> non_neg_integer() | oob.
ld8(_M, _A) -> ?NOT_LOADED.
-spec ld16(mem(), addr()) -> non_neg_integer() | oob.
ld16(_M, _A) -> ?NOT_LOADED.
-spec ld32(mem(), addr()) -> non_neg_integer() | oob.
ld32(_M, _A) -> ?NOT_LOADED.
-spec ld64(mem(), addr()) -> non_neg_integer() | oob.
ld64(_M, _A) -> ?NOT_LOADED.
-spec ld8s(mem(), addr()) -> integer() | oob.
ld8s(_M, _A) -> ?NOT_LOADED.
-spec ld16s(mem(), addr()) -> integer() | oob.
ld16s(_M, _A) -> ?NOT_LOADED.
-spec ld32s(mem(), addr()) -> integer() | oob.
ld32s(_M, _A) -> ?NOT_LOADED.
-spec ld64s(mem(), addr()) -> integer() | oob.
ld64s(_M, _A) -> ?NOT_LOADED.

-doc """
Two signed i64 loads in one call, as one cons cell.

For generated code that makes two loads with nothing between them that fixes
their order. `oob` when either address is out of bounds: make the two loads
one by one then, and the one that is out of bounds answers `oob` itself.
""".
-spec ld64s_2(mem(), addr(), addr()) -> nonempty_improper_list(integer(), integer()) | oob.
ld64s_2(_M, _A1, _A2) -> ?NOT_LOADED.

-spec st8(mem(), addr(), integer()) -> ok | oob.
st8(_M, _A, _V) -> ?NOT_LOADED.
-spec st16(mem(), addr(), integer()) -> ok | oob.
st16(_M, _A, _V) -> ?NOT_LOADED.
-spec st32(mem(), addr(), integer()) -> ok | oob.
st32(_M, _A, _V) -> ?NOT_LOADED.
-spec st64(mem(), addr(), integer()) -> ok | oob.
st64(_M, _A, _V) -> ?NOT_LOADED.

-doc """
The atomic instructions, sequentially consistent. Bounds are checked before
alignment, and each of `cmpxchg/5` and `rmw/5` answers the old value.
""".
-spec aload(mem(), addr(), width()) -> non_neg_integer() | oob | unaligned.
aload(_M, _A, _N) -> ?NOT_LOADED.
-spec astore(mem(), addr(), width(), integer()) -> ok | oob | unaligned.
astore(_M, _A, _N, _V) -> ?NOT_LOADED.
-spec cmpxchg(mem(), addr(), width(), integer(), integer()) ->
          non_neg_integer() | oob | unaligned.
cmpxchg(_M, _A, _N, _Expected, _Desired) -> ?NOT_LOADED.
-spec rmw(mem(), addr(), width(),
          add | sub | 'and' | 'or' | 'xor' | xchg, integer()) ->
          non_neg_integer() | oob | unaligned.
rmw(_M, _A, _N, _Op, _X) -> ?NOT_LOADED.

-doc """
The bulk operations. Up to 64 KiB they run where they are called, and above
it on a dirty scheduler. A length of 0 is in bounds up to the size itself.
`fill/4` writes the low eight bits of its value.
""".
-spec fill(mem(), addr(), integer(), non_neg_integer()) -> ok | oob.
fill(_M, _A, _Byte, _Len) -> ?NOT_LOADED.
-doc "Copy between two memories, or within one: the ranges may overlap.".
-spec copy(mem(), addr(), mem(), addr(), non_neg_integer()) -> ok | oob.
copy(_Dst, _D, _Src, _S, _Len) -> ?NOT_LOADED.
-spec read(mem(), addr(), non_neg_integer()) ->
          binary() | oob | {error, enomem}.
read(_M, _A, _Len) -> ?NOT_LOADED.
-spec write(mem(), addr(), binary()) -> ok | oob.
write(_M, _A, _Bin) -> ?NOT_LOADED.

%%% --------------------------------------------------------------- engine ---
%%
%% The engine's entry points. `wasm_vm' is the only caller; the bytecode and
%% every term these take and answer are described in `c_src/wasm_vm.c'.

%% The engine's ABI this module expects of the library.
-define(VM_ABI, 3).

-doc """
Whether the engine is here: the library loaded and answers the ABI this
module was written for. A library built before the engine, or for another
ABI, answers `false`.
""".
-spec vm_available() -> boolean().
vm_available() -> persistent_term:get({?MODULE, vm}, false).

-doc false.
vm_abi() -> ?NOT_LOADED.
-doc false.
vm_ops() -> ?NOT_LOADED.
-doc false.
vm_load(_Bin) -> ?NOT_LOADED.
-doc false.
vm_start(_Code, _Mem, _Func, _Args, _Globals, _Fuel, _Depth, _MaxDepth) ->
    ?NOT_LOADED.
-doc false.
vm_resume(_Cont, _Reply, _Globals, _Fuel) -> ?NOT_LOADED.
-doc false.
vm_release(_Cont) -> ?NOT_LOADED.

%%% ----------------------------------------------------------------- load ---

init() ->
    Path = filename:join(priv_dir(), "wasm_mem_nif"),
    case erlang:load_nif(Path, 0) of
        ok ->
            persistent_term:put({?MODULE, available}, true),
            Vm = try vm_abi() =:= ?VM_ABI catch error:_ -> false end,
            persistent_term:put({?MODULE, vm}, Vm),
            ok;
        {error, _Reason} ->
            %% Not an error: the library is optional, and a node without it
            %% still loads this module.
            persistent_term:put({?MODULE, available}, false),
            persistent_term:put({?MODULE, vm}, false),
            ok
    end.

priv_dir() ->
    case code:priv_dir(wasm) of
        {error, bad_name} -> "priv";
        Dir -> Dir
    end.
