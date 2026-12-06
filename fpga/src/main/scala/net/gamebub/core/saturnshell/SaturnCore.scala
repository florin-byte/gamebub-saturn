package net.gamebub.core.saturnshell

import chisel3._
import chisel3.util._
import net.gamebub.framework.Core
import net.gamebub.framework.interface._
import platform.handheld.HandheldTop
import xilinx.{MMCM, BUFG, BUFGCE, XpmCdcHandshake}
import lib.audio.AudioRateAdapter
import lib.video.Crt

/** Saturn integration for GameBub rev2 and rev4. */
class SaturnCore extends Module with Core {
  // GB-192 routed STA at 245 deg: sdram_dq setup -0.303 ns, hold +1.488 ns.
  // 210 deg (5.09 ns) balances both (~+0.55/+0.64 ns) and lies inside the
  // board-measured window 0x085..0x147 x 25.97 ps (3.45..8.49 ns).
  private val sdramPhaseDegrees = 210.0
  private val vco = 1031250000.0
  private val period = 1.0 / 59.83
  private val displayDivider = (vco / ClocksV0.getClockDisplayHz(period)._1).floor.toInt
  private val boardRev = HandheldTop.argRevision.toInt
  private val useCrtFilter = boardRev == 4
  val io = IO(new Bundle {
    val clocks = new ClocksV0(57291667, (vco / displayDivider).toInt, 206250000)
    val video = new VideoV0(352, 240, 6, 6, 6, period, framePeriodSlow = Some(1.0 / 49.92))
    val videoScaler = if (!useCrtFilter) Some(new VideoScalerV0(for {
      pal <- Seq(false, true); h <- Seq(224, 240); w <- Seq(320, 352)
    // rev2 (Retro Bub r2.10): saturn_video.sv centers the picture in the 352x240 raster (a TV shows the
    // whole raster), so each mode's window is the middle of it.
    } yield VideoScalerV0.Mode((352 - w) / 2, (240 - h) / 2, w, h,
      if (pal) (if (w == 320) 1.105 else 1.037) else (if (w == 320) 64.0/70 else 6.0/7)))) else None
    val videoFilter = if (useCrtFilter) Some(new VideoFilterScalerV0(6, 6, 6, SaturnVideoFilter.Latency)) else None
    val audio = new AudioV0()
    val host = new HostV0()
    val input = new InputExtendedV0(numSlots = 2)
    val sdram = new SdramV0()
    val sram = new SramV0()
  })
  // GB-283: rev4 has the same SDRAM chip type (two on one bus: the platform holds the second off) and the SRAM.
  // Its phase window, measured on one rev4 board with the MemTest core (Toady M, 2026-12-01, cold and
  // after 15 minutes, the same): steps 0x074..0x145 x 25.97 ps (3.01..8.44 ns) for chip 0, so 210 degrees
  // (5.09 ns) is inside it there too.
  require(boardRev == 2 || boardRev == 4, "Saturn integration supports rev2 and rev4 only")
  HandheldTop.overlayFullDepth = false
  val pll = Module(new MMCM(50000000, 1, 20.625, Seq(
    MMCM.ClockOut(18), MMCM.ClockOut(9), MMCM.ClockOut(9, phase = sdramPhaseDegrees),
    MMCM.ClockOut(displayDivider), MMCM.ClockOut(5)),
    fineShiftOutput = Some(2)))   // GB-234: the SDRAM clock phase is adjustable at run time
  pll.io.clockIn := io.clocks.clockIn50M
  pll.io.powerDown := false.B
  val systemBuffer = Module(new BUFG)
  systemBuffer.io.I := pll.io.clockOuts(0)
  io.clocks.clockOutSystem := systemBuffer.io.O
  io.clocks.clockOutDisplay := pll.io.clockOuts(3)
  val spiBuffer = Module(new BUFG)
  spiBuffer.io.I := pll.io.clockOuts(4)
  io.clocks.clockOutSpi := spiBuffer.io.O
  io.clocks.locked := pll.io.locked

