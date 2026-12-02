#!/usr/bin/env python3
"""Paired ratios of a pairs.sh or rbpairs.sh set: B over A, by ordering.

usage: pairs.py OUTDIR [sqlite|qjs] [FIELD]

A run's number is the lowest round of its launch: `RESULT min' for
sqlitebench (or FIELD, e.g. `compile', the warm-up's compile in ms), the
fastest of realbench's runs for qjs. Pairs 1, 3, 5... ran A first (ab),
2, 4, 6... B first (ba). A run whose 5-minute load average was 2.5 or more
at its start or end is not counted and is listed.
"""
import os
import re
import statistics
import sys


def load_ok(text):
    loads = re.findall(r'load (?:start|end)\s+\{?\s*([\d.]+)\s+([\d.]+)', text)
    return all(float(five) < 2.5 for _one, five in loads) and len(loads) >= 2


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
    out, kind = sys.argv[1], (sys.argv[2] if len(sys.argv) > 2 else 'sqlite')
    field = sys.argv[3] if len(sys.argv) > 3 else 'min'
    pairs = {}
    for f in os.listdir(out):
        m = re.match(r'(\d+)-([ab])\.txt$', f)
        if m:
            pairs.setdefault(int(m.group(1)), {})[m.group(2)] = \
                open(os.path.join(out, f)).read()
    by = {'ab': [], 'ba': []}
    print('pair order        A         B   B/A')
    for i in sorted(pairs):
        p = pairs[i]
        if 'a' not in p or 'b' not in p:
            continue
        order = 'ab' if i % 2 == 1 else 'ba'
        a, b = value(p['a'], kind, field), value(p['b'], kind, field)
        ok = load_ok(p['a']) and load_ok(p['b'])
        if a is None or b is None:
            print('%4d %s   missing a result' % (i, order))
            continue
        r = b / a
        print('%4d %s   %8.2f  %8.2f  %.3f%s' % (i, order, a, b, r,
                                               '' if ok else '  (load, not counted)'))
        if ok:
            by[order].append((r, a, b))
    for order, rs in by.items():
        if rs:
            print('%s: %d pairs, median B/A %.3f (A median %.2f, B median %.2f, '
                  'A %.2f..%.2f, B %.2f..%.2f)' % (
                      order, len(rs), statistics.median(r for r, _, _ in rs),
                      statistics.median(a for _, a, _ in rs),
                      statistics.median(b for _, _, b in rs),
                      min(a for _, a, _ in rs), max(a for _, a, _ in rs),
                      min(b for _, _, b in rs), max(b for _, _, b in rs)))


if __name__ == '__main__':
    main()
