#!/usr/bin/env python3
"""What checking a component call's arguments costs: base main, as run.sh
is given it, against component-tools step 2 (the argument check). Each run in
a fresh VM; a timed run counts only if the 5-minute load average is below 8
at both ends. Gates, fixed before measuring, all on
bench/paths/checkbench.erl:

  G0  the null set, base against base, for every arm below, six pairs per
      ordering. Pass: median paired ratio in 0.95..1.05 in each ordering, and
      neither side bimodal (sorted per-run values with a gap of more than 25%
      between neighbours, at least three runs on each side of it). A failed
      null set is discarded and run again, at most three times; three
      failures make that arm inconclusive, neither a win nor a loss.
  G1  record: echo-point, a record of two s32. The check is a walk of two
      integers; it must not show. Pass: median paired ratio, change over
      base, at or below 1.03 in both orderings.
  G2  host: read-add, two u32 in, one host function whose u32 result is
      checked before it goes back. Pass: at or below 1.03 in both orderings.
  G3  strings: echo-list-string, 64 strings of 64 bytes. The check adds one
      UTF-8 pass over each argument string, which the lift already makes over
      each result string. Pass: at or below 1.10 in both orderings.
  G4  string: echo-string, one 15 KiB string. Pass: at or below 1.15 in both
      orderings.

  A pair is one run of each side, each in a fresh emulator, one after the
  other; its ratio is the change's per_call_ns over the base's. Every pair is
  kept in OUT, not only the medians. A run that gives up under the load rule
  after six attempts stops the script, to be run again under the same rule.

    gates.py ROOT OUT
    gates.py --selftest

`--selftest` feeds the acceptance check a healthy record, a failed run and
records taken at high load, and the bimodality test three sets.

ROOT holds ew-base and ew-change, each compiled, and cb/checkbench.beam
(run.sh makes them). ERL names the emulator, `erl` by default.
"""
import json, os, re, statistics, subprocess, sys, time

root, out = (sys.argv[1:3] + [None])[:2]
PAIRS, LIMIT, ATTEMPTS, NULL_TRIES = 6, 8.0, 6, 3
ERL = os.environ.get("ERL", "erl")
BASE, CHANGE = root + "/ew-base", root + "/ew-change"
CB = root + "/cb"
ARMS = [("G1", "record", 1.03), ("G2", "host", 1.03),
        ("G3", "strings", 1.10), ("G4", "string", 1.15)]
results = {"limit_load": LIMIT, "pairs_per_ordering": PAIRS, "gates": {}}

def save():
    json.dump(results, open(out, "w"), indent=1)

def load5():
    v = subprocess.run(["sysctl", "-n", "vm.loadavg"], capture_output=True,
                       text=True).stdout
    return float(v.strip("{} \n").split()[1])

def cmd(ew, arm):
    return ("cd %s && ERL_CRASH_DUMP_SECONDS=0 ERL_LIBS=%s/_build/default/lib "
            "%s -noshell -pa %s -run checkbench main %s"
            % (ew, ew, ERL, CB, arm))

def parse(text):
    m = re.search(r"^RESULT arm=\S+ per_call_ns=(\d+)", text, re.M)
    return float(m.group(1)) if m else None

# What one run counts as: its value, "failed" when it did not run to its
# RESULT line, "load" when the 5-minute load was not below LIMIT at both ends.
def accept(code, text, l0, l1):
    v = parse(text)
    if code != 0 or v is None:
        return "failed"
    if l0 >= LIMIT or l1 >= LIMIT:
        return "load"
    return v

def timed(c):
    for attempt in range(ATTEMPTS):
        while load5() >= LIMIT:
            time.sleep(15)
        l0 = load5()
        r = subprocess.run(c, shell=True, capture_output=True, text=True)
        l1 = load5()
        v = accept(r.returncode, r.stdout + r.stderr, l0, l1)
        if v == "failed":
            text = (r.stdout + r.stderr)[-3000:]
            raise SystemExit("run failed: %s\n%s" % (c, text))
        if v != "load":
            return {"v": v, "l0": l0, "l1": l1, "attempts": attempt + 1}
    raise SystemExit("gave up under the load rule: " + c)


