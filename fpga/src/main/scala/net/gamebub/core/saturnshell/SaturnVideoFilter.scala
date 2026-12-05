package net.gamebub.core.saturnshell

import chisel3._
import chisel3.util._
import lib.video.{ColorRGB, Crt}
import net.gamebub.framework.interface.VideoFilterScalerV0

object SaturnVideoFilter {
  /** The framebuffer dimensions written by `saturn_video.sv`. */
  val Width = 352
  val Height = 240
  /** The screen's rows, which the picture fills: rev 4 LCD and HDMI. */
  val ScreenRows = 480
  /** Fractional bits of a position in the frame (in its pixels and rows). */
  val FractionBits = 16
  val One = 1 << FractionBits

  /**
   * Aspect ratio setting values (register 0x54 bits 7:6):
   *  - 0: 4:3 filling 480 rows (640x480 LCD, 720x480 HDMI)
   *  - 1: 4:3 at two screen rows per source line (597x448 / 640x480 LCD, 672x448 / 720x480 HDMI)
   *  - 2: Integer 2x both ways (640/704 x 448/480 LCD and HDMI)
   */
  val Aspect43 = 0
  val Aspect43Integer = 1
  val AspectInteger = 2

  /** Scaling settings (register 0x54 bits 7:6). */
  class Settings extends Bundle {
    val aspect = UInt(2.W)

    /** True when each source line spans exactly two screen rows. */
    def integer: Bool = aspect =/= Aspect43.U
  }

  /**
   * How the 352x240 framebuffer (holding a centered 320/352 x 224/240 picture)
   * is scaled onto the 480-row screen (rev 4 LCD with square pixels, or 720x480
   * HDMI with 8:9 pixel aspect).
   */
  case class Scaling(h352: Boolean, v240: Boolean, aspect: Int, hdmi: Boolean) {
    val effectiveAspect = if (aspect == 3) Aspect43Integer else aspect
    val integer = effectiveAspect != Aspect43
    val (left, right) = if (h352) (0, 352) else (16, 336)
    val (top, bottom) = if (v240) (0, 240) else (8, 232)
    val picWidth = right - left
    val picHeight = bottom - top

    val stepY = if (integer) 0.5 else picHeight.toDouble / ScreenRows
    val screenPicWidth: Double = effectiveAspect match {
      case AspectInteger =>
        // Exact 2x pixels horizontally (640 for 320-wide, 704 for 352-wide).
        picWidth * 2.0
      case _ =>
        // 4:3 of the displayed picture height (scaled by 9/8 for 8:9 HDMI pixels).
        val squareWidth = (picHeight / stepY) * 4.0 / 3.0
        if (hdmi) squareWidth * 9.0 / 8.0 else squareWidth
    }
    val stepX = picWidth / screenPicWidth

    /** Half the steps, in fixed point (a screen pixel's middle is half a step from its edge). */
    val halfStepX = math.round(stepX / 2.0 * One).toInt
    val halfStepY = math.round(stepY / 2.0 * One).toInt
    /** The frame position at the screen's middle (always centered in 352x240). */
    val middleX = (left + right) / 2 * One
    val middleY = (top + bottom) / 2 * One +
      (if (!v240 && !integer) math.round(One / (2.0 * Crt.PhasesPerLine)).toInt else 0)

    /** Fixed-point frame coordinates of the middle of screen pixel (x, y). */
    def u(x: Int, screenWidth: Int): Long = middleX + (2L * x + 1 - screenWidth) * halfStepX
    def v(y: Int): Long = middleY + (2L * y + 1 - ScreenRows) * halfStepY
  }

  /** Every scaling, indexed by `Cat(hdmi, aspect, v240, h352)`. */
  val Scalings: Seq[Scaling] = (0 until 32).map { i =>
    Scaling(
      h352 = (i & 1) != 0,
      v240 = (i & 2) != 0,
      aspect = (i >> 2) & 3,
      hdmi = (i & 16) != 0,
    )
  }

  /** The phase of a screen row at frame position `v` (in 1/PhasesPerLine of a line). */
  def phaseOf(v: Long): Int = (((v & (One - 1)) * Crt.PhasesPerLine) >> FractionBits).toInt
  /** Distinct phases across all scalings (15 for 224->480, plus 22 for 2x = 16 total). */
  val Phases: Seq[Int] = Scalings.flatMap(s => (0 until ScreenRows).map(y => phaseOf(s.v(y)))).distinct.sorted

  /** Display clock cycles from a screen position to its frame position (`frameX`, `frameY`). */
  val LookupLatency = 2
  /** Display clock cycles from a screen position to its color. */
  val Latency = LookupLatency + VideoFilterScalerV0.ReadLatency + Crt.Latency
}

/**
 * Saturn video scaler and CRT filter ([[VideoFilterScalerV0]]) in the display
 * clock domain. Scales the centered 320/352 x 224/240 picture from the 352x240
 * 6-6-6 framebuffer and applies [[Crt]] (compact 36-bit buffer, 0-BRAM
 * piecewise-linear sRGB gamma).
 */
class SaturnVideoFilter extends Module {
  import SaturnVideoFilter._

