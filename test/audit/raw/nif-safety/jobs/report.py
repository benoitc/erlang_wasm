#!/usr/bin/env python3
"""Paired ratios for every NIF safety set: per pair, change over base, by
ordering (odd pairs ran base first), the median of each ordering, the range
of each side, and the loads. A guest set has one number a run; a kernel set
(memk, fsk) has one a kernel, each judged on its own.
Usage: report.py OUT_DIR"""
import os, re, sys, statistics

KERNEL_SETS = ('m', 'm-null', 'f')

def number(text):
    """A guest run's number: CPython's median request, QuickJS's or
    SQLite's minimum, realbench's minimum of its three runs."""
    for key in ('median', 'min'):
        m = re.search(rf'^{key} ([0-9.]+)$', text, re.M)
        if m:
            return {'': float(m.group(1))}
    runs = [float(x) for x in re.findall(r'run \d+\t([0-9.]+) ms', text)]
    return {'': min(runs)} if runs else None

def kernels(text):
    ks = dict(re.findall(r'^([a-z_0-9:/+.]+) ([0-9.]+)$', text, re.M))
    ks.pop('load', None)
    return {k: float(v) for k, v in ks.items()} or None

def loads(text):
    return [float(x) for x in re.findall(r'^load (?:start|end) ([0-9.]+)$',
                                         text, re.M)]

out = sys.argv[1]
allloads = []
for name in sorted(os.listdir(out)):
    d = os.path.join(out, name)
    if not os.path.exists(os.path.join(d, '1-base.txt')):
        continue
    parse = kernels if name in KERNEL_SETS else number
    pairs, redone = [], 0
    for i in range(1, 13):
        b, c = (os.path.join(d, f'{i}-{s}.txt') for s in ('base', 'change'))
        if not (os.path.exists(b) and os.path.exists(c)):
            continue
        tb, tc = open(b).read(), open(c).read()
        allloads += loads(tb) + loads(tc)
        redone += sum(1 for f in os.listdir(d)
                      if f.startswith(f'{i}-') and '.redo' in f)
        pairs.append((i, parse(tb), parse(tc)))
    keys = sorted({k for _, nb, _ in pairs if nb for k in nb})
    print(f'== {name} ({len(pairs)} pairs, {redone} runs redone)')
    for k in keys:
        first, second, bs, cs = [], [], [], []
        for i, nb, nc in pairs:
            if not nb or not nc or k not in nb or k not in nc:
                continue
            bs.append(nb[k]); cs.append(nc[k])
            (first if i % 2 == 1 else second).append(nc[k] / nb[k])
        med = lambda xs: f'{statistics.median(xs):.3f}' if xs else '-'
        print(f'{k or name:24} base {min(bs):g}..{max(bs):g}  '
              f'change {min(cs):g}..{max(cs):g}  '
              f'base-first {med(first)}  change-first {med(second)}')
if allloads:
    print(f'loads {min(allloads):.2f}..{max(allloads):.2f}')
