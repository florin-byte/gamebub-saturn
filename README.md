# Sega Saturn core for the Game Bub

This is a Sega Saturn core for the [Game Bub](https://github.com/elipsitz/gamebub), loaded from the SD card. It is
the MiSTer core ([Saturn_MiSTer](https://github.com/MiSTer-devel/Saturn_MiSTer), by srg320 and the MiSTer
contributors) ported to Eli's Game Bub framework. It is not an official Game Bub core, I just ported it.

I want to be honest about what this is. It is a port that works, a bit past a proof of concept: the BIOS, CD games
with data and audio tracks, sound, saves and the settings below all work on my console. It is not perfect and it is
not finished. The Saturn is a big machine for this FPGA and the port was hard, so in some games you can still meet
things I have not seen: a graphics glitch, a film that flickers, a game that does not start. I tested it with the
games listed in [What works and what does not](#what-works-and-what-does-not), not with the Saturn library. The
ones I tested all run.

**It runs on rev2 and, from v0.4.0, on rev4.** I only have rev2 consoles, so the rev4 build was tested by Toady M
on his console, not by me. The section [Rev4](#rev4) says what was done and what was measured.

**Which firmware you need depends on the zip:**

- the folder `cores/Retro-Bub.Saturn` of the rev4 zip works with the official Game Bub firmware, 1.0.3 or newer. **Each game has to be one `.bin` for the
  whole disc, with its `.cue` next to it. In the menu you pick the `.bin`; the `.cue` does not show up there, the
  core loads it by itself.** An image with one `.bin` per track has to be joined first, see
  [Preparing your games](#preparing-your-games-official-firmware).
- the rev2 zip needs my firmware, [Retro Bub firmware](https://github.com/florin-byte/retrobub-firmware) v0.6.0 or
  newer, the same as before. For CHD images it has to be v0.7.0 or newer.
- the rev4 zip has a second folder, `retrobub-firmware/cores/Retro-Bub.Saturn`, for rev4 with my firmware, v0.7.0
  or newer. It is the same rev4 core with the `.json` files my firmware needs, so the disc can be a `.cue` with many
  `.bin` files or a `.chd`, as on rev2. I have no rev4: nobody has run it yet.

[The two firmwares](#the-two-firmwares) explains the difference.

If you only want to play, take the zip from the [releases](../../releases), you don't need to build anything.

## New in v0.5.1

**CHD images, with my firmware.** With [Retro Bub firmware](https://github.com/florin-byte/retrobub-firmware)
v0.7.0 a game can be one `.chd` file instead of a `.cue` and its `.bin` files. The core itself is the one of v0.5.0;
what changed is the firmware, and the core's `files.json` now lists `.chd`.

The CHD has to be made with `chdman createcd` and its default settings (the codecs `cdlz`, `cdzl`, `cdfl`). Not read:
Zstandard (`cdzs`) and a CHD that needs a parent. Opening one of those says why. I played Virtua Cop 2, Virtua Fighter
2 and Saturn Bomberman from CHD on my rev2. Decoding a piece of the disc takes about 21 to 23 ms out of the 53 ms the
drive has for it, so films and music play as from `.bin`.

With firmware v0.6.0 the `.chd` files show up in the list but do not start; `.cue`, `.bin` and `.iso` work as before.

CHD is the firmware's work, not the board's, so it is the same on rev4: take the folder
`retrobub-firmware/cores/Retro-Bub.Saturn` of the rev4 zip, which is the rev4 core of v0.5.0 with the `.json` files
for my firmware. With it rev4 also gets Next disc and the clock. I have no rev4, so this is not tested.

The folder `cores/Retro-Bub.Saturn` of the rev4 zip, for the official firmware, is the core of v0.5.0, unchanged: the
official firmware does not read CHD. Until 21 Dec the two rev4 variants were two zips; now they are one zip with the
same files.

The repository also has a new test bench from Jeremy ([#3](../../pull/3)) for the Sakura Wars 2 fix of v0.5.0.

## New in v0.5.0

Two contributions from Jeremy (neutralinsomniac). Thank you, Jeremy!

**A CRT look on rev4** ([#1](../../pull/1)). On rev4 the picture goes through a new filter: scanlines that depend on
the brightness, an RGB or magenta / green mask, nearest or bilinear interpolation, on the LCD and on HDMI. It
replaces the Scaler filter row with five rows: Aspect Ratio, Interpolation, Scanlines, CRT Mask and Mask Type. By
default: 4:3, Bilinear, scanlines 75 %, mask 25 % Magenta / Green; set Scanlines and CRT Mask to Off for a plain
picture. Jeremy tested it on his rev4. rev2 keeps its scaler, nothing changes there.

To stay inside the firmware's limit of 16 settings, the rev4 menu no longer has the six switches of v0.2.0 and
v0.3.0 (Film fix, Late VDP1 requests, Fast VDP1 drawing, VDP1 start wait, Long RAM read, RAM-H cache). They were
all meant to be left on, and they are on.

**Two picture glitches in Sakura Wars 2** ([#2](../../pull/2)), on both boards: the dialog box and the background
that jumped up and down, and a flickering band at the top of the films that play behind the dialog frame. Both
came from the game's work in the vertical blank running late on this core's single memory chip. Jeremy found them
and tested the fix on rev4 with that game. On rev2 there is a new row, Late VDP2 writes (On by default), to turn
the fix off.

New bitstreams for both boards. The rev2 build is not tested on a console yet, and I have not tested the rev4
build myself.

## New in v0.4.1

**The "wrong size" error at the second start is fixed** (official firmware). After the first run the core left an
empty `cartridge.sav` on the card, and at the next start the firmware refused it: "File Cartridge backup wrong
size". Jeremy found it and sent the fix: the core now always saves the memory of the backup cartridge, 1 MB, also
when no backup cartridge is chosen. Thank you, Jeremy!

If you ran v0.4.0 with the official firmware, delete `cores/Retro-Bub.Saturn/cartridge.sav` once, because the empty
file is still on the card. Your saves are in `backup.sav`, leave that one.

With my firmware the error did not appear. What changes there: a `cartridge.sav` of 1 MB appears in the core folder.

I tested the rev2 build on my console. The rev4 build is not tested yet.

## New in v0.4.0

**The core runs on rev4, with the official firmware.** Before the first game, Toady M ran a memory test core for
me on his rev4, cold and after 15 minutes, so I knew the memory reads correctly at the speed the Saturn needs. Then
he tried the core itself: games start and saves work.

**On the official firmware you pick the `.bin`, and the core reads the `.cue` next to it.**
Until now it needed my firmware, because a Saturn disc is a list of
tracks, data and audio, and the official firmware does not know how to read that list from the `.cue` and give it to
the core. So I put an automaton in the core that does it: the official firmware loads the `.cue` next to the `.bin`
you picked, the automaton reads it line by line, finds every track and where it starts, and builds the table of
contents the Saturn asks for. It is a state machine, not a processor, and it needs no new firmware. The price is
that the disc has to be one `.bin` file, because the official firmware can open only one.
[Preparing your games](#preparing-your-games-official-firmware) shows how to get there from any image you have.

What the official firmware does not have, so it is missing on rev4 with it (with my firmware and the
`retrobub-firmware` folder of the rev4 zip they are there):

- Next disc. For a game on more than one disc you start the other disc from the menu, like a new game.
- The Saturn's clock is not set from the console's clock.
- The copy of the save file (`backup.sav.bak`) that my firmware keeps.

**For rev2 nothing changes if you use my firmware.** The rev2 build is the v0.3.0 core plus the new `.cue` reader,
which sleeps when my firmware gives the list of tracks. I tested it with Virtua Fighter Remix and Mega Man X4, not
with the whole list again. If v0.3.0 works for you on rev2, you don't need this one.

Thank you, Toady M!

## New in v0.3.0

**Virtua Cop 2 does not flicker anymore.** The cause was found by [minuitfranck](https://github.com/minuitfranck):
the game changes its picture right at the end of the vertical blank, and on this core its requests got to the video
chip too late, because here the CPU waits for its memory more than on a real Saturn. Now we have fixes at two levels:

- at video level, by minuitfranck: a request that comes a little late is still carried out in the frame it was meant
  for, the video chip draws faster, and the start of a drawing waits a moment for the game's last write. They are
  three new settings, On by default: "Late VDP1 requests", "Fast VDP1 drawing" and "VDP1 start wait".
- at memory level, by me: when the CPU needs a line of its work RAM, the core now reads the whole line with one
  access to the memory chip instead of four, whenever the video does not need the chip. The cache in front of the
  work RAM is twice as big, 64 KB. So the CPU waits less and the game's requests come in time. They are two new
  settings: "Long RAM read", On by default, and "RAM-H cache", 64 KB by default.

With everything on I saw no flicker. I also tried them one by one on the console: minuitfranck's rule for the late
requests takes away most of the flicker, the memory changes take away the rest, and with them the start wait is no
longer needed. Without the rule for the late requests the flicker stays in one heavy scene only, in front of the
jewelry shop.

**That is a lot of technical settings, I know. Please leave them as they are.** They are there so you can go back
to the old behaviour if a game I have not tested has a problem. If you had to change one, please tell me which game.
In a later version I will decide which of them stay.

Thank you, minuitfranck!

## New in v0.2.0

**The films are fixed.** In v0.1.0 the intro film of Baku Baku Animal had a dark band that flickered. The issue was
discovered by [minuitfranck](https://github.com/minuitfranck): the film frames got to the video memory too late. Now we have two fixes:

- one at video level, by minuitfranck: when a film frame is not ready in time, the last good picture stays on the
  screen. It is the new setting "Film fix", On by default.
- one at memory level, by me: while a game was writing a film to the video memory, the CPU had to wait for its own
  memory. Now it waits a lot less, so the frames come in time and the film is smoother too.

In addition minuitfranck added:

- the 4M RAM cartridge has all its memory now (the last megabyte was missing)
- a fix for the CD drive, so no data is lost when the console is busy
- a second controller, on port 2. The left stick works as the D-pad and L2 / R2 as buttons.
- the picture is centered on a TV

Thank you, minuitfranck!

## What works and what does not

Tested on my rev2, with my firmware:

- The BIOS, with its CD player.
- Disc images as `.cue` + `.bin`, a single `.bin`, `.iso`, or `.chd`. One `.bin` per track and `.chd` work only with
  my firmware; on the official firmware the disc has to be one `.bin`. CD audio tracks play.
- Sound.
- The internal backup memory (saves), kept in a file on the card.
- The Saturn's clock is set from the console's clock every time the core starts.
- NTSC and PAL games, each at its own speed.
- Changing the disc from the menu (Next disc).

Tested by Toady M on his rev4, with the official firmware: games start from one `.bin` with its `.cue`, and saves
work. He told me about two games by name, Mega Man X4 and Shining the Holy Ark. I do not have his full list.

Games I tested: Daytona USA, Die Hard Arcade, Dragon Force, Duke Nukem 3D, Saturn Bomberman, Sega Touring Car
Championship, Virtua Cop 2, Virtua Fighter, Croc: Legend of the Gobbos, Earthworm Jim, Baku Baku Animal, Bust-A-Move
3, Alien Trilogy, Doom, Decathlete, Hang-On GP, Marvel Super Heroes, Virtua Fighter Remix, Arcade's Greatest Hits:
The Atari Collection.

Not supported:

- CHD images on the official firmware. Convert them first: `chdman extractcd -i Game.chd -o Game.cue -ob Game.bin`.
- `.ccd` / `.img`, `.mds` / `.mdf` and `.m3u` lists.
- Save states.
- The 3D pad, the mouse, the light gun. There are digital pads: the console (or the first controller) on port 1 and
  a second controller on port 2.
- The game does not pause when you open the menu, it keeps running under it (the same as on MiSTer). Pause the game
  first if it matters.

Known problems:

- **The sound in films skips sometimes.** In the intro film of Mega Man X4 the sound stops for a moment and comes
  back, like a scratched CD, a few times during the film. Toady M heard it on rev4 (also in Shining the Holy Ark)
  and I hear the same on rev2, so it is not about the board or the firmware. The picture stays fine and the game
  itself is not affected. I measured the disc side on my console: the data comes from the card in time, so the
  cause is somewhere else in the core. I do not know it yet.
- **The game shows its intro and then the Saturn's CD player comes up** (official firmware). You picked the `.bin`
  of one track. Join the tracks into one `.bin`, see
  [Preparing your games](#preparing-your-games-official-firmware).
- On rev4 with the official firmware: no Next disc, the clock is not set, and I have not tested an `.iso` or a
  `.bin` without a `.cue`.
- On rev4 the core uses all 135 block RAMs of the FPGA. It fits, but there is no room left.
- The RAM cartridges (1M and 4M) are in the menu and their map is fixed, but I have not tested a game that needs
  one with this build.
- I have not tested the second pad, and I have not tested the dock and HDMI with this core.
- On MiSTer two SDRAM modules are recommended for this core. Here it uses one chip (the rev4 has two, but they share
  the same wires, so the second one does not help), so the work RAM, both video
  memories, the sound memory, the CD buffer and the BIOS share it, each with its own time slot. That works in the
  games I tried, but it is the first place I would look if a game misbehaves.

If a game does not work, please tell me which one and what happens. That is how the list above gets shorter.

## Install

Take the zip for your console. The two zips are not the same: the bitstream is built for the board and the small
`.json` files are written for the firmware.

On rev4, with the official firmware (1.0.3 or newer):

1. Copy the folder from the zip to the SD card as `cores/Retro-Bub.Saturn/` (`core.json`, `files.json`,
   `settings.json` and `saturn-gamebub_rev4.bit`).
2. Put a Saturn BIOS in the same folder, named `bios.bin` (512 KB). It is not included.
3. Put your games on the card, for example in `roms/saturn/`, each one as a `.bin` and a `.cue` with the same name
   in the same folder. See [Preparing your games](#preparing-your-games-official-firmware).
4. Start the core and pick the `.bin`. The `.cue` next to it is loaded by itself.

On rev2 or rev4, with my firmware:

1. Install [Retro Bub firmware](https://github.com/florin-byte/retrobub-firmware) v0.6.0 or newer (v0.7.0 for the
   rev4 and for CHD).
2. Copy the folder from the zip (on rev4: `retrobub-firmware/cores/Retro-Bub.Saturn`) to the SD card as `cores/Retro-Bub.Saturn/` (`core.json`, `files.json`,
   `settings.json` and `saturn-gamebub_rev2.bit` or `saturn-gamebub_rev4.bit`).
3. Put a Saturn BIOS in the same folder, named `bios.bin` (512 KB). It is not included.
4. Put your disc images anywhere on the card, for example in `roms/saturn/`, each game in its own folder with its
   `.cue` and `.bin` files, or as one `.chd`. Start the core and pick the `.cue` (or the `.chd`, or the `.bin` /
   `.iso` if there is no `.cue`).

You can also start the core without a disc, to get to the BIOS.

The saves are in `cores/Retro-Bub.Saturn/backup.sav`. It is the console's internal memory, so it is one file for all
the games, like on a real Saturn. My firmware keeps the previous version next to it as `backup.sav.bak`.

## Preparing your games (official firmware)

With the official firmware a game has to be two files with the same name, in the same folder:

```
Game.bin    the whole disc in one file
Game.cue    the list of tracks
```

It is the standard format, nothing of mine.

Most images you find have one `.bin` per track (`Game (Track 1).bin`, `Game (Track 2).bin`, ...). They have to be
joined into one. You can do it with `chdman`, which comes with MAME, in two steps. Run them in the game's folder and
write the result to a new folder, so the original `.cue` is not overwritten:

```
chdman createcd -i "Game.cue" -o "Game.chd"
chdman extractcd -i "Game.chd" -o "out/Game.cue" -ob "out/Game.bin"
```

Copy `out/Game.cue` and `out/Game.bin` to the card. The `.chd` was only a step in between, you can delete it.

If your image is already a `.chd`, the second command alone is enough. If it already is one `.bin` and one `.cue`,
you don't have to do anything.

I checked this with Mega Man X4: three track files in, one `.bin` and a `.cue` with three tracks out, and that is
the image I tested the core with.

What the core's `.cue` reader accepts:

- one `FILE` line. A `.cue` with more than one `.bin` is refused, and the game does not start.
- tracks with 2352-byte sectors: `MODE1/2352`, `MODE2/2352` and `AUDIO`. This is what the commands above write.
- `INDEX 00` and `INDEX 01` lines. `PREGAP` and `POSTGAP` lines are refused.
- up to 99 tracks, and a `.cue` file of up to 16 KB.

With my firmware none of this is needed: it reads any `.cue`, with one `.bin` or many.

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

- Next disc: mounts the next disc image from the same folder, in name order, for games on more than one disc. Only
  with my firmware; the rev4 zip does not have this row.
- Region: Auto (from the disc) / Japan / Asia NTSC / North America / Brazil / Korea / Asia PAL / Europe.
- Cartridge: None / DRAM 1M / DRAM 4M / DRAM 6M DEV / Backup. Backup is the save cartridge, kept in
  `cartridge.sav`. Not tested, see above.
- Fast: MiSTer's fast timing (no wait states in the bus controllers). Off by default. In the games I tried I saw no
  difference.
- Video timing: Auto PAL / NTSC, or Force 60 Hz for a PAL game.
- Blur VDP1 mesh: blends the checkerboard "mesh" that games use for transparency.
- Interlace: one field: for games in interlaced modes, shows one field instead of weaving the two.
- Pad layout B (shoulders): see Buttons.
- Scaler filter: Sharp Bilinear / Bilinear / Integer. rev2 only.
- Aspect Ratio (4:3 / 4:3 Integer / Integer), Interpolation (Nearest / Bilinear), Scanlines (Off / 50% / 75% /
  100%), CRT Mask (Off / 25% / 50% / 75%), Mask Type (RGB Stripes / Magenta/Green): the CRT filter, rev4 only.
- Film fix: On / Off. On (the default) keeps the last good picture when a film frame is not ready in time. Off shows
  every frame as it is.
- Late VDP1 requests, Fast VDP1 drawing, VDP1 start wait: On / Off, On by default. minuitfranck's three changes
  for Virtua Cop 2, see [New in v0.3.0](#new-in-v030). Leave them on.
- Long RAM read: On / Off, On by default. The CPU's work RAM is read a whole cache line at a time. Off is the
  behaviour of v0.2.0. Leave it on.
- RAM-H cache: 64 KB / 32 KB, 64 KB by default. 32 KB is the size of v0.2.0. Leave it at 64 KB.
- Late VDP2 writes: On / Off, On by default. The fix for Sakura Wars 2, see [New in v0.5.0](#new-in-v050).
- Film fix and the five rows after it are in the rev2 menu only; on rev4 they are always on.
- Reset.

## The two firmwares

The official firmware gives a core a file: it copies it to the core at start, or it lets the core read pieces of one
file while the game runs. A Saturn disc is more than one file. A `.cue` describes tracks, data and audio, in one or
many `.bin` files, with gaps between them, and the console asks for it by position on the disc, not by position in a
file.

In my firmware the disc is the firmware's job (`firmware/handheld/src/core/disc.rs`, `files_disc.rs`):

- It reads the `.cue`, opens the `.bin` files (or decompresses a `.chd`) and gives the core one disc, sector by
  sector, whatever the files look like. An `.iso` with 2048-byte sectors gets the sync, header and error correction bytes a real disc has.
- It gives the core the table of contents (tracks, where each starts, which are audio) with a new request,
  `DISC_GET_TOC`.
- It changes the disc while the game runs (Next disc).
- It sets the Saturn's clock and keeps a copy of the save file.

The core asks for these with `"disc": true` and `"rtc"` in its `.json` files and with that request, and the official
firmware knows none of them.

In v0.3.0 I wrote here that putting this in the FPGA was not an option, because the Saturn already fills the chip.
For the whole list that is still true, but for the table of contents I was wrong. Jeremy's PlayStation core reads
the `.cue` with a small processor inside the FPGA, and that does not fit next to the Saturn (it needs 5 block RAMs).
A `.cue` is simple text though, so a state machine is enough: `fpga/vendor/saturn_mister/gb/gb_cue_toc.sv`, about
350 LUTs and no block RAM. The official firmware already knows how to load a second file that has the same name as
the game with another extension, and that is how the `.cue` gets to the core. What stays out is the part a state
machine cannot do: opening many `.bin` files. That is why the disc has to be one `.bin`.

The sets of `.json` files are in `metadata/` (rev2, my firmware), `metadata/rev4-retrobub/` (rev4, my firmware) and
`metadata/stock-firmware/` (rev4, the official one).
If both the firmware and the `.cue` reader have a table of contents, the firmware's one is used.

## Rev4

I do not have a rev4. The build exists because Toady M offered to test, and we did it step by step.

What is different on rev4, and what I changed:

- The SDRAM chip is the same type (W9825G6KH-6), but there are two on one bus. The core uses one and the framework
  keeps the other off. The check in `saturn_checks.tcl` now accepts 38 SDRAM pins (rev2) or 40 (rev4).
- The SDRAM pins are on another side of the FPGA, so the region that keeps the SDRAM controller next to its pins
  is now one file per board: `saturn_pblock_rev2.xdc` and `saturn_pblock_rev4.xdc`.
- The pins that talk to the console's processor (SPI) are on another side too. In the first rev4 build that block
  was spread over the whole chip and its timing failed by 0.278 ns. It got its own region in
  `saturn_pblock_rev4.xdc`, and then timing closed.
- The menu layer of the rev4 screen is bigger and takes 3 more block RAMs, so the core is at 134.5 of 135 (135
  before the CRT filter of v0.5.0 replaced the scaler).
- `SaturnCore.scala` accepts rev2 and rev4.

What was measured on Toady M's console, with a memory test core at the Saturn's SDRAM speed (114.6 MHz): the memory
reads correctly when the SDRAM clock is 3.01 to 8.44 ns late, the same cold and after 15 minutes. The core uses 210
degrees, 5.09 ns, which leaves 2.08 ns below and 3.35 ns above. On rev2 the window is 3.45 to 8.49 ns. The SRAM the
core uses for the VDP1 frame buffers passed the same test.

What was tested on his console with the core itself: see
[What works and what does not](#what-works-and-what-does-not).

What nobody has checked yet on rev4: the dock and HDMI, the RAM cartridges, the second pad, and my firmware with
this core.

If the screen stays black on a rev4, build with `DIAG=1` (a parameter of `saturn_gb_top.sv`): it adds counters and a
4 KB status window at host address `0x400` that tell what the core is doing. The phase of the SDRAM clock can be
moved while the core runs (the fine phase shift of the MMCM, `ps_en` / `ps_incdec` in `saturn_gb_top.sv`).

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

For rev4 use `--target gamebub_rev4` and the folder `dist/vivado/saturn-gamebub_rev4/`.

With `set_param general.maxThreads 8` before it, a build takes about 45 minutes. The results of the released builds:

| | setup slack | hold slack | block RAMs |
| --- | --- | --- | --- |
| rev2 | +0.031 ns | +0.017 ns | 132 of 135 |
| rev4 | +0.009 ns | +0.024 ns | 134.5 of 135 |

The margin is small, so a different Vivado version may need another try.

`fpga/vendor/saturn_mister/rtl/` is Saturn_MiSTer at commit `964714a`, unchanged. My changes to it are copies in
`fpga/vendor/saturn_mister/gb169/patched/` (listed in `inventory.json` there), and the Game Bub side (the SDRAM
schedule, the memory arbiter, the CD drive that talks to the firmware, video, the top) is in
`fpga/vendor/saturn_mister/gb/`. `gb169/NOTES.md` has the details of the Vivado port. Three test benches are in the repo, under
`fpga/vendor/saturn_mister/gb/tests/`: `gb276/` (the SDRAM schedule at the pins, old against new, with the long
read) and `gb279/` (the memory arbiter and the SDRAM controller with a CPU on the work RAM port; `run_mf.sh`
there runs minuitfranck's VDP1 benches if you have them) and `gb282/` (the `.cue` reader against a reference
written from the rules of my firmware: 261 sheets it must read and 13 it must refuse). The others are not here yet.

The firmware in this repo is the same as in [retrobub-firmware](https://github.com/florin-byte/retrobub-firmware)
v0.6.0.

## Thanks

To srg320 and the MiSTer contributors for the Saturn core, to Eli Lipsitz for the Game Bub and its framework, to
Toady M for testing on his rev4, to
[minuitfranck](https://github.com/minuitfranck) for finding the film issue and the cause of the Virtua Cop 2 flicker, and for his changes listed in [New in v0.3.0](#new-in-v030) and [New in v0.2.0](#new-in-v020), to Jorge Cwik for the FX68K, and to everybody listed in [THIRD-PARTY.md](THIRD-PARTY.md).

No games and no BIOS are included.
