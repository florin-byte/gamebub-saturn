# Sega Saturn core for the Game Bub

This is a Sega Saturn core for the [Game Bub](https://github.com/elipsitz/gamebub), loaded from the SD card. It is
the MiSTer core ([Saturn_MiSTer](https://github.com/MiSTer-devel/Saturn_MiSTer), by srg320 and the MiSTer
contributors) ported to Eli's Game Bub framework. It is not an official Game Bub core, I just ported it.

I want to be honest about what this is. It is a port that works, a bit past a proof of concept: the BIOS, CD games
with data and audio tracks, sound, saves and the settings below all work on my console. It is not perfect and it is
not finished. The Saturn is a big machine for this FPGA and the port was hard, so in some games you can still meet
things I have not seen: a graphics glitch, a film that flickers, a game that does not start. I tested it with a few
games, not with the Saturn library. The ones I tested all run.

**It runs on rev2. There is no rev4 build**, because I only have rev2 consoles and I cannot promise something I
have never seen running. It should be possible, and the section [Rev4](#rev4) says what somebody with a rev4 has to
do.

**It needs my firmware**, [Retro Bub firmware](https://github.com/florin-byte/retrobub-firmware) v0.6.0 or newer.
It does not work with the stock firmware; [Why my firmware](#why-my-firmware) explains the reason.

If you only want to play, take the zip from the [releases](../../releases), you don't need to build anything.

## New in v0.2.0

- **Films play smoother and without the dark band.** The cause was in my SDRAM schedule: while a game streamed a
  film into the VDP2 video memory, the CPU could not reach its own memory and the film frames came late. A VDP2
  write now takes only the half of its time slot that it needs and the CPU gets the other half. Seen on the console
  in the intro film of Baku Baku Animal and in the Capcom logo of Marvel Super Heroes.
- From minuitfranck's work on this core:
  - the RAM cartridge map, so the last megabyte of the 4M cartridge is real memory;
  - a queue of eight words between the CD drive and the CD block, so a late transfer does not lose one;
  - a second pad on port 2, the left stick as the D-pad, L2 / R2 as buttons;
  - the picture centered in the 352 x 240 raster;
  - "Film fix", which keeps the last good picture when a film frame is not ready in time. With the SDRAM change it
    has little left to do, but it stays on: in the Capcom logo it still removes a small tremor.

Thank you, minuitfranck.

## What works and what does not

Tested on my rev2. v0.1.0 with Virtua Fighter Remix, Baku Baku Animal and Alien Trilogy; v0.2.0 with Virtua Fighter
Remix, Baku Baku Animal, Marvel Super Heroes (the Japanese disc) and Virtua Cop 2:

- The BIOS, with its CD player.
- Disc images as `.cue` + `.bin` (one `.bin` for the whole disc or one per track), a single `.bin`, or `.iso`.
  CD audio tracks play.
- Sound.
- The internal backup memory (saves), kept in a file on the card.
- The Saturn's clock is set from the console's clock every time the core starts.
- NTSC and PAL games, each at its own speed.
- Changing the disc from the menu (Next disc).

Not supported:

- **CHD images.** Convert them first: `chdman extractcd -i Game.chd -o Game.cue`. I tried to read them directly, but
  the console does not have the free memory the decompression needs. Maybe later, done differently.
- `.ccd` / `.img`, `.mds` / `.mdf` and `.m3u` lists.
- Save states.
- The 3D pad, the mouse, the light gun. There are digital pads: the console (or the first controller) on port 1 and
  a second controller on port 2.
- The game does not pause when you open the menu, it keeps running under it (the same as on MiSTer). Pause the game
  first if it matters.

Known problems:

- Virtua Cop 2: the picture flickers while you aim at the enemies. It did the same in v0.1.0. I don't know the cause
  yet; it is not the one of the films.
- The RAM cartridges (1M and 4M) are in the menu and their map is fixed, but I have not tested a game that needs
  one with this build.
- I have not tested the second pad, and I have not tested the dock and HDMI with this core.
- On MiSTer two SDRAM modules are recommended for this core. The rev2 has one chip, so here the work RAM, both video
  memories, the sound memory, the CD buffer and the BIOS share it, each with its own time slot. That works in the
  games I tried, but it is the first place I would look if a game misbehaves.

If a game does not work, please tell me which one and what happens. That is how the list above gets shorter.

## Install

1. Install [Retro Bub firmware](https://github.com/florin-byte/retrobub-firmware) v0.6.0 or newer.
2. Copy the folder from the zip to the SD card as `cores/Retro-Bub.Saturn/` (`core.json`, `files.json`,
   `settings.json` and `saturn-gamebub_rev2.bit`).
3. Put a Saturn BIOS in the same folder, named `bios.bin` (512 KB). It is not included.
4. Put your disc images anywhere on the card, for example in `roms/saturn/`, each game in its own folder with its
   `.cue` and `.bin` files. Start the core and pick the `.cue` (or the `.bin` / `.iso` if there is no `.cue`).

You can also start the core without a disc, to get to the BIOS.

The saves are in `cores/Retro-Bub.Saturn/backup.sav`. It is the console's internal memory, so it is one file for all
the games, like on a real Saturn. The firmware keeps the previous version next to it as `backup.sav.bak`.

## Buttons

| Saturn | Game Bub |
| --- | --- |
| D-pad, Start | D-pad, Start |
| A, B, C | Y, B, A |
| X, Y, Z | L, X, R |
| L, R | Select + L, Select + R |

With "Pad layout B (shoulders)" on, L and R are the Saturn's shoulder buttons and Select + L / Select + R are X and
Z. Use it for games that need the shoulders more than X and Z.

## Settings

- Next disc: mounts the next disc image from the same folder, in name order, for games on more than one disc.
- Region: Auto (from the disc) / Japan / Asia NTSC / North America / Brazil / Korea / Asia PAL / Europe.
- Cartridge: None / DRAM 1M / DRAM 4M / DRAM 6M DEV / Backup. Backup is the save cartridge, kept in
  `cartridge.sav`. Not tested, see above.
- Fast: MiSTer's fast timing (no wait states in the bus controllers). Off by default. In the games I tried I saw no
  difference.
- Video timing: Auto PAL / NTSC, or Force 60 Hz for a PAL game.
- Blur VDP1 mesh: blends the checkerboard "mesh" that games use for transparency.
- Interlace: one field: for games in interlaced modes, shows one field instead of weaving the two.
- Pad layout B (shoulders): see Buttons.
- Scaler filter: Sharp Bilinear / Bilinear / Integer.
- Film fix: On / Off. On (the default) keeps the last good picture when a film frame is not ready in time. Off shows
  every frame as it is.
- Reset.

## Why my firmware

The stock firmware gives a core a file: it copies it to the core at start, or it lets the core read pieces of one
file while the game runs. A Saturn disc is more than one file. A `.cue` describes tracks, data and audio, in one or
many `.bin` files, with gaps between them, and the console asks for it by position on the disc, not by position in a
file.

So in my firmware the disc is the firmware's job (`firmware/handheld/src/core/disc.rs`, `files_disc.rs`):

- It reads the `.cue`, opens the `.bin` files and gives the core one disc, sector by sector, whatever the files look
  like. An `.iso` with 2048-byte sectors gets the sync, header and error correction bytes a real disc has.
- It gives the core the table of contents (tracks, where each starts, which are audio) with a new request,
  `DISC_GET_TOC`.
- It changes the disc while the game runs (Next disc).

The core asks for these with `"disc": true` in `files.json` and with that request, and the stock firmware knows
neither. Putting all of it in the FPGA instead was not an option here: the Saturn already fills the chip (124 of
135 block RAMs, 86% of the LUTs).

## Rev4

There is no rev4 bitstream, and this is not a formality. Bringing the core up on rev2 took many rounds on the real
console, and I do not have a rev4 to do the same. What I can give is the list of what has to change and how to
check it. If you try it, I am glad to help.

What I know:

- The FPGA is the same and the rev4 has the SRAM the core uses for the VDP1 frame buffers.
- The SDRAM chip is the same type (W9825G6KH-6). The rev4 has two on one bus; the core needs one and the framework
  keeps the other off.
- Jeremy's PlayStation core runs the SDRAM at 101.6 MHz on rev4. This core runs it at 114.6 MHz.

What has to change:

1. `fpga/src/main/scala/net/gamebub/core/saturnshell/SaturnCore.scala` stops the build for any board but rev2
   (`require(boardRev == 2, ...)`).
2. `fpga/vendor/saturn_mister/gb/saturn.xdc` checks that there are exactly 38 SDRAM pins; the rev4 has 40 (two chip
   selects, two clock enables).
3. The same file keeps the SDRAM controller in a region next to the rev2 pins (`pb_saturn_sdram`). On rev4 the
   SDRAM pins are on another side of the chip, so the region has to move there.
4. Timing has to close again. On rev2 it does with 0.138 ns to spare, with the options in [Build](#build).

What has to be checked on the console:

- The phase of the SDRAM clock (`sdramPhaseDegrees = 210` in `SaturnCore.scala`). On rev2 the window in which the
  memory reads correctly was measured, 3.45 to 8.49 ns, and 210 degrees (5.09 ns) is inside it. The traces of the
  rev4 board are different and so is its window. The phase can be moved while the core runs (the fine phase shift of
  the MMCM, `ps_en` / `ps_incdec` in `saturn_gb_top.sv`), which is how to look for it.
- Then the BIOS, a game with CD audio, and the picture on the rev4 screen in the 320 and 352 pixel modes.

For that work, build with `DIAG=1` (a parameter of `saturn_gb_top.sv`): it adds counters and a 4 KB status window
at host address `0x400` that tell what the core is doing when the screen stays black.

## Build

You need Vivado (I use 2025.2), Python and a JDK for the Chisel part.

```
python scripts/rev2/make_vivado_bundle.py --core-class net.gamebub.core.saturnshell.SaturnCore --name saturn --target gamebub_rev2
```

writes the generated sources and constraints to `dist/vivado/saturn-gamebub_rev2/`. My builds add two files to that
folder, `impl_directive.txt` with the one word `Explore` and an empty `post_route_physopt.txt` (the optimization
after routing), and run the direct flow:

```
vivado -mode batch -source scripts/rev2/vivado_direct_build.tcl -tclargs dist/vivado/saturn-gamebub_rev2 out saturn
```

With `set_param general.maxThreads 8` before it, a build takes about 45 minutes. The result of the released build:
setup slack +0.138 ns, hold slack +0.020 ns, 124 of 135 block RAMs. The margin is small, so a different Vivado
version may need another try.

`fpga/vendor/saturn_mister/rtl/` is Saturn_MiSTer at commit `964714a`, unchanged. My changes to it are copies in
`fpga/vendor/saturn_mister/gb169/patched/` (listed in `inventory.json` there), and the Game Bub side (the SDRAM
schedule, the memory arbiter, the CD drive that talks to the firmware, video, the top) is in
`fpga/vendor/saturn_mister/gb/`. `gb169/NOTES.md` has the details of the Vivado port. One test bench is in the repo,
`fpga/vendor/saturn_mister/gb/tests/gb276/` (the SDRAM schedule, old against new); the others are not here yet.

The firmware in this repo is the same as in [retrobub-firmware](https://github.com/florin-byte/retrobub-firmware)
v0.6.0.

## Thanks

To srg320 and the MiSTer contributors for the Saturn core, to Eli Lipsitz for the Game Bub and its framework, to
minuitfranck for the changes listed in [New in v0.2.0](#new-in-v020), to Jorge Cwik for the FX68K, and to everybody listed in [THIRD-PARTY.md](THIRD-PARTY.md).

No games and no BIOS are included.
