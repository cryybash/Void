# Benchmark: python-baseline (2026-11-26)

- Machine: x86_64, 28 CPUs, Linux 7.3.5-arch1-1
- Python: 3.12.16; VIM - Vi IMproved 9.2 (2026 Feb 14, compiled Oct 12 2026 22:01:04)
- Vim runs with `-u NONE -i NONE -n` (no config, no viminfo, no swap file).
- Void edit/search timings run in-process through the headless driver (key handling + buffer work, no terminal output). Vim's are measured with `reltime()` inside `vim -es`.

| Benchmark | Void | Vim | Void ÷ Vim |
|---|---|---|---|
| open + quit, 100-line file (median of 10) | 26.8 ms | 17.8 ms | 1.5× |
| open + quit, 100 MB file (median of 3) | 158.9 ms | 102.0 ms | 1.6× |
| peak RSS, 100 MB file | 318 MB | 139 MB | 2.3× |
| keystroke in insert mode + frame build, 1M lines | 168.9 µs | n/a |  |
| 200 single-char edits (each its own undo step) | 1.33 s | 743.0 µs | 1789.3× |
| 200 edits + 200 undos + 200 redos | 2.87 s | 1.2 ms | 2360.1× |
| replace all `foo`→`bar`, 1M lines | 337.5 ms | 242.9 ms | 1.4× |
| find all `ipsum`, 1M lines | 185.6 ms | 91.2 ms | 2.0× |
