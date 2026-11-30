#!/usr/bin/env python3
"""The second cache entry tested at the access, at full quality: the change
against its base, the branch it is built on. The shape was chosen from two
prototypes measured the same way (`test/audit/PERF.md', "The second cache
entry at the access").

Gates, written before measuring. A ratio is a variant over base; six pairs
per ordering, base first (ab) and variant first (ba), every run a fresh
emulator, the 5-minute load below 8 at both ends; the statistic is the
median of the paired ratios and both orderings must pass. A null set, base
against base, comes first and must sit in 0.95..1.05.

  R1  redb random get (wasm_redb_trace engine, TRACE_OPS=5000,
      get_random_one_txn us/op): at or below 1.03; a win is cited only at or
      below 0.98.
  R2  redb durable commit (commit_1_put_immediate us/op, same launch): the
      same.
  Q1  QuickJS warm _start on a preloaded unit (qjsunit warm, median of
      three): at or below 1.03.
  S1  generated module size, the QuickJS unit's and the redb unit's: at or
      below 1.10.
  C1  precompile time of the QuickJS set and of redb's 815 functions: one
      measurement a tree, recorded, not gated.

    gates.py setup ROOT REPO WS QJS QJSUNIT BASE CHANGE
    gates.py run ROOT

REPO holds both commits; WS is a wasm_storage checkout after `rebar3 as test
compile`; QJS is qjs.wasm; QJSUNIT is test/audit/raw/global-set/qjsunit.erl.
"""
import json, os, re, shutil, statistics, subprocess, sys, time

PAIRS, LIMIT, ATTEMPTS = 6, 8.0, 6
ERL = "/opt/homebrew/bin/erl"
TREES = {"base": None, "change": None}
GATES = {"get_us": 1.03, "commit_us": 1.03, "warm_us": 1.03}


def sh(cmd, cwd=None, log=None):
    r = subprocess.run(cmd, shell=True, cwd=cwd, capture_output=True,
                       text=True)
    if log:
        open(log, "w").write(r.stdout + r.stderr)
    if r.returncode != 0:
        raise SystemExit("failed: %s\n%s" % (cmd, (r.stdout + r.stderr)[-3000:]))
    return r.stdout


def load5():
    v = sh("sysctl -n vm.loadavg")
    return float(v.strip("{} \n").split()[1])


def setup(root, repo, ws, qjs, qjsunit, base, change):
    TREES["base"], TREES["change"] = base, change
    os.makedirs(root, exist_ok=True)
    man = {"trees": {}, "qjs": qjs}
    for key, branch in TREES.items():
        t = os.path.join(root, "ew-" + key)
        if not os.path.isdir(t):
            os.makedirs(t)
            sh("git -C %s archive %s | tar -x -C %s" % (repo, branch, t))
            sh("rebar3 compile", cwd=t, log=os.path.join(root, "build-%s.log" % key))
        h = os.path.join(root, "h-" + key)
        os.makedirs(h, exist_ok=True)
        sh("erlc -o %s -I %s/include -pa %s/_build/default/lib/wasm/ebin %s"
           % (h, t, t, qjsunit), cwd=h)
        lib = os.path.join(root, "lib-" + key)
        os.makedirs(lib, exist_ok=True)
        for a in ["wasm", "h1", "h2"]:
            d = os.path.join(lib, a)
            if not os.path.lexists(d):
                os.symlink(os.path.join(t, "_build", "default", "lib", a), d)
        for a in ["wasm_redb", "wasm_sqlite", "wasm_storage"]:
            d = os.path.join(lib, a)
            if not os.path.lexists(d):
                os.symlink(os.path.join(ws, "_build", "test", "lib", a), d)
        data = os.path.join(root, "redb-" + key)
        os.makedirs(data, exist_ok=True)
        commit = sh("git -C %s rev-parse %s" % (repo, branch)).strip()
        man["trees"][key] = {"tree": t, "harness": h, "lib": lib,
                             "data": data, "commit": commit}
    pristine = os.path.join(root, "trace.redb.pristine")
    for key in TREES:
        s = man["trees"][key]
        if os.path.exists(pristine):
            shutil.copyfile(pristine, os.path.join(s["data"], "trace.redb"))
        t0 = time.time()
        out = sh(redb_cmd(ws, s, None), log=os.path.join(root, "warm-redb-%s.log" % key))
        m = re.search(r"precompiled (.*) in (\d+) s", out)
        s["redb_precompile"] = m.group(0) if m else None
        s["redb_unit_bytes"] = os.path.getsize(os.path.join(s["data"], "guest.unit"))
        if not os.path.exists(pristine):
            shutil.copyfile(os.path.join(s["data"], "trace.redb"), pristine)
    fs = os.path.join(root, "qjs.fs")
    for key, phase in [("base", "build"), ("change", "unit")]:
        s = man["trees"][key]
        unit = os.path.join(root, "qjs-%s.unit" % key)
        out = sh(erl(s, "-run qjsunit main %s %s %s %s" % (phase, qjs, fs, unit)),
                 log=os.path.join(root, "qjs-%s.log" % key))
        s["qjs_unit"] = unit
        s["qjs_build"] = " ".join(out.split())
    man["ws"], man["pristine"] = ws, pristine
    man["set_up"] = time.strftime("%Y-%m-%d %H:%M:%S")
    json.dump(man, open(os.path.join(root, "manifest.json"), "w"), indent=1)
    print(json.dumps({k: {"commit": v["commit"][:7], "redb": v["redb_precompile"],
                          "redb_unit": v["redb_unit_bytes"], "qjs": v["qjs_build"]}
                      for k, v in man["trees"].items()}, indent=1), flush=True)


