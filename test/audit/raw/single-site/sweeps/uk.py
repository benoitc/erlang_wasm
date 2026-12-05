#!/usr/bin/env python3
"""The kernel's lookup over the arms of 96-uk-sweep.sh.

usage: uk.py OUTDIR NUM/DEN...

A run's number is the mean of its later lookups (the second and the third).
Odd sweeps ran the arms in the order native, pair, int, int2 (those the
sweep has) and even sweeps backwards; a ratio
is reported for the sweeps where its denominator ran first and for the others.
"""
import glob
import os
import re
import statistics
import sys

d = sys.argv[1]
runs = {}
loads = []
for f in glob.glob(d + '/*-*.txt'):
    t = open(f).read()
    i, arm = os.path.basename(f)[:-4].split('-', 1)
    ls = [float(x) for x in re.findall(r'lookup [23] ([\d.]+) s', t)]
    first = re.findall(r'lookup 1 ([\d.]+) s', t)
    loads += [float(x) for x in re.findall(r'load (?:start|end) \{ [\d.]+ ([\d.]+)', t)]
    if len(ls) == 2:
        runs[(int(i), arm)] = (statistics.mean(ls), float(first[0]), min(ls), max(ls))
print(f'5-minute load over all runs: {min(loads)} to {max(loads)}')
order = [a for a in ['native', 'pair', 'int', 'int2'] if any(k[1] == a for k in runs)]
for arm in order:
    v = [r for (i, a), r in runs.items() if a == arm]
    print(f'{arm}: n={len(v)} later lookups median {statistics.median(x[0] for x in v):.3f} s '
          f'({min(x[2] for x in v):.2f} to {max(x[3] for x in v):.2f}), '
          f'first lookup median {statistics.median(x[1] for x in v):.3f} s')
for pair in sys.argv[2:]:
    num, den = pair.split('/')
    sweeps = sorted({i for (i, a) in runs if a == num and (i, den) in runs})
    den_first = [i for i in sweeps if (order.index(den) < order.index(num)) == (i % 2 == 1)]
    num_first = [i for i in sweeps if i not in den_first]
    r = lambda idx: [runs[(i, num)][0] / runs[(i, den)][0] for i in idx]
    print(f'{pair}: {den} first {statistics.median(r(den_first)):.3f} (n={len(den_first)}, '
          f'{min(r(den_first)):.3f} to {max(r(den_first)):.3f}) / '
          f'{num} first {statistics.median(r(num_first)):.3f} (n={len(num_first)}, '
          f'{min(r(num_first)):.3f} to {max(r(num_first)):.3f})')
