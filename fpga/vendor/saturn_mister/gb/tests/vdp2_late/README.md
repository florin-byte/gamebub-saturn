# VDP2 late SCYN2/3 writes and generalized NBG0 film handover bench

A standalone Verilator bench for `gb169/patched/rtl/Saturn/VDP2/VDP2.sv`. It instantiates `VDP2` directly (with
`altera_compat.sv`, `VDP2_pkg.sv`, and `VDP2_mem.sv`) and drives registers over the SCU B-bus using Verilator 5's
`--binary --timing` flow (no C++ wrapper).

Run it on Linux with Verilator 5 and Python 3, from anywhere in the repository:

```bash
fpga/vendor/saturn_mister/gb/tests/vdp2_late/run.sh
```

Everything it builds goes to a new folder under `${SCRATCH:-/tmp}`. It exits 0 only if all 20 checks pass.

## Why `VDP2.sv` is preprocessed

Upstream `Saturn_MiSTer` `VDP2.sv` has legacy `// synopsys translate_off ... // synopsys translate_on` blocks, one of
which assigns undeclared signals (`NBG_CDL`, `RBG_CDL`). Synthesis tools ignore those blocks, while Verilator parses
them because it is a simulator. `run.sh` strips `synopsys translate_off` regions into a temporary `VDP2_sim.sv` inside
the build directory so the patched RTL in the repository stays untouched.

## What it checks

1. **Late `SCYN3` / `SCYN2` writes (`T1a`–`T1e`)**:
   - Normal V-blank `SCYN3` write advances `NY[3]` normally.
   - Late `SCYN3` write at `V_CNT=20` with no V-blank write updates `NSY[3]` without resetting `NY[3]` to 0.
   - Intentional mid-frame H-blank split (`SCYN3` written in V-blank and again at `V_CNT=100`) still resets `NY[3]`.
   - `GB_V2LATE_EN=0` restores the original `NY[3]` reset on a late write.
   - Late `SCYN2` (`0x092`) write behaves identically to `SCYN3`.
2. **32,768-color (`CHCN=3`) NBG0 bitmap handover (`T2a`–`T2d`)**:
   - Unused `A1=EEEE` and RBG0-owned `B0/B1=EEEE` do not false-trigger `GB_FILM`.
   - Bank A0 handover (`4444 EEEE` -> `EEEE EEEE`) asserts `GB_FILM`.
   - `FILM_SHOW=1` restores `VCPA0` to `4444 EEEE` (4 `VCP_N0CH` + 4 `VCP_CPU` slots).
   - Restoring `CYCA0=4444 EEEE` clears `GB_FILM`.
3. **Ping-pong double-buffered 16bpp bitmap (`T3a`–`T3c`)**:
   - Normal Bank A ↔ Bank B flips keep `GB_FILM=0`.
   - Flipping back to Bank A while `CYCA` is still `EEEE` (overrun) asserts `GB_FILM=1`.
4. **Co-resident NBG3 (`T4a`–`T4b`)**:
   - Partial handover (`4444 37EE` -> `EEEE 37EE`) asserts `GB_FILM=1`.
   - `FILM_SHOW=1` restores NBG0 slots while preserving `VCP_N3PN`, `VCP_N3CH`, and `VCP_CPU`.
5. **Cell mode (`BMEN=0`, `T5`)**:
   - After a training overrun frame, a subsequent `CYCA0=EEEE EEEE` handover asserts `GB_FILM=1`.
6. **Temporary `N0ON=0` upload overrun vs. H-blank split (`T6a`–`T6c`)**:
   - A game that always starts frames with `N0ON=0` and turns it on at line 40 never asserts `GB_FILM`.
   - An FMV pattern that normally starts with `N0ON=1` and briefly overruns with `N0ON=0` across frame start asserts
     `GB_FILM=1`.
   - `GB_V2LATE_EN=0` disables generalized film handover.

## What it does not cover

- Standalone `VDP2` only: SDRAM, VDP1, SH-2, and the capture/hold frame buffer (`FILM_SHOW` generator) are outside.
- VRAM read ports (`RA0_Q`, `RA1_Q`, `RB0_Q`, `RB1_Q`) return fixed constants, so pixel output colors are not checked.
