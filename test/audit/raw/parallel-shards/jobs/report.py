# Parallel precompile, checkpoint 2: the gate table from out/runs.
import re, os, statistics, sys
R = sys.argv[1]
def read(name):
    p = os.path.join(R, name)
    return open(p).read() if os.path.exists(p) else None
def num(text, kind):
    if text is None: return None
    if kind == 'build':
        m = re.search(r'build us=(\d+)', text); return int(m.group(1)) / 1e6 if m else None
    if kind == 'rss':
        m = re.search(r'(\d+)\s+maximum resident set size', text)
        return int(m.group(1)) / 2**30 if m else None
    if kind in ('qjs', 'sqlite'):
        m = re.search(r'^min ([\d.]+)', text, re.M); return float(m.group(1)) if m else None
    if kind == 'cpython':
        m = re.search(r'median_us=(\d+)', text); return int(m.group(1)) if m else None
    if kind == 'realbench':
        v = [float(x) for x in re.findall(r'run \d+\t([\d.]+) ms', text)]
        return min(v) if v else None
def load(text):
    m = re.search(r'load ([\d.]+) ([\d.]+) rc', text or '')
    return (float(m.group(1)), float(m.group(2))) if m else None
def pairs(prefix, a, b, kind, n):
    out = {}
    for order in ('AB', 'BA'):
        rs = []
        for p in range(1, n + 1):
            x = num(read(f'{prefix}-{order}{p}-{b}'), kind)
            y = num(read(f'{prefix}-{order}{p}-{a}'), kind)
            if x is not None and y is not None: rs.append((x, y, x / y))
        out[order] = rs
    return out
def show(label, prefix, a, b, kind, n, unit):
    ps = pairs(prefix, a, b, kind, n)
    for order, rs in ps.items():
        if not rs: print(f'{label} {order}: no pairs'); continue
        med = statistics.median([r for _, _, r in rs])
        xs = ', '.join(f'{x:.3f}' for x, _, _ in rs); ys = ', '.join(f'{y:.3f}' for _, y, _ in rs)
        print(f'{label} {order}: median {med:.3f} of {len(rs)}; {b} [{xs}] {unit}; {a} [{ys}] {unit}')
for w in ('cpython', 'qjs', 'sqlite'):
    show(f'P1-BT {w}', f'bt-{w}', 'base', 'change', 'build', 2, 's')
show('P1-RSS cpython', 'bt-cpython', 'base', 'change', 'rss', 2, 'GB')
for w in ('qjs', 'sqlite', 'cpython'):
    show(f'P1-W null {w}', f'wn-{w}', 'a', 'b', w, 6, '')
    show(f'P1-W {w}', f'w-{w}', 'one', 'auto', w, 6, '')
show('P1-R null', 'rn', 'a', 'b', 'realbench', 6, 'ms')
show('P1-R', 'r', 'base', 'change', 'realbench', 6, 'ms')
loads = [load(open(os.path.join(R, f)).read()) for f in os.listdir(R) if '.' not in f]
loads = [l for l in loads if l]
if loads:
    print(f'load: start {min(l[0] for l in loads)}-{max(l[0] for l in loads)}, '
          f'end {min(l[1] for l in loads)}-{max(l[1] for l in loads)}, runs {len(loads)}')
print('retries:', len([f for f in os.listdir(R) if '.fail' in f]))
