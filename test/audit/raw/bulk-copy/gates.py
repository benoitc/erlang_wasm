#!/usr/bin/env python3
"""Bulk copy gates: the parent commit (base) against the bulk-copy branch
(change). Written before anything was measured.

Three benches, each side in a fresh emulator per run:
  micro   bulkbench.erl: host copies and compiled memory.copy/memory.fill,
          ns per operation, the lowest of five rounds inside one launch;
  redb    wasm_storage's benchmarks/wasm_redb_trace.erl, engine mode,
          us per operation for a random get and a durable commit;
  qjs     test/audit/raw/i64-small-values/qjsbench.erl, time mode, QuickJS
          compiled, warm _start (the median of its three warm runs).

The protocol (docs/contributing/measuring.md): six pairs per ordering, a pair
being one run of each side, one after the other; its ratio is change over
base. A null set first, base against base: it passes when the median paired
ratio of every gated metric is within 0.95..1.05 in each ordering and
neither side is bimodal; a failed null is run again, at most three times,
and three failures make that bench inconclusive. A run counts only if the
5-minute load average is below 8 when it starts and when it ends; it is
redone otherwise, up to six attempts, and a pair that gives up is run again
under the same rule. Every pair is written to OUT, not only the medians.

Gates, on the median paired ratio, in each ordering; both must pass. A win
is "at or below X", a no-slowdown gate "at or below 1.03":

  M1  read_memory 4 KiB                 <= 0.90
  M2  read_memory 64 B                  <= 1.03
  M3  read_memory 1001 B (redb reply)   <= 0.90
  M4  write_memory 4 KiB                <= 1.03
  M5  write_memory 64 B                 <= 1.03
  M6  memory.copy 4 KiB, aligned        <= 1.03
  M7  memory.copy 4 KiB, misaligned     <= 0.90
  M8  memory.copy 1000 B, misaligned    <= 0.90
  M9  memory.copy 22 B, misaligned      <= 0.80
  M10 memory.fill 4 KiB                 <= 1.03
  M11 memory.fill 127 B at an odd addr  <= 0.90
  R1  redb random get, one transaction  <= 1.03
  R2  redb durable commit of one put    <= 1.03
  Q1  QuickJS compiled, warm _start     <= 1.03

Each run must also pass its own checks: bulkbench compares every arm's
memory with a binary model and fails a guest arm that did not run compiled;
qjsbench checks QuickJS's output and how many functions compiled; the redb
harness matches every reply.

    gates.py ROOT QJS_WASM WASM_STORAGE OUT [micro|redb|qjs ...]
    gates.py --selftest

ROOT holds ew-base/ and ew-change/ (built), bb/ (bulkbench.beam and
qjsbench.beam), lib-base/ and lib-change/ (ERL_LIBS for the redb harness)
and redb-base/ and redb-change/ (its directories, prepared): setup.sh makes
them.
"""
import json, re, statistics, subprocess, sys, time

PAIRS, LIMIT, ATTEMPTS, NULL_TRIES = 6, 8.0, 6, 3
ERL = "erl"

GATES = {
    "micro": [("M1", "read_4k", 0.90), ("M2", "read_64", 1.03),
              ("M3", "read_1001", 0.90), ("M4", "write_4k", 1.03),
              ("M5", "write_64", 1.03), ("M6", "copy_4k_aligned", 1.03),
              ("M7", "copy_4k_misaligned", 0.90),
              ("M8", "copy_1000_misaligned", 0.90),
              ("M9", "copy_22_misaligned", 0.80), ("M10", "fill_4k", 1.03),
              ("M11", "fill_127_odd", 0.90)],
    "redb": [("R1", "get_random_one_txn", 1.03),
             ("R2", "commit_1_put_immediate", 1.03)],
    "qjs": [("Q1", "warm_med_us", 1.03)],
}

def load5():
    v = subprocess.run(["sysctl", "-n", "vm.loadavg"], capture_output=True,
                       text=True).stdout
    return float(v.strip("{} \n").split()[1])

# --- parsing: each answers a record, or None for a run that does not count.

def parse_micro(text):
    t = " ".join(text.split())
    if re.search(r"failed => \{", t) or "ns_per_op =>" not in t:
        return None
    block = re.search(r"ns_per_op => #\{(.*?)\}", t).group(1)
    ns = {k: float(v) for k, v in re.findall(r"(\w+) => ([0-9.e+-]+)", block)}
    if sorted(ns) != sorted(m for _, m, _ in GATES["micro"]):
        return None
    return {"metrics": ns,
            "memory_beam": re.search(r'memory_beam => <<"(\w+)">>', t).group(1),
            "raw": t}

