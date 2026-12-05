package lib.video

import chisel3._
import chisel3.simulator.EphemeralSimulator._
import org.scalatest.freespec.AnyFreeSpec

import scala.util.Random

/**
 * Tests [[Crt]] in both standard 8-bit mode and Saturn's compact 6-bit +
 * piecewise-gamma mode across column-major (LCD) and row-major (HDMI) scans.
 */
class CrtSpec extends AnyFreeSpec {
  case class In(
    color: Int,
    column: Int,
    phase: Int,
    lineStart: Boolean,
    row: Int = 0,
    columnStart: Boolean = true,
    columnWeight: Int = 256,
    lineParity: Int = 0,
    lineWeight: Int = 256,
  )

  def channels8(rgb: Int): Seq[Int] = Seq((rgb >> 16) & 0xFF, (rgb >> 8) & 0xFF, rgb & 0xFF)
  def channels6(rgb6: Int): Seq[Int] = Seq((rgb6 >> 12) & 0x3F, (rgb6 >> 6) & 0x3F, rgb6 & 0x3F)
  def pack8(cs: Seq[Int]): Int = (cs(0) << 16) | (cs(1) << 8) | cs(2)

  def run(
    inputs: Seq[In],
    scanlines: Int,
    mask: Int,
    maskPattern: Int,
    blur: Int,
    scanlinesAllowed: Boolean = true,
    columnMajor: Boolean = true,
    phases: Seq[Int] = Crt.AllPhases,
    columns: Int = 1024,
    colorBits: Int = 8,
    piecewiseGamma: Boolean = false,
  ): Seq[Int] = {
    val out = Seq.newBuilder[Int]
    val pad = In(0, 0, 0, lineStart = false, row = Crt.Rows)
    simulate(new Crt(phases, columns, colorBits, piecewiseGamma)) { dut =>
      dut.io.settings.scanlines.poke(scanlines)
      dut.io.settings.mask.poke(mask)
      dut.io.settings.maskPattern.poke(maskPattern)
      dut.io.settings.blur.poke(blur)
      dut.io.scanlinesAllowed.poke(scanlinesAllowed)
      dut.io.columnMajor.poke(columnMajor)
      for ((in, i) <- (inputs ++ Seq.fill(Crt.Latency - 1)(pad)).zipWithIndex) {
        val cs = if (colorBits == 6) channels6(in.color) else channels8(in.color)
        dut.io.in.color.r.poke(cs(0))
        dut.io.in.color.g.poke(cs(1))
        dut.io.in.color.b.poke(cs(2))
        dut.io.in.column.poke(in.column)
        dut.io.in.phase.poke(in.phase)
        dut.io.in.lineStart.poke(in.lineStart)
        dut.io.in.row.poke(in.row)
        dut.io.in.columnStart.poke(in.columnStart)
        dut.io.in.columnWeight.poke(in.columnWeight)
        dut.io.in.lineParity.poke(in.lineParity)
        dut.io.in.lineWeight.poke(in.lineWeight)
        dut.clock.step()
        if (i >= Crt.Latency - 1) {
          out += pack8(Seq(dut.io.out.r, dut.io.out.g, dut.io.out.b).map(_.peek().litValue.toInt))
        }
      }
    }
    out.result()
  }

  def modelColor(
    current8: Int,
    left8: Int,
    above8: Int,
    aboveLeft8: Int,
    in: In,
    scanlines: Int,
    mask: Int,
    maskPattern: Int,
    blur: Int,
    scanlinesAllowed: Boolean,
    columnMajor: Boolean,
    phases: Seq[Int],
    compactBuffer: Boolean,
    piecewiseGamma: Boolean,
  ): Int = {
    val wBlur = if (blur == 1) in.columnWeight else 256
    val strength = if (scanlinesAllowed) scanlines else 0
    val phase = phases(in.phase)
    val cwTable = Crt.beamWeights(previous = false, phases)
    val pwTable = Crt.beamWeights(previous = true, phases)
    val mCol = if (maskPattern == 1) in.column & 1 else in.column % 3
    val mWeights = Crt.MaskWeights(maskPattern)(mCol)(mask)

    def blendPixel(l: Int, c: Int): (Seq[Int], Seq[Int]) = {
      val lc = channels8(l)
      val cc = channels8(c)
      val light = (0 until 3).map(i => ((Crt.ToLinear(lc(i)) * (256 - wBlur) + Crt.ToLinear(cc(i)) * wBlur) >> 8) & Crt.LinearMax)
      val value = (0 until 3).map(i => ((lc(i) * (256 - wBlur) + cc(i) * wBlur) >> 8) & 0xFF)
      (light, value)
    }

    val (curL, curV) = blendPixel(left8, current8)
    val (prevL, prevV) = blendPixel(aboveLeft8, above8)

    val out = (0 until 3).map { i =>
      val curB = curV(i) >> (8 - Crt.BrightnessBits)
      val prevB =
        if (!columnMajor && compactBuffer) Crt.brightnessFromLightInt(prevL(i))
        else prevV(i) >> (8 - Crt.BrightnessBits)
      val cw = if (strength == 0) in.lineWeight else cwTable(strength)(in.phase)(curB)
      val pw = if (strength == 0) 256 - in.lineWeight else pwTable(strength)(in.phase)(prevB)
      val beam = ((curL(i) * cw + prevL(i) * pw) >> 8) & Crt.LinearMax
      val masked = math.min(Crt.LinearMax, (beam * mWeights(i)) >> 8)
      if (piecewiseGamma) Crt.toGammaPiecewise(masked) else Crt.ToGamma(masked)
    }
    pack8(out)
  }

