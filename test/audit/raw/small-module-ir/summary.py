"""Summarize the within-launch medians and the paired ratios in each order."""
import json
import sys
from pathlib import Path
from statistics import median


def paired(rows, measure):
    return [median(measure(row) for row in rows if row["order"] == order)
            for order in ["AB", "BA"]]


def payback(row, size):
    base = row["base"]
    change = row["change"]
    extra = (change[size + "_load"] + change[size + "_first"]
             - base[size + "_load"] - base[size + "_first"])
    return extra / (base[size + "_warm"] - change[size + "_warm"])


def report(path):
    groups = {}
    for line in Path(path).read_text().splitlines():
        if line.startswith("{"):
            row = json.loads(line)
            if max(row["start"], row["end"]) < 8:
                groups.setdefault((row["arm"], row["attempt"]), []).append(row)
    for (arm, attempt), rows in groups.items():
        if len(rows) != 12:
            raise ValueError(f"{arm} attempt {attempt} has {len(rows)} pairs")
        loads = [row[key] for row in rows for key in ["start", "end"]]
        print(arm, attempt, "five-minute load range", min(loads), max(loads))
        for key in rows[0]["base"]:
            before = median(row["base"][key] for row in rows)
            after = median(row["change"][key] for row in rows)
            ratios = []
            if all(row["base"][key] for row in rows):
                ratios = paired(rows, lambda r: r["change"][key] / r["base"][key])
            print(key, before, after, *[round(ratio, 3) for ratio in ratios])
        if arm != "base":
            for size in ["25", "200"]:
                ratios = paired(rows, lambda r: payback(r, size))
                print(size, "requests to amortize", *[round(x, 2) for x in ratios])


if __name__ == "__main__":
    report(sys.argv[1])
