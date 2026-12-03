"""Run from the repo root. See PERF.md for the build directories and gates."""
import csv
import os
from pathlib import Path
import statistics
import subprocess
import sys
import time

root = Path(sys.argv[1])
variant = sys.argv[2]
guests = dict(arg.split("=", 1) for arg in sys.argv[3:])
if not guests or variant not in {"null", "body", "cap", "both"}:
    sys.exit("pairs.py BUILD_DIR null|body|cap|both NAME=MODULE.wasm ...")
fields = ("trial pair order guest mode side cold_us hit_us reload_us "
          "rss_bytes load0 load1").split()
out = csv.writer(sys.stdout, delimiter="\t", lineterminator="\n")
out.writerow(fields)


def run(guest, mode, side):
    args = ["erl", "-noshell", "-pa", "_build/default/lib/h1/ebin",
            "_build/default/lib/h2/ebin", str(root / "base/wasm/ebin")]
    if side != "base" and variant != "null":
        args += ["-pa", str(root / variant / "ebin")]
    args += ["-pa", str(root), "-run", "load_peak", "main", guests[guest], mode]
    start = os.getloadavg()[1]
    with subprocess.Popen(args, stdout=subprocess.PIPE) as p:
        output = p.stdout.read()
        _, status, usage = os.wait4(p.pid, 0)
        p.returncode = os.waitstatus_to_exitcode(status)
        if p.returncode:
            raise RuntimeError(output)
    end = os.getloadavg()[1]
    us = list(map(int, output.split()))
    if len(us) != (1 if mode == "cold" else 3):
        raise ValueError(f"unexpected {mode} timing output: {output!r}")
    rss = usage.ru_maxrss * (1 if sys.platform == "darwin" else 1024)
    return us + [""] * (3 - len(us)) + [rss, start, end]


for trial in range(1, 4):
    ratios = {}
    for pair in range(1, 7):
        orders = [("ab", ["base", variant]), ("ba", [variant, "base"])]
        for order, sides in orders:
            for guest in guests:
                for mode in ["cold", "warm"]:
                    while True:
                        while os.getloadavg()[1] >= 8:
                            time.sleep(10)
                        rows = [run(guest, mode, side) for side in sides]
                        if max(max(row[-2:]) for row in rows) < 8:
                            break
                    for side, row in zip(sides, rows):
                        labels = [trial, pair, order, guest, mode, side]
                        out.writerow(labels + row)
                    sys.stdout.flush()
                    a, b = rows if order == "ab" else reversed(rows)
                    metric = 0 if mode == "cold" else 2
                    group = ratios.setdefault((order, guest, mode), [])
                    group.append(b[metric] / a[metric])
    if variant != "null" or all(0.95 <= statistics.median(v) <= 1.05
                                for v in ratios.values()):
        break
else:
    sys.exit("null comparison inconclusive after three sets")
