-module(wasm_unit_file).
-moduledoc """
The on-disk form of compiled code built ahead of time: one unit, or the
units of a group.

`wasm:precompile/2` writes one and `wasm:preload/1` reads one back. This
module only encodes and decodes: it opens no file and loads no code, so it
depends on nothing in the runtime.

## Why not `term_to_binary/1`

For the reason `wasm_snapshot_file` gives: decoding a planted file would make
atoms before anything could refuse it. Every field here is a number or bytes,
read one at a time and checked against the bytes left and its range, so a
damaged file is a miss and makes no atom.

## The shape

```text
"WASMUNT\\0"   8 bytes
format        u16, 3
length        u32, bytes of payload
digest        32 bytes, SHA-256 of payload
payload:
  hash          32 bytes, the module's content hash
  abi           u16, `wasm_jit`'s ABI
  quality       u8, 0 baseline, 1 full
  emulator      u8, 0 emu, 1 jit
  memory        u8, the kind of memory 0 the code is for: 0 words64,
                2 native; 1 is kept for a kind that was never made
  otp           u8 length, then bytes
  version       u8 length, then bytes, this application's version
  architecture  u16 length, then bytes: the machine, `machine/0`
  request       32 bytes, SHA-256 of what was asked to compile
  units         u8, 1 to 8: the module's compiled code, split into a group
                of units that call each other by name
  each unit:
    slot        u8, 0 to 63, the slot the unit was built for
    count       u32, functions, at most 4096
    functions   count times u32, ascending
    size        u32, bytes of beam
    beam        the unit's BEAM file
```

The first unit is the group's head, the one a call enters; no two units
name the same slot, and no function is in two units.

**What a unit is for.** BEAM code does not depend on the machine: OTP's
JIT makes native code of it when it is loaded. What a unit records of the
machine is only what could make generated code wrong on another one, its
word size and byte order (`machine/0`), so a unit built on Linux loads on
macOS, and on another release of either, with the same OTP release,
emulator and ABI. Earlier builds recorded the platform name OTP was
configured with, `aarch64-apple-darwin27.2.0` for one; a unit carrying one
is `{miss, architecture}`.

The request is `request_digest/1` of `all` or of the list asked for, which can
hold functions the compiler refused: it is what tells a build that the unit is
still the one asked for. All integers are big-endian. The digest proves the bytes are the ones that
were written, not who wrote them: a unit file is code, trusted as much as the
release that ships it.
""".

-export([encode/1, decode/1, max_bytes/0, max_functions/0,
         request_digest/1, name/2, machine/0]).

-define(MAGIC, "WASMUNT\0").
%% 2: the kind of memory the unit is for, after the emulator.
%% 3: a group of units, each with its slot, functions and BEAM.
-define(FORMAT, 3).
%% Generous for a real unit (the unkernel kernel's 2,604 functions are 33 MB)
%% and a bound on what a read of a planted file can allocate.
-define(MAX_BYTES, (512 bsl 20)).
%% One unit holds at most this many functions (`wasm_core`'s name pool).
-define(MAX_FUNCTIONS, 4096).
%% A group has at most this many units, and a unit's slot is one of the
%% slots that take any unit (`wasm_code_slots`).
-define(MAX_UNITS, 8).
-define(MAX_SLOT, 63).

-type unit() :: #{hash := <<_:256>>,
                  abi := 0..65535,
                  quality := baseline | full,
                  emulator := emu | jit,
                  memory := wasm_memory:kind(),
                  otp := binary(),
                  version := binary(),
                  architecture := binary(),
                  request := <<_:256>>,
                  units := [part(), ...]}.
-type part() :: #{slot := 0..63,
                  functions := [non_neg_integer()],
                  beam := binary()}.
-export_type([unit/0, part/0]).

-doc "The largest unit file `decode/1` is asked to read, in bytes.".
-spec max_bytes() -> pos_integer().
max_bytes() -> ?MAX_BYTES.

-doc "The most functions one unit holds.".
-spec max_functions() -> pos_integer().
max_functions() -> ?MAX_FUNCTIONS.

-doc """
The machine generated code is for: its word size in bits and its byte order,
`<<"64-little">>` on the machines OTP's JIT runs on. A unit's `architecture`
field holds it, and `wasm_code_cache` keys on it.
""".
-spec machine() -> binary().
machine() ->
    Order = case <<1:16/native>> of
                <<1:16/little>> -> <<"little">>;
                _ -> <<"big">>
            end,
    <<(integer_to_binary(8 * erlang:system_info(wordsize)))/binary, "-",
      Order/binary>>.

-doc "What a unit records of the functions it was asked for.".
-spec request_digest(all | [non_neg_integer()]) -> <<_:256>>.
request_digest(all) -> crypto:hash(sha256, <<"all">>);
request_digest(L) when is_list(L) ->
    crypto:hash(sha256, << <<I:32>> || I <- lists:usort(L) >>).

