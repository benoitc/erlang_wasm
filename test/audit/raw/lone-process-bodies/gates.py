#!/usr/bin/env python3
"""Lowered bodies of a lone guest process: gates on the Mac mini.

erlang_wasm base main 020b98a against change lone-process-bodies, each from
git archive. wasm_storage's harnesses from a copy of its working tree, with
the `wasm' application put first on the path from each build. A fresh VM per
run, the order alternated, the 5-minute load below 8 at both ends. Written
before measuring:

  S1  SQLite, the guest that loaded the data, on the change: p99 at most
      1.25 x the base's new-guest p99 (floor 262144), at most 2 selects of
      5000 over 1 ms, heap after a collection at most 1.25 x the base's
      new guest's. Three runs per side, the order alternated.
  S2  SQLite, a new guest after the first closed (floor 262144): p99 change
      over base at most 1.05, the same runs.
  R1  redb engine, get_random_one_txn us/op: change over base at most 1.03.
  R2  redb engine, commit_1_put_immediate_3_calls us/op: at most 1.03.
  Q1  realbench qjs off (median of its rounds): at most 1.03.

R1, R2 and Q1 take a null set first (base against base) in 0.95..1.05, then
three pairs per ordering.

    gates.py ROOT OUT
"""
import json, os, re, statistics, subprocess, sys, time
root, out = sys.argv[1:3]
LIMIT = 8.0
ERL = "/opt/homebrew/bin/erl"
res = {}
def save(): json.dump(res, open(out, "w"), indent=1)
def load5():
    v = subprocess.run(["sysctl", "-n", "vm.loadavg"], capture_output=True, text=True).stdout
    return float(v.strip("{} \n").split()[1])
def paths(side):
    ps = []
    for d in sorted(os.listdir(f"{root}/ws/_build/test/lib")):
        if d != "wasm":
            ps += ["-pa", f"{root}/ws/_build/test/lib/{d}/ebin"]
    for d in sorted(os.listdir(f"{root}/ew-{side}/_build/default/lib")):
        ps += ["-pa", f"{root}/ew-{side}/_build/default/lib/{d}/ebin"]
    return ps + ["-pa", f"{root}/ws/_build/test/extras/benchmarks"]
def run(cmd, cwd, env=None):
    for attempt in range(6):
        while load5() >= LIMIT: time.sleep(15)
        l0 = load5()
        r = subprocess.run(cmd, cwd=cwd, capture_output=True, text=True,
                           env=dict(os.environ, **(env or {})))
        l1 = load5()
        if r.returncode != 0:
            raise SystemExit("run failed: %s\n%s" % (cmd, (r.stdout + r.stderr)[-3000:]))
        if l0 < LIMIT and l1 < LIMIT:
            return r.stdout + r.stderr, l0, l1
    raise SystemExit("gave up under the load rule")
def sqlite(side):
    db = f"{root}/db-{side}"
    subprocess.run(["rm", "-rf", db])
    text, l0, l1 = run([ERL, "-noshell"] + paths(side) + ["-run", "wasm_sqlite_trace", "main", db], f"{root}/ws")
    blocks = re.split(r"\n(?=\S)", text)
    def block(title, floor):
        for b in blocks:
            if b.startswith(title) and f"floor {floor} words" in b:
                heap = int(re.search(r"heap after a collection (\d+) words", b).group(1))
                priv = int(re.search(r"; (\d+) lowered bodies private", b).group(1))
                p50, p99 = map(int, re.search(r"p50 (\d+) us, p99 (\d+) us", b).groups())
                over = int(re.search(r"(\d+) of 5000 over 1 ms", b).group(1))
                return {"heap": heap, "private": priv, "p50": p50, "p99": p99, "over": over}
        raise SystemExit("no block %s %s in\n%s" % (title, floor, text[-2000:]))
    return {"loading": block("loading guest", 262144), "new": block("new guest", 262144),
            "l0": l0, "l1": l1, "raw": text}
def redb(side):
    text, l0, l1 = run([ERL, "-noshell"] + paths(side) + ["-run", "wasm_redb_trace", "main", f"{root}/redb", "engine"],
                       f"{root}/ws", {"TRACE_OPS": "5000"})
    v = dict(re.findall(r"== (\w+): \d+ ops, ([\d.]+) us/op", text))
    return {"get": float(v["get_random_one_txn"]), "commit": float(v["commit_1_put_immediate_3_calls"]), "l0": l0, "l1": l1}
def qjs(side):
    ew = f"{root}/ew-{side}"
    text, l0, l1 = run([ERL, "-noshell", "-pa", f"{ew}/bench/paths", "-run", "realbench", "main", "qjs", "off"],
                       ew, {"ERL_LIBS": f"{ew}/_build/default/lib"})
    v = [float(x) for x in re.findall(r"run \d+\t([\d.]+) ms", text)]
    if not v: raise SystemExit("no realbench rounds\n" + text[-2000:])
    return {"median": statistics.median(v), "l0": l0, "l1": l1}
def pairs(name, fx, x, y, metrics, n=3):
    rec = {"ab": [], "ba": []}
    for _ in range(n):
        a = fx(x); b = fx(y); rec["ab"].append({"x": a, "y": b})
        b = fx(y); a = fx(x); rec["ba"].append({"x": a, "y": b})
    med = {m: {k: statistics.median(p["y"][m] / p["x"][m] for p in v) for k, v in rec.items()} for m in metrics}
    for m in metrics:
        print("%-26s %-8s ab %.3f ba %.3f   x %.2f  y %.2f" % (
            name, m, med[m]["ab"], med[m]["ba"],
            statistics.median(p["x"][m] for v in rec.values() for p in v),
            statistics.median(p["y"][m] for v in rec.values() for p in v)), flush=True)
    return {"pairs": rec, "median": med}

# SQLite: base, change, change, base, base, change.
runs = {"base": [], "change": []}
for side in ["base", "change", "change", "base", "base", "change"]:
    r = sqlite(side)
    raw = r.pop("raw")
    open(f"{root}/sqlite-{side}-{len(runs[side]) + 1}.txt", "w").write(raw)
    runs[side].append(r)
    print("sqlite %-6s loading %s new %s" % (side, r["loading"], r["new"]), flush=True)
res["sqlite"] = runs; save()
bn_p99 = statistics.median(r["new"]["p99"] for r in runs["base"])
bn_heap = statistics.median(r["new"]["heap"] for r in runs["base"])
for r in runs["change"]:
    ok = (r["loading"]["p99"] <= 1.25 * bn_p99 and r["loading"]["over"] <= 2
          and r["loading"]["heap"] <= 1.25 * bn_heap)
    print("S1 change loading p99 %d (gate %.0f), over %d, heap %d (gate %.0f): %s" % (
        r["loading"]["p99"], 1.25 * bn_p99, r["loading"]["over"], r["loading"]["heap"],
        1.25 * bn_heap, "pass" if ok else "FAIL"), flush=True)
s2 = statistics.median(r["new"]["p99"] for r in runs["change"]) / bn_p99
print("S2 new guest p99 change/base %.3f (gate 1.05)" % s2, flush=True)
res["redb warm"] = redb("base"); save()
res["redb null"] = pairs("redb null", redb, "base", "base", ["get", "commit"]); save()
res["redb"] = pairs("R1 R2 redb", redb, "base", "change", ["get", "commit"]); save()
res["qjs null"] = pairs("qjs null", qjs, "base", "base", ["median"]); save()
res["qjs"] = pairs("Q1 realbench qjs off", qjs, "base", "change", ["median"]); save()
print("done", flush=True)
