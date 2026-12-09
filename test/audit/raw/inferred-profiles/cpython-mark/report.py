"""A2 report: builds and timed pairs. usage: report.py builds.tsv timed.tsv"""
import re, statistics as st, sys

def kv(s):
    return {k: int(v) for k, v in re.findall(r'(\w+)=(-?\d+)', s)}

builds = {}
for line in open(sys.argv[1]):
    f = line.rstrip('\n').split('\t')
    d = kv(f[5])
    builds.setdefault(f[0], {})[f[1]] = dict(
        us=d['us'], bytes=d['bytes'], rss=int(f[3].split('=')[1]),
        load=f[4].split('=')[1])
print('builds (order 1: since-load first; order 2: since-mark first)')
for mode in ('handle', 'entry'):
    L, M = builds.get(mode + '-load', {}), builds.get(mode + '-mark', {})
    for o in ('1', '2'):
        if o in L and o in M:
            l, m = L[o], M[o]
            print('  %-6s order %s: load %6.1f s %5.2f GB %8d B | mark %6.1f s'
                  ' %5.2f GB %8d B | time %.3f rss %.3f bytes %.3f'
                  ' | load %s / %s' % (
                      mode, o, l['us'] / 1e6, l['rss'] / 1e9, l['bytes'],
                      m['us'] / 1e6, m['rss'] / 1e9, m['bytes'],
                      m['us'] / l['us'], m['rss'] / l['rss'],
                      m['bytes'] / l['bytes'], l['load'], m['load']))

def run(s):
    p = s.split(' ', 3)
    d = kv(p[3])
    d.update(rc=int(p[0]), l0=p[1], l1=p[2])
    return d

groups = {}
for line in open(sys.argv[2]):
    g, n, ua, ra, ub, rb = line.rstrip('\n').split('\t')
    A, B = run(ra), run(rb)
    n = int(n)
    if ua == ub:
        ratio, order = B['median_us'] / A['median_us'], 'first-then-second'
    elif ua.endswith('-load'):
        ratio, order = B['median_us'] / A['median_us'], 'load-first'
    else:
        ratio, order = A['median_us'] / B['median_us'], 'mark-first'
    if n > 3 and ua == ub:
        order = 'second-set'
    groups.setdefault((g, order), []).append((n, ratio, ua, A, ub, B))

print('timed pairs: ratio of medians, since-mark over since-load '
      '(null: second over first)')
for (g, order), ps in sorted(groups.items()):
    rs = [r for _, r, *_ in ps]
    print('  %-12s %-18s %s  median %.3f' % (
        g, order, ' '.join('%.3f' % r for r in rs), st.median(rs)))
    for n, r, ua, A, ub, B in sorted(ps, key=lambda p: p[0]):
        for u, x in ((ua, A), (ub, B)):
            print('      pair %d %-12s median %6.2f ms p90 %6.2f ms'
                  ' entered %3d reentered %7d compiled %d refused %d'
                  ' failed %d crashed %d interpreted %4d load %s-%s' % (
                      n, u, x['median_us'] / 1e3, x['p90_us'] / 1e3,
                      x['entered'], x['reentered'], x['compiled'],
                      x['refused'], x['failed'], x['crashed'],
                      x['interpreted'], x['l0'], x['l1']))
