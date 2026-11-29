#!/usr/bin/env python3
"""Exceptions meeting compiled code: the call-path gates, base against change.

The change keeps the state an exception carries across compiled frames and
converts an uncaught one at the outermost call whichever tier ran it. All of
it runs only once something has thrown: a catch clause in
`wasm_exec:do_call/4`, `interpreted_call/4`, `call_host/3`, `foreign_call/5`
and `indirect_out/9`, the leaving of an interpreted invocation, and a catch
clause in `wasm:invoke_at/6`, which no longer goes through
`wasm_exec:call_toplevel/5`. These gates check that the paths that run when
nothing throws did not get slower.

`do_call/4` is on the dispatch path, which AGENTS.md sends through realbench
on QuickJS. Here the BEAM assembly decides that instead: `asm.py` shows
`run/3`, `branch/3` and `do_call/4` emit the same instructions on both sides
apart from the call in `do_call/4`'s exception handler, so a call that does
not throw runs what it ran before. What does change on a path that does not
throw is a `try` in `indirect_out/9` and the shape of `wasm:invoke_at/6`,
and these gates time those.

The script builds both trees itself from `git archive`, runs every
measurement in a fresh emulator, and counts a run only if the 5-minute load
average (the second value `sysctl -n vm.loadavg` prints) is below 8 when it
starts and when it ends. It waits on that same average. A run that fails, or
whose output does not parse, stops the script: that is a finding, not noise.

Gates, fixed before measuring. A ratio is change over base; a pair is one
run of each side, one after the other; six pairs per ordering, base first
(ab) and change first (ba), interleaved; the statistic is the median of the
paired ratios, and both orderings must pass.

  N   null, before each arm: base against base, the same way. Passes when the
      median paired ratio is in 0.95..1.05 in each ordering and neither side
      is bimodal (its slowest run more than 1.5 times its fastest). A failed
      null is discarded and run again, at most three times; three failures
      make that arm inconclusive, neither a pass nor a fail.
  G3  pathbench call (call-fac-10), the outermost call: at or below 1.03.
  G4  pathbench call_host, a call through a host import: at or below 1.03.
  G5  pathbench call_foreign and call_foreign_compiled, a call into another
      instance through a table, interpreted and compiled: at or below 1.03.

A pathbench run's value is the minimum of its rounds, inside one launch.
A pair in which a run gave up under the load rule after six attempts is run
again under the same rule; a second give-up stops the script.

Run the acceptance check on made-up records first, then the gates. Each arm
is 48 runs when its null passes first time.

    python3 -I gates.py selftest
    python3 -I gates.py run REPO BASE CHANGE ROOT

REPO is a git repository holding both commits; BASE is the main this branch
is based on; ROOT is an empty directory for the two trees, the logs, the
manifest and results.json. The summary goes to stdout.
"""
import hashlib, json, os, re, statistics, subprocess, sys, time

PAIRS, LIMIT, ATTEMPTS, NULL_TRIES = 6, 8.0, 6, 3
NULL_BAND, GATE, BIMODAL = (0.95, 1.05), 1.03, 1.5
BENCH = ["benchlib", "pathbench"]


def load5():
    v = subprocess.run(["sysctl", "-n", "vm.loadavg"],
                       capture_output=True, text=True).stdout
    return float(v.strip("{} \n").split()[1])


# -------------------------------------------------------------- parsing ---

def pathbench(name):
    def parse(text):
        m = re.search(r"^%s\t([\d.]+)$" % re.escape(name), text, re.M)
        return float(m.group(1)) if m else None
    return parse


def accept(code, text, l0, l1, parse):
    """The value of one run, or why it does not count: 'failed' stops the
    script, 'load' runs it again."""
    if code != 0:
        return ("failed", None)
    v = parse(text)
    if v is None:
        return ("failed", None)
    if l0 >= LIMIT or l1 >= LIMIT:
        return ("load", v)
    return ("ok", v)


# ------------------------------------------------------------- selftest ---

