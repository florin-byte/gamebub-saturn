# Saturn OOC feasibility preparation (GB-169)

This is an area measurement shell, not a functional GameBub port. Run Vivado on
Windows with `vivado -mode batch -source synth_saturn.tcl` from this directory,
or pass the script's absolute path from another directory. No timing constraints,
PLL, SDRAM/DDR controller, MiSTer platform, or GameBub platform is included.
The script resolves sources relative to itself and writes reports/checkpoint to
`out/`: `util.rpt`, `util_hier.rpt`, `ram.rpt`, and `synth.dcp`.
It uses `xc7a100tcsg324-1`, out-of-context mode, rebuilt hierarchy, and four threads.
No Vivado run was performed in WSL. Resource fit is not established by these files.

## Source selection and configuration

- Upstream Saturn: `964714a`; reference 3DO: `29bc1d3`. Both clones are read-only
  inputs to this preparation and have not been changed.
- `files.f` contains 61 sources, all SystemVerilog, with 11 packages first.
  It follows the FX68K, SH7604, SH7034 and Saturn QIP dependency lists, deduplicated.
  The active generated `rtl/SH_mem.sv` and `rtl/SH7604_mem.sv` wrappers are used;
  alternative copies below `rtl/SH/` are not compiled alongside them.
- `LIGHT_SATURN=1` matches the normal single-SDRAM `Saturn.qsf` and its VDP2
  TVMD mask. `SYNTHESIS=1` is explicitly supplied. `STV_BUILD`,
  `MISTER_DUAL_SDRAM`, `SATURN_FULL_FB`, `DEBUG`, and `SIM` are not defined.
  Original `translate_off` simulation branches must stay excluded by synthesis.
- `Saturn.RAMH_SLOW=1` matches single-SDRAM `emu`. The normal Saturn SMPC firmware
  implementation and SH1 CD processor are retained. ST-V, its ADSP/RAX path, and
  the unused SMPC HLE source are omitted.
- Normal startup controls are fixed: `EN=1`, `FAST=0`, `BLUR_MESH=0`,
  `SCRN_EN=8'hff`, `SND_EN=3'b111`, and all `DBG_*` inputs zero.
  Cartridge mode is a runtime input (normal Saturn cartridges); PAL, RTC, clocks,
  clock enables, resets, CD and controller inputs remain external.
- The only VHDL helper needed by the selected graph was `spram`, used by the
  framebuffer. It is replaced by SV. The other entities in `bram.vhd`, `mlab.vhd`,
  and the platform's `CEGen.vhd` are not reachable and are not read. There is no
  SV/VHDL boundary, no private VHDL vendor library, and no VHDL port default to
  rely on in this build.

## Memory replacements

`compat/altera_compat.sv` implements the two primitives used by the selected
normal-Saturn graph; names and defparam parameters remain source-compatible.
The 3DO inferable replacements were used as a reference for RAM styles and ports;
the file here is specific to Saturn's configurations.

| Replacement | Inference and behavior | Geometry |
| --- | --- | --- |
| `altsyncram`, SINGLE_PORT/ROM | Synchronous read on clock0; single write port, write-first within each enabled byte; ROM has no write | Original `width_a` and `numwords_a` (or full address depth) |
| `altsyncram`, DUAL_PORT | A writes on clock0; B reads on CLOCK0 or CLOCK1 according to `address_reg_b`; byte writes retained | Original width/depth; all active instances have equal A/B widths |
| `altsyncram`, BIDIR_DUAL_PORT | Two clocked read/write ports, with independent byte masks and write-first reads | Original 1024 x 16 palette RAM, two byte enables on each port |
| `altdpram` | Clocked byte-enabled write, asynchronous read, distributed RAM | Original width, depth and mask count, including SH registers/cache tags, SMPC, VDP FIFOs and SCSP small RAMs |
| `compat/spram.sv` | Native SV wrapper around SINGLE_PORT; exact parameter order and port defaults of the used VHDL entity | Full original framebuffer arrays, no truncation |

`altsyncram` arrays have `ram_style="block"`; `altdpram` has
`ram_style="distributed"`, corresponding to the source M10K/MLAB intent.
The exact Xilinx primitive count and any failure to infer BRAM must be checked in
Vivado's RAM report. These attributes are requests, not proof of mapping.

