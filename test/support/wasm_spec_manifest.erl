%% @doc Which specification suites this runtime is expected to pass.
%%
%% The upstream test suite tracks the living specification, so it grows files
%% for proposals as they land, some of them beyond this runtime's scope.
%% Running all of them and reporting one number would say nothing useful,
%% because a failure would as easily mean "feature not implemented" as "feature
%% implemented wrongly".
%%
%% So the suites are classified. `core/0' is the set this runtime is held to;
%% everything else is named as an out-of-scope proposal, with the proposal
%% recorded so the reason for exclusion stays visible rather than becoming
%% folklore. A suite must never be moved out of `core/0' to make a build pass.
%%
%% Every `.wast' file of the pinned checkout is classified, the ones in
%% `legacy/', `custom/' and `proposals/' included: 293 suites, 257 core.
%% `wasm_spec_SUITE' fails on an unclassified one, because the checkout is
%% pinned and a new suite only appears when somebody moves the pin, which is
%% when it has to be looked at: 41 once sat unlooked-at, and one of them was
%% the only test of a real defect. A suite outside the top level is named by
%% its path without `.wast', such as `<<"legacy/throw">>', unless it has an
%% older short name in `aliases/0'.
-module(wasm_spec_manifest).

-export([core/0, out_of_scope/0, proposal_of/1, classify/1, source_of/1,
         name_of/1]).

%% @doc Suites covering WebAssembly 1.0 plus the proposals this runtime
%% implements: sign extension, non-trapping float-to-int, bulk memory,
%% reference types, multi-value, multiple memories, memory64, SIMD, tail calls
%% typed function references, exception handling and garbage collection.
-spec core() -> [binary()].
core() ->
    [<<"address">>, <<"address0">>, <<"address1">>, <<"address64">>,
     <<"align">>, <<"align0">>, <<"align64">>, <<"array">>,
     <<"array_copy">>, <<"array_fill">>, <<"array_init_data">>,
     <<"array_init_elem">>, <<"array_new_data">>, <<"array_new_elem">>,
     <<"atomic">>, <<"binary">>, <<"binary-gc">>, <<"binary-leb128">>,
     <<"binary0">>, <<"binary_leb128_64">>, <<"block">>, <<"br">>,
     <<"br_if">>, <<"br_on_cast">>, <<"br_on_cast_fail">>,
     <<"br_on_non_null">>, <<"br_on_null">>, <<"br_table">>, <<"bulk">>,
     <<"bulk64">>, <<"call">>, <<"call_indirect">>, <<"call_indirect64">>,
     <<"call_ref">>, <<"cast">>, <<"comments">>, <<"const">>, <<"conversions">>,
     <<"custom">>, <<"data">>, <<"data0">>, <<"data1">>, <<"data_drop0">>,
     <<"elem">>, <<"endianness">>, <<"endianness64">>, <<"exports">>,
     <<"exports-threads">>, <<"exports0">>, <<"extern">>, <<"f32">>,
     <<"f32_bitwise">>, <<"f32_cmp">>, <<"f64">>, <<"f64_bitwise">>,
     <<"f64_cmp">>, <<"fac">>, <<"float_exprs">>, <<"float_exprs0">>,
     <<"float_exprs1">>, <<"float_literals">>, <<"float_memory">>,
     <<"float_memory0">>, <<"float_memory64">>, <<"float_misc">>,
     <<"forward">>, <<"func">>, <<"func_ptrs">>, <<"global">>,
     <<"i16x8_relaxed_q15mulr_s">>, <<"i31">>, <<"i32">>,
     <<"i32x4_relaxed_trunc">>, <<"i64">>, <<"i8x16_relaxed_swizzle">>,
     <<"if">>, <<"imports">>, <<"imports0">>, <<"imports1">>,
     <<"imports2">>, <<"imports3">>, <<"imports4">>, <<"inline-module">>,
     <<"instance">>, <<"int_exprs">>, <<"int_literals">>, <<"labels">>,
     <<"left-to-right">>, <<"linking">>, <<"linking0">>, <<"linking1">>,
     <<"linking2">>, <<"linking3">>, <<"load">>, <<"load0">>, <<"load1">>,
     <<"load2">>, <<"load64">>, <<"local_get">>, <<"local_init">>,
     <<"local_set">>, <<"local_tee">>, <<"loop">>, <<"memory">>,
     <<"memory-multi">>, <<"memory64">>, <<"memory64-imports">>,
     <<"memory_copy">>, <<"memory_copy0">>, <<"memory_copy1">>,
     <<"memory_copy64">>, <<"memory_fill">>, <<"memory_fill0">>,
     <<"memory_fill64">>, <<"memory_grow">>, <<"memory_grow64">>,
     <<"memory_init">>, <<"memory_init0">>, <<"memory_init64">>,
     <<"memory_redundancy">>, <<"memory_redundancy64">>,
     <<"memory_size">>, <<"memory_size0">>, <<"memory_size1">>,
     <<"memory_size2">>, <<"memory_size3">>, <<"memory_size_import">>,
     <<"memory_trap">>, <<"memory_trap0">>, <<"memory_trap1">>,
     <<"memory_trap64">>, <<"names">>, <<"nop">>, <<"ref">>,
     <<"ref_as_non_null">>, <<"ref_cast">>, <<"ref_eq">>, <<"ref_func">>,
     <<"ref_is_null">>, <<"ref_null">>, <<"ref_test">>,
     <<"relaxed_dot_product">>, <<"relaxed_laneselect">>,
     <<"relaxed_madd_nmadd">>, <<"relaxed_min_max">>, <<"return">>,
     <<"return_call">>, <<"return_call_indirect">>, <<"return_call_ref">>,
     <<"select">>, <<"simd_address">>, <<"simd_align">>,
     <<"simd_bit_shift">>, <<"simd_bitwise">>, <<"simd_boolean">>,
     <<"simd_const">>, <<"simd_conversions">>, <<"simd_f32x4">>,
     <<"simd_f32x4_arith">>, <<"simd_f32x4_cmp">>,
     <<"simd_f32x4_pmin_pmax">>, <<"simd_f32x4_rounding">>,
     <<"simd_f64x2">>, <<"simd_f64x2_arith">>, <<"simd_f64x2_cmp">>,
     <<"simd_f64x2_pmin_pmax">>, <<"simd_f64x2_rounding">>,
     <<"simd_i16x8_arith">>, <<"simd_i16x8_arith2">>,
     <<"simd_i16x8_cmp">>, <<"simd_i16x8_extadd_pairwise_i8x16">>,
     <<"simd_i16x8_extmul_i8x16">>, <<"simd_i16x8_q15mulr_sat_s">>,
     <<"simd_i16x8_sat_arith">>, <<"simd_i32x4_arith">>,
     <<"simd_i32x4_arith2">>, <<"simd_i32x4_cmp">>,
     <<"simd_i32x4_dot_i16x8">>, <<"simd_i32x4_extadd_pairwise_i16x8">>,
     <<"simd_i32x4_extmul_i16x8">>, <<"simd_i32x4_trunc_sat_f32x4">>,
     <<"simd_i32x4_trunc_sat_f64x2">>, <<"simd_i64x2_arith">>,
     <<"simd_i64x2_arith2">>, <<"simd_i64x2_cmp">>,
     <<"simd_i64x2_extmul_i32x4">>, <<"simd_i8x16_arith">>,
     <<"simd_i8x16_arith2">>, <<"simd_i8x16_cmp">>,
     <<"simd_i8x16_sat_arith">>, <<"simd_int_to_int_extend">>,
     <<"simd_lane">>, <<"simd_linking">>, <<"simd_load">>,
     <<"simd_load16_lane">>, <<"simd_load32_lane">>,
     <<"simd_load64_lane">>, <<"simd_load8_lane">>,
     <<"simd_load_extend">>, <<"simd_load_splat">>, <<"simd_load_zero">>,
     <<"simd_memory-multi">>, <<"simd_select">>, <<"simd_splat">>,
     <<"simd_store">>, <<"simd_store16_lane">>, <<"simd_store32_lane">>,
     <<"simd_store64_lane">>, <<"simd_store8_lane">>,
     <<"skip-stack-guard-page">>, <<"stack">>, <<"start">>, <<"start0">>,
     <<"store">>, <<"store0">>, <<"store1">>, <<"store2">>, <<"struct">>,
     <<"switch">>, <<"table">>, <<"table-sub">>, <<"table64">>,
     <<"table_copy">>, <<"table_copy64">>, <<"table_copy_mixed">>,
     <<"table_fill">>, <<"table_fill64">>, <<"table_get">>,
     <<"table_get64">>, <<"table_grow">>, <<"table_grow64">>,
     <<"table_init">>, <<"table_init64">>, <<"table_set">>,
     <<"table_set64">>, <<"table_size">>, <<"table_size64">>, <<"tag">>,
     <<"throw">>, <<"throw_ref">>, <<"token">>, <<"traps">>, <<"traps0">>,
     <<"try_table">>, <<"type">>, <<"type-canon">>,
     <<"type-equivalence">>, <<"type-rec">>, <<"type-subtyping">>,
     <<"unreachable">>, <<"unreached-invalid">>, <<"unreached-valid">>,
     <<"unwind">>, <<"utf8-custom-section-id">>, <<"utf8-import-field">>,
     <<"utf8-import-module">>, <<"utf8-invalid-encoding">>].

%% @doc Suites belonging to proposals outside this runtime's scope, and which
%% proposal each belongs to.
%%
%% Flat rather than nested: this list shrinks as proposals land, and a chain of
%% `maps:merge' calls means every removal has to rebalance parentheses around
%% the groups that remain.
-spec out_of_scope() -> #{binary() => atom()}.
out_of_scope() ->
    maps:from_list([{Suite, Proposal}
                    || {Proposal, Suites} <- groups(), Suite <- Suites]).

