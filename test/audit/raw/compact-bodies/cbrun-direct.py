# Runs the gates in gates.md on the mini, G6 with them, on the step 4 that
# lowers each instruction of a body straight from its bytes:
#   python3 cbrun-direct.py > results-direct.txt
# ~/cbench holds base/, null/ and change/ (erlang_wasm from git archive,
# built with the file NIF and the test profile, fixtures linked) and
# uk-base/, uk-change/ (unkernel_beam 5266625, its unit built by each).
# `quiet' waits on the 1- and 5-minute load averages both.
import json, os, re, statistics, subprocess, sys, time

C = os.path.expanduser("~/cbench")
KERNEL = f"{C}/fix/unkernel.wasm"
MODS = {"lua": "test/fixtures/lang/lua_reactor.wasm",
        "qjs": "test/fixtures/lang/qjs_reactor.wasm",
        "python": "test/fixtures/lang/python.wasm",
        "kernel": KERNEL}
RAW = []

def sh(cmd, cwd=None, cap=3600):
    return subprocess.run(["perl", "-e", "alarm shift; exec @ARGV", str(cap),
                           "zsh", "-lc", cmd],
                          capture_output=True, text=True, cwd=cwd)

def say(*a):
    print(*a, flush=True)

def loads():
    return [float(x) for x in
            sh("sysctl -n vm.loadavg").stdout.strip("{} \n").split()[:2]]

def quiet():
    for _ in range(160):
        if max(loads()) < 2.5:
            return sh("uptime").stdout.strip()
        time.sleep(15)
    sys.exit("the load did not fall under 2.5")

def save():
    json.dump(RAW, open(f"{C}/raw-direct.json", "w"), indent=1)

def fields(text):
    return {k: int(v) for k, v in re.findall(r"(\w+) => (\d+)\b", text)}

def ms(build, mode, mod):
    tree = f"{C}/{build}"
    r = sh(f"ERL_LIBS={tree}/_build/default/lib erl -noshell -pa {tree}/bench/paths "
           f"-run modulesize main {mode} {MODS[mod]}", cwd=tree)
    if r.returncode != 0 or "module =>" not in r.stdout:
        say("FAILED", build, mode, mod, r.stdout[-800:], r.stderr[-800:])
        sys.exit(1)
    f = fields(r.stdout)
    rec = {"build": build, "mode": mode, "mod": mod, "fields": f}
    if mode == "lower":
        rec["rows"] = [tuple(map(int, t)) for t in
                       re.findall(r"\{(\d+),(\d+),(\d+)\}", r.stdout)]
    RAW.append(rec)
    return rec

def steady(build, adapter, n, floor):
    tree = f"{C}/{build}"
    r = sh(f"ERL_LIBS={tree}/_build/test/lib erl -noshell -pa {tree}/_build/test/lib/wasm/ebin "
           f"-pa {tree}/_build/test/lib/wasm/examples -pa {tree}/bench/paths "
           f"-run workerbench main steady {adapter} latency {n} {floor}", cwd=tree)
    m = re.search(r"# metered  min/median (\d+) / (\d+) us", r.stdout)
    c = re.search(r"# compiled min/median (\d+) / (\d+) us", r.stdout)
    if r.returncode != 0 or not (m and c):
        say("FAILED", build, adapter, r.stdout[-800:], r.stderr[-800:])
        sys.exit(1)
    rec = {"build": build, "steady": adapter, "metered": int(m.group(2)),
           "compiled": int(c.group(2))}
    RAW.append(rec)
    return rec

def pairs(name, fx, x, y, keys, n):
    say("#", name, quiet())
    out = {o: {k: ([], []) for k in keys} for o in ("ab", "ba")}
    for order in ("ab", "ba"):
        for _ in range(n):
            for b in ([x, y] if order == "ab" else [y, x]):
                v = fx(b)
                for k in keys:
                    out[order][k][0 if b == x else 1].append(v[k])
    ratios = {}
    for k in keys:
        r = {o: statistics.median(out[o][k][1]) / statistics.median(out[o][k][0])
             for o in out}
        mx = statistics.median([v for o in out for v in out[o][k][0]])
        my = statistics.median([v for o in out for v in out[o][k][1]])
        say(f"{name:<14} {k:<9} ab {r['ab']:.3f} ba {r['ba']:.3f}   x {mx}  y {my}")
        for o in out:
            say(f"{'':<14} {k:<9} {o} {x} {out[o][k][0]}  {y} {out[o][k][1]}")
        ratios[k] = r
    say("# section end", sh("uptime").stdout.strip())
    save()
    return ratios

say("# start", sh("uptime").stdout.strip())
for m in MODS:
    for b in ("base", "change"):
        f = ms(b, "sizes", m)["fields"]
        say(f"sizes {m:<7} {b:<7} code {f['code_bytes']} decoded {f['decoded_bodies']}"
            f" validated {f['validated_bodies']} compiled {f['compiled_module']}")
