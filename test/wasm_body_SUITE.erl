-module(wasm_body_SUITE).
-moduledoc """
How a module holds its function bodies.

A module of more than 256 functions decoded from bytes keeps each body as the
bytes of its expression, instead of the annotated instructions, which took
about thirty times the bytes. These cases check that the bytes say everything
the annotated body did, that a module still validates and runs as before,
and that what a body keeps is the code section and not the whole input.
""".
-compile([export_all, nowarn_export_all]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").
-include_lib("wasm/include/wasm.hrl").
-include_lib("wasm/include/wasm_validate.hrl").

all() ->
    [a_large_module_keeps_only_its_bodies_bytes,
     validating_a_kept_body_again_gives_its_heights,
     a_body_keeps_the_code_section_not_the_input,
     a_small_module_and_text_keep_the_annotated_form,
     an_invalid_body_in_a_large_module_is_refused,
     validating_twice_means_validating_once,
     a_compact_module_encodes_to_its_own_bytes,
     a_compact_module_runs_as_before,
     body_answers_the_instructions_of_every_form,
     a_real_guest_round_trips].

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
%% operands with only one on the stack.
large(N, Overrides, Pad) ->
    Body = fun(K) ->
                   case maps:get(K, Overrides, valid) of
                       invalid -> <<16#20, 0, 16#6A, 16#0B>>;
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
