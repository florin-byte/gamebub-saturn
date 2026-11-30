#!/bin/bash
# GB-279: words read through the generic port per 1000 clocks, long reads never (0) and always (1).
# A measurement, not a check. usage: measure_long.sh <build directory printed by run.py>
set -u
D="$1"
OUT="${SCRATCH:-/tmp}/gb279_meas"
mkdir -p "$OUT"
cp "$D/baseline.txt" "$OUT/" 2>/dev/null
for m in 0 1; do
    GB276_MEASURE=1 GB279_LONG=$m "$D/after/Vtb_timing" after "$OUT" > "$OUT/long$m.txt" 2>&1
    echo "long=$m rc=$?"
    grep -E '^(MEASURE|RESULT|LONG|STOP|FAIL)' "$OUT/long$m.txt" | cut -c1-220
done
