#!/usr/bin/env python3
"""A global nothing else can see, written in place: base against change.

The change holds a mutable i32 or i64 global that no import or export can
observe (a Rust or C guest's stack pointer) in a word of the instance's
counter array, written with `atomics:put/3`. Before it, every `global.set`
of such a global built a new `#mut{}` and wrote it to the process
dictionary, in both tiers. Generated code now reads the word with
`atomics:get/2` where it called `wasm_exec:global_at/2`, so a read can cost
more while a write costs less; the interpreter reaches the word through
`wasm_global:get/1` and `set/2`. These gates price both sides of that, on
real guests and on the paths around them.

Gates, fixed before measuring. A ratio is change over base; a pair is one
run of each side, each in a fresh emulator, one after the other; six pairs
per ordering, base first (ab) and change first (ba), interleaved; the
statistic is the median of the paired ratios, and both orderings must pass.
A run counts only if the 5-minute load average (the second value
`sysctl -n vm.loadavg` prints) is below 8 when it starts and when it ends,
and the script waits on that same average.

  N    null, before each arm: base against base, the same way. Passes when
       the median paired ratio of every metric is in 0.95..1.05 in each
       ordering and neither side is bimodal (its slowest run more than 1.5
       times its fastest). A failed null is discarded and run again, at most
       three times; three failures make that arm inconclusive.
  G1   redb random get, `wasm_redb_trace engine` with TRACE_OPS=5000,
       `get_random_one_txn` us/op: a win at or below 0.98, and at or below
       1.03 in any case.
  G2   redb durable commit of one put, the same launch,
       `commit_1_put_immediate` us/op: a win at or below 0.98, and at or
       below 1.03 in any case.
  G3   QuickJS compiled, warm `_start` (median of three in one launch,
       `qjsunit warm`, on a unit preloaded from a file each side built in
       setup from one function set): at or below 1.03. Nothing may compile
       on the node, compiled code must be entered, and every run must print
       864318946, which `qjsunit` checks itself.
  G4   QuickJS cold compile: recorded once a side in setup, not gated. It
       was gated in every launch until the maintainer agreed, before
       anything was measured, to time warm runs on a preloaded unit instead,
       which cut the QuickJS set from about 80 minutes to a few.
  G5   QuickJS generated module size, the unit's module: at or below 1.01.
  G6   pathbench call (`call-fac-10`), the outermost call: at or below 1.03.
  G7   pathbench inst_plugin, instantiating a Rust module, whose stack
       pointer is now a slot: at or below 1.03.
  G8   pathbench global_set_compiled, a loop of `global.set`, compiled: a
       win at or below 0.75. pathbench sp_frame_compiled, a loop of calls
       to a function with a stack frame, compiled: a win at or below 0.90.
       Both at or below 1.03 in any case.
  G9   the interpreter, whose global path changed although `run/3` did
       not: pathbench global_set and sp_frame, realbench qjs (QuickJS
       interpreted, the arm AGENTS.md sends dispatch-path changes through)
       and realbench plugin (the Rust plugin interpreted): each at or below
       1.03.
  R1   recorded, not gated: perinstr's `global` rows, compiled and
       interpreted, ns per snippet. A compiled read of a slot is an
       `atomics:get/2` where it was a call that read a tuple element, so
       the read row may rise while the write row falls; G3, G1 and G2 decide
       whether that trade pays on real code. Six pairs per ordering, no null,
       because a differential row of one or two nanoseconds does not pass
       one.

What decides: the change goes in only if every gate passes its 1.03 (G5:
1.01) bound. A speed claim in CHANGELOG.md cites only a win that passed, G1,
G2 or G8. G1 and G2 may not resolve: the writes this removes are 28 of a get
and about 1,700 of a commit, a percent or two of either, and six pairs
resolve about 3% on arms this size. That is a finding to report, not a
reason to move a gate.

A run's value is what its harness prints for one launch: the lowest of its
rounds for pathbench, the lowest of three fresh processes for realbench,
the median of three for qjsbench's warm runs. A pair in which a run gave up
under the load rule after six attempts is run again under the same rule; a
second give-up stops the script. A run that fails, or whose output does not
parse, stops the script: that is a finding, not noise.

The redb runs read wasm_storage's harness and guest as they are; a launch
whose `wasm` is not the tree under test, whose unit file missed, or that
compiled the guest again, fails. Each side keeps its own unit file, built in
setup, and every launch starts from one copy of the database, so neither
side's commits change what the other reads.

Run the acceptance check on made-up records first, then setup, then the
gates (all arms, or the ones named). Setup builds a unit file per side, about
ten minutes each on a quiet machine.

    python3 -I gates.py selftest
    python3 -I gates.py setup REPO BASE CHANGE ROOT WS QJS
    python3 -I gates.py check ROOT [ARM ...]
    python3 -I gates.py run ROOT [ARM ...]

`check` runs each arm once on each side, ignoring the load, and stops at
the first launch whose output does not parse. It times nothing and keeps no
value; it is there so a broken command fails in minutes and not hours in.

REPO is a git repository holding both commits; BASE is the main this branch
is based on; ROOT is an empty directory for the trees, the logs, the
manifest and results.json; WS is a wasm_storage checkout after
`rebar3 as test compile`; QJS is `qjs.wasm` (sha256 in
test/fixtures/lang/qjs.wasm.sha256). The arms are redb, qjs, call,
inst_plugin, global_set_compiled, sp_frame_compiled, global_set, sp_frame,
realbench_qjs, realbench_plugin, perinstr_on and perinstr_off. The summary
goes to stdout.
"""
import hashlib, json, os, re, shutil, statistics, subprocess, sys, time

