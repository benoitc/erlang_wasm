-module(wasm_cm_reference_SUITE).
-moduledoc """
The Component Model's own reference tests, `test/` of the pinned
`component-model` checkout (`scripts/fetch-suites.sh`), run against
`wasm_component` by `wasm_component_wast`.

Each script is a `.wast` file. `init_per_suite/1` turns every one into the
JSON command list and binaries that `wasm-tools json-from-wast` makes, in the
suite's private directory, so the suite needs `wasm-tools` as well as the
checkout. Without either it skips, and with `WASM_REQUIRE_CM_SUITE` set it
fails instead, as on CI's job that has `wasm-tools`.

Upstream lists in `test/nyi.txt` the scripts that run ahead of every
implementation; they are left out, and so are the scripts `out_of_scope/0`
names. One case runs each directory of scripts.

`baseline/0` names every command known to fail, by script and line, with
its cause, one of `causes/0`. A directory fails when a command outside the
baseline fails, when one in it passes, and when one fails for another cause,
so the baseline is lowered as the runtime is fixed and never hides a
regression. A failing case logs the entries that would match, in the shape
of `baseline/0`, and writes them to `baseline-Dir.txt` in the suite's private
directory.
""".

-include_lib("common_test/include/ct.hrl").
-include_lib("stdlib/include/assert.hrl").

-export([all/0, init_per_suite/1, end_per_suite/1]).
-export([async/1, binary/1, linking/1, resources/1, validation/1, values/1,
         baseline_names_real_scripts/1, causes_are_described/1]).

all() ->
    [async, binary, linking, resources, validation, values,
     baseline_names_real_scripts, causes_are_described].

%%% ------------------------------------------------------------- setup ---

init_per_suite(Config) ->
    Dir = suite_dir(),
    Tools = os:find_executable("wasm-tools"),
    case {filelib:is_dir(filename:join(Dir, "test")), Tools} of
        {true, Path} when is_list(Path) ->
            {ok, _} = application:ensure_all_started(wasm),
            Out = filename:join(?config(priv_dir, Config), "scripts"),
            Converted = [{S, convert(Path, Dir, S, Out)} || S <- scripts(Dir)],
            [{scripts, Converted} | Config];
        {false, _} ->
            missing(Config, "no component-model checkout: run "
                            "scripts/fetch-suites.sh");
        {true, false} ->
            missing(Config, "wasm-tools is not on the path")
    end.

missing(_Config, Why) ->
    case os:getenv("WASM_REQUIRE_CM_SUITE", "") of
        V when V =:= ""; V =:= "0" -> {skip, Why};
        _ -> {fail, Why}
    end.

end_per_suite(_Config) -> ok.

%% Where the checkout is, found as the other suites' are: by
%% `WASM_CM_TESTSUITE', else by walking up from the working directory, which
%% Common Test sets to its log directory.
suite_dir() ->
    case os:getenv("WASM_CM_TESTSUITE") of
        false -> find_up(filename:absname("."), 8);
        Dir -> Dir
    end.

find_up(_Dir, 0) -> "component-model";
find_up(Dir, N) ->
    Candidate = filename:join(Dir, "component-model"),
    case filelib:is_dir(Candidate) of
        true -> Candidate;
        false ->
            case filename:dirname(Dir) of
                Dir -> "component-model";
                Parent -> find_up(Parent, N - 1)
            end
    end.

%% Every script of the checkout, as `Dir/Name', but the ones upstream marks
%% not yet implemented and the ones out of scope here.
scripts(Dir) ->
    Test = filename:join(Dir, "test"),
    {ok, Nyi} = file:read_file(filename:join(Test, "nyi.txt")),
    Skipped = [script_name(L) || L <- string:split(Nyi, "\n", all),
                                 string:prefix(L, "./") =/= nomatch],
    All = [filename:rootname(F)
           || F <- filelib:wildcard("*/*.wast", Test)],
    lists:sort((All -- Skipped) -- maps:keys(out_of_scope())).

script_name(Line) ->
    filename:rootname(binary_to_list(string:prefix(string:trim(Line), "./"))).

%% Scripts left out, each with why.
out_of_scope() ->
    #{"validation/version-suffix" =>
          "the version-suffix name attribute is gated, and wasm-tools "
          "1.256.0 cannot read the script"}.

