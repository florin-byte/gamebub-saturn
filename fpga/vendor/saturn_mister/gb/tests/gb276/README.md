# SDRAM controller: the old and the new schedule, side by side

A Verilator bench for `saturn_sdram.sv`. It runs the controller as it was before the change "a VDP2 write uses
only the halves of its epoch that have a byte enable" (`saturn_sdram_before.sv`, a copy kept here for the
comparison) and the current one with the same traffic, and checks both at the SDRAM pins.

Run it on Linux (Verilator and a C++17 compiler), from the root of the repository:

```
python3 fpga/vendor/saturn_mister/gb/tests/gb276/run.py
```

Everything it builds goes to a new folder under `${SCRATCH:-/tmp}`. It returns 0 only if both controllers run to
the end and the two deliberate mistakes described below are caught.

## What it checks

`tb_timing.sv` wraps the controller (SCSP in bank 3, CL3, 114.583 MHz). `contract.cpp` has the SDRAM model, the
traffic and the checks:

- A 32 MiB x16 SDRAM with CL3, bursts of two for reads, single writes, the byte masks. The data of every generic
  read, and the address, data and byte enables of every write (generic, SCSP, VDP2), against what was asked.
- Who drives DQ in every clock, the FPGA or the memory. Never both. Every change of direction is recorded with the
  distance in clocks and the slots of the two commands; a change with a gap of two clocks or less that the old
  controller never produced stops the run.
- ACT on an open bank, READ / WRITE on a closed one, refresh with a bank open.
- The smallest tRCD, tRP, tRAS, tRC, tDAL and tRFC seen, in clocks. The new controller must not go below the old
  one's minima.
- The longest wait of an SCSP read and the `scsp_overrun` / `sync_late` flags.

The traffic is 256 blocks of 8192 clocks: VDP2 writes with data in the first half, in the second, in both, single
bytes, long runs of write epochs, reads of the other VDP2 bank on and off, generic reads and writes in banks 2 and
3, SCSP reads and writes at changing phases, both settings of `g2_en`, and core clock edges swallowed in pairs. The
VDP2 and SCSP traffic is the same for both controllers (fixed seed).

After the two controllers pass, `run.py` builds two broken copies of the new one and expects the bench to stop on
each: a generic read data command allowed in a half with VDP2 write data, and the slot 5 write taken back to "any
write epoch".

## The measurement

`all.sh` runs the checks and then `measure.sh`, which counts the generic reads per 1000 clocks for each kind of
VDP2 write traffic, old and new controller. `measure_noguard.sh` repeats it with the refresh guard (`REF_HI`) out
of reach, to see what part of a number comes from the guard.

## What it does not cover

- `sync` is held low, so the re-alignment of the slot counter is not exercised.
- It is one module at its pins. The arbiter, the rest of the core, the board and its timing are outside.
- The start of an auto-precharge is derived from the end of the burst or of the write recovery, not observed.
