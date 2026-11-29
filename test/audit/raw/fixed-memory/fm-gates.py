#!/usr/bin/env python3
"""A memory that cannot grow is one array: gates on the Mac mini.

erlang_wasm base 0.14.0 (f47af10), change fixed-memory-one-array ad1d7b8,
each from git archive. Kernel: unkernel_beam main 5dd1576 on Hex 0.14.0 (the
base, its unit built by `make unit') against the same unkernel_beam on the
change through _checkouts (its unit built by the change's wasm-units). Fresh
VM per run, six pairs per ordering, a null set (base against base) first in
0.95..1.05, load under 8 at both ends. Rules, fixed before measuring:

  K1  kernel compiled boot to prompt, change over base: at or below 0.93
  K2  the three programs after boot (ukexec work_ms), same runs: at or below
      0.92
  K3  kernel interpreted boot (unit moved aside on both): at or below 1.03
  Q1  realbench qjs off: at or below 1.03
  Q2  QuickJS compiled, by quickjs.py afterwards: warm and cold at or below
      1.03, generated module the same size
  (QuickJS's generated Core was compared before: identical.)

Every compiled kernel run must say compiled and have a task in generated
code; every interpreted run must say interpreted.

    fm-gates.py ROOT UKBASE UKCHANGE OUT
"""
import json, os, re, statistics, subprocess, sys, time
root, ukbase, ukchange, out = sys.argv[1:5]
PAIRS, LIMIT, ATTEMPTS = 6, 8.0, 6
ERL = "/opt/homebrew/bin/erl"
BASE, CHANGE = root + "/ew-base", root + "/ew-change"
res = {}
def save(): json.dump(res, open(out, "w"), indent=1)
def load5():
    v = subprocess.run(["sysctl", "-n", "vm.loadavg"], capture_output=True, text=True).stdout
    return float(v.strip("{} \n").split()[1])
def unit(t): return t + "/priv/unkernel.wasm.unit"
def place(tree, mode):
    u, aside = unit(tree), unit(tree) + ".aside"
    if mode == "compiled":
        if os.path.exists(aside): os.rename(aside, u)
    elif os.path.exists(u): os.rename(u, aside)
def kcmd(tree, mode):
    h = "ukexec" if mode == "compiled" else "ukaot"
    def run():
        place(tree, mode)
        return ("cd %s && ERL_CRASH_DUMP_SECONDS=0 %s -noshell -pa _build/default/lib/*/ebin "
                "-pa _build/default/checkouts/*/ebin -pa %s -run %s main x" % (tree, ERL, root, h))
    def parse(text):
        line = [l for l in text.splitlines() if l.startswith("RESULT")]
        if not line: return None
        rec = dict(re.findall(r"(\w+)=(\S+)", line[-1]))
        if rec.get("mode") != mode: raise SystemExit("wrong mode %s: %s" % (mode, line[-1]))
        if mode == "compiled" and int(rec["in_generated_code"]) < 1:
            raise SystemExit("no task in generated code: " + line[-1])
        return {k: float(v) for k, v in rec.items() if k.endswith("_ms")}
    return run, parse
def realcmd(ew):
    def run():
        return ("cd %s && ERL_CRASH_DUMP_SECONDS=0 ERL_LIBS=%s/_build/default/lib %s -noshell "
                "-pa %s/rb -pa %s/bench/paths -run realbench main qjs off" % (ew, ew, ERL, root, ew))
    def parse(text):
        v = [float(x) for x in re.findall(r"run \d+\t([\d.]+) ms", text)]
        return {"median_ms": statistics.median(v)} if v else None
    return run, parse
def timed(arm):
    mk, parse = arm
    for attempt in range(ATTEMPTS):
        while load5() >= LIMIT: time.sleep(15)
        l0 = load5()
        r = subprocess.run(mk(), shell=True, capture_output=True, text=True)
        l1 = load5()
        v = parse(r.stdout + r.stderr)
        if r.returncode != 0 or v is None:
            raise SystemExit("run failed\n%s" % (r.stdout + r.stderr)[-3000:])
        if l0 < LIMIT and l1 < LIMIT:
            v.update(l0=l0, l1=l1, attempts=attempt + 1)
            return v
    raise SystemExit("gave up under the load rule")
def pairs(name, x, y, metrics):
    rec = {"ab": [], "ba": []}
    for _ in range(PAIRS):
        a = timed(x); b = timed(y); rec["ab"].append({"x": a, "y": b})
        b = timed(y); a = timed(x); rec["ba"].append({"x": a, "y": b})
    med = {}
    for m in metrics:
        med[m] = {k: statistics.median(p["y"][m] / p["x"][m] for p in v) for k, v in rec.items()}
        print("%-28s %-14s ab %.3f ba %.3f" % (name, m, med[m]["ab"], med[m]["ba"]), flush=True)
        for k in ("ab", "ba"):
            print("   %s %s" % (k, [(round(p["x"][m]), round(p["y"][m])) for p in rec[k]]), flush=True)
    return {"pairs": rec, "median": med}
C = ["prompt_ms", "first_exec_ms", "work_ms"]
res["kernel null"] = pairs("kernel null", kcmd(ukbase, "compiled"), kcmd(ukbase, "compiled"), C); save()
res["K1 K2"] = pairs("K1 K2", kcmd(ukbase, "compiled"), kcmd(ukchange, "compiled"), C); save()
res["K3 null"] = pairs("K3 null", kcmd(ukbase, "interpreted"), kcmd(ukbase, "interpreted"), ["prompt_ms"]); save()
res["K3"] = pairs("K3", kcmd(ukbase, "interpreted"), kcmd(ukchange, "interpreted"), ["prompt_ms"]); save()
for t in (ukbase, ukchange): place(t, "compiled")
res["Q1 null"] = pairs("Q1 realbench qjs off null", realcmd(BASE), realcmd(BASE), ["median_ms"]); save()
res["Q1"] = pairs("Q1 realbench qjs off", realcmd(BASE), realcmd(CHANGE), ["median_ms"]); save()
print("done", flush=True)