def parse_redb(text):
    m = {}
    for name in ("get_random_one_txn", "commit_1_put_immediate"):
        r = re.search(r"== %s: \d+ ops, ([0-9.]+) us/op" % name, text)
        if not r:
            return None
        m[name] = float(r.group(1))
    # The harness prints the tier's counters last; a run that crashed does not.
    if "jit #{" not in text:
        return None
    return {"metrics": m, "raw": text[-4000:]}

def parse_qjs(text):
    t = " ".join(text.split())
    # `failed => 0' is a compile counter; a crashed run prints `failed => {...}'.
    if re.search(r"failed => \{", t) or "warm_us =>" not in t:
        return None
    warm = [int(x) for x in
            re.search(r"warm_us => \[([0-9, ]+)\]", t).group(1).split(",")]
    return {"metrics": {"warm_med_us": statistics.median(warm)}, "raw": t}

PARSE = {"micro": parse_micro, "redb": parse_redb, "qjs": parse_qjs}

def counts(l0, l1):
    return l0 < LIMIT and l1 < LIMIT

def command(bench, side, a):
    ew = "%s/ew-%s" % (a["root"], side)
    if bench == "micro":
        return ("cd %s && ERL_CRASH_DUMP_SECONDS=0 %s -noshell "
                "-pa _build/default/lib/*/ebin -pa %s/bb -run bulkbench main %s"
                % (ew, ERL, a["root"], side))
    if bench == "redb":
        return ("cd %s && ERL_CRASH_DUMP_SECONDS=0 ERL_LIBS=%s/lib-%s %s "
                "-noshell -pa %s/_build/test/extras/benchmarks "
                "-run wasm_redb_trace main %s/redb-%s engine"
                % (a["root"], a["root"], side, ERL, a["ws"], a["root"], side))
    return ("cd %s && ERL_CRASH_DUMP_SECONDS=0 ERL_LIBS=%s/_build/default/lib "
            "%s -noshell -pa %s/bb -run qjsbench main time '' %s %s"
            % (ew, ew, ERL, a["root"], side, a["qjs"]))

def run(bench, side, a):
    for attempt in range(ATTEMPTS):
        while load5() >= LIMIT:
            time.sleep(15)
        l0 = load5()
        r = subprocess.run(command(bench, side, a), shell=True,
                           capture_output=True, text=True)
        l1 = load5()
        rec = PARSE[bench](r.stdout) if r.returncode == 0 else None
        if rec is None:
            raise SystemExit("run failed: %s %s\n%s%s" % (
                bench, side, r.stdout[-3000:], r.stderr[-2000:]))
        rec.update(attempts=attempt + 1, l0=l0, l1=l1, side=side)
        if counts(l0, l1):
            return rec
    return None

def pair(bench, x, y, a, order):
    for _ in range(2):
        if order == "ab":
            rx = run(bench, x, a); ry = run(bench, y, a)
        else:
            ry = run(bench, y, a); rx = run(bench, x, a)
        if rx and ry:
            return {"x": rx, "y": ry,
                    "ratio": {m: ry["metrics"][m] / rx["metrics"][m]
                              for m in rx["metrics"]}}
    raise SystemExit("a pair gave up under the load rule twice: %s" % bench)

def bimodal(values):
    """Two groups of at least three runs, split by a gap wider than a tenth of
    the median."""
    v = sorted(values)
    if len(v) < 6:
        return False
    med = statistics.median(v)
    for i in range(3, len(v) - 2):
        if v[i] - v[i - 1] > 0.10 * med:
            return True
    return False

def run_set(bench, name, x, y, a):
    rec = {o: [pair(bench, x, y, a, o) for _ in range(PAIRS)] for o in ("ab", "ba")}
    metrics = [m for _, m, _ in GATES[bench]]
    med = {o: {m: statistics.median([p["ratio"][m] for p in rec[o]])
               for m in metrics} for o in rec}
    modal = {m: {s: bimodal([p[s]["metrics"][m] for o in rec for p in rec[o]])
                 for s in ("x", "y")} for m in metrics}
    for m in metrics:
        print("%-6s %-5s %-24s ab %.3f ba %.3f  bimodal %s" % (
            bench, name, m, med["ab"][m], med["ba"][m], modal[m]), flush=True)
        for o in rec:
            print("    %s %s" % (o, [(round(p["x"]["metrics"][m], 2),
                                     round(p["y"]["metrics"][m], 2))
                                    for p in rec[o]]), flush=True)
    return {"pairs": rec, "median": med, "bimodal": modal}

