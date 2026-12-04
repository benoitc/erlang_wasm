"""python3 pairs.py BASE_LIB CHANGE_LIB DRIVER_DIR null|change"""
import os
import re
import statistics
import subprocess
import sys
import time

base, change, driver, kind = sys.argv[1:]
def run(lib, quality):
    while True:
        before = os.getloadavg()[1]
        if before >= 8:
            time.sleep(20)
            continue
        p = subprocess.run(
            ["/usr/bin/time", "-l", "erl", "+S", "4", "-noshell", "-pa",
             driver, "-run", "guestcross", "main", quality, "time"],
            env=dict(os.environ, ERL_LIBS=lib), text=True, capture_output=True,
            check=True)
        after = os.getloadavg()[1]
        fields = re.fullmatch(quality + r" time (\d+) (\d+) (\d+) (\d+)\s*",
                              p.stdout)
        rss = re.search(r"(\d+)\s+maximum resident set size", p.stderr)
        row = [int(x) for x in fields.groups()] + [int(rss[1])]
        if after < 8:
            return row, before, after
        print("rejected", before, after, row, file=sys.stderr, flush=True)

print("set quality pair order side validate_us compiler_wait_us cold_us "
      "warm_us rss_bytes load_before load_after", flush=True)
for q in ["baseline", "full"]:
    ratios = {"AB": [], "BA": []}
    for pair in range(12):
        order = ["AB", "BA"][pair % 2]
        rows = {}
        for arm in order:
            row, a, b = run(base if arm == "A" or kind == "null" else change, q)
            rows[arm] = row
            print(kind, q, pair, order, arm, *row, a, b, flush=True)
        ratios[order].append([y/x for x,y in zip(rows["A"], rows["B"])])
    for order, values in ratios.items():
        print("#", q, order, *[round(statistics.median(col), 4)
                               for col in zip(*values)], flush=True)