groups() ->
    [%% No fixtures in the pinned test suite.
     {gc, [<<"gc">>, <<"global-gc">>, <<"if-gc">>, <<"local_get-gc">>,
           <<"ref_null-gc">>, <<"unreached-invalid-gc">>]},
     %% The threads proposal ships its own copy of the whole core suite, and
     %% that copy predates multiple memories and multiple tables. Its
     %% `assert_invalid' cases for "multiple memories" and "multiple tables"
     %% therefore contradict a feature this runtime implements: they fail
     %% because the snapshot is old, not because anything is missing. The
     %% instructions and the shared-memory rules the proposal actually adds are
     %% in `atomic' and `exports-threads', both of which pass in full.
     {threads_stale_snapshot,
      [<<"imports-threads">>, <<"memory-threads">>]},
     {annotations, [<<"annotations">>, <<"id">>, <<"obsolete-keywords">>,
                    <<"custom/branch_hint">>, <<"custom/custom_annot">>,
                    <<"custom/name_annot">>]},
     %% The exception instructions before `try_table', kept by the suite as
     %% legacy and not part of the standard.
     {legacy_exceptions,
      [<<"legacy/rethrow">>, <<"legacy/throw">>, <<"legacy/try_catch">>,
       <<"legacy/try_delegate">>]},
     {custom_page_sizes,
      [<<"memory_max">>, <<"memory_max_i64">>, <<"page_size">>,
       <<"custom_page_sizes">>, <<"multi_memory">>,
       <<"proposals/custom-page-sizes/binary">>,
       <<"proposals/custom-page-sizes/custom-page-sizes">>,
       <<"proposals/custom-page-sizes/custom-page-sizes-invalid">>,
       <<"proposals/custom-page-sizes/memory_max">>,
       <<"proposals/custom-page-sizes/memory_max_i64">>]},
     {compact_import_section,
      [<<"proposals/compact-import-section/binary-compact-imports">>,
       <<"proposals/compact-import-section/imports-compact">>]},
     {wide_arithmetic, [<<"proposals/wide-arithmetic/wide-arithmetic">>]},
     {extended_name_section,
      [<<"proposals/extended-name-section/custom/name">>,
       <<"proposals/extended-name-section/custom/name_annot">>]},
     {custom_descriptors,
      [<<"proposals/custom-descriptors/", N/binary>>
       || N <- [<<"array_new_exact">>, <<"binary">>,
                <<"binary-descriptors">>, <<"br_on_cast">>,
                <<"br_on_cast_desc_eq">>, <<"br_on_cast_desc_eq_fail">>,
                <<"br_on_cast_fail">>, <<"descriptors">>, <<"exact">>,
                <<"exact-casts">>, <<"exact-func-import">>,
                <<"ref_cast_desc_eq">>, <<"ref_get_desc">>,
                <<"struct_new_desc">>]]}].

%% @doc Where a suite's `.wast' source lives, relative to a suite checkout.
%%
%% Almost every suite is a file of its own name at the top level. Two come from
%% a proposal directory instead: the threads proposal ships the instructions
%% this runtime implements, and its copy of `exports' is suffixed so that the
%% core suite of that name keeps it.
-spec source_of(binary()) -> file:filename_all().
source_of(Suite) ->
    case lists:keyfind(Suite, 1, aliases()) of
        {_, Path} -> Path;
        false -> binary_to_list(Suite) ++ ".wast"
    end.

%% @doc The suite name of a `.wast' path relative to the checkout: its
%% short name in `aliases/0', or the path without `.wast'.
-spec name_of(file:filename_all()) -> binary().
name_of(Path) ->
    case lists:keyfind(Path, 2, aliases()) of
        {Suite, _} -> Suite;
        false -> list_to_binary(filename:rootname(Path))
    end.

%% Suites known by a short name since before every directory was read.
aliases() ->
    [{<<"atomic">>, "proposals/threads/atomic.wast"},
     {<<"exports-threads">>, "proposals/threads/exports.wast"},
     {<<"imports-threads">>, "proposals/threads/imports.wast"},
     {<<"memory-threads">>, "proposals/threads/memory.wast"}].

-spec proposal_of(binary()) -> atom() | undefined.
proposal_of(Suite) -> maps:get(Suite, out_of_scope(), undefined).

-spec classify(binary()) -> core | {out_of_scope, atom()} | unclassified.
classify(Suite) ->
    case lists:member(Suite, core()) of
        true -> core;
        false ->
            case proposal_of(Suite) of
                undefined -> unclassified;
                P -> {out_of_scope, P}
            end
    end.
