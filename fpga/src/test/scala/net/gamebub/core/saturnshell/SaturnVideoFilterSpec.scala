package net.gamebub.core.saturnshell

import chisel3._
import chisel3.simulator.EphemeralSimulator._
import lib.video.Crt
import net.gamebub.framework.interface.VideoFilterScalerV0
import org.scalatest.freespec.AnyFreeSpec

import scala.collection.mutable
import scala.util.Random

/**
 * Verifies [[SaturnVideoFilter]] geometry, phases, and pixel-exact output
 * across Saturn's 320/352 x 224/240 modes, aspect ratios, LCD (column-major)
 * and HDMI (row-major) scans.
 */
class SaturnVideoFilterSpec extends AnyFreeSpec {
  import SaturnVideoFilter._

  case class Output(width: Int, height: Int, columnMajor: Boolean, hdmi: Boolean)
  val Lcd = Output(800, 480, columnMajor = true, hdmi = false)
  val Hdmi = Output(720, 480, columnMajor = false, hdmi = true)

  case class Mode(
    scanlines: Int,
    mask: Int,
    maskPattern: Int,
    blur: Int,
    aspect: Int,
    h352: Boolean,
    v240: Boolean,
  ) {
    def scaling(out: Output): Scaling = Scaling(h352, v240, aspect, out.hdmi)
    def integer: Boolean = aspect != Aspect43
  }

  def expand6(c6: Int): Int = Crt.expandChannel(c6, 6)
  def channels6(rgb6: Int): Seq[Int] = Seq((rgb6 >> 12) & 0x3F, (rgb6 >> 6) & 0x3F, rgb6 & 0x3F)
  def channels8(rgb6: Int): Seq[Int] = channels6(rgb6).map(expand6)

  def frame(seed: Int): Seq[Seq[Int]] = {
    val random = new Random(seed)
    Seq.fill(Height, Width)(random.nextInt(1 << 18))
  }

  def pictureColumns(mode: Mode, out: Output): (Int, Int) = {
    val s = mode.scaling(out)
    val cols = (0 until out.width).filter { x =>
      val u = s.u(x, out.width)
      u >= (s.left.toLong << FractionBits) && u < (s.right.toLong << FractionBits)
    }
    (cols.head, cols.last)
  }

  def pictureRows(mode: Mode): (Int, Int) = {
    val s = mode.scaling(Lcd)
    val rows = (0 until ScreenRows).filter { y =>
      val v = s.v(y)
      v >= (s.top.toLong << FractionBits) && v < (s.bottom.toLong << FractionBits)
    }
    (rows.head, rows.last)
  }

  def model(image: Seq[Seq[Int]], mode: Mode, out: Output)(x: Int, y: Int): Int = {
    val s = mode.scaling(out)
    val u = s.u(x, out.width)
    val v = s.v(y)
    val interpolateX = mode.blur == 1
    val interpolateY = interpolateX && mode.scanlines == 0 && !mode.integer
    val ownX = u + (if (interpolateX) One / 2 else 0)
    val ownY = v + (if (interpolateY) One / 2 else 0)
    val col = (ownX >> FractionBits).toInt
    val line = (ownY >> FractionBits).toInt
    val fracX = (ownX & (One - 1)).toInt
    val fracY = (ownY & (One - 1)).toInt
    val inPicCol = u >= (s.left.toLong << FractionBits) && u < (s.right.toLong << FractionBits)
    val inPicRow = v >= (s.top.toLong << FractionBits) && v < (s.bottom.toLong << FractionBits)
    val wCol = if (inPicCol && interpolateX) fracX >> (FractionBits - 8) else 256
    val wLine = if (inPicRow && interpolateY) fracY >> (FractionBits - 8) else 256

    def pix(c: Int, l: Int): Seq[Int] =
      if (c >= s.left && c < s.right && l >= s.top && l < s.bottom) channels8(image(l)(c))
      else Seq(0, 0, 0)

    def hBlend(l: Int, picRow: Boolean): (Seq[Int], Seq[Int]) = {
      val cur = if (inPicCol && picRow) pix(col, l) else Seq(0, 0, 0)
      val left = if (inPicCol && picRow) pix(col - 1, l) else Seq(0, 0, 0)
      val light = (0 until 3).map(i => ((Crt.ToLinear(left(i)) * (256 - wCol) + Crt.ToLinear(cur(i)) * wCol) >> 8) & Crt.LinearMax)
      val value = (0 until 3).map(i => ((left(i) * (256 - wCol) + cur(i) * wCol) >> 8) & 0xFF)
      (light, value)
    }

    val (curL, curV) = hBlend(line, inPicRow)
    val prevPicRow = {
      // Previous source line existed in picture if line - 1 is in [top, bottom) and current y > 0
      val prevLine = line - 1
      y > 0 && prevLine >= s.top && prevLine < s.bottom
    }
    val (prevL, prevV) = hBlend(line - 1, prevPicRow)

    val phase = Phases.indexOf(phaseOf(ownY)).max(0)
    val cwTable = Crt.beamWeights(previous = false, Phases)
    val pwTable = Crt.beamWeights(previous = true, Phases)
    val mCol = if (mode.maskPattern == 1) x & 1 else x % 3
    val mWeights = Crt.MaskWeights(mode.maskPattern)(mCol)(mode.mask)

    val cs = (0 until 3).map { i =>
      val curB = curV(i) >> (8 - Crt.BrightnessBits)
      val prevB =
        if (!out.columnMajor) Crt.brightnessFromLightInt(prevL(i))
        else prevV(i) >> (8 - Crt.BrightnessBits)
      val cw = if (mode.scanlines == 0) wLine else cwTable(mode.scanlines)(phase)(curB)
      val pw = if (mode.scanlines == 0) 256 - wLine else pwTable(mode.scanlines)(phase)(prevB)
      val beam = ((curL(i) * cw + prevL(i) * pw) >> 8) & Crt.LinearMax
      val masked = math.min(Crt.LinearMax, (beam * mWeights(i)) >> 8)
      Crt.toGammaPiecewise(masked)
    }
    (cs(0) << 16) | (cs(1) << 8) | cs(2)
  }

