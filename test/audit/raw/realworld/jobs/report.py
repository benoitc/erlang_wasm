"""Summarise raw/realworld runs: python3 report.py OUT."""
import glob
import os
import re
import statistics
import sys

out = sys.argv[1]
runs = os.path.join(out, "runs")


def fields(path):
    text = open(path).read()
    d = {k: int(v) for k, v in re.findall(r"(\w+)=(\d+)\b", text)}
    m = re.search(r"^real ([\d.]+)", text, re.M)
    if m:
        d["real_ms"] = float(m.group(1)) * 1000
    m = re.search(r"^load ([\d.]+) ([\d.]+) rc", text, re.M)
    d["load"] = (float(m.group(1)), float(m.group(2)))
    return d


def span(xs, fmt):
    return "%s (%s to %s)" % (fmt(statistics.median(xs)), fmt(min(xs)),
                              fmt(max(xs)))


ms = lambda us: "%.1f ms" % (us / 1000)
s = lambda us: "%.2f s" % (us / 1e6)
kib = lambda b: "%d KiB" % round(b / 1024)
progs = ["markdown", "jaq", "blake3", "blake3_simd", "plugin"]
loads = []

for p in progs:
    f = open(os.path.join(out, "profile-" + p)).read()
    print(f.splitlines()[0])
print()
print("build: median of six (min to max); unit bytes; units")
for p in progs:
    for k in ["words64", "native"]:
        rs = [fields(f) for f in
              sorted(glob.glob("%s/build-%s-%s-?" % (runs, p, k)))]
        loads += [r["load"] for r in rs]
        sizes = sorted({r["bytes"] for r in rs})
        print("%-12s %-8s n=%d %s  bytes %s  units %s" % (
            p, k, len(rs), span([r["build_us"] for r in rs], s),
            ",".join(map(str, sizes)), rs[0]["units"]))
print()
print("run: median of six (min to max)")
for p in progs:
    for e in ["interp", "compiled", "native"]:
        rs = [fields(f) for f in
              sorted(glob.glob("%s/run-%s-%s-?" % (runs, p, e)))]
        loads += [r["load"] for r in rs]
        print("%-12s %-8s n=%d cold %s | warm %s | memory %s | entered %s "
              "compiled %s" % (
                  p, e, len(rs), span([r["cold_us"] for r in rs], ms),
                  span([r["warm_us"] for r in rs], ms),
                  span([r["memory_bytes"] for r in rs], kib),
                  sorted({r["entered"] for r in rs}),
                  sorted({r["compiled"] for r in rs})))
print()
rs = [fields(f) for f in sorted(glob.glob("%s/python-run-?" % runs))]
loads += [r["load"] for r in rs]
cold = statistics.median([r["cold_us"] for r in rs])
print("P4-C n=%d cold %s | wall %s | request %s | captures %s entered %s "
      "compiled %s" % (
          len(rs), span([r["cold_us"] for r in rs], s),
          span([r["real_ms"] * 1000 for r in rs], s),
          span([r["request_us"] for r in rs], ms),
          sorted({r["captures"] for r in rs}),
          sorted({r["entered"] for r in rs}),
          sorted({r["compiled"] for r in rs})))
print("P4-C median %.3f s, at most 1.5 s: %s" % (
    cold / 1e6, "passes" if cold <= 1.5e6 else "misses"))
retries = glob.glob("%s/*.fail*" % runs)
print("load start %.2f-%.2f, end %.2f-%.2f, runs %d, retries %d" % (
    min(l[0] for l in loads), max(l[0] for l in loads),
    min(l[1] for l in loads), max(l[1] for l in loads), len(loads),
    len(retries)))
