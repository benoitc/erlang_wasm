#!/usr/bin/env python3
"""G4 again, alone, with twelve pairs per ordering: the confirmation run.

The first run of `gates.py' failed G4 in one ordering (1.053 / 1.022) while
its own nulls reached 0.950 and the BEAM assembly showed nothing new on the
path a host call takes when nothing throws (`asm.txt'). Declared before this
run, and final whichever way it comes out: the same arm, the same trees, a
null first under the same rule, twelve pairs per ordering instead of six,
pass at or below 1.03 in both orderings.

    python3 -I confirm_g4.py GATES_PY ROOT

ROOT is the directory `gates.py run' built its two trees in; they are reused,
and their commits are checked against the manifest it wrote.
"""
import importlib.util, json, os, sys, time

gates_py, root = sys.argv[1:3]
spec = importlib.util.spec_from_file_location("gates", gates_py)
g = importlib.util.module_from_spec(spec)
spec.loader.exec_module(g)
g.PAIRS = 12

manifest = json.load(open(os.path.join(root, "manifest.json")))
trees = {}
for side in ("base", "change"):
    t = manifest[side]
    if open(t["tree"] + ".commit").read() != t["commit"]:
        raise SystemExit("%s no longer holds %s" % (t["tree"], t["commit"]))
    trees[side] = t

out = os.path.join(root, "confirm-g4.json")
results = {"manifest": manifest, "pairs": g.PAIRS,
           "started": time.strftime("%Y-%m-%d %H:%M:%S")}
save = lambda: json.dump(results, open(out, "w"), indent=1)
mk = lambda t: (g.erl(t["tree"], "-run pathbench main call_host"),
                g.pathbench("call-through-host-import"))
g.arm("G4 pathbench call_host x12", mk, trees["base"], trees["change"],
      results, save)
results["finished"] = time.strftime("%Y-%m-%d %H:%M:%S")
save()
print("done", flush=True)