save()
pairs("N0 kernel", lambda b: {"load": ms(b, "load", "kernel")["fields"]["load_us"]},
      "base", "null", ["load"], 5)
for m in MODS:
    pairs(f"G3 {m}", lambda b, m=m: (lambda f: {"load": f["load_us"],
                                                 "inst": f["instantiate_us"],
                                                 "put": f["put_instance_us"]})(
                                         ms(b, "load", m)["fields"]),
          "base", "change", ["load", "inst", "put"], 5)
# N2 then G6, per module: the picked functions' first-call lowering at the
# default heap, summed. A module whose null is outside 0.95 to 1.05 in either
# ordering is run again, at most three times, and is inconclusive after that.
lower = lambda m: (lambda b: {"total": ms(b, "lower", m)["fields"]["total_us"]})
for m in MODS:
    for attempt in (1, 2, 3):
        r = pairs(f"N2 {m} #{attempt}", lower(m), "base", "null", ["total"], 5)
        if all(0.95 <= v <= 1.05 for v in r["total"].values()):
            break
    else:
        say(f"N2 {m} failed three times: G6 {m} inconclusive")
        continue
    r = pairs(f"G6 {m}", lower(m), "base", "change", ["total"], 5)
    say(f"G6 {m} {'passes' if all(v <= 1.0 for v in r['total'].values()) else 'FAILS'}")
for m in MODS:
    for b in ("base", "change"):
        rs = [r["fields"] for r in RAW if r.get("mode") == "load" and r["mod"] == m
              and r["build"] == b]
        f = rs[-1]
        say(f"held {m:<7} {b:<7} pt {f['cached_pt_bytes']} offheap {f['cached_offheap_bytes']}"
            f" instance_funcs {f['instance_funcs']} put_pt {f['put_instance_pt_bytes']}")
say("# R1", quiet())
for m in MODS:
    for mode in ("lower", "first 233", "first 1000000"):
        v = {"base": [], "change": []}
        for i in range(3):
            for b in (("base", "change") if i % 2 == 0 else ("change", "base")):
                if mode == "lower":
                    v[b].append(ms(b, "lower", m)["fields"]["total_us"])
                else:
                    floor = mode.split()[1]
                    tree = f"{C}/{b}"
                    r = sh(f"ERL_LIBS={tree}/_build/default/lib erl -noshell -pa {tree}/bench/paths "
                           f"-run modulesize main first {MODS[m]} {floor}", cwd=tree)
                    t = re.search(r"total_us => (\d+)", r.stdout)
                    if r.returncode != 0 or not t:
                        say("FAILED", b, mode, m, r.stdout[-600:], r.stderr[-600:]); sys.exit(1)
                    RAW.append({"build": b, "mode": mode, "mod": m, "total_us": int(t.group(1))})
                    v[b].append(int(t.group(1)))
        mb, mc = statistics.median(v["base"]), statistics.median(v["change"])
        say(f"R1 {m:<7} {mode:<14} base {mb} us  change {mc} us  ratio {mc / mb:.2f}")
save()
pairs("N1 qjs steady", lambda b: steady(b, "qjs_reactor", 200, 200000), "base", "null",
      ["compiled", "metered"], 3)
pairs("G4 qjs steady", lambda b: steady(b, "qjs_reactor", 200, 200000), "base", "change",
      ["compiled", "metered"], 3)
pairs("G5 py steady", lambda b: steady(b, "py_reactor", 40, 1000000), "base", "change",
      ["compiled", "metered"], 3)
say("# R3", quiet())
for _ in range(5):
    for b in ("base", "change"):
        out = f"{C}/uk-{b}/boot.txt"
        sh(f"erl -noshell -pa . -pa _build/default/lib/*/ebin -run cb_uk main boot {out}",
           cwd=f"{C}/uk-{b}", cap=300)
for b in ("base", "change"):
    v = [int(x) for x in re.findall(r"boot_ms (\d+)", open(f"{C}/uk-{b}/boot.txt").read())]
    RAW.append({"build": b, "boot_ms": v})
    say(f"R3 boot {b:<7} ms {v} median {statistics.median(v) if v else None}")
for b in ("base", "change"):
    say("# machines", b, quiet())
    out = f"{C}/uk-{b}/machines.txt"
    r = sh(f"erl -noshell -pa . -pa _build/default/lib/*/ebin -run cb_uk main machines 12 {out}",
           cwd=f"{C}/uk-{b}", cap=1800)
    lines = open(out).read().strip().splitlines() if os.path.exists(out) else []
    dump = f"{C}/uk-{b}/erl_crash.dump"
    slogan = ""
    if os.path.exists(dump):
        with open(dump, errors="replace") as fh:
            slogan = [next(fh) for _ in range(3)][-1].strip()[:160]
    RAW.append({"build": b, "machines": lines, "exit": r.returncode, "slogan": slogan})
    say(f"R3 machines {b:<7} {lines[-1] if lines else 'none'} exit {r.returncode} {slogan}")
save()
say("# end", sh("uptime").stdout.strip())
say("done")
