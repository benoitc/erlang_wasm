#!/usr/bin/env python3
"""i64 small-value wrap: base against change, perinstr rows, interpreted and
compiled. Three pairs per ordering, a null set first, a fresh emulator per
row group, a side counts only if the 5-minute load average is below 8 at
both ends.   i64gates.py ROOT OUT"""
import json, re, statistics, subprocess, sys, time
root, out = sys.argv[1:3]
PAIRS, LIMIT = 3, 8.0
ERL = "/opt/homebrew/bin/erl"
FILTERS = ["i64.add", "i64.shl", "i64.mul", "i32.add"]

def load5():
    v = subprocess.run(["sysctl", "-n", "vm.loadavg"], capture_output=True, text=True).stdout
    return float(v.strip("{} \n").split()[1])

def side(arm, tier):
    for _ in range(6):
        while load5() >= LIMIT:
            time.sleep(15)
        l0 = load5(); rows = {}
        for f in FILTERS:
            c = ("cd %s/%s && ERL_CRASH_DUMP_SECONDS=0 %s -noshell -pa _build/default/lib/*/ebin "
                 "-pa %s -run perinstr main %s '%s'" % (root, arm, ERL, root, tier, f))
            r = subprocess.run(c, shell=True, capture_output=True, text=True)
            for line in r.stdout.splitlines():
                m = re.match(r"^(\S.*?)\s{2,}(-?[\d.]+)\s+(-?[\d.]+)", line)
                if m and not line.startswith("snippet"):
                    rows[m.group(1).strip()] = float(m.group(2))
        if load5() < LIMIT and l0 < LIMIT:
            return rows
    raise SystemExit("load rule")

def pairs(name, x, y, tier):
    rec = {"ab": [], "ba": []}
    for _ in range(PAIRS):
        a = side(x, tier); b = side(y, tier); rec["ab"].append((a, b))
        b = side(y, tier); a = side(x, tier); rec["ba"].append((a, b))
    rows = sorted(rec["ab"][0][0])
    med = {}
    for r in rows:
        med[r] = {o: statistics.median([p[1][r] / p[0][r] for p in rec[o]]) for o in rec}
        print("%-8s %-4s %-22s ab %.3f ba %.3f  %s" % (name, tier, r, med[r]["ab"], med[r]["ba"],
              [(round(p[0][r], 2), round(p[1][r], 2)) for o in rec for p in rec[o]]), flush=True)
    return {"pairs": rec, "median": med}

res = {}
for tier in ["off", "on"]:
    res[tier] = {"null": pairs("null", "base", "base", tier),
                 "change": pairs("change", "base", "change", tier)}
    json.dump(res, open(out, "w"), indent=1)
print("done", flush=True)
