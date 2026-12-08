#!/usr/bin/env python3
"""Measurement only. Paired ratios of a Step 3 screen directory.

usage: screen_report.py DIR...

A run's number: kernel, the mean of lookups 2 and 3; QuickJS, the minimum of
its 20 runs (us); SQLite, the minimum of its 5 rounds (us per select). Pair i
ran base first when i is odd. Ratio = change / base. Every pair is printed.
"""
import os, re, statistics, sys


def number(path):
    t = open(path).read()
    ls = [float(x) for x in re.findall(r'lookup [23] ([\d.]+) s', t)]
    if ls:
        v = statistics.mean(ls)
    else:
        m = re.search(r'^min ([\d.]+)', t, re.M)
        v = float(m.group(1)) if m else None
    loads = [float(x) for x in re.findall(r'load (?:start|end) \{ [\d.]+ ([\d.]+)', t)]
    return v, loads


N = int(os.environ.get("PAIRS", "6"))
for d in sys.argv[1:]:
    rows, loads = [], []
    for i in range(1, N + 1):
        b, lb = number(os.path.join(d, f'{i}-base.txt'))
        c, lc = number(os.path.join(d, f'{i}-change.txt'))
        loads += lb + lc
        rows.append((i, b, c, c / b if b and c else None))
    print(f'== {os.path.basename(d)}  5-min load {min(loads):.2f} to {max(loads):.2f}')
    for i, b, c, r in rows:
        order = 'base first' if i % 2 else 'change first'
        print(f'  pair {i} ({order}): base {b:.3f} change {c:.3f} ratio {r:.3f}')
    bf = [r for i, _, _, r in rows if i % 2]
    cf = [r for i, _, _, r in rows if not i % 2]
    print(f'  median: base first {statistics.median(bf):.3f}, '
          f'change first {statistics.median(cf):.3f}')
