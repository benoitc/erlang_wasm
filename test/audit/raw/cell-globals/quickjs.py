#!/usr/bin/env python3
"""QuickJS compiled, erlang_wasm main 5b47d86 against tier-cell-globals
6a0bd32 (PR 1, G1.3 and G1.4). Six pairs per ordering, a null set (base
against base) first, fresh emulator per run, a run counts only if
the 5-minute load average is below 8 at both ends.

Gates, fixed before measuring:
  null: median paired ratio in 0.95..1.05 in both orderings, cold and warm;
  warm _start (each run's median of three): at or below 1.03;
  cold compile, trigger to publication: at or below 1.03;
  generated module size: equal (G1.2 showed identical Core);
  every run's output 864318946 and compiled/failed/crashed as expected
  (checked inside qjsbench, which fails the run otherwise).

    qjs-gates.py ROOT QJS_WASM OUT
"""
import json, re, statistics, subprocess, sys, time

root, qjs, out = sys.argv[1:4]
PAIRS, LIMIT, ATTEMPTS = 6, 8.0, 6
ERL = "/opt/homebrew/bin/erl"
BASE, CHANGE = root + "/ew-base", root + "/ew-change"

def load5():
    v = subprocess.run(["sysctl", "-n", "vm.loadavg"], capture_output=True, text=True).stdout
    return float(v.strip("{} \n").split()[1])

def bench(ew, tag):
    return ("cd %s && ERL_CRASH_DUMP_SECONDS=0 ERL_LIBS=%s/_build/default/lib %s -noshell "
            "-pa %s -run qjsbench main time '' %s %s" % (ew, ew, ERL, root, tag, qjs))

def parse(text):
    t = " ".join(text.split())
    # `failed => 0' is a compile counter; a crashed run prints `failed => {...}'.
    if re.search(r"failed => \{", t) or "cold_us =>" not in t:
        return None
    warm = [int(x) for x in re.search(r"warm_us => \[([0-9, ]+)\]", t).group(1).split(",")]
    return {"cold_us": int(re.search(r"cold_us => (\d+)", t).group(1)),
            "warm_us": warm, "warm_med_us": statistics.median(warm),
            "beam_bytes": int(re.search(r"beam_bytes => (\d+)", t).group(1)),
            "compiled": int(re.search(r"compiled => (\d+)", t).group(1)),
            "load_start": float(re.search(r"load_start => ([0-9.]+)", t).group(1)),
            "load_end": float(re.search(r"load_end => ([0-9.]+)", t).group(1)),
            "raw": t}

def run(ew, tag):
    for attempt in range(ATTEMPTS):
        while load5() >= LIMIT:
            time.sleep(15)
        l0 = load5()
        r = subprocess.run(bench(ew, tag), shell=True, capture_output=True, text=True)
        l1 = load5()
        rec = parse(r.stdout)
        if r.returncode != 0 or rec is None:
            raise SystemExit("run failed: %s\n%s%s" % (ew, r.stdout[-3000:], r.stderr[-2000:]))
        rec.update(attempts=attempt + 1, l0=l0, l1=l1, side=ew.rsplit("/", 1)[1])
        if l0 < LIMIT and l1 < LIMIT:
            return rec
    raise SystemExit("gave up under the load rule: " + ew)

METRICS = ["warm_med_us", "cold_us", "beam_bytes"]

def pairs(name, x_ew, y_ew):
    rec = {"ab": [], "ba": []}
    for i in range(PAIRS):
        x = run(x_ew, name); y = run(y_ew, name)
        rec["ab"].append({"x": x, "y": y, "ratio": {m: y[m] / x[m] for m in METRICS}})
        y = run(y_ew, name); x = run(x_ew, name)
        rec["ba"].append({"x": x, "y": y, "ratio": {m: y[m] / x[m] for m in METRICS}})
    med = {k: {m: statistics.median([p["ratio"][m] for p in v]) for m in METRICS}
           for k, v in rec.items()}
    print("%-10s %s" % (name, "  ".join(
        "%s ab %.3f ba %.3f" % (m, med["ab"][m], med["ba"][m]) for m in METRICS)), flush=True)
    for k in ("ab", "ba"):
        print("   %s warm %s" % (k, [(p["x"]["warm_med_us"], p["y"]["warm_med_us"]) for p in rec[k]]), flush=True)
        print("   %s cold %s" % (k, [(p["x"]["cold_us"], p["y"]["cold_us"]) for p in rec[k]]), flush=True)
    return {"pairs": rec, "median": med}

results = {}
results["null"] = pairs("null", BASE, BASE)
with open(out, "w") as f:
    json.dump(results, f, indent=1)
results["change"] = pairs("change", BASE, CHANGE)
with open(out, "w") as f:
    json.dump(results, f, indent=1)
print("done", flush=True)
