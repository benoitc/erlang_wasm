# Runs the gates in gates.md on the mini. python3 gates.py > results.txt
import json, os, re, statistics, subprocess, sys

H = os.path.expanduser("~/bench-storage")
FIX = H + "/fix"
IMG = "dir:" + H + "/images-main"
RAW = []

def sh(cmd):
    return subprocess.run(["zsh", "-lc", cmd], capture_output=True, text=True)

def say(*a):
    print(*a, flush=True)

def run(build, adapter, setting, prime=False):
    r = sh(f"cd {H} && erl -noshell -pa {H}/{build}/_build/default/lib/*/ebin "
           f"-pa {H} -run storebench main {adapter} {setting} {FIX}")
    m = re.search(r"first_us (\d+) second_us (\d+)", r.stdout)
    if r.returncode not in ((0, 2) if prime else (0,)) or not m:
        say("FAILED", build, adapter, setting, r.returncode, r.stdout[-400:], r.stderr[-400:])
        sys.exit(1)
    first, second = int(m.group(1)), int(m.group(2))
    RAW.append({"build": build, "adapter": adapter, "setting": setting,
                "first_us": first, "second_us": second})
    return first, second

def pairs(name, adapter, x, y):
    say("#", name, sh("uptime").stdout.strip())
    out = {}
    for order in ("ab", "ba"):
        xs, ys = [], []
        for _ in range(6):
            seq = [x, y] if order == "ab" else [y, x]
            for (b, s) in seq:
                f, sec = run(b, adapter, s)
                (xs if (b, s) == x else ys).append((f, sec))
        out[order] = (xs, ys)
    for key, idx in (("first", 0), ("second", 1)):
        r = {o: statistics.median([v[idx] for v in out[o][1]]) /
                statistics.median([v[idx] for v in out[o][0]]) for o in out}
        mx = statistics.median([v[idx] for o in out for v in out[o][0]])
        my = statistics.median([v[idx] for o in out for v in out[o][1]])
        say(f"{name:<4} {adapter:<12} {key:<6} ab {r['ab']:.3f} ba {r['ba']:.3f}"
            f"   x {mx/1000:.1f} ms  y {my/1000:.1f} ms")
    return out

say("# start", sh("uptime").stdout.strip())
for a in ("py_reactor", "qjs_reactor"):
    run("base", a, IMG, prime=True)
    run("change", a, "default", prime=True)
for d in (H + "/images-main", os.path.expanduser("~/Library/Caches/erlang_wasm/images")):
    n = len([f for f in os.listdir(d) if f.endswith(".img")])
    say("# primed", d, n, "images")
    if n < 2:
        sys.exit("an arm has no image to read: " + d)
pairs("N0", "py_reactor", ("base", IMG), ("null", IMG))
pairs("G1", "py_reactor", ("base", IMG), ("change", "default"))
pairs("G2", "qjs_reactor", ("base", IMG), ("change", "default"))
for b in ("base", "change"):
    r = sh(f"cd {H} && erl -noshell -pa {H}/{b}/_build/default/lib/*/ebin "
           f"-pa {H} -run storebench digest {FIX}")
    say("R1", b, r.stdout.strip())
say("# end", sh("uptime").stdout.strip())
json.dump(RAW, open(H + "/raw.json", "w"), indent=1)
say("done")