def null_passes(s):
    return all(0.95 <= s["median"][o][m] <= 1.05
               for o in s["median"] for m in s["median"][o]) \
        and not any(v for m in s["bimodal"] for v in s["bimodal"][m].values())

def verdict(bench, s):
    out = []
    for gate, m, limit in GATES[bench]:
        ab, ba = s["median"]["ab"][m], s["median"]["ba"][m]
        ok = ab <= limit and ba <= limit
        out.append((gate, m, ab, ba, limit, ok))
        print("%-4s %-24s %.3f / %.3f  at most %.2f  %s" % (
            gate, m, ab, ba, limit, "pass" if ok else "FAIL"), flush=True)
    return out

def main(argv):
    root, qjs, ws, out = argv[1:5]
    benches = argv[5:] or ["micro", "redb", "qjs"]
    a = {"root": root, "qjs": qjs, "ws": ws}
    results = {}
    for bench in benches:
        nulls = []
        for _ in range(NULL_TRIES):
            n = run_set(bench, "null", "base", "base", a)
            nulls.append(n)
            if null_passes(n):
                break
        results[bench] = {"nulls": nulls}
        json.dump(results, open(out, "w"), indent=1)
        if not null_passes(nulls[-1]):
            print("%s: inconclusive, the null failed three times" % bench,
                  flush=True)
            continue
        c = run_set(bench, "change", "base", "change", a)
        results[bench]["change"] = c
        results[bench]["verdict"] = verdict(bench, c)
        json.dump(results, open(out, "w"), indent=1)
    print("done", flush=True)

# --- the acceptance check, fed one healthy record, one from a failed run and
# one taken at high load: it must accept the first and refuse the other two.

def selftest():
    names = [m for _, m, _ in GATES["micro"]]
    healthy = "#{tag => \"base\",counts => #{failed => 0,compiled => 2,entered => 60},ns_per_op => #{%s},memory_beam => <<\"AB12\">>,load_start => 1.2,load_end => 1.4}." % \
        ",".join("%s => %d.5" % (n, 100 + i) for i, n in enumerate(names))
    failed = "#{tag => \"base\",failed => {error,{wrong_memory,copy,{1,2,3}},[]},load_start => 1.2,load_end => 1.4}."
    redb_ok = ("load ...\n== get_random_one_txn: 20000 ops, 46.20 us/op\n"
               "== commit_1_put_immediate: 200 ops, 1913.00 us/op\n"
               "jit #{compiled => 815,failed => 0}\n")
    redb_bad = "load ...\n== get_random_one_txn: 20000 ops, 46.20 us/op\n{error,{badmatch,not_found}}\n"
    qjs_ok = "#{cold_us => 95000000,warm_us => [145977,144935,146000],beam_bytes => 12764144,compiled => 223,failed => 0,load_start => 1.0,load_end => 1.0}."
    qjs_bad = "#{failed => {error,{output,<<>>},[]},load_end => 1.0}."
    checks = [
        ("micro healthy", parse_micro(healthy) is not None and counts(1.2, 1.4)),
        ("micro failed run refused", parse_micro(failed) is None),
        ("micro high load refused", not counts(9.3, 2.0)),
        ("redb healthy", parse_redb(redb_ok) is not None),
        ("redb failed run refused", parse_redb(redb_bad) is None),
        ("redb high load refused", not counts(2.0, 8.0)),
        ("qjs healthy", parse_qjs(qjs_ok) is not None),
        ("qjs failed run refused", parse_qjs(qjs_bad) is None),
        ("bimodal seen", bimodal([10, 10.1, 10.2, 13, 13.1, 13.2])),
        ("unimodal kept", not bimodal([10, 10.1, 10.2, 10.3, 10.2, 10.1])),
    ]
    for name, ok in checks:
        print("%-28s %s" % (name, "ok" if ok else "WRONG"))
    return all(ok for _, ok in checks)

if __name__ == "__main__":
    if sys.argv[1:] == ["--selftest"]:
        sys.exit(0 if selftest() else 1)
    main(sys.argv)
