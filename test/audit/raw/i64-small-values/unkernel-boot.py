#!/usr/bin/env python3
"""unkernel boot to prompt, erlang_wasm main 6a13b14 against i64-small-values
74c6de6. Short form agreed with the maintainer: three pairs per ordering, a
null set (base against base) first, fresh emulator per run, a run counts only
if the 5-minute load average is below 8 at both ends.

Gates, fixed before measuring:
  null: median paired ratio in 0.95..1.05 in both orderings;
  no slowdown: prompt_ms median paired ratio at or below 1.03 in both
  orderings, for each arm.
Collections and words reclaimed are reported, not gated.

    gates.py ROOT OUT
"""
import json, re, statistics, subprocess, sys, time

root, out = sys.argv[1:3]
PAIRS, LIMIT, ATTEMPTS = 3, 8.0, 6
ERL = "/opt/homebrew/bin/erl"
UKB = root + "/../ukb"
BASE, CHANGE = root + "/ew-base", root + "/ew-change"
COMMITTED = UKB + "/_build/default/lib/unkernel_beam/ebin"
NOFLOOR = root + "/../variants/nofloor"

def load5():
    v = subprocess.run(["sysctl", "-n", "vm.loadavg"], capture_output=True, text=True).stdout
    return float(v.strip("{} \n").split()[1])

def boot(ew, variant):
    return ("cd %s && ERL_CRASH_DUMP_SECONDS=0 %s -noshell -pa _build/default/lib/*/ebin "
            "-pa %s -run ukg2 main x %s %s" % (UKB, ERL, root, ew, variant))

def run(cmd):
    for attempt in range(ATTEMPTS):
        while load5() >= LIMIT:
            time.sleep(15)
        l0 = load5()
        r = subprocess.run(cmd, shell=True, capture_output=True, text=True)
        l1 = load5()
        line = [l for l in r.stdout.splitlines() if l.startswith("RESULT")]
        if r.returncode != 0 or not line:
            raise SystemExit("run failed: %s\n%s%s" % (cmd, r.stdout[-2000:], r.stderr[-2000:]))
        rec = dict(re.findall(r"(\w+)=(\S+)", line[-1]))
        rec["attempts"] = attempt + 1
        if l0 < LIMIT and l1 < LIMIT:
            return rec
    raise SystemExit("gave up under the load rule: " + cmd)

METRICS = ["prompt_ms", "gcs", "reclaimed_mib"]

def ratios(x, y):
    return {m: float(y[m]) / float(x[m]) for m in METRICS}

def pairs(name, x_cmd, y_cmd):
    rec = {"ab": [], "ba": []}
    for _ in range(PAIRS):
        x = run(x_cmd); y = run(y_cmd)
        rec["ab"].append({"x": x, "y": y, "ratio": ratios(x, y)})
        y = run(y_cmd); x = run(x_cmd)
        rec["ba"].append({"x": x, "y": y, "ratio": ratios(x, y)})
    med = {k: {m: statistics.median([p["ratio"][m] for p in v]) for m in METRICS}
           for k, v in rec.items()}
    print("%-22s %s" % (name, "  ".join(
        "%s ab %.3f ba %.3f" % (m, med["ab"][m], med["ba"][m]) for m in METRICS)),
        flush=True)
    for k in ("ab", "ba"):
        print("   %s %s" % (k, [(p["x"]["prompt_ms"], p["y"]["prompt_ms"]) for p in rec[k]]),
              flush=True)
    return {"pairs": rec, "median": med}

results = {}
def gate(name, base_cmd, change_cmd):
    results[name] = {"null": pairs(name + " null", base_cmd, base_cmd)}
    with open(out, "w") as f:
        json.dump(results, f, indent=1)
    results[name]["change"] = pairs(name, base_cmd, change_cmd)
    with open(out, "w") as f:
        json.dump(results, f, indent=1)

gate("committed", boot(BASE, COMMITTED), boot(CHANGE, COMMITTED))
gate("no floor", boot(BASE, NOFLOOR), boot(CHANGE, NOFLOOR))
print("done", flush=True)
