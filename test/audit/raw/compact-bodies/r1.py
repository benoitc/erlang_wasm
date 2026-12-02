# R1 again: the 21 functions picked by body size in the binary (the same in
# both builds), and every function's first call through the cache at the
# default heap and at a 1M-word floor. Three rounds, builds alternated.
import json, os, re, statistics, subprocess, sys, time
C = os.path.expanduser("~/cbench")
MODS = {"lua": "test/fixtures/lang/lua_reactor.wasm",
        "qjs": "test/fixtures/lang/qjs_reactor.wasm",
        "python": "test/fixtures/lang/python.wasm",
        "kernel": f"{C}/fix/unkernel.wasm"}
RAW = []
def sh(cmd, cwd=None):
    return subprocess.run(["perl", "-e", "alarm shift; exec @ARGV", "1800", "zsh", "-lc", cmd],
                          capture_output=True, text=True, cwd=cwd)
def load1():
    return float(sh("sysctl -n vm.loadavg").stdout.strip("{} \n").split()[0])
def quiet():
    for _ in range(160):
        if load1() < 2.5:
            return sh("uptime").stdout.strip()
        time.sleep(15)
    sys.exit("the load did not fall under 2.5")
def run(build, args):
    t = f"{C}/{build}"
    r = sh(f"ERL_LIBS={t}/_build/default/lib erl -noshell -pa {t}/bench/paths -run modulesize main {args}", cwd=t)
    m = re.search(r"total_us => (\d+)", r.stdout)
    if r.returncode != 0 or not m:
        print("FAILED", build, args, r.stdout[-600:], r.stderr[-600:], flush=True); sys.exit(1)
    rows = [tuple(map(int, x)) for x in re.findall(r"\{(\d+),(\d+),(\d+)\}", r.stdout)]
    RAW.append({"build": build, "args": args, "total_us": int(m.group(1)), "rows": rows})
    return int(m.group(1))
for b in ("base", "change"):
    sh(f"ERL_LIBS={C}/{b}/_build/default/lib erlc -o bench/paths {C}/modulesize.erl", cwd=f"{C}/{b}")
print("# R1 again", quiet(), flush=True)
for m, path in MODS.items():
    for mode in (f"lower {path}", f"first {path} 233", f"first {path} 1000000"):
        v = {"base": [], "change": []}
        for i in range(3):
            for b in (("base", "change") if i % 2 == 0 else ("change", "base")):
                v[b].append(run(b, mode))
        mb, mc = statistics.median(v["base"]), statistics.median(v["change"])
        print(f"R1 {m:<7} {mode.split()[0]:<6} {mode.split()[-1] if mode.startswith('first') else '':<8}"
              f" base {mb} us  change {mc} us  ratio {mc / mb:.2f}", flush=True)
json.dump(RAW, open(f"{C}/raw-r1.json", "w"), indent=1)
print("done", flush=True)
