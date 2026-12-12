#!/usr/bin/env python3
"""Paired ratios from timed.tsv, as gates.md reads them.

  report.py            every set: each number's pairs and median per ordering
  report.py null SET   exit 0 when every number's medians are within
                       [0.95, 1.05]
"""
import statistics
import sys

GATES = {"st_native_us": 1.03, "st_fallback_us": 1.03, "dn_us": 0.25,
         "df_us": 1.03, "d3_us": 0.25, "w1_ns": 1.03, "w4_ns": 0.95,
         "w16_ns": 0.80, "a_ns": 0.85, "a_fallback_ns": 1.03}
PROOF = {"s0_native": 0, "s0_fallback": 0, "sp_native": 1,
         "sp_fallback": 1, "dn_stats": 0, "d3_stats": 0}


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
    return [k for k in f if k.endswith("_us") or k.endswith("_ns")]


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
            meds = [statistics.median(r[2] for r in by[o]) for o in ("bf", "cf")]
            if not all(0.95 <= m <= 1.05 for m in meds):
                bad.append("%s %.3f/%.3f" % (k, meds[0], meds[1]))
        print("%s null %s%s" % (sys.argv[2], "FAIL " if bad else "pass",
                                " ".join(bad)))
        sys.exit(1 if bad else 0)
    for name, rows in sets.items():
        loads = [r[2]["l0"] for r in rows] + [r[3]["l1"] for r in rows]
        print("== %s  (%d pairs, load %.2f to %.2f)" % (
            name, len(rows), min(loads), max(loads)))
        for k in numbers(rows[0][2]):
            by = ratios(rows, k)
            line = []
            meds = []
            for o in ("bf", "cf"):
                m = statistics.median(r[2] for r in by[o])
                meds.append(m)
                line.append("%s %.3f [%s]" % (o, m, " ".join(
                    "%.3f" % r[2] for r in by[o])))
            bs = [r[0] for o in by for r in by[o]]
            cs = [r[1] for o in by for r in by[o]]
            verdict = ""
            if name.startswith("G-") and k in GATES:
                verdict = " gate <= %.2f: %s" % (
                    GATES[k], "PASS" if all(m <= GATES[k] for m in meds)
                    else "FAIL")
            print("  %-16s %s | base %d-%d chg %d-%d%s" % (
                k, "  ".join(line), min(bs), max(bs), min(cs), max(cs),
                verdict))
        for k, want in PROOF.items():
            if k in rows[0][3]:
                got = sorted({int(r[3][k]) for r in rows})
                base = sorted({int(r[2][k]) for r in rows})
                print("  %-16s change %s base %s%s" % (
                    k, got, base,
                    "" if not name.startswith("G-") else
                    (" proof PASS" if got == [want] else " proof FAIL")))


if __name__ == "__main__":
    main()
