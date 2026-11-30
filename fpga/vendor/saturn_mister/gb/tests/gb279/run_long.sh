#!/usr/bin/env bash
# GB-279: the arbiter and the SDRAM controller with a CPU on the RAM-H port, long reads off and on, the VDP2 idle,
# reading in every epoch, and changing. Exit 0 only if every run prints PASS.
set -uo pipefail
cd "$(dirname "$0")"
obj=$(mktemp -d "${SCRATCH:-/tmp}/gb279long.XXXXXX")
if ! verilator --binary --timing -Wno-fatal -Wno-WIDTH -Wno-CASEINCOMPLETE -Wno-UNOPTFLAT -Wno-lint \
    --top-module tb_long --Mdir "$obj" ../gb276/ODDR.sv ../../saturn_sdram.sv ../../saturn_mem_arbiter.sv tb_long.sv \
    > "$obj/build.txt" 2>&1; then
    grep -m 10 -A 3 '%Error' "$obj/build.txt" >&2
    exit 1
fi
fail=0
for vdp in 0 2 1; do for long in 0 1; do
    "$obj/Vtb_long" +long=$long +vdp=$vdp +n="${N:-20000}" 2>&1 | grep -v '^- ' > "$obj/run_${vdp}_${long}.txt"
    grep -E '^(RESULT|HIST|FAIL|MODEL)' "$obj/run_${vdp}_${long}.txt" | head -14
    grep -q '^PASS$' "$obj/run_${vdp}_${long}.txt" || { echo "NOT PASSED: vdp=$vdp long=$long"; fail=1; }
done; done
exit $fail
