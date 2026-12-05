#!/usr/bin/env python3
"""Paired ratios of each setting against base for the compile gates.

usage: gates.py OUTDIR FIELD-REGEX [SCALE] [LABEL...]

A run's number is the first group of FIELD-REGEX in its file. Odd sweeps ran
base first and even sweeps ran it last (lib.sh, order): a ratio is reported for
each. Labels default to none, wide and narrow.
"""
import glob
import os
import re
import statistics
import sys


def arm(d, label, pat):
    out = {}
    for f in glob.glob(f'{d}/*-{label}.txt'):
        i = int(os.path.basename(f).split('-')[0])
        m = re.search(pat, open(f).read())
        if m:
            out[i] = float(m.group(1))
    return out


def main():
    d, pat = sys.argv[1], sys.argv[2]
    scale = float(sys.argv[3]) if len(sys.argv) > 3 else 1.0
    labels = sys.argv[4:] or ['none', 'wide', 'narrow']
    loads = [float(x) for f in glob.glob(d + '/*.txt')
             for x in re.findall(r'load (?:start|end)\s*\{ [\d.]+ ([\d.]+)', open(f).read())]
    if loads:
        print(f'5-minute load over all runs: {min(loads)} to {max(loads)}')
    a = arm(d, 'base', pat)
    print(f'base: n={len(a)} median {statistics.median(a.values()) * scale:.1f}')
    for lab in labels:
        b = arm(d, lab, pat)
        odd = [b[i] / a[i] for i in a if i % 2 == 1 and i in b]
        even = [b[i] / a[i] for i in a if i % 2 == 0 and i in b]
        print(f'{lab}: n={len(b)} median {statistics.median(b.values()) * scale:.1f} '
              f'{lab}/base: base first {statistics.median(odd):.3f} (n={len(odd)}) / '
              f'{lab} first {statistics.median(even):.3f} (n={len(even)})')


main()
