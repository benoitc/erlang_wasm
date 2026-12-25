#!/usr/bin/env python3 -I
"""Paired ratios B/A of a drive.sh output, per ordering, and their medians.

    pairs.py OUT [OUT ...]
"""
import statistics
import sys


def read(path):
    pairs = {}
    gave_up = []
    for line in open(path):
        parts = line.split()
        if len(parts) != 6:
            continue
        pair, order, side, l0, l1, fig = parts
        if fig == "gave-up":
            gave_up.append((pair, side))
            continue
        pairs.setdefault((int(pair), order), {})[side] = (float(fig), l0, l1)
    return pairs, gave_up


for path in sys.argv[1:]:
    pairs, gave_up = read(path)
    print(path)
    by_order = {"AB": [], "BA": []}
    for (pair, order), sides in sorted(pairs.items()):
        if "A" in sides and "B" in sides:
            a, b = sides["A"][0], sides["B"][0]
            r = b / a
            by_order[order].append(r)
            print(f"  pair {pair:2d} {order}  A {a:10.1f}  B {b:10.1f}  "
                  f"B/A {r:.4f}  load {sides['A'][1]}-{sides['B'][2]}")
    for order, rs in by_order.items():
        if rs:
            print(f"  {order}: n={len(rs)} median {statistics.median(rs):.4f} "
                  f"min {min(rs):.4f} max {max(rs):.4f}")
    if gave_up:
        print("  gave up:", gave_up)
