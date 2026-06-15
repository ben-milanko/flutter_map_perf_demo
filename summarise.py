#!/usr/bin/env python3
"""Summarise A/B benchmark results into a baseline-vs-PR before/after table.

Reads one JSON object per line (BENCH_RESULT payloads collected by ab.sh /
run_matrix.sh). When a (label, scenario) pair appears multiple times (the
interleaved A/B rounds), the median of each metric is used.

Usage:
  python3 summarise.py [file ...]      # defaults to ab_*.jsonl
"""
import glob
import json
import statistics
import sys
from collections import defaultdict
from pathlib import Path

PR_LABEL = {"markers": "PR2213", "polylines": "PR2212", "polygons": "PR2211"}
PR_NUM = {"markers": "#2213", "polylines": "#2212", "polygons": "#2211"}
ORDER = ["markers", "polylines", "polygons"]


def load(paths):
    rows = []
    for p in paths:
        for line in Path(p).read_text().splitlines():
            line = line.strip()
            if line:
                rows.append(json.loads(line))
    return rows


def med(rows, key):
    return round(statistics.median(r[key] for r in rows), 3)


def main():
    paths = sys.argv[1:] or sorted(glob.glob("ab_*.jsonl"))
    if not paths:
        print("no result files found (looked for ab_*.jsonl)")
        return
    rows = load(paths)
    groups = defaultdict(list)
    for r in rows:
        groups[(r["label"], r["scenario"])].append(r)

    metrics = [
        ("build_ms_avg", "build avg (ms)"),
        ("build_ms_p50", "build p50 (ms)"),
        ("build_ms_p95", "build p95 (ms)"),
        ("fps", "fps"),
        ("jank_frames", "jank frames"),
        ("raster_ms_avg", "raster avg (ms)"),
    ]

    print(f"# Real-world results (profile mode, macOS)\n")
    print(f"Source: {', '.join(paths)}  "
          f"(median of interleaved A/B rounds)\n")
    for scen in ORDER:
        base = groups.get(("baseline", scen))
        pr = groups.get((PR_LABEL[scen], scen))
        if not base or not pr:
            continue
        title = base[0]["title"]
        rounds = min(len(base), len(pr))
        print(f"## {PR_NUM[scen]} — {title}  (n={rounds} rounds)\n")
        print("| metric | baseline | PR | change |")
        print("|--------|---------:|---:|:------:|")
        for key, name in metrics:
            b, a = med(base, key), med(pr, key)
            if key == "fps":
                chg = f"{a - b:+.1f} fps"
            elif key == "jank_frames":
                chg = f"{int(a - b):+d}"
            elif key == "raster_ms_avg":
                chg = "≈ (unaffected)"
            else:
                if b:
                    p = (b - a) / b * 100.0
                    speedup = b / a if a else float("inf")
                    chg = f"**−{p:.0f}%** ({speedup:.2f}× faster)"
                else:
                    chg = "—"
            print(f"| {name} | {b} | {a} | {chg} |")
        print()


if __name__ == "__main__":
    main()
