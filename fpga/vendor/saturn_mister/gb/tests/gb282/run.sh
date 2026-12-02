#!/usr/bin/env bash
# Run from any directory; preserve vectors and build diagnostics in scratch.
set -euo pipefail
cd "$(dirname "$0")"
bench=$PWD
obj=$(mktemp -d "${SCRATCH:-/tmp}/gb282.XXXXXX")
export PYTHONDONTWRITEBYTECODE=1
python3 gen_cues.py "$obj/cues"
if ! verilator --cc --exe --build -Wno-fatal --top-module gb_cue_toc \
    --Mdir "$obj/obj" ../../gb_cue_toc.sv "$bench/tb_cue.cpp" \
    >"$obj/build.txt" 2>&1; then
    cat "$obj/build.txt" >&2
    exit 2
fi
printf 'Artifacts: %s\n' "$obj"
"$obj/obj/Vgb_cue_toc" "$obj/cues/vectors.txt"
