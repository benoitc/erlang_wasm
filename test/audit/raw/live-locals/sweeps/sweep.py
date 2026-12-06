#!/usr/bin/env python3
"""Paired ratios between the arms of an rbsweep.sh or sqlsweep.sh set.

usage: sweep.py OUTDIR sqlite|qjs [FIELD] [--load MAX] [--arms A,B,C] NUM/DEN...

A run's number is the lowest round of its launch: `RESULT min' for
sqlitebench (or FIELD `compile', the warm-up's compile in ms), the fastest
of realbench's three runs for qjs. Odd sweeps ran the arms in the order
given to the sweep script, which --arms repeats (default: the labels in
alphabetical order), and even sweeps backwards. A ratio NUM/DEN is reported
for the sweeps where DEN ran first and for those where NUM did.
A run whose 5-minute load average was MAX (4.5) or more at its start or
end is not counted and is listed.
"""
import os
import re
import statistics
import sys


def loads(text):
    return [float(five) for _one, five in
            re.findall(r'load (?:start|end)\s+\{?\s*([\d.]+)\s+([\d.]+)', text)]


def value(text, kind, field):
    if kind == 'qjs':
        ms = [float(x) for x in re.findall(r'qjs-30k-js-iterations run \d+\s+([\d.]+) ms', text)]
        return min(ms) if len(ms) == 3 else None
    if field == 'compile':
        m = re.search(r'compiled_tier_compile.*?us => (\d+)', text, re.S)
        return int(m.group(1)) / 1000 if m else None
    m = re.search(r'RESULT min ([\d.]+)', text)
    return float(m.group(1)) if m else None


def main():
    args = sys.argv[1:]
    maxload = 4.5
    if '--load' in args:
        i = args.index('--load')
        maxload = float(args[i + 1])
        del args[i:i + 2]
    given = None
    if '--arms' in args:
        i = args.index('--arms')
        given = args[i + 1].split(',')
        del args[i:i + 2]
    out, kind = args[0], args[1]
    rest = args[2:]
    field = 'min'
    if rest and '/' not in rest[0]:
        field = rest.pop(0)
    runs, dropped, seen = {}, [], []
    for f in sorted(os.listdir(out)):
        m = re.match(r'(\d+)-(\w+)\.txt$', f)
        if not m:
            continue
        text = open(os.path.join(out, f)).read()
        ls = loads(text)
        v = value(text, kind, field)
        seen += ls
        if len(ls) < 2 or max(ls) >= maxload or v is None:
            dropped.append(f)
            continue
        runs[(int(m.group(1)), m.group(2))] = v
    arms = given or sorted({a for _i, a in runs})
    for a in arms:
        vs = [v for (_i, b), v in runs.items() if b == a]
        print(f'{a}: n={len(vs)} median {statistics.median(vs):.3f} min {min(vs):.3f} max {max(vs):.3f}')
    for spec in rest:
        num, den = spec.split('/')
        first, second = [], []
        for i in sorted({i for i, _a in runs}):
            if (i, num) in runs and (i, den) in runs:
                r = runs[(i, num)] / runs[(i, den)]
                den_first = (arms.index(den) < arms.index(num)) == (i % 2 == 1)
                (first if den_first else second).append(r)
        fmt = lambda rs: f'{statistics.median(rs):.3f} (n={len(rs)})' if rs else 'none'
        print(f'{num}/{den}: {den} first {fmt(first)} / {num} first {fmt(second)}')
    if seen:
        print(f'5-minute load over all runs: {min(seen):.2f} to {max(seen):.2f}; counted below {maxload}')
    if dropped:
        print('not counted:', ' '.join(dropped))


if __name__ == '__main__':
    main()
