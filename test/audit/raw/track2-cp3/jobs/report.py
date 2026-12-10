#!/usr/bin/env python3
"""Paired ratios for every Checkpoint 3 set: per pair, change over base, by
ordering (odd pairs ran base first), median of each ordering, and every run's
number and loads. Usage: report.py OUT_DIR"""
import os, re, sys, statistics

def number(path):
    """A run's number: CPython's median request, QuickJS's or SQLite's
    minimum, realbench's minimum of its three runs."""
    t = open(path).read()
    for key in ('median', 'min'):
        m = re.search(rf'^{key} ([0-9.]+)$', t, re.M)
        if m:
            return float(m.group(1))
    runs = [float(x) for x in re.findall(r'run \d+\t([0-9.]+) ms', t)]
    return min(runs) if runs else None

def loads(path):
    t = open(path).read()
    return re.findall(r'load (?:start|end) \{ ([0-9.]+) ([0-9.]+)', t)

out = sys.argv[1]
for name in sorted(os.listdir(out)):
    d = os.path.join(out, name)
    if not os.path.isdir(d) or not os.path.exists(os.path.join(d, '1-base.txt')):
        continue
    rows, first, second = [], [], []
    for i in range(1, 13):
        b, c = (os.path.join(d, f'{i}-{s}.txt') for s in ('base', 'change'))
        if not (os.path.exists(b) and os.path.exists(c)):
            continue
        nb, nc = number(b), number(c)
        if nb is None or nc is None:
            rows.append(f'  pair {i}: unreadable'); continue
        r = nc / nb
        (first if i % 2 == 1 else second).append(r)
        rows.append(f'  pair {i} ({"base first" if i % 2 else "change first"}): '
                    f'base {nb:g} change {nc:g} ratio {r:.3f}')
    med = lambda xs: f'{statistics.median(xs):.3f}' if xs else '-'
    print(f'{name}: base-first {med(first)}  change-first {med(second)}  '
          f'({len(first)}+{len(second)} pairs)')
    print('\n'.join(rows))
