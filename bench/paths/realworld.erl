-module(realworld).
-moduledoc """
Five embeddable programs of the kind people ship, run three ways.

Use this to see what a real library costs on this runtime, beside the
synthetic loop and QuickJS: a Markdown renderer (pulldown-cmark), a JSON query
(jaq), a hash (BLAKE3, scalar and with 128-bit SIMD) and a business plugin
(`test/fixtures/plugin/plugin.wasm`). Each runs interpreted, compiled on the
default memory, and compiled on a `native` memory.

Build the programs first; `scripts/build-realworld-fixtures.sh` says where
each comes from:

    scripts/build-realworld-fixtures.sh
    erlc -o bench/paths -pa _build/default/lib/wasm/ebin \\
        bench/paths/realworld.erl
    erl -noshell -pa _build/default/lib/*/ebin -pa bench/paths \\
        -run realworld main smoke

`smoke` runs each program once on each engine and checks its output against
what wasmtime gives for the same input. The other modes are the measurement
in `test/audit/raw/realworld/gates.md`, one fresh emulator each:

    profile PROGRAM OUT         the functions a run on the benchmark input
                                executes, tier off, or `all'
    build PROGRAM KIND FUNCS UNIT   `wasm:precompile/2' of them, timed
    run PROGRAM ENGINE UNIT     cold start, warm runs and memory, a unit
                                preloaded for the compiled engines
    python-setup DIR HOT        build CPython's unit and let a worker file
                                its image, into DIR
    python-run DIR              a fresh start to the first answer from DIR
""".

-export([main/1, programs/0, engines/0, run/3, input/1]).

-define(PY, "test/fixtures/lang/py_reactor.wasm").
-define(PY_LIB, "test/fixtures/lang/py_reactor_lib").
-define(PY_SOURCE, <<"import json\n\ndef main(c):\n    out = {}\n"
                     "    for it in c['items']:\n"
                     "        out.setdefault(it['k'], []).append(it['v'] * 2)\n"
                     "    s = json.dumps(out, sort_keys=True)\n"
                     "    return {'n': len(c['items']), 'keys': sorted(out),"
                     " 'len': len(s)}\n">>).