  "6-bit compact + piecewise gamma round-trips every 6-bit RGB value unchanged when effects are off" in {
    val samples = (0 until 64).map(c => (c << 12) | (((c * 7) & 63) << 6) | ((63 - c) & 63))
    val inputs = samples.zipWithIndex.map { case (c6, y) =>
      In(c6, column = 0, phase = 0, lineStart = y == 0, row = y)
    }
    val got = run(inputs, scanlines = 0, mask = 0, maskPattern = 0, blur = 0,
      phases = Seq(7, 22), colorBits = 6, piecewiseGamma = true)
    for ((c6, actual) <- samples.zip(got)) {
      val expected = pack8(channels6(c6).map(Crt.expandChannel(_, 6)))
      assert(actual == expected, f"c6=$c6%05x expected=$expected%06x got=$actual%06x")
    }
  }

  "column-major compact 6-bit + piecewise gamma matches model with blur, scanlines, and mask" in {
    val random = new Random(42)
    val phases = Seq(7, 22)
    val rows = 16
    val cols = 6
    val img = Seq.fill(rows / 2, cols)(random.nextInt(1 << 18))
    def at6(l: Int, c: Int): Int = if (l < 0 || c < 0) 0 else img(l)(c)
    def at8(l: Int, c: Int): Int = pack8(channels6(at6(l, c)).map(Crt.expandChannel(_, 6)))

    val inputs = Seq.newBuilder[In]
    val expected = Seq.newBuilder[Option[Int]]
    for (x <- 0 until cols) {
      for (b <- 0 until 3) {
        inputs += In(0, x, 0, lineStart = false, row = 480 + b)
        expected += None
      }
      for (y <- 0 until rows) {
        val line = y / 2
        val in = In(
          color = at6(line, x),
          column = x,
          phase = y & 1,
          lineStart = (y & 1) == 0,
          row = y,
          columnStart = true,
          columnWeight = 160,
        )
        inputs += in
        expected += (if (x == 0) None else Some(modelColor(
          at8(line, x), at8(line, x - 1), at8(line - 1, x), at8(line - 1, x - 1),
          in, scanlines = 2, mask = 1, maskPattern = 1, blur = 1,
          scanlinesAllowed = true, columnMajor = true, phases = phases,
          compactBuffer = true, piecewiseGamma = true,
        )))
      }
    }
    val got = run(inputs.result(), scanlines = 2, mask = 1, maskPattern = 1, blur = 1,
      phases = phases, columns = 64, colorBits = 6, piecewiseGamma = true)
    for (((exp, act), idx) <- expected.result().zip(got).zipWithIndex) {
      exp.foreach(e => assert(act == e, f"idx=$idx expected=$e%06x got=$act%06x"))
    }
  }

  "row-major (HDMI) compact 6-bit + piecewise gamma recovers brightness from 36-bit linear buffer" in {
    val random = new Random(99)
    val phases = Seq(7, 22)
    val rows = 12
    val cols = 10
    val img = Seq.fill(rows / 2, cols)(random.nextInt(1 << 18))
    def at6(l: Int, c: Int): Int = if (l < 0 || c < 0) 0 else img(l)(c)
    def at8(l: Int, c: Int): Int = pack8(channels6(at6(l, c)).map(Crt.expandChannel(_, 6)))

    val inputs = Seq.newBuilder[In]
    val expected = Seq.newBuilder[Option[Int]]
    for (y <- -2 until rows) {
      val line = Math.floorDiv(y, 2)
      val row = if (y < 0) 480 + y + 2 else y
      for (b <- 0 until 3) {
        inputs += In(0, 1000 + b, 0, lineStart = false, row = row, lineParity = line & 1)
        expected += None
      }
      for (x <- 0 until cols) {
        val in = In(
          color = at6(line, x),
          column = x,
          phase = y & 1,
          lineStart = false,
          row = row,
          columnStart = true,
          columnWeight = 180,
          lineParity = line & 1,
        )
        inputs += in
        expected += (if (y < 0) None else Some(modelColor(
          at8(line, x), at8(line, x - 1), at8(line - 1, x), at8(line - 1, x - 1),
          in, scanlines = 3, mask = 2, maskPattern = 0, blur = 1,
          scanlinesAllowed = true, columnMajor = false, phases = phases,
          compactBuffer = true, piecewiseGamma = true,
        )))
      }
    }
    val got = run(inputs.result(), scanlines = 3, mask = 2, maskPattern = 0, blur = 1,
      scanlinesAllowed = true, columnMajor = false, phases = phases, columns = 64,
      colorBits = 6, piecewiseGamma = true)
    for (((exp, act), idx) <- expected.result().zip(got).zipWithIndex) {
      exp.foreach(e => assert(act == e, f"idx=$idx expected=$e%06x got=$act%06x"))
    }
  }
}
