package net.gamebub.core.saturnshell

import chisel3._
import chisel3.util._
import net.gamebub.framework.Core
import net.gamebub.framework.interface._
import platform.handheld.HandheldTop
import xilinx.{MMCM, BUFG, BUFGCE}
import lib.audio.AudioRateAdapter

/** Saturn integration for GameBub rev2. */
class SaturnCore extends Module with Core {
  // GB-192 routed STA at 245 deg: sdram_dq setup -0.303 ns, hold +1.488 ns.
  // 210 deg (5.09 ns) balances both (~+0.55/+0.64 ns) and lies inside the
  // board-measured window 0x085..0x147 x 25.97 ps (3.45..8.49 ns).
  private val sdramPhaseDegrees = 210.0
  private val vco = 1031250000.0
  private val period = 1.0 / 59.83
  private val displayDivider = (vco / ClocksV0.getClockDisplayHz(period)._1).floor.toInt
  private val boardRev = HandheldTop.argRevision.toInt
  val io = IO(new Bundle {
    val clocks = new ClocksV0(57291667, (vco / displayDivider).toInt, 206250000)
    val video = new VideoV0(352, 240, 6, 6, 6, period, framePeriodSlow = Some(1.0 / 49.92))
    val videoScaler = new VideoScalerV0(for {
      pal <- Seq(false, true); h <- Seq(224, 240); w <- Seq(320, 352)
    } yield VideoScalerV0.Mode(0, 0, w, h,
      if (pal) (if (w == 320) 1.105 else 1.037) else (if (w == 320) 64.0/70 else 6.0/7)))
    val audio = new AudioV0()
    val host = new HostV0()
    val input = new InputBasicV0()
    val sdram = new SdramV0()
    val sram = new SramV0()
  })
  require(boardRev == 2, "Saturn integration currently supports rev2 only")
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
  shell.io.buttons := Cat(io.input.buttons.select, io.input.buttons.r, io.input.buttons.l,
    io.input.buttons.start, io.input.buttons.y, io.input.buttons.x, io.input.buttons.b,
    io.input.buttons.a, io.input.buttons.right, io.input.buttons.left,
    io.input.buttons.down, io.input.buttons.up)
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

  io.videoScaler.mode := shell.io.video_mode
  io.videoScaler.filter := shell.io.video_filter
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
