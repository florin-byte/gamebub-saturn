#!/usr/bin/env bash
# Standalone Verilator bench of VDP2 late SCYN2/3 writes and generalized NBG0 film handover.
# Exit 0 only if every check passes.
set -euo pipefail
cd "$(dirname "$0")"
SATURN_ROOT="$(cd ../../.. && pwd)"
obj=$(mktemp -d "${SCRATCH:-/tmp}/vdp2_late.XXXXXX")

# Strip legacy `// synopsys translate_off ... // synopsys translate_on` debug blocks from a
# scratch copy of VDP2.sv: upstream VDP2.sv references undeclared NBG_CDL/RBG_CDL inside one
# of them, which synthesis tools ignore but Verilator parses as simulation code.
python3 - "$SATURN_ROOT/gb169/patched/rtl/Saturn/VDP2/VDP2.sv" "$obj/VDP2_sim.sv" <<'PY'
import pathlib, re, sys
src = pathlib.Path(sys.argv[1]).read_text()
cleaned = re.sub(r'//\s*synopsys\s+translate_off.*?//\s*synopsys\s+translate_on', '', src, flags=re.S)
pathlib.Path(sys.argv[2]).write_text(cleaned)
PY

if ! verilator --binary --timing -Wno-fatal -Wno-WIDTH -Wno-CASEINCOMPLETE -Wno-UNOPTFLAT -Wno-lint \
    --top-module tb_vdp2_late --Mdir "$obj/obj" \
    "$SATURN_ROOT/gb169/compat/altera_compat.sv" \
    "$SATURN_ROOT/rtl/Saturn/VDP2/VDP2_pkg.sv" \
    "$SATURN_ROOT/rtl/Saturn/VDP2/VDP2_mem.sv" \
    "$obj/VDP2_sim.sv" \
    tb_vdp2_late.sv >"$obj/build.txt" 2>&1; then
    grep -m 10 -A 3 '%Error' "$obj/build.txt" >&2 || cat "$obj/build.txt" >&2
    exit 1
fi

"$obj/obj/Vtb_vdp2_late" | grep -v '^- ' | tee "$obj/run.txt"
grep -q '^PASS$' "$obj/run.txt"
