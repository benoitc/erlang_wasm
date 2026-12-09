import sys, statistics as st
rows = [l.rstrip('\n').split('\t') for l in open(sys.argv[1]) if l.strip()]
def rec(s):
    rc, us, by, rss, l0, l1, sha = s.split()
    return dict(us=int(us), bytes=int(by), rss=int(rss), l0=l0, l1=l1, sha=sha)
groups = {}
for st_, w, n, order, a, ra, b, rb in rows:
    A, B = rec(ra), rec(rb)
    recs = {a: A, b: B}
    base = recs['base']
    other = recs['change'] if 'change' in recs else recs['base2']
    key = (w, st_, 'base-first' if order == 'base-first' else 'other-first')
    groups.setdefault(key, []).append((n, base, other))
for key in sorted(groups):
    ps = sorted(groups[key], key=lambda p: int(p[0]))
    ct = [o['us'] / b['us'] for _, b, o in ps]
    rs = [o['rss'] / b['rss'] for _, b, o in ps]
    print('%-6s %-4s %-11s compile %s median %.3f | rss %s median %.3f' % (
        key[0], key[1], key[2], ' '.join('%.3f' % x for x in ct),
        st.median(ct), ' '.join('%.3f' % x for x in rs), st.median(rs)))
    for n, b, o in ps:
        print('       pair %s: base %.1f s %.2f GB, other %.1f s %.2f GB, '
              'bytes %d/%d, load %s-%s / %s-%s' % (
              n, b['us'] / 1e6, b['rss'] / 1e9, o['us'] / 1e6, o['rss'] / 1e9,
              b['bytes'], o['bytes'], b['l0'], b['l1'], o['l0'], o['l1']))
