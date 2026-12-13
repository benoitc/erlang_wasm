-module(wasi_p1_iovec_SUITE).
-moduledoc """
Preview 1's `fd_write` and `fd_read` over iovec arrays, and writing at the end
of a file opened to append.

A guest's iovecs are often next to each other in its memory, and each used
to be read or written on its own: sixteen buffers were sixteen memory
accesses. Buffers that touch are now one access, and a range that fails is
done again buffer by buffer, so a buffer out of bounds still counts as it
always did: empty for a write, not filled for a read. An append on the native
backend is one call into the file library, where it was a size and then a
write. Each case runs on both backends; what is counted is the native
backend's.
""".

-compile([export_all, nowarn_export_all]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").
-include("wasi.hrl").

-define(PAGE, 65536).
%% Where the guest keeps the iovec array, the result words and the name.
-define(IOVS, 64).
-define(NAME, 32).
-define(RESULT, 24).

all() ->
    [contiguous_iovecs_are_read_once,
     contiguous_iovecs_are_filled_once,
     scattered_iovecs_keep_their_gaps,
     a_single_iovec_reads_and_writes,
     an_out_of_bounds_buffer_next_to_a_good_one_is_empty,
     a_bad_iovec_array_is_refused,
     an_append_is_one_call_on_the_native_backend,
     appends_through_two_descriptors_land_in_order,
     concurrent_appends_to_one_handle_lose_nothing,
     a_large_single_buffer_is_written_without_a_copy].

init_per_testcase(_Case, Config) ->
    {ok, _} = application:ensure_all_started(wasm),
    Dir = filename:join(?config(priv_dir, Config),
                        integer_to_list(erlang:unique_integer([positive]))),
    ok = filelib:ensure_path(Dir),
    [{dir, Dir} | Config].

end_per_testcase(_Case, _Config) -> ok.

%%% -------------------------------------------------------------- iovecs ---

%% Sixteen buffers of 256 bytes, end to end: the write reads them in one
%% access (and one for the array), where it read each.
contiguous_iovecs_are_read_once(Config) ->
    on_each_backend(
      Config,
      fun(I) ->
              Bytes = noise(4096),
              ok = wasm:write_memory(I, 1024, Bytes),
              Iovs = [{1024 + K * 256, 256} || K <- lists:seq(0, 15)],
              Fd = open(I, ~"w.bin", ?OFLAGS_CREAT, 0),
              ok = iovecs(I, Iovs),
              {{?ESUCCESS, 4096}, Reads} =
                  counted({wasm, read_memory, 3},
                          fun() -> call(I, ~"write", Fd, length(Iovs)) end),
              ?assertEqual(2, Reads),
              ?assertEqual(Bytes, contents(Config, "w.bin"))
      end).

%% The same buffers filled by one read: one write into memory for the data
%% and one for the count.
contiguous_iovecs_are_filled_once(Config) ->
    on_each_backend(
      Config,
      fun(I) ->
              Bytes = noise(4096),
              ok = file:write_file(path(Config, "r.bin"), Bytes),
              Iovs = [{1024 + K * 256, 256} || K <- lists:seq(0, 15)],
              Fd = open(I, ~"r.bin", 0, 0),
              ok = iovecs(I, Iovs),
              {{?ESUCCESS, 4096}, Writes} =
                  counted({wasm, write_memory, 3},
                          fun() -> call(I, ~"read", Fd, length(Iovs)) end),
              ?assertEqual(2, Writes),
              ?assertEqual({ok, Bytes}, wasm:read_memory(I, 1024, 4096))
      end).

%% Buffers apart, a pair that touch, and one of length 0: what is written is
%% the buffers in order, and a read fills each and leaves the gaps alone.
scattered_iovecs_keep_their_gaps(Config) ->
    on_each_backend(
      Config,
      fun(I) ->
              Iovs = [{1000, 100}, {2000, 100}, {2100, 50}, {3000, 0},
                      {3000, 10}, {5000, 7}],
              Total = lists:sum([L || {_, L} <- Iovs]),
              Mem = noise(?PAGE - 1000),
              ok = wasm:write_memory(I, 1000, Mem),
              Want = iolist_to_binary([binary:part(Mem, P - 1000, L)
                                       || {P, L} <- Iovs]),
              Fd = open(I, ~"s.bin", ?OFLAGS_CREAT, 0),
              ?assertEqual({?ESUCCESS, Total}, write(I, Fd, Iovs)),
              ?assertEqual(Want, contents(Config, "s.bin")),
              Back = noise(Total + 9),
              ok = file:write_file(path(Config, "t.bin"), Back),
              Filler = binary:copy(<<16#AA>>, ?PAGE - 1000),
              ok = wasm:write_memory(I, 1000, Filler),
              Rd = open(I, ~"t.bin", 0, 0),
              ?assertEqual({?ESUCCESS, Total}, read(I, Rd, Iovs)),
              {ok, After} = wasm:read_memory(I, 1000, ?PAGE - 1000),
              ?assertEqual(scattered(Filler, 1000, Iovs, Back), After)
      end).

a_single_iovec_reads_and_writes(Config) ->
    on_each_backend(
      Config,
      fun(I) ->
              Bytes = noise(3000),
              ok = wasm:write_memory(I, 4096, Bytes),
              Fd = open(I, ~"one.bin", ?OFLAGS_CREAT, 0),
              ?assertEqual({?ESUCCESS, 3000}, write(I, Fd, [{4096, 3000}])),
              ?assertEqual(Bytes, contents(Config, "one.bin")),
              Rd = open(I, ~"one.bin", 0, 0),
              ok = wasm:write_memory(I, 8192, binary:copy(<<0>>, 3000)),
              ?assertEqual({?ESUCCESS, 3000}, read(I, Rd, [{8192, 3000}])),
              ?assertEqual({ok, Bytes}, wasm:read_memory(I, 8192, 3000))
      end).

%% A buffer that runs past the end of memory, right after a good one: the
%% write takes the good one and counts the other as empty, and the read fills
%% the good one and counts both, as each always did. Merged into one range,
%% the bad buffer would have taken the good one with it.
an_out_of_bounds_buffer_next_to_a_good_one_is_empty(Config) ->
    on_each_backend(
      Config,
      fun(I) ->
              Good = noise(10),
              ok = wasm:write_memory(I, ?PAGE - 20, Good),
              Iovs = [{?PAGE - 20, 10}, {?PAGE - 10, 30}],
              Fd = open(I, ~"oob.bin", ?OFLAGS_CREAT, 0),
              ?assertEqual({?ESUCCESS, 10}, write(I, Fd, Iovs)),
              ?assertEqual(Good, contents(Config, "oob.bin")),
              Back = noise(40),
              ok = file:write_file(path(Config, "oob-r.bin"), Back),
              Rd = open(I, ~"oob-r.bin", 0, 0),
              ?assertEqual({?ESUCCESS, 40}, read(I, Rd, Iovs)),
              ?assertEqual({ok, binary:part(Back, 0, 10)},
                           wasm:read_memory(I, ?PAGE - 20, 10))
      end).

%% The array itself out of bounds is `EFAULT', and more than 1024 iovecs is
%% `EINVAL', before anything is written.
a_bad_iovec_array_is_refused(Config) ->
    on_each_backend(
      Config,
      fun(I) ->
              Fd = open(I, ~"bad.bin", ?OFLAGS_CREAT, 0),
              ?assertEqual({ok, [?EFAULT]},
                           wasm:call(I, ~"write", [Fd, ?PAGE - 4, 2])),
              ?assertEqual({ok, [?EINVAL]},
                           wasm:call(I, ~"write", [Fd, ?IOVS, 1025])),
              ?assertEqual(<<>>, contents(Config, "bad.bin"))
      end).

%%% ------------------------------------------------------------ appends ---

%% Three appends make the file and leave the offset at its end. On the native
%% backend each is one call into the file library and no separate size.
an_append_is_one_call_on_the_native_backend(Config) ->
    on_each_backend(
      Config,
      fun(I) ->
              ok = file:write_file(path(Config, "a.log"), <<"start:">>),
              Fd = open(I, ~"a.log", 0, ?FDFLAGS_APPEND),
              ok = wasm:write_memory(I, 1024, <<"abcdef">>),
              Write = fun() ->
                              [write(I, Fd, [{1024, 3}]),
                               write(I, Fd, [{1027, 2}]),
                               write(I, Fd, [{1029, 1}])]
                      end,
              {{Results, Sizes}, Appends} =
                  counted({wasi_file_nif, pwrite_append, 2},
                          fun() -> counted({wasi_file_nif, fstat, 1}, Write)
                          end),
              ?assertEqual([{?ESUCCESS, 3}, {?ESUCCESS, 2}, {?ESUCCESS, 1}],
                           Results),
              ?assertEqual(<<"start:abcdef">>, contents(Config, "a.log")),
              ?assertEqual({?ESUCCESS, 12}, tell(I, Fd)),
              native(fun() ->
                             ?assertEqual({0, 3}, {Sizes, Appends})
                     end)
      end).

%% Two descriptors appending in turn: each write lands after the other's, and
%% each descriptor's offset is where its own last write ended.
appends_through_two_descriptors_land_in_order(Config) ->
    on_each_backend(
      Config,
      fun(I) ->
              A = open(I, ~"b.log", ?OFLAGS_CREAT, ?FDFLAGS_APPEND),
              B = open(I, ~"b.log", 0, ?FDFLAGS_APPEND),
              ok = wasm:write_memory(I, 1024, <<"1122">>),
              {?ESUCCESS, 1} = write(I, A, [{1024, 1}]),
              {?ESUCCESS, 2} = write(I, B, [{1026, 2}]),
              {?ESUCCESS, 1} = write(I, A, [{1025, 1}]),
              ?assertEqual(<<"1221">>, contents(Config, "b.log")),
              ?assertEqual({?ESUCCESS, 4}, tell(I, A)),
              ?assertEqual({?ESUCCESS, 3}, tell(I, B))
      end).

%% Appends through one native handle from several processes at once: the
%% size and the write are one step under the handle's lock, so no append
%% lands on another and every record is whole.
concurrent_appends_to_one_handle_lose_nothing(Config) ->
    case wasi_file_nif:available() of
        false ->
            {skip, "the file NIF is not loaded"};
        true ->
            {ok, Root} = wasi_fs:preopen(?config(dir, Config)),
            {ok, H} = wasi_fs:open(Root, ~"c.log", [write, create]),
            Self = self(),
            Writers = 8,
            Each = 200,
            Pids = [spawn_link(
                      fun() ->
                              [{ok, 16, _} = wasi_fs:append(H, record(W, K))
                               || K <- lists:seq(1, Each)],
                              Self ! {done, self()}
                      end) || W <- lists:seq(1, Writers)],
            [receive {done, P} -> ok end || P <- Pids],
            ok = wasi_fs:close(H),
            {ok, Got} = file:read_file(filename:join(?config(dir, Config),
                                                     "c.log")),
            ?assertEqual(Writers * Each * 16, byte_size(Got)),
            Records = lists:sort([R || <<R:16/binary>> <= Got]),
            ?assertEqual(lists:sort([record(W, K)
                                     || W <- lists:seq(1, Writers),
                                        K <- lists:seq(1, Each)]),
                         Records)
      end.

%% Sixteen bytes that name their writer and their place.
record(W, K) ->
    iolist_to_binary(io_lib:format("~2..0b:~4..0b:appends\n", [W, K])).

%%% ------------------------------------------------------------- helpers ---

%% A fresh instance with `dir' preopened at descriptor 3, on each backend.
%% A single buffer of 512 bytes or more is read from memory in one piece, at
%% most a few words larger than asked, and written as it is: copying all of it
%% again on every write was a copy of every byte for nothing. Fails on the
%% parent, which copied every single-buffer write.
%%
%% The write runs on a node of their own, as
%% `wasm_paged_memory_SUITE:a_read_grows_its_binary_without_copying_it' does:
%% cover compiles `wasm_memory' here with line coverage, and its binary
%% comprehensions then return binaries with room to grow, which a read never
%% does where the module is as built.
a_large_single_buffer_is_written_without_a_copy(Config) ->
    {ok, Peer, _} = peer:start_link(#{connection => standard_io,
                                      args => ["-pa" | code:get_path()]}),
    try
        Writes = peer:call(Peer, ?MODULE, large_write, [?config(dir, Config)],
                           60000),
        ?assertNotEqual([], Writes),
        [?assertEqual({Backend, {?ESUCCESS, ?PAGE - 4096}, 0, true}, W)
         || {Backend, _, _, _} = W <- Writes]
    after
        peer:stop(Peer)
    end.

%% Run on the peer: on each backend, one write of a 60 KiB buffer, what it
%% answered, how many copies it made and whether the file holds the bytes.
large_write(Dir) ->
    {ok, _} = application:ensure_all_started(wasm),
    {module, wasm_memory} = code:ensure_loaded(wasm_memory),
    Backends = [native || wasi_file_nif:available()] ++ [fallback],
    Config = [{dir, Dir}],
    [begin
         persistent_term:put({wasi_file_nif, available}, Backend =:= native),
         I = instance(Config),
         Bytes = noise(?PAGE - 4096),
         ok = wasm:write_memory(I, 4096, Bytes),
         Fd = open(I, ~"big.bin", ?OFLAGS_CREAT, 0),
         ok = iovecs(I, [{4096, ?PAGE - 4096}]),
         {Written, Copies} =
             counted({binary, copy, 1}, fun() -> call(I, ~"write", Fd, 1) end),
         {Backend, Written, Copies, contents(Config, "big.bin") =:= Bytes}
     end || Backend <- Backends].

on_each_backend(Config, Fun) ->
    Available = wasi_file_nif:available(),
    try
        _ = Available andalso Fun(instance(Config)),
        persistent_term:put({wasi_file_nif, available}, false),
        fallback = wasi_fs:backend(),
        Fun(instance(Config))
    after
        persistent_term:put({wasi_file_nif, available}, Available)
    end.

native(Fun) ->
    case wasi_fs:backend() of
        native -> Fun();
        fallback -> ok
    end.

instance(Config) ->
    Dir = filename:join(?config(dir, Config),
                        integer_to_list(erlang:unique_integer([positive]))),
    ok = filelib:ensure_path(Dir),
    put(dir, Dir),
    {ok, Parsed} = wasm_wat:module(module()),
    {ok, Mod} = wasm_validate:module(Parsed),
    Cfg = #{dirs => [{~"/data", Dir, write}], stdout => fun(_) -> ok end},
    {ok, I} = wasm:instantiate(Mod, wasi_preview1:imports(Cfg)),
    I.

path(_Config, Name) -> filename:join(get(dir), Name).

contents(Config, Name) ->
    {ok, B} = file:read_file(path(Config, Name)),
    B.

open(I, Name, OFlags, FdFlags) ->
    ok = wasm:write_memory(I, ?NAME, Name),
    Rights = ?RIGHTS_FILE_READ bor ?RIGHTS_FILE_WRITE,
    {ok, [?ESUCCESS]} = wasm:call(I, ~"open", [?NAME, byte_size(Name), OFlags,
                                               Rights, FdFlags]),
    {ok, [Fd]} = wasm:call(I, ~"result", []),
    Fd.

write(I, Fd, Iovs) -> io(I, ~"write", Fd, Iovs).

read(I, Fd, Iovs) -> io(I, ~"read", Fd, Iovs).

io(I, Op, Fd, Iovs) ->
    ok = iovecs(I, Iovs),
    call(I, Op, Fd, length(Iovs)).

%% The iovec array, where the guest's calls take it from.
iovecs(I, Iovs) ->
    wasm:write_memory(I, ?IOVS, iolist_to_binary([<<P:32/little, L:32/little>>
                                                  || {P, L} <- Iovs])).

%% The guest's `write' or `read' over the array already in place, and the
%% count it wrote back.
call(I, Op, Fd, N) ->
    {ok, [Errno]} = wasm:call(I, Op, [Fd, ?IOVS, N]),
    {ok, [Count]} = wasm:call(I, ~"result", []),
    {Errno, Count}.

tell(I, Fd) ->
    {ok, [Errno]} = wasm:call(I, ~"tell", [Fd]),
    {ok, <<Off:64/little>>} = wasm:read_memory(I, 16, 8),
    {Errno, Off}.

%% `Mem', laid at `Base', with each iovec filled in turn from `Data'.
scattered(Mem, Base, Iovs, Data) ->
    {Out, _} = lists:foldl(
                 fun({P, L}, {M, D}) ->
                         <<Chunk:L/binary, Rest/binary>> = D,
                         {put_bytes(M, P - Base, Chunk), Rest}
                 end, {Mem, Data}, Iovs),
    Out.

put_bytes(Bin, At, Bytes) ->
    <<Pre:At/binary, _:(byte_size(Bytes))/binary, Post/binary>> = Bin,
    <<Pre/binary, Bytes/binary, Post/binary>>.

noise(N) -> crypto:strong_rand_bytes(N).

%% How many times `MFA' was called while `Fun' ran, nested or not.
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

module() -> ~"""
(module
  (import "wasi_snapshot_preview1" "path_open"
    (func $path_open (param i32 i32 i32 i32 i32 i64 i64 i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "fd_write"
    (func $fd_write (param i32 i32 i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "fd_read"
    (func $fd_read (param i32 i32 i32 i32) (result i32)))
  (import "wasi_snapshot_preview1" "fd_tell"
    (func $fd_tell (param i32 i32) (result i32)))
  (memory (export "memory") 1)
  (func (export "open") (param $p i32) (param $n i32) (param $oflags i32)
        (param $rights i64) (param $fdflags i32) (result i32)
    (call $path_open (i32.const 3) (i32.const 0) (local.get $p) (local.get $n)
                     (local.get $oflags) (local.get $rights) (local.get $rights)
                     (local.get $fdflags) (i32.const 24)))
  (func (export "result") (result i32) (i32.load (i32.const 24)))
  (func (export "write") (param $fd i32) (param $iovs i32) (param $n i32)
        (result i32)
    (call $fd_write (local.get $fd) (local.get $iovs) (local.get $n)
                    (i32.const 24)))
  (func (export "read") (param $fd i32) (param $iovs i32) (param $n i32)
        (result i32)
    (call $fd_read (local.get $fd) (local.get $iovs) (local.get $n)
                   (i32.const 24)))
  (func (export "tell") (param $fd i32) (result i32)
    (call $fd_tell (local.get $fd) (i32.const 16))))
""".
