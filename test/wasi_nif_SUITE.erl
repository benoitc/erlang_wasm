-module(wasi_nif_SUITE).
-moduledoc """
The native path backend, and the race it exists to close.

`wasi_fs` has two backends and both must refuse every escape. The native one
additionally has to refuse a symlink swapped in *after* a path was checked,
which is the whole reason it exists and the one thing the fallback cannot do.
""".

-compile([export_all, nowarn_export_all]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").
-include_lib("kernel/include/file.hrl").
-include("wasi.hrl").

all() ->
    [backend_is_reported_honestly,
     legitimate_paths_open,
     every_escape_is_refused,
     an_inward_symlink_does_not_earn_a_parent,
     a_followed_final_symlink_stays_in_the_preopen,
     readdir_pages_a_large_directory_in_bounded_batches,
     symlink_swapped_after_check_is_refused,
     handles_survive_arbitrary_input,
     closing_a_handle_under_a_read_never_yields_another_file,
     a_root_replaced_after_it_was_opened_is_not_followed,
     a_duplicated_handle_reads_after_the_original_is_closed,
     a_fallback_copy_reads_the_file_it_was_opened_on,
     a_fallback_handle_closes_once_and_is_not_copied_closed,
     path_operations_refuse_what_the_walk_refuses,
     requiring_the_native_backend_grants_nothing_on_the_fallback,
     the_nif_refuses_a_nul_in_a_path,
     zeros_in_a_timestamp_buffer_are_data,
     a_sync_the_filesystem_cannot_make_is_reported,
     a_short_read_whose_shrink_fails_hands_over_nothing,
     a_followed_link_names_its_sibling_in_a_subdirectory,
     links_are_counted_across_the_whole_resolution,
     a_dot_dot_never_leaves_the_preopen_while_the_tree_moves,
     a_walk_deeper_than_its_own_room_comes_back_up,
     a_listing_lets_other_file_work_through].

init_per_testcase(_Case, Config) ->
    Priv = ?config(priv_dir, Config),
    Root = filename:join(Priv, integer_to_list(erlang:unique_integer([positive]))),
    Data = filename:join(Root, "data"),
    Secret = filename:join(Root, "secret"),
    ok = filelib:ensure_path(filename:join(Data, "sub")),
    ok = filelib:ensure_path(Secret),
    ok = file:write_file(filename:join(Data, "note.txt"), <<"hello">>),
    ok = file:write_file(filename:join(Secret, "key.txt"), <<"TOPSECRET">>),
    _ = file:make_symlink(filename:join(Secret, "key.txt"),
                          filename:join(Data, "escape.txt")),
    _ = file:make_symlink(Secret, filename:join(Data, "outdir")),
    [{data, Data}, {secret, Secret} | Config].

end_per_testcase(_, _) -> ok.

%% A release whose NIF did not load runs on the fallback, whose paths are
%% checked and then opened in two steps, and nothing let an embedder refuse
%% that. With `require_native_fs' on, the fallback grants no directory, so a
%% guest gets no file system rather than a weaker one. The native backend, or
%% the setting off, grants as before.
requiring_the_native_backend_grants_nothing_on_the_fallback(Config) ->
    Data = ?config(data, Config),
    Available = wasi_file_nif:available(),
    try
        ok = application:set_env(wasm, require_native_fs, true),
        persistent_term:put({wasi_file_nif, available}, false),
        ?assertEqual({error, ?ENOTCAPABLE}, wasi_fs:preopen(Data)),
        ?assertEqual(?EBADF, prestat(Data)),
        ok = application:set_env(wasm, require_native_fs, false),
        ?assertMatch({ok, {fallback, _}}, wasi_fs:preopen(Data)),
        ?assertEqual(?ESUCCESS, prestat(Data)),
        persistent_term:put({wasi_file_nif, available}, Available),
        ok = application:set_env(wasm, require_native_fs, true),
        Available andalso
            ?assertMatch({ok, {native, _}}, wasi_fs:preopen(Data))
    after
        persistent_term:put({wasi_file_nif, available}, Available),
        application:unset_env(wasm, require_native_fs)
    end.

%% What `fd_prestat_get' answers for descriptor 3, the first preopen, in a
%% preview 1 instance granted `Dir'.
prestat(Dir) ->
    {ok, M} = wasm:compile({wat, ~"(module
        (import \"wasi_snapshot_preview1\" \"fd_prestat_get\"
          (func $p (param i32 i32) (result i32)))
        (memory (export \"memory\") 1)
        (func (export \"prestat\") (result i32)
          (call $p (i32.const 3) (i32.const 0))))"}),
    {ok, I} = wasm:instantiate(
                M, wasi_preview1:imports(#{dirs => [{~"/data", list_to_binary(Dir), read}]})),
    {ok, [Errno]} = wasm:call(I, ~"prestat", []),
    ok = wasm:destroy(I),
    Errno.

%% A duplicated handle owns its own descriptor: it reads the same file and keeps
%% working after the original is closed. A read-via-stream uses this so the stream
%% can outlive the descriptor it was taken from.
a_duplicated_handle_reads_after_the_original_is_closed(Config) ->
    Data = ?config(data, Config),
    {ok, H} = wasi_fs:open(root(Data), ~"note.txt", [read]),
    {ok, H2} = wasi_fs:dup(H),
    ?assertEqual({ok, ~"hel"}, wasi_fs:pread(H2, 0, 3)),
    ok = wasi_fs:close(H),
    ?assertEqual({ok, ~"lo"}, wasi_fs:pread(H2, 3, 2)),
    ok = wasi_fs:close(H2).

%% A fallback copy shares the device the descriptor opened, and never opens
%% the name again: a reopen would resolve it a second time and could follow a
%% file or symlink swapped in since. So the copy reads the file it was taken
%% from after its name is taken by another, after the original is closed, and
%% the device closes with the last of them. Fail-first: `dup' was refused on
%% the fallback.
a_fallback_copy_reads_the_file_it_was_opened_on(Config) ->
    Data = ?config(data, Config),
    on_fallback(
      fun() ->
              {ok, H} = wasi_fs:open(root(Data), ~"note.txt", [read]),
              {ok, Copy} = wasi_fs:dup(H),
              Name = filename:join(Data, "note.txt"),
              ok = file:rename(Name, filename:join(Data, "moved.txt")),
              ok = file:write_file(Name, <<"swapped">>),
              ?assertEqual({ok, ~"hel"}, wasi_fs:pread(Copy, 0, 3)),
              ok = wasi_fs:close(H),
              ?assertEqual({ok, ~"lo"}, wasi_fs:pread(Copy, 3, 2)),
              ok = wasi_fs:close(Copy),
              ?assertEqual({error, einval}, file:pread(device(Copy), 0, 1))
      end).

%% Closing a handle twice closes it once: the second close of the original
%% must not take the device from under a copy. A handle already closed is not
%% copied.
a_fallback_handle_closes_once_and_is_not_copied_closed(Config) ->
    Data = ?config(data, Config),
    on_fallback(
      fun() ->
              {ok, H} = wasi_fs:open(root(Data), ~"note.txt", [read]),
              {ok, A} = wasi_fs:dup(H),
              {ok, B} = wasi_fs:dup(A),
              ok = wasi_fs:close(A),
              ok = wasi_fs:close(A),
              ok = wasi_fs:close(H),
              ok = wasi_fs:close(H),
              ?assertEqual({ok, ~"hello"}, wasi_fs:pread(B, 0, 5)),
              ?assertEqual({error, ?EBADF}, wasi_fs:dup(H)),
              ok = wasi_fs:close(B),
              ?assertEqual({error, ?EBADF}, wasi_fs:dup(B)),
              ?assertEqual({error, einval}, file:pread(device(B), 0, 1))
      end).

on_fallback(Fun) ->
    Available = wasi_file_nif:available(),
    try
        persistent_term:put({wasi_file_nif, available}, false),
        fallback = wasi_fs:backend(),
        Fun()
    after
        persistent_term:put({wasi_file_nif, available}, Available)
    end.

device(H) -> element(2, H).

%% The preopen is a directory, opened once. Naming it by path on every open
%% would leave it to be resolved again every time, so replacing it between two
%% opens would silently move the sandbox somewhere else while the guest went on
%% holding what it thinks is the same capability.
%%
%% Anchored, operations continue against the directory that was opened. That is
%% the point rather than a side effect: a capability is a thing, not a name.
a_root_replaced_after_it_was_opened_is_not_followed(Config) ->
    case wasi_fs:backend() of
        fallback ->
            {skip, "the fallback resolves by name, which is the race"};
        native ->
            Data = ?config(data, Config),
            Root = root(Data),
            ?assertMatch({ok, _}, wasi_fs:open(Root, ~"note.txt", [read])),

            %% Swap the whole preopen for a directory holding somebody's
            %% secrets, under the same name.
            Decoy = filename:join(filename:dirname(Data), "decoy"),
            ok = filelib:ensure_path(Decoy),
            ok = file:write_file(filename:join(Decoy, "note.txt"), ~"SWAPPED"),
            ok = file:rename(Data, Data ++ ".moved"),
            ok = file:rename(Decoy, Data),

            {ok, H} = wasi_fs:open(Root, ~"note.txt", [read]),
            ?assertEqual({ok, ~"hello"}, wasi_fs:pread(H, 0, 5)),
            ok = wasi_fs:close(H),
            ok = wasi_fs:forget(Root)
    end.

%% A preopen is a directory opened once, not a path resolved on every open, so
%% the tests take one the same way `wasi_preview1` does.
root(Path) ->
    {ok, Root} = wasi_fs:preopen(Path),
    Root.

%% Two processes sharing a descriptor is ordinary: a guest hands one to an
%% agent, or a worker times out and something closes while a read is in flight.
%% Every operation used to test the descriptor and then use it with nothing in
%% between, and the interleaving is not a crash. `close(7)` returns the number
%% to the kernel, the next open in any thread of the VM gets 7 back, and the
%% read already in flight reads whatever that now is: a WASI guest asks for one
%% file and is handed the contents of another.
%%
%% So the assertion is not that nothing crashed. It is that no read ever
%% returned a byte belonging to a different file.
closing_a_handle_under_a_read_never_yields_another_file(Config) ->
    case wasi_fs:backend() of
        fallback -> {skip, "no native backend built"};
        native -> race_rounds(?config(data, Config), 6000)
    end.

race_rounds(Dir, Rounds) ->
    Root = unicode:characters_to_list(Dir),
    ok = file:write_file(filename:join(Dir, "mine"), binary:copy(<<$A>>, 4096)),
    Decoys = [begin
                  N = "decoy" ++ integer_to_list(K),
                  ok = file:write_file(filename:join(Dir, N),
                                       binary:copy(<<$B>>, 4096)),
                  list_to_binary(N)
              end || K <- lists:seq(1, 32)],
    Wrong = lists:sum([race_round(Root, Decoys) || _ <- lists:seq(1, Rounds)]),
    ?assertEqual(0, Wrong).

race_round(Root, Decoys) ->
    {ok, H} = wasi_file_nif:open_at(Root, ~"mine", 0, 0),
    Self = self(),
    %% Six readers and six thousand rounds, because the window is the few
    %% instructions between testing the descriptor and using it. Four hundred
    %% rounds with one reader never hit it; this reproduces thirteen crossed
    %% reads against 619ff01.
    Readers = [spawn(fun() -> Self ! {read, foreign_bytes(H, 60, 0)} end)
               || _ <- lists:seq(1, 6)],
    _ = spawn(fun() -> wasi_file_nif:close(H) end),
    %% Churning opens is what makes the kernel hand the closed number straight
    %% back out, which is the whole mechanism of the defect.
    _ = spawn(fun() ->
                  [wasi_file_nif:open_at(Root, D, 0, 0) || D <- Decoys],
                  ok
              end),
    lists:sum([receive {read, N} -> N
               after 10000 -> ct:fail(reader_stuck)
               end || _ <- Readers]).

foreign_bytes(_H, 0, N) -> N;
foreign_bytes(H, Left, N) ->
    Wrong = case wasi_file_nif:pread(H, 0, 64) of
                {ok, Bin} ->
                    case binary:match(Bin, <<$B>>) of
                        nomatch -> 0;
                        _ -> 1
                    end;
                %% `eof` and any errno are fine: refusing is correct, and so is
                %% succeeding on the file that was actually asked for.
                _ -> 0
            end,
    foreign_bytes(H, Left - 1, N + Wrong).

backend_is_reported_honestly(_Config) ->
    %% Either is valid; what matters is that the answer matches reality, since
    %% the security properties differ between them.
    ?assert(lists:member(wasi_fs:backend(), [native, fallback])),
    ?assertEqual(wasi_fs:backend() =:= native, wasi_file_nif:available()).

legitimate_paths_open(Config) ->
    Data = ?config(data, Config),
    {ok, H} = wasi_fs:open(root(Data), ~"note.txt", [read]),
    ?assertEqual({ok, <<"hello">>}, wasi_fs:pread(H, 0, 64)),
    ok = wasi_fs:close(H),
    {ok, H2} = wasi_fs:open(root(Data), ~"./note.txt", [read]),
    ok = wasi_fs:close(H2).

%% Both backends must refuse all of these, and with ENOTCAPABLE rather than
%% ENOENT so the error cannot be used to probe the host's layout.
%% With `follow', which is the setting that can actually escape.
%%
%% Without it the walk refuses every symlink outright and this would pass
%% whether or not containment worked. `follow' is what a guest gets when it
%% passes `LOOKUPFLAGS_SYMLINK_FOLLOW', and it is where the link text is read
%% and walked, so it is the only setting under which the property means
%% anything.
every_escape_is_refused(Config) ->
    Data = ?config(data, Config),
    [begin
         Result = wasi_fs:open(root(Data), P, [read, follow]),
         ?assertMatch({P, {error, _}}, {P, Result}),
         {error, E} = Result,
         ?assertEqual({P, ?ENOTCAPABLE}, {P, E})
     end || P <- [~"../secret/key.txt",
                  ~"escape.txt",
                  ~"outdir/key.txt",
                  ~"sub/../../secret/key.txt",
                  ~"/etc/passwd"]].

%% A symlink that resolves to its own directory or higher must not earn depth.
%% `walk_from' used to credit `depth + 1' through any followed link, so an
%% inward-pointing link followed by `..' left the walk one level above where it
%% really was and bought an escape past the preopen. Both backends refuse it.
an_inward_symlink_does_not_earn_a_parent(Config) ->
    Data = ?config(data, Config),
    %% A link inside the preopen that points back at the preopen itself.
    ok = file:make_symlink(".", filename:join(Data, "here")),
    %% Following it and then stepping up reaches the preopen's parent, which
    %% holds `secret'. It is outside the capability and must be refused.
    ?assertEqual({error, ?ENOTCAPABLE},
                 wasi_fs:open(root(Data), ~"here/../secret/key.txt",
                              [read, follow])),
    %% The link itself still works for something inside the preopen.
    ?assertMatch({ok, _},
                 wasi_fs:open(root(Data), ~"here/note.txt", [read, follow])).

%% `path_filestat_get`/`set_times` with the follow flag used to hand the final
%% component to `fstatat`/`utimensat` with flags 0, letting the kernel follow an
%% escaping final symlink anywhere. The final chain is resolved under the walk's
%% budget now, and the operation acts NOFOLLOW. Native only: the fallback
%% follows either way, which is its documented limitation.
a_followed_final_symlink_stays_in_the_preopen(Config) ->
    case wasi_fs:backend() of
        fallback ->
            {skip, "the fallback follows the final component either way"};
        native ->
            Data = ?config(data, Config),
            Secret = ?config(secret, Config),
            Root = root(Data),
            KeyPath = filename:join(Secret, "key.txt"),

            %% `escape.txt` (from init) points at the secret. Following it must
            %% be refused, not resolved to the target outside the preopen.
            ?assertEqual({error, ?ENOTCAPABLE},
                         wasi_fs:stat(Root, ~"escape.txt", follow)),
            {ok, #file_info{mtime = Before}} =
                file:read_link_info(KeyPath, [{time, posix}]),
            ?assertEqual({error, ?ENOTCAPABLE},
                         wasi_fs:set_times(Root, ~"escape.txt", 1, 1, follow)),
            {ok, #file_info{mtime = After}} =
                file:read_link_info(KeyPath, [{time, posix}]),
            ?assertEqual(Before, After),

            %% A final symlink that resolves inside the preopen is followed.
            ok = file:make_symlink("note.txt", filename:join(Data, "good")),
            ?assertMatch({ok, _}, wasi_fs:stat(Root, ~"good", follow)),

            %% Following does not need read permission on the target.
            NoRead = filename:join(Data, "noread.txt"),
            ok = file:write_file(NoRead, <<"x">>),
            ok = file:change_mode(NoRead, 8#000),
            ok = file:make_symlink("noread.txt", filename:join(Data, "toit")),
            ?assertMatch({ok, _}, wasi_fs:stat(Root, ~"toit", follow)),
            ?assertEqual(ok, wasi_fs:set_times(Root, ~"toit", 1, 1, follow))
    end.

%% A `fd_readdir' batch is bounded by the caller's buffer rather than the size
%% of the directory: a small buffer pages through a big directory in batches no
%% larger than the buffer, and the cookies cover every entry exactly once. The
%% old code read the whole directory on every call. Native only; the fallback
%% cannot stream with a bounded buffer.
readdir_pages_a_large_directory_in_bounded_batches(Config) ->
    case wasi_fs:backend() of
        fallback ->
            {skip, "the fallback cannot stream with a bounded buffer"};
        native ->
            Data = ?config(data, Config),
            Big = filename:join(Data, "big"),
            ok = filelib:ensure_path(Big),
            N = 200,
            [ok = file:write_file(filename:join(Big, entry_name(I)), <<>>)
             || I <- lists:seq(1, N)],
            {ok, Root} = wasi_fs:preopen(Big),
            BufLen = 128,
            Names = page(Root, 0, BufLen, []),
            %% Every entry plus "." and ".." exactly once, and every batch was
            %% bounded by the buffer.
            Expected = lists:sort([~".", ~".."] ++
                                      [list_to_binary(entry_name(I))
                                       || I <- lists:seq(1, N)]),
            ?assertEqual(Expected, lists:sort(Names)),
            ?assertEqual(length(Expected), length(Names))
    end.

entry_name(I) -> lists:flatten(io_lib:format("f~4..0b.dat", [I])).

page(Root, Cookie, BufLen, Acc) ->
    {ok, Bin} = wasi_fs:readdir(Root, Cookie, BufLen),
    true = byte_size(Bin) =< BufLen,
    case parse_dirents(Bin) of
        [] -> Acc;
        Entries ->
            {LastCookie, _, _} = lists:last(Entries),
            Names = [Name || {_, _, Name} <- Entries],
            page(Root, LastCookie, BufLen, Acc ++ Names)
    end.

%% Parse only the complete leading entries; a straddling tail is dropped, which
%% is what a guest with a too-small buffer does before it retries.
parse_dirents(<<Cookie:64/little, _Ino:64/little, NLen:32/little, _Type:8,
                _:24, Rest/binary>>) when byte_size(Rest) >= NLen ->
    <<Name:NLen/binary, Tail/binary>> = Rest,
    [{Cookie, _Ino, Name} | parse_dirents(Tail)];
parse_dirents(_) -> [].

%% The race the NIF exists for: resolve a path, then swap a component for a
%% symlink before it is opened. The fallback is documented as vulnerable here,
%% so this only asserts against the native backend.
symlink_swapped_after_check_is_refused(Config) ->
    case wasi_fs:backend() of
        fallback ->
            {skip, "fallback is documented as racy; nothing to assert"};
        native ->
            Data = ?config(data, Config),
            Secret = ?config(secret, Config),
            Victim = filename:join(Data, "swapme.txt"),
            ok = file:write_file(Victim, <<"innocent">>),
            %% A check now would pass. Swap it before the open.
            ok = file:delete(Victim),
            ok = file:make_symlink(filename:join(Secret, "key.txt"), Victim),
            %% Following, so the swap is actually resolved rather than refused
            %% for being a link at all. See `every_escape_is_refused'.
            ?assertEqual({error, ?ENOTCAPABLE},
                         wasi_fs:open(root(Data), ~"swapme.txt",
                                      [read, follow])),
            %% And the secret really was reachable, so the refusal is the
            %% sandbox working rather than the file being absent.
            ?assertEqual({ok, <<"TOPSECRET">>},
                         file:read_file(filename:join(Secret, "key.txt")))
    end.

%% Fuzz the boundary. Whatever is thrown at it, it must return a value and must
%% not take down the VM.
handles_survive_arbitrary_input(Config) ->
    Data = ?config(data, Config),
    Paths = [~"", ~".", ~"..", ~"/", ~"//", ~"./.", ~"a/b/c/d/e",
             <<0:8>>, <<"note.txt", 0:8, "junk">>, binary:copy(~"a/", 600),
             binary:copy(~"x", 5000), ~"note.txt/", ~"sub/"],
    [begin
         R = wasi_fs:open(root(Data), P, [read]),
         ?assert(R =:= {error, element(2, R)} orelse element(1, R) =:= ok,
                 {bad_shape, P, R}),
         case R of
             {ok, H} -> wasi_fs:close(H);
             _ -> ok
         end
     end || P <- Paths],
    %% Random bytes as paths, and random offsets and lengths against a real
    %% handle: nothing here may crash.
    {ok, H} = wasi_fs:open(root(Data), ~"note.txt", [read]),
    [begin
         _ = wasi_fs:pread(H, Off, Len),
         _ = wasi_fs:open(root(Data), crypto:strong_rand_bytes(rand:uniform(40)), [read])
     end || {Off, Len} <- [{0, 0}, {0, 1}, {1000000, 10}, {0, 1000000}]],
    ok = wasi_fs:close(H),
    %% Double close must be safe.
    ok = wasi_fs:close(H).

%% The eight `path_*` calls used to resolve a name and then act on it, two
%% steps with a window between them. They act through the same component walk
%% now: every directory along the way opened with `O_NOFOLLOW`, then one `*at`
%% call against a descriptor nobody can substitute.
%%
%% So they refuse exactly what opening refuses, which is what this asserts.
%% `..` never leaves the root, an absolute path is not reinterpreted, and a
%% symlink is not traversed even to reach a name inside the sandbox.
path_operations_refuse_what_the_walk_refuses(Config) ->
    case wasi_fs:backend() of
        fallback ->
            {skip, "the fallback resolves by name, which is the other backend"};
        native ->
            Root = root(?config(data, Config)),
            Escapes = [~"../secret/key.txt", ~"/etc/passwd",
                       ~"outdir/key.txt", ~"sub/../../secret/key.txt"],
            [begin
                 ?assertMatch({error, _}, wasi_fs:stat(Root, P)),
                 ?assertMatch({error, _}, wasi_fs:mkdir(Root, P)),
                 ?assertMatch({error, _}, wasi_fs:unlink(Root, P)),
                 ?assertMatch({error, _}, wasi_fs:rmdir(Root, P)),
                 ?assertMatch({error, _}, wasi_fs:symlink(Root, P, ~"x")),
                 ?assertMatch({error, _}, wasi_fs:readlink(Root, P)),
                 ?assertMatch({error, _}, wasi_fs:rename(Root, ~"note.txt",
                                                         Root, P)),
                 ?assertMatch({error, _}, wasi_fs:link(Root, ~"note.txt",
                                                       Root, P))
             end || P <- Escapes],

            %% And what is inside still works, through the same walk.
            ?assertMatch({ok, #{type := regular}},
                         wasi_fs:stat(Root, ~"note.txt")),
            ?assertEqual(ok, wasi_fs:mkdir(Root, ~"made")),
            ?assertMatch({ok, #{type := directory}},
                         wasi_fs:stat(Root, ~"made")),
            ?assertEqual(ok, wasi_fs:rmdir(Root, ~"made")),
            ?assertEqual(ok, wasi_fs:symlink(Root, ~"lnk", ~"note.txt")),
            ?assertEqual({ok, ~"note.txt"}, wasi_fs:readlink(Root, ~"lnk")),
            %% Stat does not follow the final component either: a link's own
            %% stat is about the link.
            ?assertMatch({ok, #{type := symlink}}, wasi_fs:stat(Root, ~"lnk")),
            ?assertEqual(ok, wasi_fs:unlink(Root, ~"lnk")),
            ?assertEqual(ok, wasi_fs:rename(Root, ~"note.txt", Root, ~"moved")),
            ?assertMatch({ok, _}, wasi_fs:stat(Root, ~"moved")),
            ?assertEqual(ok, wasi_fs:rename(Root, ~"moved", Root, ~"note.txt")),
            ok = wasi_fs:forget(Root)
    end.

%% C ends a string at the first NUL, so the NIF, which is where a path becomes
%% one, refuses a path or a symlink target holding one instead of trusting its
%% callers to. `wasi_fs' refuses them first; these call the NIF around it.
%% Fail-first: with only `wasi_fs' checking, `made' was created, the link made
%% and `note.txt' renamed and opened.
the_nif_refuses_a_nul_in_a_path(Config) ->
    case wasi_fs:backend() of
        fallback ->
            {skip, "no native backend built"};
        native ->
            Data = ?config(data, Config),
            {ok, D} = wasi_file_nif:open_dir(Data),
            Nul = fun(N) -> <<N/binary, 0, "suffix">> end,
            Gone = fun(N) -> {error, enoent} =:=
                                 file:read_link_info(filename:join(Data, N)) end,
            ?assertEqual({error, einval},
                         wasi_file_nif:path_op(D, Nul(~"made"), 1, <<>>)),
            ?assert(Gone("made")),
            ?assertEqual({error, einval},
                         wasi_file_nif:path_op(D, ~"lnk", 4, Nul(~"note.txt"))),
            ?assert(Gone("lnk")),
            ?assertEqual({error, einval},
                         wasi_file_nif:path_op2(D, Nul(~"note.txt"), D,
                                                ~"moved", 7)),
            ?assertEqual({error, einval},
                         wasi_file_nif:path_op2(D, ~"note.txt", D,
                                                Nul(~"moved"), 7)),
            ?assert(Gone("moved")),
            ?assertEqual({ok, ~"hello"},
                         file:read_file(filename:join(Data, "note.txt"))),
            ?assertEqual({error, einval},
                         wasi_file_nif:open_at(D, Nul(~"note.txt"), 0, 0)),
            wasi_file_nif:close(D)
    end.

%% The other side of the same check: the set-times operations pass packed
%% timestamps where a path's target would be, and zeros there are data. A
%% check applied to every argument would refuse setting a time to the epoch.
zeros_in_a_timestamp_buffer_are_data(Config) ->
    case wasi_fs:backend() of
        fallback ->
            {skip, "no native backend built"};
        native ->
            Data = ?config(data, Config),
            {ok, D} = wasi_file_nif:open_dir(Data),
            Epoch = <<3:8, 0:64/little, 0:64/little, 0:64/little, 0:64/little>>,
            ?assertEqual(ok, wasi_file_nif:path_op(D, ~"note.txt", 8, Epoch)),
            {ok, #file_info{mtime = M}} =
                file:read_file_info(filename:join(Data, "note.txt"),
                                    [{time, posix}]),
            ?assertEqual(0, M),
            wasi_file_nif:close(D)
    end.

%% A pipe or a device cannot be synced and has nothing to sync, so its
%% `EINVAL' is not a failure. A regular file is different: the same answer
%% there means the filesystem cannot make the data durable, and the NIF turned
%% it into `ok', which tells a database its commit is safe when it is not.
%% procfs is a filesystem whose regular files cannot be synced, which makes the
%% difference observable, so this needs Linux. The FIFO is the other half: a
%% fix that reported every failure would fail a guest's defensive fsync on one.
%% Fail-first: on the parent the procfs file answered `ok'.
a_sync_the_filesystem_cannot_make_is_reported(Config) ->
    case {wasi_fs:backend(), os:type()} of
        {native, {unix, linux}} ->
            {ok, Proc} = wasi_fs:preopen("/proc/self"),
            {ok, Status} = wasi_fs:open(Proc, ~"status", [read]),
            ?assertMatch({ok, #{type := regular}}, wasi_fs:stat_fd(Status)),
            ?assertEqual({error, ?EINVAL}, wasi_fs:sync(Status)),
            ok = wasi_fs:close(Status),
            ok = wasi_fs:forget(Proc),
            Data = ?config(data, Config),
            ?assertEqual("", os:cmd("mkfifo " ++ filename:join(Data, "fifo"))),
            Root = root(Data),
            {ok, Fifo} = wasi_fs:open(Root, ~"fifo", [read, write]),
            ?assertMatch({ok, #{type := other}}, wasi_fs:stat_fd(Fifo)),
            ?assertEqual(ok, wasi_fs:sync(Fifo)),
            ok = wasi_fs:close(Fifo),
            ok = wasi_fs:forget(Root);
        _ ->
            {skip, "needs Linux procfs and the native backend"}
    end.

%% A read shorter than it asked for shrinks its binary to the bytes read. A
%% shrink that fails leaves the binary its full length, the bytes past the
%% read never written, and the parent handed that binary over: 64 bytes for
%% a file of 5. Only a library built with `-DWASM_NIF_FAULTS' can make a
%% shrink fail, so the case skips on any other, unless WASM_NIF_FAULTS is
%% set, as it is in the CI job "NIF checks", where it fails instead.
a_short_read_whose_shrink_fails_hands_over_nothing(Config) ->
    case {wasi_fs:backend(), fault_build()} of
        {native, true} ->
            Root = unicode:characters_to_list(?config(data, Config)),
            {ok, H} = wasi_file_nif:open_at(Root, ~"note.txt", 0, 0),
            ok = wasi_file_nif:fail_next_shrink(),
            ?assertEqual({error, enomem}, wasi_file_nif:pread(H, 0, 64)),
            ?assertEqual({ok, ~"hello"}, wasi_file_nif:pread(H, 0, 64)),
            ok = wasi_file_nif:close(H);
        {native, false} ->
            case os:getenv("WASM_NIF_FAULTS") of
                "1" -> ct:fail("the file NIF has no -DWASM_NIF_FAULTS");
                _ -> {skip, "needs a build with -DWASM_NIF_FAULTS"}
            end;
        _ ->
            {skip, "no native backend built"}
    end.

%% Whether the library has the hook, which arms it: the case arms it again
%% right before the read it is for.
fault_build() ->
    try wasi_file_nif:fail_next_shrink() of
        ok -> true
    catch
        error:{nif_not_loaded, _} -> false
    end.

%% A followed link whose target names a sibling, below the preopen:
%% `sub/lnk' pointing at `f'. The second step of the chain handed back the
%% directory it was given, unowned, and the walk closed that directory and
%% then stated `f' through the closed number: EBADF, or, had another thread
%% opened something under that number in between, `f' in whatever directory
%% it was. Fail-first: on the parent both calls answered `{error, ?EBADF}'.
a_followed_link_names_its_sibling_in_a_subdirectory(Config) ->
    case wasi_fs:backend() of
        fallback ->
            {skip, "no native backend built"};
        native ->
            Data = ?config(data, Config),
            Sub = filename:join(Data, "sub"),
            ok = file:write_file(filename:join(Sub, "f"), <<"hello">>),
            ok = file:make_symlink("f", filename:join(Sub, "lnk")),
            Root = root(Data),
            ?assertMatch({ok, #{size := 5, type := regular}},
                         wasi_fs:stat(Root, ~"sub/lnk", follow)),
            ?assertEqual(ok, wasi_fs:set_times(Root, ~"sub/lnk",
                                               1_000_000_000, 2_000_000_000,
                                               follow)),
            {ok, Info} = file:read_file_info(filename:join(Sub, "f"),
                                             [{time, posix}]),
            ?assertEqual(2, Info#file_info.mtime)
    end.

%% Links are counted across a whole resolution. Counted per level of nesting,
%% a link whose text names other links many times over multiplied: `e',
%% naming `d' (a link to ".") eight times, is nine links in `e/note.txt', and
%% stayed within a budget of eight per level, and three levels of such links
%% of 2,048 components each are billions of hops. Eight in all is the budget
%% now, so seven `d's still resolve. Fail-first: on the parent the open of
%% `e/note.txt' succeeded.
links_are_counted_across_the_whole_resolution(Config) ->
    case wasi_fs:backend() of
        fallback ->
            {skip, "no native backend built"};
        native ->
            Data = ?config(data, Config),
            ok = file:make_symlink(".", filename:join(Data, "d")),
            Eight = string:join(lists:duplicate(8, "d"), "/"),
            Seven = string:join(lists:duplicate(7, "d"), "/"),
            ok = file:make_symlink(Eight, filename:join(Data, "e")),
            ok = file:make_symlink(Seven, filename:join(Data, "e7")),
            Root = root(Data),
            ?assertEqual({error, ?ELOOP},
                         wasi_fs:open(Root, ~"e/note.txt", [read])),
            {ok, H} = wasi_fs:open(Root, ~"e7/note.txt", [read]),
            ?assertEqual({ok, ~"hello"}, wasi_fs:pread(H, 0, 5)),
            ok = wasi_fs:close(H)
    end.

%% A ".." lands on the directory the walk came down from, or is refused. The
%% depth counter alone trusted the tree to stay still: another agent on the
%% same preopen renaming an ancestor while a walk was below it moved the
%% walk's directory up, and the ".." the counter still allowed left the
%% preopen. One process moves `x/y' up to the preopen and back while another
%% stats `x/y/z/' and three `..' to `secret/key.txt', which names nothing
%% inside the preopen; the `.' components between widen the window.
%% Fail-first: on the parent the stat found the secret file above the
%% preopen.
a_dot_dot_never_leaves_the_preopen_while_the_tree_moves(Config) ->
    case wasi_fs:backend() of
        fallback ->
            {skip, "no native backend built"};
        native ->
            Data = ?config(data, Config),
            ok = filelib:ensure_path(filename:join([Data, "x", "y", "z"])),
            Root = root(Data),
            Path = <<"x/y/z/", (binary:copy(<<"./">>, 200))/binary,
                     "../../../secret/key.txt">>,
            Mover = spawn_link(fun() -> move(Data) end),
            Escaped = lists:sum([escaped(wasi_fs:stat(Root, Path, nofollow))
                                 || _ <- lists:seq(1, 3000)]),
            unlink(Mover),
            exit(Mover, kill),
            ?assertEqual(0, Escaped)
    end.

escaped({ok, _}) -> 1;
escaped({error, _}) -> 0.

move(Data) ->
    In = filename:join([Data, "x", "y"]),
    Up = filename:join(Data, "y"),
    _ = file:rename(In, Up),
    _ = file:rename(Up, In),
    move(Data).

%% A walk keeps the identity of each directory it enters, and has room for
%% 64 levels before it moves them to the heap: a path 80 levels down and 80
%% back up checks every ".." against an identity recorded after the move.
a_walk_deeper_than_its_own_room_comes_back_up(Config) ->
    case wasi_fs:backend() of
        fallback ->
            {skip, "no native backend built"};
        native ->
            Data = ?config(data, Config),
            Down = lists:duplicate(80, "d"),
            ok = filelib:ensure_path(filename:join([Data | Down])),
            Root = root(Data),
            Path = iolist_to_binary([lists:join("/", Down),
                                     lists:duplicate(80, "/.."),
                                     "/note.txt"]),
            {ok, H} = wasi_fs:open(Root, Path, [read]),
            ?assertEqual({ok, ~"hello"}, wasi_fs:pread(H, 0, 5)),
            ok = wasi_fs:close(H),
            Out = iolist_to_binary([lists:join("/", Down),
                                    lists:duplicate(81, "/.."), "/x"]),
            ?assertEqual({error, ?ENOTCAPABLE}, wasi_fs:open(Root, Out, [read]))
    end.

%% A listing is read in batches, so it never holds a dirty I/O scheduler for
%% the whole of a directory. On a node with one, a `stat' made while 20,000
%% entries are listed with their types waits for one batch at most, not for
%% the listing. Fail-first: on the parent the stat waited about as long as
%% the whole listing took.
a_listing_lets_other_file_work_through(Config) ->
    case wasi_fs:backend() of
        fallback ->
            {skip, "no native backend built"};
        native ->
            Dir = filename:join(?config(data, Config), "many"),
            ok = filelib:ensure_path(Dir),
            _ = [ok = file:write_file(filename:join(Dir, integer_to_list(I)),
                                      <<>>)
                 || I <- lists:seq(1, 20000)],
            {ok, Peer, _} =
                peer:start_link(#{connection => standard_io,
                                  args => ["+SDio", "1"
                                           | ["-pa" | code:get_path()]]}),
            try
                {Listed, ListUs, WaitUs} =
                    peer:call(Peer, ?MODULE, list_while_stating, [Dir],
                              120000),
                ct:pal("listed ~b entries in ~b us; the longest stat waited "
                       "~b us", [Listed, ListUs, WaitUs]),
                ?assertEqual(20000, Listed),
                %% Under a sanitizer the emulator is several times slower
                %% throughout, so the times are reported, not asserted.
                case os:getenv("WASM_NIF_SANITIZE") of
                    false ->
                        ?assert(WaitUs * 4 < ListUs, {waited, WaitUs, ListUs});
                    _ ->
                        ok
                end
            after
                peer:stop(Peer)
            end
    end.

%% On the peer: list `Dir' in one process while another stats a name in it
%% over and over, and answer how long the listing took and the longest any
%% stat took.
list_while_stating(Dir) ->
    {ok, _} = application:ensure_all_started(wasm),
    {ok, Root} = wasi_fs:preopen(Dir),
    Self = self(),
    _ = spawn_link(fun() ->
                       T0 = erlang:monotonic_time(microsecond),
                       {ok, Es} = wasi_fs:list_types(Root),
                       T1 = erlang:monotonic_time(microsecond),
                       Self ! {listed, length(Es), T1 - T0}
                   end),
    stat_until_listed(Root, 0).

stat_until_listed(Root, Max) ->
    receive
        {listed, N, Us} -> {N, Us, Max}
    after 0 ->
        T0 = erlang:monotonic_time(microsecond),
        {ok, _} = wasi_fs:stat(Root, ~"1", nofollow),
        T1 = erlang:monotonic_time(microsecond),
        stat_until_listed(Root, max(Max, T1 - T0))
    end.