main(["profile", Prog, Out]) ->
    start(),
    {Path, Shape} = program(Prog),
    {ok, H} = wasm:load(fixture(Path)),
    {ok, _} = run(H, {Shape, input(Prog)}, #{}),
    {ok, Fs} = wasm_jit:executed_functions(H),
    ok = file:write_file(Out, case Fs of
                                  [] -> "all\n";
                                  _ -> [[integer_to_list(F), $\n] || F <- Fs]
                              end),
    io:format("profile ~s functions=~p~n",
              [Prog, case Fs of [] -> all; _ -> length(Fs) end]),
    init:stop();
main(["build", Prog, Kind, Funcs, Unit]) ->
    start(),
    {Path, _} = program(Prog),
    {ok, H} = wasm:load(fixture(Path)),
    Fs = case file:read_file(Funcs) of
             {ok, <<"all\n">>} -> all;
             {ok, B} -> [binary_to_integer(L)
                         || L <- binary:split(B, <<"\n">>,
                                              [global, trim_all])]
         end,
    {T, {ok, Bin, Info}} =
        timer:tc(wasm, precompile,
                 [H, #{functions => Fs, memory => list_to_atom(Kind)}]),
    ok = file:write_file(Unit, Bin),
    {ok, #{units := Us}} = wasm_unit_file:decode(Bin),
    io:format("build_us=~b bytes=~b units=~b info=~0p~n",
              [T, byte_size(Bin), length(Us), Info]),
    init:stop();
main(["run", Prog, Engine, Unit]) ->
    start(),
    {Path, Shape} = program(Prog),
    Opts = engine(Engine),
    In = {Shape, input(Prog)},
    ok = wasm_jit:reset_counts(),
    T0 = erlang:monotonic_time(microsecond),
    {ok, H} = wasm:load(fixture(Path)),
    Engine =:= "interp" orelse (ok = wasm:preload(Unit)),
    {ok, Out} = run(H, In, Opts),
    Cold = erlang:monotonic_time(microsecond) - T0,
    [{ok, Out} = run(H, In, Opts) || _ <- lists:seq(1, 5)],
    Warm = median([element(1, timer:tc(fun() -> {ok, Out} = run(H, In, Opts)
                                       end))
                   || _ <- lists:seq(1, 20)]),
    Counts = wasm_jit:counts(),
    %% A compiled engine runs the preloaded unit and compiles nothing.
    Engine =:= "interp"
        orelse (maps:get(entered, Counts) > 0
                andalso maps:get(compiled, Counts) =:= 0)
        orelse error({counts, Counts}),
    io:format("cold_us=~b warm_us=~b memory_bytes=~b out_bytes=~b "
              "entered=~b compiled=~b~n",
              [Cold, Warm, live(H, In, Opts), byte_size(Out),
               maps:get(entered, Counts), maps:get(compiled, Counts)]),
    init:stop();
main(["python-setup", Dir, Hot]) ->
    ok = application:set_env(wasm, snapshot_dir, images(Dir),
                             [{persistent, true}]),
    start(),
    {ok, H} = wasm:load_file(?PY),
    {ok, B} = file:read_file(Hot),
    Fs = [binary_to_integer(L)
          || L <- binary:split(B, <<"\n">>, [global, trim_all])],
    {ok, Unit, _} = wasm:precompile(H, #{functions => Fs}),
    ok = file:write_file(filename:join(Dir, "py.unit"), Unit),
    {ok, W} = python_worker(),
    {ok, _} = python_request(W),
    ok = wasm_script_worker:stop(W),
    io:format("setup unit_bytes=~b images=~p~n",
              [byte_size(Unit), filelib:wildcard(images(Dir) ++ "/**/*")]),
    init:stop();
main(["python-run", Dir]) ->
    ok = application:set_env(wasm, snapshot_dir, images(Dir),
                             [{persistent, true}]),
    T0 = erlang:monotonic_time(microsecond),
    start(),
    Stored = {wasm_snapshot_store, store, 3},
    {module, _} = code:ensure_loaded(wasm_snapshot_store),
    1 = erlang:trace_pattern(Stored, true, [call_count]),
    ok = wasm_jit:reset_counts(),
    ok = wasm:preload(filename:join(Dir, "py.unit")),
    {ok, W} = python_worker(),
    {ok, _} = python_request(W),
    Cold = erlang:monotonic_time(microsecond) - T0,
    Counts = wasm_jit:counts(),
    {call_count, Captures} = erlang:trace_info(Stored, call_count),
    %% The image came from the directory, and the request ran the unit.
    0 = Captures,
    true = maps:get(entered, Counts) > 0,
    0 = maps:get(compiled, Counts),
    [{ok, _} = python_request(W) || _ <- lists:seq(1, 20)],
    Req = median([element(1, timer:tc(fun() -> {ok, _} = python_request(W)
                                      end))
                  || _ <- lists:seq(1, 50)]),
    io:format("cold_us=~b request_us=~b captures=~b entered=~b "
              "compiled=~b~n",
              [Cold, Req, Captures, maps:get(entered, Counts),
               maps:get(compiled, Counts)]),
    init:stop();
main(["smoke"]) ->
    {ok, _} = application:ensure_all_started(wasm),
    logger:set_primary_config(level, error),
    Results = [smoke(P, E) || P <- programs(), E <- engines()],
    [io:format("~-12s ~-8s ~s~n", [Name, Engine, Verdict])
     || {Name, Engine, Verdict} <- Results],
    Bad = [R || {_, _, V} = R <- Results, V =/= "ok"],
    init:stop(case Bad of [] -> 0; _ -> 1 end).

%% Each program: its file under `test/fixtures', how it is called, an input,
%% and the output wasmtime gives for that input.
programs() ->
    [{markdown, ["realworld", "markdown.wasm"], {command, [~"md"]},
      <<"# Title\n\nSome *emphasis* and a [link](http://x).\n">>,
      <<"<h1>Title</h1>\n<p>Some <em>emphasis</em> and a "
        "<a href=\"http://x\">link</a>.</p>\n">>},
     {jaq, ["realworld", "jaq.wasm"],
      {command, [~"jaq", ~"-c", ~"-M", ~"[.items[] | select(.p > 3) | .n]"]},
      <<"{\"items\":[{\"n\":\"a\",\"p\":3},{\"n\":\"b\",\"p\":5}]}">>,
      <<"[\"b\"]\n">>},
     {blake3, ["realworld", "blake3.wasm"], {command, [~"b3"]}, <<"abc">>,
      <<"6437b3ac38465133ffb63b75273a8db548c558465d79db03fd359c6cd5bd9d85\n">>},
     {blake3_simd, ["realworld", "blake3-simd.wasm"], {command, [~"b3"]},
      <<"abc">>,
      <<"6437b3ac38465133ffb63b75273a8db548c558465d79db03fd359c6cd5bd9d85\n">>},
     {plugin, ["plugin", "plugin.wasm"], plugin, <<"  User@Example.COM  ">>,
      <<"user@example.com">>}].

%% Interpreted; compiled, on the default memory; compiled, on a `native' one.
engines() ->
    [{interp, #{}},
     {compiled, #{compile => true, compile_after => 1, compile_sync => true}},
     {native, #{compile => true, compile_after => 1, compile_sync => true,
                memory_opts => #{0 => #{kind => native}}}}].

start() ->
    {ok, _} = application:ensure_all_started(wasm),
    logger:set_primary_config(level, error).

program(Prog) ->
    hd([{Path, Shape} || {Name, Path, Shape, _, _} <- programs(),
                         atom_to_list(Name) =:= Prog]).

%% The compiled engines run only what is preloaded: a threshold no run
%% reaches keeps the tier from compiling anything of its own.
engine("interp") -> #{};
engine("compiled") -> #{compile => true, compile_after => 1_000_000_000};
engine("native") -> #{compile => true, compile_after => 1_000_000_000,
                      memory_opts => #{0 => #{kind => native}}}.

-doc """
The benchmark input of each program: 20 KiB of Markdown, 100 KiB of JSON,
1 MiB of bytes to hash, and one record for the plugin. Built the same way
every time.
""".
-spec input(string()) -> binary().
input("markdown") ->
    Block = <<"## Section\n\nA paragraph with *emphasis*, **strong** text, "
              "`code` and a [link](http://example.com/page).\n\n"
              "- one item\n- another, with _more_ words\n\n"
              "```\nfn main() {}\n```\n\n> A quote.\n\n">>,
    binary:part(binary:copy(Block, 20480 div byte_size(Block) + 1), 0, 20480);
input("jaq") ->
    Items = [io_lib:format("{\"n\":\"item~b\",\"p\":~b,\"tags\":"
                           "[\"a\",\"b\"]}", [I, I rem 100])
             || I <- lists:seq(1, 2300)],
    iolist_to_binary(["{\"items\":[", lists:join(",", Items), "]}"]);
input(P) when P =:= "blake3"; P =:= "blake3_simd" ->
    << <<(I band 255)>> || I <- lists:seq(1, 1048576) >>;
input("plugin") ->
    <<"  User@Example.COM  ">>.

median(L) -> lists:nth((length(L) + 1) div 2, lists:sort(L)).

%% What one more live instance adds to the node, in bytes of the emulator's
%% resident size: twenty held at once, each having run once. Resident, and
%% not `erlang:memory/0', because a `native' memory is the memory library's
%% and the emulator's allocators never see it.
live(H, {Shape, Input}, Opts) ->
    erlang:garbage_collect(),
    Before = rss(),
    Is = [hold(H, Shape, Input, Opts) || _ <- lists:seq(1, 20)],
    erlang:garbage_collect(),
    After = rss(),
    [ok = wasm:destroy(I) || I <- Is],
    (After - Before) div 20.

rss() ->
    Kb = os:cmd("ps -o rss= -p " ++ os:getpid()),
    list_to_integer(string:trim(Kb)) * 1024.

hold(H, {command, Args}, Input, Opts) ->
    Cfg = #{args => Args, env => #{}, stdin => Input,
            stdout => fun(_) -> ok end, stderr => fun(_) -> ok end},
    {ok, I} = wasm:instantiate(H, wasi_preview1:imports(Cfg), Opts),
    {ok, _} = wasm:call(I, ~"_start", []),
    I;
hold(H, plugin, Input, Opts) ->
    {ok, I} = wasm:instantiate(H, wasi_preview1:imports(#{}), Opts),
    {ok, [Buf]} = wasm:call(I, ~"buffer", []),
    ok = wasm:write_memory(I, Buf, Input),
    {ok, [_]} = wasm:call(I, ~"normalise", [byte_size(Input)]),
    I.

%% Where the release keeps its images: absolute and without `..', which the
%% store refuses.
images(Dir) ->
    Parts = filename:split(filename:absname(filename:join(Dir, "images"))),
    filename:join(lists:reverse(lists:foldl(fun up/2, [], Parts))).

up(".", Acc) -> Acc;
up("..", [_ | Acc]) -> Acc;
up(Part, Acc) -> [Part | Acc].

%% CPython as `raw/inferred-profiles/cpython-mark/timed.escript' runs it.
python_worker() ->
    Limits = (wasm_python:limits())#{compile => true,
                                      compile_after => 1_000_000_000,
                                      fuel => infinity,
                                      max_heap_words => 32 * 1024 * 1024},
    wasm_script_worker:start_link(
      wasm_python, #{path => ?PY, lib => ?PY_LIB,
                     capture_timeout => 600000,
                     capture_min_heap_words => 2000000,
                     limits => Limits}).

python_request(W) ->
    Items = [#{~"k" => integer_to_binary(I rem 7), ~"v" => I}
             || I <- lists:seq(1, 200)],
    case wasm_script_worker:run(W, #{source => ?PY_SOURCE,
                                     context => #{~"items" => Items}}) of
        {ok, #{result := R}} -> {ok, R};
        Other -> Other
    end.

smoke({Name, Path, Shape, Input, Want}, {Engine, Opts}) ->
    Verdict =
        case Engine =:= native andalso not wasm_mem_nif:available() of
            true -> "skipped: no memory library";
            false ->
                {ok, M} = wasm:compile(fixture(Path)),
                %% Twice: the first call compiles, the second runs compiled.
                _ = run(M, {Shape, Input}, Opts),
                case run(M, {Shape, Input}, Opts) of
                    {ok, Want} -> "ok";
                    Other -> lists:flatten(io_lib:format("~p", [Other]))
                end
        end,
    {atom_to_list(Name), atom_to_list(Engine), Verdict}.

-doc "Run one program once in a fresh instance; `{ok, Output}` or why not.".
-spec run(term(), {term(), binary()}, map()) -> {ok, binary()} | term().
run(M, {{command, Args}, Input}, Opts) ->
    Self = self(),
    Ref = make_ref(),
    Cfg = #{args => Args, env => #{}, stdin => Input,
            stdout => fun(D) -> Self ! {Ref, D} end,
            stderr => fun(_) -> ok end},
    {ok, I} = wasm:instantiate(M, wasi_preview1:imports(Cfg), Opts),
    R = wasm:call(I, ~"_start", []),
    ok = wasm:destroy(I),
    case R of
        {ok, _} -> {ok, iolist_to_binary(drain(Ref))};
        Error -> Error
    end;
run(M, {plugin, Input}, Opts) ->
    {ok, I} = wasm:instantiate(M, wasi_preview1:imports(#{}), Opts),
    {ok, [Buf]} = wasm:call(I, ~"buffer", []),
    ok = wasm:write_memory(I, Buf, Input),
    R = case wasm:call(I, ~"normalise", [byte_size(Input)]) of
            {ok, [N]} when N >= 0 -> wasm:read_memory(I, Buf, N);
            Other -> Other
        end,
    ok = wasm:destroy(I),
    R.

drain(Ref) ->
    receive {Ref, D} -> [D | drain(Ref)] after 0 -> [] end.

fixture(Parts) ->
    {ok, B} = file:read_file(filename:join(["test", "fixtures" | Parts])),
    B.
