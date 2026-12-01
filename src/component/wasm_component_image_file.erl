-module(wasm_component_image_file).
-moduledoc """
The on-disk form of a component image.

Encoding and decoding only, as `wasm_snapshot_file` is for an image of an
instance on its own: this module resolves no module and no component. What it
takes and answers is a plain map of the image's contents; `wasm_component`
takes an image apart into it and puts one back together from it, against the
component the caller names.

## The shape

```text
"WASMCIM\\0" | u16 format | u32 component image ABI | u32 length | sha256
payload: u8 codec | u32 inflated length | body, as a core image file's
body: sections, each u8 tag, u32 length, contents
  1 the core image ABI     u32
  2 the component          sha256 of its bytes
  3 version                bytes
  4 key                    one value
  5 options                u32 count, then u8 code and one value each
  6 counters               u32 next host handle, u32 next async handle
  7 host entries           u32 count, then u32 handle and an origin each
  8 tree                   one node
node: u8 0, u32 count, then u32 child index and a node each   (composed)
    | u8 1, u8 path, the guest's table, its parts              (component)
guest: u32 next handle, u32 count, then u32 handle, a type, i64 rep each
type:  u8 0 and a u32 type index | u8 1 imported | u8 2 undefined
parts: u32 count, then u32 length and a core image body each, in build order
```

## Every name comes from a table here

A core image file takes a name as any atom the node already has. This one
takes only the names its tables list, by their bytes: the values an image
holds (T1), the values an option may have (T2), the origins a host entry may
have (T3, each with the tag it implies) and the options an image may keep
(T4, each with its domain). A name that exists on the node but is not in the
table is refused all the same, and what a file cannot say (an origin a host
of its own made up, an option it does not list, a key holding another atom)
refuses the save rather than being written.
""".

-export([encode/1, decode/2, abi/0]).
-export([value_atoms/0]).

-export_type([contents/0, tree/0]).

-define(MAGIC, "WASMCIM\0").

%% Bumped by hand when what this file holds changes, as the core image ABI is.
%% A file written under another one is a miss.
-define(ABI, 1).

-define(S_CORE_ABI, 1).
-define(S_COMPONENT, 2).
-define(S_VERSION, 3).
-define(S_KEY, 4).
-define(S_OPTS, 5).
-define(S_COUNTERS, 6).
-define(S_HOST, 7).
-define(S_TREE, 8).

-define(U32_MAX, 16#FFFFFFFF).

-type guest() :: {pos_integer(),
                  [{pos_integer(), wasm_resources:rt(), integer()}]}.
-type tree() :: {composed, #{non_neg_integer() => tree()}}
              | {component, single | linked, guest(),
                 [wasm_snapshot_file:parts()]}.
-type contents() :: #{component := <<_:256>>, version := binary(),
                      key := term(), opts := map(),
                      counters := #{host_next := pos_integer(),
                                    async_next := non_neg_integer()},
                      host := [{pos_integer(), atom(), term()}],
                      tree := tree()}.

-doc "The component image ABI this build writes.".
-spec abi() -> pos_integer().
abi() -> ?ABI.

%%% --------------------------------------------------------------- tables ---

-doc """
T1: the names a value in a component image may hold, a core part's included.
""".
-spec value_atoms() -> [atom()].
value_atoms() ->
    [null, funcref, self, sibling, i31, nan, infinity, neg_infinity, true,
     false, undefined].

%% T2: the names an option's value may be.
option_atoms() -> [infinity, true, false].

%% T3: each origin a host entry may have, its code, and the tag the entry made
%% from it has. A preopen carries its guest name.
origin_code({stdio, stdin})  -> {ok, 1, input_stream};
origin_code({stdio, stdout}) -> {ok, 2, output_stream};
origin_code({stdio, stderr}) -> {ok, 3, output_stream};
origin_code({preopen, Name}) when is_binary(Name) -> {ok, 4, fs_dir};
origin_code(_)               -> error.

