# Runs the gates in gates-step1.md on the mini:
#     python3 gates-step1.py ROOT > results-step1.txt
# ROOT holds base/, null/ and change/ (erlang_wasm from git archive, built
# with the file NIF, test/fixtures/lang/qjs.wasm copied in) and bench/ with
# crossbench.beam.
import json, os, re, statistics, subprocess, sys, time

ROOT = sys.argv[1]
RAW = []

def sh(cmd, cwd=None):
    return subprocess.run(["zsh", "-lc", cmd], capture_output=True, text=True,
                          cwd=cwd)

def say(*a):
    print(*a, flush=True)

def load1():
    return float(sh("sysctl -n vm.loadavg").stdout.strip("{} \n").split()[0])

def quiet():
    """Load under 2.5 when a section starts; the runs raise it."""
    for _ in range(120):
        if load1() < 2.5:
            return sh("uptime").stdout.strip()
        time.sleep(15)
    sys.exit("the load did not fall under 2.5")

def qjs(build):
    ew = f"{ROOT}/{build}"
    r = sh(f"ERL_LIBS={ew}/_build/default/lib erl -noshell -pa {ew}/bench/paths "
           f"-run realbench main qjs off", cwd=ew)
    v = [float(x) for x in re.findall(r"run \d+\t([\d.]+) ms", r.stdout)]
    if r.returncode != 0 or not v:
        say("FAILED", build, r.stdout[-600:], r.stderr[-600:])
        sys.exit(1)
    RAW.append({"build": build, "bench": "qjs", "rounds_ms": v})
    return statistics.median(v)

def cross(build, arm):
    ew = f"{ROOT}/{build}"
    r = sh(f"ERL_LIBS={ew}/_build/default/lib erl -noshell -pa {ROOT}/bench "
           f"-run crossbench main {arm} 100000", cwd=ew)
    m = re.search(r"cross \w+ ([\d.]+) ms (.*)", r.stdout)
    if r.returncode != 0 or not m:
        say("FAILED", build, arm, r.stdout[-600:], r.stderr[-600:])
        sys.exit(1)
    RAW.append({"build": build, "bench": "cross", "arm": arm,
                "ms": float(m.group(1)), "counts": m.group(2)})
    return float(m.group(1))

def pairs(name, fx, x, y, n=5):
    say("#", name, quiet())
    out = {}
    for order in ("ab", "ba"):
        xs, ys = [], []
        for _ in range(n):
            for b in ([x, y] if order == "ab" else [y, x]):
                (xs if b == x else ys).append(fx(b))
        out[order] = (xs, ys)
    r = {o: statistics.median(out[o][1]) / statistics.median(out[o][0])
         for o in out}
    mx = statistics.median([v for o in out for v in out[o][0]])
    my = statistics.median([v for o in out for v in out[o][1]])
    say(f"{name:<4} ab {r['ab']:.3f} ba {r['ba']:.3f}   x {mx:.2f} ms  y {my:.2f} ms")

for b in ("base", "null", "change"):
    sh(f"erlc -o {ROOT}/{b}/bench/paths -pa {ROOT}/{b}/_build/default/lib/wasm/ebin "
       f"{ROOT}/{b}/bench/paths/realbench.erl {ROOT}/{b}/bench/paths/benchlib.erl")
say("# start", sh("uptime").stdout.strip())
pairs("N0", qjs, "base", "null")
pairs("G1", qjs, "base", "change")
pairs("G2a", lambda b: cross(b, "interp"), "base", "change")
pairs("G2b", lambda b: cross(b, "compiled"), "base", "change")
say("# R1", quiet())
comp = [cross("change", "compiled") for _ in range(5)]
both = [cross("change", "both") for _ in range(5)]
say(f"R1   change: A compiled, B interpreted {statistics.median(comp):.2f} ms;"
    f" both compiled {statistics.median(both):.2f} ms;"
    f" ratio {statistics.median(both) / statistics.median(comp):.3f}")
say("# end", sh("uptime").stdout.strip())
json.dump(RAW, open(f"{ROOT}/raw-step1.json", "w"), indent=1)
say("done")