-doc "A unit as the bytes of its file.".
-spec encode(unit()) -> binary().
encode(#{hash := <<_:256>> = Hash, abi := Abi, quality := Q,
         emulator := Emu, memory := Kind, otp := Otp, version := Vsn,
         architecture := Arch, request := <<_:256>> = Req, units := Units}) ->
    true = Units =/= [] andalso length(Units) =< ?MAX_UNITS,
    true = distinct([S || #{slot := S} <- Units]),
    Payload = <<Hash/binary, Abi:16, (quality(Q)):8, (emulator(Emu)):8,
                (memory(Kind)):8,
                (byte_size(Otp)):8, Otp/binary,
                (byte_size(Vsn)):8, Vsn/binary,
                (byte_size(Arch)):16, Arch/binary, Req/binary,
                (length(Units)):8,
                << <<(part(U))/binary>> || U <- Units >>/binary>>,
    <<?MAGIC, ?FORMAT:16, (byte_size(Payload)):32,
      (crypto:hash(sha256, Payload))/binary, Payload/binary>>.

part(#{slot := Slot, functions := Fs, beam := Beam}) ->
    true = Slot =< ?MAX_SLOT andalso length(Fs) =< ?MAX_FUNCTIONS
        andalso Fs =:= lists:usort(Fs),
    <<Slot:8, (length(Fs)):32, << <<F:32>> || F <- Fs >>/binary,
      (byte_size(Beam)):32, Beam/binary>>.

-doc """
The unit a file holds, or why it cannot be one.

`format` is a file of another format version; `corrupt` is anything else
wrong with it: magic, length, digest, or a field out of range.
""".
-spec decode(binary()) -> {ok, unit()} | {miss, corrupt | format}.
decode(<<?MAGIC, Format:16, _/binary>>) when Format =/= ?FORMAT ->
    {miss, format};
decode(<<?MAGIC, ?FORMAT:16, Len:32, Digest:32/binary, Payload/binary>>)
  when byte_size(Payload) =:= Len ->
    case crypto:hash(sha256, Payload) of
        Digest -> payload(Payload);
        _ -> {miss, corrupt}
    end;
decode(_) ->
    {miss, corrupt}.

payload(<<Hash:32/binary, Abi:16, Q:8, Emu:8, Kind:8, OL:8,
          Otp:OL/binary, VL:8, Vsn:VL/binary, AL:16, Arch:AL/binary,
          Req:32/binary, N:8, Rest/binary>>)
  when Q =< 1, Emu =< 1, (Kind =:= 0 orelse Kind =:= 2),
       N >= 1, N =< ?MAX_UNITS ->
    case parts(N, Rest, []) of
        {ok, Units} ->
            Slots = [S || #{slot := S} <- Units],
            Fs = lists:append([F || #{functions := F} <- Units]),
            case distinct(Slots) andalso distinct(Fs) of
                true ->
                    {ok, #{hash => Hash, abi => Abi, quality => quality(Q),
                           emulator => emulator(Emu),
                           memory => memory(Kind), otp => Otp,
                           version => Vsn, architecture => Arch,
                           request => Req, units => Units}};
                false ->
                    {miss, corrupt}
            end;
        error ->
            {miss, corrupt}
    end;
payload(_) ->
    {miss, corrupt}.

%% Exactly `N' units and nothing after them.
parts(0, <<>>, Acc) ->
    {ok, lists:reverse(Acc)};
parts(N, <<Slot:8, Count:32, Rest/binary>>, Acc)
  when N > 0, Slot =< ?MAX_SLOT, Count =< ?MAX_FUNCTIONS,
       byte_size(Rest) >= Count * 4 + 4 ->
    <<FBin:(Count * 4)/binary, Size:32, After/binary>> = Rest,
    Fs = [F || <<F:32>> <= FBin],
    case Size > 0 andalso byte_size(After) >= Size andalso ascending(Fs) of
        true ->
            <<Beam:Size/binary, More/binary>> = After,
            parts(N - 1, More,
                  [#{slot => Slot, functions => Fs, beam => Beam} | Acc]);
        false ->
            error
    end;
parts(_, _, _) ->
    error.

distinct(L) -> length(L) =:= length(lists:usort(L)).

ascending([A, B | Rest]) when A < B -> ascending([B | Rest]);
ascending([_, _ | _]) -> false;
ascending(_) -> true.

quality(baseline) -> 0;
quality(full) -> 1;
quality(0) -> baseline;
quality(1) -> full.

emulator(emu) -> 0;
emulator(jit) -> 1;
emulator(0) -> emu;
emulator(1) -> jit.

%% 1 is reserved: a file that says it is refused as corrupt.
memory(words64) -> 0;
memory(native) -> 2;
memory(0) -> words64;
memory(2) -> native.

-doc """
The name of the unit file of a module file, for one kind of memory:
`m.wasm.unit`, or `m.wasm.native.unit` for a kind other than `words64`.
""".
-spec name(file:filename(), wasm_memory:kind()) -> file:filename().
name(File, words64) -> File ++ ".unit";
name(File, Kind) -> File ++ "." ++ atom_to_list(Kind) ++ ".unit".
