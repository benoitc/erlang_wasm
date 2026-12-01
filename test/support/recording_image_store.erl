-module(recording_image_store).
-moduledoc """
A `wasm_snapshot_storage` that keeps images in an ETS table and records every
call it answers, so a case can say a worker read its image from the storage
rather than from memory or a fresh capture.

The table is the test's: `new/0` makes it, owned by the caller, and the
setting is `{recording_image_store, #{table => T}}`. With `raise => true` in
the options every callback raises, for the case that a storage which fails
never fails a worker.
""".

-behaviour(wasm_snapshot_storage).

-export([get/2, put/3, delete/2, purge/1]).
-export([new/0, calls/1, images/1]).

-doc "A table for one case, owned by the caller.".
new() ->
    ets:new(?MODULE, [public, ordered_set]).

-doc "Every call answered so far, oldest first, as `{Fun, Answer}`.".
calls(T) ->
    [Call || {{call, _}, Call} <- ets:tab2list(T)].

-doc "The keys the table holds an image under.".
images(T) ->
    [Key || {{image, Key}, _} <- ets:tab2list(T)].

get(Key, Opts) ->
    T = table(Opts),
    record(T, get, case ets:lookup(T, {image, Key}) of
                       [{_, Bin}] -> {ok, Bin};
                       [] -> miss
                   end).

put(Key, Bin, Opts) ->
    T = table(Opts),
    true = ets:insert(T, {{image, Key}, Bin}),
    record(T, put, ok).

delete(Key, Opts) ->
    T = table(Opts),
    true = ets:delete(T, {image, Key}),
    record(T, delete, ok).

purge(Opts) ->
    T = table(Opts),
    true = ets:match_delete(T, {{image, '_'}, '_'}),
    record(T, purge, ok).

table(#{raise := true}) -> error(storage_down);
table(#{table := T}) -> T.

record(T, Fun, Answer) ->
    true = ets:insert(T, {{call, erlang:unique_integer([monotonic])},
                          {Fun, Answer}}),
    Answer.
