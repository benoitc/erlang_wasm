#!/usr/bin/env python3
"""Paired ratios from timed.tsv, as gates.md reads them.

  report.py            every set: each pair, the median per ordering
  report.py null SET   exit 0 when SET's medians are within [0.95, 1.05]
"""
import statistics
import sys

GATES = {"G-H": 1.00, "G-L": 1.05, "G-F": 0.50}


def fields(rec):
    parts = rec.split()
    out = {"rc": parts[0], "l0": parts[1], "l1": parts[2]}
    for p in parts[3:]:
        if "=" in p:
            k, v = p.split("=", 1)
            out[k] = v
    return out


def metric(f):
    for k in ("median_us", "total_us", "restore_us"):
        if k in f:
            return k, float(f[k])
    raise ValueError(f)


def load(path="timed.tsv"):
    sets = {}
    with open(path) as fh:
        for line in fh:
            name, n, order, base, change = line.rstrip("\n").split("\t")
            sets.setdefault(name, []).append(
                (int(n), order, fields(base), fields(change)))
    return sets


def summary(rows):
    by = {"bf": [], "cf": []}
    for n, order, b, c in rows:
        _, vb = metric(b)
        _, vc = metric(c)
        by[order].append((n, vb, vc, vc / vb, b, c))
    return by


def main():
    sets = load()
    if len(sys.argv) == 3 and sys.argv[1] == "null":
        by = summary(sets[sys.argv[2]])
        meds = [statistics.median(r[3] for r in by[o]) for o in ("bf", "cf")]
        ok = all(0.95 <= m <= 1.05 for m in meds)
        print("%s null %s: %s" % (sys.argv[2], "pass" if ok else "FAIL",
                                  " / ".join("%.3f" % m for m in meds)))
        sys.exit(0 if ok else 1)
    for name, rows in sets.items():
        by = summary(rows)
        key, _ = metric(rows[0][2])
        print("== %s (%s, change over base)" % (name, key))
        meds = []
        for o in ("bf", "cf"):
            rs = by[o]
            if not rs:
                continue
            m = statistics.median(r[3] for r in rs)
            meds.append(m)
            print("  %s: median %.3f  pairs %s" % (
                o, m, " ".join("%.3f" % r[3] for r in rs)))
            print("      base %s" % " ".join("%.0f" % r[1] for r in rs))
            print("      chg  %s" % " ".join("%.0f" % r[2] for r in rs))
            loads = [float(r[4]["l0"]) for r in rs] + \
                [float(r[5]["l1"]) for r in rs]
            print("      load %.2f to %.2f" % (min(loads), max(loads)))
            extra = [k for k in ("start_us", "load_us", "preload_us",
                                 "first_us", "destroy_us", "pages_per",
                                 "rss_kb_per", "p90_us", "min_us",
                                 "engine", "entered", "native_mems",
                                 "capture_engine", "capture_native_mems",
                                 "kind")
                     if k in rs[0][4]]
            for k in extra:
                print("      %-20s base %s | chg %s" % (
                    k, " ".join(r[4].get(k, "-") for r in rs),
                    " ".join(r[5].get(k, "-") for r in rs)))
        base = name.split(".")[0]
        if base in GATES and len(meds) == 2:
            lim = GATES[base]
            print("  gate at most %.2f: %s" % (
                lim, "PASS" if all(m <= lim for m in meds) else "FAIL"))


if __name__ == "__main__":
    main()