No memory width, depth, byte enable or read/write port has been reduced. The
source's clock-enable bypass settings are honored; normal enables are also
supported. Input/output clears and address stalls are tied inactive in the
selected instances. Unregistered Altera outputs still follow a registered read
address: the replacement implements that latency with synchronous RAM reads.
Cross-port same-address read/write behavior remains unspecified where the source
requests DONT_CARE. No extra registered-output mode or mixed-width configuration
is approximated: such parameter settings produce an elaboration error. The unused
A read output in DUAL_PORT and B output in SINGLE_PORT/ROM are constants, not extra
memory ports. No selected caller consumes them.

`spram.enable` is bypassed exactly as in the original VHDL implementation;
`cs` gates writes and selects all-ones on the output. Native SV defaults cover
omitted inputs in the original framebuffer instantiations.

The source graph needs no `scfifo`, `dcfifo`, or LPM primitive replacement.
Those platform instances are outside the selected core graph.

## Initialized memories

The actual normal-Saturn CD image is `rtl/cdb105m.mif`, selected by the Saturn
SH1 instance; it is not `rtl/Saturn/CD/sh7034.mif`.

- `init/smpc.hex`: all 2048 x 10-bit words from
  `rtl/Saturn/SMPC/smpc.mif`.
- `init/cdb105m.hex`: all 16384 x 32-bit words from `rtl/cdb105m.mif`.

The compatibility primitive maps these original parameter strings to the hex
files. Any other nonempty initialization filename is rejected, rather than
silently zero-filling a ROM. Arrays with power_up_uninitialized=FALSE are initially
zero before applying their image; TRUE arrays are not explicitly initialized.
`tests/check_sources.py` compares every converted word against the original MIF.
Vivado runs in `out/`, where the TCL copies `init/`, plus the unchanged FX68K
`microrom.mem` and `nanorom.mem` files for the original `$readmemb` calls.

## On-chip framebuffer and external boundary

Two original `vdp1_fb_352x256x16` instances are included, exactly as in normal
`emu`: each consists of two byte lanes at depths 65536, 16384 and 8192, totaling
352 x 256 x 16 bits per framebuffer. Both framebuffers together contain 2,883,584
bits. No full-framebuffer define is enabled.

Address reordering, external selection (coordinate >=352), internal write masks
and internal/external read muxes match `emu`. The shell exposes separate external
FB0/FB1 request ports rather than including `emu`'s request arbitration and memory
controllers. `FB_EXT_RDY` is supplied by the external environment. Each external
address is the reordered 17-bit word address used by `emu`; the port name supplies
the framebuffer index (the original shared 18-bit request address adds that index
as its high bit). This preserves both on-chip memories and all external data
inputs without implementing a memory controller.

| Top port group | Address | Write / read data | Other signals | Contents / original destination |
| --- | --- | --- | --- | --- |
| `MEM_*`, `ROM_CS_N`, `SRAM_CS_N`, `RAML_CS_N`, `RAMH_CS_N` | `MEM_A[24:0]`, 25 bits | `MEM_DO[31:0]` / `MEM_DI[31:0]`, 32 each | 4 active-low byte masks, RD_N, WAIT_N, four selects, RAMH_BURST, RAMH_RFS | BIOS ROM, backup SRAM, low/high work RAM; DDR in the single-SDRAM platform |
| `VDP1_VRAM_*` | `[18:1]`, 18-bit word address | D/Q: 16 each | WE:2, RD, BLEN:9, RDY | VDP1 texture/command VRAM; DDR |
| `FB0_EXT_*` | A `[17:1]`, 17-bit reordered word address | D/Q: 16 each | WE:2, RD; shared `FB_EXT_RDY` | Off-chip remainder of framebuffer 0, coordinates 352..511; DDR |
| `FB1_EXT_*` | A `[17:1]`, 17-bit reordered word address | D/Q: 16 each | WE:2, RD; shared `FB_EXT_RDY` | Off-chip remainder of framebuffer 1, coordinates 352..511; DDR |
| `VDP2_RA*` | RA0_A `[18:1]`:18, RA1_A `[16:1]`:16 | RA_D:64 / RA0_Q:32 + RA1_Q:32 | RA_WE:8, RA_RD | VDP2 VRAM bank A; SDRAM1 |
| `VDP2_RB*` | RB0_A `[18:1]`:18, RB1_A `[16:1]`:16 | RB_D:64 / RB0_Q:32 + RB1_Q:32 | RB_WE:8, RB_RD | VDP2 VRAM bank B; SDRAM1 |
| `SCSP_RAM_*` | A `[18:1]`, 18-bit word address | D/Q:16 each | WE:2, RD, CS, RFS, RDY | SCSP sample/work RAM; SDRAM1 |
| `CD_RAM_*` | A `[18:1]`, 18-bit word address | D/Q:16 each | WE:2, RD, CS, RDY | CD buffer RAM; DDR. SH1's initialized 64 KiB local memory stays on chip |
| `CART_MEM_*` | A `[25:1]`, 25-bit word address | D/Q:16 each | WE:2, RD, RDY | Saturn cartridge ROM/RAM; DDR |