PAIRS, LIMIT, ATTEMPTS, NULL_TRIES = 6, 8.0, 6, 3
NULL_BAND, BIMODAL = (0.95, 1.05), 1.5
#: The change's copies of these, compiled against each side, so both sides
#: run one harness.
BENCH = ["benchlib", "pathbench", "realbench", "perinstr", "allocwords"]
QJSBENCH = os.path.join("test", "audit", "raw", "global-set", "qjsunit.erl")
#: Operations per redb launch: the harness's default is 20,000, and the rows
#: are per operation either way.
REDB_OPS = "5000"


def load5():
    v = subprocess.run(["sysctl", "-n", "vm.loadavg"],
                       capture_output=True, text=True).stdout
    return float(v.strip("{} \n").split()[1])


# -------------------------------------------------------------- parsing ---
#
# A parser takes a launch's output and answers {metric: value}, or None when
# the output is not what a healthy run prints.

def pathbench(name):
    def parse(text):
        m = re.search(r"^%s\t([\d.]+)$" % re.escape(name), text, re.M)
        return {"v": float(m.group(1))} if m else None
    return parse


def realbench_qjs(text):
    runs = re.findall(r"^qjs-30k-js-iterations run \d+\t([\d.]+) ms$", text,
                      re.M)
    return {"v": min(float(x) for x in runs)} if len(runs) == 3 else None


def perinstr(text):
    rows = {}
    for m in re.finditer(r"^(cell )?global\.(get \+ drop|set)\s+(-?[\d.]+)"
                         r"\s+-?[\d.]+", text, re.M):
        key = ("cell_" if m.group(1) else "") + (
            "get" if m.group(2).startswith("get") else "set")
        rows[key] = float(m.group(3))
    return rows if len(rows) == 4 else None


def realbench_plugin(text):
    m = re.search(r"^plugin-capacity-x200\t([\d.]+) us$", text, re.M)
    return {"v": float(m.group(1))} if m else None


def qjsbench(text):
    """A warm launch of `qjsunit': three `_start' runs on a preloaded unit,
    with nothing compiled on the node and compiled code entered."""
    t = " ".join(text.split())
    if re.search(r"failed => \{", t) or "warm_us =>" not in t:
        return None
    here = re.search(r"compiled_here => (\d+)", t)
    entered = re.search(r"entered => (\d+)", t)
    if not here or int(here.group(1)) != 0:
        return None
    if not entered or int(entered.group(1)) == 0:
        return None
    warm = [int(x) for x in
            re.search(r"warm_us => \[([0-9, ]+)\]", t).group(1).split(",")]
    return {"warm_us": statistics.median(warm),
            "beam_bytes": int(re.search(r"beam_bytes => (\d+)", t).group(1))}


def redb(tree):
    """The two engine rows, from a launch that ran the tree under test on a
    unit file it did not have to build."""
    def parse(text):
        which = re.search(r"^wasm (\S+), guest", text, re.M)
        if not which or not os.path.realpath(which.group(1)).startswith(
                os.path.realpath(tree) + os.sep):
            return None
        if not re.search(r"^preload ok$", text, re.M):
            return None
        if re.search(r"^precompiled ", text, re.M):
            return None
        row = lambda n: re.search(r"^== %s: \d+ ops, ([\d.]+) us/op$" % n,
                                  text, re.M)
        get, commit = row("get_random_one_txn"), row("commit_1_put_immediate")
        if not get or not commit:
            return None
        return {"get_us": float(get.group(1)),
                "commit_us": float(commit.group(1))}
    return parse


