#!/bin/bash
# GB-276: throughput of the generic port, old and new controller (a measurement, not a check).
# usage: measure.sh <build directory printed by run.py>
set -u
D="$1"
OUT="${SCRATCH:-/tmp}/gb276_meas"
mkdir -p "$OUT"
for v in before after; do
    GB276_MEASURE=1 "$D/$v/Vtb_timing" "$v" "$OUT" > "$OUT/$v.txt" 2>&1
    echo "$v rc=$?"
    grep -E '^(MEASURE|RESULT|STOP|FAIL)' "$OUT/$v.txt" | cut -c1-220
done