These are logical core interfaces, not physical SDRAM pins. The memory capacity
behind each interface is external and is not added to the FPGA resource count.
Platform-only DDR clients (HPS CD upload buffer, BIOS download, backup save/load)
are omitted together with their excluded platform modules. CD_RAM is the Saturn
CD processor buffer interface, distinct from the omitted HPS CD upload buffer.

## Local verification and Vivado risks

`tests/check_sources.py` checks unique module names, package-before-import order,
all 120 Saturn port connections, both framebuffer instances, and exact ROM words.
The four acceptance commands check file presence and vendor-library independence.
See `GB-169.report.md` for the command results and full-core lint status.

Memory behavior test (run from this directory):

```
verilator --binary --timing --top-module compat_tb -Wno-fatal --Mdir /tmp/gb169-compat-obj compat/altera_compat.sv tests/compat_tb.sv
/tmp/gb169-compat-obj/Vcompat_tb
```

The test covers independent TDP writes, write-first reads, byte preservation,
asynchronous LUTRAM, falling-edge CLOCK1 read and the initialized SMPC ROM.
It does not establish Vivado synthesis equivalence or BRAM inference.

Earlier rounds stopped at unpacked wire-array declaration initializers. Round 3
replaces these constructs in local patched copies; see the current status below. The first local lint also caught compatibility vector-net default
syntax; compatibility inputs now use SV variable defaults, verified by the memory
test. The final lint command/result is recorded in the report.

There is no installed Yosys, GHDL or tclsh. Neither the TCL flow in a real Vivado
interpreter nor the complete core was elaborated successfully locally. The script
rejects unresolved black boxes before reporting area. If synthesis fails or leaves
memories in registers, do not interpret the resulting partial utilization as a
fit result. Even a successful OOC fit excludes platform overhead and timing.

## Round 2: explicit SystemVerilog input variables

The supplied Vivado log contains exactly 21 ERROR lines: 19 Synth 8-6735
messages for altsyncram input ports (clock0 through rden_a), followed by
Synth 8-12188 (source read failure) and Common 17-69 (synthesis failure).
All 19 port diagnostics have the same cause: input logic leaves the port kind
implicit; with default_nettype none Vivado requires an explicit kind.
Every input in compat/altera_compat.sv now uses input var logic. This also
covers the remaining altsyncram ports and altdpram, which the parser had not
reached before stopping. compat/spram.sv uses the same explicit declarations.
Default values, port widths, memory geometry, procedural logic and nettype
directives are unchanged. Explicit variables retain the SV input defaults
without reverting to vector net defaults rejected by the local Verilator.

No ERROR line identifies an upstream source. No patched source or manifest
change is needed for these 21 diagnostics. The pre-existing upstream array
initializer lint failures remain a separate local limitation; they have not
been rewritten speculatively. The script retains Claude's verilog_define and
out/init copy corrections. A new Vivado run is required to confirm the fix
and discover any diagnostics hidden by the original early parser failure.
Round 2 command results and all 21 diagnostic mappings are in GB-169.report.md.
The pre-edit files and restoration commands are in backup/round2-before/.

## Round 3: local upstream syntax patches (blocked)

All 61 manifest sources were scanned for procedural assignments to untyped output
ports, wire-array declaration initializers, unique cases without defaults, source
language and mixed-language boundaries. Twelve local copies under patched/ retain
the upstream rtl/ paths. files.f substitutes these copies in the same positions;
there are still 61 sources. Neither clone was modified.

