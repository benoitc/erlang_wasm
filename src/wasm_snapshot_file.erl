-module(wasm_snapshot_file).
-moduledoc """
The on-disk form of an initialized runtime snapshot.

Encoding and decoding only: this module opens no file, resolves no module and
calls nothing that could reach the facade, so it stays outside the cycle
`wasm_architecture_SUITE` asserts on. What it takes and answers is a plain map
of an image's contents, which `wasm_snapshot` knows how to take apart and put
back together.

## Why not `term_to_binary/1`

For the reason the reaper's journal records: `binary_to_term/1` on a planted
file materialises atoms **before** any structural check can reject the record,
and the atom table is node-wide and never reclaimed. A snapshot lives in a
directory an embedder names, which is exactly where a planted file would go.

So the format is explicit, every field is validated on the way in, and an atom
is decoded through `binary_to_existing_atom/2`, which cannot create one.

## The shape

```text
"WASMIMG\\0" | u16 format | u32 image ABI | u32 payload length
sha256 of the payload, checked before a byte of it is used
payload: u8 codec | u32 uncompressed length | body
body: sections, each u8 tag, u32 length, contents
```

The digest covers the payload **as stored**, so a corrupt file is refused
before it is decompressed rather than after. The uncompressed length is checked
against a caller-supplied ceiling first, because `zlib:uncompress/1` on a
crafted three-megabyte stream is otherwise a multi-gigabyte allocation.

## What a reader must still not assume

A digest proves the bytes are the bytes that were written. It proves nothing
about **who** wrote them, and a snapshot is not code but guest state injected
into a live runtime, which is worse rather than better: a table slot holds a
function index, so a planted image is a call to a function the module never
exposed. `wasm_snapshot` checks every index against the module's own function
count on the way back in, and the directory is documented as being as trusted
as the release, in the same words `wasm_code_cache` uses.
""".

-include("wasm.hrl").

-export([encode/1, decode/2, limits/0, representable/2]).
-export([own_atoms/0]).
-export([format_version/0, image_abi/0]).
%% The pieces another file format is made of: the frame, one image's body,
%% and the value encoding. `wasm_component_image_file' is that format.
-export([frame/3, unframe/4, part_body/1, decode_part/3]).
-export([encode_value/1, decode_value/4]).

-type limits() :: #{stored := pos_integer(), inflated := pos_integer(),
                    depth := pos_integer(), nodes := pos_integer()}.
%% Where a decoded name may come from: any atom this node already has, or only
%% the names a table lists, by their bytes.
-type atoms() :: existing | #{binary() => atom()}.
-export_type([limits/0, atoms/0]).

%% Operator ceilings, generous for a real image (a started CPython is ~2.7 MB
%% stored / ~42 MB inflated) and tight against abuse. Bytes, then decode depth
%% and total decoded nodes; the two byte limits are capped to the 32-bit fields
%% the format actually has.
-define(DEF_STORED, (256 bsl 20)).            %% 256 MiB
-define(DEF_INFLATED, (1 bsl 30)).            %% 1 GiB
-define(DEF_DEPTH, 64).
-define(DEF_NODES, 16000000).
-define(U32_MAX, ((1 bsl 32) - 1)).

-define(MAGIC, "WASMIMG\0").
-define(MAGIC_SIZE, 8).
-define(FORMAT, 1).

%% Bumped by hand when the **value representation** or the set of parts
%% changes, exactly as `wasm_jit`'s `?ABI` is. Nothing derives it, and an image
%% written under a different one is a miss rather than an error.
-define(IMAGE_ABI, 1).

-define(CODEC_RAW, 0).
-define(CODEC_ZLIB, 1).

%% Below this an image is stored as it is: compressing a few hundred bytes
%% costs more than it saves and makes the file harder to look at.
-define(COMPRESS_ABOVE, 4096).

-define(S_HASH, 1).
-define(S_VERSION, 2).
-define(S_KEY, 3).
-define(S_SHAPE, 4).
-define(S_GLOBALS, 5).
-define(S_TABLES, 6).
-define(S_MEMS, 7).
-define(S_DROPPED, 8).
-define(S_HOOKS, 9).

%% A table is its list of entries or, decoded from a file, the same entries
%% packed (`untables/3').
-type parts() :: #{hash := binary(), version := binary(), key := term(),
                   shape := term(), globals := [term()],
                   tables := [[term()] | binary()],
                   mems := [map()], dropped := {map(), map()},
                   hooks := map()}.
-export_type([parts/0]).

-doc "The format this build writes. An older one is a miss, never an error.".
-spec format_version() -> pos_integer().
format_version() -> ?FORMAT.