def accept(code, text, l0, l1, parse):
    """The values of one run, or why it does not count: 'failed' stops the
    script, 'load' runs it again."""
    if code != 0:
        return ("failed", None)
    v = parse(text)
    if v is None:
        return ("failed", None)
    if l0 >= LIMIT or l1 >= LIMIT:
        return ("load", v)
    return ("ok", v)


# ------------------------------------------------------------- selftest ---

REDB_OK = """load  1:00  up 1 day, load averages: 1.2 1.3 1.4
wasm /r/ew-base/_build/default/lib/wasm/ebin/wasm.beam, guest priv
preload ok

== get_random_one_txn: 20000 ops, 46.21 us/op
  guest CPU                 33.90 us/op
== commit_1_put_immediate: 200 ops, 1912.50 us/op
"""

QJS_OK = ("#{mode => \"warm\",entered => 3,warm_us => [145200,145300,"
          "145250],beam_bytes => 12764144,compiled_here => 0}.")


def selftest():
    p = pathbench("call-fac-10")
    r = redb("/r/ew-base")
    checks = [
        (accept(0, "call-fac-10\t812.4\n", 2.1, 3.4, p), ("ok", {"v": 812.4})),
        (accept(1, "call-fac-10\t812.4\n", 2.1, 3.4, p), ("failed", None)),
        (accept(0, "call-fac-10\t812.4\n", 9.2, 3.4, p)[0], "load"),
        (accept(0, "call-fac-10\t812.4\n", 2.1, 8.0, p)[0], "load"),
        (accept(0, "call-fac-10\t812.4\n", 1.0, 1.0,
                pathbench("call-through-host-import")), ("failed", None)),
        (accept(0, REDB_OK, 1.0, 1.0, r),
         ("ok", {"get_us": 46.21, "commit_us": 1912.5})),
        (accept(0, REDB_OK, 1.0, 9.0, r)[0], "load"),
        (accept(0, REDB_OK.replace("preload ok", "preload {miss,abi}"),
                1.0, 1.0, r), ("failed", None)),
        (accept(0, REDB_OK + "precompiled #{} in 600 s\n", 1.0, 1.0, r),
         ("failed", None)),
        (accept(0, REDB_OK.replace("/r/ew-base/", "/w/_build/default/lib/"),
                1.0, 1.0, r), ("failed", None)),
        (accept(0, REDB_OK, 1.0, 1.0, redb("/r/ew-change")),
         ("failed", None)),
        (accept(0, QJS_OK, 1.0, 1.0, qjsbench),
         ("ok", {"warm_us": 145250, "beam_bytes": 12764144})),
        (accept(0, QJS_OK.replace("compiled_here => 0", "compiled_here => 4"),
                1.0, 1.0, qjsbench), ("failed", None)),
        (accept(0, QJS_OK.replace("entered => 3", "entered => 0"),
                1.0, 1.0, qjsbench), ("failed", None)),
        (accept(0, "#{failed => {error,x},mode => \"warm\"}.",
                1.0, 1.0, qjsbench), ("failed", None)),
        (accept(0, "qjs-30k-js-iterations run 1\t1700.2 ms\n"
                   "qjs-30k-js-iterations run 2\t1690.0 ms\n"
                   "qjs-30k-js-iterations run 3\t1710.9 ms\n",
                1.0, 1.0, realbench_qjs), ("ok", {"v": 1690.0})),
        (accept(0, "qjs-30k-js-iterations run 1\t1700.2 ms\n",
                1.0, 1.0, realbench_qjs), ("failed", None)),
        (bimodal([1.7, 1.8, 13.0]), True),
        (bimodal([1.70, 1.74, 1.69]), False),
        (null_ok({"median": {"ab": {"v": 1.0}, "ba": {"v": 1.06}},
                  "bimodal": {"base": False, "change": False}}), False),
        (null_ok({"median": {"ab": {"v": 1.0}, "ba": {"v": 0.97}},
                  "bimodal": {"base": False, "change": True}}), False),
        (null_ok({"median": {"ab": {"a": 1.01, "b": 1.0},
                             "ba": {"a": 0.97, "b": 1.02}},
                  "bimodal": {"base": False, "change": False}}), True),
        (verdict({"ab": 0.97, "ba": 0.975}, ("win", 0.98)), "win"),
        (verdict({"ab": 0.97, "ba": 0.99}, ("win", 0.98)), "no win, bound"),
        (verdict({"ab": 1.02, "ba": 1.04}, ("win", 0.98)), "FAIL"),
        (verdict({"ab": 1.02, "ba": 1.01}, ("bound", 1.03)), "pass"),
        (verdict({"ab": 1.02, "ba": 1.031}, ("bound", 1.03)), "FAIL"),
        (verdict({"ab": 2.5, "ba": 2.4}, ("record", None)), "recorded"),
        (accept(0, "snippet  ns/snip ns/instr\n"
                   "global.get + drop            1.41       0.70\n"
                   "global.set                  15.93       7.97\n"
                   "cell global.get + drop      26.57      13.29\n"
                   "cell global.set             45.51      22.76\n",
                1.0, 1.0, perinstr),
         ("ok", {"get": 1.41, "set": 15.93, "cell_get": 26.57,
                 "cell_set": 45.51})),
        (accept(0, "global.set                  15.93       7.97\n",
                1.0, 1.0, perinstr), ("failed", None)),
    ]
    bad = [(got, want) for got, want in checks if got != want]
    for got, want in bad:
        print("selftest: got %r, want %r" % (got, want))
    print("selftest %s" % ("FAILED" if bad else "ok"))
    return 1 if bad else 0


