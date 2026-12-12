#!/usr/bin/env python3
"""Paired ratios from timed.tsv, as gates.md reads them.

  report.py            every set: each number's pairs and median per
                       ordering, the gates, and the counts
  report.py null SET   exit 0 when every number's medians are within
                       [0.95, 1.05]
"""
import statistics
import sys

GATES = {
    "G-292": {"rs20_ns": 1.03, "rs100_ns": 1.03, "rs256_ns": 1.03,
              "r4k_ns": 0.80, "r64k_ns": 0.85, "ru_ns": 0.85,
              "rm_ns": 0.85, "ri_ns": 1.03, "rp_ns": 0.90, "d20_ns": 0.85},
    "G-291": {"rs20_ns": 1.02, "rs100_ns": 1.02, "rs256_ns": 1.02,
              "r4k_ns": 1.02, "r64k_ns": 1.02, "ru_ns": 1.02,
              "rm_ns": 1.12, "ri_ns": 1.02, "rp_ns": 1.02, "d20_ns": 1.02},
}
# Counts every change run of the 29.2 arm must stay under.
COUNTS = {"w4k": 64, "w64k": 64, "wd20": 40000}
REPORTED = ["w4k", "w64k", "wd20", "gets_long"]


def fields(rec):
    parts = rec.split()
    out = {"rc": parts[0], "l0": float(parts[1]), "l1": float(parts[2])}
    for p in parts[3:]:
        if "=" in p:
            k, v = p.split("=", 1)
            out[k] = v
    return out


def load(path="timed.tsv"):
    sets = {}
    for line in open(path):
        name, n, order, base, change = line.rstrip("\n").split("\t")
        sets.setdefault(name, []).append((int(n), order, fields(base),
                                          fields(change)))
    return sets


def numbers(f):
    return [k for k in f if k.endswith("_ns")]


def ratios(rows, key):
    by = {"bf": [], "cf": []}
    for _, order, b, c in rows:
        by[order].append((float(b[key]), float(c[key]),
                          float(c[key]) / float(b[key])))
    return by


def main():
    sets = load()
    if len(sys.argv) == 3 and sys.argv[1] == "null":
        rows = sets[sys.argv[2]]
        bad = []
        for k in numbers(rows[0][2]):
            by = ratios(rows, k)
            meds = [statistics.median(r[2] for r in by[o])
                    for o in ("bf", "cf")]
            if not all(0.95 <= m <= 1.05 for m in meds):
                bad.append("%s %.3f/%.3f" % (k, meds[0], meds[1]))
        print("%s null %s%s" % (sys.argv[2], "FAIL " if bad else "pass",
                                " ".join(bad)))
        sys.exit(1 if bad else 0)
    for name, rows in sets.items():
        loads = [r[2]["l0"] for r in rows] + [r[3]["l1"] for r in rows]
        print("== %s  (%d pairs, load %.2f to %.2f)" % (
            name, len(rows), min(loads), max(loads)))
        gates = GATES.get(name, {})
        for k in numbers(rows[0][2]):
            by = ratios(rows, k)
            line, meds = [], []
            for o in ("bf", "cf"):
                m = statistics.median(r[2] for r in by[o])
                meds.append(m)
                line.append("%s %.3f [%s]" % (o, m, " ".join(
                    "%.3f" % r[2] for r in by[o])))
            bs = sorted(r[0] for o in by for r in by[o])
            cs = sorted(r[1] for o in by for r in by[o])
            verdict = ""
            if k in gates:
                verdict = " gate <= %.2f: %s" % (
                    gates[k], "PASS" if all(m <= gates[k] for m in meds)
                    else "FAIL")
            print("  %-9s %s | base %.1f..%.1f change %.1f..%.1f ns%s" % (
                k, "  ".join(line), bs[0], bs[-1], cs[0], cs[-1], verdict))
        for k in REPORTED:
            b = sorted({int(r[2][k]) for r in rows})
            c = sorted({int(r[3][k]) for r in rows})
            verdict = ""
            if name == "G-292" and k in COUNTS:
                verdict = " gate < %d: %s" % (
                    COUNTS[k], "PASS" if max(c) < COUNTS[k] else "FAIL")
            print("  %-9s base %s change %s%s" % (k, b, c, verdict))


if __name__ == "__main__":
    main()