| Patched source | Exact changes |
| --- | --- |
| `patched/rtl/SH/core/SH_core.sv` | `output reg`: `DBG_BREAK` |
| `patched/rtl/SH/SH7604/DMAC.sv` | per-element continuous assignments: `CH_EN`, `CH_AVAIL` |
| `patched/rtl/SH/SH7604/WDT.sv` | `output reg`: `OVF` |
| `patched/rtl/SH/SH7034/DMAC.sv` | per-element continuous assignments: `CH_EN`, `CH_AVAIL` |
| `patched/rtl/SH/SH7034/RAM.sv` | `output reg`: `DBG_CD_STATE`, `DBG_CD_FLAGS`, `DBG_CD_STATUS`, `DBG_CDD_RX_STAT`, `DBG_CDD_COMM0`, `DBG_CDD_COMM1`, `DBG_CDD_COMM11`, `DBG_7B0` |
| `patched/rtl/Saturn/SCU/DSP.sv` | per-element continuous assignments: `DATA_TRANS_CS` |
| `patched/rtl/Saturn/SCU/SCU.sv` | `output reg`: `DBG_WAIT_CNT`, `DBG_BBUS_WAIT_CNT`, `DBG_CBUS_WAIT_CNT` |
| `patched/rtl/Saturn/VDP1/VDP1.sv` | `output reg`: `IRQ_N`, `VOUTO`, `FRAMES_DBG`, `START_DRAW_CNT`, `DBG_CMD_ADDR16`, `DBG_CMD_ADDR_LAST`, `DBG_CMD_CNT`, `DBG_CMD_WAIT_CNT`, `DBG_CMD_ADDR_ERR` |
| `patched/rtl/Saturn/VDP2/VDP2.sv` | `output reg`: `FBDO`, `FST_PRI0_DBG`, `FST_PRI1_DBG`, `FST_PRI2_DBG`, `FST_PRI3_DBG`, `FST_PRI4_DBG`, `FST_PRI5_DBG`, `VRAM_WRITE_PEND_CNT`; per-element continuous assignments: `WPSX`, `WPEX`, `LWE`, `WxSY`, `WxEY`, `NxW_EN`, `RxW_EN` |
| `patched/rtl/Saturn/SCSP/SCSP.sv` | `output reg`: `DO`, `SCDO`, `ATTACK_DBG`, `DECAY1_DBG`, `DECAY2_DBG`, `RELEASE_DBG`, `KON_DBG`, `INPUTS_DBG`, `X_DBG`, `Y_DBG`, `B_DBG`, `MUL_DBG` |
| `patched/rtl/Saturn/CD/YGR019.sv` | `output reg`: `CD_SL`, `CD_SR`, `DBG_HEADER`, `ABUS_READ_CNT_DBG`, `ABUS_WAIT_CNT_DBG`, `DBG_CDD_CNT` |
| `patched/rtl/Saturn/CART.sv` | `output reg`: `MEM_A`, `MEM_DO`, `MEM_WE`, `MEM_RD` |

The reg keywords only declare existing procedural drivers; dimensions, signedness,
assignment bodies, conditions and resets are unchanged. Debug-only declarations
are corrected too, without enabling DEBUG. The twelve unpacked wire arrays keep
their original element count, width, index order and expressions. Each initializer
element becomes an assign to the corresponding index starting at zero. Function
argument commas are preserved. No RAM/ROM array, memory geometry or interface
was changed. compat/, the top and Claude's TCL corrections remain untouched.

SH7604 WDT changes only OVF to output reg. TM_EN, OVF_SET, SBY_TME, REG_SEL,
IBUS_REQ_OLD and OPEN_BUS already exist upstream; no duplicate declarations or
logic changes were introduced for cascading diagnostics.

The unique-case scan found default-less cases only in FX68K. Several are exhaustive
bit decodes; aluGetOp already starts with aluOp='X, and the CCR override process
assigns flags before its case. The ccrTable one-hot case relies on the upstream
unique contract. No case was converted, no default was invented, and no behavioral
change was made. Vivado mapping of the latter remains a review point. All manifest
entries are read with read_verilog -sv; no VHDL boundary remains.