# ---------------------------------------------------------------- setup ---

def sh(cmd, cwd=None, log=None):
    r = subprocess.run(cmd, shell=True, cwd=cwd, capture_output=True,
                       text=True)
    if log:
        open(log, "w").write(r.stdout + r.stderr)
    if r.returncode != 0:
        tail = (r.stdout + r.stderr)[-3000:]
        raise SystemExit("failed: %s\n%s" % (cmd, tail))
    return r.stdout.strip()


def sha(path):
    return hashlib.sha256(open(path, "rb").read()).hexdigest()


def build(repo, commit, tree, root, qjs):
    name = os.path.basename(tree)
    full = sh("git -C %s rev-parse %s^{commit}" % (repo, commit))
    stamp = tree + ".commit"
    if os.path.isdir(tree) and open(stamp).read() != full:
        raise SystemExit("%s holds another commit; remove it" % tree)
    if not os.path.isdir(tree):
        os.makedirs(tree)
        open(stamp, "w").write(full)
        sh("git -C %s archive %s | tar -x -C %s" % (repo, full, tree))
        sh("rebar3 compile", cwd=tree,
           log=os.path.join(root, "build-%s.log" % name))
        os.symlink(os.path.abspath(qjs),
                   os.path.join(tree, "test", "fixtures", "lang", "qjs.wasm"))
    src = hashlib.sha256()
    for d in ["src", "src/component", "src/wasi", "src/worker", "include"]:
        p = os.path.join(tree, d)
        for f in sorted(os.listdir(p)):
            if f.endswith((".erl", ".hrl")):
                src.update(open(os.path.join(p, f), "rb").read())
    abi = re.search(r"-define\(ABI, (\d+)\)",
                    open(os.path.join(tree, "src", "wasm_jit.erl")).read())
    return {"tree": tree, "commit": full, "src_sha256": src.hexdigest(),
            "abi": int(abi.group(1))}


def harness(change_tree, side, root):
    """The change's bench modules, compiled against one side's tree."""
    out = os.path.join(root, "harness-" + os.path.basename(side["tree"]))
    os.makedirs(out, exist_ok=True)
    srcs = [os.path.join(change_tree, "bench", "paths", m + ".erl")
            for m in BENCH] + [os.path.join(change_tree, QJSBENCH)]
    # From the output directory: erlc names a file relative to the working
    # directory by its text, so from /a/ew it opened /a/ew-gates/x.erl as
    # `-gates/x.erl' and found nothing.
    sh("erlc -o %s -I %s/include -pa %s/_build/default/lib/wasm/ebin %s" % (
        out, side["tree"], side["tree"], " ".join(srcs)), cwd=out)
    return out, {os.path.basename(s): sha(s) for s in srcs}


