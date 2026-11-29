#!/usr/bin/env bash
# GB-279: bench of saturn_vcprobe. Exit 0 only if every check passes.
set -euo pipefail
cd "$(dirname "$0")"
obj=$(mktemp -d "${SCRATCH:-/tmp}/gb279.XXXXXX")
if ! verilator --binary --timing -Wno-fatal --top-module tb_vcprobe --Mdir "$obj" \
    ../../saturn_vcprobe.sv tb_vcprobe.sv >"$obj/build.txt" 2>&1; then
    grep -m 10 -A 3 '%Error' "$obj/build.txt" >&2
    exit 1
fi
"$obj/Vtb_vcprobe" | grep -v '^- ' | tee "$obj/run.txt"
grep -q '^PASS$' "$obj/run.txt"