-doc "The value-representation version, bumped by hand.".
-spec image_abi() -> pos_integer().
image_abi() -> ?IMAGE_ABI.

-doc """
The atoms the runtime's own values are made of, listed so that loading this
module interns them.

`unterm/1` decodes a name through `binary_to_existing_atom/2`, which is right:
nothing in a file may mint an atom. But "existing" is a property of the
emulator at that moment, and Erlang loads modules lazily, so without this the
answer depends on whether some unrelated module carrying the same literal
happened to have been loaded first.

That is not hypothetical. A CPython image holds `funcref` in its tables, and on
a node that had only started the application `binary_to_existing_atom(
<<"funcref">>, utf8)` raised `badarg`: the image was refused, `lookup/2` turned
the refusal into a miss as it must, and the worker spent 104 seconds capturing
a snapshot it already had on disk. `test/audit/ATTEMPTS.md` has that run.

Every name here is a literal in this module's source, so it is in this module's
atom table and exists from the moment the module is loaded -- which is before
it can decode anything. The set is exactly what `wasm_snapshot`'s `admissible`
admits, and the guarantee it restores is only about *these* names: an atom a
hook kept is still subject to existing already, because that one really does
come from outside.
""".
-spec own_atoms() -> [atom()].
own_atoms() ->
    [funcref, null, i31, nan, infinity, neg_infinity].

%%% --------------------------------------------------------------- encode ---

-spec encode(parts()) -> binary().
encode(Parts) ->
    frame(<<?MAGIC>>, ?IMAGE_ABI, body(Parts)).

-doc """
`Body` in the frame every image file has: `Magic` (eight bytes), the format,
`Abi`, the payload's length and digest, then the payload, compressed above
4 KiB.
""".
-spec frame(<<_:64>>, pos_integer(), iodata()) -> binary().
frame(Magic, Abi, Body0) ->
    Body = iolist_to_binary(Body0),
    {Codec, Stored} = compress(Body),
    Payload = <<Codec, (byte_size(Body)):32, Stored/binary>>,
    <<Magic/binary, ?FORMAT:16, Abi:32, (byte_size(Payload)):32,
      (crypto:hash(sha256, Payload))/binary, Payload/binary>>.

-doc "One image's body, as `encode/1` frames it.".
-spec part_body(parts()) -> binary().
part_body(Parts) ->
    body(Parts).

-doc "A value as an image holds it.".
-spec encode_value(term()) -> binary().
encode_value(V) ->
    term(V).

compress(Body) when byte_size(Body) > ?COMPRESS_ABOVE ->
    %% Level 1. A started CPython is 88.5% zero even after the runs are taken
    %% out of it, and the difference between levels is far smaller than the
    %% difference between compressing and not.
    {?CODEC_ZLIB, zlib:compress(Body)};
compress(Body) ->
    {?CODEC_RAW, Body}.

body(#{hash := Hash, version := Version, key := Key, shape := Shape,
       globals := Globals, tables := Tables, mems := Mems,
       dropped := Dropped, hooks := Hooks}) ->
    iolist_to_binary(
      [sect(?S_HASH, Hash),
       sect(?S_VERSION, Version),
       sect(?S_KEY, term(Key)),
       sect(?S_SHAPE, term(Shape)),
       sect(?S_GLOBALS, term(Globals)),
       sect(?S_TABLES, term(Tables)),
       sect(?S_MEMS, term([{maps:get(pages, M), maps:get(runs, M)}
                           || M <- Mems])),
       sect(?S_DROPPED, term(Dropped)),
       sect(?S_HOOKS, term(Hooks))]).

sect(Tag, Bin) -> [<<Tag, (byte_size(Bin)):32>>, Bin].

%% The value encoding. Every shape an image may hold and nothing else, which is
%% the same list `wasm_snapshot:admissible/2` enforces at capture: a value that
%% cannot be written here could not have been captured either.
term(I) when is_integer(I) -> <<0, (zigzag(I)):64>>;
term(F) when is_float(F)   -> <<1, F:64/float>>;
term(B) when is_binary(B)  -> <<2, (byte_size(B)):32, B/binary>>;
term(A) when is_atom(A)    -> N = atom_to_binary(A, utf8),
                              <<3, (byte_size(N)):16, N/binary>>;
term(L) when is_list(L)    -> <<4, (length(L)):32,
                                (iolist_to_binary([term(V) || V <- L]))/binary>>;
term(T) when is_tuple(T)   -> Vs = tuple_to_list(T),
                              <<5, (length(Vs)):32,
                                (iolist_to_binary([term(V) || V <- Vs]))/binary>>;