def redb_lib(ws, side, root):
    """A lib directory with the side's wasm and wasm_storage's own apps."""
    name = os.path.basename(side["tree"])
    lib = os.path.join(root, "lib-" + name)
    os.makedirs(lib, exist_ok=True)
    own = os.path.join(side["tree"], "_build", "default", "lib")
    for app in ["wasm", "h1", "h2"]:
        link(os.path.join(own, app), os.path.join(lib, app))
    for app in ["wasm_redb", "wasm_sqlite", "wasm_storage"]:
        link(os.path.join(ws, "_build", "test", "lib", app),
             os.path.join(lib, app))
    data = os.path.join(root, "redb-" + name)
    os.makedirs(data, exist_ok=True)
    return lib, data


def link(src, dst):
    if not os.path.lexists(dst):
        os.symlink(os.path.realpath(src), dst)


def redb_cmd(ws, lib, data, pristine):
    bench = os.path.join(ws, "_build", "test", "extras", "benchmarks")
    copy = ("cp %s %s/trace.redb && " % (pristine, data)) if pristine else ""
    return ("%scd %s && TRACE_OPS=%s ERL_CRASH_DUMP_SECONDS=0 ERL_LIBS=%s "
            "erl -noshell -pa %s -run wasm_redb_trace main %s engine" % (
                copy, ws, REDB_OPS, lib, bench, data))


def setup(repo, base_commit, change_commit, root, ws, qjs):
    root = os.path.abspath(root)
    ws = os.path.abspath(ws)
    os.makedirs(root, exist_ok=True)
    if not os.path.isfile(os.path.join(ws, "_build", "test", "extras",
                                       "benchmarks", "wasm_redb_trace.beam")):
        raise SystemExit("run `rebar3 as test compile` in %s first" % ws)
    base = build(repo, base_commit, os.path.join(root, "ew-base"), root, qjs)
    change = build(repo, change_commit, os.path.join(root, "ew-change"),
                   root, qjs)
    sides = {}
    for key, side in [("base", base), ("change", change)]:
        h, hashes = harness(change["tree"], side, root)
        lib, data = redb_lib(ws, side, root)
        sides[key] = dict(side, harness=h, harness_sha256=hashes, lib=lib,
                          data=data)
    # One database for every launch, captured after the base's first run,
    # and a unit file per side, each built by its own first run. Neither
    # run is timed.
    pristine = os.path.join(root, "trace.redb.pristine")
    for key in ["base", "change"]:
        s = sides[key]
        cmd = redb_cmd(ws, s["lib"], s["data"],
                       pristine if os.path.exists(pristine) else None)
        sh(cmd, log=os.path.join(root, "warm-redb-%s.log" % key))
        if not os.path.exists(pristine):
            shutil.copyfile(os.path.join(s["data"], "trace.redb"), pristine)
    # QuickJS built ahead of time: the base's tier picks the hot set from a
    # cold start, and each side builds a unit of that one set. The cold
    # compile and the precompile are recorded here, once a side, not gated.
    fs = os.path.join(root, "qjs.fs")
    qjs_units = {}
    for key, phase in [("base", "build"), ("change", "unit")]:
        s = sides[key]
        unit = os.path.join(root, "qjs-%s.unit" % key)
        out = sh(erl(s, "-run qjsunit main %s %s %s %s" % (
            phase, os.path.abspath(qjs), fs, unit)),
                 log=os.path.join(root, "qjs-%s-%s.log" % (phase, key)))
        s["qjs_unit"] = unit
        qjs_units[key] = " ".join(out.split())
    manifest = {
        "base": sides["base"], "change": sides["change"],
        "qjs_units": qjs_units,
        "machine": sh("uname -a"),
        "otp": sh("erl -noshell -eval 'io:format(\"~s\", "
                  "[erlang:system_info(otp_release)]), halt().'"),
        "diff": sh("git -C %s diff --stat %s %s -- src include c_src" % (
            repo, base["commit"], change["commit"])),
        "ws": ws, "ws_commit": subprocess.run(
            "git -C %s rev-parse HEAD" % ws, shell=True, capture_output=True,
            text=True).stdout.strip() or "not a git checkout",
        "guest_sha256": sha(os.path.join(ws, "apps", "wasm_redb", "priv",
                                         "wasm_redb.wasm")),
        "qjs": os.path.abspath(qjs), "qjs_sha256": sha(qjs),
        "pristine": pristine,
        "set_up": time.strftime("%Y-%m-%d %H:%M:%S"),
    }
    if sides["base"]["harness_sha256"] != sides["change"]["harness_sha256"]:
        raise SystemExit("the two sides do not run the same harness")
    json.dump(manifest, open(os.path.join(root, "manifest.json"), "w"),
              indent=1)
    print("base %s change %s abi %d/%d otp %s guest %s" % (
        base["commit"][:7], change["commit"][:7], base["abi"],
        change["abi"], manifest["otp"], manifest["guest_sha256"][:8]),
        flush=True)


