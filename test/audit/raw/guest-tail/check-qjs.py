"""Check the null for all three realbench rounds, by launch and ordering."""
import re
import statistics
import sys
from pathlib import Path

runs = {}
pattern = (r"(?m)^(\d+) (AB|BA) ([AB]) (\S+) (\S+) "
           r"qjs-30k-js-iterations run 1\s+([\d.]+) ms\n"
           r"qjs-30k-js-iterations run 2\s+([\d.]+) ms\n"
           r"qjs-30k-js-iterations run 3\s+([\d.]+) ms")
for match in re.finditer(pattern, Path(sys.argv[1]).read_text()):
    pair, order, side, before, after, *values = match.groups()
    if max(float(before), float(after)) < 8:
        runs[int(pair), order, side] = list(map(float, values))
good = True
for order in ["AB", "BA"]:
    pairs = [(value, runs[i, order, "B"])
             for (i, o, side), value in runs.items()
             if order == o and side == "A"]
    assert len(pairs) == 6
    ratios = [statistics.median(b[i]/a[i] for a,b in pairs) for i in range(3)]
    print(order, *[round(ratio, 4) for ratio in ratios])
    good &= all(0.95 <= ratio <= 1.05 for ratio in ratios)
sys.exit(0 if good else 1)
