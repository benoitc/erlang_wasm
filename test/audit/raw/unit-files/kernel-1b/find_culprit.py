#!/usr/bin/env python3
"""Find the function of the executed set whose generated code makes the
kernel trap. Each round compiles a subset in the booting VM (no cache) and
boots for up to 40 s: TRAP if `_start' ends with a trap, OK on the prompt or
no trap. Keeps the half that still traps; stops when one function is left or
neither half traps on its own."""
import subprocess, sys
root = sys.argv[1]
fs = [int(l) for l in open(root + "/unkernel.hot") if l.strip()]
def trial(sub):
    open(root + "/subset.hot", "w").write("".join("%d\n" % i for i in sub))
    cmd = ("cd %s/uk-1b && UK_WASM=%s/unkernel.wasm /opt/homebrew/bin/erl -noshell "
           "-pa ../ew-1b/_build/default/lib/*/ebin -pa _build/default/lib/unkernel_beam/ebin "
           "-pa .. -run ub1 main diag %s/subset.hot none 40" % (root, root, root))
    r = subprocess.run(cmd, shell=True, capture_output=True, text=True)
    out = r.stdout + r.stderr
    v = "TRAP" if "EXIT code" in out and "trap" in out else ("PROMPT" if "PROMPT" in out else "OK")
    tail = [l for l in out.splitlines() if l.startswith("HOOK") or "EXIT" in l or "kind =>" in l or "ctx" in l]
    print("%-6s n=%-5d first=%s %s" % (v, len(sub), sub[:3], " | ".join(tail)[:300]), flush=True)
    return v == "TRAP"
cur = fs
assert trial(cur), "the whole set does not trap"
while len(cur) > 1:
    a, b = cur[:len(cur) // 2], cur[len(cur) // 2:]
    if trial(a): cur = a
    elif trial(b): cur = b
    else:
        print("NEITHER half traps alone: n=%d" % len(cur), flush=True); break
print("RESULT", cur if len(cur) < 50 else len(cur), flush=True)
