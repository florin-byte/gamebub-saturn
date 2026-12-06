package net.gamebub.core.saturnshell

import chisel3._
import chisel3.util.HasExtModulePath

/** Real Saturn boundary, with physical memory controllers. */
class SaturnTop(width: Int, height: Int) extends ExtModule(Map("VID_W" -> IntParam(width), "VID_H" -> IntParam(height))) with HasExtModulePath {
  override def desiredName = "saturn_gb_top"
  SaturnSources.files.foreach(addPath)
  val io = FlatIO(new Bundle {
    val clk_sys = Input(Clock())
    val clk_core = Input(Clock())
    val core_ce = Output(Bool())
    val clk_ram = Input(Clock())
    val clk_sdram = Input(Clock())
    val reset = Input(Bool())
    val diag_pll_locked = Input(Bool())
    val ps_en = Output(Bool())
    val ps_incdec = Output(Bool())
    val ps_done = Input(Bool())
    val host_enable = Input(Bool())
    val host_write = Input(Bool())
    val host_address = Input(UInt(32.W))
    val host_wdata = Input(UInt(32.W))
    val host_rdata = Output(UInt(32.W))
    val host_done = Output(Bool())
    val host_cmd_request = Input(Bool())
    val host_cmd_busy = Output(Bool())
    val host_cmd_done = Output(Bool())
    val host_cmd_error = Output(Bool())
    val core_cmd_request = Output(Bool())
    val core_cmd_done = Input(Bool())
    val core_cmd_error = Input(Bool())
    val buttons = Input(UInt(12.W))
    val buttons_lr2 = Input(UInt(2.W))
    val buttons2 = Input(UInt(12.W))
    val buttons2_lr2 = Input(UInt(2.W))
    val pad2_on = Input(Bool())
    val sdram_clk = Output(Bool())
    val sdram_cke = Output(Bool())
    val sdram_cs_n = Output(Bool())
    val sdram_ras_n = Output(Bool())
    val sdram_cas_n = Output(Bool())
    val sdram_we_n = Output(Bool())
    val sdram_dqm = Output(UInt(2.W))
    val sdram_ba = Output(UInt(2.W))
    val sdram_a = Output(UInt(13.W))
    val sdram_dq_in = Input(UInt(16.W))
    val sdram_dq_out = Output(UInt(16.W))
    val sdram_dq_oe = Output(Bool())
    val sram_ce_n = Output(Bool())
    val sram_we_n = Output(Bool())
    val sram_oe_n = Output(Bool())
    val sram_mask_n = Output(UInt(2.W))
    val sram_a = Output(UInt(18.W))
    val sram_dq_in = Input(UInt(16.W))
    val sram_dq_out = Output(UInt(16.W))
    val sram_dq_dir = Output(Bool())
    val video_mode = Output(UInt(3.W))
    val video_filter = Output(UInt(2.W))
    val video_crt = Output(UInt(8.W))
    val video_r = Output(UInt(8.W))
    val video_g = Output(UInt(8.W))
    val video_b = Output(UInt(8.W))
    val video_de = Output(Bool())
    val video_hblank = Output(Bool())
    val video_vblank = Output(Bool())
    val audio_l = Output(UInt(16.W))
    val audio_r = Output(UInt(16.W))
    val audio_valid = Output(Bool())
  })
}

object SaturnSources {
  private val base = "vendor/saturn_mister/gb169"
  private val originals: Seq[String] = {
    val source = scala.io.Source.fromFile(s"$base/files.f")
    val original = try source.getLines().map(_.trim).filter(s => s.nonEmpty && !s.startsWith("#")).toVector finally source.close()
    original.filterNot(s => s == "saturn_synth_top.sv" || s.endsWith("vdp1_fb.sv"))
      .map(s => s"$base/${s.replace("../Saturn_MiSTer/rtl/", "../rtl/")}") ++
      Seq("saturn_trace.sv", "saturn_sndcap.sv", "saturn_gap.sv", "saturn_video.sv", "saturn_diag.sv", "saturn_vcprobe.sv", "saturn_sdram.sv", "saturn_mem_arbiter.sv", "saturn_sram_fb.sv", "gb_saturn_cdd.sv", "gb_cue_toc.sv", "gb_cd_ring.sv", "saturn_gb_top.sv").map(s => s"$base/../gb/$s")
  }
  // Chisel copies external files by basename. SH7034/SH7604/SCU contain
  // different RAM/MULT/INTC modules with identical filenames: give each
  // staged source a unique name so none can silently overwrite another.
  val files: Seq[String] = originals.map(p => java.nio.file.Paths.get(p).normalize.toString).distinct.zipWithIndex.map { case (path, index) =>
    val source = java.nio.file.Paths.get(path)
    val target = java.nio.file.Paths.get("build", "gb192-vendor", f"${index}%03d_${source.getFileName}")
    java.nio.file.Files.createDirectories(target.getParent)
    java.nio.file.Files.copy(source, target, java.nio.file.StandardCopyOption.REPLACE_EXISTING)
    target.toString
  }
}