%% T4: each option an image keeps, its code and its domain. `wasm_limits'
%% checks the limits among them again once they are read back.
option(1) -> {fuel, fun pos_or_infinity/1};
option(2) -> {timeout, fun pos_or_infinity/1};
option(3) -> {max_depth, fun pos/1};
option(4) -> {max_memory_pages, fun non_neg_or_infinity/1};
option(5) -> {max_host_calls, fun non_neg_or_infinity/1};
option(6) -> {max_heap_words, fun pos/1};
option(7) -> {resource_limit, fun pos_or_infinity/1};
option(8) -> {compile, fun is_boolean/1};
option(_) -> error.

option_code(Key) ->
    case [C || C <- lists:seq(1, 8), element(1, option(C)) =:= Key] of
        [C] -> {ok, C};
        [] -> error
    end.

%% Options rebuilt at load rather than kept: `snapshotable' is what made the
%% image, and a file is read through the module cache. The key and the hooks
%% are given again with every restore.
rebuilt(snapshotable) -> true;
rebuilt(loader) -> true;
rebuilt(snapshot_hooks) -> true;
rebuilt(compatibility_key) -> true;
rebuilt(_) -> false.

pos(V) -> is_integer(V) andalso V > 0.
pos_or_infinity(V) -> V =:= infinity orelse pos(V).
non_neg_or_infinity(V) -> V =:= infinity orelse (is_integer(V) andalso V >= 0).

table(Atoms) -> maps:from_list([{atom_to_binary(A), A} || A <- Atoms]).

%%% --------------------------------------------------------------- encode ---

-doc """
A component image's contents as a file, or why they cannot be one.

Refuses what the format cannot say, before anything is written: an option it
does not keep, a value outside an option's domain, an origin outside its
table or with another tag than its origin implies, a key or a part value
holding a name outside T1, a number past its field, and a file past the
ceilings `wasm_snapshot_file:limits/0` reads.
""".
-spec encode(contents()) -> {ok, binary()} | {error, wasm_error:error()}.
encode(Contents) ->
    try
        Body = iolist_to_binary(body(Contents)),
        {ok, Lim} = ok_or_refused(wasm_snapshot_file:limits()),
        Framed = wasm_snapshot_file:frame(<<?MAGIC>>, ?ABI, Body),
        ok = fits(Body, Framed, Lim),
        {ok, Framed}
    catch
        throw:{refused, E} -> {error, E}
    end.

body(#{component := <<_:256>> = Component, version := Version, key := Key,
       opts := Opts, counters := #{host_next := HostNext,
                                   async_next := AsyncNext},
       host := Host, tree := Tree}) when is_binary(Version) ->
    ok = names_in(Key, value_atoms()),
    [sect(?S_CORE_ABI, <<(wasm_snapshot_file:image_abi()):32>>),
     sect(?S_COMPONENT, Component),
     sect(?S_VERSION, Version),
     sect(?S_KEY, value(Key)),
     sect(?S_OPTS, opts_bin(Opts)),
     sect(?S_COUNTERS, <<(u32(HostNext)):32, (u32(AsyncNext)):32>>),
     sect(?S_HOST, host_bin(Host)),
     sect(?S_TREE, node_bin(Tree))];
