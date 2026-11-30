#!/usr/bin/env python3
"""Build outside the source tree; stop on the first unmutated RTL defect."""
from pathlib import Path
import os
import subprocess
import tempfile


def main():
    base = Path(__file__).resolve().parent
    stage = Path(tempfile.mkdtemp(prefix="gb276-", dir=os.environ.get("SCRATCH", "/tmp")))
    print(f"Build directory: {stage}", flush=True)
    original = (base.parent.parent / "saturn_sdram.sv").read_text()
    mutated = original.replace(
        "wire g_rd_c  = sl_0 & (cst == C_RW) & g_rdy & ~wr_h",
        "wire g_rd_c  = sl_0 & (cst == C_RW) & g_rdy\n`ifndef GB276_MUT_READ\n & ~wr_h\n`endif\n")
    mutated = mutated.replace("3'd5: if (wr_h) begin", """3'd5: if (
`ifdef GB276_MUT_SLOT5
vdp_wr
`else
wr_h
`endif
) begin""")
    # GB-279: a long read allowed in an epoch with VDP2 access
    mutated = mutated.replace("wire g_lgo   = c_long & vdp_idle;",
        "wire g_lgo   = c_long\n`ifndef GB279_MUT_LONG\n & vdp_idle\n`endif\n;")
    mutated = mutated.replace("wire g_lr_c  = (cst == C_RL) & ~sl[0] & ~sl_0 & vdp_idle;",
        "wire g_lr_c  = (cst == C_RL) & ~sl[0] & ~sl_0\n`ifndef GB279_MUT_LONG\n & vdp_idle\n`endif\n;")
    assert mutated != original and "GB276_MUT_SLOT5" in mutated and mutated.count("GB279_MUT_LONG") == 2
    (stage / "candidate.sv").write_text(mutated)
    variants = [("before", base / "saturn_sdram_before.sv", "GB276_BEFORE"),
                ("after", stage / "candidate.sv", None),
                ("mut_read", stage / "candidate.sv", "GB276_MUT_READ"),
                ("mut_slot5", stage / "candidate.sv", "GB276_MUT_SLOT5"),
                ("mut_long", stage / "candidate.sv", "GB279_MUT_LONG")]
    for name, rtl, define in variants:
        cmd = ["verilator", "--cc", "--exe", "--build", "-j", "4", "-Wno-fatal",
               "--top-module", "tb_timing", "--Mdir", str(stage / name),
               "-CFLAGS", "-std=c++17 -O2", str(rtl),
               str(base / "ODDR.sv"), str(base / "tb_timing.sv"),
               str(base / "contract.cpp")]
        if define:
            cmd.append("+define+" + define)
        result = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        (stage / (name + "-build.out")).write_text(result.stdout)
        if result.returncode:
            print(result.stdout[-5000:])
            return 2
        result = subprocess.run([str(stage / name / "Vtb_timing"), name, str(stage)],
                                stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        (stage / (name + "-run.out")).write_text(result.stdout)
        print(result.stdout, end="", flush=True)
        if name in ("before", "after") and result.returncode:
            print("STOP: unmutated controller/checker failure; remaining work stopped per brief.")
            return 1
        if name.startswith("mut_") and result.returncode == 0:
            print("FAIL: mutation escaped detection")
            return 1
    print("PASS: before / after ran to the end, the three mutations were caught.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