convert(Tools, Dir, Script, Out) ->
    Dest = filename:join(Out, Script),
    ok = filelib:ensure_path(Dest),
    Json = filename:join(Dest, filename:basename(Script) ++ ".json"),
    Port = open_port({spawn_executable, Tools},
                     [{args, ["json-from-wast",
                              filename:join([Dir, "test", Script ++ ".wast"]),
                              "-o", Json, "--wasm-dir", Dest]},
                      exit_status, stderr_to_stdout, binary]),
    case drain(Port, <<>>) of
        {0, _} -> {ok, Json};
        {Status, Text} -> {error, {Status, Text}}
    end.

drain(Port, Acc) ->
    receive
        {Port, {data, D}} -> drain(Port, <<Acc/binary, D/binary>>);
        {Port, {exit_status, S}} -> {S, Acc}
    end.

%%% ------------------------------------------------------------- cases ---

async(Config) -> directory("async", Config).
binary(Config) -> directory("binary", Config).
linking(Config) -> directory("linking", Config).
resources(Config) -> directory("resources", Config).
validation(Config) -> directory("validation", Config).
values(Config) -> directory("values", Config).

directory(Dir, Config) ->
    Scripts = [{S, C} || {S, C} <- ?config(scripts, Config),
                         filename:dirname(S) =:= Dir],
    Results = [{S, run(C)} || {S, C} <- Scripts],
    Pass = lists:sum([P || {_, #{pass := P}} <- Results]),
    Fail = lists:sum([length(Fs) || {_, #{failures := Fs}} <- Results]),
    ct:log("~s: ~p scripts, ~p commands pass, ~p fail",
           [Dir, length(Scripts), Pass, Fail]),
    Actual = maps:from_list(
               [{S, by_cause(Fs)} || {S, #{failures := Fs}} <- Results,
                                     Fs =/= []]),
    Expected = maps:with([S || {S, _} <- Scripts], baseline()),
    case Actual =:= Expected of
        true ->
            ok;
        false ->
            [ct:log("~s line ~p: ~p", [S, L, Why])
             || {S, #{failures := Fs}} <- Results, {L, _, Why} <- Fs],
            Table = format_baseline(Actual),
            ok = file:write_file(
                   filename:join(?config(priv_dir, Config),
                                 "baseline-" ++ Dir ++ ".txt"),
                   Table),
            ct:log("The baseline that would match:~n~s", [Table]),
            ct:fail({baseline_differs, diff(Expected, Actual)})
    end.

run({ok, Json}) ->
    wasm_component_wast:run(Json, #{timeout => 10000});
run({error, Why}) ->
    #{pass => 0, failures => [{0, <<"convert">>, {wasm_tools, Why}}]}.

by_cause(Failures) ->
    Grouped = lists:foldl(
                fun({L, T, Why}, M) ->
                        maps:update_with(cause(T, Why), fun(Ls) -> [L | Ls] end,
                                         [L], M)
                end, #{}, Failures),
    lists:sort([{C, lists:sort(Ls)} || {C, Ls} <- maps:to_list(Grouped)]).

%% What changed, per script: lines failing that the baseline does not list
%% for that cause, and lines it lists that now pass or fail otherwise.
diff(Expected, Actual) ->
    Scripts = lists:usort(maps:keys(Expected) ++ maps:keys(Actual)),
    [{S, #{failing => pairs(maps:get(S, Actual, [])) --
                          pairs(maps:get(S, Expected, [])),
           listed => pairs(maps:get(S, Expected, [])) --
                         pairs(maps:get(S, Actual, []))}}
     || S <- Scripts,
        maps:get(S, Actual, []) =/= maps:get(S, Expected, [])].

pairs(ByCause) -> [{L, C} || {C, Ls} <- ByCause, L <- Ls].

%% A baseline entry for a script the checkout does not run would never fail.
baseline_names_real_scripts(Config) ->
    Run = [S || {S, _} <- ?config(scripts, Config)],
    ?assertEqual([], maps:keys(baseline()) -- Run),
    ?assertEqual([], [S || S <- maps:keys(out_of_scope()),
                           not filelib:is_file(
                                 filename:join([suite_dir(), "test",
                                                S ++ ".wast"]))]).

causes_are_described(_Config) ->
    Used = lists:usort([C || ByCause <- maps:values(baseline()),
                             {C, _} <- ByCause]),
    ?assertEqual([], Used -- maps:keys(causes())).

%%% ------------------------------------------------------------ causes ---

%% Why a command fails, as the baseline names it.
causes() ->
    #{no_validator =>
          "an invalid or malformed component is accepted: this runtime "
          "has no full component validator",
      refused_unsupported =>
          "an invalid or malformed component is refused, but because it "
          "uses something this runtime does not support, not because it "
          "is invalid",
      refused_by_crash =>
          "an invalid or malformed component makes the decoder or the "
          "linker crash; the crash is caught and answered as an internal "
          "error",
      type_import =>
          "a component imports or exports a type, which the linker does "
          "not support",
      module_import =>
          "a component imports a component or a core module, which the "
          "linker does not support",
      alias_form =>
          "a component uses an alias form the linker does not support, "
          "such as an outer alias",
      unsupported_form =>
          "a component uses a canonical built-in or a section form the "
          "linker does not support",
      sibling_import =>
          "a nested component imports what a sibling exports, and the "
          "linker leaves the import unresolved",
      async_import =>
          "a nested component imports an async function, and the linker "
          "does not register it",
      link_crash =>
          "the linker crashes while it instantiates the component",
      no_entry_core =>
          "the component has no core module of its own at the top, which "
          "the linker cannot instantiate",
      missing_export =>
          "an export the component re-exports from a nested instance is "
          "missing, or described without its type",
      guest_check =>
          "the guest checks what a built-in answered and traps on what it "
          "got: the built-in answers another value than the specification "
          "gives",
      call_failed =>
          "the call fails with an error the script does not expect",
      no_trap =>
          "a call the specification says traps returns a value",
      wrong_value =>
          "a call returns another value than the script expects",
      after_failed_instance =>
          "the command uses an instance that failed to instantiate",
      hangs =>
          "the call does not finish within the runner's timeout",
      after_hang =>
          "the command never ran: the script's process was stopped after "
          "a call that hung"}.

cause(T, Why) when T =:= <<"assert_invalid">>; T =:= <<"assert_malformed">> ->
    case Why of
        accepted -> no_validator;
        {not_shown_invalid, _, E} ->
            case link_cause(E) of
                crash -> refused_by_crash;
                _ -> refused_unsupported
            end
    end;
cause(_, not_run) -> after_hang;
cause(_, timeout) -> hangs;
cause(_, {no_definition, _}) -> after_failed_instance;
cause(_, {instantiate, E}) -> instantiate_cause(E);
cause(_, {prepare, E}) -> instantiate_cause(E);
cause(_, {assert_uninstantiable, E}) -> instantiate_cause(E);
cause(_, {no_result_type, _}) -> missing_export;
cause(_, {assert_return, {error, E}}) -> call_cause(E);
cause(_, {assert_trap, _, {error, E}}) -> call_cause(E);
cause(_, {action, {error, E}}) -> call_cause(E);
cause(_, {assert_trap, _, _}) -> no_trap;
cause(_, {assert_return, _, _}) -> wrong_value.

instantiate_cause(E) ->
    case link_cause(E) of
        crash -> link_crash;
        Cause -> Cause
    end.

%% The innermost reason a component did not instantiate.
link_cause({error, E}) -> link_cause(E);
link_cause(#{kind := nested_component_failed, ctx := #{error := E}}) ->
    link_cause(E);
link_cause(#{kind := unsupported_externdesc, ctx := #{tag := 3}}) ->
    type_import;
link_cause(#{kind := unsupported_externdesc}) -> module_import;
link_cause(#{kind := unsupported_component_import}) -> module_import;
link_cause(#{kind := unsupported_alias}) -> alias_form;
link_cause(#{kind := internal}) -> crash;
link_cause(#{kind := K}) ->
    case atom_to_binary(K) of
        <<"unsupported_", _/binary>> -> unsupported_form;
        _ -> call_failed
    end;
link_cause({unresolved_import, _}) -> sibling_import;
link_cause({async_import_not_registered, _}) -> async_import;
link_cause({link_crashed, _}) -> crash;
link_cause(no_entry_core) -> no_entry_core;
link_cause(_) -> call_failed.

call_cause(no_instance) -> after_failed_instance;
call_cause({no_instance, _}) -> after_failed_instance;
call_cause({no_export, _}) -> missing_export;
call_cause(#{kind := K}) when K =:= unknown_export; K =:= unresolved_export ->
    missing_export;
call_cause(#{kind := unreachable}) -> guest_check;
call_cause(_) -> call_failed.

%% The entries `baseline/0' would hold, as Erlang source.
format_baseline(Actual) ->
    Entries = [entry(S, ByCause)
               || {S, ByCause} <- lists:sort(maps:to_list(Actual))],
    iolist_to_binary(["baseline() ->\n    #{",
                      lists:join(",\n      ", Entries), "}.\n"]).

entry(S, ByCause) ->
    Causes = [cause_entry(C, Ls) || {C, Ls} <- ByCause],
    [$", S, "\" =>\n          [", lists:join(",\n           ", Causes), "]"].

%% `{Cause, [Line, ...]}' on one line when it fits in 80 columns, else with
%% the lines wrapped under the cause.
cause_entry(C, Ls) ->
    Words = [integer_to_list(L) || L <- Ls],
    Flat = lists:flatten(["{", atom_to_list(C), ", [",
                          lists:join(", ", Words), "]}"]),
    case length(Flat) =< 66 of
        true -> Flat;
        false -> ["{", atom_to_list(C), ",\n", wrapped(Words), "}"]
    end.

wrapped(Words) ->
    Indent = "            ",
    {Rows, Last} =
        lists:foldl(
          fun(W, {Rows0, ""}) -> {Rows0, W};
             (W, {Rows0, Row}) ->
                  case length(Row) + length(W) + 2 > 66 of
                      true -> {[Row | Rows0], W};
                      false -> {Rows0, Row ++ ", " ++ W}
                  end
          end, {[], ""}, Words),
    [Indent, "[",
     lists:join([",\n", Indent, " "], lists:reverse([Last | Rows])), "]"].

%%% ---------------------------------------------------------- baseline ---

baseline() ->
    #{"async/async-calls-sync" =>
          [{after_failed_instance, [250, 251]},
           {async_import, [12]}],
      "async/builtin-trap-poisons-instance" =>
          [{no_trap, [38, 39]}],
      "async/cancel-and-exclusive-lock" =>
          [{call_failed, [196]}],
      "async/cancel-delivery" =>
          [{after_failed_instance, [515]},
           {call_failed, [375]},
           {link_crash, [382]}],
      "async/cancel-resumed-callback-switch" =>
          [{after_failed_instance, [151, 331]},
           {link_crash, [10, 155]}],
      "async/cancel-stream" =>
          [{after_failed_instance, [222]},
           {guest_check, [385, 387, 389, 391, 393, 395]},
           {sibling_import, [7]}],
      "async/cancel-subtask" =>
          [{after_failed_instance, [205, 261]},
           {async_import, [8]},
           {link_crash, [210]}],
      "async/cancel-targeted-resume" =>
          [{after_failed_instance, [97, 281, 460, 607, 699]},
           {link_crash, [11, 106, 285, 465, 613]}],
      "async/closed-stream" =>
          [{after_failed_instance, [102]},
           {sibling_import, [101]}],
      "async/cross-abi-calls" =>
          [{after_failed_instance,
            [473, 475, 477, 479, 481, 483, 485, 487, 489, 491, 493, 495, 497,
             499, 501, 503, 505, 507, 509, 511, 513, 515, 517, 519]},
           {async_import,
            [472, 474, 476, 478, 480, 482, 484, 486, 488, 490, 492, 494, 496,
             498, 500, 502, 504, 506, 508, 510, 512, 514, 516, 518]}],
      "async/cross-task-future" =>
          [{after_failed_instance, [103]},
           {sibling_import, [2]}],
      "async/dont-block-start" =>
          [{call_failed, [25]}],
      "async/drop-cross-task-borrow" =>
          [{after_failed_instance, [305, 307, 309]},
           {sibling_import, [304, 306, 308]}],
      "async/drop-stream" =>
          [{after_failed_instance, [158, 160]},
           {sibling_import, [157, 159]}],
      "async/drop-subtask" =>
          [{after_failed_instance, [139, 140]},
           {sibling_import, [5]}],
      "async/drop-waitable-set" =>
          [{after_failed_instance, [84]},
           {sibling_import, [5]}],
      "async/dtor-context-is-zero" =>
          [{after_failed_instance, [53, 158]},
           {link_crash, [6]},
           {type_import, [57]}],
      "async/during-sync-call-blocking-ops" =>
          [{after_failed_instance,
            [239, 240, 241, 242, 243, 244, 245, 246, 247]},
           {link_crash, [6]}],
      "async/during-sync-call-exclusive-resume" =>
          [{after_failed_instance, [171]},
           {call_failed, [60]},
           {sibling_import, [109]}],
      "async/during-sync-call-may-block-if-other-ready-threads" =>
          [{after_failed_instance, [111, 112, 115]},
           {call_failed, [207]},
           {sibling_import, [110, 114]}],
      "async/during-sync-call-no-sibling-resume" =>
          [{after_failed_instance, [155, 156, 221]},
           {sibling_import, [16, 162]}],
      "async/during-sync-scheduling-candidates" =>
          [{after_hang,
            [133, 134, 135, 144, 234, 235, 236, 237, 245, 303, 304, 305, 307,
             308, 309, 315, 403, 404, 405, 407, 408, 409, 414, 482, 483, 484]},
           {hangs, [132]}],
      "async/empty-wait" =>
          [{after_failed_instance, [199]},
           {sibling_import, [6]}],
      "async/future-completion-order" =>
          [{guest_check, [119]}],
      "async/futures-must-write" =>
          [{after_failed_instance, [117, 118]},
           {guest_check, [249, 253, 257]},
           {sibling_import, [5]}],
      "async/idle-drop" =>
          [{after_failed_instance, [550, 552, 554, 556, 558]},
           {call_failed, [538]},
           {guest_check, [536, 540, 542, 544, 546, 564]},
           {sibling_import, [549, 551, 553, 555, 557]}],
      "async/partial-stream-copies" =>
          [{guest_check, [238, 366, 368, 370]}],
      "async/passing-resources" =>
          [{after_failed_instance, [175, 176]},
           {sibling_import, [7]}],
      "async/reentrance" =>
          [{after_failed_instance,
            [42, 60, 151, 198, 237, 346, 429, 521, 864]},
           {call_failed, [99]},
           {link_crash, [4, 45, 103, 154, 202, 242, 352, 441, 790]},
           {missing_export, [658, 786]}],
      "async/same-component-stream-future" =>
          [{guest_check, [288, 290]}],
      "async/switch-to-ready-callback" =>
          [{after_failed_instance, [355, 357, 359, 361, 363, 365, 367, 369]},
           {sibling_import, [354, 356, 358, 360, 362, 364, 366, 368]}],
      "async/sync-barges-in" =>
          [{after_failed_instance, [323]},
           {sibling_import, [322]}],
      "async/sync-streams" =>
          [{call_failed, [208]}],
      "async/trap-if-block-and-sync" =>
          [{after_failed_instance,
            [316, 318, 320, 322, 324, 326, 328, 330, 332, 334, 336, 338, 340,
             342, 344, 346, 348, 350, 352, 354, 356, 358, 360]},
           {sibling_import,
            [315, 317, 319, 321, 323, 325, 327, 329, 331, 333, 335, 337, 339,
             341, 343, 345, 347, 349, 351, 353, 355, 357, 359, 361]}],
      "async/trap-if-done" =>
          [{after_failed_instance,
            [495, 497, 499, 501, 503, 505, 507, 509, 511, 513, 515, 517, 519,
             521, 523]},
           {sibling_import,
            [494, 496, 498, 500, 502, 504, 506, 508, 510, 512, 514, 516, 518,
             520, 522]}],
      "async/trap-if-sync-and-waitable-set" =>
          [{after_failed_instance,
            [301, 303, 305, 307, 309, 311, 313, 315, 317, 319, 321, 323, 325,
             327]},
           {sibling_import,
            [300, 302, 304, 306, 308, 310, 312, 314, 316, 318, 320, 322, 324,
             326]}],
      "async/trap-if-transfer-in-waitable-set" =>
          [{no_trap, [49, 51]}],
      "async/validate-no-async-abi-for-sync-type" =>
          [{no_validator, [2, 23]}],
      "async/validate-no-stream-char" =>
          [{no_validator, [4]}],
      "async/validate-task-return" =>
          [{no_validator, [4, 9]}],
      "async/zero-length" =>
          [{call_failed, [223]},
           {guest_check,
            [511, 515, 517, 519, 523, 525, 527, 529, 531, 533, 605, 607, 609]},
           {no_trap, [611, 615]}],
      "binary/binary" =>
          [{no_validator,
            [45, 53, 64, 71, 159, 168, 434, 462, 474, 484, 496, 508, 521, 597,
             606, 615, 625, 638, 647, 656, 665, 674, 683, 725, 734, 744, 767,
             777, 856, 866, 878, 916, 926, 936, 957, 967, 1160, 1178, 1187,
             1198, 1220, 1242, 1251, 1260, 1269, 1278, 1287, 1457, 1469, 1483,
             1562, 1595, 1646, 1654]},
           {refused_by_crash, [281, 1399, 1447]},
           {refused_unsupported,
            [270, 337, 422, 443, 452, 1122, 1131, 1141, 1150, 1388, 1413, 1424,
             1435]}],
      "linking/link-time-virtualization" =>
          [{missing_export, [93, 94, 95, 96, 97, 98, 99]}],
      "linking/shared-everything-dynamic-linking" =>
          [{missing_export, [138, 139, 140, 142, 143, 144, 145, 146, 147]}],
      "linking/tags" =>
          [{after_failed_instance, [31, 32, 60, 89, 133, 134]},
           {link_crash, [7, 36, 64, 93]},
           {refused_by_crash, [138, 146]}],
      "linking/unit" =>
          [{after_failed_instance,
            [495, 496, 497, 525, 582, 608, 609, 610, 611, 646, 647, 648, 725,
             726, 727, 728, 729, 730, 788, 789, 790, 791, 792, 793, 864, 865,
             866, 867, 931, 932, 933, 934, 995, 996, 997, 998, 1094, 1095, 1096,
             1097, 1161, 1162, 1163, 1164, 1165, 1166, 1167, 1168, 1223, 1224,
             1261, 1308, 1309, 1310, 1311, 1406, 1407, 1408, 1409, 1410, 1411,
             1460, 1461, 1529, 1530, 1725, 1726, 1727, 1914, 1915, 1945, 1946,
             1947, 2112, 2113, 2114]},
           {alias_form, [1418, 1468]},
           {call_failed, [549, 1823, 1824, 1825, 1841]},
           {link_crash, [556, 1230]},
           {missing_export,
            [1187, 1188, 1350, 1351, 1352, 1353, 1354, 1355, 1559, 1560, 1561,
             1562, 1563, 1564, 1588, 1589, 1590, 1608, 1656, 1781, 1782, 2069,
             2070]},
           {module_import, [588, 1192, 1267, 1362, 2076]},
           {sibling_import,
            [469, 501, 616, 655, 736, 800, 873, 940, 1030, 1693, 1887, 1920]},
           {type_import, [1103]},
           {wrong_value, [21, 22, 45, 73, 443, 550]}],
      "resources/borrows" =>
          [{after_failed_instance, [159, 162]},
           {sibling_import, [158, 161]}],
      "resources/handle-table" =>
          [{after_failed_instance,
            [106, 201, 203, 205, 207, 209, 211, 213, 260, 261]},
           {guest_check, [49]},
           {link_crash, [200, 202, 204, 206, 208, 210, 212]},
           {no_trap, [293, 322, 324]},
           {sibling_import, [53, 217]}],
      "resources/multiple-resources" =>
          [{after_failed_instance, [170]},
           {sibling_import, [4]}],
      "validation/abi" =>
          [{no_validator,
            [5, 12, 39, 49, 56, 63, 73, 84, 99, 134, 140, 146, 155, 165, 180,
             201, 215, 232, 268]}],
      "validation/annotated-names" =>
          [{no_validator,
            [18, 22, 26, 57, 61, 65, 69, 73, 77, 81, 85, 89, 105, 109, 113, 117,
             121, 125, 129, 154, 171, 177]},
           {refused_unsupported, [30, 35, 40, 45, 93, 144, 194, 199]}],
      "validation/attributes" =>
          [{no_validator,
            [99, 102, 107, 113, 119, 125, 131, 137, 158, 161, 164, 167, 185,
             189, 193, 227, 236]}],
      "validation/core-modules" =>
          [{module_import, [7]},
           {no_validator, [37, 44, 52, 63, 73, 103, 111]},
           {refused_unsupported, [87, 95]}],
      "validation/defined-types" =>
          [{no_validator,
            [32, 35, 38, 41, 44, 50, 53, 56, 59, 62, 65, 71, 74, 77, 80, 86, 89,
             92, 95, 98, 111, 122, 127, 132, 140, 143, 146, 149, 152, 155, 162,
             165, 171, 174, 180, 185, 193, 199, 205, 215, 220, 226, 240, 246]},
           {refused_unsupported, [235]}],
      "validation/extern-names" =>
          [{no_validator, [19, 27, 30, 33, 36, 39, 42, 45, 48, 54, 57]}],
      "validation/external-visibility" =>
          [{no_validator,
            [20, 29, 39, 46, 62, 71, 91, 112, 131, 150, 168, 185, 196, 209, 232,
             239, 246, 253, 260, 267, 276, 283, 290, 297, 313, 329, 338, 347,
             354, 369, 378, 385, 395, 433, 444, 459, 490, 498, 588, 596]},
           {type_import, [5]}],
      "validation/instantiation" =>
          [{no_entry_core, [281, 332, 342]},
           {no_validator,
            [15, 24, 33, 42, 52, 62, 71, 80, 89, 98, 107, 116, 125, 134, 143,
             152, 161, 170, 179, 188, 197, 206, 224, 231, 238, 245, 252, 270,
             314, 322, 357, 365, 373, 382, 390, 398, 406, 414, 422, 430, 438,
             455, 484, 501, 510, 522, 530, 542, 560, 564, 568, 572, 576, 580,
             584, 588, 594, 600, 606, 612, 620, 627, 632, 638]},
           {refused_by_crash, [547]},
           {refused_unsupported, [298, 306, 449, 491, 552, 645, 654, 660]}],
      "validation/map" =>
          [{no_validator, [34, 37, 40, 43, 48, 53, 58, 62, 66, 71, 77]},
           {refused_unsupported, [82]}],
      "validation/max-value-size" =>
          [{no_validator, [26, 32, 38, 44, 49, 58, 64]}],
      "validation/outer-alias" =>
          [{alias_form, [7]},
           {no_validator,
            [40, 47, 55, 63, 70, 83, 91, 172, 181, 188, 195, 204, 211, 218, 225,
             229, 254, 258]},
           {refused_unsupported, [238, 242, 246, 250]}],
      "validation/resources" =>
          [{module_import, [836]},
           {no_validator,
            [462, 660, 678, 683, 688, 694, 702, 708, 714, 720, 730, 736, 751,
             759, 766, 772, 778, 784, 804]},
           {refused_by_crash, [372, 388]},
           {refused_unsupported,
            [7, 29, 73, 92, 103, 168, 181, 201, 212, 223, 242, 261, 281, 302,
             418, 435, 480, 495, 509, 546, 578, 652, 669, 791, 797]},
           {type_import, [271, 292, 313, 427, 531, 564, 607, 623, 824]}],
      "values/concat" =>
          [{after_failed_instance,
            [723, 729, 732, 741, 748, 755, 762, 770, 788]},
           {sibling_import, [463]},
           {wrong_value, [356]}],
      "values/numerics" =>
          [{after_failed_instance, [302]},
           {call_failed, [65]},
           {sibling_import, [202]}],
      "values/realloc" =>
          [{call_failed, [40, 109, 124]},
           {no_trap, [111]}],
      "values/strings" =>
          [{call_failed, [69, 135]}],
      "values/transcode" =>
          [{call_failed, [113, 319, 534]},
           {missing_export, [201, 432]}],
      "values/variants" =>
          [{after_failed_instance, [73, 75, 77, 79, 183, 184, 185, 186]},
           {sibling_import, [72, 74, 76, 78, 83]}]
}.