term(M) when is_map(M)     -> Ps = maps:to_list(M),
                              <<6, (length(Ps)):32,
                                (iolist_to_binary([[term(K), term(V)]
                                                   || {K, V} <- Ps]))/binary>>.

%% A 64-bit two's complement field would do, but zigzag keeps a small negative
%% number small, and most of what an image holds is small.
zigzag(I) when I >= 0 -> I * 2;
zigzag(I)             -> -I * 2 - 1.

unzigzag(U) when U band 1 =:= 0 -> U div 2;
unzigzag(U)                     -> -((U + 1) div 2).

%%% --------------------------------------------------------------- decode ---

-doc """
Read an image, or say why it is not one.

`Max` bounds the decompressed size and must come from the **module**, not from
the file: a length a planted file supplies is not a bound on anything.

Every failure is the same shape, and a caller is expected to treat all of them
as a miss rather than an error, which is what `wasm_code_cache` promises for
its own reads and does not deliver.
""".
-spec decode(binary(), limits()) ->
          {ok, parts()} | {error, wasm_error:error()}.
decode(Bin, Lim) ->
    case unframe(Bin, <<?MAGIC>>, ?IMAGE_ABI, Lim) of
        {ok, Body} ->
            case decode_part(Body, Lim, existing) of
                {ok, Parts, _Lim} -> {ok, Parts};
                {error, _} = E -> E
            end;
        {error, _} = E ->
            E
    end.

-doc """
The body inside a frame `frame/3` wrote with `Magic` and `Abi`, checked: the
format, the ABI, the stored and inflated sizes against `Lim`, the length and
the digest, before a byte of it is decompressed.
""".
-spec unframe(binary(), <<_:64>>, pos_integer(), limits()) ->
          {ok, binary()} | {error, wasm_error:error()}.
