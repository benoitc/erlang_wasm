# PR 3 checkpoint 2: the gate table from out/runs.
import os, re, statistics, sys
R = sys.argv[1]
def num(name, key):
    p = os.path.join(R, name)
    if not os.path.exists(p):
        return None
    t = open(p).read()
    if key == 'ms':
        v = [float(x) for x in re.findall(r'run \d+\t([\d.]+) ms', t)]
        return min(v) if v else None
    m = re.search(key + r'=(\d+)', t)
    return int(m.group(1)) if m else None
def table(f, key, unit):
    for kind, a, b in (('null', 'a', 'b'), ('gate', 'base', 'change')):
        tag = 'n' if kind == 'null' else 'g'
        for order in ('AB', 'BA'):
            rs, xs, ys = [], [], []
            for i in range(1, 7):
                x = num(f'{f}-{tag}-{order}{i}-{b}', key)
                y = num(f'{f}-{tag}-{order}{i}-{a}', key)
                if x is not None and y is not None:
                    rs.append(x / y); xs.append(x); ys.append(y)
            if rs:
                print(f'{f} {key} {kind} {order}: '
                      f'median {statistics.median(rs):.3f} of {len(rs)} '
                      f'(each {", ".join(f"{r:.3f}" for r in rs)}); '
                      f'{b} {min(xs)}-{max(xs)} {unit}, '
                      f'{a} {min(ys)}-{max(ys)} {unit}')
table('scan', 'scan_us', 'us')
table('scan', 'words', 'words')
table('qoff', 'ms', 'ms')
table('qon', 'ms', 'ms')
files = [f for f in os.listdir(R) if '.' not in f]
loads = [re.search(r'load ([\d.]+) ([\d.]+) rc',
                   open(os.path.join(R, f)).read()) for f in files]
loads = [(float(m.group(1)), float(m.group(2))) for m in loads if m]
retries = len([f for f in os.listdir(R) if '.fail' in f])
print(f'load start {min(l[0] for l in loads)}-{max(l[0] for l in loads)}, '
      f'end {min(l[1] for l in loads)}-{max(l[1] for l in loads)}, '
      f'runs {len(loads)}, retries {retries}')
