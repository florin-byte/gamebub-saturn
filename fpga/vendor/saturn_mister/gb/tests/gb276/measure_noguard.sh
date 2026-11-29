#!/bin/bash
# GB-276: the throughput measurement with the refresh guard switched off (REF_HI out of reach), to see
# which part of a difference comes from the guard. A measurement, not a check.
set -eu
BASE="$(cd "$(dirname "$0")" && pwd)"
S="${SCRATCH:-/tmp}/gb276_noguard"
rm -rf "$S"; mkdir -p "$S"
sed 's/localparam int REF_HI = 64;/localparam int REF_HI = 4000;/' "$BASE/../../saturn_sdram.sv" > "$S/candidate.sv"
grep -c 'REF_HI = 4000' "$S/candidate.sv"
verilator --cc --exe --build -j 4 -Wno-fatal --top-module tb_timing --Mdir "$S/after" -CFLAGS "-std=c++17 -O2" \
    "$S/candidate.sv" "$BASE/ODDR.sv" "$BASE/tb_timing.sv" "$BASE/contract.cpp" > "$S/build.out" 2>&1
# the baseline written by the "before" run of measure.sh
cp "${SCRATCH:-/tmp}/gb276_meas/baseline.txt" "$S/"
GB276_MEASURE=1 "$S/after/Vtb_timing" after "$S" > "$S/after.txt" 2>&1 || true
grep -E '^(MEASURE|RESULT|STOP|FAIL)' "$S/after.txt" | cut -c1-220
