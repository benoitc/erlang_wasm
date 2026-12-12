%% Linear memory over a shared image: a page of the image is read in place
%% until something writes it, and the first write gives the memory a private
%% copy of that page and nothing more.
%%
%% Every case here builds its memory with the `image' memory option, which only
%% a test build accepts (`wasm_instance:memory_extra/1'). A restore is not
%% involved: what is under test is the representation and every path that reads
%% or writes it.
-module(wasm_paged_memory_SUITE).

-compile([export_all, nowarn_export_all]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").
-include("wasm.hrl").
-include("wasm_exec.hrl").
-include("wasm_memory.hrl").

-define(PAGE, 65536).

all() ->
    [an_untouched_image_reads_in_place,
     a_write_makes_one_page_private,
     reads_never_make_a_page_private,
     a_straddling_store_crosses_two_pages,
     bulk_writes_cross_pages,
     the_arena_grows_past_its_first_chunk,
     growth_appends_after_the_image,
     an_empty_image_is_a_plain_memory,
     a_stale_handle_reads_every_value,
     a_handle_from_before_another_holders_growth_reads_it,
     concurrent_first_writes_publish_one_slot,
     the_interpreter_agrees_with_a_flat_memory,
     generated_code_agrees_with_a_flat_memory,
     a_private_memory_grows_from_an_image,
     atomics_and_waits_on_an_image,
     two_memories_each_with_an_image,
     a_cached_translation_never_hides_a_later_write,
     an_unused_access_result_never_clobbers_a_used_one,
     writes_outside_generated_code_keep_its_reads_inline,
     an_untouched_page_reads_every_width_in_place,
     an_access_past_the_first_entry_agrees_with_the_interpreter,
     the_miss_path_is_one_function_per_access_shape,
     a_cache_entry_covers_a_whole_block_without_an_image,
     two_blocks_of_one_chunk_read_their_own_words,
     generated_code_agrees_on_a_memory_with_no_image,
     a_shared_memory_agrees_with_the_interpreter,
     a_module_with_no_memory_compiles,
     every_copy_alignment_agrees_with_a_binary,
     every_bulk_alignment_agrees_with_a_binary,
     every_native_alignment_agrees_with_a_binary,
     a_read_grows_its_binary_without_copying_it,
     a_bulk_operation_touches_each_word_once,
     a_memory_that_cannot_grow_is_one_chunk,
     a_memory_its_type_fixes_takes_no_cache,
     one_entry_covers_an_imported_memory_that_is_one_chunk,
     an_imported_memory_grown_in_chunks_takes_a_block,
     the_end_of_a_memory_of_one_chunk_traps,
     two_regions_stay_at_the_access,
     two_regions_at_baseline_are_correct].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(wasm),
    Config.

end_per_suite(_Config) -> ok.

%%% -------------------------------------------------------------- helpers ---

%% `N' pages, each either zero or a pattern seeded by its index, so a page
%% that is not zero is recognisably its own.
image_bin(Pages) ->
    << <<(page_bin(P))/binary>> || P <- lists:seq(0, Pages - 1) >>.

page_bin(P) when P rem 3 =:= 1 ->
    binary:copy(<<0>>, ?PAGE);
page_bin(P) ->
    << <<((P * 7 + I) band 16#FF)>> || I <- lists:seq(0, ?PAGE - 1) >>.

paged(Bin) -> paged(Bin, byte_size(Bin) div ?PAGE + 4).

paged(Bin, Max) ->
    Pages = byte_size(Bin) div ?PAGE,
    {ok, M} = wasm_memory:create(#limits{min = Pages, max = Max},
                                 #{image => wasm_memory:image_of(Bin),
                                   observable => true}),
    M.

%%% ---------------------------------------------------------------- reads ---

an_untouched_image_reads_in_place(_Config) ->
    Bin = image_bin(4),
    M = paged(Bin),
    ?assertEqual(Bin, wasm_memory:to_binary(M)),
    ?assertEqual(binary:part(Bin, 70000, 3), wasm_memory:load_bytes(M, 70000, 3)),
    <<_:131071/binary, W:64/little, _/binary>> = Bin,
    ?assertEqual(W, wasm_memory:load(M, 131071, 8)),
    ?assertEqual({0, 0}, wasm_memory:faults(M)),
    ok = wasm_memory:free(M).

%%% --------------------------------------------------------------- writes ---

%% One byte written makes exactly one 4 KiB page private, and the rest of the
%% image still reads as it was.
a_write_makes_one_page_private(_Config) ->
    Bin = image_bin(4),
    M = paged(Bin),
    ok = wasm_memory:store(M, 5000, 1, 16#AB),
    ?assertEqual({1, 1}, wasm_memory:faults(M)),
    ok = wasm_memory:store(M, 5001, 1, 16#CD),
    ok = wasm_memory:store(M, 70000, 4, 16#01020304),
    ok = wasm_memory:store(M, 200000, 8, -1),
    ?assertEqual({3, 3}, wasm_memory:faults(M)),
    Want = lists:foldl(fun({A, B}, Acc) -> put_bytes(Acc, A, B) end, Bin,
                       [{5000, <<16#AB, 16#CD>>},
                        {70000, <<16#01020304:32/little>>},
                        {200000, <<-1:64>>}]),
    ?assertEqual(Want, wasm_memory:to_binary(M)),
    ok = wasm_memory:free(M).

%% A load, a compare-exchange that does not match, and an exchange that writes
%% back the value already there are reads, and copy nothing.
reads_never_make_a_page_private(_Config) ->
    M = paged(image_bin(2)),
    _ = wasm_memory:load(M, 100, 4),
    _ = wasm_memory:load_bytes(M, 0, 2 * ?PAGE),
    _ = wasm_memory:atomic_load(M, 8, 8),
    Old = wasm_memory:atomic_load(M, 16, 4),
    ?assertEqual(Old, wasm_memory:atomic_cmpxchg(M, 16, 4, Old + 1, 7)),
    ?assertEqual(Old, wasm_memory:atomic_rmw(M, 16, 4, 'or', 0)),
    ?assertEqual({0, 0}, wasm_memory:faults(M)),
    ok = wasm_memory:free(M).

a_straddling_store_crosses_two_pages(_Config) ->
    Bin = image_bin(2),
    M = paged(Bin),
    ok = wasm_memory:store(M, 4093, 8, 16#1122334455667788),
    ?assertEqual({2, 2}, wasm_memory:faults(M)),
    ?assertEqual(16#1122334455667788, wasm_memory:load(M, 4093, 8)),
    ?assertEqual(put_bytes(Bin, 4093, <<16#1122334455667788:64/little>>),
                 wasm_memory:to_binary(M)),
    ok = wasm_memory:free(M).

bulk_writes_cross_pages(_Config) ->
    Bin = image_bin(4),
    M = paged(Bin),
    ok = wasm_memory:fill(M, 4000, 16#5A, 9000),
    ok = wasm_memory:copy(M, 70001, 3, 20000),
    ok = wasm_memory:copy(M, 140000, 140100, 6000),
    ok = wasm_memory:store_bytes(M, 190000, binary:copy(<<1, 2, 3>>, 3000)),
    W1 = put_bytes(Bin, 4000, binary:copy(<<16#5A>>, 9000)),
    W2 = put_bytes(W1, 70001, binary:part(W1, 3, 20000)),
    W3 = put_bytes(W2, 140000, binary:part(W2, 140100, 6000)),
    W4 = put_bytes(W3, 190000, binary:copy(<<1, 2, 3>>, 3000)),
    ?assertEqual(W4, wasm_memory:to_binary(M)),
    ok = wasm_memory:free(M).

%% More pages written than the first arena chunk holds: the arena grows, and
%% a handle that writes keeps reading what it wrote through it.
the_arena_grows_past_its_first_chunk(_Config) ->
    Bin = image_bin(8),
    M = paged(Bin),
    Addrs = [P * 4096 + 7 || P <- lists:seq(0, 8 * 16 - 1)],
    [ok = wasm_memory:store(M, A, 1, A band 16#FF) || A <- Addrs],
    ?assertEqual({128, 128}, wasm_memory:faults(M)),
    Want = lists:foldl(fun(A, Acc) -> put_bytes(Acc, A, <<(A band 16#FF)>>) end,
                       Bin, Addrs),
    ?assertEqual(Want, wasm_memory:to_binary(M)),
    ok = wasm_memory:free(M).

%%% --------------------------------------------------------------- growth ---

growth_appends_after_the_image(_Config) ->
    Bin = image_bin(2),
    M = paged(Bin),
    {ok, 2, M1} = wasm_memory:grow(M, 1),
    ok = wasm_memory:store(M1, 2 * ?PAGE + 10, 2, 16#BEEF),
    ok = wasm_memory:store(M1, 2 * ?PAGE - 1, 2, 16#7766),
    Want0 = <<Bin/binary, 0:(?PAGE * 8)>>,
    Want = put_bytes(put_bytes(Want0, 2 * ?PAGE + 10, <<16#BEEF:16/little>>),
                     2 * ?PAGE - 1, <<16#7766:16/little>>),
    ?assertEqual(Want, wasm_memory:to_binary(M1)),
    ok = wasm_memory:free(M1).

an_empty_image_is_a_plain_memory(_Config) ->
    {ok, M} = wasm_memory:create(#limits{min = 0, max = 4},
                                 #{image => wasm_memory:image_of(<<>>)}),
    ?assertEqual({0, 0}, wasm_memory:faults(M)),
    {ok, 0, M1} = wasm_memory:grow(M, 0),
    {ok, 0, M2} = wasm_memory:grow(M1, 1),
    ok = wasm_memory:store(M2, 100, 4, 42),
    ?assertEqual(42, wasm_memory:load(M2, 100, 4)),
    ?assertEqual({0, 0}, wasm_memory:faults(M2)),
    ok = wasm_memory:free(M2).

%%% --------------------------------------------------------- stale handles ---

%% A copy of the handle taken before any write sees every later write, through
%% arena chunks it never heard of.
a_stale_handle_reads_every_value(_Config) ->
    Bin = image_bin(8),
    Old = paged(Bin),
    New = write_many(Old, [P * 4096 + 3 || P <- lists:seq(0, 127)]),
    [?assertEqual((P * 4096 + 3) band 16#FF, wasm_memory:load(Old, P * 4096 + 3, 1))
     || P <- lists:seq(0, 127)],
    ?assertEqual(wasm_memory:to_binary(New), wasm_memory:to_binary(Old)),
    ok = wasm_memory:free(Old).

%% Writes through `store_r', taking every refreshed handle, as a store path
%% that keeps its handle does.
write_many(M, Addrs) ->
    lists:foldl(fun(A, H) ->
                        case wasm_memory:store_r(H, A, 1, A band 16#FF) of
                            ok -> H;
                            {refresh, H1} -> H1
                        end
                end, M, Addrs).

a_handle_from_before_another_holders_growth_reads_it(_Config) ->
    M = paged(image_bin(2)),
    {ok, 2, Grown} = wasm_memory:grow(M, 2),
    ok = wasm_memory:store(Grown, 3 * ?PAGE + 5, 1, 9),
    ?assertEqual(9, wasm_memory:load(M, 3 * ?PAGE + 5, 1)),
    ok = wasm_memory:free(M).

%%% ----------------------------------------------------------- concurrency ---

%% Writers that all reach the same untouched page hold between filling their
%% slot and publishing it, then all go: one slot is published, every other is
%% abandoned, and every write lands.
concurrent_first_writes_publish_one_slot(_Config) ->
    N = 8,
    M = paged(image_bin(1)),
    Self = self(),
    Pids = [spawn_link(
              fun() ->
                      put({wasm_memory, fault_hook},
                          fun(fault) ->
                                  Self ! {held, self()},
                                  receive go -> ok end
                          end),
                      _ = wasm_memory:atomic_rmw(M, 40, 4, add, 1),
                      Self ! {done, self()}
              end) || _ <- lists:seq(1, N)],
    [receive {held, P} -> ok end || P <- Pids],
    [P ! go || P <- Pids],
    [receive {done, P} -> ok end || P <- Pids],
    <<_:40/binary, Before:32/little, _/binary>> = image_bin(1),
    ?assertEqual((Before + N) band 16#FFFFFFFF, wasm_memory:load(M, 40, 4)),
    ?assertEqual({N, 1}, wasm_memory:faults(M)),
    ok = wasm_memory:free(M).

%%% ------------------------------------------------------------ instances ---

%% One function per access width, plus fill, copy, grow and a vector store,
%% over a memory the test lays an image under.
scribe_wat() -> ~"(module
  (memory (export \"m\") 1 16)
  (func (export \"st8\") (param i32 i32) local.get 0 local.get 1 i32.store8)
  (func (export \"st16\") (param i32 i32) local.get 0 local.get 1 i32.store16)
  (func (export \"st32\") (param i32 i32) local.get 0 local.get 1 i32.store)
  (func (export \"st64\") (param i32 i64) local.get 0 local.get 1 i64.store)
  (func (export \"ld8\") (param i32) (result i32) local.get 0 i32.load8_u)
  (func (export \"ld16\") (param i32) (result i32) local.get 0 i32.load16_u)
  (func (export \"ld32\") (param i32) (result i32) local.get 0 i32.load)
  (func (export \"ld64\") (param i32) (result i64) local.get 0 i64.load)
  (func (export \"fill\") (param i32 i32 i32)
    local.get 0 local.get 1 local.get 2 memory.fill)
  (func (export \"copy\") (param i32 i32 i32)
    local.get 0 local.get 1 local.get 2 memory.copy)
  (func (export \"grow\") (result i32) i32.const 1 memory.grow)
  (func (export \"vec\") (param i32 i32)
    local.get 0 local.get 1 i32x4.splat v128.store))".

instance(Bin, Extra) ->
    {ok, H} = wasm:compile({wat, scribe_wat()}),
    Opts = Extra#{fuel => infinity,
                  memory_opts => #{0 => #{image => wasm_memory:image_of(Bin)}}},
    {ok, I} = wasm:instantiate(H, #{}, Opts),
    {I, Opts}.

plain_instance(Extra) ->
    {ok, H} = wasm:compile({wat, scribe_wat()}),
    Opts = Extra#{fuel => infinity},
    {ok, I} = wasm:instantiate(H, #{}, Opts),
    {I, Opts}.

the_interpreter_agrees_with_a_flat_memory(_Config) ->
    agree(#{}, 400).

generated_code_agrees_with_a_flat_memory(_Config) ->
    ct:timetrap({minutes, 3}),
    agree(#{compile => true, compile_after => 1, compile_force => true}, 400).

%% Random accesses biased to page, chunk and region boundaries, each applied to
%% the instance and to a binary, and every load compared as it happens.
agree(Tier, Steps) -> agree(Tier, Steps, image).

%% `image' starts from four pages of a shared image; `plain' from one zeroed
%% page of an ordinary memory, where a cache entry covers 64 KiB.
agree(Tier, Steps, Layout) ->
    rand:seed(exsss, {3, 5, 7}),
    {Bin, {I, Opts}} =
        case Layout of
            image -> B = image_bin(4), {B, instance(B, Tier)};
            plain -> {<<0:(?PAGE * 8)>>, plain_instance(Tier)}
        end,
    Compiled = maps:is_key(compile, Tier),
    Warm = warm(Compiled, I, Opts, Bin),
    Model = lists:foldl(fun(_, Mod) -> step(I, Opts, Mod, Compiled) end, Warm,
                        lists:seq(1, Steps)),
    {ok, Pages} = wasm:memory_size(I),
    ?assertEqual(byte_size(Model), Pages * ?PAGE),
    ?assertEqual({ok, Model}, wasm:read_memory(I, 0, byte_size(Model))),
    ok = wasm:destroy(I).

step(I, Opts, Model, Compiled) ->
    Size = byte_size(Model),
    case rand:uniform(12) of
        12 when Size < 8 * ?PAGE ->
            {ok, [_]} = wasm:call(I, ~"grow", [], Opts),
            <<Model/binary, 0:(?PAGE * 8)>>;
        K ->
            {Fn, W, Args, Effect} = op(min(K, 11), Size),
            Got = entered(Compiled, I,
                          fun() -> {Fn, wasm:call(I, Fn, Args, Opts)} end),
            case Effect of
                {load, A} ->
                    <<_:A/binary, V:(W * 8)/little, _/binary>> = Model,
                    ?assertEqual({Fn, {ok, [signed(Fn, V)]}}, Got),
                    Model;
                {write, A, Bytes} ->
                    ?assertEqual({Fn, {ok, []}}, Got),
                    put_bytes(Model, A, Bytes);
                {copy, D, S, Len} ->
                    ?assertEqual({Fn, {ok, []}}, Got),
                    put_bytes(Model, D, binary:part(Model, S, Len))
            end
    end.

op(K, Size) ->
    case K of
        1 -> A = addr(Size, 1), V = rand:uniform(256) - 1,
             {~"st8", 1, [A, V], {write, A, <<V>>}};
        2 -> A = addr(Size, 2), V = rand:uniform(65536) - 1,
             {~"st16", 2, [A, V], {write, A, <<V:16/little>>}};
        3 -> A = addr(Size, 4), V = rand:uniform(16#7FFFFFFF),
             {~"st32", 4, [A, V], {write, A, <<V:32/little>>}};
        4 -> A = addr(Size, 8), V = rand:uniform(16#7FFFFFFFFFFFFFFF),
             {~"st64", 8, [A, V], {write, A, <<V:64/little>>}};
        5 -> A = addr(Size, 1), {~"ld8", 1, [A], {load, A}};
        6 -> A = addr(Size, 2), {~"ld16", 2, [A], {load, A}};
        7 -> A = addr(Size, 4), {~"ld32", 4, [A], {load, A}};
        8 -> A = addr(Size, 8), {~"ld64", 8, [A], {load, A}};
        9 -> Len = rand:uniform(9000), A = addr(Size, Len), B = rand:uniform(256) - 1,
             {~"fill", 0, [A, B, Len], {write, A, binary:copy(<<B>>, Len)}};
        10 -> Len = rand:uniform(9000), D = addr(Size, Len), S = addr(Size, Len),
              {~"copy", 0, [D, S, Len], {copy, D, S, Len}};
        11 -> A = addr(Size, 16), V = rand:uniform(16#7FFFFFFF),
              {~"vec", 0, [A, V], {write, A, binary:copy(<<V:32/little>>, 4)}}
    end.

signed(F, V) when F =:= ~"ld32", V >= 16#80000000 -> V - 16#100000000;
signed(F, V) when F =:= ~"ld64", V >= 16#8000000000000000 ->
    V - 16#10000000000000000;
signed(_F, V) -> V.

%% Half the time near a 4 KiB, 64 KiB or region boundary, so that straddles
%% and crossings are common rather than rare.
addr(Size, Len) ->
    A = case rand:uniform(2) of
            1 -> rand:uniform(Size) - 1;
            2 -> B = 4096 * rand:uniform(Size div 4096),
                 B - 16 + rand:uniform(32)
        end,
    max(0, min(A, Size - Len)).

%% Every function called once, then the compiled module adopted, so the calls
%% that are checked are the ones generated code serves.
warm(false, _I, _Opts, Model) ->
    Model;
warm(true, I, Opts, Model) ->
    Warm = lists:foldl(
             fun(K, Mod) ->
                     {Fn, _W, Args, Effect} = op(K, byte_size(Mod)),
                     {ok, _} = wasm:call(I, Fn, Args, Opts),
                     apply_effect(Effect, Mod)
             end, Model, lists:seq(1, 11)),
    ok = wasm_jit:await(I, 120_000),
    Warm.

apply_effect({load, _A}, Model) -> Model;
apply_effect({write, A, Bytes}, Model) -> put_bytes(Model, A, Bytes);
apply_effect({copy, D, S, Len}, Model) ->
    put_bytes(Model, D, binary:part(Model, S, Len)).

%% A call that must enter generated code does: with this process traced, a
%% call into one of the instance's own generated functions is reported during
%% it. Generated modules carry no `module_info', so a trace is what sees them,
%% and the tracer is a process of its own: a process does not receive its own
%% call trace.
entered(false, _I, F) ->
    F();
entered(true, I, F) ->
    Mod = wasm_code_slots:slot_module(wasm_instance:code_slot(I)),
    _ = erlang:trace_pattern({Mod, '_', '_'}, true, [local]),
    Self = self(),
    Tracer = spawn_link(fun() -> collect(Self, Mod, false) end),
    1 = erlang:trace(self(), true, [call, {tracer, Tracer}]),
    R = try F() after erlang:trace(self(), false, [call]) end,
    Ref = erlang:trace_delivered(self()),
    receive {trace_delivered, _, Ref} -> ok end,
    Tracer ! {done, Self},
    Seen = receive {seen, Tracer, S} -> S end,
    ?assertEqual({entered, Mod, true}, {entered, Mod, Seen}),
    R.

collect(Owner, Mod, Seen) ->
    receive
        {trace, _, call, {Mod, F, _}} ->
            collect(Owner, Mod,
                    Seen orelse lists:prefix("wasm_f_", atom_to_list(F)));
        {trace, _, call, _} -> collect(Owner, Mod, Seen);
        {done, Owner} -> Owner ! {seen, self(), Seen}
    end.

a_private_memory_grows_from_an_image(_Config) ->
    [grows(Tier) || Tier <- [#{}, #{compile => true, compile_after => 1,
                                    compile_force => true}]],
    ok.

grows(Tier) ->
    Bin = image_bin(2),
    {ok, H} = wasm:compile({wat, ~"(module (memory 1 8)
      (func (export \"grow\") (result i32) i32.const 2 memory.grow)
      (func (export \"st\") (param i32 i32) local.get 0 local.get 1 i32.store)
      (func (export \"ld\") (param i32) (result i32) local.get 0 i32.load))"}),
    Opts = Tier#{fuel => infinity,
                 memory_opts => #{0 => #{image => wasm_memory:image_of(Bin)}}},
    {ok, I} = wasm:instantiate(H, #{}, Opts),
    ?assertEqual({ok, [2]}, wasm:call(I, ~"grow", [], Opts)),
    ?assertEqual({ok, []}, wasm:call(I, ~"st", [3 * ?PAGE + 8, 77], Opts)),
    ?assertEqual({ok, [77]}, wasm:call(I, ~"ld", [3 * ?PAGE + 8], Opts)),
    ?assertEqual({ok, [0]}, wasm:call(I, ~"ld", [3 * ?PAGE + 12], Opts)),
    <<_:100/binary, V:32/little-signed, _/binary>> = Bin,
    ?assertEqual({ok, [V]}, wasm:call(I, ~"ld", [100], Opts)),
    ?assertMatch({error, #{kind := out_of_bounds_memory_access}},
                 wasm:call(I, ~"ld", [4 * ?PAGE], Opts)),
    ok = wasm:destroy(I).

%%% ------------------------------------------------------- atomics, waits ---

%% Atomics are interpreted only: the compiler does not take them.
atomics_and_waits_on_an_image(_Config) ->
    Bin = image_bin(1),
    {ok, H} = wasm:compile({wat, ~"(module (memory 1 1 shared)
      (func (export \"add\") (param i32 i32) (result i32)
        local.get 0 local.get 1 i32.atomic.rmw.add)
      (func (export \"cas\") (param i32 i32 i32) (result i32)
        local.get 0 local.get 1 local.get 2 i32.atomic.rmw.cmpxchg)
      (func (export \"wait\") (param i32 i32) (result i32)
        local.get 0 local.get 1 i64.const 0 memory.atomic.wait32)
      (func (export \"notify\") (param i32) (result i32)
        local.get 0 i32.const 1 memory.atomic.notify))"}),
    Opts = #{fuel => infinity,
             memory_opts => #{0 => #{image => wasm_memory:image_of(Bin)}}},
    {ok, I} = wasm:instantiate(H, #{}, Opts),
    #mut{mems = {Mem}} = wasm_instance:mut(I),
    <<_:64/binary, Old:32/little, _/binary>> = Bin,
    Signed = fun(X) when X >= 16#80000000 -> X - 16#100000000; (X) -> X end,
    ?assertMatch({ok, [_]}, wasm:call(I, ~"cas", [64, Old + 1, 5], Opts)),
    ?assertEqual({ok, [1]}, wasm:call(I, ~"wait", [64, Old + 1], Opts)),
    ?assertEqual({ok, [0]}, wasm:call(I, ~"notify", [64], Opts)),
    ?assertEqual({0, 0}, wasm_memory:faults(Mem)),
    ?assertEqual({ok, [Signed(Old)]}, wasm:call(I, ~"add", [64, 3], Opts)),
    ?assertEqual({1, 1}, wasm_memory:faults(Mem)),
    ?assertEqual({ok, [Signed((Old + 3) band 16#FFFFFFFF)]},
                 wasm:call(I, ~"cas", [64, (Old + 3) band 16#FFFFFFFF, 9], Opts)),
    ok = wasm:destroy(I).

two_memories_each_with_an_image(_Config) ->
    A = image_bin(1), B = image_bin(2),
    {ok, H} = wasm:compile({wat, ~"(module (memory 1) (memory 2)
      (func (export \"st\") (param i32 i32)
        local.get 0 local.get 1 i32.store 0
        local.get 0 local.get 1 i32.store 1)
      (func (export \"x\") (param i32 i32 i32)
        local.get 0 local.get 1 local.get 2 memory.copy 1 0))"}),
    Opts = #{fuel => infinity,
             memory_opts => #{0 => #{image => wasm_memory:image_of(A)},
                              1 => #{image => wasm_memory:image_of(B)}}},
    {ok, I} = wasm:instantiate(H, #{}, Opts),
    ?assertEqual({ok, []}, wasm:call(I, ~"st", [4094, 16#01020304], Opts)),
    ?assertEqual({ok, []}, wasm:call(I, ~"x", [70000, 100, 9000], Opts)),
    #mut{mems = {M0, M1}} = wasm_instance:mut(I),
    WantA = put_bytes(A, 4094, <<16#01020304:32/little>>),
    WantB0 = put_bytes(B, 4094, <<16#01020304:32/little>>),
    WantB = put_bytes(WantB0, 70000, binary:part(WantA, 100, 9000)),
    ?assertEqual(WantA, wasm_memory:to_binary(M0)),
    ?assertEqual(WantB, wasm_memory:to_binary(M1)),
    ok = wasm:destroy(I).

%%% ---------------------------------------------------------------- model ---

put_bytes(Model, Addr, Bin) ->
    Len = byte_size(Bin),
    <<Pre:Addr/binary, _:Len/binary, Post/binary>> = Model,
    <<Pre/binary, Bin/binary, Post/binary>>.

%%% ---------------------------------------------------- translation cache ---

%% Generated code caches the translation of a page it reached through an array,
%% and never one of an untouched image page. A compiled function that reads an
%% untouched page, has the host write that page through the memory handle
%% (making it private), and reads it again must see the host's write; and a
%% page it already reached privately and then grew past stays where it was.
a_cached_translation_never_hides_a_later_write(_Config) ->
    Bin = image_bin(2),
    {ok, M} = wasm:compile({wat, ~"(module
      (import \"h\" \"touch\" (func $touch))
      (memory (export \"m\") 2 8)
      (func (export \"f\") (result i32) (local i32)
        i32.const 5000 i32.load8_u local.set 0
        call $touch
        i32.const 5000 i32.load8_u
        local.get 0 i32.const 256 i32.mul i32.add)
      (func (export \"g\") (result i32)
        i32.const 6000 i32.const 7 i32.store8
        i32.const 1 memory.grow drop
        i32.const 6000 i32.load8_u))"}),
    Self = self(),
    Touch = fun(_Ctx, []) ->
                    Mem = persistent_term:get({?MODULE, mem}),
                    ok = wasm_memory:store(Mem, 5000, 1, 16#AB),
                    Self ! touched,
                    {ok, []}
            end,
    Opts = #{fuel => infinity, compile => true, compile_after => 1,
             compile_force => true,
             memory_opts => #{0 => #{image => wasm_memory:image_of(Bin)}}},
    {ok, I} = wasm:instantiate(M, #{{~"h", ~"touch"} => Touch}, Opts),
    persistent_term:put({?MODULE, mem}, mem(I)),
    {ok, _} = wasm:call(I, ~"g", [], Opts),
    ok = wasm_jit:await(I, 120_000),
    %% Rebuilt from the image so page 1 (5000) is untouched again.
    {ok, I2} = wasm:instantiate(M, #{{~"h", ~"touch"} => Touch}, Opts),
    persistent_term:put({?MODULE, mem}, mem(I2)),
    ok = wasm_jit:await(I2, 120_000),
    <<_:5000/binary, Before, _/binary>> = Bin,
    ?assertEqual({ok, [16#AB + Before * 256]},
                 entered(true, I2, fun() -> wasm:call(I2, ~"f", [], Opts) end)),
    receive touched -> ok end,
    ?assertEqual({ok, [7]},
                 entered(true, I2, fun() -> wasm:call(I2, ~"g", [], Opts) end)),
    persistent_term:erase({?MODULE, mem}),
    ok = wasm:destroy(I), ok = wasm:destroy(I2).

mem(I) ->
    #mut{mems = {M}} = wasm_instance:mut(I),
    M.

%% An access to memory 0 answers its result and the translation cache, and
%% either can be unused afterwards: the cache after a function's last access,
%% the result of a load that is dropped. With `no_ssa_opt' (the `baseline'
%% quality) OTP 29 lets an unused value of a multi-value `let' overwrite a used
%% one bound before it, so each shape is run under both qualities and checked
%% against the interpreter. The cache has two entries, so the shapes include
%% two pages taking turns, a third evicting one, and dead results at the end.
an_unused_access_result_never_clobbers_a_used_one(_Config) ->
    ct:timetrap({minutes, 3}),
    %% One module per quality: the compiled code is shared by every instance of
    %% the same module, so a second quality over the same bytes would run the
    %% first one's code.
    Module = fun(Q) ->
                     {ok, M} = wasm:compile({wat, <<(clobber_wat())/binary,
                                                    "(func (export \"",
                                                    (atom_to_binary(Q))/binary,
                                                    "\")))">>}),
                     M
             end,
    %% Each sequence on an instance of its own, so a shape that corrupts the
    %% state cannot hide behind the one before it.
    Seqs = [[{~"st", [64, 16#12345678]}, {~"ld", [64]}],
            [{~"st", [70000, 7]}],
            [{~"ld", [68]}],
            [{~"ld", [70000]}],
            [{~"stld", [72, 16#7EADBEEF]}],
            [{~"dropld", [64]}],
            [{~"dropld", [70000]}],
            [{~"ldtrap", [68, 0]}],
            [{~"ldtrap", [68, 1]}],
            [{~"ldmixed", [64, 0]}],
            [{~"ldmixed", [64, 1]}],
            [{~"sttrap", [80, 5]}, {~"ld", [80]}],
            [{~"stcall", [84, 300]}],
            [{~"ldcall", [64]}],
            [{~"ldcall2", [64]}],
            [{~"ldcalltrap", [64]}],
            [{~"dropblock", [64]}],
            [{~"dropblock", [70000]}],
            [{~"filltrap", [64]}],
            %% Two pages taking turns, and a third evicting one of them:
            %% within one array, and across the arrays growth adds.
            [{~"alt", [64, 4104]}],
            [{~"alt", [4104, 4104]}],
            [{~"grow", []}, {~"alt", [64, 65544]}],
            [{~"evict", [64, 4104, 8208]}],
            [{~"grow", []}, {~"evict", [64, 65544, 131088]}],
            [{~"grow", []}, {~"evict", [131088, 64, 131088]}],
            [{~"grow", []}, {~"altst", [72, 65552, 131096]}, {~"ld", [72]}],
            [{~"altdrop", [64, 4104]}],
            [{~"altdrop", [64, 70000]}],
            [{~"grow", []}, {~"altloop", [64, 65544, 131088, 7]}],
            [{~"grow", []}, {~"altmixed", [64, 65544, 0]}],
            [{~"grow", []}, {~"altmixed", [64, 65544, 1]}],
            [{~"grow", []}, {~"alttrap", [64, 65544, 0]}],
            [{~"grow", []}, {~"alttrap", [64, 65544, 1]}],
            [{~"grow", []}, {~"altcall", [64, 65544]}],
            %% Two stores, then a pointer chased twice and called through, by
            %% an `if' that ends the function: an unkernel function, whose
            %% loaded pointer `baseline' replaced by a cache word.
            [{~"setchain", [0, 8, 1]}, {~"chain", [0, 100, 104]}],
            [{~"setchain", [0, 8, 0]}, {~"chain", [0, 100, 104]}]],
    Run = fun(Q, Extra) ->
                  M = Module(Q),
                  Opts = Extra#{fuel => infinity},
                  Compiled = maps:is_key(compile, Extra),
                  case Compiled of
                      true ->
                          {ok, I} = wasm:instantiate(M, #{}, Opts),
                          _ = [wasm:call(I, F, A, Opts)
                               || Seq <- Seqs, {F, A} <- Seq],
                          ok = wasm_jit:await(I, 120_000),
                          ok = wasm:destroy(I);
                      false ->
                          ok
                  end,
                  [begin
                       {ok, I0} = wasm:instantiate(M, #{}, Opts),
                       ok = settle(Compiled, I0),
                       answers(Compiled, I0, Opts, Seq)
                   end || Seq <- Seqs]
          end,
    Want = Run(interpreted, #{}),
    [?assertEqual({Q, Want},
                  {Q, Run(Q, #{compile => true, compile_after => 1,
                               compile_force => true, compile_quality => Q})})
     || Q <- [full, baseline]],
    ok.

clobber_wat() ->
    ~"(module
      (memory (export \"m\") 1)
      (data (i32.const 64) \"\\01\\02\\03\\04\\05\\06\\07\\08\\09\\0a\\0b\\0c\")
      (func (export \"st\") (param i32 i32)
        local.get 0 local.get 1 i32.store)
      (func (export \"ld\") (param i32) (result i32)
        local.get 0 i32.load)
      (func (export \"stld\") (param i32 i32) (result i32)
        local.get 0 local.get 1 i32.store
        local.get 0 i32.const 4 i32.add i32.load)
      (func (export \"dropld\") (param i32) (result i32)
        local.get 0 i32.load drop
        local.get 0 i32.const 4 i32.add i32.load)
      (func (export \"ldtrap\") (param i32 i32) (result i32) (local i32)
        local.get 0 i32.load local.set 2
        local.get 1 if unreachable end
        local.get 2)
      (func (export \"ldmixed\") (param i32 i32) (result i32) (local i32)
        local.get 0 i32.load local.set 2
        local.get 1 i32.eqz if local.get 2 return end
        local.get 2 local.get 0 i32.const 4 i32.add i32.load i32.add)
      (func (export \"sttrap\") (param i32 i32)
        local.get 0 local.get 1 i32.store unreachable)
      (func $peek (param i32) (result i32)
        local.get 0 i32.load8_u)
      (func (export \"stcall\") (param i32 i32) (result i32)
        local.get 0 local.get 1 i32.store
        local.get 0 call $peek)
      (func (export \"ldcall\") (param i32) (result i32)
        local.get 0 i32.load call $peek)
      (func (export \"ldcall2\") (param i32) (result i32)
        local.get 0 i32.load
        local.get 0 i32.const 4 i32.add i32.load
        call $two)
      (func (export \"ldcalltrap\") (param i32)
        local.get 0 i32.load call $peek drop unreachable)
      (func (export \"dropblock\") (param i32) (result i32)
        block
          local.get 0 i32.const 4 i32.add i32.load drop
        end
        local.get 0 i32.load)
      (func (export \"filltrap\") (param i32)
        i32.const 96 local.get 0 i32.load i32.const 4 memory.fill
        unreachable)
      (func $two (param i32 i32) (result i32)
        local.get 0 local.get 1 i32.sub)
      (func (export \"grow\") (result i32)
        i32.const 2 memory.grow
        i32.const 65544 i32.const 65544 i32.store
        i32.const 131088 i32.const 131088 i32.store
        i32.const 65552 i32.const 7 i32.store)
      (func (export \"alt\") (param i32 i32) (result i32)
        local.get 0 i32.load
        local.get 1 i32.load i32.add
        local.get 0 i32.const 4 i32.add i32.load i32.add
        local.get 1 i32.const 4 i32.add i32.load i32.add
        local.get 0 i32.load8_u i32.add)
      (func (export \"evict\") (param i32 i32 i32) (result i32)
        local.get 0 i32.load
        local.get 1 i32.load i32.sub
        local.get 2 i32.load i32.add
        local.get 0 i32.load8_u i32.sub
        local.get 1 i32.load16_u i32.add
        local.get 2 i32.load8_s i32.add
        local.get 1 i32.load i32.add)
      (func (export \"altst\") (param i32 i32 i32) (result i32)
        local.get 0 i32.const 11 i32.store
        local.get 1 i32.const 22 i32.store
        local.get 0 i32.load
        local.get 2 i32.const 33 i32.store
        local.get 1 i32.load i32.add
        local.get 0 local.get 2 i32.load i32.store
        local.get 0 i32.load i32.add)
      (func (export \"altdrop\") (param i32 i32) (result i32) (local i32)
        local.get 0 i32.load local.set 2
        local.get 1 i32.load drop
        local.get 0 i32.const 4 i32.add i32.load drop
        local.get 1 i32.const 4 i32.add i32.load drop
        local.get 2)
      (func (export \"altloop\") (param i32 i32 i32 i32) (result i32)
        (local i32)
        loop
          local.get 4
          local.get 0 i32.load i32.add
          local.get 1 i32.load i32.add
          local.get 2 i32.load8_u i32.add
          local.set 4
          local.get 0 local.get 4 i32.store
          local.get 3 i32.const 1 i32.sub local.tee 3
          br_if 0
        end
        local.get 4 local.get 1 i32.load i32.add)
      (func (export \"altmixed\") (param i32 i32 i32) (result i32)
        (local i32)
        local.get 0 i32.load
        local.get 1 i32.load i32.add local.set 3
        local.get 2 i32.eqz if local.get 3 return end
        local.get 3 local.get 0 i32.const 4 i32.add i32.load i32.add)
      (func (export \"alttrap\") (param i32 i32 i32) (result i32)
        (local i32)
        local.get 0 i32.load
        local.get 1 i32.load i32.add local.set 3
        local.get 2 if unreachable end
        local.get 3)
      (func (export \"altcall\") (param i32 i32) (result i32)
        local.get 0 i32.load
        local.get 1 i32.load
        call $two
        local.get 0 i32.load8_u
        call $peek i32.add)
      (type $t3 (func (param i64 i64 i64)))
      (table 2 funcref)
      (elem (i32.const 1) $hit)
      (func $hit (type $t3)
        i32.const 120 i32.const 120 i32.load i32.const 1 i32.add i32.store)
      (func (export \"setchain\") (param i64 i64 i64)
        local.get 0 i64.const 40 i64.add i32.wrap_i64 local.get 1 i64.store
        local.get 1 i64.const 40 i64.add i32.wrap_i64 local.get 2 i64.store)
      (func (export \"chain\") (param i64 i64 i64) (local i64)
        local.get 1 i32.wrap_i64 i32.const 0 i32.store
        local.get 2 i32.wrap_i64 i32.const 0 i32.store
        local.get 0 i64.const 40 i64.add i32.wrap_i64 i64.load
        i64.const 40 i64.add i32.wrap_i64 i64.load
        local.tee 3 i64.const 0 i64.ne
        if
          local.get 0 local.get 1 local.get 2
          local.get 3 i32.wrap_i64 call_indirect (type $t3)
        end)".

settle(false, _I) -> ok;
settle(true, I) -> wasm_jit:await(I, 120_000).

answers(Compiled, I, Opts, Calls) ->
    Rs = [{F, A, entered(Compiled, I, fun() -> outcome(wasm:call(I, F, A, Opts))
                                      end)}
          || {F, A} <- Calls],
    Mem = wasm:read_memory(I, 0, 128),
    _ = wasm:destroy(I),
    {Rs, Mem}.

outcome({ok, _} = R) -> R;
outcome({error, #{class := C, kind := K}}) -> {error, C, K};
outcome(Other) -> Other.

%%% ------------------------------------------------- handles kept current ---

%% A write that is not a plain store can publish arena chunks: a host
%% function's, `wasm:write_memory/3' between two calls, a `memory.fill'. The
%% handle generated code reads through has to see them, or every later read of
%% a page in those chunks leaves the inline path for `wasm_exec:load_at/5'.
%% Ten reads of ten pages the write made private call it not once, under
%% either quality, each with a module of its own as in the case above.
writes_outside_generated_code_keep_its_reads_inline(_Config) ->
    ct:timetrap({minutes, 3}),
    [ok = inline_reads(Q) || Q <- [full, baseline]],
    ok.

inline_reads(Q) ->
    Bin = image_bin(2),
    {ok, M} = wasm:compile({wat, <<"(module
      (import \"h\" \"touch\" (func $touch))
      (memory (export \"m\") 2 8)
      (func $read (export \"read\") (result i32)
        i32.const 0
        i32.const 8 i32.load8_u i32.add
        i32.const 4104 i32.load8_u i32.add
        i32.const 8200 i32.load8_u i32.add
        i32.const 12296 i32.load8_u i32.add
        i32.const 16392 i32.load8_u i32.add
        i32.const 20488 i32.load8_u i32.add
        i32.const 24584 i32.load8_u i32.add
        i32.const 28680 i32.load8_u i32.add
        i32.const 32776 i32.load8_u i32.add
        i32.const 36872 i32.load8_u i32.add
      )
      (func (export \"f\") (result i32) call $touch call $read)
      (func (export \"g\") (result i32)
        i32.const 0 i32.const 1 i32.const 40960 memory.fill call $read)
      (func (export \"", (atom_to_binary(Q))/binary, "\")))">>}),
    Touch = fun(Ctx, []) -> ok = touch(Ctx), {ok, []} end,
    Opts = #{fuel => infinity, compile => true, compile_after => 1,
             compile_force => true, compile_quality => Q,
             memory_opts => #{0 => #{image => wasm_memory:image_of(Bin)}}},
    New = fun() ->
                  {ok, I} = wasm:instantiate(M, #{{~"h", ~"touch"} => Touch},
                                             Opts),
                  I
          end,
    I0 = New(),
    {ok, _} = wasm:call(I0, ~"f", [], Opts),
    {ok, _} = wasm:call(I0, ~"read", [], Opts),
    {ok, _} = wasm:call(I0, ~"g", [], Opts),
    ok = wasm_jit:await(I0, 120_000),
    Want = lists:sum([binary:at(Bin, 4096 * K + 8) bxor 16#FF
                      || K <- lists:seq(0, 9)]),
    %% Through a host function, during a call.
    I1 = New(),
    ok = wasm_jit:await(I1, 120_000),
    ?assertEqual({{ok, [Want]}, 0}, load_at_calls(I1, ~"f", Opts)),
    %% From outside, before one.
    I2 = New(),
    ok = wasm_jit:await(I2, 120_000),
    ok = touch(I2),
    ?assertEqual({{ok, [Want]}, 0}, load_at_calls(I2, ~"read", Opts)),
    %% By a bulk write in generated code.
    I3 = New(),
    ok = wasm_jit:await(I3, 120_000),
    ?assertEqual({{ok, [10]}, 0}, load_at_calls(I3, ~"g", Opts)),
    [ok = wasm:destroy(I) || I <- [I0, I1, I2, I3]],
    ok.

%% Ten pages written, one byte each: one arena chunk published.
touch(Ctx) ->
    lists:foreach(
      fun(K) ->
              A = 4096 * K + 8,
              {ok, <<B>>} = wasm:read_memory(Ctx, A, 1),
              ok = wasm:write_memory(Ctx, A, <<(B bxor 16#FF)>>)
      end, lists:seq(0, 9)).

load_at_calls(I, F, Opts) ->
    MFA = {wasm_exec, load_at, 5},
    _ = erlang:trace_pattern(MFA, true, [call_count]),
    try
        R = entered(true, I, fun() -> wasm:call(I, F, [], Opts) end),
        {call_count, N} = erlang:trace_info(MFA, call_count),
        {R, N}
    after
        erlang:trace_pattern(MFA, false, [call_count])
    end.

%%% ------------------------------------------- reads from untouched pages ---

%% Generated code reads an untouched image page by matching the access's own
%% bytes out of the page binary, signed or not per load. Every load at every
%% offset 0..15 of a page of 0xFF, a page of mixed bytes and a page of zeros
%% answers what the interpreter answers, under either quality. The offsets
%% that straddle a word go to the helper and are checked all the same. Both
%% ways generated code reaches memory 0: through the translation cache, for a
%% memory the module exports, and without it, for one it keeps to itself and
%% never grows, whose out-of-line access reads the image in place too.
an_untouched_page_reads_every_width_in_place(_Config) ->
    [untouched_page(Decl) || Decl <- [~"(memory (export \"m\") 3)",
                                      ~"(memory 3)"]],
    ok.

untouched_page(Decl) ->
    ct:timetrap({minutes, 3}),
    Bin = <<(binary:copy(<<16#FF>>, ?PAGE))/binary,
            << <<((I * 37 + 11) band 16#FF)>>
               || I <- lists:seq(0, ?PAGE - 1) >>/binary,
            0:(?PAGE * 8)>>,
    Calls = [{Op, [P * ?PAGE + Off]}
             || Op <- width_loads(), P <- [0, 1, 2], Off <- lists:seq(0, 15)],
    Run = fun(Q, Extra) ->
                  {ok, M} = wasm:compile({wat, width_wat(Q, Decl)}),
                  Opts = Extra#{fuel => infinity,
                                memory_opts =>
                                    #{0 => #{image =>
                                                 wasm_memory:image_of(Bin)}}},
                  Compiled = maps:is_key(compile, Extra),
                  case Compiled of
                      true ->
                          {ok, I0} = wasm:instantiate(M, #{}, Opts),
                          _ = [wasm:call(I0, F, [0], Opts)
                               || F <- width_loads()],
                          ok = wasm_jit:await(I0, 120_000),
                          ok = wasm:destroy(I0);
                      false ->
                          ok
                  end,
                  {ok, I} = wasm:instantiate(M, #{}, Opts),
                  ok = settle(Compiled, I),
                  MFA = {wasm_exec, load_at, 5},
                  _ = erlang:trace_pattern(MFA, true, [call_count]),
                  {Rs, Slow} =
                      try
                          {entered(Compiled, I,
                                   fun() ->
                                           [{F, A, wasm:call(I, F, A, Opts)}
                                            || {F, A} <- Calls]
                                   end),
                           element(2, erlang:trace_info(MFA, call_count))}
                      after
                          erlang:trace_pattern(MFA, false, [call_count])
                      end,
                  %% Only an access that straddles a word leaves the inline
                  %% path, and only in generated code.
                  ?assertEqual({Q, Compiled andalso straddles(Calls)},
                               {Q, Compiled andalso Slow}),
                  #mut{mems = {Mem}} = wasm_instance:mut(I),
                  ?assertEqual({0, 0}, wasm_memory:faults(Mem)),
                  ok = wasm:destroy(I),
                  Rs
          end,
    Want = Run(interpreted, #{}),
    [?assertEqual({Q, Want},
                  {Q, Run(Q, #{compile => true, compile_after => 1,
                               compile_force => true, compile_quality => Q})})
     || Q <- [full, baseline]],
    ok.

straddles(Calls) ->
    length([A || {Op, [A]} <- Calls, (A band 7) + width(Op) > 8]).

width(Op) ->
    case binary:split(Op, ~".load") of
        [T, <<>>] -> binary_to_integer(binary:part(T, 1, 2)) div 8;
        [_, Suffix] -> binary_to_integer(hd(binary:split(Suffix, ~"_"))) div 8
    end.

width_loads() ->
    [~"i32.load", ~"i32.load8_s", ~"i32.load8_u", ~"i32.load16_s",
     ~"i32.load16_u", ~"i64.load", ~"i64.load8_s", ~"i64.load8_u",
     ~"i64.load16_s", ~"i64.load16_u", ~"i64.load32_s", ~"i64.load32_u",
     ~"f32.load", ~"f64.load"].

width_wat(Q, Mem) ->
    Fns = [begin
               [T | _] = binary:split(Op, ~"."),
               <<"(func (export \"", Op/binary, "\") (param i32) (result ",
                 T/binary, ") local.get 0 ", Op/binary, ")\n">>
           end || Op <- width_loads()],
    iolist_to_binary(["(module ", Mem, "\n", Fns,
                      "(func (export \"", atom_to_binary(Q), "\")))"]).

%%% ------------------------------------------------ the out-of-line path ---

%% Generated code keeps one compare at an access and applies a function of the
%% module for the rest: the second entry's hit and its swap, the page table,
%% growth, the untouched image and the helper. Every one of those is reached
%% here, over an image so that the three regions all exist, under either
%% quality and against the interpreter, with the whole memory compared after
%% each sequence. A function's first access always takes this path, because
%% its cache starts empty.
an_access_past_the_first_entry_agrees_with_the_interpreter(_Config) ->
    ct:timetrap({minutes, 5}),
    Bin = image_bin(3),
    Seqs = miss_seqs(),
    Run = fun(Q, Extra) ->
                  {ok, M} = wasm:compile({wat, miss_wat(Q)}),
                  Opts = Extra#{fuel => infinity,
                                memory_opts =>
                                    #{0 => #{image =>
                                                 wasm_memory:image_of(Bin)}}},
                  Compiled = maps:is_key(compile, Extra),
                  case Compiled of
                      true ->
                          {ok, I} = wasm:instantiate(M, #{}, Opts),
                          _ = [wasm:call(I, F, A, Opts)
                               || Seq <- Seqs, {F, A} <- Seq],
                          ok = wasm_jit:await(I, 120_000),
                          ok = wasm:destroy(I);
                      false ->
                          ok
                  end,
                  [begin
                       {ok, I0} = wasm:instantiate(M, #{}, Opts),
                       ok = settle(Compiled, I0),
                       Rs = [{F, A, entered(Compiled, I0,
                                            fun() ->
                                                    outcome(wasm:call(I0, F, A,
                                                                      Opts))
                                            end)}
                             || {F, A} <- Seq],
                       {ok, Pages} = wasm:memory_size(I0),
                       {ok, All} = wasm:read_memory(I0, 0, Pages * ?PAGE),
                       ok = wasm:destroy(I0),
                       {Rs, erlang:md5(All)}
                   end || Seq <- Seqs]
          end,
    Want = Run(interpreted, #{}),
    %% The sequences mean what they say only if the interpreter serves them
    %% without a trap, the one deliberate trap apart.
    ?assertEqual([{~"i32.load", [-16]}],
                 [{F, A} || {Rs, _} <- Want, {F, A, {error, _, _}} <- Rs]),
    [begin
         Got = Run(Q, #{compile => true, compile_after => 1,
                        compile_force => true, compile_quality => Q}),
         [?assertEqual({Q, Seq, W}, {Q, Seq, G})
          || {Seq, W, G} <- lists:zip3(Seqs, Want, Got)]
     end || Q <- [full, baseline]],
    ok.

%% Addresses: `Hi' is in page 0 of the image, where the pattern's bytes have
%% their top bit set, so a signed load differs from an unsigned one; `Zero' in
%% the image's zero page; `Far' in its last page; `G0' and `G1' in the two
%% pages `grow' adds, past the image. `+ 5' makes a load of four bytes or more
%% straddle a word.
miss_seqs() ->
    Hi = 12536, Zero = ?PAGE + 8, Far = 2 * ?PAGE + 80,
    G0 = 3 * ?PAGE + 64, G1 = 4 * ?PAGE + 72,
    Grow = {~"grow", []},
    %% An untouched image page, a zero one, a page a write made private, a
    %% growth page and a straddle, for every load.
    [[{Op, [A]}] || Op <- width_loads(), A <- [Hi, Zero, Hi + 5]]
        ++ [[{~"i32.store8", [Hi + 16, 16#80]}, {Op, [Hi]}]
            || Op <- width_loads()]
        ++ [[Grow, {~"i64.store", [G0, -2]}, {Op, [G0]}]
            || Op <- width_loads()]
        %% A first write through the function, for every store: to an image
        %% page, which the helper copies, and to a growth page.
        ++ [[{Op, [A, V]}, {~"i64.load", [A]}, {~"i64.load", [A + 8]}]
            || {Op, V} <- miss_stores(), A <- [Hi, Zero]]
        ++ [[Grow, {Op, [G1, V]}, {~"i64.load", [G1]}]
            || {Op, V} <- miss_stores()]
        ++ [%% Written, then read back through a refill and a first-entry hit.
            [{~"rw", [Hi, 16#1234567]}],
            [{~"rw", [Zero, -7]}],
            [Grow, {~"rw", [G0, 99]}],
            %% Two pages taking turns: every access after the second is a hit
            %% on the second entry and swaps. In one array, in two arrays of
            %% one region, and across the regions.
            [{~"i32.store", [64, 5]}, {~"i32.store", [4104, 6]},
             {~"alt", [64, 4104]}],
            [Grow, {~"i32.store", [G0, 5]}, {~"i32.store", [G1, 6]},
             {~"alt", [G0, G1]}],
            [Grow, {~"i32.store", [64, 5]}, {~"i32.store", [G1, 6]},
             {~"alt", [64, G1]}],
            [{~"i32.store", [64, 5]}, {~"alt", [64, Far]}],
            [{~"alt", [Hi, Far]}],
            [{~"altst", [64, Zero, 40]}],
            [Grow, {~"altst", [Far, G0, 50]}],
            %% A third page evicting the older of two.
            [{~"i32.store", [64, 5]}, {~"i32.store", [4104, 6]},
             {~"i32.store", [8208, 7]}, {~"evict", [64, 4104, 8208]}],
            [Grow, {~"i32.store", [64, 5]}, {~"i32.store", [G0, 6]},
             {~"i32.store", [G1, 7]}, {~"evict", [64, G0, G1]}],
            [Grow, {~"i32.store", [G1, 7]}, {~"evict", [G1, Hi, G1]}],
            %% An untouched image page read between two accesses to a cached
            %% one leaves the cache as it was.
            [{~"imgkeep", [64, Hi, 77]}],
            [Grow, {~"imgkeep", [G0, Zero, 78]}],
            %% A straddling load and a straddling store between two hits.
            [{~"i32.store", [64, 5]}, {~"strad", [64, Hi + 5]}],
            [{~"i32.store", [64, 5]}, {~"strad", [64, 4093]}],
            [{~"stradst", [64, 4093, 16#1020304]}],
            [Grow, {~"stradst", [G0, 3 * ?PAGE - 3, 16#5060708]}],
            %% A result nothing uses at a function's end, and a store there.
            [{~"i32.store", [64, 5]}, {~"dead", [64, 4104]}],
            [{~"dead", [Hi, Far]}],
            [Grow, {~"dead", [G0, Hi]}],
            [{~"deadst", [Hi, 64]}, {~"i32.load", [64]}],
            [Grow, {~"deadst", [G0, G1]}, {~"i32.load", [G1]}],
            %% A cache used on one path and not on the other: the tuple form.
            [{~"i32.store", [64, 5]}, {~"mixed", [64, Hi, 0]}],
            [{~"i32.store", [64, 5]}, {~"mixed", [64, Hi, 1]}],
            [Grow, {~"mixed", [G0, G1, 1]}],
            %% Three pages in a loop.
            [Grow, {~"i32.store", [64, 5]}, {~"turns", [64, G0, Hi, 9]}],
            %% Out of bounds: the function's own call to the helper traps.
            [{~"i32.load", [-16]}]].

miss_stores() ->
    [{~"i32.store", 16#1234567}, {~"i32.store8", 16#9C}, {~"i32.store16", -2},
     {~"i64.store", -16#123456789ABCDE}, {~"i64.store8", 16#F1},
     {~"i64.store16", 16#E2E3}, {~"i64.store32", -3},
     {~"f32.store", 1.5}, {~"f64.store", -2.25}].

miss_wat(Q) ->
    Loads = [begin
                 [T | _] = binary:split(Op, ~"."),
                 <<"(func (export \"", Op/binary, "\") (param i32) (result ",
                   T/binary, ") local.get 0 ", Op/binary, ")\n">>
             end || Op <- width_loads()],
    Stores = [begin
                  [T | _] = binary:split(Op, ~"."),
                  <<"(func (export \"", Op/binary, "\") (param i32 ", T/binary,
                    ") local.get 0 local.get 1 ", Op/binary, ")\n">>
              end || {Op, _} <- miss_stores()],
    iolist_to_binary(
      ["(module (memory (export \"m\") 3 8)\n", Loads, Stores,
       ~"(func (export \"grow\") (result i32) i32.const 2 memory.grow)
       (func (export \"rw\") (param i32 i32) (result i32)
         local.get 0 local.get 1 i32.store
         local.get 0 i32.load
         local.get 0 i32.const 8 i32.add i32.load i32.add)
       (func (export \"alt\") (param i32 i32) (result i32)
         local.get 0 i32.load
         local.get 1 i32.load i32.add
         local.get 0 i32.const 4 i32.add i32.load i32.add
         local.get 1 i32.const 4 i32.add i32.load16_s i32.add
         local.get 0 i32.load8_u i32.add
         local.get 1 i64.load i32.wrap_i64 i32.add)
       (func (export \"altst\") (param i32 i32 i32) (result i32)
         local.get 0 local.get 2 i32.store
         local.get 1 local.get 2 i32.const 1 i32.add i32.store
         local.get 0 local.get 2 i32.const 2 i32.add i32.store16
         local.get 1 i32.const 16 i32.add local.get 2 i64.extend_i32_s
         i64.store
         local.get 0 i32.load
         local.get 1 i32.load i32.add
         local.get 0 i32.const 16 i32.add i32.load i32.add)
       (func (export \"evict\") (param i32 i32 i32) (result i32)
         local.get 0 i32.load
         local.get 1 i32.load i32.sub
         local.get 2 i32.load i32.add
         local.get 0 i32.load8_u i32.sub
         local.get 1 i32.load16_u i32.add
         local.get 2 i32.load8_s i32.add
         local.get 1 i32.const 8 i32.add i32.load i32.add)
       (func (export \"imgkeep\") (param i32 i32 i32) (result i32)
         local.get 0 local.get 2 i32.store
         local.get 1 i32.load
         local.get 0 i32.load i32.add
         local.get 1 i32.const 4 i32.add i32.load16_s i32.add
         local.get 0 i32.const 8 i32.add i32.load8_u i32.add)
       (func (export \"strad\") (param i32 i32) (result i32)
         local.get 0 i32.load
         local.get 1 i64.load i32.wrap_i64 i32.add
         local.get 0 i32.const 8 i32.add i32.load i32.add)
       (func (export \"stradst\") (param i32 i32 i32) (result i32)
         local.get 0 local.get 2 i32.store
         local.get 1 local.get 2 i32.store
         local.get 0 i32.load
         local.get 1 i32.load i32.add)
       (func (export \"dead\") (param i32 i32) (result i32)
         local.get 0 i32.load
         local.get 1 i32.load drop)
       (func (export \"deadst\") (param i32 i32)
         local.get 0 i32.load8_s drop
         local.get 1 i32.const 9 i32.store)
       (func (export \"mixed\") (param i32 i32 i32) (result i32) (local i32)
         local.get 0 i32.load
         local.get 1 i32.load i32.add local.set 3
         local.get 2 i32.eqz if local.get 3 return end
         local.get 3 local.get 0 i32.const 8 i32.add i32.load i32.add)
       (func (export \"turns\") (param i32 i32 i32 i32) (result i32)
         (local i32)
         loop
           local.get 4
           local.get 0 i32.load i32.add
           local.get 1 i32.load i32.add
           local.get 2 i32.load8_s i32.add
           local.set 4
           local.get 0 local.get 4 i32.store
           local.get 1 local.get 4 i32.store16
           local.get 3 i32.const 1 i32.sub local.tee 3
           br_if 0
         end
         local.get 4 local.get 1 i32.load i32.add)
       (func (export \"", atom_to_binary(Q), "\")))"]).

%% The shape of what the generator emits, read off `wasm_jit:dump/1': a
%% function of the module for each access shape the module uses and for no
%% other, and at each access one `apply' of it and one call to the helper,
%% the straddle's. The miss path inlined again puts the page table, and with
%% it more calls to the helper, back at every access.
the_miss_path_is_one_function_per_access_shape(_Config) ->
    {ok, M} = wasm:compile({wat, ~"(module (memory (export \"m\") 1)
      (func (export \"f\") (param i32) (result i32)
        local.get 0 i32.load
        local.get 0 i32.load offset=4 i32.add
        local.get 0 i32.load8_s offset=9 i32.add)
      (func (export \"g\") (param i32 i64)
        local.get 0 local.get 1 i64.store
        local.get 0 local.get 1 i64.store32 offset=8
        local.get 0 i32.const 1 i32.store offset=12)
      (func (export \"h\") (param i32) (result i32)
        local.get 0 i32.const 1 i32.add))"}),
    {ok, I} = wasm:instantiate(M, #{}, #{}),
    Text = unicode:characters_to_list(wasm_jit:dump(I)),
    ok = wasm:destroy(I),
    %% The dump, one string per function definition, by name.
    [_Head | Parts] = re:split(Text, "^('[a-z0-9_]+'/[0-9]+) =\n",
                               [multiline, {return, list}]),
    Fns = pairs(Parts),
    Count = fun(Prefix, Sub) ->
                    lists:sum([length(string:split(Body, Sub, all)) - 1
                               || {Name, Body} <- Fns,
                                  lists:prefix(Prefix, Name)])
            end,
    %% Defined: these four and nothing else named `wasm_m_'. `i64.store32' and
    %% `i32.store' are one shape, four bytes of an integer.
    Defs = [{"'wasm_m_load_1_i32_s'/9", 1}, {"'wasm_m_load_4_u32'/9", 2},
            {"'wasm_m_store_4_int'/10", 2}, {"'wasm_m_store_8_int'/10", 1}],
    ?assertEqual([Name || {Name, _} <- Defs],
                 lists:sort([Name || {Name, _} <- Fns,
                                     lists:prefix("'wasm_m_", Name)])),
    %% Applied: once at each access of its shape, and never by one another.
    [?assertEqual({Name, Sites, 0},
                  {Name, Count("'wasm_f_", "apply " ++ Name),
                   Count("'wasm_m_", "apply " ++ Name)})
     || {Name, Sites} <- Defs],
    %% The helper at an access: one call, the straddle's. The miss path back
    %% at the site brings three more with it.
    ?assertEqual({3, 3}, {Count("'wasm_f_", "'load_at'"),
                          Count("'wasm_f_", "'store_at'")}),
    %% And the functions hold what the sites no longer do.
    ?assert(Count("'wasm_m_load", "'load_at'") >= 2),
    ?assert(Count("'wasm_m_store", "'store_at'") >= 2),
    ok.

pairs([Name, Body | Rest]) -> [{Name, Body} | pairs(Rest)];
pairs([]) -> [].

%%% ---------------------------------------------------- block-sized entries ---

%% On a memory with no image a cache entry covers a 64 KiB block, so loads that
%% alternate between two 4 KiB pages of one block, inside one call, miss once:
%% the first load, into the empty cache. When an entry covered 4 KiB, every
%% switch went through the miss function for the second entry.
a_cache_entry_covers_a_whole_block_without_an_image(_Config) ->
    ct:timetrap({minutes, 3}),
    Wat = ~"(module (memory (export \"m\") 1)
      (func (export \"put\") (param i32 i32) local.get 0 local.get 1 i32.store)
      (func (export \"alt\") (param i32) (result i32) (local i32)
        (loop $l
          (local.set 1 (i32.add (local.get 1)
            (i32.add (i32.load (i32.const 0)) (i32.load (i32.const 4096)))))
          (local.set 0 (i32.sub (local.get 0) (i32.const 1)))
          (br_if $l (local.get 0)))
        (local.get 1)))",
    {I, Opts} = forced(Wat, [{~"put", [0, 3]}, {~"put", [4096, 5]},
                             {~"alt", [1]}]),
    {Got, Misses} = misses(I, wasm_m_load_4_u32,
                           fun() -> wasm:call(I, ~"alt", [100], Opts) end),
    ?assertEqual({ok, [800]}, Got),
    ?assertEqual(1, Misses),
    ok = wasm:destroy(I).

%% A memory of two pages is one 128 KiB chunk holding two blocks; the second
%% block's entry must point half way into the chunk.
two_blocks_of_one_chunk_read_their_own_words(_Config) ->
    ct:timetrap({minutes, 3}),
    Wat = ~"(module (memory (export \"m\") 2)
      (func (export \"put\") (param i32 i32) local.get 0 local.get 1 i32.store)
      (func (export \"get\") (param i32) (result i32) local.get 0 i32.load)
      (func (export \"pair\") (param i32 i32) (result i32)
        (i32.add (i32.mul (i32.load (local.get 0)) (i32.const 1000))
                 (i32.load (local.get 1)))))",
    Addrs = [0, 65532, 65536, 65540, 131068],
    Puts = [{~"put", [A, A div 4 + 7]} || A <- Addrs],
    {I, Opts} = forced(Wat, Puts ++ [{~"get", [0]}, {~"pair", [0, 4]}]),
    [?assertEqual({A, B, {ok, [(A div 4 + 7) * 1000 + B div 4 + 7]}},
                  {A, B, entered(true, I,
                                 fun() -> wasm:call(I, ~"pair", [A, B], Opts)
                                 end)})
     || A <- Addrs, B <- Addrs],
    ok = wasm:destroy(I).

generated_code_agrees_on_a_memory_with_no_image(_Config) ->
    ct:timetrap({minutes, 3}),
    agree(#{compile => true, compile_after => 1, compile_force => true}, 400,
          plain).

a_shared_memory_agrees_with_the_interpreter(_Config) ->
    ct:timetrap({minutes, 3}),
    Wat = ~"(module (memory 1 2 shared)
      (func (export \"put\") (param i32 i32) local.get 0 local.get 1 i32.store)
      (func (export \"sum\") (param i32 i32) (result i32)
        (i32.add (i32.load (local.get 0)) (i32.load (local.get 1)))))",
    Addrs = [0, 4092, 4096, 65532],
    Calls = [{~"put", [A, A + 1]} || A <- Addrs],
    {I, Opts} = forced(Wat, Calls ++ [{~"sum", [0, 4]}]),
    [?assertEqual({A, B, {ok, [A + B + 2]}},
                  {A, B, entered(true, I,
                                 fun() -> wasm:call(I, ~"sum", [A, B], Opts)
                                 end)})
     || A <- Addrs, B <- Addrs],
    ok = wasm:destroy(I).

%% A stateful function with no memory at all: nothing in it reads memory 0,
%% so it must not ask for memory 0's layout.
a_module_with_no_memory_compiles(_Config) ->
    ct:timetrap({minutes, 3}),
    Wat = ~"(module (global $g (mut i32) (i32.const 0))
      (func (export \"bump\") (param i32) (result i32)
        (global.set $g (i32.add (global.get $g) (local.get 0)))
        (global.get $g)))",
    {I, Opts} = forced(Wat, [{~"bump", [1]}]),
    ?assertEqual({ok, [11]},
                 entered(true, I,
                         fun() -> wasm:call(I, ~"bump", [10], Opts) end)),
    ok = wasm:destroy(I).

%%% ------------------------------------------------- memories of one chunk ---

%% A memory whose maximum is its size never grows, and when that size is a
%% power of two above 1 MiB it is one array: `wasm_memory:single_chunk_shift/2'.
%% Anything else keeps chunks of at most 1 MiB, which is what lets generated
%% code tell the two apart by the shift.
a_memory_that_cannot_grow_is_one_chunk(_Config) ->
    Layout = fun(Pages, Max) ->
                     {ok, M} = wasm_memory:new(Pages, Max),
                     L = {element(?MEM_SHIFT, M),
                          tuple_size(element(?MEM_CHUNKS, M))},
                     ok = wasm_memory:free(M),
                     L
             end,
    ?assertEqual({21, 1}, Layout(32, 32)),
    ?assertEqual({22, 1}, Layout(64, 64)),
    ?assertEqual({20, 2}, Layout(32, 64)),
    ?assertEqual({20, 2}, Layout(32, undefined)),
    ?assertEqual({20, 3}, Layout(48, 48)),
    ?assertEqual({20, 1}, Layout(16, 16)),
    ?assertEqual(21, wasm_memory:single_chunk_shift(32, 32)),
    ?assertEqual(32, wasm_memory:single_chunk_shift(65536, 65536)),
    ?assertEqual(undefined, wasm_memory:single_chunk_shift(16, 16)),
    ?assertEqual(undefined, wasm_memory:single_chunk_shift(32, 33)),
    ?assertEqual(undefined, wasm_memory:single_chunk_shift(131072, 131072)).

%% Three blocks of 64 KiB read in turn, a hundred times: two cache entries
%% miss on most of them, and one entry over the whole memory misses once.
spread_wat(Memory) ->
    iolist_to_binary(
      [~"(module ", Memory, ~"
      (func (export \"put\") (param i32 i32) local.get 0 local.get 1 i32.store)
      (func (export \"spread\") (param i32) (result i32) (local i32)
        (loop $l
          (local.set 1 (i32.add (local.get 1)
            (i32.add (i32.load (i32.const 0))
              (i32.add (i32.load (i32.const 327680))
                       (i32.load (i32.const 1966080))))))
          (local.set 0 (i32.sub (local.get 0) (i32.const 1)))
          (br_if $l (local.get 0)))
        (local.get 1)))"]).

spread_warm() ->
    [{~"put", [0, 3]}, {~"put", [327680, 5]}, {~"put", [1966080, 7]},
     {~"spread", [1]}].

%% A memory whose type fixes it is one array for its whole life, and the code
%% that reaches it carries no translation cache: the spread's reads, two
%% megabytes apart, never miss, because nothing is cached to miss.
a_memory_its_type_fixes_takes_no_cache(_Config) ->
    ct:timetrap({minutes, 3}),
    {I, Opts} = forced(spread_wat(~"(memory 32 32)"), spread_warm()),
    {Got, Misses} = misses(I, wasm_m_load_4_u32,
                           fun() -> wasm:call(I, ~"spread", [100], Opts) end),
    ?assertEqual({ok, [1500]}, Got),
    ?assertEqual(0, Misses),
    ok = wasm:destroy(I).

%% The module's type lets the host's memory grow to 64 pages; the host made it
%% one chunk of 32, which only the memory can tell generated code.
one_entry_covers_an_imported_memory_that_is_one_chunk(_Config) ->
    ct:timetrap({minutes, 3}),
    {ok, Mem} = wasm_memory:new(32, 32),
    {I, Opts} = forced_with(spread_wat(~"(import \"env\" \"mem\" (memory 1 64))"),
                            #{{~"env", ~"mem"} => Mem}, spread_warm()),
    {Got, Misses} = misses(I, wasm_m_load_4_u32,
                           fun() -> wasm:call(I, ~"spread", [100], Opts) end),
    ?assertEqual({ok, [1500]}, Got),
    ?assertEqual(1, Misses),
    ok = wasm:destroy(I),
    ok = wasm_memory:free(Mem).

%% A host memory that reached its maximum by growing is chunks of 64 KiB, and
%% its blocks are 64 KiB as before: the misses come back, and every read is
%% still right.
an_imported_memory_grown_in_chunks_takes_a_block(_Config) ->
    ct:timetrap({minutes, 3}),
    {ok, Mem0} = wasm_memory:new(1, 32),
    {ok, 1, Mem} = wasm_memory:grow(Mem0, 31),
    ?assertEqual({16, 32}, {element(?MEM_SHIFT, Mem),
                            tuple_size(element(?MEM_CHUNKS, Mem))}),
    {I, Opts} = forced_with(spread_wat(~"(import \"env\" \"mem\" (memory 1 64))"),
                            #{{~"env", ~"mem"} => Mem}, spread_warm()),
    {Got, Misses} = misses(I, wasm_m_load_4_u32,
                           fun() -> wasm:call(I, ~"spread", [100], Opts) end),
    ?assertEqual({ok, [1500]}, Got),
    ?assert(Misses >= 100),
    ok = wasm:destroy(I),
    ok = wasm_memory:free(Mem).

%% One entry covers every address below the end and none at or past it, so
%% the last word answers and the first byte past the end traps, inside one
%% call that has already cached the memory, as it does in the interpreter.
the_end_of_a_memory_of_one_chunk_traps(_Config) ->
    ct:timetrap({minutes, 3}),
    End = 32 * ?PAGE,
    Wat = ~"(module (memory 32 32)
      (func (export \"put\") (param i32 i64) local.get 0 local.get 1 i64.store)
      (func (export \"two32\") (param i32 i32) (result i32)
        (drop (i32.load (local.get 0))) (i32.load (local.get 1)))
      (func (export \"two64\") (param i32 i32) (result i64)
        (drop (i32.load (local.get 0))) (i64.load (local.get 1)))
      (func (export \"two8\") (param i32 i32) (result i32)
        (drop (i32.load (local.get 0))) (i32.load8_u (local.get 1)))
      (func (export \"set32\") (param i32 i32 i32)
        (drop (i32.load (local.get 0))) (i32.store (local.get 1) (local.get 2))))",
    {ok, M} = wasm:compile({wat, Wat}),
    {ok, Plain} = wasm:instantiate(M, #{}, #{fuel => infinity}),
    {C, Opts} = forced(Wat, [{~"put", [End - 8, -2]}, {~"two32", [0, 0]},
                             {~"two64", [0, 0]}, {~"two8", [0, 0]},
                             {~"set32", [0, 0, 0]}]),
    {ok, []} = wasm:call(Plain, ~"put", [End - 8, -2], #{fuel => infinity}),
    Cases = [{~"two64", [0, End - 8]}, {~"two32", [0, End - 4]},
             {~"two8", [0, End - 1]}, {~"two32", [0, End - 2]},
             {~"two32", [0, End]}, {~"two64", [0, End - 4]},
             {~"two8", [0, End]}, {~"set32", [0, End - 3, 1]},
             {~"set32", [0, End, 1]}, {~"two32", [0, 16#ffffffff]}],
    Want = [{ok, [-2]}, {ok, [-1]}, {ok, [255]}, trap, trap, trap, trap,
            trap, trap, trap],
    Run = fun(I, O, Ent) ->
                  [case entered(Ent, I, fun() -> wasm:call(I, F, A, O) end) of
                       {ok, _} = Ok -> Ok;
                       {error, _} -> trap
                   end || {F, A} <- Cases]
          end,
    ?assertEqual(Want, Run(Plain, #{fuel => infinity}, false)),
    ?assertEqual(Want, Run(C, Opts, true)),
    ok = wasm:destroy(C),
    ok = wasm:destroy(Plain).

%% A loop that reads two words five blocks apart on a memory that can grow:
%% each read in a different 64 KiB block, so the two cache entries hold one
%% block each.
two_wat() ->
    ~"(module (memory 32)
      (func (export \"put\") (param i32 i32) local.get 0 local.get 1 i32.store)
      (func (export \"two\") (param i32) (result i32) (local i32)
        (loop $l
          (local.set 1 (i32.add (local.get 1)
            (i32.add (i32.load (i32.const 0)) (i32.load (i32.const 327680)))))
          (local.set 0 (i32.sub (local.get 0) (i32.const 1)))
          (br_if $l (local.get 0)))
        (local.get 1)))".

two_warm() ->
    [{~"put", [0, 3]}, {~"put", [327680, 5]}, {~"two", [1]}].

%% Both entries are tested at the access. After the two reads of the first
%% round fill the cache, every read is a hit at the site, on whichever entry
%% holds its block, and the miss function is not called again. Fail-first:
%% when the site tested only the first entry, each read after the first round
%% met the other entry and called the miss function, which swapped the two,
%% 200 calls for 100 rounds.
two_regions_stay_at_the_access(_Config) ->
    ct:timetrap({minutes, 3}),
    {I, Opts} = forced(two_wat(), two_warm()),
    {Got, Misses} = misses(I, wasm_m_load_4_u32,
                           fun() -> wasm:call(I, ~"two", [100], Opts) end),
    ?assertEqual({ok, [800]}, Got),
    ?assertEqual(2, Misses),
    ok = wasm:destroy(I).

%% At `baseline' the site tests the first entry only, and the answer is the
%% same.
two_regions_at_baseline_are_correct(_Config) ->
    ct:timetrap({minutes, 3}),
    {ok, M} = wasm:compile({wat, two_wat()}),
    Opts = #{fuel => infinity, compile => true, compile_after => 1,
             compile_force => true, compile_quality => baseline},
    {ok, I} = wasm:instantiate(M, #{}, Opts),
    _ = [{ok, _} = wasm:call(I, F, A, Opts) || {F, A} <- two_warm()],
    ok = wasm_jit:await(I, 120_000),
    Two = fun() -> wasm:call(I, ~"two", [100], Opts) end,
    ?assertEqual({ok, [800]}, entered(true, I, Two)),
    ok = wasm:destroy(I).

%% Instantiate with the tier forced, make the warm-up calls, and wait for the
%% compile, so the next calls are served by generated code.
forced(Wat, Warm) ->
    forced_with(Wat, #{}, Warm).

forced_with(Wat, Imports, Warm) ->
    {ok, M} = wasm:compile({wat, Wat}),
    Opts = #{fuel => infinity, compile => true, compile_after => 1,
             compile_force => true},
    {ok, I} = wasm:instantiate(M, Imports, Opts),
    _ = [{ok, _} = wasm:call(I, F, A, Opts) || {F, A} <- Warm],
    ok = wasm_jit:await(I, 120_000),
    {I, Opts}.

%% Calls to the named miss function during F, whatever its arity: generated
%% modules have no `module_info', and the arity is part of what changed.
misses(I, Name, F) ->
    Mod = wasm_code_slots:slot_module(wasm_instance:code_slot(I)),
    MFAs = [{Mod, Name, A} || A <- [8, 9]],
    _ = [erlang:trace_pattern(MFA, true, [call_count]) || MFA <- MFAs],
    R = entered(true, I, F),
    N = lists:sum([C || MFA <- MFAs,
                        {call_count, C} <- [erlang:trace_info(MFA, call_count)],
                        is_integer(C)]),
    _ = [erlang:trace_pattern(MFA, false, [call_count]) || MFA <- MFAs],
    {R, N}.

%%% ------------------------------------------------------------ memory.copy ---

%% Every source offset modulo 8 against every destination offset modulo 8, for
%% a copy whose destination overlaps the source from above, one that overlaps
%% it from below and one that does not overlap, at lengths either side of a
%% word, a 4 KiB block and a 64 KiB chunk, each compared with the same copy
%% made on a binary. On an ordinary memory grown one page at a time, so the
%% copies cross 64 KiB chunk boundaries, and on an image-backed one, where
%% they cross 4 KiB slots and pages no write has reached.
%%
%% Both memories hold bytes that do not repeat. The first version of this case
%% used `image_bin/1', which is zeros or a 256-byte period over most of the
%% range, and a copy that read some bytes from the wrong place still passed.
every_copy_alignment_agrees_with_a_binary(_Config) ->
    ct:timetrap({minutes, 10}),
    Noise = noise(4 * ?PAGE),
    Plain = fun() ->
                    {ok, M0} = wasm_memory:create(#limits{min = 1, max = 8},
                                                  #{}),
                    {ok, 1, M1} = wasm_memory:grow(M0, 3),
                    ok = wasm_memory:store_bytes(M1, 0, Noise),
                    M1
            end,
    Image = fun() -> paged(Noise) end,
    [copies(Make) || Make <- [Plain, Image]],
    ok.

copies(Make) ->
    M = Make(),
    Model0 = wasm_memory:load_bytes(M, 0, 4 * ?PAGE),
    Lens = [1, 7, 8, 9, 15, 16, 17, 4095, 4096, 4097, 65537],
    Cases = [{Src, Dst, Len}
             || Len <- Lens, SMod <- lists:seq(0, 7), Delta <- lists:seq(0, 7),
                %% Near the 64 KiB boundary, so long copies cross it.
                Src <- [?PAGE - 300 + SMod],
                Dst <- dsts(Src, Delta, Len),
                Dst >= 0, Dst + Len =< 4 * ?PAGE, Src + Len =< 4 * ?PAGE],
    _ = lists:foldl(
          fun({Src, Dst, Len}, Model) ->
                  ok = wasm_memory:copy(M, Dst, Src, Len),
                  Want = put_bytes(Model, Dst, binary:part(Model, Src, Len)),
                  Lo = max(0, min(Dst, Src) - 16),
                  Hi = min(4 * ?PAGE, max(Dst, Src) + Len + 16),
                  ?assertEqual({Src, Dst, Len, binary:part(Want, Lo, Hi - Lo)},
                               {Src, Dst, Len,
                                wasm_memory:load_bytes(M, Lo, Hi - Lo)}),
                  Want
          end, Model0, Cases),
    ?assertEqual(lists:foldl(fun({S, D, L}, Mo) ->
                                     put_bytes(Mo, D, binary:part(Mo, S, L))
                             end, Model0, Cases),
                 wasm_memory:load_bytes(M, 0, 4 * ?PAGE)),
    ok = wasm_memory:free(M).

%%% ---------------------------------------------- bulk reads and writes ---

%% Every offset from a word that a range can start at, against lengths either
%% side of a word, a 4 KiB page and a 64 KiB chunk: a read, a write, a fill,
%% and a copy from another memory from every offset of its own, each compared
%% with the same operation on a binary. On an ordinary memory grown a chunk at
%% a time, on one laid on an image with a chunk grown after it, and on a
%% thread-shared one, near a chunk boundary and near the end of the image.
%% What a write left is read back a word at a time with `wasm_memory:load/3',
%% so a fault in `load_bytes/3' cannot hide one in a write.
every_bulk_alignment_agrees_with_a_binary(_Config) ->
    ct:timetrap({minutes, 10}),
    Noise = noise(4 * ?PAGE),
    {ok, Other} = wasm_memory:create(#limits{min = 1}, #{}),
    OtherBytes = binary:part(noise(5 * ?PAGE), 4 * ?PAGE, ?PAGE),
    ok = wasm_memory:store_bytes(Other, 0, OtherBytes),
    [begin
         M = Make(Noise),
         ranges(M, Noise, Other, OtherBytes),
         ok = wasm_memory:free(M)
     end || Make <- [fun plain/1, fun paged_and_grown/1, fun shared/1]],
    same_around(Other, OtherBytes, 0, ?PAGE, other),
    ok = wasm_memory:free(Other).

ranges(M, Model0, Other, OtherBytes) ->
    Lens = [0, 1, 2, 3, 5, 7, 8, 9, 15, 16, 17, 23, 24, 25, 31, 33,
            4095, 4096, 4097, 65537],
    Ranges = [{A, L} || Base <- [?PAGE - 300, 3 * ?PAGE - 300],
                        Mod <- lists:seq(0, 7), L <- Lens,
                        A <- [Base + Mod], A + L =< 4 * ?PAGE],
    Fresh = noise(2 * ?PAGE + 8),
    lists:foldl(
      fun({A, L}, Model) ->
              ?assertEqual({read, A, L, binary:part(Model, A, L)},
                           {read, A, L, wasm_memory:load_bytes(M, A, L)}),
              Bin = binary:part(Fresh, L band 7, L),
              ok = wasm_memory:store_bytes(M, A, Bin),
              M1 = put_bytes(Model, A, Bin),
              same_around(M, M1, A, L, {write, A, L}),
              B = (A + L) band 255,
              ok = wasm_memory:fill(M, A, B, L),
              M2 = put_bytes(M1, A, binary:copy(<<B>>, L)),
              same_around(M, M2, A, L, {fill, A, L}),
              lists:foldl(
                fun(S, Mo) when S + L =< ?PAGE ->
                        ok = wasm_memory:copy(M, A, Other, S, L),
                        Mo1 = put_bytes(Mo, A, binary:part(OtherBytes, S, L)),
                        same_around(M, Mo1, A, L, {copy, A, S, L}),
                        Mo1;
                   (_S, Mo) ->
                        Mo
                end, M2, [1000 + SMod || SMod <- lists:seq(0, 7)])
      end, Model0, Ranges).

%% The words around a range, read one at a time, against the model.
same_around(M, Model, Addr, Len, What) ->
    Lo = max(0, Addr - 16) band (bnot 7),
    Hi = min(byte_size(Model), (Addr + Len + 23) band (bnot 7)),
    Got = << <<(wasm_memory:load(M, W, 8)):64/little>>
             || W <- lists:seq(Lo, Hi - 8, 8) >>,
    ?assertEqual({What, binary:part(Model, Lo, Hi - Lo)}, {What, Got}).

plain(Bytes) ->
    {ok, M0} = wasm_memory:create(#limits{min = 1, max = 8}, #{}),
    {ok, 1, M} = wasm_memory:grow(M0, 3),
    ok = wasm_memory:store_bytes(M, 0, Bytes),
    M.

%% The same copies and ranges on a memory of the `native' kind, whose bytes
%% the memory library holds: no image and no chunks, so what is under test is
%% that every bulk operation reaches the library with the range it was given.
%% The other memory of a copy is of each kind in turn, and a default memory is
%% copied into from a `native' one.
every_native_alignment_agrees_with_a_binary(_Config) ->
    case wasm_mem_nif:available() of
        false ->
            {skip, "the memory NIF is not built"};
        true ->
            ct:timetrap({minutes, 10}),
            Noise = noise(4 * ?PAGE),
            copies(fun() -> native(Noise) end),
            OtherBytes = binary:part(noise(5 * ?PAGE), 4 * ?PAGE, ?PAGE),
            [begin
                 {ok, Other} = wasm_memory:create(#limits{min = 1}, OtherOpts),
                 ok = wasm_memory:store_bytes(Other, 0, OtherBytes),
                 M = Make(Noise),
                 ranges(M, Noise, Other, OtherBytes),
                 same_around(Other, OtherBytes, 0, ?PAGE, other),
                 ok = wasm_memory:free(M),
                 ok = wasm_memory:free(Other)
             end || {Make, OtherOpts} <- [{fun native/1, #{}},
                                          {fun native/1, #{kind => native}},
                                          {fun plain/1, #{kind => native}}]],
            ok
    end.

native(Bytes) ->
    {ok, M0} = wasm_memory:create(#limits{min = 1, max = 8},
                                  #{kind => native}),
    {ok, 1, M} = wasm_memory:grow(M0, 3),
    ok = wasm_memory:store_bytes(M, 0, Bytes),
    M.

paged_and_grown(Bytes) ->
    M0 = paged(binary:part(Bytes, 0, 3 * ?PAGE), 8),
    {ok, 3, M} = wasm_memory:grow(M0, 1),
    ok = wasm_memory:store_bytes(M, 3 * ?PAGE,
                                 binary:part(Bytes, 3 * ?PAGE, ?PAGE)),
    M.

shared(Bytes) ->
    {ok, M0} = wasm_memory:create(#limits{min = 1, max = 8, shared = true},
                                  #{}),
    {ok, 1, M} = wasm_memory:grow(M0, 3),
    ok = wasm_memory:store_bytes(M, 0, Bytes),
    M.

%% A read of 4 KiB or more builds one binary of its own size where it is,
%% from a chunk, a private page or a page of the image: the binaries it
%% leaves on its process come to at most 64 bytes more than it read (the
%% words it reads past each end), and its heap terms to under 64 words. A
%% read that copied what it had built at each step created about 260 times
%% its length in binaries and a heap word for each byte. An append loop
%% fails one bound or the other: up to OTP 29.1, where the compiler appends
%% in place, its binary keeps room to grow, 5,056 bytes for 4 KiB; from
%% OTP 29.2, which builds a binary term at each append, it allocates 653 heap
%% words for 4 KiB (`test/audit/PERF.md', "Reads built by a comprehension").
%%
%% The reads run on a node of their own. Cover compiles `wasm_memory' here
%% with line coverage, which builds each step of a binary comprehension as a
%% binary of its own, six heap words for each 32 bytes read; the peer loads
%% the module as it was built.
a_read_grows_its_binary_without_copying_it(_Config) ->
    {ok, Peer, _} = peer:start_link(#{connection => standard_io,
                                      args => ["-pa" | code:get_path()]}),
    try
        Reads = peer:call(Peer, ?MODULE, read_growth, [], 60000),
        _ = [begin
                 ?assert(Same, {What, A, L, wrong_bytes}),
                 ?assert(Words < 64, {What, A, L, {words, Words}}),
                 ?assert(Made =< L + 64, {What, A, L, {binary_bytes, Made}})
             end || {What, A, L, Same, Words, Made} <- Reads],
        ok
    after
        peer:stop(Peer)
    end.

%% Run on the peer: each read's bytes checked, its heap words and the bytes
%% of the binaries it made. The module must be the one built, not cover's.
read_growth() ->
    {ok, _} = application:ensure_all_started(wasm),
    {module, wasm_memory} = code:ensure_loaded(wasm_memory),
    {file, Beam} = code:is_loaded(wasm_memory),
    true = filelib:is_regular(Beam),
    %% Bytes of 7 make words below 2^59, which are not bignums.
    Two = binary:copy(<<7>>, 2 * ?PAGE),
    {ok, M} = wasm_memory:create(#limits{min = 2}, #{}),
    ok = wasm_memory:store_bytes(M, 0, Two),
    I = paged(Two),
    ok = wasm_memory:store(I, 8, 8, 16#0707070707070707),
    Reads = [begin
                 Read = fun() -> wasm_memory:load_bytes(Mem, A, L) end,
                 {Bin, #{words := Words}} = traced([], Read),
                 {What, A, L, Bin =:= binary:part(Two, A, L), Words,
                  binaries_made(Read)}
             end || {What, Mem, A, L} <- [{chunk, M, 0, 4096},
                                           {chunk, M, 0, ?PAGE},
                                           {chunk, M, 3, 4097},
                                           {private_page, I, 0, 4096},
                                           {image_page, I, 4096, 4096}]],
    ok = wasm_memory:free(I),
    ok = wasm_memory:free(M),
    Reads.

%% The bytes of the binaries `F' creates and leaves on the process, each
%% counted once however many references it has, in a process whose heaps
%% are too large to be collected before it reads them.
binaries_made(F) ->
    Self = self(),
    {Pid, Ref} =
        spawn_opt(fun() ->
                          Before = binaries(),
                          _ = F(),
                          After = binaries(),
                          Self ! {self(),
                                  lists:sum([Size || {Id, Size} <- After,
                                                     not lists:keymember(
                                                           Id, 1, Before)])}
                  end, [monitor, {min_heap_size, 1000000},
                        {min_bin_vheap_size, 100000000}]),
    receive
        {Pid, Bytes} ->
            erlang:demonitor(Ref, [flush]),
            Bytes;
        {'DOWN', Ref, process, Pid, Why} ->
            error({binaries_made, Why})
    end.

binaries() ->
    {binary, Bs} = process_info(self(), binary),
    lists:ukeysort(1, [{Id, Size} || {Id, Size, _} <- Bs]).

%% A bulk operation reads each word it needs once and writes each word it
%% changes once. A word the destination covers only in part is read and
%% written once, not once for each of its bytes, and a copy between ranges
%% aligned differently reads each source word once whatever its length. A
%% read of 512 bytes or more reads four words at a time, so at most three
%% more at each end: the long read here starts three words into a group of
%% four and ends two words into one, so it reads six more. On a private
%% memory, whose size is in its handle, so every `atomics' call counted is
%% one on a word.
a_bulk_operation_touches_each_word_once(_Config) ->
    {ok, M} = wasm_memory:create(#limits{min = 2}, #{}),
    ok = wasm_memory:store_bytes(M, 0, noise(2 * ?PAGE)),
    Bin = binary:part(noise(64), 3, 22),
    Cases = [{read, fun() -> wasm_memory:load_bytes(M, 5, 20) end,
              {words(5, 20), 0}},
             {long_read, fun() -> wasm_memory:load_bytes(M, 27, 4010) end,
              {words(27, 4010) + 6, 0}},
             {write, fun() -> wasm_memory:store_bytes(M, 1, Bin) end,
              {ends(1, 22), words(1, 22)}},
             {fill, fun() -> wasm_memory:fill(M, 3, 16#5A, 30) end,
              {ends(3, 30), words(3, 30)}},
             {copy_aligned_alike,
              fun() -> wasm_memory:copy(M, 403, 603, 26) end,
              {words(603, 26) + ends(403, 26), words(403, 26)}},
             {copy_misaligned,
              fun() -> wasm_memory:copy(M, 69, 130, 40) end,
              {words(130, 40) + ends(69, 40), words(69, 40)}},
             {copy_misaligned_short,
              fun() -> wasm_memory:copy(M, 201, 306, 13) end,
              {words(306, 13) + ends(201, 13), words(201, 13)}},
             {copy_misaligned_overlapping,
              fun() -> wasm_memory:copy(M, 1003, 1000, 21) end,
              {words(1000, 21) + ends(1003, 21), words(1003, 21)}}],
    _ = [begin
             {_, #{gets := G, puts := P}} =
                 traced([{atomics, get, 2}, {atomics, put, 3}], F),
             ?assert(G =< MaxGets andalso P =< MaxPuts,
                     {What, {gets, G, MaxGets}, {puts, P, MaxPuts}})
         end || {What, F, {MaxGets, MaxPuts}} <- Cases],
    ok = wasm_memory:free(M).

%% The words a range touches, and how many of them it covers only in part.
words(A, L) -> ((A + L + 7) bsr 3) - (A bsr 3).

ends(A, L) when (A bsr 3) =:= ((A + L - 1) bsr 3) -> 1;
ends(A, L) -> min(1, A band 7) + min(1, (A + L) band 7).

%% `F' run in a fresh process with its calls traced: its answer, the calls it
%% made to each of `MFAs', and the heap words the functions of `wasm_memory'
%% allocated while it ran. The process reads its own counters before it exits.
traced(MFAs, F) ->
    Self = self(),
    Mods = [{wasm_memory, '_', '_'}],
    {Pid, Ref} =
        spawn_monitor(
          fun() ->
                  _ = [erlang:trace_pattern(P, true, [call_memory])
                       || P <- Mods ++ MFAs],
                  1 = erlang:trace(self(), true, [call]),
                  R = F(),
                  1 = erlang:trace(self(), false, [call]),
                  Mine = fun(MFA) ->
                                 case erlang:trace_info(MFA, call_memory) of
                                     {call_memory, Rows} when is_list(Rows) ->
                                         [{C, W} || {P, C, W} <- Rows,
                                                    P =:= self()];
                                     _ ->
                                         []
                                 end
                         end,
                  Fns = wasm_memory:module_info(functions),
                  Words = lists:sum(
                            [W || {Fn, Ar} <- Fns,
                                  {_, W} <- Mine({wasm_memory, Fn, Ar})]),
                  [Gets, Puts] = [lists:sum([C || {C, _} <- Mine(MFA)])
                                  || MFA <- [{atomics, get, 2},
                                             {atomics, put, 3}]],
                  _ = [erlang:trace_pattern(P, false, [call_memory])
                       || P <- Mods ++ MFAs],
                  Self ! {self(), R, #{words => Words, gets => Gets,
                                       puts => Puts}}
          end),
    receive
        {Pid, R, Counts} ->
            erlang:demonitor(Ref, [flush]),
            {R, Counts};
        {'DOWN', Ref, process, Pid, Why} ->
            error({traced, Why})
    end.

%% Bytes from a multiplicative hash of their position: no period a copy's
%% offsets could line up with.
noise(N) ->
    << <<(((I * 2654435761) bsr 16) band 255)>> || I <- lists:seq(0, N - 1) >>.

%% A destination `Delta' bytes past a multiple of 8 from the source: above it
%% and overlapping, below it and overlapping, and above it and clear of it.
dsts(Src, Delta, Len) ->
    Gap = case Delta of 0 -> 8; _ -> Delta end,
    [Src + Gap || Gap < Len] ++ [Src - Gap || Gap < Len]
        ++ [Src + Len + 64 + Delta].
