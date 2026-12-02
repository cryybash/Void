# README screenshots

`make.sh` rebuilds `assets/screenshots/*.png` from the real Nim front end:

1. `capture.nim` runs Void's `App` with no terminal (config and state in a
   temp dir, so nothing of yours is read or written), opens the sample
   project in `aurora/`, feeds keys, and dumps each frame's cells as JSON.
2. `render.py` draws the cells with JetBrains Mono at 16 × 36 px per cell
   (2560 × 1440), on the CPU with Pillow (fetched by `uv` for the run only).

No terminal window opens and nothing touches the GPU. Scenes (files, themes,
keys) are at the bottom of `capture.nim`.

    tools/screenshots/make.sh
