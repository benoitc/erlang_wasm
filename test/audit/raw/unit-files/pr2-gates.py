#!/usr/bin/env python3
"""PR 2 gates on the Mac mini: base main 1c06df3, change unit-files fd8edec.
Each run in a fresh VM; a timed run counts only if the 5-minute load average
is below 8 at both ends. Gates, fixed before measuring:

  G2.1 request 1 is compiled: Lua, QuickJS and CPython reactor workers.
       `build' drives one to residency and writes a unit of what the tier
       compiled; `boot', in a fresh VM, preloads it and serves one request.
       Pass: preload ok, entered + reentered > 0 on request 1, nothing
       compiled on the booting node.
  G2.2 preload costs the load: preload_us over load_us (the same unit, decoded
       and given to code:load_binary/3 alone), QuickJS and CPython units, six
       pairs per ordering. Pass: median paired ratio at or below 1.10 in both.
  G2.3 the call path is untouched, base against change, six pairs per
       ordering, a null set first in 0.95..1.05: pathbench inst_small and
       call (call-fac-10) and realbench qjs off here; QuickJS compiled warm,
       cold and size by quickjs.py after this. Pass: every median paired
       ratio at or below 1.03; QuickJS's generated module the same size.

    pr2-gates.py ROOT OUT
"""
import json, re, statistics, subprocess, sys, time

root, out = sys.argv[1:3]
PAIRS, LIMIT, ATTEMPTS = 6, 8.0, 6
ERL = "/opt/homebrew/bin/erl"
BASE, CHANGE = root + "/ew-base", root + "/ew-change"
QJS = "test/fixtures/lang/qjs.wasm"
results = {}

def save():
    json.dump(results, open(out, "w"), indent=1)

def load5():
    v = subprocess.run(["sysctl", "-n", "vm.loadavg"], capture_output=True, text=True).stdout
    return float(v.strip("{} \n").split()[1])

def erl(ew, extra, args):
    return ("cd %s && ERL_CRASH_DUMP_SECONDS=0 ERL_LIBS=%s/_build/default/lib %s -noshell "
            "-pa %s %s" % (ew, ew, ERL, extra, args))

def raw(cmd):
    r = subprocess.run(cmd, shell=True, capture_output=True, text=True)
    return r.returncode, r.stdout + r.stderr

def timed(cmd, parse):
    for attempt in range(ATTEMPTS):
        while load5() >= LIMIT:
            time.sleep(15)
        l0 = load5()
        code, text = raw(cmd)
        l1 = load5()
        v = parse(text)
        if code != 0 or v is None:
            raise SystemExit("run failed: %s\n%s" % (cmd, text[-3000:]))
        if l0 < LIMIT and l1 < LIMIT:
            return {"v": v, "l0": l0, "l1": l1, "attempts": attempt + 1}
    raise SystemExit("gave up under the load rule: " + cmd)

def pairs(name, x, y):
    rec = {"ab": [], "ba": []}
    for _ in range(PAIRS):
        a = timed(*x); b = timed(*y)
        rec["ab"].append({"x": a, "y": b, "ratio": b["v"] / a["v"]})
        b = timed(*y); a = timed(*x)
        rec["ba"].append({"x": a, "y": b, "ratio": b["v"] / a["v"]})
    med = {k: statistics.median(p["ratio"] for p in v) for k, v in rec.items()}
    print("%-34s ab %.3f ba %.3f" % (name, med["ab"], med["ba"]), flush=True)
    return {"pairs": rec, "median": med}

def field(name):
    def parse(text):
        m = re.search(r"RESULT.*\b%s=(\d+)" % name, text)
        return float(m.group(1)) if m else None
    return parse

def pathbench(text):
    m = re.search(r"^\S+\t([\d.]+)$", text, re.M)
    return float(m.group(1)) if m else None

def realbench(text):
    v = [float(x) for x in re.findall(r"run \d+\t([\d.]+) ms", text)]
    return statistics.median(v) if v else None

# G2.1 and the units G2.2 loads.
bench = "%s/wb" % root
for ad in ["lua_reactor", "qjs_reactor", "py_reactor"]:
    unit = "%s/%s.unit" % (root, ad)
    code, text = raw(erl(CHANGE, "-pa " + bench, "-run workerbench main aot %s build %s" % (ad, unit)))
    b = [l for l in text.splitlines() if l.startswith("RESULT")]
    code2, text2 = raw(erl(CHANGE, "-pa " + bench, "-run workerbench main aot %s boot %s" % (ad, unit)))
    t = [l for l in text2.splitlines() if l.startswith("RESULT")]
    rec = dict(re.findall(r"(\w+)=(\S+)", t[-1])) if t else {}
    ok = (rec.get("preload") == "ok" and
          int(rec.get("request1_entered", 0)) + int(rec.get("request1_reentered", 0)) > 0 and
          rec.get("compiled_here") == "0")
    results.setdefault("G2.1", {})[ad] = {"build": b, "boot": t, "pass": ok,
                                          "tail": None if t else text2[-2000:]}
    print("G2.1 %-12s %s %s | %s" % (ad, "PASS" if ok else "FAIL", b[-1] if b else text[-500:], t[-1] if t else ""), flush=True)
    save()

# G2.2
for ad in ["qjs_reactor", "py_reactor"]:
    unit = "%s/%s.unit" % (root, ad)
    boot = (erl(CHANGE, "-pa " + bench, "-run workerbench main aot %s boot %s" % (ad, unit)), field("preload_us"))
    only = (erl(CHANGE, "-pa " + bench, "-run workerbench main aot %s loadonly %s" % (ad, unit)), field("load_us"))
    results.setdefault("G2.2", {})[ad] = pairs("G2.2 preload/load " + ad, only, boot)
    save()

# G2.3
pb = "%s/pb" % root
def pathcmd(ew, arm):
    return (erl(ew, "-pa " + pb, "-run pathbench main " + arm), pathbench)
rb = "%s/rb" % root
def realcmd(ew):
    return (erl(ew, "-pa %s -pa %s/bench/paths" % (rb, ew), "-run realbench main qjs off"), realbench)
def qjscmd(ew, metric):
    def parse(text):
        t = " ".join(text.split())
        if re.search(r"failed => \{", t):
            return None
        if metric == "warm":
            m = re.search(r"warm_us => \[([0-9, ]+)\]", t)
            return statistics.median(int(x) for x in m.group(1).split(",")) if m else None
        m = re.search(r"%s => (\d+)" % metric, t)
        return float(m.group(1)) if m else None
    return (erl(ew, "-pa " + root, "-run qjsbench main time '' g23 %s/%s" % (ew, QJS)), parse)

for name, mk in [("pathbench inst_small", lambda ew: pathcmd(ew, "inst_small")),
                 ("pathbench call-fac-10", lambda ew: pathcmd(ew, "call")),
                 ("realbench qjs off", realcmd)]:
    results.setdefault("G2.3", {})[name] = {"null": pairs(name + " null", mk(BASE), mk(BASE)),
                                            "change": pairs(name, mk(BASE), mk(CHANGE))}
    save()
print("done", flush=True)
