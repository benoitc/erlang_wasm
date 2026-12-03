-module(wasm_body_SUITE).
-moduledoc """
How a module holds its function bodies.

A module of more than 256 functions decoded from bytes keeps each body as the
bytes of its expression, instead of the annotated instructions, which took
about thirty times the bytes. These cases check that the bytes say everything
the annotated body did, that a module still validates and runs as before,
that a first call lowers straight from the bytes, and that what a body keeps
is the code section and not the whole input.
""".
-compile([export_all, nowarn_export_all]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").
-include_lib("wasm/include/wasm.hrl").
-include_lib("wasm/include/wasm_validate.hrl").
-include_lib("wasm/include/wasm_exec.hrl").

all() ->
    [a_large_module_keeps_only_its_bodies_bytes,
     decoding_for_validation_keeps_only_the_checked_bytes,
     a_missing_data_count_needs_no_second_syntax_pass,
     validating_a_kept_body_again_gives_its_heights,
     a_body_keeps_the_code_section_not_the_input,
     a_small_module_and_text_keep_the_annotated_form,
     an_invalid_body_in_a_large_module_is_refused,
     validating_twice_means_validating_once,
     a_compact_module_encodes_to_its_own_bytes,
     a_compact_module_runs_as_before,
     body_answers_the_instructions_of_every_form,
     a_real_guest_round_trips,
     a_body_kept_as_bytes_lowers_in_one_pass,
     lowering_from_bytes_answers_what_lowering_instructions_does,
     next_reads_every_instruction_as_the_decoder_does,
     every_instruction_lowers_from_bytes_as_decoded].

init_per_suite(Config) ->
    {ok, _} = application:ensure_all_started(wasm),
    Config.

end_per_suite(_) -> ok.

%%% --------------------------------------------------------------- cases ---

%% Fail-first: every body was `{validated, Ann}', a list of annotated
%% instruction tuples.
a_large_module_keeps_only_its_bodies_bytes(_) ->
    {ok, M} = wasm:compile(large(300)),
    Bodies = [B || #func{body = B} <- M#module.funcs],
    ?assertEqual(300, length(Bodies)),
    ?assert(lists:all(fun({code, Bytes}) -> is_binary(Bytes);
                         (_) -> false
                      end, Bodies)).

%% Even a late syntax error takes precedence over an earlier type error.
%% Both decoders must check exactly the declared body, and must see data
%% indices inside structured instructions before the validator runs.
decoding_for_validation_keeps_only_the_checked_bytes(_) ->
    Bin = large(257, #{}, false),
    {ok, Public} = wasm_decode:module(Bin),
    {ok, Compact} = wasm_decode:for_validation(Bin),
    ?assertEqual(257, length(Compact#module.funcs)),
    [begin
         #func{body = {decoded, Bytes, _}} = F,
         ?assertEqual(F#func{body = {code, Bytes}}, G)
     end || {F, G} <- lists:zip(Public#module.funcs, Compact#module.funcs)],
    [begin
         Bad = large(257, #{0 => invalid, 256 => Body}, false),
         Error = wasm_decode:module(Bad),
         ?assertMatch({error, #{class := malformed, kind := Kind}}, Error),
         ?assertEqual(Error, wasm:load(Bad))
     end || {Kind, Body} <-
                [{function_size_mismatch, <<16#0B, 0>>},
                 {unexpected_end, <<1>>},
                 {illegal_opcode, <<16#FF, 16#0B>>},
                 {data_count_section_required,
                  <<2, 16#40, 16#FC, 9, 0, 16#0B, 16#0B>>}]].

%% Its only expressions are its 257 bodies, read once to check the syntax
%% and once to validate. Retaining every tree gives 257 calls, and reading
%% the compact bytes again to look for data indices gives 771.
a_missing_data_count_needs_no_second_syntax_pass(_) ->
    Bin = large(257, #{}, false),
    MFA = {wasm_decode_code, expr, 1},
    {module, wasm_decode_code} = code:ensure_loaded(wasm_decode_code),
    1 = erlang:trace_pattern(MFA, true, [call_count]),
    try
        {ok, H} = wasm:load(Bin),
        ok = wasm:unload(H),
        ?assertEqual({call_count, 514}, erlang:trace_info(MFA, call_count))
    after
        erlang:trace_pattern(MFA, false, [call_count])
    end,
    Missing = large(257, #{1 => <<16#FC, 9, 0, 16#0B>>}, false),
    %% A truncated section after the code wins over the missing count.
    ?assertMatch({error, #{class := malformed, kind := unexpected_end}},
                 wasm:load(<<Missing/binary, 11, 5, 0>>)).

%% The heights are not kept: nothing reads them after validation. Whoever
%% wants them validates the body again, which answers what validating the
%% decoded instructions answers.
validating_a_kept_body_again_gives_its_heights(_) ->
    {ok, Compact} = wasm:compile(large(300)),
    {ok, D} = wasm_decode:module(large(300)),
    Ctx = wasm_validate:context(D),
    Checked = [begin
                   FT = functype(Ctx, T),
                   Is = wasm_validate:body(F),
                   Want = wasm_validate_code:function(Ctx, FT, F#func{body = Is}),
                   ?assertEqual(Want, wasm_validate_code:function(Ctx, FT, F))
               end || #func{type = T, body = {code, _}} = F
                          <- Compact#module.funcs],
    ?assertEqual(300, length(Checked)).

%% A body is a sub-binary of a copy of the code section, so the rest of the
%% input, a large custom section here as DWARF is in a debug build, is not
%% kept alive by the module.
a_body_keeps_the_code_section_not_the_input(_) ->
    Bin = large(300),
    {ok, M} = wasm:compile(Bin),
    [#func{body = {code, Bytes}} | _] = M#module.funcs,
    ?assert(binary:referenced_byte_size(Bytes) < byte_size(Bin) div 4).

%% At or under the threshold, and from text, a body keeps the annotated form:
%% those are lowered when an instance is made, and a text module has no bytes.
a_small_module_and_text_keep_the_annotated_form(_) ->
    {ok, Small} = wasm:compile(large(256)),
    ?assertMatch([#func{body = {validated, _}} | _], Small#module.funcs),
    {ok, P} = wasm_wat:module(text(300)),
    {ok, Text} = wasm_validate:module(P),
    ?assertMatch([#func{body = {validated, _}} | _], Text#module.funcs).

%% Loading still refuses a module that does not validate, and names the body.
an_invalid_body_in_a_large_module_is_refused(_) ->
    ?assertMatch({error, #{class := invalid, ctx := #{func := 7}}},
                 wasm:compile(large(300, #{7 => invalid}))).

%% `wasm:validate/1' is public, so validating a validated module must answer
%% the same module rather than refuse the compact form or change it.
validating_twice_means_validating_once(_) ->
    {ok, M} = wasm:compile(large(300)),
    ?assertEqual({ok, M}, wasm_validate:module(M)).

%% A body kept as bytes is written as it is.
a_compact_module_encodes_to_its_own_bytes(_) ->
    Bin = large(300, #{}, false),
    {ok, M} = wasm:compile(Bin),
    ?assertEqual({ok, Bin}, wasm:encode(M)).

%% Each body is decoded and lowered on its first call, and answers what it
%% answered when it was held as instructions.
a_compact_module_runs_as_before(_) ->
    {ok, M} = wasm:compile(large(300)),
    {ok, I} = wasm:instantiate(M, #{}),
    try
        [?assertEqual({ok, [expected(K, X)]},
                      wasm:call(I, export(K), [X]))
         || K <- [0, 1, 150, 299], X <- [0, 5]]
    after
        ok = wasm:destroy(I)
    end.

body_answers_the_instructions_of_every_form(_) ->
    {ok, D} = wasm_decode:module(large(300)),
    {ok, V} = wasm:compile(large(300)),
    {ok, S} = wasm:compile(large(256)),
    [#func{body = {decoded, _, Is}} = F0 | _] = D#module.funcs,
    ?assertEqual(Is, wasm_validate:body(F0)),
    ?assertEqual(Is, wasm_validate:body(hd(V#module.funcs))),
    ?assertEqual(Is, wasm_validate:body(hd(S#module.funcs))),
    ?assertEqual(Is, wasm_validate:body(Is)).

%% A real guest, where there is one: every body kept as bytes validates again
%% to the annotation its decoded instructions have, and the module encodes to
%% bytes that compile to the same module.
a_real_guest_round_trips(_) ->
    Path = filename:join([wasm_spec_runner:fixtures_dir(), "lang",
                          "lua_reactor.wasm"]),
    case file:read_file(Path) of
        {ok, Bin} ->
            {ok, M} = wasm:compile(Bin),
            {ok, D} = wasm_decode:module(Bin),
            Ctx = wasm_validate:context(D),
            Checked =
                [?assertEqual(
                    wasm_validate_code:function(
                      Ctx, functype(Ctx, T),
                      F#func{body = wasm_validate:body(F)}),
                    wasm_validate_code:function(Ctx, functype(Ctx, T), F))
                 || #func{type = T, body = {code, _}} = F
                        <- M#module.funcs],
            ?assertEqual(length(M#module.funcs), length(Checked)),
            {ok, Again} = wasm:encode(M),
            {ok, M2} = wasm:compile(Again),
            ?assertEqual([B || #func{body = B} <- M#module.funcs],
                         [B || #func{body = B} <- M2#module.funcs]);
        {error, _} ->
            {skip, "no lua_reactor fixture"}
    end.

%% A body kept as bytes is lowered as it is read, so its first call never
%% builds the decoded body beside the lowered one. Fail-first: lowering
%% decoded the whole body first, through `wasm_decode_code:instrs/2'.
a_body_kept_as_bytes_lowers_in_one_pass(_) ->
    {ok, M} = wasm:compile(large(300)),
    {ok, I} = wasm:instantiate(M, #{}),
    try
        Fns = [F || F <- tuple_to_list(I#inst.funcs), is_record(F, fn)],
        {module, _} = code:ensure_loaded(wasm_decode_code),
        1 = erlang:trace_pattern({wasm_decode_code, instrs, 2}, true,
                                 [call_count]),
        try
            [_ = wasm_instance:body_of(F, I) || F <- Fns],
            {call_count, N} = erlang:trace_info({wasm_decode_code, instrs, 2},
                                                call_count),
            ?assertEqual(0, N)
        after
            erlang:trace_pattern({wasm_decode_code, instrs, 2}, false,
                                 [call_count])
        end
    after
        ok = wasm:destroy(I)
    end.

%% The interpreter's lowering, unfused and fused, and the compiler's, are the
%% same read from the bytes as from the instructions, for every function of
%% the generated module, of one whose bodies hold a `try_table', a `loop' and
%% an `if' with no `else', and of the real guests there are.
lowering_from_bytes_answers_what_lowering_instructions_does(_) ->
    Guests = [filename:join([wasm_spec_runner:fixtures_dir(), "lang", F])
              || F <- ["lua_reactor.wasm", "qjs_reactor.wasm"]],
    Blocks = maps:from_list([{K, blocks} || K <- lists:seq(0, 299, 2)]),
    Bins = [large(300), large(300, Blocks)
            | [B || P <- Guests, {ok, B} <- [file:read_file(P)]]],
    [begin
         {ok, M} = wasm:compile(Bin),
         Ctx = wasm_validate:context(M),
         Twin = M#module{funcs = [annotated(Ctx, F) || F <- M#module.funcs]},
         Imports = imports(M),
         [begin
              {ok, A} = wasm:instantiate(M, Imports, Opts),
              {ok, B} = wasm:instantiate(Twin, Imports, Opts),
              try
                  Pairs = lists:zip(fns(A), fns(B)),
                  ?assert(length(Pairs) >= 300),
                  [begin
                       ?assertMatch({lazy, {code, _}}, FA#fn.body),
                       ?assertMatch({lazy, {validated, _}}, FB#fn.body),
                       ?assertEqual(lowered(FB, B), lowered(FA, A)),
                       ?assertEqual(wasm_instance:compiler_ir(FB, B),
                                    wasm_instance:compiler_ir(FA, A))
                   end || {FA, FB} <- Pairs]
              after
                  ok = wasm:destroy(B), ok = wasm:destroy(A)
              end
          end || Opts <- [#{}, #{fuse => false}]]
     end || Bin <- Bins].

%% `wasm_decode_code:next/1' reads one instruction at a time, and the four
%% that hold a body as their opening alone. Putting a body back together from
%% what it reads must give what decoding the body whole gives: for the edges
%% of the immediates the lowering reads itself, and for every body of the
%% fixtures there are. Fail-first: there was no `next/1'.
next_reads_every_instruction_as_the_decoder_does(_) ->
    ?assertEqual(expr(edges()), nexted(edges())),
    Lua = filename:join([wasm_spec_runner:fixtures_dir(), "lang",
                         "lua_reactor.wasm"]),
    Qjs = filename:join([wasm_spec_runner:fixtures_dir(), "lang",
                         "qjs_reactor.wasm"]),
    Bins = [large(300) | [B || P <- [Lua, Qjs], {ok, B} <- [file:read_file(P)]]],
    [begin
         {ok, M} = wasm:compile(Bin),
         Bodies = [B || #func{body = {code, B}} <- M#module.funcs],
         ?assert(length(Bodies) >= 300),
         [?assertEqual(expr(B), nexted(B)) || B <- Bodies]
     end || Bin <- Bins].

%% Lowering a body from its bytes reads the instructions bodies are mostly
%% made of itself, each to its lowered form, and fuses them as they come. For
%% every opcode it reads itself, at the edges of each immediate it reads, and
%% for each rule of the fusion with what stops it, the body lowered from its
%% bytes must be the body lowered from the instructions they decode to: on a
%% 32-bit memory and on a 64-bit one, fused and unfused, and with each frame
%% carrying its types, as the compiler has them, so that a frame's type is
%% checked and not only its arity. Fail-first: a clause or table that answers
%% another instruction, a rule fused where `fuse/1' does not, or a 64-bit
%% memory argument read as a 32-bit one.
every_instruction_lowers_from_bytes_as_decoded(_) ->
    Bodies = [edges() | [<<B/binary, 16#0B>> || B <- fusions()]],
    [begin
         {ok, M} = wasm:compile({wat, Wat}),
         {ok, I} = wasm:instantiate(M, #{}, Opts),
         try
             [?assertEqual(lowered(#fn{body = {lazy, expr(B)}}, I, Typed),
                           lowered(#fn{body = {lazy, {code, B}}}, I, Typed))
              || B <- Bodies, Typed <- [false, true]]
         after
             ok = wasm:destroy(I)
         end
     end || Wat <- [<<"(module (memory 1) (type (func (param i32)))"
                      " (global (mut i32) (i32.const 0)))">>,
                    <<"(module (memory i64 1) (type (func (param i32))))">>],
            Opts <- [#{}, #{fuse => false}]].

%% A body of every opcode the lowering reads itself, at the edges of each
%% immediate it reads and one past them, and of the frames. It need not
%% validate: nothing here runs it.
edges() ->
    iolist_to_binary(
      [[Op || Op <- lists:seq(16#45, 16#C4)],
       16#00, 16#01, 16#0F, 16#1A, 16#1B, 16#6A,
       [[Op, A, O] || Op <- lists:seq(16#28, 16#3E), A <- [0, 3, 63],
                      O <- [0, 127]],
       %% Longer than the one byte read in the clauses: a flags byte naming a
       %% memory index (multi-memory), flags or an offset in two bytes.
       [[[Op, 16#40, 1, 5], [Op, 16#42, 2, 128, 1], [Op, 128, 0, 5],
         [Op, 2, 128, 1], [Op, 0, 255, 127], [Op, 3, 128, 128, 1]]
        || Op <- lists:seq(16#28, 16#3E)],
       [[[Op, 0], [Op, 127], [Op, 128, 0], [Op, 128, 1], [Op, 255, 127],
         [Op, 128, 128, 1]]
        || Op <- [16#20, 16#21, 16#22, 16#10, 16#0C, 16#0D, 16#23, 16#24]],
       [[[Op, 0], [Op, 63], [Op, 64], [Op, 127], [Op, 128, 0], [Op, 128, 1],
         [Op, 16#C0, 0], [Op, 16#BF, 16#7F], [Op, 255, 63], [Op, 128, 64],
         [Op, 128, 127], [Op, 128, 128, 1], [Op, 255, 255, 63],
         [Op, 128, 128, 64], [Op, 255, 255, 127], [Op, 128, 128, 128, 1],
         [Op, 255, 255, 255, 63], [Op, 128, 128, 128, 64],
         [Op, 255, 255, 255, 127], [Op, 128, 128, 128, 128, 1],
         [Op, 255, 255, 255, 255, 7], [Op, 128, 128, 128, 128, 120]]
        || Op <- [16#41, 16#42]],
       [16#02, 16#40, 16#04, 16#7F, 16#41, 1, 16#05, 16#41, 2, 16#0B, 16#0B],
       [16#04, 16#40, 16#01, 16#0B, 16#04, 16#40, 16#05, 16#0B],
       [16#03, 16#40, 16#03, 16#7E, 16#42, 1, 16#0B, 16#0B],
       [16#02, 0, 16#0B, 16#04, 0, 16#05, 16#0B],
       [[[Op, BT, 16#0B] || BT <- [16#7F, 16#7E, 16#7D, 16#7C, 16#7B, 16#70, 0]]
        || Op <- [16#02, 16#03]],
       [[16#04, BT, 16#05, 16#0B] || BT <- [16#7F, 16#7C, 16#7B, 0]],
       [16#02, 16#80, 0, 16#0B],
       [16#11, 0, 0], [16#11, 127, 127], [16#11, 5, 0], [16#11, 0, 127],
       [16#11, 128, 1, 0], [16#11, 0, 128, 1],
       [[16#43, B] || B <- [<<0:32>>, <<1.5:32/little-float>>,
                            <<16#80000000:32/little>>, <<1:32/little>>,
                            <<16#7F800000:32/little>>, <<16#FF800000:32/little>>,
                            <<16#7FC00001:32/little>>]],
       [[16#44, B] || B <- [<<0:64>>, <<-2.25:64/little-float>>,
                            <<16#8000000000000000:64/little>>,
                            <<1:64/little>>, <<16#FFF0000000000000:64/little>>,
                            <<16#7FF0000000000000:64/little>>,
                            <<16#7FF8000000000001:64/little>>]],
       [16#1F, 16#40, 2, 16#00, 0, 0, 16#02, 1, 16#03, 16#40, 16#0B, 16#0B],
       [16#0E, 0, 0], [16#0E, 3, 0, 127, 1, 2], [16#0E, 2, 128, 1, 5, 128, 2],
       %% Each length a constant is read in, at its ends.
       [[16#41, wasm_leb128:encode_s32(V)]
        || V <- [1 bsl 27, -(1 bsl 27) - 1, (1 bsl 31) - 1, -(1 bsl 31)]],
       [[16#42, wasm_leb128:encode_s64(V)]
        || K <- [27, 34, 41, 48, 55, 62],
           V <- [1 bsl K, -(1 bsl K) - 1, (1 bsl (K + 7)) - 1],
           V < 1 bsl 63]
       ++ [[16#42, wasm_leb128:encode_s64(V)]
           || V <- [-(1 bsl 63), 16#7FF8000000000000, -16#7FF8000000000000]],
       16#0B]).

%% Each rule of the fusion, and each with the instruction that would extend
%% it, or with a frame between its instructions, or read in more bytes than
%% the clauses read.
fusions() ->
    LG = [16#20, 1], LG2 = [16#20, 128, 1],
    C = [16#41, 5], C2 = [16#41, 128, 1],
    Add = 16#6A, Set = [16#21, 2], Tee = [16#22, 3], Tee2 = [16#22, 128, 2],
    Load = [16#28, 2, 4], Store = [16#36, 2, 4], Load2 = [16#28, 2, 128, 1],
    Store2 = [16#36, 2, 128, 1], Eqz = 16#45, BrIf = [16#0D, 0],
    Block = [16#02, 16#40], End = 16#0B,
    [iolist_to_binary(Is)
     || Is <- [[LG, C, Add, Set], [LG, C, Add, Tee], [LG, C, Add, Add],
               [LG, C, Add], [LG, C], [LG2, C2, Add, Set], [LG, C2, Add, Tee2],
               [LG, LG, Store], [LG, LG, LG, Store], [LG, LG, Store2],
               [LG2, LG2, Store], [LG, LG], [LG, LG, LG], [LG, LG, LG, LG],
               [LG, Load, Tee], [LG, Load, Set], [LG, Load2, Tee],
               [LG2, Load, Tee2], [LG, Load], [LG, Load, Load],
               [Eqz, BrIf], [Eqz, Eqz, BrIf], [Eqz, [16#0D, 128, 1]],
               [LG, Block, C, End], [LG, Block, End, C],
               [LG, C, Block, Add, End], [Block, LG, End, LG],
               [LG, LG, C, Add, Set],
               [LG, C, LG, C, Add, Tee], [Eqz, Block, BrIf, End],
               [C, Add], [Load, Tee], [LG, [16#23, 0], Store],
               [LG2, LG, LG, Store], [LG2, LG, C, Add, Set],
               [LG, LG, LG, LG, Store], [LG, LG, LG, Load, Tee],
               [LG2, LG, Load, Tee], [LG, C2, Add, Set], [LG, C, Add, Tee2],
               [LG, [16#36, 0, 4]], [LG, LG, [16#36, 0, 4]],
               [LG, [16#28, 0, 4], Tee], [Eqz, BrIf, BrIf],
               [LG, Eqz, BrIf], [Block, LG, LG, End], [Block, LG, C, End]]].

expr(Bytes) ->
    {Is, <<>>} = wasm_decode_code:expr(Bytes),
    Is.

%% The instructions `next/1' reads, put back together as the decoder builds
%% them.
nexted(Bytes) -> nexted(Bytes, [], []).

nexted(Bin, Acc, Fs) ->
    case wasm_decode_code:next(Bin) of
        {'$end', R} -> closed(lists:reverse(Acc), Fs, R);
        {'$else', R} ->
            [{{'$if', BT}, Outer} | Fs1] = Fs,
            nexted(R, [], [{{'$else', BT, lists:reverse(Acc)}, Outer} | Fs1]);
        {{'$block', _} = O, R} -> nexted(R, [], [{O, Acc} | Fs]);
        {{'$loop', _} = O, R} -> nexted(R, [], [{O, Acc} | Fs]);
        {{'$if', _} = O, R} -> nexted(R, [], [{O, Acc} | Fs]);
        {{'$try_table', _, _} = O, R} -> nexted(R, [], [{O, Acc} | Fs]);
        {I, R} -> nexted(R, [I | Acc], Fs)
    end.

closed(Body, [], <<>>) -> Body;
closed(Body, [{O, Acc} | Fs], R) -> nexted(R, [frame(O, Body) | Acc], Fs).

frame({'$block', BT}, Body) -> {block, BT, Body};
frame({'$loop', BT}, Body) -> {loop, BT, Body};
frame({'$if', BT}, Then) -> {if_, BT, Then, []};
frame({'$else', BT, Then}, Else) -> {if_, BT, Then, Else};
frame({'$try_table', BT, Cs}, Body) -> {try_table, BT, Cs, Body}.

fns(I) -> [F || F <- tuple_to_list(I#inst.funcs), is_record(F, fn)].

%% WASI, and a function that answers nothing for any other import: nothing
%% here is called, only lowered.
imports(#module{imports = Is}) ->
    Wasi = wasi_preview1:imports(#{}),
    maps:from_list([{{Mod, Name}, maps:get({Mod, Name}, Wasi,
                                           fun(_, _) -> {ok, []} end)}
                    || #import{module = Mod, name = Name, desc = {func, _}}
                           <- Is]).

%% Lowered in a process of its own, so neither instance's cache answers.
lowered(F, I) -> lowered(F, I, false).

%% Typed, each frame carries its parameter and result types, as
%% `wasm_instance:compiler_ir/2' asks for them.
lowered(F, I, Typed) ->
    Self = self(),
    {P, Ref} = spawn_monitor(fun() ->
                                     Typed andalso put(wasm_typed_frames, true),
                                     Self ! {self(),
                                             wasm_instance:body_of(F, I)}
                             end),
    receive
        {P, IR} -> erlang:demonitor(Ref, [flush]), IR;
        {'DOWN', Ref, process, P, Why} -> error({lowering_failed, Why})
    end.

annotated(Ctx, #func{type = T} = F) ->
    F#func{body = {validated,
                   wasm_validate_code:function(Ctx, functype(Ctx, T), F)}}.

%%% ------------------------------------------------------------- helpers ---

functype(Ctx, T) ->
    (element(T + 1, Ctx#ctx.types))#subtype.body.

%% `f<K>(x)' is `x + (if x then x + K else K)', which goes through a block
%% and an if with the stack at several heights.
expected(K, 0) -> K rem 60;
expected(K, X) -> X + X + K rem 60.

export(K) -> iolist_to_binary(["f", integer_to_list(K)]).

large(N) -> large(N, #{}).

large(N, Overrides) -> large(N, Overrides, true).

%% `N' functions of type (i32) -> i32, each exported, and with `Pad' a custom
%% section of 256 KB after the code. A body given as `invalid' adds two
%% operands with only one on the stack; one given as `blocks' answers `x + K'
%% after a `try_table' holding a `loop' and an `if' with no `else'.
large(N, Overrides, Pad) ->
    Body = fun(K) ->
                   case maps:get(K, Overrides, valid) of
                       Bytes when is_binary(Bytes) -> Bytes;
                       invalid -> <<16#20, 0, 16#6A, 16#0B>>;
                       blocks ->
                           <<16#02, 16#40,
                               16#1F, 16#40, 1, 16#02, 0,
                                 16#03, 16#40, 16#0B,
                                 16#20, 0, 16#04, 16#40, 16#01, 16#0B,
                               16#0B,
                             16#0B,
                             16#20, 0, 16#41, (K rem 60), 16#6A,
                             16#0B>>;
                       valid ->
                           C = K rem 60,
                           <<16#20, 0,
                             16#02, 16#7F,
                               16#20, 0,
                               16#04, 16#7F,
                                 16#20, 0, 16#41, C, 16#6A,
                               16#05,
                                 16#41, C,
                               16#0B,
                             16#0B,
                             16#6A,
                             16#0B>>
                   end
           end,
    Code = [begin
                B = <<1, 1, 16#7F, (Body(K))/binary>>,
                [u32(byte_size(B)), B]
            end || K <- lists:seq(0, N - 1)],
    Exports = [begin
                   Name = export(K),
                   [u32(byte_size(Name)), Name, 0, u32(K)]
               end || K <- lists:seq(0, N - 1)],
    Custom = case Pad of
                 true -> [{0, [u32(3), <<"pad">>, binary:copy(<<0>>, 262144)]}];
                 false -> []
             end,
    Sections = [{1, [u32(1), <<16#60, 1, 16#7F, 1, 16#7F>>]},
                {3, [u32(N), lists:duplicate(N, <<0>>)]},
                {7, [u32(N), Exports]},
                {10, [u32(N), Code]}] ++ Custom,
    iolist_to_binary([<<"\0asm", 1:32/little>>,
                      [[Id, u32(iolist_size(B)), B] || {Id, B} <- Sections]]).

u32(N) -> wasm_leb128:encode_u32(N).

%% The same shape as text, for the form a text module keeps.
text(N) ->
    iolist_to_binary(
      ["(module\n",
       [io_lib:format("(func (export \"f~b\") (param i32) (result i32)
           local.get 0
           (block (result i32)
             local.get 0
             (if (result i32) (then local.get 0 i32.const ~b i32.add)
                              (else i32.const ~b)))
           i32.add)~n", [K, K rem 60, K rem 60])
        || K <- lists:seq(0, N - 1)],
       ")"]).
