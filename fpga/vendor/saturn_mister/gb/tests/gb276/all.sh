#!/bin/bash
# GB-276: the acceptance run followed by the throughput measurement (old / new controller).
BASE="$(cd "$(dirname "$0")" && pwd)"
OUT="${SCRATCH:-/tmp}/gb276_run.txt"
python3 "$BASE/run.py" > "$OUT" 2>&1
echo "run.py rc=$?"
grep -E '^(RESULT|PASS|TIMING|STOP|FAIL|NOTE new DQ pattern.*gap=[12] )' "$OUT" | cut -c1-200
D="$(grep 'Build directory' "$OUT" | cut -d' ' -f3)"
bash "$BASE/measure.sh" "$D"