def selftest():
    p = pathbench("call-fac-10")
    checks = [
        (accept(0, "call-fac-10\t812.4\n", 2.1, 3.4, p), ("ok", 812.4)),
        (accept(1, "call-fac-10\t812.4\n", 2.1, 3.4, p), ("failed", None)),
        (accept(0, "call-fac-10\t812.4\n", 9.2, 3.4, p)[0], "load"),
        (accept(0, "call-fac-10\t812.4\n", 2.1, 8.0, p)[0], "load"),
        (accept(0, "call-fac-10\t812.4\n", 1.0, 1.0,
                pathbench("call-fac-10")), ("ok", 812.4)),
        (accept(0, "call-fac-10\t812.4\n", 1.0, 1.0,
                pathbench("call-through-host-import")), ("failed", None)),
        (bimodal([1.7, 1.8, 13.0]), True),
        (bimodal([1.70, 1.74, 1.69]), False),
        (null_ok({"median": {"ab": 1.0, "ba": 1.06},
                  "bimodal": {"base": False, "change": False}}), False),
        (null_ok({"median": {"ab": 1.0, "ba": 0.97},
                  "bimodal": {"base": False, "change": True}}), False),
        (null_ok({"median": {"ab": 1.01, "ba": 0.97},
                  "bimodal": {"base": False, "change": False}}), True),
    ]
    bad = [(got, want) for got, want in checks if got != want]
    for got, want in bad:
        print("selftest: got %r, want %r" % (got, want))
    print("selftest %s" % ("FAILED" if bad else "ok"))
    return 1 if bad else 0


# ---------------------------------------------------------------- build ---

def sh(cmd, cwd=None, log=None):
    r = subprocess.run(cmd, shell=True, cwd=cwd, capture_output=True,
                       text=True)
    if log:
        open(log, "w").write(r.stdout + r.stderr)
    if r.returncode != 0:
        tail = (r.stdout + r.stderr)[-3000:]
        raise SystemExit("failed: %s\n%s" % (cmd, tail))
    return r.stdout.strip()


def sha(path):
    return hashlib.sha256(open(path, "rb").read()).hexdigest()


def build(repo, commit, tree, root):
    name = os.path.basename(tree)
    full = sh("git -C %s rev-parse %s^{commit}" % (repo, commit))
    stamp = tree + ".commit"
    if os.path.isdir(tree) and open(stamp).read() != full:
        raise SystemExit("%s holds another commit; remove it" % tree)
    if not os.path.isdir(tree):
        os.makedirs(tree)
        open(stamp, "w").write(full)
        sh("git -C %s archive %s | tar -x -C %s" % (repo, full, tree))
        sh("rebar3 compile", cwd=tree,
           log=os.path.join(root, "build-%s.log" % name))
        ebin = os.path.join(tree, "_build", "default", "lib", "wasm", "ebin")
        paths = os.path.join(tree, "bench", "paths")
        sh("erlc -o %s -pa %s %s" % (paths, ebin, " ".join(
            os.path.join(paths, m + ".erl") for m in BENCH)))
    src = hashlib.sha256()
    for d in ["src", "src/component", "src/wasi", "src/worker", "include"]:
        p = os.path.join(tree, d)
        for f in sorted(os.listdir(p)):
            if f.endswith((".erl", ".hrl")):
                src.update(open(os.path.join(p, f), "rb").read())
    abi = re.search(r"-define\(ABI, (\d+)\)",
                    open(os.path.join(tree, "src", "wasm_jit.erl")).read())
    return {"tree": tree, "commit": full, "src_sha256": src.hexdigest(),
            "abi": int(abi.group(1)),
            "bench": {m: sha(os.path.join(tree, "bench", "paths", m + ".erl"))
                      for m in BENCH}}


# ------------------------------------------------------------- measuring ---

def erl(tree, args):
    return ("cd %s && ERL_CRASH_DUMP_SECONDS=0 ERL_LIBS=%s/_build/default/lib "
            "erl -noshell -pa %s/bench/paths %s" % (tree, tree, tree, args))


def timed(cmd, parse):
    for attempt in range(1, ATTEMPTS + 1):
        while load5() >= LIMIT:
            time.sleep(15)
        l0 = load5()
        r = subprocess.run(cmd, shell=True, capture_output=True, text=True)
        l1 = load5()
        text = r.stdout + r.stderr
        status, v = accept(r.returncode, text, l0, l1, parse)
        if status == "failed":
            raise SystemExit("run failed: %s\n%s" % (cmd, text[-3000:]))
        if status == "ok":
            counts = re.search(r"#\{[^}]*compiled =>[^}]*\}",
                               " ".join(text.split()))
            return {"v": v, "l0": l0, "l1": l1, "attempts": attempt,
                    "counts": counts.group(0) if counts else None}
    return None


def pair(x, y):
    for _ in range(2):
        a = timed(*x)
        b = a and timed(*y)
        if a and b:
            return a, b
    raise SystemExit("a pair gave up under the load rule twice: %s" % x[0])


