#!/usr/bin/env python3
"""Leaf-size / allocator sweep for the P4 rope spike.

    uv run python spike/rope/run_bench.py [--out spike/rope/results.md] [--quick]

Builds bench.nim once per variant (-d:LeafMax, -d:useMalloc) into a cache dir
outside the repo, runs each case in its own process (clean peak RSS) and writes
a Markdown table. Data files come from bench/.data (bench/run.py makes them).
"""

import argparse
import datetime
import os
import platform
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
DATA = os.path.join(ROOT, "bench", ".data")

VARIANTS = [  # (label, nim flags)
    ("128", ["-d:LeafMax=128"]),
    ("487 (8/page)", ["-d:LeafMax=487"]),
    ("512", ["-d:LeafMax=512"]),
    ("999 (4/page)", ["-d:LeafMax=999"]),
    ("1024", ["-d:LeafMax=1024"]),
    ("2007 (2/page)", ["-d:LeafMax=2007"]),
    ("2048", ["-d:LeafMax=2048"]),
    ("999 + malloc", ["-d:LeafMax=999", "-d:useMalloc"]),
    ("2048 + malloc", ["-d:LeafMax=2048", "-d:useMalloc"]),
]

CASES = [  # (case, file)
    ("load", "100mb.txt"),
    ("edits", "1m_lines.txt"),
    ("typing", "1m_lines.txt"),
    ("random", "1m_lines.txt"),
    ("getline", "1m_lines.txt"),
    ("replace", "1m_lines.txt"),
    ("find", "1m_lines.txt"),
    ("snapshot", "1m_lines.txt"),
    ("history", "1m_lines.txt"),
]


def parse(line):
    head, *kv = line.split()
    return head, dict(x.split("=", 1) for x in kv)


def build(cache, label, flags):
    out = os.path.join(cache, "bench_" + "".join(c if c.isalnum() else "_" for c in label))
    cmd = ["nim", "c", "--hints:off", "-d:release", *flags,
           f"--nimcache:{out}.cache", f"-o:{out}", os.path.join(HERE, "bench.nim")]
    subprocess.run(cmd, check=True, cwd=HERE)
    return out


def us(x):
    return f"{float(x) * 1e6:.1f} µs"


def ms(x):
    return f"{float(x) * 1e3:.1f} ms"


def mb(kb):
    return f"{int(kb) / 1024:.0f} MB"


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--out", default=os.path.join(HERE, "results.md"))
    ap.add_argument("--quick", action="store_true", help="only 487/999/2007")
    args = ap.parse_args()
    for _, f in CASES:
        if not os.path.exists(os.path.join(DATA, f)):
            sys.exit(f"missing {f}: run bench/run.py once to create bench/.data")
    cache = os.environ.get("ROPE_BENCH_CACHE") or tempfile.mkdtemp(prefix="rope-bench-")
    variants = [v for v in VARIANTS if not args.quick or v[0].split()[0] in ("487", "999", "2007")]

    table = []
    for label, flags in variants:
        exe = build(cache, label, flags)
        res = {}
        for case, f in CASES:
            line = subprocess.run([exe, case, os.path.join(DATA, f)], check=True,
                                  capture_output=True, text=True).stdout.strip().splitlines()[-1]
            res[case] = parse(line)[1]
            print(f"[{label}] {line}", flush=True)
        table.append((label, res))

    nimv = subprocess.run(["nim", "--version"], capture_output=True, text=True).stdout.splitlines()[0]
    with open(args.out, "w") as out:
        out.write(f"# Rope spike: leaf-size sweep ({datetime.date.today()})\n\n")
        out.write(f"- {platform.machine()}, {os.cpu_count()} CPUs, {platform.system()} {platform.release()}; {nimv}\n")
        out.write("- `-d:release --mm:orc`, MaxKids 16. Buffer core only (no UI). "
                  "100 MB / 1M-line files from `bench/.data`.\n")
        out.write("- Comparable rows from `bench/results/2026-11-26-phase3.md`: Python Void / Vim.\n\n")
        out.write("| leaf bytes | load 100 MB | RSS 100 MB | 200 edits | +200 undo +200 redo | "
                  "typing/key (p99) | random inserts/s | getline | replace all | find literal | find regex | "
                  "RSS +100k snapshots | RSS +100k undo steps (changesets) |\n")
        out.write("|" + "---|" * 13 + "\n")
        for label, r in table:
            snap = int(r["snapshot"]["rss_after_kb"]) - int(r["snapshot"]["rss_before_kb"])
            hist = int(r["history"]["rss_after_kb"]) - int(r["history"]["rss_before_kb"])
            out.write(
                f"| {label} | {ms(r['load']['time'])} | {mb(r['load']['rss_kb'])} | "
                f"{ms(r['edits']['edit'])} | {ms(r['edits']['all'])} | "
                f"{us(r['typing']['perkey'])} ({us(r['typing']['p99'])}) | "
                f"{float(r['random']['per_s']) / 1e6:.2f} M | {us(r['getline']['per'])} | "
                f"{ms(r['replace']['time'])} | {ms(r['find']['literal'])} | {ms(r['find']['regex'])} | "
                f"+{snap / 1024:.0f} MB | +{hist / 1024:.0f} MB (undo all {ms(r['history']['undo_all'])}) |\n")
        out.write("| *Python Void (P3)* | 262 ms | 321 MB | 8.3 ms | 9.5 ms | 63 µs (key+frame) | | | "
                  "195 ms | 314 ms | 1.25 s | | |\n")
        out.write("| *Vim 9.2* | 92 ms | 139 MB | 0.74 ms | 1.2 ms | | | | 399 ms | 135 ms | 415 ms | | |\n")
    print("wrote", args.out)


if __name__ == "__main__":
    main()