# ------------------------------------------------------------- measuring ---

def erl(side, args):
    return ("cd %s && ERL_CRASH_DUMP_SECONDS=0 ERL_LIBS=%s/_build/default/lib "
            "erl -noshell -pa %s %s" % (side["tree"], side["tree"],
                                        side["harness"], args))


def timed(cmd, parse):
    for attempt in range(1, ATTEMPTS + 1):
        while load5() >= LIMIT:
            time.sleep(15)
        l0 = load5()
        r = subprocess.run(cmd, shell=True, capture_output=True, text=True)
        l1 = load5()
        text = r.stdout + r.stderr
        status, v = accept(r.returncode, text, l0, l1, parse)
        if status == "failed":
            raise SystemExit("run failed: %s\n%s" % (cmd, text[-3000:]))
        if status == "ok":
            return {"v": v, "l0": l0, "l1": l1, "attempts": attempt}
    return None


def pair(x, y):
    for _ in range(2):
        a = timed(*x)
        b = a and timed(*y)
        if a and b:
            return a, b
    raise SystemExit("a pair gave up under the load rule twice: %s" % x[0])


def pairs(x, y):
    rec = {"ab": [], "ba": []}
    ratio = lambda a, b: {k: b["v"][k] / a["v"][k] for k in a["v"]}
    for _ in range(PAIRS):
        a, b = pair(x, y)
        rec["ab"].append({"base": a, "change": b, "ratio": ratio(a, b)})
        b, a = pair(y, x)
        rec["ba"].append({"base": a, "change": b, "ratio": ratio(a, b)})
    metrics = list(rec["ab"][0]["ratio"])
    rec["median"] = {o: {m: statistics.median(p["ratio"][m] for p in rec[o])
                         for m in metrics} for o in ["ab", "ba"]}
    side = lambda s, m: [p[s]["v"][m] for o in ["ab", "ba"] for p in rec[o]]
    rec["bimodal"] = {s: any(bimodal(side(s, m)) for m in metrics)
                      for s in ["base", "change"]}
    return rec


def bimodal(vs):
    return max(vs) > BIMODAL * min(vs)


def null_ok(rec):
    lo, hi = NULL_BAND
    return (all(lo <= v <= hi for o in ["ab", "ba"]
                for v in rec["median"][o].values())
            and not any(rec["bimodal"].values()))


def verdict(median, gate):
    kind, limit = gate
    if kind == "record":
        return "recorded"
    worst = max(median["ab"], median["ba"])
    if kind == "bound":
        return "pass" if worst <= limit else "FAIL"
    if worst <= limit:
        return "win"
    return "no win, bound" if worst <= 1.03 else "FAIL"


def arm(name, mk, gates, base, change, results, save):
    rec = {"nulls": []}
    if all(g[0] == "record" for g in gates.values()):
        rec["nulls"] = None
    else:
        for _ in range(NULL_TRIES):
            n = pairs(mk(base), mk(base))
            rec["nulls"].append(n)
            ok = null_ok(n)
            print("%-22s null   %s %s" % (name, fmt(n["median"]),
                                          "pass" if ok else "fail"),
                  flush=True)
            save()
            if ok:
                break
        else:
            rec["verdict"] = "inconclusive"
            results[name] = rec
            print("%-22s INCONCLUSIVE: three nulls failed" % name,
                  flush=True)
            save()
            return
    c = pairs(mk(base), mk(change))
    rec["change"] = c
    rec["verdict"] = {m: verdict({o: c["median"][o][m] for o in ["ab", "ba"]},
                                 g) for m, g in gates.items()}
    results[name] = rec
    print("%-22s change %s %s%s" % (
        name, fmt(c["median"]), rec["verdict"],
        " (bimodal: %s)" % c["bimodal"] if any(c["bimodal"].values())
        else ""), flush=True)
    save()