  /** Run a small slice of columns (LCD) or rows (HDMI) through the DUT and compare against `model`. */
  def check(mode: Mode, out: Output, seed: Int): Unit = {
    val image = frame(seed)
    val (firstCol, lastCol) = pictureColumns(mode, out)
    val (firstRow, lastRow) = pictureRows(mode)

    val scan: Seq[(Int, Int, Boolean)] = if (out.columnMajor) {
      // Scan two black columns before firstCol, then 6 columns across left edge and middle, plus right edge
      val xSeq = Seq(firstCol - 2, firstCol - 1, firstCol, firstCol + 1, firstCol + 2, firstCol + 3)
      xSeq.flatMap { x =>
        val blank = (0 until 4).map(b => (x, 480 + b, false))
        val rows = (0 until 480).map(y => (x, y, x >= firstCol - 1))
        blank ++ rows
      }
    } else {
      val yStart = math.max(0, firstRow - 2)
      val ySeq = (yStart until math.min(480, yStart + 10))
      val xCheck = (math.max(0, firstCol - 2) until math.min(out.width, firstCol + 12))
      // Two blank rows before yStart to clear the line buffer
      val pre = Seq(-2, -1).flatMap { dy =>
        val row = 480 + dy + 2
        val blank = (0 until 3).map(b => (out.width + b, row, false))
        blank ++ xCheck.map(x => (x, row, false))
      }
      pre ++ ySeq.flatMap { y =>
        val blank = (0 until 3).map(b => (out.width + b, y, false))
        blank ++ xCheck.map(x => (x, y, y >= firstRow))
      }
    }

    val readPipe = mutable.Queue.fill(VideoFilterScalerV0.ReadLatency)(0)
    val pad = (out.width + 10, 490, false)
    val total = scan ++ Seq.fill(Latency)(pad)

    simulate(new SaturnVideoFilter) { dut =>
      dut.io.crt.scanlines.poke(mode.scanlines)
      dut.io.crt.mask.poke(mode.mask)
      dut.io.crt.maskPattern.poke(mode.maskPattern)
      dut.io.crt.blur.poke(mode.blur)
      dut.io.settings.aspect.poke(mode.aspect)
      dut.io.h352.poke(mode.h352)
      dut.io.v240.poke(mode.v240)
      dut.io.screenWidth.poke(out.width)
      dut.io.screenHeight.poke(out.height)
      dut.io.columnMajor.poke(out.columnMajor)
      dut.io.hdmi.poke(out.hdmi)

      for (((x, y, _), i) <- total.zipWithIndex) {
        dut.io.x.poke(x & 0x3FF)
        dut.io.y.poke(y & 0x3FF)
        val fx = dut.io.frameX.peek().litValue.toInt
        val fy = dut.io.frameY.peek().litValue.toInt
        val sample = if (fx >= 0 && fx < Width && fy >= 0 && fy < Height) image(fy)(fx) else 0
        readPipe.enqueue(sample)
        val delivered = readPipe.dequeue()
        val cs = channels6(delivered)
        dut.io.dataIn.r.poke(cs(0))
        dut.io.dataIn.g.poke(cs(1))
        dut.io.dataIn.b.poke(cs(2))
        dut.clock.step()
        if (i >= Latency - 1) {
          val (ox, oy, verify) = total(i - (Latency - 1))
          if (verify) {
            val got = (dut.io.dataOut.r.peek().litValue.toInt << 16) |
              (dut.io.dataOut.g.peek().litValue.toInt << 8) |
              dut.io.dataOut.b.peek().litValue.toInt
            val exp = model(image, mode, out)(ox, oy)
            assert(got == exp, f"$mode $out at ($ox, $oy): expected $exp%06x got $got%06x")
          }
        }
      }
    }
  }

