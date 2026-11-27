# Rope spike: leaf-size sweep (2026-11-26)

- x86_64, 28 CPUs, Linux 7.3.6-arch1-1; Nim Compiler Version 2.2.14 [Linux: amd64]
- `-d:release --mm:orc`, MaxKids 16. Buffer core only (no UI). 100 MB / 1M-line files from `bench/.data`.
- Comparable rows from `bench/results/2026-11-26-phase3.md`: Python Void / Vim.

| leaf bytes | load 100 MB | RSS 100 MB | 200 edits | +200 undo +200 redo | typing/key (p99) | random inserts/s | getline | replace all | find literal | find regex | RSS +100k snapshots | RSS +100k undo steps (changesets) |
|---|---|---|---|---|---|---|---|---|---|---|---|---|
| 128 | 98.0 ms | 209 MB | 0.1 ms | 0.1 ms | 12.3 µs (20.6 µs) | 0.60 M | 0.7 µs | 182.8 ms | 73.2 ms | 309.2 ms | +116 MB | +58 MB (undo all 112.8 ms) |
| 487 (8/page) | 78.3 ms | 135 MB | 0.2 ms | 0.2 ms | 16.6 µs (21.6 µs) | 0.50 M | 0.7 µs | 152.1 ms | 55.7 ms | 250.4 ms | +147 MB | +74 MB (undo all 136.0 ms) |
| 512 | 83.6 ms | 144 MB | 0.2 ms | 0.2 ms | 16.7 µs (18.6 µs) | 0.50 M | 0.7 µs | 151.7 ms | 60.5 ms | 248.6 ms | +153 MB | +78 MB (undo all 137.9 ms) |
| 999 (4/page) | 77.4 ms | 120 MB | 0.3 ms | 0.3 ms | 21.5 µs (25.9 µs) | 0.51 M | 0.8 µs | 139.1 ms | 46.4 ms | 230.2 ms | +200 MB | +83 MB (undo all 162.2 ms) |
| 1024 | 135.4 ms | 151 MB | 0.5 ms | 0.5 ms | 35.2 µs (40.4 µs) | 0.37 M | 1.1 µs | 136.9 ms | 57.8 ms | 242.8 ms | +232 MB | +96 MB (undo all 174.3 ms) |
| 2007 (2/page) | 77.8 ms | 114 MB | 0.4 ms | 0.4 ms | 36.1 µs (44.3 µs) | 0.39 M | 1.1 µs | 136.9 ms | 47.0 ms | 227.2 ms | +327 MB | +111 MB (undo all 228.4 ms) |
| 2048 | 85.9 ms | 212 MB | 0.5 ms | 0.5 ms | 37.0 µs (45.7 µs) | 0.38 M | 1.1 µs | 142.1 ms | 58.2 ms | 239.0 ms | +477 MB | +157 MB (undo all 239.2 ms) |
| 999 + malloc | 87.7 ms | 121 MB | 0.3 ms | 0.3 ms | 28.3 µs (36.2 µs) | 0.44 M | 0.8 µs | 134.7 ms | 49.7 ms | 227.3 ms | +210 MB | +85 MB (undo all 176.4 ms) |
| 2048 + malloc | 96.5 ms | 112 MB | 0.5 ms | 0.5 ms | 37.6 µs (58.2 µs) | 0.36 M | 1.2 µs | 125.7 ms | 57.7 ms | 229.7 ms | +329 MB | +90 MB (undo all 453.9 ms) |
| *Python Void (P3)* | 262 ms | 321 MB | 8.3 ms | 9.5 ms | 63 µs (key+frame) | | | 195 ms | 314 ms | 1.25 s | | |
| *Vim 9.2* | 92 ms | 139 MB | 0.74 ms | 1.2 ms | | | | 399 ms | 135 ms | 415 ms | | |
