#!/usr/bin/env python3
"""Step 1b on the Mac mini: unkernel boot to prompt, compiled over interpreted.
Both sides: erlang_wasm 9b725a9 (the baseline fix) with PR 1 (637eab4)
cherry-picked, ABI 19, and wasm_jit:compile/4 exported (scratch, ew-1b2), unkernel_beam 76f40a4 with uk_vm on wasm:load/1 and a
before_start hook (scratch), the committed 32 MiB task floor.

  interp: boot interpreted.
  boot:   load the unit built from the executed set (2,604 functions, baseline,
          one unit) from code_cache_dir before `_start', then boot.

Rule, fixed before measuring: null (interp against interp) median paired ratio
in 0.95..1.05 in both orderings; six pairs per ordering; 5-minute load below 8
at both ends of each run. Then boot over interp, prompt_ms including the load:
at or below 0.70 -> unkernel_beam adopts the unit file; above 0.70 or no
prompt -> report where the time goes (msacc first, then cell access).
The `boot' side must show a parked task in generated code on every run.

    s1b.py ROOT OUT
"""
import json, re, statistics, subprocess, sys, time

root, out = sys.argv[1:3]
PAIRS, LIMIT, ATTEMPTS = 6, 8.0, 6
ERL = "/opt/homebrew/bin/erl"
EW, UK = root + "/ew-1b2", root + "/uk-1b"
SET, CACHE = root + "/unkernel.hot", root + "/cache2"

def load5():
    v = subprocess.run(["sysctl", "-n", "vm.loadavg"], capture_output=True, text=True).stdout
    return float(v.strip("{} \n").split()[1])

def cmd(mode):
    args = {"interp": "interp", "boot": "boot %s %s" % (SET, CACHE)}[mode]
    return ("cd %s && UK_WASM=%s/unkernel.wasm ERL_CRASH_DUMP_SECONDS=0 %s -noshell "
            "-pa %s/_build/default/lib/*/ebin -pa %s/_build/default/lib/unkernel_beam/ebin "
            "-pa %s -run ub1 main %s" % (UK, root, ERL, EW, UK, root, args))

def run(mode):
    for attempt in range(ATTEMPTS):
        while load5() >= LIMIT:
            time.sleep(15)
        l0 = load5()
        r = subprocess.run(cmd(mode), shell=True, capture_output=True, text=True)
        l1 = load5()
        line = [l for l in r.stdout.splitlines() if l.startswith("RESULT")]
        if r.returncode != 0 or not line:
            raise SystemExit("run failed: %s\n%s%s" % (mode, r.stdout[-3000:], r.stderr[-2000:]))
        rec = dict(re.findall(r"(\w+)=(\S+)", line[-1]))
        rec.update(attempts=attempt + 1, l0=l0, l1=l1)
        if mode == "boot" and int(rec.get("tasks_in_generated_code", "0")) < 1:
            raise SystemExit("boot ran no task in generated code: " + line[-1])
        if l0 < LIMIT and l1 < LIMIT:
            return rec
    raise SystemExit("gave up under the load rule: " + mode)

def pairs(name, x, y):
    rec = {"ab": [], "ba": []}
    for _ in range(PAIRS):
        a = run(x); b = run(y)
        rec["ab"].append({"x": a, "y": b, "ratio": float(b["prompt_ms"]) / float(a["prompt_ms"])})
        b = run(y); a = run(x)
        rec["ba"].append({"x": a, "y": b, "ratio": float(b["prompt_ms"]) / float(a["prompt_ms"])})
    med = {k: statistics.median([p["ratio"] for p in v]) for k, v in rec.items()}
    print("%-8s prompt_ms ratio ab %.3f ba %.3f" % (name, med["ab"], med["ba"]), flush=True)
    for k in ("ab", "ba"):
        print("   %s %s" % (k, [(p["x"]["prompt_ms"], p["y"]["prompt_ms"]) for p in rec[k]]), flush=True)
    return {"pairs": rec, "median": med}

res = {"null": pairs("null", "interp", "interp")}
json.dump(res, open(out, "w"), indent=1)
res["change"] = pairs("compiled", "interp", "boot")
json.dump(res, open(out, "w"), indent=1)
print("done", flush=True)
