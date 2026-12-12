-module(wasi_dir_entries_SUITE).
-moduledoc """
A directory listing gives each entry the type `stat` gives it, without
stating each entry.

`read-directory` at 0.2 and 0.3 listed the names, then stated every one of
them to learn its type: a directory of 500 files cost 501 calls into the file
library. The native backend now takes the type the directory itself records
for each entry, and states only an entry whose type it does not record. Each
case compares every entry's type with `wasi_fs:stat(Root, Name, nofollow)` on
both backends, over a regular file, a directory, symlinks to each and to
nothing, a FIFO and a socket.
""".

-compile([export_all, nowarn_export_all]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

all() ->
    [each_entry_has_its_stat_type,
     a_0_2_listing_states_nothing_on_the_native_backend,
     a_0_3_listing_states_nothing_on_the_native_backend].

%% A short path: a socket's name is limited to about a hundred bytes, which a
%% Common Test directory is not.
init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(wasm),
    Root = "/tmp/wde-" ++ integer_to_list(erlang:unique_integer([positive])),
    ok = filelib:ensure_path(filename:join(Root, "sub")),
    ok = file:write_file(filename:join(Root, "file.txt"), <<"x">>),
    ok = file:make_symlink("file.txt", filename:join(Root, "to-file")),
    ok = file:make_symlink("sub", filename:join(Root, "to-dir")),
    ok = file:make_symlink("nowhere", filename:join(Root, "dangling")),
    [] = os:cmd("mkfifo " ++ filename:join(Root, "fifo")),
    {ok, Sock} = socket:open(local, stream, default),
    ok = socket:bind(Sock, #{family => local,
                             path => filename:join(Root, "sock")}),
    [{root, Root}, {sock, Sock} | Config].

end_per_suite(Config) ->
    _ = socket:close(?config(sock, Config)),
    _ = file:del_dir_r(?config(root, Config)),
    ok.

%% `wasi_fs:list_types/1' answers each entry with the type `stat' answers, on
%% both backends, and never `.' or `..'.
each_entry_has_its_stat_type(Config) ->
    on_each_backend(
      fun() ->
              {ok, Root} = wasi_fs:preopen(?config(root, Config)),
              {ok, Entries} = wasi_fs:list_types(Root),
              ?assertEqual(want(Root, Config), lists:sort(Entries)),
              ok = wasi_fs:forget(Root)
      end).

%% 0.2's `read-directory' and `dir_entries/1' answer the same entries, typed
%% as `stat' types them, and on the native backend without stating any.
a_0_2_listing_states_nothing_on_the_native_backend(Config) ->
    on_each_backend(
      fun() ->
              Dir = mount(Config),
              {{ok, Entries}, Stats} =
                  stats(fun() -> wasi_p2_filesystem:dir_entries(Dir) end),
              Want = typed(Config),
              ?assertEqual(Want, sorted(Entries)),
              {{ok, S}, _} =
                  stats(fun() -> wasi_p2_filesystem:read_directory(Dir) end),
              {ok, {dir_entries, Streamed}} = wasm_component:host_get(S),
              ?assertEqual(Want, sorted(Streamed)),
              native(fun() -> ?assertEqual(0, Stats) end)
      end).

%% 0.3's `read-directory' streams the same entries, with 0.3's type variant.
a_0_3_listing_states_nothing_on_the_native_backend(Config) ->
    on_each_backend(
      fun() ->
              Dir = mount(Config),
              {{S, F}, Stats} =
                  stats(fun() -> wasi_p3_filesystem:read_directory(Dir) end),
              {ok, Got} = wasm_async:host_read(S, 1000, 5000),
              ?assertEqual({ok, {ok, undefined}},
                           wasm_async:host_future_await(F, 5000)),
              Want = [#{~"name" => N, ~"type" => p3_type(T)}
                      || #{~"name" := N, ~"type" := T} <- typed(Config)],
              ?assertEqual(Want, sorted(Got)),
              native(fun() -> ?assertEqual(0, Stats) end)
      end).

%%% ------------------------------------------------------------- helpers ---

%% What `stat' says of each entry, without following a symlink.
want(Root, Config) ->
    {ok, Names} = file:list_dir(?config(root, Config)),
    lists:sort([{unicode:characters_to_binary(N),
                 case wasi_fs:stat(Root, unicode:characters_to_binary(N),
                                   nofollow) of
                     {ok, #{type := T}} -> T;
                     _ -> other
                 end} || N <- Names]).

%% The same as 0.2 names them, on the backend in use.
typed(Config) ->
    {ok, Root} = wasi_fs:preopen(?config(root, Config)),
    Want = [#{~"name" => N, ~"type" => p2_type(T)}
            || {N, T} <- want(Root, Config)],
    ok = wasi_fs:forget(Root),
    Want.

p2_type(directory) -> ~"directory";
p2_type(regular) -> ~"regular-file";
p2_type(symlink) -> ~"symbolic-link";
p2_type(_) -> ~"unknown".

p3_type(~"unknown") -> {~"other", none};
p3_type(T) -> {T, undefined}.

sorted(Entries) ->
    lists:sort(fun(#{~"name" := A}, #{~"name" := B}) -> A =< B end, Entries).

mount(Config) ->
    [{Dir, _} | _] = wasi_p2_filesystem:get_directories(
                       [{~"/", ?config(root, Config), false}]),
    Dir.

stats(Fun) ->
    MFA = {wasi_fs, stat, 3},
    {module, _} = code:ensure_loaded(wasi_fs),
    1 = erlang:trace_pattern(MFA, true, [call_count]),
    _ = erlang:trace_pattern(MFA, restart, [call_count]),
    try Fun() of
        R ->
            {call_count, N} = erlang:trace_info(MFA, call_count),
            {R, N}
    after
        _ = erlang:trace_pattern(MFA, false, [call_count])
    end.

native(Fun) ->
    case wasi_fs:backend() of
        native -> Fun();
        fallback -> ok
    end.

on_each_backend(Fun) ->
    Available = wasi_file_nif:available(),
    Available orelse ct:comment("fallback only: the file NIF is not loaded"),
    try
        _ = Available andalso Fun(),
        persistent_term:put({wasi_file_nif, available}, false),
        fallback = wasi_fs:backend(),
        Fun()
    after
        persistent_term:put({wasi_file_nif, available}, Available)
    end.