  val shell = Module(new SaturnTop(io.video.videoWidth, io.video.videoHeight))
  shell.io.clk_sdram := BUFG(pll.io.clockOuts(2))
  pll.phaseShift.get.clock := clock
  pll.phaseShift.get.enable := shell.io.ps_en
  pll.phaseShift.get.increment := shell.io.ps_incdec
  shell.io.ps_done := pll.phaseShift.get.done
  shell.io.clk_sys := clock
  shell.io.clk_core := BUFGCE(clock, shell.io.core_ce)
  shell.io.clk_ram := BUFG(pll.io.clockOuts(1))
  shell.io.reset := reset.asBool
  shell.io.diag_pll_locked := pll.io.locked
  // gamebub-rev2 (2026-11-27): two pads through the official extended input (Eli Lipsitz's
  // InputExtendedV0): slot 0 is the Saturn's port 1 (the handheld, or the first controller),
  // slot 1 its port 2. A slot's left stick also works as the D-pad, and its second shoulder
  // pair (L2 / R2, as buttons or as triggers pulled half way) goes out beside the buttons.
  private def padButtons(slot: InputExtendedV0.Slot): UInt = {
    val b = slot.buttons
    val up = b.up || slot.analog.leftY < (-64).S
    val down = b.down || slot.analog.leftY > 64.S
    val left = b.left || slot.analog.leftX < (-64).S
    val right = b.right || slot.analog.leftX > 64.S
    Cat(b.select, b.r1, b.l1, b.start, b.y, b.x, b.b, b.a, right, left, down, up)
  }
  private def padShoulders2(slot: InputExtendedV0.Slot): UInt =
    Cat(slot.buttons.r2 || slot.analog.rightTrigger >= 128.U, slot.buttons.l2 || slot.analog.leftTrigger >= 128.U)
  shell.io.buttons := padButtons(io.input.slots(0))
  shell.io.buttons_lr2 := padShoulders2(io.input.slots(0))
  shell.io.buttons2 := padButtons(io.input.slots(1))
  shell.io.buttons2_lr2 := padShoulders2(io.input.slots(1))
  shell.io.pad2_on := io.input.slots(1).active
  shell.io.host_address := io.host.mem.address
  shell.io.host_wdata := io.host.mem.dataWrite
  shell.io.host_enable := io.host.mem.enable
  shell.io.host_write := io.host.mem.write
  io.host.mem.done := shell.io.host_done
  io.host.mem.dataRead := shell.io.host_rdata
  shell.io.host_cmd_request := io.host.commandHost.request
  io.host.commandHost.busy := shell.io.host_cmd_busy
  io.host.commandHost.done := shell.io.host_cmd_done
  io.host.commandHost.error := shell.io.host_cmd_error
  io.host.commandCore.request := shell.io.core_cmd_request
  shell.io.core_cmd_done := io.host.commandCore.done
  shell.io.core_cmd_error := io.host.commandCore.error

  io.sdram.clock := shell.io.sdram_clk.asClock
  io.sdram.address := shell.io.sdram_a
  io.sdram.bank := shell.io.sdram_ba
  io.sdram.dataOut := shell.io.sdram_dq_out
  io.sdram.dataDir := shell.io.sdram_dq_oe
  shell.io.sdram_dq_in := io.sdram.dataIn
  io.sdram.dqm := shell.io.sdram_dqm
  io.sdram.cke := shell.io.sdram_cke.asUInt
  io.sdram.cs := shell.io.sdram_cs_n.asUInt
  io.sdram.ras := shell.io.sdram_ras_n
  io.sdram.cas := shell.io.sdram_cas_n
  io.sdram.we := shell.io.sdram_we_n
  io.sram.address := shell.io.sram_a
  io.sram.dataOut := shell.io.sram_dq_out
  io.sram.dataDir := shell.io.sram_dq_dir
  shell.io.sram_dq_in := io.sram.dataIn
  io.sram.writeMaskN := shell.io.sram_mask_n
  io.sram.ceN := shell.io.sram_ce_n
  io.sram.oeN := shell.io.sram_oe_n
  io.sram.weN := shell.io.sram_we_n

  io.videoScaler.foreach { vs =>
    vs.mode := shell.io.video_mode
    vs.filter := shell.io.video_filter
  }
  io.videoFilter.foreach { vf =>
    // Latch the completed frame's resolution mode on vblank rising edge.
    val shownMode = RegInit(0.U(3.W))
    when (shell.io.video_vblank && !RegNext(shell.io.video_vblank, false.B)) {
      shownMode := shell.io.video_mode
    }
    val systemClock = clock
    val filterSettings = Wire(new Bundle {
      val crt = new Crt.Settings
      val video = new SaturnVideoFilter.Settings
      val v240 = Bool()
      val h352 = Bool()
    })
    filterSettings.crt := shell.io.video_crt(5, 0).asTypeOf(new Crt.Settings)
    filterSettings.video.aspect := shell.io.video_crt(7, 6)
    filterSettings.v240 := shownMode(1)
    filterSettings.h352 := shownMode(0)
    withClockAndReset(vf.clock, vf.reset) {
      val filter = Module(new SaturnVideoFilter)
      val settings = XpmCdcHandshake.continuous(systemClock, filterSettings)
      filter.io.crt := settings.crt
      filter.io.settings := settings.video
      filter.io.h352 := settings.h352
      filter.io.v240 := settings.v240
      filter.io.x := vf.x
      filter.io.y := vf.y
      filter.io.screenWidth := vf.screenWidth
      filter.io.screenHeight := vf.screenHeight
      filter.io.columnMajor := vf.columnMajor
      filter.io.hdmi := vf.hdmi
      vf.frameX := filter.io.frameX
      vf.frameY := filter.io.frameY
      filter.io.dataIn := vf.dataIn
      vf.dataOut := filter.io.dataOut
    }
  }
  io.video.data.r := shell.io.video_r(7, 2)
  io.video.data.g := shell.io.video_g(7, 2)
  io.video.data.b := shell.io.video_b(7, 2)
  io.video.dataEnable := shell.io.video_de
  io.video.hblank := shell.io.video_hblank
  io.video.vblank := shell.io.video_vblank
  // GB-207: the SCSP makes 44.1 kHz; the platform samples the core at 48 kHz with no filter,
  // which on its own gives audible inharmonic images. Re-time it as the MD and NES cores do.
  val audioAdapter = Module(new AudioRateAdapter(nominalPeriod = 57291667.0 / 44100.0, fifoDepth = 256, gainShift = 12))
  audioAdapter.io.inValid := shell.io.audio_valid
  audioAdapter.io.inLeft := shell.io.audio_l.asSInt
  audioAdapter.io.inRight := shell.io.audio_r.asSInt
  io.audio.left := audioAdapter.io.outLeft
  io.audio.right := audioAdapter.io.outRight
}