unframe(<<Magic:8/binary, Format:16, _Abi:32, _/binary>>, Magic, _Abi0, _Lim)
  when Format =/= ?FORMAT ->
    refuse(snapshot_format_unknown, ~"this image was written by another format",
           #{found => Format, expected => ?FORMAT});
unframe(<<Magic:8/binary, ?FORMAT:16, Abi:32, _/binary>>, Magic, Want, _Lim)
  when Abi =/= Want ->
    refuse(snapshot_abi_mismatch, ~"this image was written by another runtime",
           #{found => Abi, expected => Want});
unframe(<<Magic:8/binary, ?FORMAT:16, _Abi:32, Len:32, _Digest:32/binary,
          _Rest/binary>>, Magic, _Want, #{stored := Stored})
  when Len > Stored ->
    %% The stored payload is refused before it is read, on an operator ceiling
    %% rather than a length the file itself supplies.
    refuse(snapshot_too_large, ~"the image's stored payload exceeds the ceiling",
           #{claimed => Len, allowed => Stored});
unframe(<<Magic:8/binary, ?FORMAT:16, _Abi:32, Len:32, Digest:32/binary,
          Rest/binary>>, Magic, _Want, Lim) ->
    %% The length is checked before the payload is taken, so a truncated file
    %% is a refusal rather than a short digest over whatever arrived.
    case byte_size(Rest) of
        Len -> digest(Digest, Rest, Lim);
        Got -> refuse(snapshot_truncated, ~"the image is not its stated length",
                      #{expected => Len, got => Got})
    end;
unframe(_Other, _Magic, _Want, _Lim) ->
    refuse(snapshot_not_an_image, ~"this is not a snapshot image", #{}).

digest(Digest, Payload, Lim) ->
    case crypto:hash(sha256, Payload) of
        Digest -> payload(Payload, Lim);
        _      -> refuse(snapshot_corrupt, ~"the image does not match its digest",
                         #{})
    end.

payload(<<Codec, Raw:32, Stored/binary>>, #{inflated := Max})
  when Raw =< Max ->
    inflate(Codec, Stored, Raw);
payload(<<_Codec, Raw:32, _/binary>>, #{inflated := Max}) ->
    %% Refused **before** allocating, on the operator's inflated ceiling.
    refuse(snapshot_too_large, ~"the image's inflated size exceeds the ceiling",
           #{claimed => Raw, allowed => Max});
payload(_Other, _Lim) ->
    refuse(snapshot_not_an_image, ~"the image has no payload header", #{}).

inflate(?CODEC_RAW, Body, Raw) when byte_size(Body) =:= Raw ->
    {ok, Body};
inflate(?CODEC_ZLIB, Stored, Raw) ->
    %% Streamed rather than `zlib:uncompress/1', which would decompress the
    %% whole stream before its size was checked: an image can claim `Raw = 1'
    %% and ship a body that expands to gigabytes. Output is accumulated one
    %% bounded chunk at a time and abandoned the moment it would exceed the
    %% ceiling the caller already gated `Raw' against.
    Z = zlib:open(),
    try
        zlib:inflateInit(Z),
        stream_inflate(zlib:safeInflate(Z, Stored), Z, Raw, [], 0)
    catch _:_ ->
        refuse(snapshot_corrupt, ~"the image did not decompress", #{})
    after
        zlib:close(Z)
    end;
inflate(Codec, _Stored, _Raw) ->
    refuse(snapshot_codec_unknown, ~"this image uses a codec this build has not",
           #{codec => Codec}).

stream_inflate({continue, Out}, Z, Raw, Acc, N) ->
    N1 = N + iolist_size(Out),
    case N1 > Raw of
        true  -> refuse(snapshot_corrupt, decompress_length_msg(),
                        #{expected => Raw});
        false -> stream_inflate(zlib:safeInflate(Z, []), Z, Raw, [Acc, Out], N1)
    end;
stream_inflate({finished, Out}, _Z, Raw, Acc, _N) ->
    Body = iolist_to_binary([Acc, Out]),
    case byte_size(Body) =:= Raw of
        true  -> {ok, Body};
        false -> refuse(snapshot_corrupt, decompress_length_msg(),
                        #{expected => Raw})
    end.

-doc """
One image's body, as `part_body/1` gave it, with names taken as `Atoms` says.
Answers `Lim` with what is left of its node budget, so that several bodies in
one file share one budget.
""".
-spec decode_part(binary(), limits(), atoms()) ->
          {ok, parts(), limits()} | {error, wasm_error:error()}.
decode_part(Body, Lim, Atoms) ->
    sections(Body, #{}, Lim, Atoms).

-doc """
One value, with `Depth` levels of nesting and `Budget` nodes allowed and names
taken as `Atoms` says. Answers the bytes after it and the budget left.
""".
-spec decode_value(binary(), integer(), integer(), atoms()) ->
          {ok, term(), binary(), integer()} | {error, wasm_error:error()}.
decode_value(Bin, Depth, Budget, Atoms) ->
    unterm(Bin, Depth, Budget, Atoms).

%% `Lim` carries the decode depth ceiling and the remaining node budget, which
%% is spent **across all sections** so a wide value anywhere cannot exhaust the
%% heap regardless of how the bytes are split into sections.
sections(<<>>, Acc, Lim, _Atoms) ->
    case complete(Acc) of
        {ok, Parts} -> {ok, Parts, Lim};
        {error, _} = E -> E
    end;
sections(<<Tag, Len:32, Rest/binary>>, Acc, Lim, Atoms)
  when byte_size(Rest) >= Len ->
    <<Data:Len/binary, Tail/binary>> = Rest,
    case section(Tag, Data, Acc, Lim, Atoms) of
        {ok, Acc2, Lim2} -> sections(Tail, Acc2, Lim2, Atoms);
        {error, _} = E   -> E
    end;
sections(_Other, _Acc, _Lim, _Atoms) ->
    refuse(snapshot_corrupt, ~"a section runs past the end of the image", #{}).

%% A section whose key is already set is a duplicate: the image was built by
%% hand to have two of something, and taking the second silently would let it
%% smuggle a value past whatever validated the first.
section(Tag, Bin, Acc, Lim, Atoms) ->
    case key_for(Tag) of
        {unknown, _} = U ->
            refuse(snapshot_corrupt, ~"the image has an unknown section",
                   #{section => Tag, key => U});
        Key ->
            case maps:is_key(Key, Acc) of
                true ->
                    refuse(snapshot_corrupt, ~"the image has a duplicate section",
                           #{section => Tag});
                false ->
                    section_value(Tag, Key, Bin, Acc, Lim, Atoms)
            end
    end.

key_for(?S_HASH)    -> hash;
key_for(?S_VERSION) -> version;
key_for(?S_KEY)     -> key;
key_for(?S_SHAPE)   -> shape;
key_for(?S_GLOBALS) -> globals;
key_for(?S_TABLES)  -> tables;
key_for(?S_MEMS)    -> mems;
key_for(?S_DROPPED) -> dropped;
key_for(?S_HOOKS)   -> hooks;
key_for(Tag)        -> {unknown, Tag}.

section_value(?S_HASH, hash, <<Hash:32/binary>>, Acc, Lim, _Atoms) ->
    {ok, Acc#{hash => Hash}, Lim};
section_value(?S_HASH, hash, _Other, _Acc, _Lim, _Atoms) ->
    refuse(snapshot_corrupt, ~"the module hash is not 32 bytes", #{});
%% The version is raw section bytes, so it is a binary by construction.
section_value(?S_VERSION, version, Bin, Acc, Lim, _Atoms) ->
    {ok, Acc#{version => Bin}, Lim};
section_value(Tag, Key, Bin, Acc, #{depth := D, nodes := N} = Lim, Atoms) ->
    case value(Tag, Bin, D, N, Atoms) of
        {ok, V, <<>>, N2} -> {ok, Acc#{Key => V}, Lim#{nodes := N2}};
        {ok, _V, _R, _N2} -> refuse(snapshot_corrupt,
                                    ~"a section has trailing bytes",
                                    #{section => Tag});
        {error, _} = E    -> E
    end.

%% The tables section packs as it decodes; every other section is a plain value.
value(?S_TABLES, Bin, D, N, Atoms) -> untables(Bin, D, N, Atoms);
value(_Tag, Bin, D, N, Atoms)      -> unterm(Bin, D, N, Atoms).

complete(Acc) ->
    Want = [hash, version, key, shape, globals, tables, mems, dropped, hooks],
    case [K || K <- Want, not maps:is_key(K, Acc)] of
        [] -> mems_shaped(Acc);
        Missing -> refuse(snapshot_corrupt, ~"the image is missing a section",
                          #{missing => Missing})
    end.

%% `mems` is the one part whose inner shape the value encoding cannot express,
%% so it is checked here rather than trusted.
mems_shaped(#{mems := Mems} = Acc) ->
    case lists:all(fun({P, Rs}) when is_integer(P), P >= 0, is_list(Rs) ->
                           lists:all(fun({O, B}) -> is_integer(O) andalso O >= 0
                                                    andalso is_binary(B);
                                        (_) -> false
                                     end, Rs);
                      (_) -> false
                   end, Mems) of
        true ->
            {ok, Acc#{mems => [#{pages => P, runs => Rs} || {P, Rs} <- Mems]}};
        false ->
            refuse(snapshot_corrupt, ~"a memory in the image is malformed", #{})
    end;
mems_shaped(_Acc) ->
    refuse(snapshot_corrupt, ~"the image has no memories section", #{}).

%% `Depth' is how much nesting is still allowed and `Budget' how many decoded
%% nodes remain: a small but deeply nested term cannot exhaust the stack, and a
%% shallow but very wide collection cannot exhaust the heap, even though both
%% fit under the inflated-bytes ceiling.
unterm(_Bin, Depth, _Budget, _Atoms) when Depth =< 0 ->
    refuse(snapshot_too_deep, ~"the image nests deeper than allowed", #{});
unterm(_Bin, _Depth, Budget, _Atoms) when Budget =< 0 ->
    refuse(snapshot_too_many_nodes, ~"the image decodes to more nodes than allowed",
           #{});
unterm(<<0, U:64, R/binary>>, _D, Budget, _Atoms) ->
    {ok, unzigzag(U), R, Budget - 1};
unterm(<<1, F:64/float, R/binary>>, _D, Budget, _Atoms) ->
    {ok, F, R, Budget - 1};
unterm(<<2, L:32, B:L/binary, R/binary>>, _D, Budget, _Atoms) ->
    {ok, B, R, Budget - 1};
unterm(<<3, L:16, N:L/binary, R/binary>>, _D, Budget, Atoms) ->
    case name(N, Atoms) of
        {ok, A} -> {ok, A, R, Budget - 1};
        error -> refuse(snapshot_unknown_atom, unknown_atom_msg(), #{name => N})
    end;
unterm(<<4, N:32, R/binary>>, D, Budget, Atoms) ->
    collect(N, R, [], fun(Vs) -> Vs end, D - 1, Budget - 1, Atoms);
unterm(<<5, N:32, R/binary>>, D, Budget, Atoms) ->
    collect(N, R, [], fun list_to_tuple/1, D - 1, Budget - 1, Atoms);
unterm(<<6, N:32, R/binary>>, D, Budget, Atoms) ->
    collect(N * 2, R, [], fun pairs/1, D - 1, Budget - 1, Atoms);
unterm(_Other, _D, _Budget, _Atoms) ->
    refuse(snapshot_corrupt, no_encoding_msg(), #{}).

%% **Existing only, or only the table's.** A name this node has never seen is
%% refused rather than interned: the atom table is node-wide and never
%% reclaimed, and a file in a directory is exactly where a guest-shaped name
%% would be planted. A table goes further and refuses a name that exists but is
%% not one this format writes.
%%
%% `own_atoms/0' below is why "existing" is not a lottery for the names the
%% runtime itself writes.
name(N, existing) ->
    try {ok, binary_to_existing_atom(N, utf8)}
    catch error:badarg -> error
    end;
name(N, Table) when is_map(Table) ->
    maps:find(N, Table).

%% **Tables are packed as they are read.** A funcref table on disk is a list
%% of `null' and `{funcref, self, F}', and decoding it as terms built that
%% list in the caller only for `wasm_snapshot' to pack it into one binary
%% straight after: for QuickJS that list was most of a load's garbage. A table
%% whose every entry has exactly one of those two encodings, with `F' a
%% non-negative index below the null word, becomes the packed binary
%% `wasm_snapshot' would have built, one 32-bit word per entry
%% (`?NULL_FUNC_WORD' for `null'). `F' is checked against the module's function
%% count later, by `wasm_snapshot:from_parts/3', which is the first place that
%% knows it. From OTP 29.2, where the compiler no longer appends in place,
%% each append leaves a few words of garbage, so entries are appended four at
%% a time (`packed/4'): about a word and a third an entry, none of it live
%% for long. `wasm_snapshot_SUITE:a_file_table_is_packed_without_a_list'
%% bounds what the decode keeps live, and
%% `a_packed_table_allocates_under_two_words_a_slot' what it allocates.
%%
%% Anything else, and any table the depth or node limit would refuse, is
%% decoded by `unterm/3' from its first byte, so its value and every refusal
%% are exactly what they were. The packed path spends the node budget the term
%% path would: one for the list, one for a `null', four for a funcref tuple.
%% The packed path matches `null', `funcref' and `self' by their bytes, and a
%% table of names refuses no packed table only because those three are in every
%% table a caller gives.
untables(<<4, N:32, R/binary>>, D, Budget, Atoms) when D > 0, Budget > 0 ->
    untables(N, R, [], D - 1, Budget - 1, Atoms);
untables(Bin, D, Budget, Atoms) ->
    unterm(Bin, D, Budget, Atoms).

untables(_N, _R, _Acc, _D, Budget, _Atoms) when Budget =< 0 ->
    refuse(snapshot_too_many_nodes,
           ~"the image decodes to more nodes than allowed", #{});
untables(0, R, Acc, _D, Budget, _Atoms) ->
    {ok, lists:reverse(Acc), R, Budget};
untables(N, R, Acc, D, Budget, Atoms) ->
    case untable(R, D, Budget, Atoms) of
        {ok, T, R2, Budget2} ->
            untables(N - 1, R2, [T | Acc], D, Budget2, Atoms);
        {error, _} = E ->
            E
    end.

%% A table nests three deep (the list, a tuple, its fields), so the packed path
%% needs that much depth. It stops where the budget runs out, as the term path
%% does, and leaves the refusal to it; a table that ends with the budget at
%% zero is refused by `untables/5', as the term path's list refuses it.
untable(<<4, N:32, R/binary>> = Bin, D, Budget, Atoms) when D >= 3 ->
    case packed(R, N, <<>>, Budget - 1) of
        {ok, _Packed, _R2, _Budget2} = Ok -> Ok;
        declined                          -> unterm(Bin, D, Budget, Atoms)
    end;
untable(Bin, D, Budget, Atoms) ->
    unterm(Bin, D, Budget, Atoms).

%% The bytes first, so the match carries from one entry to the next without a
%% sub-binary each. Up to three words wait in arguments (`packed/5' to
%% `packed/7') and go into the binary four at a time: up to OTP 29.1 the
%% compiler appends in place, and from 29.2, where each append builds a
%% binary term, a quarter of the appends leave a quarter of the garbage: a
%% table of 20,000 slots decodes in 0.68 of the time (`PERF.md', "Reads built
%% by a comprehension", D-20).
-define(NULL_ENTRY(R), <<3, 4:16, "null", R/binary>>).
-define(SELF_ENTRY(U, R),
        <<5, 3:32, 3, 7:16, "funcref", 3, 4:16, "self", 0, U:64, R/binary>>).
-define(SELF_OK(U), U band 1 =:= 0, U bsr 1 < ?NULL_FUNC_WORD).

packed(?NULL_ENTRY(R), N, Acc, B) when N > 0, B > 0 ->
    packed(R, N - 1, Acc, B - 1, ?NULL_FUNC_WORD);
packed(?SELF_ENTRY(U, R), N, Acc, B) when N > 0, B > 0, ?SELF_OK(U) ->
    packed(R, N - 1, Acc, B - 4, U bsr 1);
packed(R, 0, Acc, B) ->
    {ok, Acc, R, B};
packed(_R, _N, _Acc, _B) ->
    declined.

packed(?NULL_ENTRY(R), N, Acc, B, W1) when N > 0, B > 0 ->
    packed(R, N - 1, Acc, B - 1, W1, ?NULL_FUNC_WORD);
packed(?SELF_ENTRY(U, R), N, Acc, B, W1) when N > 0, B > 0, ?SELF_OK(U) ->
    packed(R, N - 1, Acc, B - 4, W1, U bsr 1);
packed(R, 0, Acc, B, W1) ->
    {ok, <<Acc/binary, W1:32>>, R, B};
packed(_R, _N, _Acc, _B, _W1) ->
    declined.

packed(?NULL_ENTRY(R), N, Acc, B, W1, W2) when N > 0, B > 0 ->
    packed(R, N - 1, Acc, B - 1, W1, W2, ?NULL_FUNC_WORD);
packed(?SELF_ENTRY(U, R), N, Acc, B, W1, W2) when N > 0, B > 0, ?SELF_OK(U) ->
    packed(R, N - 1, Acc, B - 4, W1, W2, U bsr 1);
packed(R, 0, Acc, B, W1, W2) ->
    {ok, <<Acc/binary, W1:32, W2:32>>, R, B};
packed(_R, _N, _Acc, _B, _W1, _W2) ->
    declined.

packed(?NULL_ENTRY(R), N, Acc, B, W1, W2, W3) when N > 0, B > 0 ->
    packed(R, N - 1, <<Acc/binary, W1:32, W2:32, W3:32, ?NULL_FUNC_WORD:32>>,
           B - 1);
packed(?SELF_ENTRY(U, R), N, Acc, B, W1, W2, W3)
  when N > 0, B > 0, ?SELF_OK(U) ->
    packed(R, N - 1, <<Acc/binary, W1:32, W2:32, W3:32, (U bsr 1):32>>,
           B - 4);
packed(R, 0, Acc, B, W1, W2, W3) ->
    {ok, <<Acc/binary, W1:32, W2:32, W3:32>>, R, B};
packed(_R, _N, _Acc, _B, _W1, _W2, _W3) ->
    declined.

%% Adjacent sigils do not concatenate, and a message long enough to want two
%% lines is clearer as its own function anyway.
decompress_length_msg() ->
    <<"the image did not decompress to its stated length">>.

unknown_atom_msg() ->
    <<"the image names an atom this node does not have">>.

no_encoding_msg() ->
    <<"the image holds a value this format has no encoding for">>.

collect(_N, _R, _Acc, _Done, _D, Budget, _Atoms) when Budget =< 0 ->
    refuse(snapshot_too_many_nodes, ~"the image decodes to more nodes than allowed",
           #{});
collect(0, R, Acc, Done, _D, Budget, _Atoms) ->
    {ok, Done(lists:reverse(Acc)), R, Budget};
collect(N, R, Acc, Done, D, Budget, Atoms) ->
    case unterm(R, D, Budget, Atoms) of
        {ok, V, R2, Budget2} ->
            collect(N - 1, R2, [V | Acc], Done, D, Budget2, Atoms);
        {error, _} = E ->
            E
    end.

pairs(Vs) -> maps:from_list(pairs_(Vs)).

pairs_([]) -> [];
pairs_([K, V | Rest]) -> [{K, V} | pairs_(Rest)].

%% The four ceilings, from app env, validated: a malformed value is a named
%% refusal rather than a silent default or a raise out of the public API. The
%% byte limits are clamped to the 32-bit length fields the format has, so a
%% ceiling can never authorise a size the format cannot even represent.
-spec limits() -> {ok, limits()} | {error, wasm_error:error()}.
limits() ->
    Read = [{stored, max_snapshot_stored_bytes, ?DEF_STORED, ?U32_MAX},
            {inflated, max_snapshot_inflated_bytes, ?DEF_INFLATED, ?U32_MAX},
            {depth, max_snapshot_decode_depth, ?DEF_DEPTH, infinity},
            {nodes, max_snapshot_decode_nodes, ?DEF_NODES, infinity}],
    lists:foldl(
      fun(_, {error, _} = E) -> E;
         ({Key, Env, Def, Cap}, {ok, Acc}) ->
              case one_limit(Env, Def, Cap) of
                  {ok, V}        -> {ok, Acc#{Key => V}};
                  {error, _} = E -> E
              end
      end, {ok, #{}}, Read).

one_limit(Env, Def, Cap) ->
    case application:get_env(wasm, Env, Def) of
        V when is_integer(V), V > 0 -> {ok, clamp(V, Cap)};
        Bad ->
            refuse(snapshot_config_invalid,
                   ~"a snapshot size ceiling is not a positive integer",
                   #{setting => Env, value => Bad})
    end.

clamp(V, infinity) -> V;
clamp(V, Cap)      -> min(V, Cap).

%% What `save_snapshot' checks before it writes: every value is representable in
%% the format (an integer that fits the 64-bit zigzag field, a length that fits
%% its 32-bit field, no improper list or unencodable term), and the encoded
%% payload and inflated body stay under the same ceilings load enforces. The
%% depth/node walk is the *same* one `decode' counts with, so the two sides
%% cannot drift.
-spec representable(parts(), limits()) -> ok | {error, wasm_error:error()}.
representable(#{key := Key, shape := Shape, globals := Gs, tables := Ts,
                dropped := Dropped, hooks := Hooks} = Parts,
             #{depth := D, nodes := N} = Lim) ->
    Values = [Key, Shape, Gs, Ts, Dropped, Hooks],
    case walk_terms(Values, D, N) of
        {error, _} = E -> E;
        ok             -> representable_size(Parts, Lim)
    end.

representable_size(Parts, #{stored := Stored, inflated := Inflated}) ->
    Body = body(Parts),
    Bsz = byte_size(Body),
    {_Codec, StoredBin} = compress(Body),
    Psz = 1 + 4 + byte_size(StoredBin),          %% codec + raw len + stored
    if
        Bsz > Inflated ->
            refuse(snapshot_too_large,
                   ~"the image's inflated size exceeds the ceiling",
                   #{size => Bsz, allowed => Inflated});
        Psz > Stored ->
            refuse(snapshot_too_large,
                   ~"the image's stored payload exceeds the ceiling",
                   #{size => Psz, allowed => Stored});
        true -> ok
    end.

walk_terms([], _D, _N) -> ok;
walk_terms([V | Rest], D, N) ->
    case walk_term(V, D, N) of
        {ok, N2}       -> walk_terms(Rest, D, N2);
        {error, _} = E -> E
    end.

walk_term(_V, D, _N) when D =< 0 ->
    refuse(snapshot_too_deep, ~"the image nests deeper than allowed", #{});
walk_term(_V, _D, N) when N =< 0 ->
    refuse(snapshot_too_many_nodes,
           ~"the image decodes to more nodes than allowed", #{});
walk_term(I, _D, N) when is_integer(I) ->
    case I >= -(1 bsl 63) andalso I < (1 bsl 63) of
        true  -> {ok, N - 1};
        false -> refuse(snapshot_not_representable,
                        ~"an integer does not fit the format's 64-bit field",
                        #{value => I})
    end;
walk_term(F, _D, N) when is_float(F)  -> {ok, N - 1};
walk_term(B, _D, N) when is_binary(B) -> length_ok(byte_size(B), N);
walk_term(A, _D, N) when is_atom(A)   -> {ok, N - 1};
walk_term(L, D, N) when is_list(L)    ->
    case length_ok(length_proper(L), N) of
        {error, _} = E -> E;
        {ok, N1}       -> walk_children(L, D - 1, N1)
    end;
walk_term(T, D, N) when is_tuple(T)   ->
    Vs = tuple_to_list(T),
    case length_ok(length(Vs), N) of
        {error, _} = E -> E;
        {ok, N1}       -> walk_children(Vs, D - 1, N1)
    end;
walk_term(M, D, N) when is_map(M)     ->
    Ps = lists:append([[K, V] || {K, V} <- maps:to_list(M)]),
    case length_ok(maps:size(M), N) of
        {error, _} = E -> E;
        {ok, N1}       -> walk_children(Ps, D - 1, N1)
    end;
walk_term(_Other, _D, _N) ->
    refuse(snapshot_not_representable, no_encoding_msg(), #{}).

%% A proper list gives its length; an improper one is a term the format has no
%% encoding for and is refused by returning a sentinel that fails `length_ok'.
length_proper(L) ->
    try length(L) catch error:badarg -> improper end.

length_ok(improper, _N) ->
    refuse(snapshot_not_representable, ~"an improper list cannot be encoded", #{});
length_ok(Len, _N) when Len > ?U32_MAX ->
    refuse(snapshot_not_representable,
           ~"a collection is longer than the format's 32-bit field",
           #{length => Len});
length_ok(_Len, N) -> {ok, N - 1}.

walk_children([], _D, N) -> {ok, N};
walk_children([V | Rest], D, N) ->
    case walk_term(V, D, N) of
        {ok, N2}       -> walk_children(Rest, D, N2);
        {error, _} = E -> E
    end.

refuse(Kind, Msg, Ctx) ->
    {error, #{class => malformed, kind => Kind, msg => Msg, ctx => Ctx}}.