def pairs(x, y):
    rec = {"ab": [], "ba": []}
    for _ in range(PAIRS):
        a = timed(x); b = timed(y)
        rec["ab"].append({"x": a, "y": b, "ratio": b["v"] / a["v"]})
        b = timed(y); a = timed(x)
        rec["ba"].append({"x": a, "y": b, "ratio": b["v"] / a["v"]})
    med = {k: statistics.median(p["ratio"] for p in v) for k, v in rec.items()}
    return {"pairs": rec, "median": med}

def bimodal(values):
    v = sorted(values)
    for i in range(3, len(v) - 2):
        if v[i] > v[i - 1] * 1.25:
            return True
    return False

if root == "--selftest":
    healthy = ("RESULT arm=record per_call_ns=21345 calls=20000 rounds=7 "
               "load_start=2.10 load_end=2.40\n")
    crashed = "{\"init terminating in do_boot\",{undef,...}}\n"
    assert accept(0, healthy, 2.1, 2.4) == 21345.0
    assert accept(1, crashed, 2.1, 2.4) == "failed"
    assert accept(0, crashed, 2.1, 2.4) == "failed"
    assert accept(0, healthy, 9.5, 2.4) == "load"
    assert accept(0, healthy, 2.1, 8.0) == "load"
    assert not bimodal([100, 101, 99, 102, 100, 98, 101, 100, 99, 103, 100, 101])
    assert bimodal([100, 101, 99, 102, 100, 98, 140, 141, 139, 142, 140, 138])
    assert not bimodal([100, 101, 99, 102, 100, 98, 101, 100, 99, 103, 140, 141])
    print("selftest ok")
    sys.exit(0)

def sides(rec):
    xs = [p["x"]["v"] for k in ("ab", "ba") for p in rec["pairs"][k]]
    ys = [p["y"]["v"] for k in ("ab", "ba") for p in rec["pairs"][k]]
    return xs, ys

def null_ok(rec):
    xs, ys = sides(rec)
    return (all(0.95 <= m <= 1.05 for m in rec["median"].values())
            and not bimodal(xs) and not bimodal(ys))

for gate, arm, limit in ARMS:
    entry = {"arm": arm, "limit": limit, "nulls": []}
    results["gates"][gate] = entry
    passed_null = False
    for _ in range(NULL_TRIES):
        rec = pairs(cmd(BASE, arm), cmd(BASE, arm))
        rec["pass"] = null_ok(rec)
        entry["nulls"].append(rec)
        save()
        print("%s null %-8s ab %.3f ba %.3f %s" % (
            gate, arm, rec["median"]["ab"], rec["median"]["ba"],
            "ok" if rec["pass"] else "FAILED"), flush=True)
        if rec["pass"]:
            passed_null = True
            break
    if not passed_null:
        entry["verdict"] = "inconclusive"
        print("%s %-8s inconclusive: three null sets failed" % (gate, arm),
              flush=True)
        save()
        continue
    rec = pairs(cmd(BASE, arm), cmd(CHANGE, arm))
    entry["change"] = rec
    xs, ys = sides(rec)
    entry["base_ns_median"] = statistics.median(xs)
    entry["change_ns_median"] = statistics.median(ys)
    entry["bimodal"] = {"base": bimodal(xs), "change": bimodal(ys)}
    ok = all(m <= limit for m in rec["median"].values())
    entry["verdict"] = "pass" if ok else "fail"
    save()
    print("%s %-8s ab %.3f ba %.3f (limit %.2f) base %.0f ns change %.0f ns %s" % (
        gate, arm, rec["median"]["ab"], rec["median"]["ba"], limit,
        entry["base_ns_median"], entry["change_ns_median"],
        "PASS" if ok else "FAIL"), flush=True)
print("done", flush=True)