def fmt(median):
    return "  ".join("%s ab %.3f ba %.3f" % (m, median["ab"][m],
                                             median["ba"][m])
                     for m in median["ab"])


def arms(manifest):
    ws, pristine = manifest["ws"], manifest["pristine"]
    path = lambda a, label: lambda s: (erl(s, "-run pathbench main " + a),
                                       pathbench(label))
    return [
        ("redb", lambda s: (redb_cmd(ws, s["lib"], s["data"], pristine),
                            redb(s["tree"])),
         {"get_us": ("win", 0.98), "commit_us": ("win", 0.98)}),
        ("qjs", lambda s: (erl(s, "-run qjsunit main warm %s %s"
                               % (manifest["qjs"], s["qjs_unit"])), qjsbench),
         {"warm_us": ("bound", 1.03), "beam_bytes": ("bound", 1.01)}),
        ("call", path("call", "call-fac-10"), {"v": ("bound", 1.03)}),
        ("inst_plugin", path("inst_plugin", "instantiate-plugin"),
         {"v": ("bound", 1.03)}),
        ("global_set_compiled",
         path("global_set_compiled", "global.set-compiled-x1000"),
         {"v": ("win", 0.75)}),
        ("sp_frame_compiled",
         path("sp_frame_compiled", "sp-frame-compiled-x1000"),
         {"v": ("win", 0.90)}),
        ("global_set", path("global_set", "global.set-x1000"),
         {"v": ("bound", 1.03)}),
        ("sp_frame", path("sp_frame", "sp-frame-x1000"),
         {"v": ("bound", 1.03)}),
        ("realbench_qjs", lambda s: (erl(s, "-run realbench main qjs off"),
                                     realbench_qjs),
         {"v": ("bound", 1.03)}),
        ("realbench_plugin",
         lambda s: (erl(s, "-run realbench main plugin off"),
                    realbench_plugin),
         {"v": ("bound", 1.03)}),
        ("perinstr_on", lambda s: (erl(s, "-run perinstr main on global"),
                                   perinstr),
         {m: ("record", None) for m in ["get", "set", "cell_get",
                                        "cell_set"]}),
        ("perinstr_off", lambda s: (erl(s, "-run perinstr main off global"),
                                    perinstr),
         {m: ("record", None) for m in ["get", "set", "cell_get",
                                        "cell_set"]}),
    ]


def check(root, only):
    manifest = json.load(open(os.path.join(os.path.abspath(root),
                                           "manifest.json")))
    for name, mk, _gates in arms(manifest):
        if only and name not in only:
            continue
        for side in ["base", "change"]:
            cmd, parse = mk(manifest[side])
            r = subprocess.run(cmd, shell=True, capture_output=True,
                               text=True)
            text = r.stdout + r.stderr
            if accept(r.returncode, text, 0.0, 0.0, parse)[0] != "ok":
                raise SystemExit("%s on %s does not parse:\n%s\n%s" % (
                    name, side, cmd, text[-3000:]))
            print("%-22s %-6s parses" % (name, side), flush=True)


def run(root, only):
    root = os.path.abspath(root)
    manifest = json.load(open(os.path.join(root, "manifest.json")))
    out = os.path.join(root, "results.json")
    results = json.load(open(out)) if os.path.exists(out) else {}
    results["manifest"] = manifest
    save = lambda: json.dump(results, open(out, "w"), indent=1)
    print("load5 at start %.2f" % load5(), flush=True)
    known = [a[0] for a in arms(manifest)]
    for name in only:
        if name not in known:
            raise SystemExit("no arm %s; the arms are %s" % (name, known))
    for name, mk, gates in arms(manifest):
        if not only or name in only:
            arm(name, mk, gates, manifest["base"], manifest["change"],
                results, save)
    results["finished"] = time.strftime("%Y-%m-%d %H:%M:%S")
    save()
    print("done", flush=True)


if __name__ == "__main__":
    if sys.argv[1:2] == ["selftest"]:
        sys.exit(selftest())
    if sys.argv[1:2] == ["setup"] and len(sys.argv) == 8:
        setup(*sys.argv[2:8])
        sys.exit(0)
    if sys.argv[1:2] == ["check"] and len(sys.argv) >= 3:
        check(sys.argv[2], sys.argv[3:])
        sys.exit(0)
    if sys.argv[1:2] == ["run"] and len(sys.argv) >= 3:
        run(sys.argv[2], sys.argv[3:])
        sys.exit(0)
    raise SystemExit(__doc__)
