#!/usr/bin/env python3
"""Which functions any process ran, by module: gates on the Mac mini.

erlang_wasm base main 65a8a67 against change 4c3e571 (executed-functions),
each from git archive. wasm_storage's harnesses from the copy in
~/bench-shared/lone/ws, with the `wasm' application put first on the path
from each build. A fresh VM per run, the 5-minute load below 8 at both ends
of every run, redone otherwise (six attempts). Written before measuring:

  R1  requestbench steady qjs interp off: median request, change over base,
      median of the paired ratios at most 1.02 in each ordering.
  R2  requestbench steady py interp off: the same, at most 1.02.
  S1  wasm_sqlite_trace, the new guest after the loading one closed (floor
      262144): p99 change over base, at most 1.02 in each ordering.
  Q1  realbench qjs off, the median of its rounds: at most 1.02.

Each gate takes a null set first (base against base): it passes when the
median of its paired ratios is in 0.95..1.05 in each ordering; a failed null
is run again, at most three times, and three failures make the gate
inconclusive. Then six pairs per ordering, base first and change first.

    ex-gates.py ROOT OUT [smoke]
"""
import json, os, re, statistics, subprocess, sys, time
root, out = sys.argv[1:3]
SMOKE = len(sys.argv) > 3 and sys.argv[3] == "smoke"
PAIRS = 1 if SMOKE else 6
LIMIT = 8.0
ERL = "/opt/homebrew/bin/erl"
res = {}
def save(): json.dump(res, open(out, "w"), indent=1)
def load5():
    v = subprocess.run(["sysctl", "-n", "vm.loadavg"], capture_output=True, text=True).stdout
    return float(v.strip("{} \n").split()[1])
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
def ew(side): return f"{root}/ew-{side}"
def request(side, guest):
    raw = f"{root}/raw-{guest}-{side}.terms"
    if os.path.exists(raw): os.remove(raw)
    env = {"ERL_LIBS": f"{ew(side)}/_build/default/lib"}
    if SMOKE: env["ARB_SMOKE"] = "1"
    text, l0, l1 = run([ERL, "-noshell", "+S", "10:10", "-pa", f"{ew(side)}/_build/default/lib/wasm/ebin",
                        "-pa", f"{ew(side)}/bench/paths", "-run", "requestbench", "main", "steady",
                        guest, "interp", "off", "none", raw], ew(side), env)
    m = re.search(r"median_us => ([\d.e+]+)", text)
    if "verdict => ok" not in text or not m:
        raise SystemExit("requestbench gave no median\n" + text[-2000:])
    return float(m.group(1)), l0, l1
def sqlite_paths(side):
    ps = []
    for d in sorted(os.listdir(f"{root}/ws/_build/test/lib")):
        if d != "wasm": ps += ["-pa", f"{root}/ws/_build/test/lib/{d}/ebin"]
    for d in sorted(os.listdir(f"{ew(side)}/_build/default/lib")):
        ps += ["-pa", f"{ew(side)}/_build/default/lib/{d}/ebin"]
    return ps + ["-pa", f"{root}/ws/_build/test/extras/benchmarks"]
def sqlite(side):
    db = f"{root}/db-{side}"
    subprocess.run(["rm", "-rf", db])
    text, l0, l1 = run([ERL, "-noshell"] + sqlite_paths(side) + ["-run", "wasm_sqlite_trace", "main", db], f"{root}/ws")
    for b in re.split(r"\n(?=\S)", text):
        if b.startswith("new guest") and "floor 262144 words" in b:
            return float(re.search(r"p50 (\d+) us, p99 (\d+) us", b).group(2)), l0, l1
    raise SystemExit("no new-guest block\n" + text[-2000:])
def qjs(side):
    text, l0, l1 = run([ERL, "-noshell", "-pa", f"{ew(side)}/bench/paths", "-run", "realbench", "main", "qjs", "off"],
                       ew(side), {"ERL_LIBS": f"{ew(side)}/_build/default/lib"})
    v = [float(x) for x in re.findall(r"run \d+\t([\d.]+) ms", text)]
    if not v: raise SystemExit("no realbench rounds\n" + text[-2000:])
    return statistics.median(v), l0, l1
ARMS = {"R1": lambda s: request(s, "qjs"), "R2": lambda s: request(s, "py"),
        "S1": sqlite, "Q1": qjs}
def pairs(arm, a, b):
    """Six pairs a-then-b, six b-then-a; ratio b over a."""
    f = ARMS[arm]; ab, ba, rows = [], [], []
    for i in range(PAIRS):
        x, *la = f(a); y, *lb = f(b); ab.append(y / x); rows.append(["ab", a, x, b, y, la, lb])
        save_rows(arm, rows)
    for i in range(PAIRS):
        y, *lb = f(b); x, *la = f(a); ba.append(y / x); rows.append(["ba", b, y, a, x, lb, la])
        save_rows(arm, rows)
    return statistics.median(ab), statistics.median(ba), rows
def save_rows(arm, rows):
    res.setdefault("partial", {})[arm] = rows; save()
for arm in ["R1", "R2", "S1", "Q1"]:
    entry = {"nulls": []}
    for attempt in range(3):
        nab, nba, nrows = pairs(arm, "base", "base")
        entry["nulls"].append({"ab": nab, "ba": nba, "rows": nrows})
        if 0.95 <= nab <= 1.05 and 0.95 <= nba <= 1.05: break
    else:
        entry["verdict"] = "inconclusive"; res[arm] = entry; save(); continue
    cab, cba, crows = pairs(arm, "base", "change")
    entry.update({"ab": cab, "ba": cba, "rows": crows,
                  "verdict": "pass" if cab <= 1.02 and cba <= 1.02 else "FAIL"})
    res[arm] = entry; save()
res["done"] = True; save()
print(json.dumps({k: (v.get("verdict"), v.get("ab"), v.get("ba")) for k, v in res.items() if k in ARMS}))
