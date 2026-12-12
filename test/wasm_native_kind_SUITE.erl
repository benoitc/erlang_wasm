%% A memory of the `native' kind, as a whole memory.
%%
%% Its bytes are a region the memory library holds (`wasm_mem_nif'), and
%% everything else about it is what `wasm_memory' and `wasm_keeper' promise of
%% any memory: the same bounds, the same traps, the same answers to a growth
%% that is refused, one row in the registry, and pages that go back when the
%% last holder does. `wasm_native_memory_SUITE' asks the library directly; this
%% suite asks through `wasm_memory' and through an instance run by the
%% interpreter, and where an answer has to be the default kind's it runs the
%% same steps on a default memory and compares the two.
%%
%% The `native' group skips when the library did not build. The `refused'
%% group runs either way: it is what a caller is told when a memory of this
%% kind cannot be made.
-module(wasm_native_kind_SUITE).

-compile([export_all, nowarn_export_all]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").
-include("wasm.hrl").
-include("wasm_exec.hrl").

-define(PAGE, 65536).
-define(OOB, out_of_bounds_memory_access).

suite() -> [{timetrap, {seconds, 120}}].

all() -> [{group, refused}, {group, native}].

groups() ->
    [{refused, [],
      [native_is_refused_where_the_library_is_not_built,
       a_runner_refuses_a_kind_it_does_not_have,
       native_is_refused_for_a_memory_it_cannot_be,
       a_restore_refuses_a_kind_it_cannot_have]},
     {native, [],
      [a_native_memory_is_a_memory,
       a_command_runs_on_a_native_memory,
       every_width_traps_at_the_end_of_memory,
       an_address_that_overflows_traps,
       an_empty_range_is_in_bounds_up_to_the_size,
       unaligned_accesses_match_a_binary,
       a_store_keeps_the_low_bits_of_its_value,
       growth_reaches_the_maximum_and_not_past_it,
       a_second_handle_sees_the_growth,
       the_page_budget_follows_the_size,
       growth_past_the_node_budget_answers_as_the_default_kind,
       growth_past_an_instance_limit_answers_as_the_default_kind,
       a_memory_past_the_node_budget_is_not_made,
       a_grower_killed_before_its_commit_leaves_the_size,
       a_grower_killed_while_it_begins_leaves_the_size,
       the_keeper_dies_at_every_step_of_a_growth,
       a_published_growth_is_finished_for_a_dead_grower,
       an_unpublished_growth_is_undone_for_a_dead_grower,
       a_commit_with_nothing_staged_is_given_back,
       a_growth_the_region_refuses_is_given_back,
       fills_and_copies_match_a_binary,
       copies_between_the_two_kinds_match_a_binary,
       data_segments_initialise_the_memory,
       atomic_operations_answer_as_the_default_kind,
       atomic_instructions_run_on_an_unshared_memory,
       read_and_write_memory_answer_as_the_default_kind,
       free_returns_the_budget_and_a_kept_handle_traps,
       destroy_returns_the_budget_and_a_kept_handle_traps,
       a_holder_that_dies_releases_the_memory,
       an_access_after_the_region_is_retired_traps,
       a_release_gives_the_pages_back,
       a_keeper_killed_while_it_retires_gives_the_pages_back,
       a_snapshot_captures_the_bytes_written,
       a_native_memory_is_made_from_an_image,
       only_the_slots_that_are_not_zero_are_written,
       a_restore_crosses_the_two_kinds,
       two_native_restores_share_nothing,
       a_native_restore_charges_every_page_and_gives_them_back,
       a_native_restore_past_the_instance_limit_is_refused,
       a_released_image_is_not_restored_into_a_native_memory]}].

init_per_group(native, Config) ->
    case wasm_mem_nif:available() of
        true -> Config;
        false -> {skip, "the memory NIF is not built"}
    end;
init_per_group(_Group, Config) ->
    Config.

end_per_group(_Group, _Config) -> ok.

init_per_testcase(_Case, Config) ->
    _ = application:stop(wasm),
    application:unset_env(wasm, keeper_hook),
    application:unset_env(wasm, page_limit),
    {ok, _} = application:ensure_all_started(wasm),
    %% The node budget lives in `persistent_term' and outlives the
    %% application, so a case that lowered it would lower it for the next.
    ok = wasm_engine:set_page_limit(16384),
    Config.

end_per_testcase(_Case, _Config) ->
    ok = wasm_engine:set_page_limit(16384),
    application:unset_env(wasm, keeper_hook),
    _ = application:stop(wasm),
    ok.

%%% -------------------------------------------------------------- refused ---

%% Without the library the kind is refused by name, and nothing is charged or
%% registered for it. With the library built, the same is true of a node that
%% is told it has none.
native_is_refused_where_the_library_is_not_built(_Config) ->
    Available = wasm_mem_nif:available(),
    Base = pages(),
    Rows = wasm_keeper:resources(),
    try
        persistent_term:put({wasm_mem_nif, available}, false),
        Refused = {error, {memory_kind, native, unavailable}},
        ?assertEqual(Refused, wasm_memory:new(1, 4, #{kind => native})),
        ?assertEqual(Refused, wasm_memory:create(#limits{min = 1},
                                                 #{kind => native})),
        %% An instance that was to define one is not made.
        ?assertMatch({error, #{}},
                     wasm:instantiate(own_module(), #{},
                                      #{memory_opts =>
                                            #{0 => #{kind => native}}})),
        %% The default kind is untouched by any of it.
        {ok, M} = wasm_memory:new(1, 4),
        ok = wasm_memory:store(M, 0, 4, 7),
        ?assertEqual(7, wasm_memory:load(M, 0, 4)),
        ok = wasm_memory:free(M)
    after
        persistent_term:put({wasm_mem_nif, available}, Available)
    end,
    ?assertEqual({Base, Rows}, {pages(), wasm_keeper:resources()}).

%% A WASI runner takes `memory' as `wasm:precompile/2' does, and answers a
%% kind it does not have, or one it cannot make here, as an error. Fail-first:
%% the runners gave `memory' to the import builder, which ignored it.
a_runner_refuses_a_kind_it_does_not_have(_Config) ->
    Cat = catcat(),
    ?assertMatch({error, #{kind := bad_memory, ctx := #{memory := bogus}}},
                 wasi_preview2:run_command(Cat, <<>>, #{memory => bogus})),
    ?assertMatch({error, #{kind := bad_memory}},
                 wasi_preview3:run_command(Cat, <<>>, #{memory => "native"})),
    ?assertMatch({error, #{kind := bad_memory}},
                 wasi_preview2:run_serve(Cat, #{}, #{memory => 7})),
    Available = wasm_mem_nif:available(),
    try
        persistent_term:put({wasm_mem_nif, available}, false),
        ?assertMatch({error, _},
                     wasi_preview2:run_command(Cat, <<>>, #{memory => native}))
    after
        persistent_term:put({wasm_mem_nif, available}, Available)
    end,
    ?assertMatch({ok, #{stdout := <<"hi">>}},
                 wasi_preview2:run_command(Cat, <<"hi">>,
                                           #{memory => words64})).

%% A thread-shared memory is never of this kind, whether or not the library
%% is built, and a 64-bit one is not where it is: with an image to copy or
%% without one.
native_is_refused_for_a_memory_it_cannot_be(_Config) ->
    Base = pages(),
    Image = wasm_memory:image_of(binary:copy(<<1>>, ?PAGE)),
    [?assertEqual({error, {memory_kind, native, shared}},
                  wasm_memory:create(#limits{min = 1, max = 2, shared = true},
                                     Opts))
     || Opts <- [#{kind => native}, #{kind => native, image => Image}]],
    [begin
         Sixty4 = wasm_memory:create(#limits{min = 1, index_type = i64},
                                     Opts),
         case wasm_mem_nif:available() of
             true -> ?assertEqual({error, {memory_kind, native, memory64}},
                                  Sixty4);
             false -> ?assertEqual({error, {memory_kind, native, unavailable}},
                                   Sixty4)
         end
     end || Opts <- [#{kind => native}, #{kind => native, image => Image}]],
    ?assertEqual({error, {memory_kind, sparse}},
                 wasm_memory:new(1, 4, #{kind => sparse})),
    ?assertEqual(Base, pages()).

%% A restore makes each memory of the kind asked, from the image. A kind the
%% runtime does not have, a 64-bit memory asked to be native and a native one
%% asked where the library is not built are refused by name, before anything
%% is built: no instance, no page, and the image restores as before
%% afterwards. Fail-first: every kind but the default was refused without a
%% reason.
a_restore_refuses_a_kind_it_cannot_have(_Config) ->
    {ok, H} = wasm:load(own_bytes()),
    {ok, I} = wasm:instantiate(H, #{}, #{snapshotable => true}),
    {ok, []} = wasm:call(I, ~"st8", [5, 9]),
    {ok, Snap} = wasm:snapshot(I),
    ok = wasm:destroy(I),
    {ok, H64} = wasm:load(sixty4_bytes()),
    {ok, I64} = wasm:instantiate(H64, #{}, #{snapshotable => true}),
    {ok, Snap64} = wasm:snapshot(I64),
    ok = wasm:destroy(I64),
    Base = pages(),
    Rows = wasm_keeper:resources(),
    Native = #{memory_opts => #{0 => #{kind => native}}},
    ?assertMatch({error, #{class := invalid, kind := snapshot_memory_kind,
                           ctx := #{memory := 0, kind := sparse}}},
                 wasm:restore(Snap, #{},
                              #{memory_opts => #{0 => #{kind => sparse}}})),
    ?assertMatch({error, #{class := invalid, kind := snapshot_memory_kind,
                           ctx := #{memory := 0, kind := native,
                                    reason := memory64}}},
                 wasm:restore(Snap64, #{}, Native)),
    Available = wasm_mem_nif:available(),
    try
        persistent_term:put({wasm_mem_nif, available}, false),
        ?assertMatch({error, #{class := invalid, kind := snapshot_memory_kind,
                               ctx := #{memory := 0, kind := native,
                                        reason := unavailable}}},
                     wasm:restore(Snap, #{}, Native))
    after
        persistent_term:put({wasm_mem_nif, available}, Available)
    end,
    ?assertEqual({Base, Rows}, {pages(), wasm_keeper:resources()}),
    %% Naming the default kind asks for nothing.
    {ok, R} = wasm:restore(Snap, #{},
                           #{memory_opts => #{0 => #{kind => words64}}}),
    ?assertEqual(words64, wasm_memory:kind(mem(R))),
    ?assertEqual({ok, <<9>>}, wasm:read_memory(R, 5, 1)),
    ok = wasm:destroy(R),
    ok = wasm:release(Snap),
    ok = wasm:release(Snap64).

%%% ----------------------------------------------------------- a memory ---

%% What the rest of the runtime asks of any memory, answered by this one.
a_native_memory_is_a_memory(_Config) ->
    M = native(2, 4),
    ?assert(wasm_memory:is_mem(M)),
    ?assertEqual(native, wasm_memory:kind(M)),
    ?assertEqual(2, wasm_memory:size_pages(M)),
    ?assertEqual(2 * ?PAGE, wasm_memory:size_bytes(M)),
    ?assertEqual(#limits{min = 2, max = 4}, wasm_memory:limits(M)),
    ?assertNot(wasm_memory:is_shared(M)),
    ?assert(wasm_memory:fits(M, 2 * ?PAGE - 4, 4)),
    ?assert(wasm_memory:fits(M, 2 * ?PAGE, 0)),
    ?assertNot(wasm_memory:fits(M, 2 * ?PAGE - 3, 4)),
    ?assertEqual(ok, wasm_memory:refresh(M)),
    ?assertEqual(ok, wasm_memory:store_r(M, ?PAGE - 2, 4, 16#04030201)),
    ?assertEqual(16#04030201, wasm_memory:load(M, ?PAGE - 2, 4)),
    Whole = wasm_memory:to_binary(M),
    ?assertEqual(2 * ?PAGE, byte_size(Whole)),
    ?assertEqual(<<0, 1, 2, 3, 4, 0>>, binary:part(Whole, ?PAGE - 3, 6)),
    %% A page nothing wrote is `zero' in an image, as for any memory.
    {ok, 2, M} = wasm_memory:grow(M, 1),
    ?assertMatch({P0, P1, zero} when is_binary(P0) andalso is_binary(P1),
                 wasm_memory:image(M)),
    ?assertEqual(wasm_memory:image_of(wasm_memory:to_binary(M)),
                 wasm_memory:image(M)),
    ?assertEqual(#limits{min = 3, max = 4}, wasm_memory:limits(M)),
    ok = wasm_memory:free(M).

%%% --------------------------------------------------------------- bounds ---

%% The last address a value of each width fits at, and every address after it
%% up to one past the size. A trap names the access and the size, as it does
%% on a default memory, and a store that traps writes none of its bytes.
every_width_traps_at_the_end_of_memory(_Config) ->
    N = native(1, 2),
    W = default(1, 2),
    {ok, I} = wasm:instantiate(imports_module(), imports(N, W)),
    Tail = noise(16, 1),
    [begin
         ok = wasm_memory:store_bytes(M, ?PAGE - 16, Tail),
         [begin
              Last = ?PAGE - Nb,
              <<Want:(Nb * 8)/little>> = binary:part(Tail, 16 - Nb, Nb),
              ?assertEqual({Nb, Want}, {Nb, wasm_memory:load(M, Last, Nb)}),
              ?assertEqual({Nb, ok},
                           {Nb, wasm_memory:store(M, Last, Nb, Want)}),
              [begin
                   Trap = {trap, ?OOB, #{addr => A, size => Nb,
                                         limit => ?PAGE}},
                   ?assertEqual({Nb, A, Trap},
                                {Nb, A, trapped(fun() ->
                                                    wasm_memory:load(M, A, Nb)
                                                end)}),
                   ?assertEqual({Nb, A, Trap},
                                {Nb, A, trapped(fun() ->
                                                    wasm_memory:store(M, A, Nb,
                                                                      -1)
                                                end)})
               end || A <- lists:seq(Last + 1, ?PAGE + 1)]
          end || Nb <- [1, 2, 3, 4, 5, 6, 7, 8]],
         ?assertEqual(Tail, wasm_memory:load_bytes(M, ?PAGE - 16, 16))
     end || M <- [N, W]],
    %% And the instructions, on the `native' memory.
    [begin
         Last = ?PAGE - Nb,
         <<Want:(Nb * 8)/little>> = binary:part(Tail, 16 - Nb, Nb),
         ?assertEqual({Nb, {ok, [Want]}},
                      {Nb, call(I, load_name(Nb), [Last])}),
         ?assertEqual({Nb, {ok, []}},
                      {Nb, call(I, store_name(Nb), [Last, Want])}),
         [begin
              ?assertMatch({Nb, A, {error, #{class := trap, kind := ?OOB}}},
                           {Nb, A, call(I, load_name(Nb), [A])}),
              ?assertMatch({Nb, A, {error, #{class := trap, kind := ?OOB}}},
                           {Nb, A, call(I, store_name(Nb), [A, 16#55])})
          end || A <- lists:seq(Last + 1, ?PAGE + 1)]
     end || Nb <- [1, 2, 4, 8]],
    ?assertEqual(Tail, wasm_memory:load_bytes(N, ?PAGE - 16, 16)),
    ok = wasm:destroy(I),
    ok = wasm_memory:free(N),
    ok = wasm_memory:free(W).

%% An address near the top of 32 bits, of 64 bits, and past what 64 bits hold:
%% the end of the access is never computed in a width it can wrap in, so each
%% of these traps and none reads or writes the start of the memory.
an_address_that_overflows_traps(_Config) ->
    M = native(1, 4),
    Other = default(1, 4),
    Mark = noise(64, 2),
    ok = wasm_memory:store_bytes(M, 0, Mark),
    ok = wasm_memory:store_bytes(M, ?PAGE - 64, Mark),
    Far = [16#FFFFFFFF, 16#FFFFFFFF - 7, 1 bsl 32, (1 bsl 63) - 1, 1 bsl 63,
           16#FFFFFFFFFFFFFFFF, 16#FFFFFFFFFFFFFFF9, 1 bsl 64, (1 bsl 64) + 8,
           1 bsl 80],
    Seg = ~"0123456789abcdef",
    [begin
         Ops = [fun() -> wasm_memory:load(M, A, 8) end,
                fun() -> wasm_memory:load(M, A, 1) end,
                fun() -> wasm_memory:store(M, A, 8, -1) end,
                fun() -> wasm_memory:store(M, A, 1, -1) end,
                fun() -> wasm_memory:load_bytes(M, A, 9) end,
                fun() -> wasm_memory:store_bytes(M, A, Seg) end,
                fun() -> wasm_memory:fill(M, A, 1, 9) end,
                fun() -> wasm_memory:copy(M, A, 0, 9) end,
                fun() -> wasm_memory:copy(M, 0, A, 9) end,
                fun() -> wasm_memory:copy(M, A, Other, 0, 9) end,
                fun() -> wasm_memory:copy(Other, 0, M, A, 9) end,
                fun() -> wasm_memory:init(M, A, Seg, 0, 9) end,
                fun() -> wasm_memory:atomic_load(M, A band (bnot 7), 8) end,
                fun() -> wasm_memory:atomic_store(M, A band (bnot 7), 8, 1) end,
                fun() -> wasm_memory:atomic_rmw(M, A band (bnot 7), 8, add, 1)
                end,
                fun() -> wasm_memory:atomic_cmpxchg(M, A band (bnot 7), 8, 0,
                                                    1)
                end],
         [?assertMatch({A, K, {trap, ?OOB, _}}, {A, K, trapped(Op)})
          || {K, Op} <- lists:enumerate(Ops)],
         ?assertNot(wasm_memory:fits(M, A, 9))
     end || A <- Far],
    %% A length that carries the end past 64 bits from an address in bounds.
    [?assertMatch({Len, {trap, ?OOB, _}}, {Len, trapped(Op)})
     || Len <- [16#FFFFFFFFFFFFFFFF, 1 bsl 64, (1 bsl 64) - 15],
        Op <- [fun() -> wasm_memory:load_bytes(M, 16, Len) end,
               fun() -> wasm_memory:fill(M, 16, 1, Len) end,
               fun() -> wasm_memory:copy(M, 16, 0, Len) end,
               fun() -> wasm_memory:copy(M, 0, 16, Len) end]],
    ?assertEqual({Mark, Mark}, {wasm_memory:load_bytes(M, 0, 64),
                                wasm_memory:load_bytes(M, ?PAGE - 64, 64)}),
    ?assertEqual(binary:copy(<<0>>, 64), wasm_memory:load_bytes(Other, 0, 64)),
    %% An instruction adds its offset to a 32-bit base: 2^33 - 2 here, which
    %% a 32-bit sum would bring back to the memory's last bytes.
    {ok, I} = wasm:instantiate(imports_module(), imports(M, Other)),
    ?assertMatch({error, #{class := trap, kind := ?OOB,
                           ctx := #{addr := 16#1FFFFFFFE}}},
                 call(I, ~"far", [-1])),
    ?assertMatch({error, #{class := trap, kind := ?OOB}},
                 call(I, ~"far", [1])),
    ?assertMatch({error, #{class := trap, kind := ?OOB}},
                 call(I, ~"ld32", [-4])),
    ?assertMatch({error, #{class := trap, kind := ?OOB}},
                 call(I, ~"st64", [-8, 1])),
    %% The module's active segment is at 32, and nothing else moved.
    ?assertEqual({put_bytes(Mark, 32, ~"active"), Mark},
                 {wasm_memory:load_bytes(M, 0, 64),
                  wasm_memory:load_bytes(M, ?PAGE - 64, 64)}),
    ok = wasm:destroy(I),
    ok = wasm_memory:free(M),
    ok = wasm_memory:free(Other).

%% A range of no bytes may start at the size itself, and one byte further
%% traps, whatever the operation. `memory_copy.wast' and `memory_fill.wast'
%% assert it.
an_empty_range_is_in_bounds_up_to_the_size(_Config) ->
    M = native(1, 2),
    Other = default(1, 2),
    Empty = [fun(A) -> wasm_memory:load_bytes(M, A, 0) end,
             fun(A) -> wasm_memory:store_bytes(M, A, <<>>) end,
             fun(A) -> wasm_memory:fill(M, A, 1, 0) end,
             fun(A) -> wasm_memory:copy(M, A, 0, 0) end,
             fun(A) -> wasm_memory:copy(M, 0, A, 0) end,
             fun(A) -> wasm_memory:copy(M, A, Other, 0, 0) end,
             fun(A) -> wasm_memory:copy(Other, 0, M, A, 0) end,
             fun(A) -> wasm_memory:init(M, A, ~"abc", 3, 0) end],
    [begin
         ?assert(lists:member(Op(?PAGE), [ok, <<>>]), {at_the_size, K}),
         ?assertMatch({K, {trap, ?OOB, _}},
                      {K, trapped(fun() -> Op(?PAGE + 1) end)})
     end || {K, Op} <- lists:enumerate(Empty)],
    ok = wasm_memory:free(M),
    ok = wasm_memory:free(Other).

%%% ------------------------------------------------------- loads and stores ---

%% Every width at every offset from a word, read and written through
%% `wasm_memory' and through the instructions, against a binary.
unaligned_accesses_match_a_binary(_Config) ->
    M = native(1, 2),
    W = default(1, 2),
    {ok, I} = wasm:instantiate(imports_module(), imports(M, W)),
    Bytes = noise(256, 3),
    ok = wasm_memory:store_bytes(M, 4096 - 128, Bytes),
    Base = 4096 - 128,
    Final =
        lists:foldl(
          fun({Off, Nb}, Model) ->
                  A = Base + Off,
                  <<Want:(Nb * 8)/little>> = binary:part(Model, Off, Nb),
                  ?assertEqual({A, Nb, Want},
                               {A, Nb, wasm_memory:load(M, A, Nb)}),
                  ?assertEqual({A, Nb, {ok, [Want]}},
                               {A, Nb, call(I, load_name(Nb), [A])}),
                  V = (Off * 16#0123456789ABCDEF + Nb) band mask(Nb),
                  case Off rem 2 of
                      0 -> ok = wasm_memory:store(M, A, Nb, V);
                      1 -> {ok, []} = call(I, store_name(Nb), [A, V])
                  end,
                  Model1 = put_bytes(Model, Off, <<V:(Nb * 8)/little>>),
                  ?assertEqual({A, Nb, Model1},
                               {A, Nb, wasm_memory:load_bytes(M, Base, 256)}),
                  Model1
          end, Bytes,
          [{Off, Nb} || Off <- lists:seq(100, 131), Nb <- [1, 2, 4, 8]]),
    ?assertEqual(Final, wasm_memory:load_bytes(M, Base, 256)),
    ok = wasm:destroy(I),
    ok = wasm_memory:free(M),
    ok = wasm_memory:free(W).

%% A store narrower than its operand writes the operand's low bits and leaves
%% the bytes beside it alone: `i32.store8', `i32.store16', and the three
%% narrow stores of an `i64', with every high bit set in what is not kept.
a_store_keeps_the_low_bits_of_its_value(_Config) ->
    M = native(1, 2),
    W = default(1, 2),
    {ok, I} = wasm:instantiate(imports_module(), imports(M, W)),
    Guard = binary:copy(<<16#AA>>, 32),
    [begin
         ok = wasm_memory:store_bytes(M, 64, Guard),
         {ok, []} = call(I, Name, [75, V]),
         Low = V band mask(Nb),
         ?assertEqual({Name, put_bytes(Guard, 11, <<Low:(Nb * 8)/little>>)},
                      {Name, wasm_memory:load_bytes(M, 64, 32)})
     end || {Name, Nb, V} <- [{~"st8", 1, 16#12345678},
                              {~"st8", 1, -1},
                              {~"st16", 2, 16#12345678},
                              {~"st16", 2, -2},
                              {~"st64_8", 1, 16#0123456789ABCDEF},
                              {~"st64_16", 2, 16#0123456789ABCDEF},
                              {~"st64_32", 4, 16#0123456789ABCDEF},
                              {~"st64_32", 4, -3}]],
    %% And `wasm_memory:store/4', which masks what it is given.
    [begin
         ok = wasm_memory:store_bytes(M, 64, Guard),
         ok = wasm_memory:store(M, 75, Nb, V),
         Low = V band mask(Nb),
         ?assertEqual({Nb, V, put_bytes(Guard, 11, <<Low:(Nb * 8)/little>>)},
                      {Nb, V, wasm_memory:load_bytes(M, 64, 32)})
     end || Nb <- [1, 2, 3, 4, 5, 6, 7, 8],
            V <- [-1, 1 bsl 64, (1 bsl 70) + 16#1FF, 16#FEDCBA9876543210]],
    ok = wasm:destroy(I),
    ok = wasm_memory:free(M),
    ok = wasm_memory:free(W).

%%% --------------------------------------------------------------- growth ---

%% To the maximum a page at a time and by the rest at once, and not past it:
%% the answers are the default kind's, the old bytes stay and the new pages
%% are zero and writable to their last byte.
growth_reaches_the_maximum_and_not_past_it(_Config) ->
    Steps = fun(M) ->
                    ok = wasm_memory:store(M, ?PAGE - 8, 8,
                                           16#0102030405060708),
                    G1 = grown(wasm_memory:grow(M, 1)),
                    G0 = grown(wasm_memory:grow(M, 0)),
                    Past = grown(wasm_memory:grow(M, 3)),
                    G2 = grown(wasm_memory:grow(M, 2)),
                    Full = grown(wasm_memory:grow(M, 1)),
                    Huge = grown(wasm_memory:grow(M, 1 bsl 40)),
                    None = grown(wasm_memory:grow(M, 0)),
                    [G1, G0, Past, G2, Full, Huge, None,
                     wasm_memory:size_pages(M)]
            end,
    N = native(1, 4),
    W = default(1, 4),
    Native = Steps(N),
    ?assertEqual([{ok, 1}, {ok, 2}, {error, exceeds_max}, {ok, 2},
                  {error, exceeds_max}, {error, exceeds_max}, {ok, 4}, 4],
                 Native),
    ?assertEqual(Steps(W), Native),
    ?assertEqual(16#0102030405060708, wasm_memory:load(N, ?PAGE - 8, 8)),
    ?assert(binary:copy(<<0>>, 3 * ?PAGE)
            =:= wasm_memory:load_bytes(N, ?PAGE, 3 * ?PAGE)),
    ok = wasm_memory:store(N, 4 * ?PAGE - 8, 8, 5),
    ?assertEqual(5, wasm_memory:load(N, 4 * ?PAGE - 8, 8)),
    ?assertMatch({trap, ?OOB, #{limit := 4 * ?PAGE}},
                 trapped(fun() -> wasm_memory:load(N, 4 * ?PAGE - 7, 8) end)),
    %% A memory with no maximum stops at the address space, as the default.
    Open = native(0, undefined),
    ?assertEqual({error, exceeds_address_space},
                 grown(wasm_memory:grow(Open, 65537))),
    ?assertEqual({ok, 0}, grown(wasm_memory:grow(Open, 2))),
    ok = wasm_memory:store(Open, 2 * ?PAGE - 1, 1, 9),
    ok = wasm_memory:free(Open),
    %% The instruction answers the old size, or -1.
    N2 = native(1, 3),
    {ok, I} = wasm:instantiate(imports_module(), imports(N2, W)),
    ?assertEqual([{ok, [1]}, {ok, [-1]}, {ok, [2]}, {ok, [-1]}, {ok, [3]}],
                 [call(I, ~"grow", [1]), call(I, ~"grow", [2]),
                  call(I, ~"grow", [1]), call(I, ~"grow", [1]),
                  call(I, ~"size", [])]),
    ?assertEqual({ok, []}, call(I, ~"st8", [3 * ?PAGE - 1, 7])),
    ?assertEqual({ok, [7]}, call(I, ~"ld8", [3 * ?PAGE - 1])),
    ok = wasm:destroy(I),
    [ok = wasm_memory:free(M) || M <- [N, W, N2]],
    ok.

%% A handle is an immutable record, and this kind keeps no size in it: one
%% taken before a growth, one in another process and the instances importing
%% the memory all see the size move, and reach the new pages.
a_second_handle_sees_the_growth(_Config) ->
    M = native(1, 8),
    W = default(1, 2),
    {ok, A} = wasm:instantiate(imports_module(1, 8), imports(M, W)),
    {ok, B} = wasm:instantiate(imports_module(1, 8), imports(M, W)),
    ?assertEqual({ok, [1]}, call(A, ~"grow", [2])),
    ?assertEqual({ok, [3]}, call(B, ~"size", [])),
    ?assertEqual(3, wasm_memory:size_pages(M)),
    ?assertEqual({ok, []}, call(B, ~"st8", [3 * ?PAGE - 1, 4])),
    ?assertEqual(4, wasm_memory:load(M, 3 * ?PAGE - 1, 1)),
    {ok, 3, M1} = wasm_memory:grow(M, 1),
    ?assertEqual(M, M1),
    ?assertEqual({ok, [4]}, call(A, ~"size", [])),
    ?assertEqual({ok, [4]}, call(B, ~"grow", [0])),
    Self = self(),
    P = spawn_link(fun() ->
                           Self ! {grew, self(), wasm_memory:grow(M, 2),
                                   wasm_memory:store(M, 6 * ?PAGE - 4, 4, 77)},
                           receive stop -> ok end
                   end),
    receive {grew, P, G, S} -> ?assertEqual({{ok, 4, M}, ok}, {G, S}) end,
    ?assertEqual({ok, [77]}, call(A, ~"ld32", [6 * ?PAGE - 4])),
    ?assertEqual({ok, [6]}, call(B, ~"size", [])),
    ?assertEqual(6 * ?PAGE, byte_size(wasm_memory:to_binary(M))),
    P ! stop,
    ok = wasm:destroy(A),
    ok = wasm:destroy(B),
    ok = wasm_memory:free(M),
    ok = wasm_memory:free(W).

%% The node is charged exactly the memory's pages: when it is made, after
%% each growth, after one that was refused, and nothing once it is released.
%% The registry row says the same, and the region is the size the row says.
the_page_budget_follows_the_size(_Config) ->
    Base = pages(),
    M = native(3, 10),
    Res = wasm_memory:resource(M),
    Charged = fun() ->
                      {pages() - Base, wasm_keeper:charge_of(Res), phys(Res),
                       wasm_mem_nif:size(region(Res)) div ?PAGE}
              end,
    At = fun(P) -> {P, P, #{table => 0, growth => P, arena => 0}, P} end,
    ?assertEqual(At(3), Charged()),
    {ok, 3, M} = wasm_memory:grow(M, 2),
    ?assertEqual(At(5), Charged()),
    {error, exceeds_max} = wasm_memory:grow(M, 6),
    ?assertEqual(At(5), Charged()),
    {ok, 5, M} = wasm_memory:grow(M, 5),
    ?assertEqual(At(10), Charged()),
    %% A second holder is not a second charge.
    {ok, I} = wasm:instantiate(imports_module(3, 10), imports(M, M)),
    ?assertEqual(At(10), Charged()),
    ?assertEqual({ok, [-1]}, call(I, ~"grow", [1])),
    ok = wasm:destroy(I),
    ?assertEqual(At(10), Charged()),
    ?assertEqual(Base + 10, node_charge()),
    ok = wasm_memory:free(M),
    ?assertEqual(Base, node_charge()),
    ?assertEqual(0, wasm_keeper:charge_of(Res)),
    %% An empty memory costs nothing and can still grow.
    E = native(0, 2),
    ?assertEqual(Base, pages()),
    {ok, 0, E} = wasm_memory:grow(E, 2),
    ?assertEqual(Base + 2, pages()),
    ok = wasm_memory:free(E),
    ?assertEqual(Base, node_charge()).

%% A growth the node's page budget cannot hold is refused with the default
%% kind's answer, charges nothing and leaves the memory as it was; the pages
%% that fit are still given.
growth_past_the_node_budget_answers_as_the_default_kind(_Config) ->
    Steps = fun(M) ->
                    Base = pages(),
                    ok = wasm_engine:set_page_limit(Base + 3),
                    Refused = grown(wasm_memory:grow(M, 4)),
                    Mid = {pages() - Base, wasm_memory:size_pages(M)},
                    Given = grown(wasm_memory:grow(M, 3)),
                    Full = grown(wasm_memory:grow(M, 1)),
                    ok = wasm_memory:store(M, 4 * ?PAGE - 1, 1, 3),
                    End = {pages() - Base, wasm_memory:size_pages(M)},
                    ok = wasm_engine:set_page_limit(16384),
                    ok = wasm_memory:free(M),
                    [Refused, Mid, Given, Full, End]
            end,
    Native = Steps(native(1, 64)),
    ?assertEqual([{error, page_limit}, {0, 1}, {ok, 1}, {error, page_limit},
                  {3, 4}], Native),
    ?assertEqual(Steps(default(1, 64)), Native).

%% An instance's `max_memory_pages' bounds a memory it imports. Growing past
%% it is -1 to the guest and `instance_limit' to a caller, as for the default
%% kind, and the pages under the limit are still given.
growth_past_an_instance_limit_answers_as_the_default_kind(_Config) ->
    Steps = fun(M) ->
                    Base = pages(),
                    {ok, W} = wasm_memory:new(0, 1),
                    {ok, I} = wasm:instantiate(imports_module(1, 64),
                                               imports(M, W),
                                               #{max_memory_pages => 4}),
                    Past = call(I, ~"grow", [4]),
                    Direct = grown(wasm_memory:grow(M, 4)),
                    Mid = {pages() - Base, wasm_memory:size_pages(M)},
                    In = call(I, ~"grow", [3]),
                    Full = call(I, ~"grow", [1]),
                    End = {pages() - Base, wasm_memory:size_pages(M)},
                    ok = wasm:destroy(I),
                    %% The limit was the instance's, and went with it.
                    Free = grown(wasm_memory:grow(M, 1)),
                    ok = wasm_memory:free(M),
                    ok = wasm_memory:free(W),
                    [Past, Direct, Mid, In, Full, End, Free]
            end,
    Native = Steps(native(1, 64)),
    ?assertEqual([{ok, [-1]}, {error, instance_limit}, {0, 1}, {ok, [1]},
                  {ok, [-1]}, {3, 4}, {ok, 4}], Native),
    ?assertEqual(Steps(default(1, 64)), Native),
    %% And an instance whose limit the memory is already past cannot hold it.
    Big = native(5, 8),
    {ok, W} = wasm_memory:new(0, 1),
    ?assertMatch({error, #{class := exhaustion, kind := memory_limit}},
                 wasm:instantiate(imports_module(5, 8), imports(Big, W),
                                  #{max_memory_pages => 4})),
    ok = wasm_memory:free(Big),
    ok = wasm_memory:free(W).

%% A memory the budget cannot hold is refused as the default kind is, and
%% leaves neither a charge nor a row behind.
a_memory_past_the_node_budget_is_not_made(_Config) ->
    Base = pages(),
    Rows = wasm_keeper:resources(),
    ok = wasm_engine:set_page_limit(Base + 3),
    ?assertEqual({error, page_limit}, wasm_memory:new(4, 4, #{kind => native})),
    ?assertEqual(wasm_memory:new(4, 4),
                 wasm_memory:new(4, 4, #{kind => native})),
    ?assertEqual({Base, Rows}, {pages(), wasm_keeper:resources()}),
    {ok, M} = wasm_memory:new(3, 4, #{kind => native}),
    ?assertEqual(Base + 3, pages()),
    ok = wasm_memory:free(M),
    ?assertEqual(Base, node_charge()).

%%% ------------------------------------------------------ a grower's death ---

%% A grower that began a growth and mapped its pages, then died before the
%% keeper committed it. The size has not moved in the row, the cell or the
%% region; the charge is back; the memory works to its last byte and not past
%% it; and the next growth is given and finds its pages zero.
a_grower_killed_before_its_commit_leaves_the_size(_Config) ->
    Base = pages(),
    M = native(1, 4),
    Res = wasm_memory:resource(M),
    Nif = region(Res),
    ok = wasm_memory:store(M, ?PAGE - 1, 1, 9),
    Self = self(),
    P = spawn(fun() ->
                      Begun = wasm_keeper:grow_begin(Res, make_ref(), 2, 4),
                      Staged = wasm_mem_nif:grow_stage(Nif, 3 * ?PAGE),
                      Self ! {staged, Begun, Staged},
                      receive never -> ok end
              end),
    receive {staged, B, S} -> ?assertMatch({{ok, 1}, {ok, _}}, {B, S}) end,
    %% In flight: charged and counted, and not reachable.
    ?assertEqual({Base + 3, 3, ?PAGE},
                 {pages(), wasm_keeper:charge_of(Res), wasm_mem_nif:size(Nif)}),
    ?assertEqual(1, wasm_memory:size_pages(M)),
    exit(P, kill),
    wait_until(fun() -> txn(Res) =:= none end),
    ?assertEqual({Base + 1, 1, 1, ?PAGE},
                 {node_charge(), wasm_keeper:charge_of(Res),
                  wasm_memory:size_pages(M), wasm_mem_nif:size(Nif)}),
    ?assertMatch(#{growth := 1}, phys(Res)),
    ?assertEqual(9, wasm_memory:load(M, ?PAGE - 1, 1)),
    ok = wasm_memory:store(M, ?PAGE - 8, 8, 16#1122334455667788),
    ?assertMatch({trap, ?OOB, #{limit := ?PAGE}},
                 trapped(fun() -> wasm_memory:load(M, ?PAGE, 1) end)),
    ?assertMatch({trap, ?OOB, _},
                 trapped(fun() -> wasm_memory:store(M, ?PAGE, 1, 1) end)),
    %% Nobody is left queued behind the dead grower.
    {ok, 1, M} = wasm_memory:grow(M, 3),
    ?assert(binary:copy(<<0>>, 3 * ?PAGE)
            =:= wasm_memory:load_bytes(M, ?PAGE, 3 * ?PAGE)),
    ?assertEqual(16#1122334455667788, wasm_memory:load(M, ?PAGE - 8, 8)),
    ?assertEqual(Base + 4, node_charge()),
    ok = wasm_memory:free(M),
    ?assertEqual(Base, node_charge()).

%% The same through `wasm_memory:grow/2', its process killed while the keeper
%% is still inside the call that begins the growth.
a_grower_killed_while_it_begins_leaves_the_size(_Config) ->
    Base = pages(),
    M = native(1, 4),
    Res = wasm_memory:resource(M),
    hold_keeper_at(grow_begun),
    P = spawn(fun() -> wasm_memory:grow(M, 2) end),
    Keeper = receive {held, K, grow_begun} -> K end,
    exit(P, kill),
    Keeper ! go,
    wait_until(fun() -> txn(Res) =:= none end),
    application:unset_env(wasm, keeper_hook),
    ?assertEqual({Base + 1, 1, 1, ?PAGE},
                 {node_charge(), wasm_keeper:charge_of(Res),
                  wasm_memory:size_pages(M), wasm_mem_nif:size(region(Res))}),
    {ok, 1, M} = wasm_memory:grow(M, 1),
    ok = wasm_memory:store(M, 2 * ?PAGE - 1, 1, 1),
    ok = wasm_memory:free(M),
    ?assertEqual(Base, node_charge()).

%%% ------------------------------------------------------ a keeper's death ---

%% A keeper killed at every boundary of a growth, the grower alive throughout.
%% Whatever the point, the growth completes once: the row, the size cell and
%% the region agree, and the charge is counted once.
the_keeper_dies_at_every_step_of_a_growth(_Config) ->
    [keeper_dies_growing(Point)
     || Point <- [grow_reserved, grow_begun, grow_commit_start,
                  grow_commit_chunks, grow_commit_size, txn_finished]],
    ok.

keeper_dies_growing(Point) ->
    M = native(1, 8),
    Res = wasm_memory:resource(M),
    kill_keeper_at(Point),
    Old = whereis(wasm_keeper),
    ?assertEqual({Point, {ok, 1, M}}, {Point, wasm_memory:grow(M, 1)}),
    application:unset_env(wasm, keeper_hook),
    restarted(Old),
    {_, {memory, {native, Nif}, PagesRef, _, _, _}, L, _,
     #{txn := Txn} = Ledger} = row(Res),
    ?assertEqual({Point, 2, none, 2, 2 * ?PAGE},
                 {Point, L, Txn, atomics:get(PagesRef, 1),
                  wasm_mem_nif:size(Nif)}),
    ?assertMatch(#{growth := 2}, maps:get(phys, Ledger)),
    ok = wasm_memory:store(M, 2 * ?PAGE - 8, 8, 7),
    ?assertEqual(7, wasm_memory:load(M, 2 * ?PAGE - 8, 8)),
    ?assertEqual(2, node_charge()),
    {ok, 2, M} = wasm_memory:grow(M, 1),
    ok = wasm_memory:free(M),
    ?assertEqual(0, node_charge()).

%% The region's size is the first thing a commit publishes. A keeper killed
%% right after it, and a grower that dies before the next keeper asks, leave a
%% growth whose pages are reachable: recovery finishes it, and the size cell
%% catches up with the region.
a_published_growth_is_finished_for_a_dead_grower(_Config) ->
    ?assertEqual({3, 3, 3, 3 * ?PAGE},
                 grower_and_keeper_die(grow_commit_chunks)).

%% Killed before the commit published anything, the same pair leaves a growth
%% recovery gives back.
an_unpublished_growth_is_undone_for_a_dead_grower(_Config) ->
    ?assertEqual({1, 1, 1, ?PAGE}, grower_and_keeper_die(grow_commit_start)).

%% The row's pages, the charge, the size cell and the region after a growth by
%% two whose keeper was killed at `Point' and whose grower was killed with it.
grower_and_keeper_die(Point) ->
    M = native(1, 4),
    Res = wasm_memory:resource(M),
    ok = wasm_memory:store(M, 8, 8, 16#0807060504030201),
    Old = whereis(wasm_keeper),
    P = spawn(fun() ->
                      receive go -> ok end,
                      wasm_memory:grow(M, 2),
                      receive never -> ok end
              end),
    %% The keeper kills the grower and then itself, at `Point'. Killed from
    %% here once the keeper was seen to be gone, a grower sometimes asked the
    %% next keeper first, and its growth was then completed for it.
    Once = atomics:new(1, []),
    ok = application:set_env(
           wasm, keeper_hook,
           fun(At) when At =:= Point ->
                   case atomics:compare_exchange(Once, 1, 0, 1) of
                       ok -> exit(P, kill), exit(self(), kill);
                       _ -> ok
                   end;
              (_) -> ok
           end),
    P ! go,
    wait_until(fun() -> whereis(wasm_keeper) =/= Old end),
    wait_until(fun() -> not is_process_alive(P) end),
    application:unset_env(wasm, keeper_hook),
    restarted(Old),
    %% Recovery settles the growth at the keeper's start if the grower is
    %% already dead, or at its `DOWN' if the restart came first.
    wait_until(fun() -> txn(Res) =:= none end),
    {_, {memory, {native, Nif}, PagesRef, _, _, _}, L, _, _} = row(Res),
    Pages = wasm_memory:size_pages(M),
    ?assertEqual(Pages, atomics:get(PagesRef, 1)),
    ?assertEqual(#{table => 0, growth => L, arena => 0}, phys(Res)),
    ?assertEqual(L, node_charge()),
    %% Usable to the last byte of whichever size it is, and not past it.
    ?assertEqual(16#0807060504030201, wasm_memory:load(M, 8, 8)),
    ok = wasm_memory:store(M, Pages * ?PAGE - 1, 1, 6),
    ?assertMatch({trap, ?OOB, _},
                 trapped(fun() -> wasm_memory:load(M, Pages * ?PAGE, 1) end)),
    {ok, Pages, M} = wasm_memory:grow(M, 1),
    ?assertEqual(0, wasm_memory:load(M, Pages * ?PAGE, 8)),
    Answer = {L, wasm_keeper:charge_of(Res) - 1, Pages, wasm_mem_nif:size(Nif)
              - ?PAGE},
    ok = wasm_memory:free(M),
    ?assertEqual(0, node_charge()),
    Answer.

%% A commit for pages nobody mapped publishes nothing: the keeper answers
%% `aborted', gives the growth back and stays up.
a_commit_with_nothing_staged_is_given_back(_Config) ->
    Base = pages(),
    M = native(1, 4),
    Res = wasm_memory:resource(M),
    Keeper = whereis(wasm_keeper),
    Op = make_ref(),
    ?assertEqual({ok, 1}, wasm_keeper:grow_begin(Res, Op, 2, 4)),
    ?assertEqual(aborted, wasm_keeper:grow_commit(Res, Op, {})),
    ok = wasm_keeper:ack(Res, Op),
    ?assertEqual(Keeper, whereis(wasm_keeper)),
    ?assertEqual({Base + 1, 1, 1, none},
                 {node_charge(), wasm_keeper:charge_of(Res),
                  wasm_memory:size_pages(M), txn(Res)}),
    {ok, 1, M} = wasm_memory:grow(M, 1),
    ok = wasm_memory:free(M),
    ?assertEqual(Base, node_charge()).

%% A growth the keeper allowed and the region then refused, here because the
%% region was retired under the grower: the answer is a refusal, the growth
%% is given back, and the next grower is not left queued behind it.
a_growth_the_region_refuses_is_given_back(_Config) ->
    Base = pages(),
    M = native(1, 4),
    Res = wasm_memory:resource(M),
    Nif = region(Res),
    ?assertEqual(remap, wasm_mem_nif:retire(Nif)),
    ?assertEqual({error, gone}, wasm_memory:grow(M, 2)),
    ?assertEqual({Base + 1, 1, none},
                 {node_charge(), wasm_keeper:charge_of(Res), txn(Res)}),
    ?assertEqual({error, gone}, wasm_memory:grow(M, 1)),
    ?assertEqual({error, exceeds_max}, wasm_memory:grow(M, 4)),
    ok = wasm_mem_nif:finish_release(Nif),
    ok = wasm_memory:free(M),
    ?assertEqual(Base, node_charge()).

%%% ------------------------------------------------------- fill and copy ---

%% `memory.fill' and `memory.copy' through the instructions, on ranges that
%% overlap with the destination above the source and below it and on ranges
%% that do not, short and longer than the 64 KiB above which the library
%% moves to another scheduler, against a binary.
fills_and_copies_match_a_binary(_Config) ->
    M = native(4, 4),
    W = default(1, 1),
    {ok, I} = wasm:instantiate(imports_module(4, 4), imports(M, W)),
    Model0 = noise(4 * ?PAGE, 4),
    ok = wasm_memory:store_bytes(M, 0, Model0),
    Copies = [{D, S, L} || L <- [0, 1, 7, 8, 9, 4097, ?PAGE + 13],
                           S <- [?PAGE - 5, ?PAGE + 3],
                           Delta <- [-L, -9, -1, 0, 1, 9, L],
                           D <- [S + Delta], D >= 0],
    Model1 =
        lists:foldl(
          fun({D, S, L}, Model) ->
                  ?assertEqual({D, S, L, {ok, []}},
                               {D, S, L, call(I, ~"copy", [D, S, L])}),
                  Want = put_bytes(Model, D, binary:part(Model, S, L)),
                  ?assert(Want =:= wasm_memory:to_binary(M), {copy, D, S, L}),
                  Want
          end, Model0, Copies),
    Model2 =
        lists:foldl(
          fun({A, B, L}, Model) ->
                  ?assertEqual({ok, []}, call(I, ~"fill", [A, B, L])),
                  Want = put_bytes(Model, A, binary:copy(<<B>>, L)),
                  ?assert(Want =:= wasm_memory:to_binary(M), {fill, A, B, L}),
                  Want
          end, Model1,
          [{A, B, L} || {A, L} <- [{3, 0}, {3, 1}, {4093, 9}, {?PAGE - 1, 2},
                                   {2 * ?PAGE - 7, ?PAGE + 20},
                                   {4 * ?PAGE - 5, 5}],
                        B <- [16#5A, 16#1FF]]),
    %% Out of bounds by one byte at either end: a trap, and nothing written.
    [?assertMatch({error, #{class := trap, kind := ?OOB}}, call(I, F, Args))
     || {F, Args} <- [{~"copy", [4 * ?PAGE - 8, 0, 9]},
                      {~"copy", [0, 4 * ?PAGE - 8, 9]},
                      {~"copy", [4 * ?PAGE + 1, 0, 0]},
                      {~"fill", [4 * ?PAGE - 8, 1, 9]},
                      {~"fill", [4 * ?PAGE + 1, 1, 0]},
                      {~"fill", [-1, 1, 2]}]],
    ?assert(Model2 =:= wasm_memory:to_binary(M)),
    ok = wasm:destroy(I),
    ok = wasm_memory:free(M),
    ok = wasm_memory:free(W).

%% A copy from a `native' memory into a default one and back, and between two
%% handles on one `native' memory, where the ranges may overlap: each against
%% a binary, and neither memory changed outside the range.
copies_between_the_two_kinds_match_a_binary(_Config) ->
    N = native(2, 2),
    W = default(2, 2),
    {ok, I} = wasm:instantiate(imports_module(2, 2), imports(N, W)),
    NB = noise(2 * ?PAGE, 5),
    WB = noise(2 * ?PAGE, 6),
    ok = wasm_memory:store_bytes(N, 0, NB),
    ok = wasm_memory:store_bytes(W, 0, WB),
    Ranges = [{D, S, L} || L <- [0, 1, 7, 8, 9, 4097, ?PAGE + 13],
                           S <- [0, 5, ?PAGE - 3],
                           D <- [0, 3, ?PAGE - 9],
                           S + L =< 2 * ?PAGE, D + L =< 2 * ?PAGE],
    {NEnd, WEnd} =
        lists:foldl(
          fun({D, S, L}, {NM, WM}) ->
                  ?assertEqual({ok, []}, call(I, ~"n2w", [D, S, L])),
                  WM1 = put_bytes(WM, D, binary:part(NM, S, L)),
                  ?assert(WM1 =:= wasm_memory:to_binary(W), {n2w, D, S, L}),
                  ?assertEqual({ok, []}, call(I, ~"w2n", [S, D, L])),
                  NM1 = put_bytes(NM, S, binary:part(WM1, D, L)),
                  ?assert(NM1 =:= wasm_memory:to_binary(N), {w2n, D, S, L}),
                  ok = wasm_memory:copy(N, D, N, S, L),
                  NM2 = put_bytes(NM1, D, binary:part(NM1, S, L)),
                  ?assert(NM2 =:= wasm_memory:to_binary(N), {n2n, D, S, L}),
                  {NM2, WM1}
          end, {NB, WB}, Ranges),
    %% Either side out of bounds: a trap, and neither memory written.
    [?assertMatch({error, #{class := trap, kind := ?OOB}}, call(I, F, Args))
     || F <- [~"n2w", ~"w2n"],
        Args <- [[2 * ?PAGE - 8, 0, 9], [0, 2 * ?PAGE - 8, 9],
                 [2 * ?PAGE + 1, 0, 0], [0, 2 * ?PAGE + 1, 0]]],
    ?assert(NEnd =:= wasm_memory:to_binary(N)),
    ?assert(WEnd =:= wasm_memory:to_binary(W)),
    ok = wasm:destroy(I),
    ok = wasm_memory:free(N),
    ok = wasm_memory:free(W).

%%% -------------------------------------------------------- data segments ---

%% An active segment is written when the instance is made and a passive one by
%% `memory.init', from any part of it. A segment that does not fit traps and
%% writes nothing, at instantiation as well.
data_segments_initialise_the_memory(_Config) ->
    M = native(1, 2),
    W = default(1, 2),
    {ok, I} = wasm:instantiate(imports_module(), imports(M, W)),
    ?assertEqual(~"active", wasm_memory:load_bytes(M, 32, 6)),
    ?assertEqual(<<0, 0>>, wasm_memory:load_bytes(M, 30, 2)),
    ?assertEqual({ok, []}, call(I, ~"init", [100, 2, 5])),
    ?assertEqual(<<0, "23456", 0>>, wasm_memory:load_bytes(M, 99, 7)),
    ?assertEqual({ok, []}, call(I, ~"init", [?PAGE - 10, 0, 10])),
    ?assertEqual(~"0123456789", wasm_memory:load_bytes(M, ?PAGE - 10, 10)),
    ?assertEqual({ok, []}, call(I, ~"init", [?PAGE, 10, 0])),
    Before = wasm_memory:to_binary(M),
    [?assertMatch({Args, {error, #{class := trap, kind := ?OOB}}},
                  {Args, call(I, ~"init", Args)})
     || Args <- [[?PAGE - 9, 0, 10], [0, 1, 10], [0, 11, 0], [?PAGE + 1, 0, 0],
                 [-1, 0, 2]]],
    ?assert(Before =:= wasm_memory:to_binary(M)),
    %% `wasm_memory:init/5' directly, and a segment larger than a page.
    Seg = noise(?PAGE + 100, 7),
    {ok, 1, M} = wasm_memory:grow(M, 1),
    ok = wasm_memory:init(M, ?PAGE - 50, Seg, 0, ?PAGE + 50),
    ?assert(binary:part(Seg, 0, ?PAGE + 50)
            =:= wasm_memory:load_bytes(M, ?PAGE - 50, ?PAGE + 50)),
    ok = wasm:destroy(I),
    %% An active segment past the end of the memory it is given.
    Small = native(0, 2),
    Base = pages(),
    ?assertMatch({error, #{kind := ?OOB}},
                 wasm:instantiate(imports_module(0, 2), imports(Small, W))),
    ?assertEqual(Base, pages()),
    [ok = wasm_memory:free(X) || X <- [M, W, Small]],
    ok.

%%% -------------------------------------------------------------- atomics ---

%% Every atomic operation at every width, on a `native' memory and a default
%% one given the same steps: each answers the same value, traps the same way
%% for an address that is not aligned or not in bounds, and leaves the same
%% bytes.
atomic_operations_answer_as_the_default_kind(_Config) ->
    N = native(1, 2),
    W = default(1, 2),
    Bytes = noise(128, 8),
    Vals = [0, 1, 16#7F, 16#80, 16#FFFF, 16#FFFFFFFF, 16#123456789ABCDEF0,
            16#FFFFFFFFFFFFFFFF, -1, -2, 1 bsl 64, (1 bsl 65) + 3],
    Steps =
        fun(M) ->
                ok = wasm_memory:store_bytes(M, 0, Bytes),
                [[trapped(fun() -> wasm_memory:atomic_load(M, A, Nb) end),
                  [trapped(fun() -> wasm_memory:atomic_rmw(M, A, Nb, Op, V) end)
                   || Op <- [add, sub, 'and', 'or', 'xor', xchg], V <- Vals],
                  [[trapped(fun() -> wasm_memory:atomic_store(M, A, Nb, V) end),
                    trapped(fun() -> wasm_memory:atomic_load(M, A, Nb) end)]
                   || V <- Vals],
                  trapped(fun() -> wasm_memory:atomic_store(M, A, Nb, 16#A5A5)
                          end),
                  %% One that matches and one that does not.
                  trapped(fun() ->
                                  wasm_memory:atomic_cmpxchg(
                                    M, A, Nb, 16#A5A5, 16#0102030405060708)
                          end),
                  trapped(fun() -> wasm_memory:atomic_cmpxchg(M, A, Nb, -1, 7)
                          end),
                  [trapped(fun() -> wasm_memory:atomic_cmpxchg(M, A, Nb, E, V)
                           end) || E <- Vals, V <- [5, -1]],
                  trapped(fun() -> wasm_memory:atomic_load(M, A, Nb) end),
                  wasm_memory:load_bytes(M, 0, 128)]
                 || Nb <- [1, 2, 4, 8],
                    A <- [0, 1, 2, 3, 4, 5, 6, 7, 8, 16, 24, 32 + Nb,
                          ?PAGE - Nb, ?PAGE - Nb + 1, ?PAGE, ?PAGE + 8,
                          1 bsl 32, 1 bsl 64]]
        end,
    Native = Steps(N),
    ?assert(Steps(W) =:= Native),
    %% What those answers have to be, so the two cannot agree on a mistake.
    ok = wasm_memory:store(N, 8, 8, 16#00000000FFFFFFFF),
    ?assertEqual(16#FFFFFFFF, wasm_memory:atomic_rmw(N, 8, 4, add, 1)),
    ?assertEqual(0, wasm_memory:load(N, 8, 8)),
    ?assertEqual(0, wasm_memory:atomic_rmw(N, 9, 1, sub, 1)),
    ?assertEqual(16#FF00, wasm_memory:load(N, 8, 8)),
    ?assertEqual(16#FF, wasm_memory:atomic_cmpxchg(N, 9, 1, 16#1FF, 16#234)),
    ?assertEqual(16#34, wasm_memory:atomic_cmpxchg(N, 9, 1, 0, 1)),
    ?assertEqual(16#3400, wasm_memory:atomic_load(N, 8, 8)),
    ?assertEqual({trap, unaligned_atomic, #{addr => 10, size => 4}},
                 trapped(fun() -> wasm_memory:atomic_load(N, 10, 4) end)),
    ?assertEqual({trap, ?OOB, #{addr => ?PAGE - 4, size => 8, limit => ?PAGE}},
                 trapped(fun() -> wasm_memory:atomic_store(N, ?PAGE - 4, 8, 1)
                         end)),
    ok = wasm_memory:free(N),
    ok = wasm_memory:free(W).

%% The atomic instructions on a memory that is not shared, which is what a
%% `native' memory always is. `memory.atomic.notify' answers no waiter and
%% `memory.atomic.wait32' traps, as they do on a default memory.
atomic_instructions_run_on_an_unshared_memory(_Config) ->
    Steps = fun(M) ->
                    {ok, W} = wasm_memory:new(1, 2),
                    {ok, I} = wasm:instantiate(imports_module(), imports(M, W)),
                    R = [call(I, F, Args)
                         || {F, Args} <-
                                [{~"astore", [64, 16#01020304]},
                                 {~"aload", [64]},
                                 {~"add", [64, -1]},
                                 {~"aload", [64]},
                                 {~"add8", [65, 16#1FF]},
                                 {~"aload", [64]},
                                 {~"cas64", [72, 0, -1]},
                                 {~"cas64", [72, 0, 5]},
                                 {~"cas64", [72, -1, 5]},
                                 {~"aload", [72]},
                                 {~"add", [66, 1]},
                                 {~"aload", [?PAGE - 6]},
                                 {~"aload", [?PAGE - 3]},
                                 {~"astore", [?PAGE, 1]},
                                 {~"cas64", [?PAGE - 4, 0, 1]},
                                 {~"notify", [64, 1]},
                                 {~"notify", [?PAGE, 1]},
                                 {~"notify", [66, 1]},
                                 {~"wait", [64, 0, 0]}]],
                    Bytes = wasm_memory:load_bytes(M, 64, 16),
                    ok = wasm:destroy(I),
                    ok = wasm_memory:free(M),
                    ok = wasm_memory:free(W),
                    {R, Bytes}
            end,
    {Native, Bytes} = Steps(native(1, 2)),
    ?assertMatch([{ok, []}, {ok, [16#01020304]}, {ok, [16#01020304]},
                  {ok, [16#01020303]}, {ok, [16#03]}, {ok, [16#01020203]},
                  {ok, [0]}, {ok, [-1]}, {ok, [-1]}, {ok, [5]},
                  {error, #{kind := unaligned_atomic}},
                  {error, #{kind := unaligned_atomic}},
                  %% Bounds are checked before alignment.
                  {error, #{kind := ?OOB}},
                  {error, #{kind := ?OOB}}, {error, #{kind := ?OOB}},
                  {ok, [0]}, {error, #{kind := ?OOB}},
                  {error, #{kind := unaligned_atomic}},
                  {error, #{kind := expected_shared_memory}}], Native),
    ?assertEqual(<<3, 2, 2, 1, 0, 0, 0, 0, 5, 0, 0, 0, 0, 0, 0, 0>>, Bytes),
    ?assertEqual(Steps(default(1, 2)), {Native, Bytes}).

%%% -------------------------------------------------- the embedder's view ---

%% `wasm:read_memory/3' and `wasm:write_memory/3' answer `{ok, Bytes}', `ok'
%% or an error value, and for a range out of bounds the same error as on a
%% default memory: never an atom of the library's, never an exception.
read_and_write_memory_answer_as_the_default_kind(_Config) ->
    Big = noise(2 * ?PAGE - 10, 9),
    Steps =
        fun(M) ->
                {ok, W} = wasm_memory:new(1, 2),
                {ok, I} = wasm:instantiate(imports_module(2, 2), imports(M, W)),
                R = [wasm:write_memory(I, 10, ~"hello"),
                     wasm:read_memory(I, 8, 9),
                     wasm:read_memory(I, 2 * ?PAGE, 0),
                     wasm:write_memory(I, 2 * ?PAGE, <<>>),
                     wasm:read_memory(I, 2 * ?PAGE - 2, 2),
                     wasm:read_memory(I, 2 * ?PAGE - 2, 3),
                     wasm:write_memory(I, 2 * ?PAGE - 2, <<1, 2, 3>>),
                     wasm:read_memory(I, 2 * ?PAGE + 1, 0),
                     wasm:write_memory(I, 2 * ?PAGE + 1, <<>>),
                     wasm:read_memory(I, 1 bsl 64, 1),
                     wasm:write_memory(I, 1 bsl 64, <<1>>),
                     wasm:read_memory(I, 0, 1 bsl 64),
                     wasm:read_memory(I, 16#FFFFFFFFFFFFFFFF, 2),
                     %% Longer than the 64 KiB the library moves in place.
                     wasm:write_memory(I, 5, Big),
                     wasm:read_memory(I, 5, byte_size(Big)) =:= {ok, Big},
                     wasm:read_memory(I, 0, 2 * ?PAGE)
                     =:= {ok, wasm_memory:to_binary(M)},
                     wasm:memory_size(I)],
                ok = wasm:destroy(I),
                ok = wasm_memory:free(M),
                ok = wasm_memory:free(W),
                R
        end,
    Native = Steps(native(2, 2)),
    Oob = fun(A, S) ->
                  {error, #{class => trap, kind => ?OOB,
                            msg => ~"out of bounds memory access",
                            ctx => #{addr => A, size => S,
                                     limit => 2 * ?PAGE}}}
          end,
    ?assertEqual([ok, {ok, <<0, 0, "hello", 0, 0>>}, {ok, <<>>}, ok,
                  {ok, <<0, 0>>}, Oob(2 * ?PAGE - 2, 3), Oob(2 * ?PAGE - 2, 3),
                  Oob(2 * ?PAGE + 1, 0), Oob(2 * ?PAGE + 1, 0),
                  Oob(1 bsl 64, 1), Oob(1 bsl 64, 1), Oob(0, 1 bsl 64),
                  Oob(16#FFFFFFFFFFFFFFFF, 2), ok, true, true, {ok, 2}],
                 Native),
    ?assertEqual(Steps(default(2, 2)), Native).

%%% -------------------------------------------------------------- release ---

%% `wasm_memory:free/1' gives the pages back and takes the row. A handle
%% somebody kept reaches nothing afterwards: every access is the out-of-bounds
%% trap, the size is zero, and a growth or a new holder is refused.
free_returns_the_budget_and_a_kept_handle_traps(_Config) ->
    Base = pages(),
    Rows = wasm_keeper:resources(),
    M = native(2, 8),
    {ok, 2, M} = wasm_memory:grow(M, 3),
    ok = wasm_memory:store_bytes(M, 0, noise(5 * ?PAGE, 10)),
    Res = wasm_memory:resource(M),
    Nif = region(Res),
    ?assertEqual(Base + 5, pages()),
    ok = wasm_memory:free(M),
    ?assertEqual({Base, Rows}, {node_charge(), wasm_keeper:resources()}),
    ?assertEqual(0, wasm_mem_nif:size(Nif)),
    released(M),
    %% Freeing again is nothing.
    ok = wasm_memory:free(M),
    ?assertEqual(Base, node_charge()).

%% An instance that made the memory holds it, and destroying the instance is
%% what releases it. One that imported it is one holder among others: the
%% memory lives until the last of them goes.
destroy_returns_the_budget_and_a_kept_handle_traps(_Config) ->
    Base = pages(),
    {ok, I} = wasm:instantiate(own_module(), #{},
                               #{memory_opts => #{0 => #{kind => native}}}),
    {ok, Kept} = wasm:extern(I, ~"memory"),
    ?assertEqual(native, wasm_memory:kind(Kept)),
    ?assertEqual({ok, [1]}, call(I, ~"grow", [2])),
    ?assertEqual({ok, []}, call(I, ~"st8", [3 * ?PAGE - 1, 9])),
    ?assertEqual(9, wasm_memory:load(Kept, 3 * ?PAGE - 1, 1)),
    ?assertEqual(Base + 3, pages()),
    %% The handle holds no claim of its own to give up.
    ok = wasm_memory:free(Kept),
    ?assertEqual({ok, [9]}, call(I, ~"ld8", [3 * ?PAGE - 1])),
    ok = wasm:destroy(I),
    ?assertEqual(Base, node_charge()),
    released(Kept),
    %% Imported: the importer's destroy leaves it, the last free takes it.
    M = native(1, 4),
    W = default(1, 2),
    {ok, A} = wasm:instantiate(imports_module(), imports(M, W)),
    {ok, B} = wasm:instantiate(imports_module(), imports(M, W)),
    ok = wasm_memory:free(M),
    ?assertEqual({ok, [1]}, call(A, ~"grow", [1])),
    ok = wasm:destroy(A),
    ?assertEqual({ok, []}, call(B, ~"st8", [2 * ?PAGE - 1, 3])),
    ?assertEqual(3, wasm_memory:load(M, 2 * ?PAGE - 1, 1)),
    ?assertEqual(Base + 3, pages()),
    ok = wasm:destroy(B),
    ok = wasm_memory:free(W),
    ?assertEqual(Base, node_charge()),
    released(M),
    %% A memory released before it is imported is not one to link against.
    ?assertMatch({error, #{class := link}},
                 wasm:instantiate(imports_module(), imports(M, M))),
    ?assertEqual(Base, node_charge()).

%% A standalone memory belongs to the process that made it, and goes with it
%% however that process ends.
a_holder_that_dies_releases_the_memory(_Config) ->
    Base = pages(),
    Self = self(),
    P = spawn(fun() ->
                      M = native(3, 4),
                      ok = wasm_memory:store(M, 0, 8, 1),
                      Self ! {made, M},
                      receive never -> ok end
              end),
    M = receive {made, Made} -> Made end,
    ?assertEqual(1, wasm_memory:load(M, 0, 8)),
    ?assertEqual(Base + 3, pages()),
    exit(P, kill),
    wait_until(fun() -> pages() =:= Base end),
    ?assertEqual(Base, node_charge()),
    released(M).

%% The region is retired before the size cell says so, and an access can
%% fall between the two: it passed the bounds test against the cell and the
%% region answers that nothing is there. That is the same trap, with the
%% region's size in it, from every operation.
an_access_after_the_region_is_retired_traps(_Config) ->
    M = native(2, 4),
    ok = wasm_memory:store_bytes(M, 0, noise(64, 12)),
    Nif = region(wasm_memory:resource(M)),
    ?assertEqual(remap, wasm_mem_nif:retire(Nif)),
    ?assertEqual(2, wasm_memory:size_pages(M)),
    Other = default(1, 1),
    [?assertEqual({K, {trap, ?OOB, #{addr => A, size => S, limit => 0}}},
                  {K, trapped(Op)})
     || {K, {A, S, Op}} <-
            lists:enumerate(
              [{0, 1, fun() -> wasm_memory:load(M, 0, 1) end},
               {8, 8, fun() -> wasm_memory:load(M, 8, 8) end},
               {5, 3, fun() -> wasm_memory:load(M, 5, 3) end},
               {4, 4, fun() -> wasm_memory:store(M, 4, 4, 1) end},
               {5, 7, fun() -> wasm_memory:store(M, 5, 7, 1) end},
               {3, 9, fun() -> wasm_memory:load_bytes(M, 3, 9) end},
               {3, 2, fun() -> wasm_memory:store_bytes(M, 3, <<1, 2>>) end},
               {3, 9, fun() -> wasm_memory:fill(M, 3, 1, 9) end},
               {3, 9, fun() -> wasm_memory:copy(M, 3, 20, 9) end},
               {3, 9, fun() -> wasm_memory:copy(M, 3, Other, 0, 9) end},
               {3, 9, fun() -> wasm_memory:copy(Other, 0, M, 3, 9) end},
               {3, 2, fun() -> wasm_memory:init(M, 3, ~"abc", 1, 2) end},
               {8, 4, fun() -> wasm_memory:atomic_load(M, 8, 4) end},
               {8, 8, fun() -> wasm_memory:atomic_store(M, 8, 8, 1) end},
               {8, 2, fun() -> wasm_memory:atomic_rmw(M, 8, 2, add, 1) end},
               {8, 1, fun() -> wasm_memory:atomic_cmpxchg(M, 8, 1, 0, 1) end},
               {0, 2 * ?PAGE, fun() -> wasm_memory:to_binary(M) end},
               {0, ?PAGE, fun() -> wasm_memory:image(M) end}])],
    ?assertEqual(binary:copy(<<0>>, 16), wasm_memory:load_bytes(Other, 0, 16)),
    ok = wasm_mem_nif:finish_release(Nif),
    ok = wasm_memory:free(Other),
    ok = wasm_memory:free(M),
    released(M).

%% What a handle on a released memory answers.
released(M) ->
    ?assertEqual(0, wasm_memory:size_pages(M)),
    ?assertEqual({}, wasm_memory:image(M)),
    ?assertEqual(<<>>, wasm_memory:to_binary(M)),
    ?assertNot(wasm_memory:fits(M, 0, 1)),
    Other = default(1, 1),
    [begin
         {trap, ?OOB, Ctx} = trapped(Op),
         ?assertEqual({K, 0}, {K, maps:get(limit, Ctx, 0)})
     end
     || {K, Op} <-
            lists:enumerate(
              [fun() -> wasm_memory:load(M, 0, 1) end,
               fun() -> wasm_memory:load(M, 8, 8) end,
               fun() -> wasm_memory:store(M, 0, 4, 1) end,
               fun() -> wasm_memory:load_bytes(M, 0, 1) end,
               fun() -> wasm_memory:store_bytes(M, 0, <<1>>) end,
               fun() -> wasm_memory:fill(M, 0, 1, 1) end,
               fun() -> wasm_memory:copy(M, 0, 1, 1) end,
               fun() -> wasm_memory:copy(M, 0, Other, 0, 1) end,
               fun() -> wasm_memory:copy(Other, 0, M, 0, 1) end,
               fun() -> wasm_memory:init(M, 0, ~"ab", 0, 1) end,
               fun() -> wasm_memory:atomic_load(M, 0, 4) end,
               fun() -> wasm_memory:atomic_store(M, 0, 4, 1) end,
               fun() -> wasm_memory:atomic_rmw(M, 0, 4, add, 1) end,
               fun() -> wasm_memory:atomic_cmpxchg(M, 0, 4, 0, 1) end])],
    ?assertEqual(binary:copy(<<0>>, 8), wasm_memory:load_bytes(Other, 0, 8)),
    ok = wasm_memory:free(Other),
    ?assertEqual({error, gone}, grown(wasm_memory:grow(M, 1))),
    ?assertEqual({error, gone},
                 wasm_memory:acquire(M, {process, self()}, self())),
    ok.

%% The keeper retires a region, which is a lock and a store, and never gives
%% its pages back itself: for a large region that takes long, and everything
%% else on the node waits behind the keeper. Another process is asked to, for
%% exactly the region that was released, and only when there is something to
%% give back. `wasm_native_memory_SUITE' is where the pages are seen to go.
a_release_gives_the_pages_back(_Config) ->
    M = native(4, 8),
    ok = wasm_memory:fill(M, 0, 1, 4 * ?PAGE),
    Nif = region(wasm_memory:resource(M)),
    Keeper = whereis(wasm_keeper),
    Calls = finishers(fun() -> ok = wasm_memory:free(M) end, 1),
    ?assertMatch([{_, Nif}], Calls),
    ?assertNotEqual([{Keeper, Nif}], Calls),
    ?assertEqual(Keeper, whereis(wasm_keeper)),
    released(M),
    %% Nothing was ever mapped for a memory with no page: nothing to do.
    E = native(0, 0),
    ?assertEqual([], finishers(fun() -> ok = wasm_memory:free(E) end, 0)).

%% A keeper killed after it retired the region and before it asked anybody to
%% give the pages back. The region then answers that it has nothing left, so
%% the next keeper, finding the row marked, asks without being told to.
a_keeper_killed_while_it_retires_gives_the_pages_back(_Config) ->
    Base = pages(),
    M = native(4, 8),
    ok = wasm_memory:fill(M, 0, 1, 4 * ?PAGE),
    Res = wasm_memory:resource(M),
    Nif = region(Res),
    Calls = finishers(fun() ->
                              kill_keeper_at(native_retired),
                              Old = whereis(wasm_keeper),
                              ok = wasm_memory:free(M),
                              application:unset_env(wasm, keeper_hook),
                              restarted(Old)
                      end, 1),
    ?assertMatch([{_, Nif} | _], Calls),
    ?assertEqual([], [P || {P, _} <- Calls, P =:= whereis(wasm_keeper)]),
    ?assertEqual({Base, []}, {node_charge(), ets:lookup(wasm_holders, Res)}),
    released(M).

%% Who called `wasm_mem_nif:finish_release/1' on which region, while `F' ran
%% and until `AtLeast' calls were seen. The caller is a process the keeper
%% started, so its call can come after `F' has its answer; a moment more is
%% given for a call nobody expects.
finishers(F, AtLeast) ->
    Self = self(),
    Tracer = spawn_link(fun() -> collect([]) end),
    1 = erlang:trace_pattern({wasm_mem_nif, finish_release, 1}, true, []),
    _ = erlang:trace(new_processes, true, [call, {tracer, Tracer}]),
    Seen = fun() ->
                   Tracer ! {seen, Self},
                   receive {Tracer, Calls} -> Calls end
           end,
    try
        F(),
        wait_until(fun() -> length(Seen()) >= AtLeast end),
        timer:sleep(100),
        Seen()
    after
        _ = erlang:trace(new_processes, false, [call]),
        _ = erlang:trace_pattern({wasm_mem_nif, finish_release, 1}, false, []),
        unlink(Tracer),
        exit(Tracer, kill)
    end.

collect(Acc) ->
    receive
        {trace, Pid, call, {wasm_mem_nif, finish_release, [Nif]}} ->
            collect(Acc ++ [{Pid, Nif}]);
        {seen, From} ->
            From ! {self(), Acc},
            collect(Acc)
    end.

%%% ------------------------------------------------------------- snapshot ---

%% A capture reads the memory through `wasm_memory:image/1': what a guest
%% stored, what the embedder wrote and the pages a growth added are all in the
%% image, which is the image of the same bytes on a default memory, and an
%% instance restored from it reads them back.
a_snapshot_captures_the_bytes_written(_Config) ->
    {ok, H} = wasm:load(own_bytes()),
    Written = noise(?PAGE + 300, 11),
    Capture =
        fun(Opts) ->
                {ok, I} = wasm:instantiate(H, #{}, Opts#{snapshotable => true}),
                {ok, []} = call(I, ~"st8", [5, 9]),
                {ok, [1]} = call(I, ~"grow", [4]),
                ok = wasm:write_memory(I, ?PAGE - 100, Written),
                {ok, []} = call(I, ~"st8", [5 * ?PAGE - 1, 16#EE]),
                Kind = wasm_memory:kind(mem(I)),
                Bytes = wasm_memory:to_binary(mem(I)),
                Image = wasm_memory:image(mem(I)),
                {ok, Snap} = wasm:snapshot(I),
                ok = wasm:destroy(I),
                {Kind, Bytes, Image, Snap}
        end,
    {native, Bytes, Image, Snap} =
        Capture(#{memory_opts => #{0 => #{kind => native}}}),
    {words64, DBytes, DImage, DSnap} = Capture(#{}),
    Want = put_bytes(put_bytes(put_bytes(binary:copy(<<0>>, 5 * ?PAGE),
                                         5, <<9>>),
                               ?PAGE - 100, Written),
                     5 * ?PAGE - 1, <<16#EE>>),
    ?assert(Want =:= Bytes),
    ?assert(DBytes =:= Bytes),
    ?assertMatch({P0, P1, P2, zero, P4}
                   when is_binary(P0) andalso is_binary(P1)
                        andalso is_binary(P2) andalso is_binary(P4), Image),
    ?assert(DImage =:= Image),
    ?assertEqual(wasm:snapshot_info(DSnap), wasm:snapshot_info(Snap)),
    %% Restored, into a memory of the default kind, with every byte.
    {ok, R} = wasm:restore(Snap, #{}, #{}),
    ?assertEqual(words64, wasm_memory:kind(mem(R))),
    ?assertEqual({ok, 5}, wasm:memory_size(R)),
    ?assert({ok, Want} =:= wasm:read_memory(R, 0, 5 * ?PAGE)),
    ?assertEqual({ok, [16#EE]}, call(R, ~"ld8", [5 * ?PAGE - 1])),
    ok = wasm:destroy(R),
    ok = wasm:release(Snap),
    ok = wasm:release(DSnap).

%%% ------------------------------------------------------------ images ---

%% A native memory made from an image holds the image's bytes at the image's
%% size, or the minimum if that is larger, and is a native memory like any
%% other: it grows, and it is captured as the image it was made from.
a_native_memory_is_made_from_an_image(_Config) ->
    Bytes = put_bytes(binary:copy(<<0>>, 3 * ?PAGE), ?PAGE - 10,
                      noise(4200, 3)),
    Image = wasm_memory:image_of(Bytes),
    ?assertMatch({_, _, zero}, Image),
    {ok, M} = wasm_memory:create(#limits{min = 1, max = 8},
                                 #{kind => native, image => Image}),
    ?assertEqual(native, wasm_memory:kind(M)),
    ?assertEqual(3, wasm_memory:size_pages(M)),
    ?assert(Bytes =:= wasm_memory:to_binary(M)),
    ?assertEqual(Image, wasm_memory:image(M)),
    ?assertEqual({ok, 3}, grown(wasm_memory:grow(M, 2))),
    ?assertEqual(5, wasm_memory:size_pages(M)),
    ok = wasm_memory:free(M),
    {ok, Big} = wasm_memory:create(#limits{min = 4, max = 8},
                                   #{kind => native, image => Image}),
    ?assertEqual(4, wasm_memory:size_pages(Big)),
    ?assert(<<Bytes/binary, 0:(?PAGE * 8)>> =:= wasm_memory:to_binary(Big)),
    ok = wasm_memory:free(Big).

%% The region is zero until written, so the copy writes only the 4 KiB slots
%% of the image that hold something, a run of them at a time, and never more
%% than a page in one write: a page of zeros, `zero' or a binary, costs no
%% write at all.
only_the_slots_that_are_not_zero_are_written(_Config) ->
    Slot = 4096,
    Z = binary:copy(<<0>>, Slot),
    Page0 = iolist_to_binary([noise(Slot, 1), Z, noise(2 * Slot, 2),
                              binary:copy(Z, 12)]),
    Page2 = noise(?PAGE, 4),
    Page3 = binary:copy(<<0>>, ?PAGE),
    Page4 = iolist_to_binary([binary:copy(Z, 15), noise(Slot, 5)]),
    Image = {Page0, zero, Page2, Page3, Page4},
    MFA = {wasm_mem_nif, write, 3},
    {module, _} = code:ensure_loaded(wasm_mem_nif),
    1 = erlang:trace_pattern(MFA, true, [call_count]),
    _ = erlang:trace_pattern(MFA, restart, [call_count]),
    {ok, M} = wasm_memory:create(#limits{min = 1},
                                 #{kind => native, image => Image}),
    {call_count, Writes} = erlang:trace_info(MFA, call_count),
    _ = erlang:trace_pattern(MFA, false, [call_count]),
    ?assertEqual(4, Writes),
    ?assert(iolist_to_binary([Page0, Page3, Page2, Page3, Page4])
            =:= wasm_memory:to_binary(M)),
    ok = wasm_memory:free(M).

%% An image restores into either kind whichever kind it was captured from,
%% byte for byte, and the memory grows afterwards as any of its kind does.
a_restore_crosses_the_two_kinds(_Config) ->
    {ok, H} = wasm:load(own_bytes()),
    Written = noise(?PAGE + 300, 17),
    Capture =
        fun(Opts) ->
                {ok, I} = wasm:instantiate(H, #{}, Opts#{snapshotable => true}),
                {ok, [1]} = call(I, ~"grow", [3]),
                ok = wasm:write_memory(I, ?PAGE - 100, Written),
                {ok, []} = call(I, ~"st8", [4 * ?PAGE - 1, 16#EE]),
                {ok, Snap} = wasm:snapshot(I),
                ok = wasm:destroy(I),
                Snap
        end,
    Want = put_bytes(put_bytes(binary:copy(<<0>>, 4 * ?PAGE), ?PAGE - 100,
                               Written),
                     4 * ?PAGE - 1, <<16#EE>>),
    Native = #{memory_opts => #{0 => #{kind => native}}},
    [begin
         Snap = Capture(From),
         {ok, R} = wasm:restore(Snap, #{}, To),
         ?assertEqual({From, To, Kind},
                      {From, To, wasm_memory:kind(mem(R))}),
         ?assertEqual({ok, 4}, wasm:memory_size(R)),
         ?assert({ok, Want} =:= wasm:read_memory(R, 0, 4 * ?PAGE),
                 {From, To}),
         ?assertEqual({ok, [16#EE]}, call(R, ~"ld8", [4 * ?PAGE - 1])),
         ?assertEqual({ok, [4]}, call(R, ~"grow", [2])),
         ?assertEqual({ok, [6]}, call(R, ~"size", [])),
         {ok, []} = call(R, ~"st8", [6 * ?PAGE - 1, 7]),
         ?assertEqual({ok, [7]}, call(R, ~"ld8", [6 * ?PAGE - 1])),
         ok = wasm:destroy(R),
         ok = wasm:release(Snap)
     end || {From, To, Kind} <- [{#{}, Native, native},
                                 {Native, Native, native},
                                 {Native, #{}, words64}]].

%% Two native memories from one image share nothing: a write to one is never
%% seen by the other, nor by the image a third restore is made from.
two_native_restores_share_nothing(_Config) ->
    {ok, H} = wasm:load(own_bytes()),
    {ok, I} = wasm:instantiate(H, #{}, #{snapshotable => true}),
    {ok, []} = call(I, ~"st32", [64, 1234]),
    {ok, Snap} = wasm:snapshot(I),
    ok = wasm:destroy(I),
    Native = #{memory_opts => #{0 => #{kind => native}}},
    {ok, A} = wasm:restore(Snap, #{}, Native),
    {ok, B} = wasm:restore(Snap, #{}, Native),
    {ok, []} = call(A, ~"st32", [64, 1]),
    {ok, []} = call(A, ~"st32", [9000, 2]),
    ?assertEqual({ok, [1234]}, call(B, ~"ld32", [64])),
    ?assertEqual({ok, [0]}, call(B, ~"ld32", [9000])),
    {ok, []} = call(B, ~"st32", [64, 3]),
    ?assertEqual({ok, [1]}, call(A, ~"ld32", [64])),
    {ok, C} = wasm:restore(Snap, #{}, Native),
    ?assertEqual({ok, [1234]}, call(C, ~"ld32", [64])),
    ?assertEqual({ok, [0]}, call(C, ~"ld32", [9000])),
    [ok = wasm:destroy(X) || X <- [A, B, C]],
    ok = wasm:release(Snap).

%% A native memory made from an image is charged every page, as any native
%% memory is and unlike a default one laid over the image, and they all come
%% back when the instance goes.
a_native_restore_charges_every_page_and_gives_them_back(_Config) ->
    {ok, H} = wasm:load(own_bytes()),
    {ok, I} = wasm:instantiate(H, #{}, #{snapshotable => true}),
    {ok, [1]} = call(I, ~"grow", [5]),
    {ok, []} = call(I, ~"st8", [10, 1]),
    {ok, Snap} = wasm:snapshot(I),
    ok = wasm:destroy(I),
    Base = pages(),
    Rows = wasm_keeper:resources(),
    {ok, D} = wasm:restore(Snap, #{}, #{}),
    Laid = pages() - Base,
    ok = wasm:destroy(D),
    {ok, R} = wasm:restore(Snap, #{},
                           #{memory_opts => #{0 => #{kind => native}}}),
    ?assertEqual(Base + 6, pages()),
    ?assert(Laid < 6, {laid, Laid}),
    {ok, [6]} = call(R, ~"grow", [1]),
    ?assertEqual(Base + 7, pages()),
    ok = wasm:destroy(R),
    ?assertEqual({Base, Rows}, {pages(), wasm_keeper:resources()}),
    ok = wasm:release(Snap).

%% `max_memory_pages' bounds a native restore as it bounds any memory: an
%% image larger than the limit is refused and nothing is charged.
a_native_restore_past_the_instance_limit_is_refused(_Config) ->
    {ok, H} = wasm:load(own_bytes()),
    {ok, I} = wasm:instantiate(H, #{}, #{snapshotable => true}),
    {ok, [1]} = call(I, ~"grow", [3]),
    {ok, Snap} = wasm:snapshot(I),
    ok = wasm:destroy(I),
    Base = pages(),
    Rows = wasm_keeper:resources(),
    Opts = #{memory_opts => #{0 => #{kind => native}}},
    ?assertMatch({error, #{class := exhaustion}},
                 wasm:restore(Snap, #{}, Opts#{max_memory_pages => 3})),
    ?assertEqual({Base, Rows}, {pages(), wasm_keeper:resources()}),
    {ok, R} = wasm:restore(Snap, #{}, Opts#{max_memory_pages => 4}),
    ?assertEqual({ok, 4}, wasm:memory_size(R)),
    ok = wasm:destroy(R),
    ok = wasm:release(Snap).

%% An image whose record the keeper no longer holds is not made into a
%% memory, whichever kind is asked: a native memory copies the bytes, but only
%% from an image that is still live, as a default one is laid only over one.
%% `wasm:restore/3' says so first when it sees the release; this is the
%% release it has not seen yet.
a_released_image_is_not_restored_into_a_native_memory(_Config) ->
    Image = wasm_memory:image_of(noise(?PAGE, 8)),
    Base = pages(),
    Rows = wasm_keeper:resources(),
    [?assertEqual({error, gone},
                  wasm_memory:create(#limits{min = 1},
                                     Opts#{image => Image,
                                           image_res => make_ref()}))
     || Opts <- [#{}, #{kind => native}]],
    ?assertEqual({Base, Rows}, {pages(), wasm_keeper:resources()}).

%%% -------------------------------------------------------------- modules ---

%% Imports a memory `n', which the cases make `native', and a second one `w'
%% of the default kind for the copies between the two.
imports_module() -> imports_module(1, 4).

imports_module(Min, Max) ->
    {ok, P} = wasm_wat:module(iolist_to_binary(
      ["(module
          (import \"e\" \"n\" (memory $n ", integer_to_list(Min), " ",
       integer_to_list(Max), "))
          (import \"e\" \"w\" (memory $w 0 65536))
          (data $seg \"0123456789\")
          (data (memory $n) (i32.const 32) \"active\")",
       accessors(),
       "  (func (export \"copy\") (param i32 i32 i32)
            (memory.copy $n $n (local.get 0) (local.get 1) (local.get 2)))
          (func (export \"fill\") (param i32 i32 i32)
            (memory.fill $n (local.get 0) (local.get 1) (local.get 2)))
          (func (export \"n2w\") (param i32 i32 i32)
            (memory.copy $w $n (local.get 0) (local.get 1) (local.get 2)))
          (func (export \"w2n\") (param i32 i32 i32)
            (memory.copy $n $w (local.get 0) (local.get 1) (local.get 2)))
          (func (export \"init\") (param i32 i32 i32)
            (memory.init $n $seg (local.get 0) (local.get 1) (local.get 2)))
          (func (export \"far\") (param i32) (result i32)
            (i32.load offset=0xffffffff (local.get 0)))
          (func (export \"aload\") (param i32) (result i32)
            (i32.atomic.load (local.get 0)))
          (func (export \"astore\") (param i32 i32)
            (i32.atomic.store (local.get 0) (local.get 1)))
          (func (export \"add\") (param i32 i32) (result i32)
            (i32.atomic.rmw.add (local.get 0) (local.get 1)))
          (func (export \"add8\") (param i32 i32) (result i32)
            (i32.atomic.rmw8.add_u (local.get 0) (local.get 1)))
          (func (export \"cas64\") (param i32 i64 i64) (result i64)
            (i64.atomic.rmw.cmpxchg (local.get 0) (local.get 1)
                                    (local.get 2)))
          (func (export \"notify\") (param i32 i32) (result i32)
            (memory.atomic.notify (local.get 0) (local.get 1)))
          (func (export \"wait\") (param i32 i32 i64) (result i32)
            (memory.atomic.wait32 (local.get 0) (local.get 1)
                                  (local.get 2))))"])),
    {ok, M} = wasm_validate:module(P),
    M.

%% Defines its memory, for the cases an imported one cannot make: an instance
%% that holds its memory alone, and a capture.
own_module() ->
    {ok, M} = wasm_validate:module(own_parsed()),
    M.

%% The same module as bytes, which is what the module cache takes.
own_bytes() ->
    {ok, Bytes} = wasm_encode:module(own_parsed()),
    Bytes.

%% A 64-bit memory, captured and restored by the default kind only.
sixty4_bytes() ->
    {ok, P} = wasm_wat:module(
                ~"(module (memory (export \"memory\") i64 1 4))"),
    {ok, Bytes} = wasm_encode:module(P),
    Bytes.

own_parsed() ->
    {ok, P} = wasm_wat:module(iolist_to_binary(
      ["(module (memory (export \"memory\") 1 8)", accessors(), ")"])),
    P.

%% Loads and stores of memory 0 at each width, `memory.grow' and
%% `memory.size'.
accessors() ->
    "(func (export \"ld8\") (param i32) (result i32)
        (i32.load8_u (local.get 0)))
      (func (export \"ld16\") (param i32) (result i32)
        (i32.load16_u (local.get 0)))
      (func (export \"ld32\") (param i32) (result i32)
        (i32.load (local.get 0)))
      (func (export \"ld64\") (param i32) (result i64)
        (i64.load (local.get 0)))
      (func (export \"st8\") (param i32 i32)
        (i32.store8 (local.get 0) (local.get 1)))
      (func (export \"st16\") (param i32 i32)
        (i32.store16 (local.get 0) (local.get 1)))
      (func (export \"st32\") (param i32 i32)
        (i32.store (local.get 0) (local.get 1)))
      (func (export \"st64\") (param i32 i64)
        (i64.store (local.get 0) (local.get 1)))
      (func (export \"st64_8\") (param i32 i64)
        (i64.store8 (local.get 0) (local.get 1)))
      (func (export \"st64_16\") (param i32 i64)
        (i64.store16 (local.get 0) (local.get 1)))
      (func (export \"st64_32\") (param i32 i64)
        (i64.store32 (local.get 0) (local.get 1)))
      (func (export \"grow\") (param i32) (result i32)
        (memory.grow (local.get 0)))
      (func (export \"size\") (result i32) (memory.size))".

imports(N, W) -> #{{~"e", ~"n"} => N, {~"e", ~"w"} => W}.

%% The export that loads or stores `Nb' bytes, and what it answers: an `i32'
%% or an `i64' as the interpreter gives it, signed.
load_name(1) -> ~"ld8";
load_name(2) -> ~"ld16";
load_name(4) -> ~"ld32";
load_name(8) -> ~"ld64".

store_name(1) -> ~"st8";
store_name(2) -> ~"st16";
store_name(4) -> ~"st32";
store_name(8) -> ~"st64".

%% An instance run by the interpreter, which is what no option asks for.
call(I, F, Args) ->
    case wasm:call(I, F, [signed(F, A) || A <- Args], #{fuel => infinity}) of
        {ok, Rs} -> {ok, [unsigned(F, R) || R <- Rs]};
        Other -> Other
    end.

%% The cases speak in unsigned values and the interpreter in signed ones.
%% Arguments are wrapped to their width, and so are the results of the loads.
signed(F, V) when V >= 1 bsl 63, (F =:= ~"st64" orelse F =:= ~"st64_8"
                                  orelse F =:= ~"st64_16"
                                  orelse F =:= ~"st64_32") ->
    V - (1 bsl 64);
signed(F, V) when V >= 1 bsl 31, F =/= ~"st64", F =/= ~"st64_8",
                  F =/= ~"st64_16", F =/= ~"st64_32", F =/= ~"cas64" ->
    V - (1 bsl 32);
signed(_F, V) -> V.

unsigned(~"ld32", V) when V < 0 -> V + (1 bsl 32);
unsigned(~"ld64", V) when V < 0 -> V + (1 bsl 64);
unsigned(_F, V) -> V.

%%% -------------------------------------------------------------- helpers ---

native(Min, Max) ->
    {ok, M} = wasm_memory:new(Min, Max, #{kind => native}),
    M.

default(Min, Max) ->
    {ok, M} = wasm_memory:new(Min, Max),
    M.

%% A growth's answer without the handle, so two kinds can be compared.
grown({ok, Old, _M}) -> {ok, Old};
grown(Other) -> Other.

%% What `F' answered, or the class, kind and context of the error it threw.
trapped(F) ->
    try F()
    catch throw:{wasm_error, #{class := C, kind := K, ctx := Ctx}} ->
            {C, K, Ctx}
    end.

mask(Nb) -> (1 bsl (Nb * 8)) - 1.

put_bytes(Bin, At, Bytes) ->
    <<Pre:At/binary, _:(byte_size(Bytes))/binary, Post/binary>> = Bin,
    <<Pre/binary, Bytes/binary, Post/binary>>.

%% `Size' bytes that do not repeat, the same on every run.
noise(Size, N) ->
    {Bytes, _} = rand:bytes_s(Size, rand:seed_s(exsss, {N, N, N})),
    Bytes.

pages() -> wasm_engine:pages_in_use().

mem(I) ->
    #mut{mems = {M}} = wasm_instance:mut(I),
    M.

row(Res) ->
    [Row] = ets:lookup(wasm_holders, Res),
    Row.

phys(Res) ->
    {_, _, _, _, #{phys := Phys}} = row(Res),
    Phys.

txn(Res) ->
    {_, _, _, _, #{txn := Txn}} = row(Res),
    Txn.

%% The region the registry names for a memory.
region(Res) ->
    {_, {memory, {native, Nif}, _, _, _, _}, _, _, _} = row(Res),
    Nif.

%% The rows' charge, which the node counter must equal.
node_charge() ->
    wait_until(fun() -> pages() =:= rows_charge() end),
    pages().

rows_charge() ->
    ets:foldl(fun({_, {memory, _, _, _, _, _}, _, H, #{phys := P}}, A)
                    when is_map(H) -> A + lists:sum(maps:values(P));
                 ({_, {image, _}, _, H, _}, A) when is_map(H) -> A;
                 ({_, _, Pages, H, _}, A) when is_map(H) -> A + Pages;
                 (_, A) -> A
              end, 0, wasm_holders).

wait_until(F) -> wait_until(F, 500).

wait_until(F, 0) -> ?assert(F());
wait_until(F, N) ->
    case F() of
        true -> ok;
        false -> timer:sleep(10), wait_until(F, N - 1)
    end.

%% The keeper killed, once, the first time it reaches `Point'.
kill_keeper_at(Point) ->
    Once = atomics:new(1, []),
    ok = application:set_env(
           wasm, keeper_hook,
           fun(P) when P =:= Point ->
                   case atomics:compare_exchange(Once, 1, 0, 1) of
                       ok -> exit(self(), kill);
                       _ -> ok
                   end;
              (_) -> ok
           end).

%% Held at `Point' until told to go, once.
hold_keeper_at(Point) ->
    Self = self(),
    Once = atomics:new(1, []),
    ok = application:set_env(
           wasm, keeper_hook,
           fun(P) when P =:= Point ->
                   case atomics:compare_exchange(Once, 1, 0, 1) of
                       ok -> Self ! {held, self(), P}, receive go -> ok end;
                       _ -> ok
                   end;
              (_) -> ok
           end).

restarted(Old) ->
    wait_until(fun() ->
                       case whereis(wasm_keeper) of
                           undefined -> false;
                           Old -> false;
                           _ -> true
                       end
               end),
    %% And through `init/1', so recovery has run.
    _ = sys:get_state(wasm_keeper),
    ok.

%% A command run with `memory => native' makes its guest's memory of that
%% kind. Fail-first: the option did not reach the cores.
a_command_runs_on_a_native_memory(_Config) ->
    Self = self(),
    Tracer = spawn_link(fun() -> kinds(Self, []) end),
    1 = erlang:trace_pattern({wasm_memory, create, 2}, true, [global]),
    1 = erlang:trace(self(), true, [call, {tracer, Tracer}]),
    Result = wasi_preview2:run_command(catcat(), <<"hi there">>,
                                       #{memory => native}),
    _ = erlang:trace(self(), false, [call]),
    _ = erlang:trace_pattern({wasm_memory, create, 2}, false, [global]),
    Tracer ! {done, Self},
    Kinds = receive {kinds, K} -> K after 5000 -> timeout end,
    ?assertMatch({ok, #{stdout := <<"hi there">>, exit_code := 0}}, Result),
    ?assert(lists:member(native, Kinds), #{kinds => Kinds}).

kinds(To, Acc) ->
    receive
        {trace, _, call, {wasm_memory, create, [_Limits, Opts]}} ->
            kinds(To, [maps:get(kind, Opts, words64) | Acc]);
        {done, To} ->
            To ! {kinds, Acc}
    end.

catcat() ->
    Path = filename:join([code:lib_dir(wasm), "..", "..", "..", "..", "test",
                          "fixtures", "component", "catcat.component.wasm"]),
    {ok, Bin} = file:read_file(Path),
    Bin.
