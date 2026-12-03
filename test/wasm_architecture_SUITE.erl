%% @doc The shape of the module graph, held to what `docs/architecture.md' says.
%%
%% That page draws the runtime as eleven layers with four cycles in it, and a
%% drawing nobody checks stops being true. This recomputes the graph from the
%% compiled modules and fails when it has changed.
%%
%% The point is not that cycles are forbidden. All four of these are
%% deliberate and each is defensible in one sentence; what is forbidden is a
%% *fifth* one appearing without anybody deciding it should. A cycle is the
%% one structural property a reader cannot discover locally: every other
%% question about a module can be answered by reading that module, and this one
%% can only be answered by reading all of them.
-module(wasm_architecture_SUITE).

-compile([export_all, nowarn_export_all]).

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

all() ->
    [the_module_graph_has_the_four_documented_cycles,
     every_module_says_what_it_is,
     the_layer_diagram_names_every_module,
     the_page_counts_the_modules_right,
     every_function_a_moduledoc_names_exists,
     every_module_and_page_is_in_the_docs_site,
     every_module_is_on_the_map,
     every_case_a_suite_defines_is_run,
     only_documented_otp_calls_are_made].

%% The three components `docs/architecture.md' names, and why each one is there.
%%
%% - the decoder: a SIMD immediate can hold a memory argument and a GC
%%   instruction can hold a block type, so the opcode-space modules and the
%%   instruction decoder call each other. The format's own recursion.
%% - the tier: `wasm_core' reads `wasm_exec:load_spec/1' and `store_spec/1' at
%%   generation time, so the interpreted and generated paths cannot describe a
%%   load differently, and `wasm_exec' calls `wasm_jit' on the way into
%%   generated code: `reentered/0' from an interpreted caller and `crossing/8'
%%   from another instance. Two edges.
%% - the facade: `wasm_module_cache' calls `wasm:compile/2' on a miss, and
%%   `wasm_snapshot_owner' holds an image's claim on its module, which means
%%   calling the cache. A claim is given back by the process holding it, so
%%   anything long-lived enough to hold one is in this cycle; what is chosen is
%%   which module, and `wasm_snapshot' itself stays out.
documented_cycles() ->
    [[wasm, wasm_module_cache, wasm_snapshot_owner],
     [wasm_core, wasm_exec, wasm_jit],
     [wasm_decode, wasm_decode_atomic, wasm_decode_code, wasm_decode_gc,
      wasm_decode_simd],
     [wasm_encode, wasm_encode_atomic, wasm_encode_code, wasm_encode_gc,
      wasm_encode_simd]].

the_module_graph_has_the_four_documented_cycles(_) ->
    Cycles = lists:sort([lists:sort(C) || C <- cycles()]),
    ct:log("module cycles:~n~p", [Cycles]),
    ?assertEqual(lists:sort(documented_cycles()), Cycles).