  val io = IO(new Bundle {
    val crt = Input(new Crt.Settings)
    val settings = Input(new Settings)
    /** Active picture width is 352 (else 320). */
    val h352 = Input(Bool())
    /** Active picture height is 240 (else 224). */
    val v240 = Input(Bool())
    // The scan (see VideoFilterScalerV0).
    val x = Input(UInt(10.W))
    val y = Input(UInt(10.W))
    val screenWidth = Input(UInt(10.W))
    val screenHeight = Input(UInt(10.W))
    val columnMajor = Input(Bool())
    val hdmi = Input(Bool())
    /** Frame pixel to read, [[LookupLatency]] cycles after its screen position. */
    val frameX = Output(UInt(10.W))
    val frameY = Output(UInt(10.W))
    /** Frame pixel read, [[VideoFilterScalerV0.ReadLatency]] cycles after its position. */
    val dataIn = Input(ColorRGB(6, 6, 6))
    /** Screen pixel color, [[Latency]] cycles after its position. */
    val dataOut = Output(ColorRGB(8, 8, 8))
  })

  val mode = Cat(io.hdmi, io.settings.aspect, io.v240, io.h352)
  def byMode(f: Scaling => Long, width: Int): UInt = VecInit(Scalings.map(s => f(s).U(width.W)))(mode)
  val halfStepX = byMode(_.halfStepX, FractionBits)
  val halfStepY = byMode(_.halfStepY, FractionBits)
  val middleY = byMode(_.middleY, 8 + FractionBits)
  val left = byMode(_.left, 5)
  val right = byMode(_.right, 9)
  val top = byMode(_.top, 4)
  val bottom = byMode(_.bottom, 8)
  val interpolateX = io.crt.blur === 1.U
  val interpolateY = interpolateX && io.crt.scanlines === 0.U && !io.settings.integer

  // Stage 1: the position in the frame.
  def offset(z: UInt, size: UInt): SInt = Cat(z, 1.U(1.W)).zext - size.zext
  val u1 = RegNext(Scalings.head.middleX.S + offset(io.x, io.screenWidth) * halfStepX.zext)
  val v1 = RegNext(middleY.zext + offset(io.y, io.screenHeight) * halfStepY.zext)
  val inColumns1 = RegNext(io.x < io.screenWidth)
  val inRows1 = RegNext(io.y < io.screenHeight)
  val x1 = RegNext(io.x)
  val y1 = RegNext(io.y)

  // Stage 2: the frame pixel, and how the Crt takes it.
  val half = (One / 2).S
  val ownX = u1 + Mux(interpolateX, half, 0.S)
  val ownY = v1 + Mux(interpolateY, half, 0.S)
  val column = ownX >> FractionBits
  val line = ownY >> FractionBits
  val fractionX = ownX(FractionBits - 1, 0)
  val fractionY = ownY(FractionBits - 1, 0)
  val pictureColumn = inColumns1 && u1 >= (left << FractionBits).zext && u1 < (right << FractionBits).zext
  val pictureRow = inRows1 && v1 >= (top << FractionBits).zext && v1 < (bottom << FractionBits).zext
  val inFrame = column >= left.zext && column < right.zext && line >= top.zext && line < bottom.zext
  val pixel2 = Reg(new Crt.Pixel(log2Ceil(Phases.length).max(1), colorBits = 6))
  val show2 = RegNext(pictureColumn && pictureRow && inFrame)
  io.frameX := RegNext(column(8, 0))
  io.frameY := RegNext(line(7, 0))
  pixel2.color := DontCare
  pixel2.column := x1
  pixel2.row := y1
  pixel2.columnStart := !pictureColumn || fractionX < (halfStepX << 1)
  pixel2.columnWeight := Mux(pictureColumn && interpolateX, fractionX(FractionBits - 1, FractionBits - 8), 256.U)
  pixel2.lineStart := !inRows1 || y1 === 0.U || fractionY < (halfStepY << 1)
  pixel2.lineParity := Mux(inRows1, line(0), 1.U)
  pixel2.lineWeight := Mux(pictureRow && interpolateY, fractionY(FractionBits - 1, FractionBits - 8), 256.U)
  val phaseIndex = VecInit((0 until 32).map(p => Phases.indexOf(p).max(0).U))
  pixel2.phase := phaseIndex((fractionY * Crt.PhasesPerLine.U) >> FractionBits)

  // Stage 2 + ReadLatency: the frame pixel; black outside the picture and the frame.
  val crt = Module(new Crt(phases = Phases, columns = 1024, colorBits = 6, piecewiseGamma = true))
  crt.io.settings := io.crt
  crt.io.scanlinesAllowed := true.B
  crt.io.columnMajor := io.columnMajor
  val pixel = ShiftRegister(pixel2, VideoFilterScalerV0.ReadLatency)
  val show = ShiftRegister(show2, VideoFilterScalerV0.ReadLatency)
  crt.io.in := pixel
  crt.io.in.color.r := Mux(show, io.dataIn.r, 0.U)
  crt.io.in.color.g := Mux(show, io.dataIn.g, 0.U)
  crt.io.in.color.b := Mux(show, io.dataIn.b, 0.U)
  io.dataOut := crt.io.out
}