  "geometry matches expected bounds on rev4 LCD and HDMI" in {
    assert(pictureColumns(Mode(0, 0, 0, 0, Aspect43, h352 = false, v240 = false), Lcd) == (80, 719))
    assert(pictureColumns(Mode(0, 0, 0, 0, Aspect43, h352 = true, v240 = true), Lcd) == (80, 719))
    assert(pictureColumns(Mode(0, 0, 0, 0, Aspect43, h352 = false, v240 = false), Hdmi) == (0, 719))
    assert(pictureRows(Mode(0, 0, 0, 0, Aspect43, h352 = false, v240 = false)) == (0, 479))

    assert(pictureColumns(Mode(0, 0, 0, 0, Aspect43Integer, h352 = false, v240 = false), Lcd) == (101, 698))
    assert(pictureColumns(Mode(0, 0, 0, 0, Aspect43Integer, h352 = false, v240 = false), Hdmi) == (24, 695))
    assert(pictureRows(Mode(0, 0, 0, 0, Aspect43Integer, h352 = false, v240 = false)) == (16, 463))
    assert(pictureColumns(Mode(0, 0, 0, 0, Aspect43Integer, h352 = true, v240 = true), Lcd) == (80, 719))
    assert(pictureRows(Mode(0, 0, 0, 0, Aspect43Integer, h352 = true, v240 = true)) == (0, 479))

    assert(pictureColumns(Mode(0, 0, 0, 0, AspectInteger, h352 = false, v240 = false), Lcd) == (80, 719))
    assert(pictureColumns(Mode(0, 0, 0, 0, AspectInteger, h352 = true, v240 = false), Lcd) == (48, 751))
    assert(pictureColumns(Mode(0, 0, 0, 0, AspectInteger, h352 = true, v240 = true), Hdmi) == (8, 711))
    assert(pictureRows(Mode(0, 0, 0, 0, AspectInteger, h352 = true, v240 = false)) == (16, 463))
  }

  "phases stay at 16 distinct entries matching SnesVideoFilter" in {
    for (s <- Scalings; y <- 0 until ScreenRows) {
      val inPhase = ((s.v(y) & (One - 1)) * Crt.PhasesPerLine).toDouble / One % 1
      assert((inPhase - 0.5).abs < 0.1, s"$s row $y: $inPhase")
    }
    assert(Phases == (1 until 30 by 2).appended(22).sorted)
  }

  "LCD 320x224 4:3 with default CRT (75% scanlines, 25% MG mask, bilinear)" in {
    check(Mode(2, 1, 1, 1, Aspect43, h352 = false, v240 = false), Lcd, seed = 1)
  }

  "LCD 352x240 4:3 with 100% scanlines, 50% RGB mask, nearest" in {
    check(Mode(3, 2, 0, 0, Aspect43, h352 = true, v240 = true), Lcd, seed = 2)
  }

  "LCD 320x224 4:3 Integer with bilinear and no scanlines" in {
    check(Mode(0, 0, 0, 1, Aspect43Integer, h352 = false, v240 = false), Lcd, seed = 3)
  }

  "LCD 352x224 Integer 2x with default CRT" in {
    check(Mode(2, 1, 1, 1, AspectInteger, h352 = true, v240 = false), Lcd, seed = 4)
  }

  "HDMI 320x224 4:3 with default CRT" in {
    check(Mode(2, 1, 1, 1, Aspect43, h352 = false, v240 = false), Hdmi, seed = 5)
  }

  "HDMI 352x240 4:3 Integer with 50% scanlines, 75% RGB mask, bilinear" in {
    check(Mode(1, 3, 0, 1, Aspect43Integer, h352 = true, v240 = true), Hdmi, seed = 6)
  }
}
