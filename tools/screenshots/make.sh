#!/bin/sh
# Rebuild the README screenshots in assets/screenshots/ (CPU only: no
# terminal window, no GPU). Needs nim and uv; Pillow is fetched by uv for
# this run only (it is not a Void dependency).
set -eu
cd "$(dirname "$0")/../.."
work="${TMPDIR:-/tmp}/void-shots-$$"
mkdir -p "$work"
trap 'rm -rf "$work"' EXIT
nim c -d:release --hints:off --warnings:off --mm:orc --path:voidcore/src \
    --nimcache:"$work/cache" --out:"$work/capture" tools/screenshots/capture.nim
"$work/capture" "$work/json"
uv run --no-project --with pillow python -I tools/screenshots/render.py "$work/json" assets/screenshots
