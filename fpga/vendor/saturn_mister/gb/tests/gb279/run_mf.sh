#!/usr/bin/env bash
# GB-279: minuitfranck's VDP1 benches (tb_late, tb_asd, tb_draw) against this tree's VDP1.
# Usage: run_mf.sh <folder with his sim/*.sv>. Prints each bench's RESULT lines; exit 0 only if every run finishes.
set -uo pipefail
SIM=$(cd "$1" && pwd)
cd "$(dirname "$0")/../../.."          # vendor/saturn_mister
SRC="gb169/compat/altera_compat.sv rtl/Saturn/VDP1/VDP1_pkg.sv gb169/patched/rtl/Saturn/VDP1/VDP1.sv"
root=$(mktemp -d "${SCRATCH:-/tmp}/gb279mf.XXXXXX")
fail=0
build() {  # name
    verilator --binary --timing -Wno-fatal -Wno-WIDTH -Wno-CASEINCOMPLETE -Wno-UNOPTFLAT -Wno-lint \
        --top-module tb --Mdir "$root/$1" $SRC "$SIM/$1.sv" > "$root/$1.build.txt" 2>&1 || {
        echo "BUILD FAILED $1"; grep -m 5 -A 3 '%Error' "$root/$1.build.txt"; fail=1; return 1; }
}
run() {    # name args...
    local n=$1; shift
    echo "== $n $*"
    "$root/$n/Vtb" "$@" > "$root/$n.run.txt" 2>&1 || { echo "RUN FAILED"; fail=1; }
    grep -E 'RESULT|FAIL|cut|into a running|starts' "$root/$n.run.txt" | head -12
}
build tb_asd  && { run tb_asd; run tb_asd +asd; } &
build tb_late && { run tb_late; run tb_late +vfix=F +asd; } &
build tb_draw && run tb_draw &
wait
echo "logs in $root"
exit $fail