def pairs(x, y):
    rec = {"ab": [], "ba": []}
    for _ in range(PAIRS):
        a, b = pair(x, y)
        rec["ab"].append({"base": a, "change": b, "ratio": b["v"] / a["v"]})
        b, a = pair(y, x)
        rec["ba"].append({"base": a, "change": b, "ratio": b["v"] / a["v"]})
    rec["median"] = {k: statistics.median(p["ratio"] for p in rec[k])
                     for k in ["ab", "ba"]}
    side = lambda s: [p[s]["v"] for k in ["ab", "ba"] for p in rec[k]]
    rec["bimodal"] = {"base": bimodal(side("base")),
                      "change": bimodal(side("change"))}
    return rec


def bimodal(vs):
    return max(vs) > BIMODAL * min(vs)


def null_ok(rec):
    lo, hi = NULL_BAND
    return (all(lo <= rec["median"][k] <= hi for k in ["ab", "ba"])
            and not any(rec["bimodal"].values()))


def arm(name, mk, base, change, results, save):
    rec = {"nulls": []}
    for _ in range(NULL_TRIES):
        n = pairs(mk(base), mk(base))
        rec["nulls"].append(n)
        ok = null_ok(n)
        print("%-30s null   ab %.3f ba %.3f %s" % (
            name, n["median"]["ab"], n["median"]["ba"],
            "pass" if ok else "fail"), flush=True)
        save()
        if ok:
            break
    else:
        rec["verdict"] = "inconclusive"
        results[name] = rec
        print("%-30s INCONCLUSIVE: three nulls failed" % name, flush=True)
        save()
        return
    c = pairs(mk(base), mk(change))
    rec["change"] = c
    passed = all(c["median"][k] <= GATE for k in ["ab", "ba"])
    rec["verdict"] = "pass" if passed else "fail"
    results[name] = rec
    print("%-30s change ab %.3f ba %.3f %s%s" % (
        name, c["median"]["ab"], c["median"]["ba"],
        "PASS" if passed else "FAIL",
        " (bimodal: %s)" % c["bimodal"] if any(c["bimodal"].values())
        else ""), flush=True)
    save()


def run(repo, base_commit, change_commit, root):
    root = os.path.abspath(root)
    os.makedirs(root, exist_ok=True)
    base = build(repo, base_commit, os.path.join(root, "ew-base"), root)
    change = build(repo, change_commit, os.path.join(root, "ew-change"), root)
    if base["bench"] != change["bench"]:
        raise SystemExit("the two trees do not run the same harness")
    uname = sh("uname -a")
    otp = sh("erl -noshell -eval 'io:format(\"~s\", "
             "[erlang:system_info(otp_release)]), halt().'")
    diff = sh("git -C %s diff --stat %s %s -- src include c_src" % (
        repo, base["commit"], change["commit"]))
    manifest = {"base": base, "change": change, "machine": uname, "otp": otp,
                "diff": diff,
                "started": time.strftime("%Y-%m-%d %H:%M:%S"),
                "load5_at_start": load5()}
    json.dump(manifest, open(os.path.join(root, "manifest.json"), "w"),
              indent=1)
    print("base %s change %s abi %d/%d otp %s" % (
        base["commit"][:7], change["commit"][:7], base["abi"],
        change["abi"], otp), flush=True)
    out = os.path.join(root, "results.json")
    results = {"manifest": manifest}
    save = lambda: json.dump(results, open(out, "w"), indent=1)

    def path(arm_name, label):
        return lambda t: (erl(t["tree"], "-run pathbench main " + arm_name),
                          pathbench(label))

    for name, mk in [
            ("G3 pathbench call", path("call", "call-fac-10")),
            ("G4 pathbench call_host",
             path("call_host", "call-through-host-import")),
            ("G5 pathbench call_foreign",
             path("call_foreign", "call-foreign-interpreted")),
            ("G5 pathbench call_foreign_compiled",
             path("call_foreign_compiled", "call-foreign-compiled"))]:
        arm(name, mk, base, change, results, save)
    results["finished"] = time.strftime("%Y-%m-%d %H:%M:%S")
    save()
    print("done", flush=True)


if __name__ == "__main__":
    if sys.argv[1:2] == ["selftest"]:
        sys.exit(selftest())
    if sys.argv[1:2] == ["run"] and len(sys.argv) == 6:
        run(*sys.argv[2:6])
        sys.exit(0)
    raise SystemExit(__doc__)
