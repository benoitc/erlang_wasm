#!/usr/bin/env python3
"""R1 confirmation, redb engine get_random_one_txn, after R1 failed in one
ordering (ab 1.009, ba 1.096) on two base runs at 44 us. Same builds, same
harness, same load rule as gates.py. A null set (base against base) and six
pairs per ordering of base against change, every run printed, and each side's
runs under 46 us counted. Diagnosis for the maintainer; R1's gate is not
changed by it.

    r1confirm.py ROOT OUT
"""
import json, statistics, sys
sys.argv = [sys.argv[0], sys.argv[1], sys.argv[2]]
exec(open(sys.argv[1] + "/gates.py").read().split("# SQLite: base, change")[0])
res = {}
res["null"] = pairs("R1 null", redb, "base", "base", ["get", "commit"], n=6); save()
res["r1"] = pairs("R1 confirm", redb, "base", "change", ["get", "commit"], n=6); save()
for name in ("null", "r1"):
    xs = [p["x"]["get"] for v in res[name]["pairs"].values() for p in v]
    ys = [p["y"]["get"] for v in res[name]["pairs"].values() for p in v]
    print(name, "x under 46 us: %d of %d, y under 46 us: %d of %d" % (
        sum(x < 46 for x in xs), len(xs), sum(y < 46 for y in ys), len(ys)), flush=True)
    print(name, "x", sorted(round(x, 2) for x in xs), flush=True)
    print(name, "y", sorted(round(y, 2) for y in ys), flush=True)
print("done", flush=True)
