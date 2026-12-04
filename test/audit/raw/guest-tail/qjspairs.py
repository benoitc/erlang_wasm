import os
import subprocess
import sys
import time

base, tail, drivers = sys.argv[1:]
for pair in range(12):
    order = ["AB", "BA"][pair % 2]
    for side in order:
        tree = base if side == "A" else tail
        while True:
            start = os.getloadavg()[1]
            if start >= 8:
                time.sleep(20)
                continue
            env = dict(os.environ, ERL_LIBS=tree + "/_build/default/lib")
            r = subprocess.check_output(["erl", "+S", "4", "-noshell", "-pa",
                                         drivers, "-run", "realbench", "main",
                                         "qjs"], env=env, cwd=tree, text=True)
            end = os.getloadavg()[1]
            print(pair, order, side, start, end, r.strip(), flush=True)
            if end < 8:
                break