Full-core Verilator lint ran twice, both exit 1. The previous twelve array parser
errors are gone, but linking now stops at patched/rtl/Saturn/SCU/DSP.sv:31:
DecInst_t in the ANSI output list is not in scope until the later body import.
The likely next syntax correction is SCUDSP_PKG::DecInst_t for DBG_DECI, retaining
the same type. It was NOT applied: the attempted edit used an incorrect relative
path from synth/, failed before writing, and the following shell command reran
lint unchanged. Per the brief's second-failure rule, implementation stopped.
No successful full lint, Vivado elaboration or synthesis is claimed.

Current diagnostics: out/round3-lint.txt and out/round3-lint-final.txt. Each has
14 TIMESCALEMOD warnings and two errors (missing DecInst_t interface/type, then
Verilator internal Unlinked interface). Source closure/ROM checks pass.
The pre-edit snapshot and restoration commands are in backup/round3-before/.
patched/inventory.json records every applied declaration/array change.

- (Claude, 19.11) `patched/rtl/SH/SH7604/WDT.sv`: two `// synopsys translate_onn` typos fixed to `translate_on`; Vivado otherwise skipped lines 66-128 including declarations (Quartus ignores the typo).
- (Claude, 19.11) `patched` DSP.sv, VDP1.sv, SCSP.sv: package import added to the module header (`module X import PKG::*;`) because port lists use package types; Vivado does not resolve them from an import inside the body.
- (Claude, 19.11) `patched/rtl/Saturn/Saturn.sv`: removed the second, empty `.IVECF_N()` connection on instance MSH (original line 385); Vivado rejects duplicate port connections (Synth 8-344). No behaviour change.
- (Claude, 19.11) `patched/rtl/Saturn/SCSP/SCSP.sv` (Operation 6): the blocking `LEVEL = LevelAddTL(...)` moved from before the async-reset `if` into the non-reset branch where LEVEL is used; Vivado cannot infer the async reset otherwise (Synth 8-91). No behaviour change.
- (Claude, 19.11) `compat/altera_compat.sv`: altsyncram/altdpram write ports rewritten to Vivado's byte-write template (one always block per port, loop over lanes). Per-lane always blocks failed RAM inference (Synth 8-2914/8-5743). Same-port read-during-write is now read-first (area-only build).
- (Claude, 20.11) `patched/rtl/Saturn/SCU/RAM.sv`: `DSP_DATA_RAM` (4 x 64x32 SCU DSP data RAMs) implemented as distributed RAM with async read, as the original SIM model; the Altera version reads on ~CLK, which made the half-period critical paths. Equivalent if ADDR only changes after the rising edge (CT/DATA_TRANS registers) — to be confirmed. DSP_PRG_RAM and SCU_CBUS_CACHE unchanged.

## GB-184: dedicated SH-2 exception-vector adder (2026-11-20)

`patched/rtl/SH/core/SH_core.sv` moves `vec` to module scope and computes
`VEC_ADDR = REG_B + {22'd0, vec, 2'b00}`. Only VECT microstates select this
address for MA.ADDR and MA.RES; their ALU immediate is now zero. No register,
clock enable, stall condition or exception-vector selection priority changes.
The reset state-3 MA.RES bypass is preserved. TRAPA still uses ZIMM8.

The acceptance lint passes with two existing SIDEEFFECT warnings (Adder/Shifter).
The focused test uses the actual Decode microcode and original Adder model:

```sh
verilator --binary --timing --top-module gb184_vec_tb -Wno-fatal -Wno-WIDTH -Wno-PINMISSING -Wno-CASEINCOMPLETE -Wno-UNUSED --Mdir /tmp/gb184-vec-obj ../Saturn_MiSTer/rtl/SH/core/SH_pkg.sv ../Saturn_MiSTer/rtl/SH/core/SH_regfile.sv patched/rtl/SH/core/SH_core.sv tests/gb184_vec_tb.sv
/tmp/gb184-vec-obj/Vgb184_vec_tb
```

The test isolates EX with controlled REG_B/vector values. It checks all three
VECT microstates, all 256 vectors and eight bases including wraparound, comparing
VEC_ADDR and clocked MA.ADDR/MA.RES against the old ALU result. It does not test
interrupt sequencing, full-core equivalence, Vivado synthesis or timing.
Pre-edit snapshots are in tests/gb184_SH_core.before.sv and
tests/gb184_NOTES.before.md; see tests/gb184_MANIFEST.md for restoration.