%% Every module opens by saying what it is, which is what makes the graph
%% navigable at all: you find the layer from the diagram and the module from
%% its first line.
every_module_says_what_it_is(_) ->
    Missing = [M || M <- modules(),
                    case code:get_doc(M) of
                        {ok, {docs_v1, _, _, _, #{<<"en">> := D}, _, _}}
                          when is_binary(D), byte_size(D) > 0 -> false;
                        _ -> true
                    end],
    ?assertEqual([], Missing).

%% A doc that points at a function that is not there is worse than no pointer:
%% it sends a reader looking for code that was renamed or never existed, and
%% nothing tells them the doc is wrong rather than their grep.
%%
%% Three had rotted when this was written. `wasm_num' pointed at `wasm_num_f32'
%% and `wasm_num_f64', a split that was considered and rejected; two modules
%% pointed at `wasm_ir', which has never existed; and a navigation table added
%% in the same commit as this case invented `wasm_instance:run_start/2',
%% `wasm_validate_code:validate/4' and three `wasi_fs' functions.
%%
%% Only same-module `` `f/2` `` references are checked, and only against
%% exports and local functions of that module. A qualified `` `m:f/2` `` is
%% somebody else's business and is left to xref.
every_function_a_moduledoc_names_exists(_) ->
    Bad = lists:append([missing_refs(M) || M <- modules()]),
    ?assertEqual([], Bad).

missing_refs(M) ->
    case code:get_doc(M) of
        {ok, {docs_v1, _, _, _, #{<<"en">> := D}, _, _}} ->
            Have = local_names(M),
            [{M, R} || {F, A} = R <- refs(binary_to_list(D)),
                       not lists:member(R, Have),
                       not erl_internal:bif(F, A)];
        _ ->
            []
    end.

%% `` `name/2` `` inside backticks, with no module in front of it. The regexp
%% takes the backtick as the left boundary, which is what excludes `m:f/2'.
refs(Doc) ->
    case re:run(Doc, "`([a-z_][a-zA-Z_0-9]*)/([0-9]+)`",
                [global, {capture, all_but_first, list}]) of
        {match, Ms} -> lists:usort([{list_to_atom(N), list_to_integer(A)}
                                    || [N, A] <- Ms]);
        nomatch     -> []
    end.

%% Exports plus locals: a doc may point at a private function, and often should
%% -- `run/3' and `do_call/4' are the two most important functions in
%% `wasm_exec' and neither is exported.
local_names(M) ->
    M:module_info(exports) ++ beam_locals(M).

%% From `ebin()' and not `code:which/1': `cover_enabled' is set for this
%% project and a cover-compiled module answers a bare `"m.beam"' with no
%% directory, which reads nothing and would make every local look missing. It
%% did, on the first run of this case.
beam_locals(M) ->
    Path = filename:join(ebin(), atom_to_list(M) ++ ".beam"),
    case beam_lib:chunks(Path, [locals]) of
        {ok, {_, [{locals, L}]}} -> L;
        _                        -> []
    end.

%% The layer diagram is the only map of this runtime, and a map missing a
%% subsystem is worse than no map: a reader who cannot find `wasm_snapshot' in
%% it concludes the runtime has no snapshots rather than that the page is
%% stale. Seven modules went missing that way -- the four snapshot ones,
%% `wasm_file_cache', `wasm_store' and `wasm_subsup' -- because the cycles
%% below were kept current by hand and the diagram above them was not.
%%
%% Parsed out of the page rather than duplicated here. A copy of the list in
%% this file would be a second thing to forget.
the_layer_diagram_names_every_module(_) ->
    Drawn = drawn_modules(),
    Built = lists:sort(modules()),
    ?assertEqual([], Built -- Drawn, "modules missing from the diagram"),
    ?assertEqual([], Drawn -- Built, "diagram names something that is gone").

%% The page says how many modules there are, in words, and that number went
%% stale three times: forty-eight while the tree had fifty-five, and fifty-six
%% in two other places. The diagram check above could not catch it, since it
%% compares names and not the sentence.
the_page_counts_the_modules_right(_) ->
    {match, [Words]} = re:run(architecture_page(),
                              "what the ([a-z -]+?) modules are",
                              [{capture, all_but_first, list}]),
    ?assertEqual(length(modules()), number(Words)).

%% Written as the page writes it: "ninety-seven", "hundred and two".
number(Words) ->
    case string:split(Words, " and ") of
        [Hundreds, Rest] -> hundreds(Hundreds) + below_hundred(Rest);
        [W] ->
            case lists:member(W, ["hundred", "one hundred"]) of
                true -> 100;
                false -> below_hundred(W)
            end
    end.

hundreds("hundred") -> 100;
hundreds("one hundred") -> 100;
hundreds("two hundred") -> 200.

below_hundred(Words) ->
    Units = #{"one" => 1, "two" => 2, "three" => 3, "four" => 4, "five" => 5,
              "six" => 6, "seven" => 7, "eight" => 8, "nine" => 9},
    Teens = #{"ten" => 10, "eleven" => 11, "twelve" => 12, "thirteen" => 13,
              "fourteen" => 14, "fifteen" => 15, "sixteen" => 16,
              "seventeen" => 17, "eighteen" => 18, "nineteen" => 19},
    Tens = #{"twenty" => 20, "thirty" => 30, "forty" => 40, "fifty" => 50,
             "sixty" => 60, "seventy" => 70, "eighty" => 80, "ninety" => 90},
    case string:split(Words, "-") of
        [T, U] -> maps:get(T, Tens) + maps:get(U, Units);
        [W] -> maps:get(W, maps:merge(maps:merge(Units, Teens), Tens))
    end.

%% The first fenced block on the page, which is the `L8'..`L0' listing. Taken
%% by position and then checked, so a page that stops holding one fails here
%% rather than passing with an empty set: `[] -- []' is `[]' and an empty
%% diagram would agree with anything.
drawn_modules() ->
    Body = architecture_page(),
    [Fence | _] = [B || B <- fences(Body), string:find(B, "L8") =/= nomatch],
    Names = lists:sort([list_to_atom(W) || W <- string:lexemes(Fence, " \n"),
                                           is_module_name(W)]),
    ?assert(length(Names) > 40),
    Names.

%% Everything between an opening fence and its closing one: split on the fence
%% and keep every other piece, starting with the one after the first.
fences(Body) ->
    case string:split(Body, "```", all) of
        [_ | Rest] -> inside(Rest);
        _          -> []
    end.

inside([])           -> [];
inside([In])         -> [In];
inside([In, _ | Tl]) -> [In | inside(Tl)].

is_module_name("L" ++ _) -> false;
is_module_name(W) ->
    (lists:prefix("wasm", W) orelse lists:prefix("wasi", W))
        andalso lists:member(list_to_atom(W), modules()).

architecture_page() ->
    {ok, B} = file:read_file(repo_file("docs/architecture.md")),
    binary_to_list(B).

%% A file at the root of the repository. Common Test runs from its log
%% directory, so the root is found from the build tree and not the cwd.
repo_file(Name) ->
    Root = filename:join([code:lib_dir(wasm), "..", "..", "..", ".."]),
    case filelib:is_regular(filename:join(Root, "rebar.config")) of
        true  -> filename:join(Root, Name);
        false -> Name
    end.

%% The published site is built from `rebar.config', and anything it does not
%% list is invisible there. Eighteen modules (the components, WASI 0.2, HTTP and
%% the cleanup steward) sat in an unnamed bucket at the bottom of the sidebar,
%% and `components.md' was not published at all, because a new module or page
%% is one more list to remember and nothing said so.
every_module_and_page_is_in_the_docs_site(_) ->
    {ok, Config} = file:consult(repo_file("rebar.config")),
    ExDoc = proplists:get_value(ex_doc, Config),
    Grouped = lists:append([Ms || {_, Ms} <-
                                      proplists:get_value(groups_for_modules,
                                                          ExDoc)]),
    ?assertEqual([], lists:sort(modules()) -- lists:sort(Grouped),
                 "modules in no ex_doc group"),
    Extras = [atom_to_list(F) || {F, _} <- proplists:get_value(extras, ExDoc)],
    InGroups = [binary_to_list(B)
                || {_, Bs} <- proplists:get_value(groups_for_extras, ExDoc),
                   B <- Bs],
    Pages = filelib:wildcard("docs/**/*.md", repo_file("")),
    ?assert(length(Pages) > 20),
    ?assertEqual([], Pages -- Extras, "pages missing from ex_doc extras"),
    ?assertEqual([], Pages -- InGroups, "pages in no ex_doc group").

%% `docs/map.md' is where a contributor looks a module up: what it does,
%% whether it is supported, and the suites that cover its area. A map nobody
%% checks rots. The source map in `AGENTS.md' it replaced had been missing ten
%% modules, and nothing said so. Each module has to appear on the page as
%% `` `name` ``, in backticks, so a module named only inside a longer word
%% does not count.
every_module_is_on_the_map(_) ->
    {ok, B} = file:read_file(repo_file("docs/map.md")),
    Page = binary_to_list(B),
    Missing = [M || M <- lists:sort(modules()),
                    string:find(Page, "`" ++ atom_to_list(M) ++ "`")
                        =:= nomatch],
    ?assertEqual([], Missing, "modules missing from docs/map.md").

%% Only documented OTP APIs, as AGENTS.md says, except the calls listed here.
%% An undocumented call can change under an upgrade without notice. Each
%% exception names its reason, and `test/audit/PERF.md' has the numbers.
%% A call into `erts_debug', `erts_internal' or a `prim_*' module that is not
%% listed fails this case, and so does a documented call whose answer OTP
%% calls implementation-dependent, `erlang:system_info/1' for an allocator,
%% read where `implementation_dependent/0' does not list it.
%% Fail-first: on the parent it named `wasm_jit''s `erts_debug:flat_size/1',
%% which compile sharding no longer calls; without its entry in
%% `implementation_dependent/0', it names `wasm_literal_area'.
only_documented_otp_calls_are_made(_) ->
    Calls = lists:usort(
              [{M, MFA} || M <- modules(),
                           MFA <- imports(M),
                           undocumented(element(1, MFA)),
                           not lists:member(MFA, compiler_emitted())]),
    ?assertEqual([], Calls -- [{M, MFA} || {M, MFA, _Why} <- otp_exceptions()]),
    Readings = lists:usort([{M, What} || M <- modules(),
                                         What <- allocator_readings(M)]),
    Listed = [{M, What} || {M, What, _Why} <- implementation_dependent()],
    ?assertEqual([], Readings -- Listed).

%% `size_shared/1' is what a cached module really costs: `persistent_term'
%% keeps a term's sharing, and the documented `erlang:external_size/1' counts
%% 12 to 14% less, which would let the cache's budget under-count.
%%
%% `prim_file' does in the caller what `file' sends to `file_server_2', one
%% process for the node. None of these calls has a `raw' option in `file'.
%% Through `file', the server's queue came back under a pool of workers: at
%% 64 callers it reached 14 to 16, where with `prim_file' it stays at 0.
otp_exceptions() ->
    Raw = "file operations without queueing on file_server_2",
    [{wasm_module_cache, {erts_debug, size_shared, 1},
      "the only measure of a cached entry that keeps its sharing"}
     | [{M, {prim_file, F, A}, Raw}
        || {M, F, A} <- [{wasi_fs, list_dir, 1}, {wasi_fs, make_symlink, 2},
                         {wasi_fs, read_link, 1}, {wasi_path, read_link, 1},
                         {wasi_path, read_link_all, 1},
                         {wasm_worker_fs, del_dir, 1},
                         {wasm_worker_fs, list_dir_all, 1},
                         {wasm_worker_fs, make_dir, 1},
                         {wasm_worker_fs, rename, 2}]]].

%% `erlang:system_info/1' is documented, but what it answers for an allocator
%% is not: OTP calls that answer implementation-dependent, so its shape can
%% change under an upgrade as an undocumented call's can. Listed by argument.
%%
%% `{allocator, erts_mmap}' is the only reading of how large the literal area
%% is and how much of it is used. A `persistent_term' put that finds the area
%% full aborts the node, and nothing documented says how full it is. If the
%% answer changes shape, `wasm_literal_area:size/0' answers `undefined', the
%% module cache loses its cap, and `wasm_module_cache_SUITE''s
%% `a_load_the_literal_area_cannot_hold_is_refused' fails.
implementation_dependent() ->
    [{wasm_literal_area, {allocator, erts_mmap},
      "the only reading of the literal area's size and use"}].

%% Every literal argument a module hands `erlang:system_info/1' that asks
%% about an allocator.
allocator_readings(M) ->
    Beam = filename:join(ebin(), atom_to_list(M) ++ ".beam"),
    {ok, {M, [{abstract_code, {raw_abstract_v1, Forms}}]}} =
        beam_lib:chunks(Beam, [abstract_code]),
    lists:usort(readings(Forms)).

readings({call, _, {remote, _, {atom, _, erlang}, {atom, _, system_info}},
          [Arg]}) ->
    try erl_parse:normalise(Arg) of
        What -> [What || allocator_info(What)]
    catch
        _:_ -> []
    end;
readings(T) when is_tuple(T) -> readings(tuple_to_list(T));
readings(L) when is_list(L) -> lists:flatmap(fun readings/1, L);
readings(_) -> [].

allocator_info({allocator, _}) -> true;
allocator_info({allocator_sizes, _}) -> true;
allocator_info(allocator) -> true;
allocator_info(alloc_util_allocators) -> true;
allocator_info(_) -> false.

%% What the compiler writes for a map generator, `K := V <- Map': no source
%% calls these, and they come and go with the compiler that emits them.
compiler_emitted() ->
    [{erts_internal, mc_iterator, 1}, {erts_internal, mc_refill, 1}].

undocumented(erts_debug) -> true;
undocumented(erts_internal) -> true;
undocumented(Mod) -> lists:prefix("prim_", atom_to_list(Mod)).

imports(M) ->
    Beam = filename:join(ebin(), atom_to_list(M) ++ ".beam"),
    {ok, {M, [{imports, Imports}]}} = beam_lib:chunks(Beam, [imports]),
    Imports.

%% A case that no `all/0', group or other function names never runs, and passes
%% unseen: `wasm_wat_SUITE''s check that an inline segment takes an index in its
%% own space sat outside `all/0', so the WAT bookkeeping it guards could have
%% broken without a failure. A case is a function of arity 1 whose argument is
%% `Config', `_Config' or `_' and that is not a Common Test callback; it is run
%% when its name appears in its suite more than once, the definition aside.
%% Fail-first: on the parent it named that WAT case.
every_case_a_suite_defines_is_run(_) ->
    Suites = filelib:wildcard(filename:join(repo_file("test"), "*_SUITE.erl")),
    ?assert(length(Suites) > 50),
    ?assertEqual([], lists:append([unrun_cases(F) || F <- Suites]),
                 "cases no list or function names, so they never run").

unrun_cases(File) ->
    {ok, Forms} = epp_dodger:parse_file(File),
    Cases = [Name || Form <- Forms,
                     {function, _, Name, 1, Clauses} <- [erl_syntax:revert(Form)],
                     not lists:member(Name, ct_callbacks()),
                     lists:all(fun case_clause/1, Clauses)],
    {ok, Bin} = file:read_file(File),
    {ok, Tokens, _} = erl_scan:string(binary_to_list(Bin)),
    Uses = lists:foldl(fun({atom, _, A}, Acc) -> maps:update_with(A, fun(N) -> N + 1 end, 1, Acc);
                          (_, Acc) -> Acc
                       end, #{}, Tokens),
    [{filename:basename(File), Name} || Name <- Cases, maps:get(Name, Uses, 0) =< 1].

case_clause({clause, _, [{var, _, V}], _, _}) -> lists:member(V, ['Config', '_Config', '_']);
case_clause(_) -> false.

ct_callbacks() ->
    [init_per_suite, end_per_suite, init_per_group, end_per_group,
     init_per_testcase, end_per_testcase, suite, all, groups].

%%% ---------------------------------------------------------------- helpers ---

%% Derived from the beams rather than from the sources. A moduledoc naming
%% another module reads as `wasm_exec:call/3' and would be counted as an edge by
%% anything that greps; xref sees calls and nothing else.
cycles() ->
    {ok, S} = xref:start(?MODULE),
    try
        {ok, _} = xref:add_directory(S, ebin(), [{warnings, false}]),
        {ok, Calls} = xref:q(S, "XC"),
        {ok, Mods} = xref:q(S, "AM"),
        ct:log("xref over ~s: ~p modules, ~p calls",
               [ebin(), length(Mods), length(Calls)]),
        %% An analysis that found nothing would report no cycles and look like
        %% a clean graph. Refuse to answer at all rather than answer wrongly.
        ?assert(length(Mods) >= 40),
        Known = sets:from_list(Mods),
        G = digraph:new(),
        try
            _ = [digraph:add_vertex(G, M) || M <- Mods],
            _ = [digraph:add_edge(G, A, B)
                 || {{A, _, _}, {B, _, _}} <- Calls,
                    A =/= B, sets:is_element(B, Known)],
            [C || C <- digraph_utils:strong_components(G), length(C) > 1]
        after
            digraph:delete(G)
        end
    after
        xref:stop(S)
    end.

modules() ->
    [list_to_atom(filename:basename(F, ".beam"))
     || F <- filelib:wildcard(filename:join(ebin(), "*.beam"))].

%% The first directory on the code path that really holds `wasm.beam'.
%%
%% Not `code:which/1': `cover_enabled' is set for this project, and a
%% cover-compiled module answers a bare `"wasm.beam"' with no directory in it,
%% so `dirname' gives `"."' and the analysis silently reads nothing. Not
%% `code:lib_dir/2' either, which is deprecated. Common Test also runs with its
%% own log directory as the working directory, so anything relative has to be
%% checked against the filesystem rather than assumed.
%%
%% Reading the beams on disk is right even when the loaded ones are
%% instrumented: the call graph under test is the module's own, not cover's.
ebin() ->
    [Dir | _] = [D || D <- code:get_path(),
                      filelib:is_regular(filename:join(D, "wasm.beam"))],
    Dir.
