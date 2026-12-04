"""Launch each side in a fresh emulator. Row durations are nanoseconds."""
import json
import os
import subprocess
import sys
import time
from pathlib import Path
from statistics import median

WARM = ["25_warm", "200_warm", "calculator", "data_transform"]
FIELDS = ["load", "first", "warm", "bytes", "ir", "loaded", "used"]


def run(arm):
    result = subprocess.run(
        ["erl", "+S", "4", "-noshell", "-pa", "drivers", "wasm_tools/ebin",
         arm, "-run", "smallir", "main", "fixtures"],
        env=dict(os.environ, ERL_LIBS=str(Path("runtime").resolve())),
        check=True, text=True, stdout=subprocess.PIPE)
    values = {}
    for line in result.stdout.splitlines():
        parts = line.split()
        if parts[:1] == ["core"]:
            for name, value in zip(FIELDS, parts[2:], strict=True):
                values[f"{parts[1]}_{name}"] = int(value)
        elif parts[:1] == ["component"]:
            values[parts[1]] = int(parts[2])
    if len(values) != 16 or any(values[key] <= 0 for key in WARM):
        raise ValueError(result.stdout)
    return values


def compare(arm, attempt):
    rows = []
    for i in range(12):
        while True:
            start = os.getloadavg()[1]
            if start >= 8:
                time.sleep(20)
                continue
            if i % 2:
                change, base = run(arm), run("base")
                order = "BA"
            else:
                base, change = run("base"), run(arm)
                order = "AB"
            end = os.getloadavg()[1]
            row = dict(arm=arm, attempt=attempt, pair=i + 1, order=order,
                       start=start, end=end, base=base, change=change)
            print(json.dumps(row), flush=True)
            if end < 8:
                rows.append(row)
                break
    return rows


def null_ok(rows):
    for key in WARM:
        for order in ["AB", "BA"]:
            ratios = [r["change"][key] / r["base"][key] for r in rows
                      if r["order"] == order]
            if not 0.95 <= median(ratios) <= 1.05:
                return False
    return True


if __name__ == "__main__":
    for arm in sys.argv[1:]:
        for attempt in range(1, 4):
            rows = compare(arm, attempt)
            if arm != "base" or null_ok(rows):
                break
        else:
            sys.exit("Three null sets missed the gate")
