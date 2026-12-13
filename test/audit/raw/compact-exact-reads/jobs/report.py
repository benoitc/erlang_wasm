# PR 2 checkpoint 2: the gate table from out/runs.
import os, re, statistics, sys
R = sys.argv[1]
def nums(name):
    p = os.path.join(R, name)
    if not os.path.exists(p): return None
    m = re.findall(r'(w\d+[dn])=(\d+)', open(p).read())
    return {k: int(v) for k, v in m}
def table(prefix, a, b, label):
    for k in ('w4d', 'w4n', 'w64d', 'w64n'):
        for order in ('AB', 'BA'):
            rs, xs, ys = [], [], []
            for i in range(1, 7):
                x = nums(f'{prefix}-{order}{i}-{b}')
                y = nums(f'{prefix}-{order}{i}-{a}')
                if x and y:
                    rs.append(x[k] / y[k]); xs.append(x[k]); ys.append(y[k])
            if rs:
                print(f'{label} {k} {order}: '
                      f'median {statistics.median(rs):.3f} of {len(rs)}; '
                      f'{b} {min(xs)}-{max(xs)} ns, '
                      f'{a} {min(ys)}-{max(ys)} ns')
table('n', 'a', 'b', 'null')
table('g', 'base', 'change', 'gate')
loads = [re.search(r'load ([\d.]+) ([\d.]+) rc',
                   open(os.path.join(R, f)).read())
         for f in os.listdir(R) if '.' not in f]
loads = [(float(m.group(1)), float(m.group(2))) for m in loads if m]
retries = len([f for f in os.listdir(R) if '.fail' in f])
print(f'load start {min(l[0] for l in loads)}-{max(l[0] for l in loads)}, '
      f'end {min(l[1] for l in loads)}-{max(l[1] for l in loads)}, '
      f'runs {len(loads)}, retries {retries}')