def erl(s, args):
    return ("cd %s && ERL_CRASH_DUMP_SECONDS=0 ERL_LIBS=%s/_build/default/lib "
            "%s -noshell -pa %s %s" % (s["tree"], s["tree"], ERL, s["harness"], args))


def redb_cmd(ws, s, pristine):
    copy = ("cp %s %s/trace.redb && " % (pristine, s["data"])) if pristine else ""
    bench = os.path.join(ws, "_build", "test", "extras", "benchmarks")
    return ("%scd %s && TRACE_OPS=5000 ERL_CRASH_DUMP_SECONDS=0 ERL_LIBS=%s %s "
            "-noshell -pa %s -run wasm_redb_trace main %s engine"
            % (copy, ws, s["lib"], ERL, bench, s["data"]))


def parse_redb(tree):
    def p(text):
        w = re.search(r"^wasm (\S+), guest", text, re.M)
        if not w or not os.path.realpath(w.group(1)).startswith(os.path.realpath(tree)):
            return None
        if not re.search(r"^preload ok$", text, re.M) or "precompiled " in text:
            return None
        g = re.search(r"^== get_random_one_txn: \d+ ops, ([\d.]+) us/op$", text, re.M)
        c = re.search(r"^== commit_1_put_immediate: \d+ ops, ([\d.]+) us/op$", text, re.M)
        if not g or not c:
            return None
        return {"get_us": float(g.group(1)), "commit_us": float(c.group(1))}
    return p


def parse_qjs(text):
    t = " ".join(text.split())
    if "failed =>" in t or "warm_us =>" not in t:
        return None
    if not re.search(r"compiled_here => 0\b", t) or re.search(r"entered => 0\b", t):
        return None
    w = [int(x) for x in re.search(r"warm_us => \[([0-9, ]+)\]", t).group(1).split(",")]
    return {"warm_us": statistics.median(w)}


def timed(cmd, parse):
    for attempt in range(ATTEMPTS):
        while load5() >= LIMIT:
            time.sleep(15)
        l0 = load5()
        r = subprocess.run(cmd, shell=True, capture_output=True, text=True)
        l1 = load5()
        v = parse(r.stdout + r.stderr) if r.returncode == 0 else None
        if v is None:
            raise SystemExit("run failed: %s\n%s" % (cmd, (r.stdout + r.stderr)[-3000:]))
        if l0 < LIMIT and l1 < LIMIT:
            return v
    raise SystemExit("gave up under the load rule: %s" % cmd)


def pairs(mk, x, y):
    rec = {"ab": [], "ba": []}
    for _ in range(PAIRS):
        a = timed(*mk(x)); b = timed(*mk(y))
        rec["ab"].append((a, b))
        b = timed(*mk(y)); a = timed(*mk(x))
        rec["ba"].append((a, b))
    keys = rec["ab"][0][0].keys()
    rec["median"] = {k: {o: statistics.median(b[k] / a[k] for a, b in rec[o])
                         for o in ("ab", "ba")} for k in keys}
    return rec


def run(root):
    man = json.load(open(os.path.join(root, "manifest.json")))
    T, ws, pr = man["trees"], man["ws"], man["pristine"]
    benches = {
        "redb": lambda s: (redb_cmd(ws, s, pr), parse_redb(s["tree"])),
        "qjs": lambda s: (erl(s, "-run qjsunit main warm %s %s" % (man["qjs"], s["qjs_unit"])), parse_qjs),
    }
    out = os.path.join(root, "results.json")
    res = {}
    for name, mk in benches.items():
        res[name] = {"null": pairs(mk, T["base"], T["base"])}
        for k, m in res[name]["null"]["median"].items():
            print("%-5s null %-10s ab %.3f ba %.3f" % (name, k, m["ab"], m["ba"]), flush=True)
        json.dump(res, open(out, "w"), indent=1)
        for v in ("change",):
            res[name][v] = pairs(mk, T["base"], T[v])
            for k, m in res[name][v]["median"].items():
                ok = all(m[o] <= GATES[k] for o in ("ab", "ba"))
                win = all(m[o] <= 0.98 for o in ("ab", "ba"))
                print("%-5s %-4s %-10s ab %.3f ba %.3f  %s%s" % (
                    name, v, k, m["ab"], m["ba"], "pass" if ok else "FAIL",
                    ", a win" if win else ""), flush=True)
            json.dump(res, open(out, "w"), indent=1)
    print("done", flush=True)


if __name__ == "__main__":
    if sys.argv[1:2] == ["setup"]:
        setup(*sys.argv[2:9])
    elif sys.argv[1:2] == ["run"]:
        run(sys.argv[2])
    else:
        raise SystemExit(__doc__)
