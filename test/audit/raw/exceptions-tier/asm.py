#!/usr/bin/env python3
"""The dispatch path, by its instructions: base against change.

Builds `wasm_exec' and `wasm' from both commits to BEAM assembly (`erlc -S')
and compares them function by function, with label numbers and source lines
taken out, since moving code renumbers both. A function that prints `same'
emits the same instructions on both sides; for one that differs, the lines
that differ are printed.

    python3 -I asm.py REPO BASE CHANGE OUT

OUT is an empty directory for the two source trees and their `.S' files.
"""
import difflib, os, re, subprocess, sys

FUNS = [("wasm_exec", "run/3"), ("wasm_exec", "branch/3"),
        ("wasm_exec", "do_call/4"), ("wasm_exec", "interpreted_call/4"),
        ("wasm_exec", "call_host/3"), ("wasm_exec", "foreign_call/5"),
        ("wasm_exec", "indirect_out/9"), ("wasm", "invoke_at/6")]


def sh(cmd, cwd=None):
    r = subprocess.run(cmd, shell=True, cwd=cwd, capture_output=True,
                       text=True)
    if r.returncode != 0:
        raise SystemExit("failed: %s\n%s" % (cmd, r.stdout + r.stderr))
    return r.stdout.strip()


def build(repo, commit, tree):
    os.makedirs(tree)
    sh("git -C %s archive %s src include | tar -x -C %s" % (repo, commit, tree))
    sh("erlc -S -I include -I src -o . src/wasm_exec.erl src/wasm.erl",
       cwd=tree)


def body(path, name):
    out, on = [], False
    for line in open(path):
        m = re.match(r"\{function, (\S+), (\d+), \d+\}\.", line)
        if m:
            on = "%s/%s" % m.groups() == name
            continue
        if on:
            l = re.sub(r"\{line,\[[^\]]*\]\}|,\{location,[^}]*\}\]\}\.", "",
                       line.rstrip())
            l = re.sub(r"\{f,\d+\}", "{f,_}", l)
            l = re.sub(r"\{label,\d+\}", "{label,_}", l)
            out.append(l)
    return out


def main(repo, base, change, out):
    build(repo, base, os.path.join(out, "base"))
    build(repo, change, os.path.join(out, "change"))
    # Tree ids, not commit ids: a rebase that leaves `src' and `include'
    # alone keeps them, so this output still names what it compared.
    tree = lambda rev: " ".join(
        "%s %s" % (d, sh("git -C %s rev-parse %s:%s" % (repo, rev, d))[:10])
        for d in ("src", "include"))
    print("base   %s" % tree(base))
    print("change %s" % tree(change))
    for mod, fun in FUNS:
        x = body(os.path.join(out, "base", mod + ".S"), fun)
        y = body(os.path.join(out, "change", mod + ".S"), fun)
        d = [l for l in difflib.unified_diff(x, y, lineterm="", n=0)
             if l[:1] in "+-" and not l.startswith(("+++", "---"))]
        print("%-10s %-20s %s" % (mod, fun, "same" if not d else
                                  "%d lines differ" % len(d)))
        for l in d:
            print("    " + l)


if __name__ == "__main__":
    if len(sys.argv) != 5:
        raise SystemExit(__doc__)
    main(*sys.argv[1:5])