body(_Other) ->
    unrepresentable(~"the image's contents are not a component image", #{}).

sect(Tag, Bin) -> [<<Tag, (byte_size(Bin)):32>>, Bin].

opts_bin(Opts) when is_map(Opts) ->
    Kept = lists:sort(
             [begin
                  {ok, Code} = option_or_refused(K),
                  {_, Domain} = option(Code),
                  Domain(V) orelse
                      unrepresentable(
                        ~"an option's value is outside its domain",
                        #{option => K}),
                  {Code, V}
              end || K := V <- Opts, not rebuilt(K)]),
    iolist_to_binary([<<(length(Kept)):32>>
                      | [<<Code, (value(V))/binary>> || {Code, V} <- Kept]]);
opts_bin(_Other) ->
    unrepresentable(~"the image's options are not a map", #{}).

option_or_refused(K) ->
    case option_code(K) of
        {ok, C} -> {ok, C};
        error -> unrepresentable(~"an option a component image does not keep",
                                 #{option => K})
    end.

host_bin(Host) when is_list(Host) ->
    iolist_to_binary([<<(length(Host)):32>> | [host_entry(E) || E <- Host]]);
host_bin(_Other) ->
    unrepresentable(~"the image's host entries are not a list", #{}).

host_entry({H, Tag, Origin}) ->
    case origin_code(Origin) of
        {ok, Code, Tag} ->
            [<<(u32(H)):32, Code>> | origin_rest(Origin)];
        _ ->
            unrepresentable(~"a host entry has an origin a file cannot hold",
                            #{tag => Tag})
    end;
host_entry(_Other) ->
    unrepresentable(~"a host entry is malformed", #{}).

origin_rest({preopen, Name}) -> [<<(u32(byte_size(Name))):32>>, Name];
origin_rest(_) -> [].

node_bin({composed, Children}) when is_map(Children) ->
    iolist_to_binary(
      [<<0, (u32(map_size(Children))):32>>
       | [[<<(u32(N)):32>>, node_bin(T)]
          || {N, T} <- lists:sort(maps:to_list(Children))]]);
node_bin({component, Path, {Next, Entries}, Parts})
  when is_list(Entries), is_list(Parts) ->
    PathCode = case Path of
                   single -> 0;
                   linked -> 1;
                   _ -> unrepresentable(~"a component node has no path", #{})
               end,
    iolist_to_binary(
      [<<1, PathCode, (u32(Next)):32, (u32(length(Entries))):32>>,
       [guest_entry(E) || E <- Entries],
       <<(u32(length(Parts))):32>>,
       [part_bin(P) || P <- Parts]]);
node_bin(_Other) ->
    unrepresentable(~"a node of the image's tree is malformed", #{}).

guest_entry({H, Rt, Rep}) when is_integer(Rep), Rep >= -(1 bsl 63),
                               Rep < 1 bsl 63 ->
    [<<(u32(H)):32>>, rt_bin(Rt), <<Rep:64/signed>>];
guest_entry(_Other) ->
    unrepresentable(~"a guest resource is malformed", #{}).

rt_bin(Rt) when is_integer(Rt) -> <<0, (u32(Rt)):32>>;
rt_bin(imported) -> <<1>>;
rt_bin(undefined) -> <<2>>;
rt_bin(_Other) ->
    unrepresentable(~"a guest resource has a type a file cannot hold", #{}).

part_bin(Parts) ->
    ok = part_names(Parts),
    Body = wasm_snapshot_file:part_body(Parts),
    [<<(u32(byte_size(Body))):32>>, Body].

%% A part's values may hold only T1's names. The hooks of a part are empty and
%% its key is `undefined', but a hand-made map could hold anything.
part_names(#{key := K, shape := S, globals := Gs, tables := Ts,
             dropped := D, hooks := H}) ->
    lists:foreach(fun(V) -> ok = names_in(V, value_atoms()) end,
                  [K, S, Gs, [T || T <- Ts, is_list(T)], D, H]);
part_names(_Other) ->
    unrepresentable(~"a part is malformed", #{}).

names_in(A, Table) when is_atom(A) ->
    case lists:member(A, Table) of
        true -> ok;
        false -> unrepresentable(~"a value holds a name a file cannot hold",
                                 #{name => A})
    end;
names_in(L, Table) when is_list(L) ->
    lists:foreach(fun(V) -> names_in(V, Table) end, L);
names_in(T, Table) when is_tuple(T) -> names_in(tuple_to_list(T), Table);
names_in(M, Table) when is_map(M) ->
    names_in(lists:append([[K, V] || K := V <- M]), Table);
names_in(_Other, _Table) ->
    ok.

value(V) ->
    try wasm_snapshot_file:encode_value(V)
    catch error:_ -> unrepresentable(~"a value has no encoding", #{})
    end.

u32(N) when is_integer(N), N >= 0, N =< ?U32_MAX -> N;
u32(N) -> unrepresentable(~"a number does not fit its 32-bit field",
                          #{value => N}).

fits(Body, Framed, #{inflated := Inflated, stored := Stored}) ->
    if
        byte_size(Body) > Inflated ->
            refused(snapshot_too_large,
                    ~"the image's inflated size exceeds the ceiling",
                    #{size => byte_size(Body), allowed => Inflated});
        byte_size(Framed) > Stored ->
            refused(snapshot_too_large,
                    ~"the image's stored payload exceeds the ceiling",
                    #{size => byte_size(Framed), allowed => Stored});
        true ->
            ok
    end.

unrepresentable(Msg, Ctx) ->
    refused(snapshot_not_representable, Msg, Ctx).

%%% --------------------------------------------------------------- decode ---

-doc """
Read a component image file, or say why it is not one.

Checks what can be checked without the component: the frame and the ceilings
`Lim` sets, every section once and none unknown, every name from its table,
each option within its domain and the limits among them by `wasm_limits`,
every handle below the counter it was given from, and one depth and node
budget for the whole tree, its parts included. The caller checks the rest
against the component it names.
""".
-spec decode(binary(), wasm_snapshot_file:limits()) ->
          {ok, contents()} | {error, wasm_error:error()}.
decode(Bin, Lim) ->
    case wasm_snapshot_file:unframe(Bin, <<?MAGIC>>, ?ABI, Lim) of
        {ok, Body} ->
            try sections(Body, #{}, Lim)
            catch throw:{refused, E} -> {error, E}
            end;
        {error, _} = E ->
            E
    end.

sections(<<>>, Acc, _Lim) ->
    complete(Acc);
sections(<<Tag, Len:32, Rest/binary>>, Acc, Lim) when byte_size(Rest) >= Len ->
    <<Data:Len/binary, Tail/binary>> = Rest,
    Key = section_key(Tag),
    maps:is_key(Key, Acc) andalso
        corrupt(~"the image has a duplicate section", #{section => Tag}),
    {V, Lim2} = section(Key, Data, Lim),
    sections(Tail, Acc#{Key => V}, Lim2);
sections(_Other, _Acc, _Lim) ->
    corrupt(~"a section runs past the end of the image", #{}).

section_key(?S_CORE_ABI) -> core_abi;
section_key(?S_COMPONENT) -> component;
section_key(?S_VERSION) -> version;
section_key(?S_KEY) -> key;
section_key(?S_OPTS) -> opts;
section_key(?S_COUNTERS) -> counters;
section_key(?S_HOST) -> host;
section_key(?S_TREE) -> tree;
section_key(Tag) ->
    corrupt(~"the image has an unknown section", #{section => Tag}).

section(core_abi, <<Abi:32>>, Lim) ->
    case wasm_snapshot_file:image_abi() of
        Abi -> {Abi, Lim};
        Want -> refused(snapshot_abi_mismatch,
                        ~"this image's parts were written by another runtime",
                        #{found => Abi, expected => Want})
    end;
section(component, <<C:32/binary>>, Lim) ->
    {C, Lim};
section(version, V, Lim) ->
    {V, Lim};
section(key, Bin, Lim) ->
    whole(one_value(Bin, Lim, table(value_atoms())));
section(opts, <<N:32, Rest/binary>>, Lim) ->
    whole(opts(N, Rest, #{}, Lim));
section(counters, <<HostNext:32, AsyncNext:32>>, Lim) when HostNext >= 1 ->
    {#{host_next => HostNext, async_next => AsyncNext}, Lim};
section(host, <<N:32, Rest/binary>>, Lim) ->
    whole(host(N, Rest, [], Lim));
section(tree, Bin, #{depth := D} = Lim) ->
    whole(node(Bin, D, Lim));
section(Key, _Bin, _Lim) ->
    corrupt(~"a section is malformed", #{section => Key}).

%% A section's bytes are its value's and nothing more.
whole({V, <<>>, Lim}) -> {V, Lim};
whole({_V, _Rest, _Lim}) -> corrupt(~"a section has trailing bytes", #{}).

one_value(Bin, #{depth := D, nodes := N} = Lim, Atoms) ->
    case wasm_snapshot_file:decode_value(Bin, D, N, Atoms) of
        {ok, V, Rest, N2} -> {V, Rest, Lim#{nodes := N2}};
        {error, E} -> throw({refused, E})
    end.

opts(0, Rest, Acc, Lim) ->
    case wasm_limits:validate(Acc) of
        ok -> {Acc, Rest, Lim};
        {error, _} -> invalid(~"the image's limits are not valid limits", #{})
    end;
opts(N, <<Code, Rest/binary>>, Acc, Lim) ->
    case option(Code) of
        error -> corrupt(~"the image keeps an option this build has not",
                         #{code => Code});
        {Key, Domain} ->
            maps:is_key(Key, Acc) andalso
                corrupt(~"the image keeps an option twice", #{option => Key}),
            {V, Rest2, Lim2} =
                one_value(Rest, spend(Lim), table(option_atoms())),
            Domain(V) orelse invalid(~"an option is outside its domain",
                                     #{option => Key}),
            opts(N - 1, Rest2, Acc#{Key => V}, Lim2)
    end;
opts(_N, _Rest, _Acc, _Lim) ->
    corrupt(~"the image's options are malformed", #{}).

host(0, Rest, Acc, Lim) ->
    {lists:reverse(Acc), Rest, Lim};
host(N, <<H:32, Code, Rest/binary>>, Acc, Lim) ->
    {Origin, Rest2} = origin(Code, Rest),
    {ok, Code, Tag} = origin_code(Origin),
    host(N - 1, Rest2, [{H, Tag, Origin} | Acc], spend(Lim));
host(_N, _Rest, _Acc, _Lim) ->
    corrupt(~"the image's host entries are malformed", #{}).

origin(1, Rest) -> {{stdio, stdin}, Rest};
origin(2, Rest) -> {{stdio, stdout}, Rest};
origin(3, Rest) -> {{stdio, stderr}, Rest};
origin(4, <<L:32, Name:L/binary, Rest/binary>>) -> {{preopen, Name}, Rest};
origin(Code, _Rest) ->
    corrupt(~"a host entry has an origin this build has not", #{code => Code}).

node(_Bin, Depth, _Lim) when Depth =< 0 ->
    refused(snapshot_too_deep, ~"the image nests deeper than allowed", #{});
node(<<0, N:32, Rest/binary>>, Depth, Lim) ->
    children(N, Rest, #{}, Depth - 1, spend(Lim));
node(<<1, PathCode, Next:32, N:32, Rest/binary>>, _Depth, Lim) when Next >= 1 ->
    Path = case PathCode of
               0 -> single;
               1 -> linked;
               _ -> corrupt(~"a component node has an unknown path", #{})
           end,
    {Entries, Rest2, Lim2} = guest(N, Next, Rest, [], spend(Lim)),
    {Parts, Rest3, Lim3} = parts(Rest2, Lim2),
    {{component, Path, {Next, Entries}, Parts}, Rest3, Lim3};
node(_Bin, _Depth, _Lim) ->
    corrupt(~"a node of the image's tree is malformed", #{}).

children(0, Rest, Acc, _Depth, Lim) ->
    {{composed, Acc}, Rest, Lim};
children(N, <<I:32, Rest/binary>>, Acc, Depth, Lim) ->
    maps:is_key(I, Acc) andalso
        corrupt(~"a composition names one child twice", #{child => I}),
    {T, Rest2, Lim2} = node(Rest, Depth, Lim),
    children(N - 1, Rest2, Acc#{I => T}, Depth, Lim2);
children(_N, _Rest, _Acc, _Depth, _Lim) ->
    corrupt(~"a composition's children are malformed", #{}).

%% Each handle once, each below the next one the table would give: a handle at
%% or past it would be given again to a resource made after the restore.
guest(0, _Next, Rest, Acc, Lim) ->
    {lists:reverse(Acc), Rest, Lim};
guest(N, Next, <<H:32, Rest/binary>>, Acc, Lim) when H >= 1, H < Next ->
    lists:keymember(H, 1, Acc) andalso
        corrupt(~"a guest resource handle is held twice", #{handle => H}),
    {Rt, Rest2} = rt(Rest),
    case Rest2 of
        <<Rep:64/signed, Rest3/binary>> ->
            guest(N - 1, Next, Rest3, [{H, Rt, Rep} | Acc], spend(Lim));
        _ ->
            corrupt(~"a guest resource is malformed", #{})
    end;
guest(_N, _Next, _Rest, _Acc, _Lim) ->
    invalid(~"a guest resource handle is not one its table gave", #{}).

rt(<<0, I:32, Rest/binary>>) -> {I, Rest};
rt(<<1, Rest/binary>>) -> {imported, Rest};
rt(<<2, Rest/binary>>) -> {undefined, Rest};
rt(_Other) -> corrupt(~"a guest resource has an unknown type", #{}).

parts(<<N:32, Rest/binary>>, Lim) ->
    parts(N, Rest, [], Lim);
parts(_Other, _Lim) ->
    corrupt(~"a component node's parts are malformed", #{}).

parts(0, Rest, Acc, Lim) ->
    {lists:reverse(Acc), Rest, Lim};
parts(N, <<L:32, Body:L/binary, Rest/binary>>, Acc, Lim) ->
    Atoms = table(value_atoms()),
    case wasm_snapshot_file:decode_part(Body, spend(Lim), Atoms) of
        {ok, P, Lim2} -> parts(N - 1, Rest, [P | Acc], Lim2);
        {error, E} -> throw({refused, E})
    end;
parts(_N, _Rest, _Acc, _Lim) ->
    corrupt(~"a part runs past the end of its node", #{}).

%% One node of the budget for each entry, option, node and part, so a file of
%% many small things is bounded as one of a few large ones is.
spend(#{nodes := N}) when N =< 1 ->
    refused(snapshot_too_many_nodes,
            ~"the image decodes to more nodes than allowed", #{});
spend(#{nodes := N} = Lim) ->
    Lim#{nodes := N - 1}.

complete(Acc) ->
    Want = [core_abi, component, version, key, opts, counters, host, tree],
    case [K || K <- Want, not maps:is_key(K, Acc)] of
        [] ->
            #{host := Host, counters := #{host_next := Next}} = Acc,
            Handles = [H || {H, _, _} <- Host],
            lists:all(fun(H) -> H >= 1 andalso H < Next end, Handles)
                andalso length(lists:usort(Handles)) =:= length(Handles)
                orelse invalid(~"a host handle is not one its counter gave",
                               #{}),
            {ok, maps:remove(core_abi, Acc)};
        Missing ->
            corrupt(~"the image is missing a section", #{missing => Missing})
    end.

%%% ---------------------------------------------------------------- errors ---

corrupt(Msg, Ctx) -> refused(snapshot_corrupt, Msg, Ctx).

invalid(Msg, Ctx) -> refused(snapshot_invalid_value, Msg, Ctx).

-spec refused(atom(), binary(), map()) -> no_return().
refused(Kind, Msg, Ctx) ->
    throw({refused, #{class => malformed, kind => Kind, msg => Msg,
                      ctx => Ctx}}).

ok_or_refused({ok, _} = Ok) -> Ok;
ok_or_refused({error, E}) -> throw({refused, E}).
