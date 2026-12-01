# Runs the gates in gates.md on the mini. python3 gates.py > results.txt
import json, os, re, statistics, subprocess, sys

H = os.path.expanduser("~/bench-shape")
FIX = os.path.expanduser("~/bench-storage/fix")
PY = (FIX + "/py_reactor.wasm", H + "/img/py.img")
QJS = (FIX + "/qjs_reactor.wasm", H + "/img/qjs.img")
RAW = []

def sh(cmd):
    return subprocess.run(["zsh", "-lc", cmd], capture_output=True, text=True)

def say(*a):
    print(*a, flush=True)

def core(build, pair):
    r = sh(f"cd {H} && erl -noshell -pa {H}/{build}/_build/default/lib/*/ebin "
           f"-pa {H} -run loadbench core {pair[0]} {pair[1]}")
    m = re.search(r"core_us (\d+)", r.stdout)
    if r.returncode != 0 or not m:
        say("FAILED", build, pair, r.stdout[-400:], r.stderr[-400:])
        sys.exit(1)
    RAW.append({"build": build, "image": pair[1], "core_us": int(m.group(1))})
    return int(m.group(1))

def quiet():
    """The condition gates.md sets: load under 2.5 when a section starts.
    The runs themselves raise it, so wait for it to fall between sections."""
    import time
    for _ in range(120):
        out = sh("uptime").stdout
        if float(out.split("averages:")[1].split()[0]) < 2.5:
            return out.strip()
        time.sleep(15)
    sys.exit("the load did not fall under 2.5")

def pairs(name, pair, x, y):
    say("#", name, quiet())
    out = {}
    for order in ("ab", "ba"):
        xs, ys = [], []
        for _ in range(6):
            for b in ([x, y] if order == "ab" else [y, x]):
                (xs if b == x else ys).append(core(b, pair))
        out[order] = (xs, ys)
    r = {o: statistics.median(out[o][1]) / statistics.median(out[o][0])
         for o in out}
    mx = statistics.median([v for o in out for v in out[o][0]])
    my = statistics.median([v for o in out for v in out[o][1]])
    say(f"{name:<3} ab {r['ab']:.3f} ba {r['ba']:.3f}"
        f"   x {mx/1000:.2f} ms  y {my/1000:.2f} ms")

say("# start", sh("uptime").stdout.strip())
pairs("N0", PY, "base", "null")
pairs("G1", PY, "base", "change")
pairs("G2", QJS, "base", "change")
say("# end", sh("uptime").stdout.strip())
json.dump(RAW, open(H + "/raw.json", "w"), indent=1)
say("done")
