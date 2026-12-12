-module(wasi_file_stream_SUITE).
-moduledoc """
A file read through a stream reads it when the stream is read, and gives back
the descriptor it took when the stream ends or is dropped.

`read-via-stream` at 0.3, and at 0.2 on the fallback backend, used to read the
whole file when the stream was made: a guest that read a few bytes of a large
file paid for all of it. Each case runs on the native backend and on the
fallback, and counts the reads (`wasi_fs:pread/3`) and the closes
(`wasi_fs:close/1`) it makes. The guest cases use the `asynctasks` component,
whose `feed' and `chan' imports here give it a file stream.
""".

-compile([export_all, nowarn_export_all]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

-define(BIG, 4 * 1024 * 1024).
-define(CHUNK, 65536).

all() ->
    [opening_a_stream_reads_nothing,
     a_prefix_read_and_a_drop_read_one_chunk,
     a_whole_file_streams_byte_for_byte,
     a_read_past_the_last_offset_ends_with_invalid,
     a_directory_stream_ends_with_is_directory,
     a_guest_reads_a_file_stream_to_the_end,
     a_guest_drop_closes_the_copy,
     a_file_stream_reaches_a_sink_through_the_guest,
     a_0_2_stream_reads_lazily].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(wasm),
    Root = filename:join(?config(priv_dir, Config), "root"),
    ok = filelib:ensure_path(filename:join(Root, "sub")),
    Big = crypto:strong_rand_bytes(?BIG),
    ok = file:write_file(filename:join(Root, "big.bin"), Big),
    Small = crypto:strong_rand_bytes(300 * 1024 + 7),
    ok = file:write_file(filename:join(Root, "small.bin"), Small),
    {ok, Bin} = file:read_file(fixture()),
    [{root, Root}, {big, Big}, {small, Small}, {component, Bin} | Config].

end_per_suite(_Config) -> ok.

%%% ---------------------------------------------------------- 0.3, host ---

%% Making the stream reads nothing; the first read reads one chunk.
opening_a_stream_reads_nothing(Config) ->
    on_each_backend(
      fun() ->
              File = open(Config, ~"big.bin"),
              {{S, _F}, Made} = preads(fun() -> p3_stream(File, 0) end),
              ?assertEqual(0, Made),
              {{ok, Got}, First} = preads(fun() -> read(S, 64) end),
              ?assertEqual(binary:part(?config(big, Config), 0, 64), Got),
              ?assertEqual(1, First),
              ok = drop_stream(S),
              ok = drop(File)
      end).

%% A guest that reads 64 bytes of a 4 MiB file and drops the stream reads
%% one chunk, and the copy of the descriptor the stream took is closed by the
%% drop, after the descriptor itself was dropped. The status resolves.
a_prefix_read_and_a_drop_read_one_chunk(Config) ->
    on_each_backend(
      fun() ->
              File = open(Config, ~"big.bin"),
              Original = handle(File),
              {{S, F}, Made} = preads(fun() -> p3_stream(File, 0) end),
              {ok, Closed} = closes(fun() -> drop(File) end),
              ?assertEqual(1, Closed),
              {{ok, Got}, Read} = preads(fun() -> read(S, 64) end),
              ?assertEqual(binary:part(?config(big, Config), 0, 64), Got),
              ?assertEqual(1, Made + Read),
              {ok, CopyClosed} = closes(fun() -> drop_stream(S) end),
              ?assertEqual(1, CopyClosed),
              ?assertEqual({ok, {ok, undefined}}, status(F)),
              ?assert(closed(Original))
      end).

%% Read to the end, the stream gives back every byte, closes its copy at the
%% end of the file, before it is dropped, and resolves its status.
a_whole_file_streams_byte_for_byte(Config) ->
    on_each_backend(
      fun() ->
              File = open(Config, ~"big.bin"),
              {S, F} = p3_stream(File, 0),
              {{Got, Closed}, Reads} =
                  preads(fun() -> closes(fun() -> read_all(S) end) end),
              ?assert(?config(big, Config) =:= Got),
              ?assertEqual(1, Closed),
              ?assert(Reads =< ?BIG div ?CHUNK + 1, {reads, Reads}),
              ?assertEqual({ok, {ok, undefined}}, status(F)),
              ok = drop_stream(S),
              ok = drop(File)
      end).

%% An offset no file can have ends the stream with `invalid', as a value.
a_read_past_the_last_offset_ends_with_invalid(Config) ->
    on_each_backend(
      fun() ->
              File = open(Config, ~"big.bin"),
              {S, F} = p3_stream(File, 1 bsl 63),
              ?assertEqual(<<>>, read_all(S)),
              ?assertEqual({ok, {error, {~"invalid", undefined}}}, status(F)),
              ok = drop_stream(S),
              ok = drop(File)
      end).

%% A directory is not a byte stream: the stream ends at once and the status
%% says why.
a_directory_stream_ends_with_is_directory(Config) ->
    on_each_backend(
      fun() ->
              Dir = mount(Config),
              {S, F} = p3_stream(Dir, 0),
              ?assertEqual(<<>>, read_all(S)),
              ?assertEqual({ok, {error, {~"is-directory", undefined}}},
                           status(F))
      end).

%%% --------------------------------------------------------- 0.3, guest ---

%% `sum-feed' reads its stream 16 bytes at a time through `stream.read' and
%% answers the sum of the bytes. Making the stream read nothing.
a_guest_reads_a_file_stream_to_the_end(Config) ->
    on_each_backend(
      fun() ->
              Small = ?config(small, Config),
              Want = lists:sum(binary_to_list(Small)) band 16#FFFFFFFF,
              I = guest(Config, ~"small.bin"),
              {{ok, Sum}, _} =
                  preads(fun() ->
                                 wasm_component:call_async(
                                   I, ~"sum-feed", {[], u32}, [])
                         end),
              ?assertEqual(Want, Sum),
              ?assertEqual([0], made()),
              ok = wasm_component:destroy(I)
      end).

%% `drop-feed' drops its stream unread: nothing is read, and the copy is
%% closed while the descriptor the guest holds stays open.
a_guest_drop_closes_the_copy(Config) ->
    on_each_backend(
      fun() ->
              I = guest(Config, ~"small.bin"),
              {{{ok, 7}, Closed}, Reads} =
                  preads(fun() ->
                                 closes(fun() ->
                                                wasm_component:call_async(
                                                  I, ~"drop-feed", {[], u32},
                                                  [])
                                        end)
                         end),
              ?assertEqual(0, Reads),
              ?assertEqual(1, Closed),
              ?assertEqual([0], made()),
              ok = wasm_component:destroy(I)
      end).

%% `pipe' hands the stream `chan' makes to `drain', a sink: a file stream
%% reaches it whole, then its end.
a_file_stream_reaches_a_sink_through_the_guest(Config) ->
    on_each_backend(
      fun() ->
              Small = ?config(small, Config),
              I = guest(Config, ~"small.bin"),
              ?assertEqual({ok, byte_size(Small)},
                           wasm_component:call_async(I, ~"pipe", {[], u32},
                                                     [])),
              ?assert(Small =:= collect(<<>>)),
              receive eof -> ok after 0 -> ct:fail(no_eof) end,
              ?assertEqual([0], made()),
              ok = wasm_component:destroy(I)
      end).

%%% ----------------------------------------------------------------- 0.2 ---

%% 0.2's input stream reads one chunk a read on both backends, after the
%% descriptor is dropped, and closes its copy when it is dropped.
a_0_2_stream_reads_lazily(Config) ->
    on_each_backend(
      fun() ->
              File = open(Config, ~"big.bin"),
              Original = handle(File),
              {{ok, S}, Made} =
                  preads(fun() -> wasi_p2_filesystem:read_via_stream(File, 0)
                         end),
              ?assertEqual(0, Made),
              ok = drop(File),
              {{ok, Got}, Read} =
                  preads(fun() -> wasi_preview2:blocking_read_stream(S, 64)
                         end),
              ?assertEqual(binary:part(?config(big, Config), 0, 64), Got),
              ?assertEqual(1, Read),
              {ok, Closed} = closes(fun() -> drop_input(S) end),
              ?assertEqual(1, Closed),
              ?assert(closed(Original))
      end).

%%% ------------------------------------------------------------- helpers ---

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

mount(Config) ->
    [{Dir, _} | _] = wasi_p2_filesystem:get_directories(
                       [{~"/", ?config(root, Config), false}]),
    Dir.

open(Config, Name) ->
    {ok, File} = wasi_p2_filesystem:open_at(mount(Config), [], Name, [],
                                            [~"read"]),
    File.

drop(File) ->
    _ = wasi_p2_filesystem:fs_drop(File),
    ok.

handle(File) ->
    {ok, {fs_file, {H, _, _}}} = wasm_component:host_get(File),
    H.

%% Whether the file a handle was opened on is closed: a native handle's
%% descriptor, or the fallback's device.
closed({native, _} = H) -> wasi_fs:pread(H, 0, 1) =:= {error, 8};
closed(H) -> element(1, file:pread(element(2, H), 0, 1)) =:= error.

p3_stream(File, Off) -> wasi_p3_filesystem:read_via_stream(File, Off).

read(S, N) -> wasm_async:host_read(S, N, 5000).

read_all(S) -> read_all(S, []).

read_all(S, Acc) ->
    case read(S, ?CHUNK) of
        {ok, B} -> read_all(S, [B | Acc]);
        eof -> iolist_to_binary(lists:reverse(Acc))
    end.

status(F) -> wasm_async:host_future_await(F, 5000).

%% As the guest drops it.
drop_stream(S) ->
    {ok, []} = (wasm_async:builtin(stream_drop_readable, #{elem => u8}))(
                 #{}, [S]),
    ok.

drop_input(S) ->
    {ok, R} = wasm_component:host_get(S),
    ok = wasi_preview2:close_resource(R),
    _ = wasm_component:host_drop(S),
    ok.

preads(Fun) -> counted({wasi_fs, pread, 3}, Fun).

closes(Fun) -> counted({wasi_fs, close, 1}, Fun).

%% How many times `MFA' was called while `Fun' ran. Inside another count of
%% the same function, the difference, so the outer count is left running.
counted(MFA, Fun) ->
    {module, _} = code:ensure_loaded(element(1, MFA)),
    case erlang:trace_info(MFA, call_count) of
        {call_count, N0} when is_integer(N0) ->
            R = Fun(),
            {call_count, N1} = erlang:trace_info(MFA, call_count),
            {R, N1 - N0};
        _ ->
            1 = erlang:trace_pattern(MFA, true, [call_count]),
            _ = erlang:trace_pattern(MFA, restart, [call_count]),
            try Fun() of
                R ->
                    {call_count, N} = erlang:trace_info(MFA, call_count),
                    {R, N}
            after
                _ = erlang:trace_pattern(MFA, false, [call_count])
            end
    end.

%% The `asynctasks' component, its `feed' and `chan' giving it a stream over
%% `Name'. Each tells this process how many reads making the stream took.
guest(Config, Name) ->
    Test = self(),
    Stream = fun() ->
                     File = open(Config, Name),
                     {{S, _F}, Made} = preads(fun() -> p3_stream(File, 0) end),
                     Test ! {made, Made},
                     S
             end,
    {ok, I} = wasm_component:instantiate(?config(component, Config),
                                         imports(Stream),
                                         #{loader => compile}),
    I.

%% Every import the component has, as `wasm_component_async_tasks_SUITE'
%% gives them, with `feed' and `chan' made by `Stream'.
imports(Stream) ->
    Host = ~"local:tasks/host",
    Test = self(),
    #{{Host, ~"feed"} =>
          wasm_component:import_fun({[], {stream, u8}},
                                    fun([]) -> Stream() end),
      {Host, ~"chan"} =>
          wasm_component:import_fun({[], {stream, u8}},
                                    fun([]) -> Stream() end),
      {Host, ~"fut"} =>
          wasm_component:import_fun(
            {[], {future, u32}},
            fun([]) ->
                    {R, W} = wasm_async:host_future(u32),
                    ok = wasm_async:host_future_resolve(W, 42),
                    R
            end),
      {Host, ~"take"} =>
          wasm_component:import_fun(
            {[{stream, u8}], u32},
            fun([S]) ->
                    ok = wasm_async:host_sink(S, fun(_) -> ok end),
                    0
            end),
      {Host, ~"drain"} =>
          wasm_component:import_fun(
            {[{stream, u8}], {future, u32}},
            fun([S]) ->
                    {R, W} = wasm_async:host_future(u32),
                    Got = counters:new(1, []),
                    Sink = fun(eof) ->
                                   Test ! eof,
                                   wasm_async:host_future_resolve(
                                     W, counters:get(Got, 1));
                              (B) ->
                                   Test ! {bytes, B},
                                   counters:add(Got, 1, byte_size(B))
                           end,
                    ok = wasm_async:host_sink(S, Sink),
                    R
            end),
      {Host, ~"reenter"} =>
          wasm_component:import_fun({[], u32}, fun([]) -> 0 end)}.

made() ->
    receive {made, N} -> [N | made()]
    after 0 -> []
    end.

collect(Acc) ->
    receive {bytes, B} -> collect(<<Acc/binary, B/binary>>)
    after 0 -> Acc
    end.

fixture() ->
    filename:join([code:lib_dir(wasm), "..", "..", "..", "..", "test",
                   "fixtures", "component", "asynctasks.component.wasm"]).
