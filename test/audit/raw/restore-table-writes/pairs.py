"""Run from the benchmark build directory described in PERF.md."""
import csv
import os
import re
import statistics
import subprocess
import sys
import time

guest = sys.argv[1]
common = ["erl", "-noshell", "-pa", "lib/h1/ebin", "lib/h2/ebin",
          "lib/wasm_tools/ebin", "lib/wasm/ebin", "."]


def run(side):
    args = common + (["-pa", "change"] if side == "change" else [])
    start = os.getloadavg()[1]
    result = subprocess.check_output(args + ["-run", "restore_bench", "main",
                                              guest], text=True)
    end = os.getloadavg()[1]
    match = re.search(r"^fresh_us=(\d+) restored_us=(\d+)$", result, re.M)
    if not match:
        raise ValueError(result)
    return [int(v) for v in match.groups()] + [start, end]


writer = csv.writer(sys.stdout, lineterminator="\n", delimiter="\t")
fields = "set trial pair order side fresh_us restored_us load0 load1"
writer.writerow(fields.split())
for variant in ["null", "change"]:
    for trial in range(1, 4):
        ratios = {}
        for pair in range(1, 7):
            for order, sides in [("ab", ["base", variant]),
                                 ("ba", [variant, "base"])]:
                while True:
                    while os.getloadavg()[1] >= 8:
                        time.sleep(10)
                    rows = [run(side) for side in sides]
                    if all(max(row[-2:]) < 8 for row in rows):
                        break
                for side, row in zip(sides, rows):
                    writer.writerow([variant, trial, pair, order, side] + row)
                sys.stdout.flush()
                base, change = rows if order == "ab" else reversed(rows)
                for i in [0, 1]:
                    ratios.setdefault((order, i), []).append(change[i] / base[i])
        if variant != "null" or all(0.95 <= statistics.median(v) <= 1.05
                                    for v in ratios.values()):
            break
    else:
        sys.exit("null inconclusive")