GB-184 STOPPED under the second-failure rule. Test attempt 1 failed C++
compilation: Verilator 5.032 mishandled force on PIPE.EX.DI. Attempt 2
compiled after a direct EX assignment, but simulation aborted at time 4,
kind=0, vector=0, base=1 (VECT arithmetic mismatch). Cause unresolved.
The test has NOT passed; simulation equivalence is not established.
No third attempt or RTL follow-up was made.

## GB-185 partial whole-platform shell (20 November 2026, stopped at lint)

This is incomplete and must not be used for feasibility measurements yet.
Original rtl/ and patched/rtl/SH/core/SH_core.sv were not edited.
The task's updated baseline keeps the existing distributed DSP_DATA_RAM;
A-prime/B-prime variants are not requested.

Added saturn_gb_machine.sv, derived from saturn_synth_top.sv: removes both
on-chip VDP1 framebuffer instances, exports both complete buffers, retains the
FB_MODE3 address permutation, and makes the former fixed option inputs host
writable. saturn_gb_shell.sv adds CD/control registers, digital pad input,
clock enables, and a host-readable snapshot of all 622 outgoing boundary bits.
Control offsets 0x00..0x1c select eight 32-bit words; 0x100 onward reads the
output snapshot in 32-bit slices. Reset release is control[0] bits 28 and 29.

saturn_memory_mocks.sv captures the complete 449-bit SDRAM request boundary
and serializes it over 16 slots to registered pins. This differs from semantic
per-client command scheduling in section D3: it models register/pin load only.
Separate response registers sample physical DQ for all clients. The SRAM mock
alternates complete FB0/FB1 accesses over two cycles per word. Neither mock
implements valid memory contents or the real SRAM turnaround protocol.
The final input-sample register and XDC additions have not been elaborated again.
IOB placement, actual retained logic and timing have not been checked in Vivado.

SaturnShellCore and SaturnShell live in net.gamebub.core.saturnshell.
The Scala source manifest maps the original ../Saturn_MiSTer/rtl prefix to
../rtl and stages sources under unique numbered basenames: Chisel otherwise
silently overwrites SH7034/SH7604/SCU files sharing basenames (RAM.sv etc.).
This staging correction compiled but A/B still need regeneration after it.
No core/release list was changed. build_core.py adds only for this exact core:
LIGHT_SATURN, initialization images, FX68K images and saturn_shell.xdc.
The XDC borrows 3DO I/O budgets but adds no sys/ram timing exceptions; its
hierarchical queries and the -1 speed grade inherited from build_core.py
remain unverified. The SRAM mock uses clk_sys, not the final 114.58 MHz design.

Scala compile and preliminary A/B generation passed. Full raw Verilator lint
failed on synthesis-excluded VDP2 debug symbols. tests/lint_shell.py strips
synopsys translate_off blocks in temporary copies and disables the vendor
BLKANDNBLK/BLKLOOPINIT diagnostics; its second lint attempt failed because
saturn_gb_shell.host_rdata is a wire assigned procedurally. Work stopped per
the brief's second-failure rule, without fixing that declaration. No successful
full RTL lint or complete Vivado build is claimed. See GB-185.report.md in the
worktree root for the exact commands, limitations and handoff.

## GB-185 round 2 (2026-11-20)

Fixed procedural host_rdata declaration and explicit snapshot/request padding.
Scala compile and regenerated A/B pass with numbered staging. Full graph lint
passes with no warnings in shell/machine/mocks; 804 vendor warnings remain.
Lint explicitly excludes all synopsys translate_off blocks in temporary copies
and disables vendor BLKANDNBLK/BLKLOOPINIT diagnostics.
New tests/check_shell_manifest.py failed twice: firtool banner/trailing newline
on 000_altera_compat.sv, then source-byte mismatch on 001_spram.sv after wrapper
handling. Work stopped under the brief's second-failure rule. Complete manifest
integrity is NOT verified. No Vivado build or feasibility result is claimed.
See GB-185.report.md. Original RTL and GB-184 SH_core were not edited.
