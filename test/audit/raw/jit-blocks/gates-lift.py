# Runs the gates in gates-lift.md on the mini:
#     python3 gates-lift.py ROOT BLOCKS > results-lift.txt
# ROOT holds base/, null/ and change/ (erlang_wasm from git archive, built
# with the file NIF, test/fixtures/lang/qjs.wasm copied in) and bench/ with
# blockcompile.beam built from the change's source, so both arms run the same
# harness. BLOCKS is the directory of the captured blocks, one directory per
# workload under it.
import glob, json, os, re, statistics, subprocess, sys, time

ROOT, BLOCKS = sys.argv[1], sys.argv[2]
# A third argument, `again`, runs N0 to G3 only: the timing gates, once more,
# when a first run's null was outside its band.
AGAIN = sys.argv[3:] == ["again"]
RAW = []

def sh(cmd, cwd=None):
    return subprocess.run(["zsh", "-lc", cmd], capture_output=True, text=True,
                          cwd=cwd)

def say(*a):
    print(*a, flush=True)

def load1():
    return float(sh("sysctl -n vm.loadavg").stdout.strip("{} \n").split()[0])

def quiet():
    for _ in range(120):
        if load1() < 2.5:
            return sh("uptime").stdout.strip()
        time.sleep(15)
    sys.exit("the load did not fall under 2.5")

def block(build, module, mode, field):
    ew = f"{ROOT}/{build}"
    r = sh(f"ERL_LIBS={ew}/_build/default/lib erl -noshell -pa {ROOT}/bench "
           f"-run blockcompile main {module} baseline {mode}", cwd=ew)
    m = re.search(field + r" => (\d+)", r.stdout)
    if r.returncode != 0 or not m:
        return None
    RAW.append({"build": build, "module": module, "mode": mode,
                field: int(m.group(1))})
    return int(m.group(1)) / 1000

def must(v, what):
    if v is None:
        say("FAILED", what)
        sys.exit(1)
    return v

def qjs(build):
    ew = f"{ROOT}/{build}"
    r = sh(f"ERL_LIBS={ew}/_build/default/lib erl -noshell -pa {ew}/bench/paths "
           f"-run realbench main qjs on", cwd=ew)
    v = [float(x) for x in re.findall(r"run \d+\t([\d.]+) ms", r.stdout)]
    if r.returncode != 0 or not v:
        say("FAILED", build, r.stdout[-600:], r.stderr[-600:])
        sys.exit(1)
    RAW.append({"build": build, "bench": "qjs on", "rounds_ms": v,
                "counts": r.stdout.strip().splitlines()[-1]})
    return statistics.median(v)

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
compile_ = lambda b: must(block(b, "fixture", "untraced", "total_us"), b)
pairs("N0", compile_, "base", "null")
pairs("G1", compile_, "base", "change")
pairs("G2", lambda b: must(block(b, "fixture", "run", "run_us"), b), "base", "change")
pairs("G3", qjs, "base", "change")
if AGAIN:
    say("# end", sh("uptime").stdout.strip())
    json.dump(RAW, open(f"{ROOT}/raw-lift-again.json", "w"), indent=1)
    say("done")
    sys.exit(0)
say("# G4", quiet())
for b in ("base", "change"):
    ew = f"{ROOT}/{b}"
    r = sh(f"ERL_LIBS={ew}/_build/default/lib erl -noshell -pa {ROOT}/bench "
           f"-run atomgrowth main {BLOCKS}", cwd=ew)
    m = re.search(r"RESULT (.*)", r.stdout)
    RAW.append({"build": b, "atoms": m.group(1) if m else r.stdout[-300:]})
    say(f"{'G4' if b == 'change' else 'R2'}   {b} {m.group(1) if m else 'FAILED'}")
say("# R1", quiet())
files = sorted(glob.glob(f"{BLOCKS}/*/*.wasm"))
tot = {"base": 0.0, "change": 0.0}
done = {"base": 0, "change": 0}
both = 0
for f in files:
    v = {b: block(b, f, "untraced", "total_us") for b in ("base", "change")}
    for b in v:
        if v[b] is not None:
            done[b] += 1
    if v["base"] is not None and v["change"] is not None:
        both += 1
        tot["base"] += v["base"]
        tot["change"] += v["change"]
say(f"R1   {len(files)} blocks: base compiles {done['base']}, change "
    f"{done['change']}; over the {both} both compile: base "
    f"{tot['base'] / 1000:.1f} s, change {tot['change'] / 1000:.1f} s, ratio "
    f"{tot['change'] / tot['base']:.3f}")
say("# end", sh("uptime").stdout.strip())
json.dump(RAW, open(f"{ROOT}/raw-lift.json", "w"), indent=1)
say("done")
