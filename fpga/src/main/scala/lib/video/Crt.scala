package lib.video

import chisel3._
import chisel3.util._

object Crt {
  /** Cycles from a pixel in to its color out. */
  val Latency = 8
  /** How much the mask's strengths 1-3 darken the other colors of a column. */
  val MaskStrengths = Seq(0.25, 0.5, 0.75)
  /**
   * How much the scanlines' strengths 1-3 darken the middle between two
   * black lines (brighter lines fill it, see [[BrightFill]], so that these
   * go up to all of it).
   */
  val ScanlineStrengths = Seq(0.5, 0.75, 1.0)
  /**
   * How much less dark the middle between two lines gets as they get
   * brighter, up to this part of the darkening at full brightness: a TV's
   * beam spreads with its current, so that bright lines nearly meet and dark
   * ones are thin.
   */
  val BrightFill = 0.85
  /** A line's brightness for its beam's width, per color: the top bits of its value. */
  val BrightnessBits = 4
  /**
   * Where a source line's beam is, in lines from the line's top: on the
   * second of the two screen rows of a line in 240-line modes, so that the
   * first lies halfway between two beams.
   */
  val BeamCenter = 0.75
  /** The unit of `Pixel.phase`: phases per source line. */
  val PhasesPerLine = 30
  /** Every phase a 6-bit `Pixel.phase` can name (a row's center can be past its line's end, see there). */
  val AllPhases = 0 until 64
  /** Bits of a channel in linear light (see [[ToLinear]]). */
  val LinearBits = 12
  val LinearMax = (1 << LinearBits) - 1
  /** Screen rows (column-major, the blur's buffer holds a pixel pair for each). */
  val Rows = 480

  /** Expand a `colorBits`-bit channel to 8 bits by MSB bit replication. */
  def expandChannel(c: Int, colorBits: Int): Int = colorBits match {
    case 8 => c
    case 6 => (c << 2) | (c >> 4)
    case 5 => (c << 3) | (c >> 2)
    case _ => throw new IllegalArgumentException(s"unsupported colorBits $colorBits")
  }

  /** The user's settings. N.B. the last field is bit 0. */
  class Settings extends Bundle {
    /** Bit 5: the blur: 0 sharp (off), 1 soft. */
    val blur = UInt(1.W)
    /** Bit 4: the mask's pattern: 0 red / green / blue stripes, 1 magenta / green. */
    val maskPattern = UInt(1.W)
    /** Bits 3-2: the mask's strength: 0 off, 1-3 [[MaskStrengths]]. */
    val mask = UInt(2.W)
    /** Bits 1-0: the scanlines' strength: 0 off, 1-3 [[ScanlineStrengths]]. */
    val scanlines = UInt(2.W)
  }

  /** A screen row's pixels in the blur's buffer: the source pixel of the last screen column, and of the source column before it. */
  class RowPixels(colorBits: Int = 8) extends Bundle {
    val previous = ColorRGB(colorBits, colorBits, colorBits)
    val current = ColorRGB(colorBits, colorBits, colorBits)
  }

  /** A source line's pixel, in light (see [[ToLinear]]) and value. */
  class LinePixel extends Bundle {
    val light = Vec(3, UInt(LinearBits.W))
    val value = Vec(3, UInt(8.W))
  }

  /** A source line's pixel as its beam needs it: its light, and its brightness (for the beam's width, see `beamWeights`). */
  class BeamPixel extends Bundle {
    val light = Vec(3, UInt(LinearBits.W))
    val brightness = Vec(3, UInt(BrightnessBits.W))
  }

  /**
   * A pixel of the scaled picture, in the order the screen is scanned: down
   * each screen column (column-major: the LCD), or along each row (HDMI).
   */
  class Pixel(phaseBits: Int, colorBits: Int = 8) extends Bundle {
    val color = ColorRGB(colorBits, colorBits, colorBits)
    /** The screen column (for the mask). */
    val column = UInt(10.W)
    /**
     * Where the center of the pixel's screen row is in its source line, in
     * 1/[[PhasesPerLine]] lines from the line's top (rounded down; it can be
     * past the line's end when the line is less than a row tall): its index
     * in the module's `phases`.
     */
    val phase = UInt(phaseBits.W)
    /** Column-major: the first pixel of its source line in the column: the one before it showed the previous line (or none). */
    val lineStart = Bool()
    /** Row-major: the parity of its source line (the half of the line buffer the line goes to). */
    val lineParity = UInt(1.W)
    /** The screen row (from [[Rows]] on, the blanking). */
    val row = UInt(10.W)
    /** The pixel's screen column starts a source column: the screen column before it showed the previous one (or none). */
    val columnStart = Bool()
    /**
     * The blur's weight of the pixel's own source column, in 256ths (the
     * rest is the source column to its left's), by where the screen column
     * lies in its source column: 256 for its own alone.
     */
    val columnWeight = UInt(9.W)
    /**
     * Without scanlines: the weight of the pixel's own source line, in
     * 256ths (the rest is the previous line's), for a picture interpolated
     * between its lines; 256 for its own alone.
     */
    val lineWeight = UInt(9.W)
  }

  /**
   * A beam's brightness `d` lines from its center, for scanline strength
   * `s`: cos^n, with n such that halfway between two lines each beam gives
   * (1 - s) / 2 (n >= 2, so two neighboring beams add up to 1 at most);
   * none from a line away.
   */
  def beam(d: Double, s: Double): Double = {
    val n = -2 * math.log((1 - s) / 2) / math.log(2)
    if (d >= 1) 0 else math.pow(math.cos(math.Pi / 2 * d), n)
  }

  /** A weight in 256ths, rounded down (weights adding up to 1 add up to 256 at most). */
  def weight(w: Double): Int = (w * 256 + 1e-9).floor.toInt

  /** The sRGB curve (the LCD's, and close to a TV's), between a channel's value and its light (0-1). */
  def srgbToLinear(c: Double): Double = if (c <= 0.04045) c / 12.92 else math.pow((c + 0.055) / 1.055, 2.4)
  def linearToSrgb(l: Double): Double = if (l <= 0.0031308) l * 12.92 else 1.055 * math.pow(l, 1 / 2.4) - 0.055

  /** A channel's light, by its 8-bit value. */
  val ToLinear: Seq[Int] = Seq.tabulate(256)(c => math.round(LinearMax * srgbToLinear(c / 255.0)).toInt)
  /** A channel's 8-bit value, by its light. */
  val ToGamma: Seq[Int] = Seq.tabulate(LinearMax + 1)(l => math.round(255 * linearToSrgb(l.toDouble / LinearMax)).toInt)
  // Every value comes back as it was (so that the effect, off, changes
  // nothing): the curve's straight start keeps the dark values apart.
  require((0 until 256).forall(c => ToGamma(ToLinear(c)) == c))

  /**
   * Thresholds in 12-bit linear light where `ToGamma(l) >> (8 - BrightnessBits)`
   * steps from `b - 1` to `b`, for `b = 1..15`. Recovers the exact 4-bit
   * brightness from a stored 12-bit linear light value without storing
   * brightness bits in BRAM.
   */
  val BrightnessThresholds: Seq[Int] =
    (1 until (1 << BrightnessBits)).map(b => (0 to LinearMax).find(l => (ToGamma(l) >> (8 - BrightnessBits)) >= b).get)

  /** Reference model for `brightnessFromLight` (exact match to `ToGamma(l) >> 4`). */
  def brightnessFromLightInt(l: Int): Int = BrightnessThresholds.count(l >= _)
  require((0 to LinearMax).forall(l => brightnessFromLightInt(l) == (ToGamma(l) >> (8 - BrightnessBits))))

  /**
   * Piecewise-linear Q8.4 sRGB gamma table (0 BRAM): exact for `l < 64`,
   * 128 uniform segments of width 32 for `l >= 64`. Round-trips every 8-bit
   * value through `ToLinear` identically and stays within 1 LSB of `ToGamma`.
   */
  val GammaExactLow: Seq[Int] = Seq.tabulate(64)(ToGamma)
  val GammaSegBaseQ4: Seq[Int] = Seq.tabulate(128) { seg =>
    if (seg < 2) 0 else {
      val l0 = seg << 5
      math.round(255.0 * linearToSrgb(l0.toDouble / LinearMax) * 16.0).toInt
    }
  }
  val GammaSegDeltaQ4: Seq[Int] = Seq.tabulate(128) { seg =>
    if (seg < 2) 0 else {
      val l0 = seg << 5
      val l1 = math.min(LinearMax, (seg + 1) << 5)
      val f0 = 255.0 * linearToSrgb(l0.toDouble / LinearMax)
      val f1 = 255.0 * linearToSrgb(l1.toDouble / LinearMax)
      math.round((f1 - f0) * 16.0).toInt
    }
  }

  /** Reference model for the piecewise-linear gamma output stage. */
  def toGammaPiecewise(l: Int): Int = {
    if (l < 64) {
      GammaExactLow(l)
    } else {
      val seg = l >> 5
      val frac = l & 31
      val y = ((GammaSegBaseQ4(seg) << 5) + GammaSegDeltaQ4(seg) * frac + 256) >> 9
      math.min(255, y)
    }
  }
  require((0 until 256).forall(c => toGammaPiecewise(ToLinear(c)) == c))
  require((0 to LinearMax).forall(l => (toGammaPiecewise(l) - ToGamma(l)).abs <= 1))

  /**
   * The weight of a screen row's own source line (`previous` false) or the
   * previous one, by scanline strength (0-3), phase (an index in `phases`)
   * and that line's brightness (its value's top [[BrightnessBits]] bits). A
   * row's two weights add up to 256 at most, whatever the lines'
   * brightness: each beam's cos^n with n >= 2 is at most cos^2, or sin^2 on
   * the other side.
   */
  def beamWeights(previous: Boolean, phases: Seq[Int] = AllPhases): Seq[Seq[Seq[Int]]] =
    Seq.tabulate(4, phases.length, 1 << BrightnessBits) { (strength, i, brightness) =>
      val phase = phases(i)
      if (strength == 0) {
        if (previous) 0 else 256
      } else {
        val b = (brightness + 0.5) / (1 << BrightnessBits)
        val s = ScanlineStrengths(strength - 1) * (1 - BrightFill * b)
        val center = (phase + 0.5) / PhasesPerLine
        weight(beam(if (previous) center - (BeamCenter - 1) else (center - BeamCenter).abs, s))
      }
    }
  val CurrentWeights = beamWeights(previous = false)
  val PreviousWeights = beamWeights(previous = true)
  require((0 until 4).forall(s => (0 until 64).forall(p => CurrentWeights(s)(p).max + PreviousWeights(s)(p).max <= 256)))

  /**
   * The mask's weights (red, green, blue) by pattern, column (mod 3 or 2;
   * 3 does not occur) and strength (0-3). A color is lit in one of the
   * pattern's columns (of 3, or 2) and darker by the strength in the others;
   * the lit column is brighter by as much as the others are darker
   * together, so that the pattern gives the picture's light (as a CRT, run
   * brighter for its mask), up to full light, where it clips.
   */
  val MaskWeights: Seq[Seq[Seq[Seq[Int]]]] = Seq.tabulate(2, 4, 4) { (pattern, column, strength) =>
    val (columns, lit) =
      if (pattern == 0) (3, Seq(column == 0, column == 1, column == 2))
      else (2, Seq(column == 0, column == 1, column == 0))
    if (strength == 0) {
      Seq(256, 256, 256)
    } else {
      val m = MaskStrengths(strength - 1)
      lit.map(l => weight(if (l) 1 + (columns - 1) * m else 1 - m))
    }
  }
}

/**
 * A CRT look for a scaled picture (the PSX's, SNES's, and Saturn's), one
 * pixel per cycle, in the display's clock domain: horizontal blur,
 * brightness-dependent scanline beams, and aperture-grille phosphor mask,
 * all in linear light. With everything off, the picture comes out as it went in.
 *
 * @param phases the phases a screen row's center can have in its source
 *   line (see `Pixel.phase`, which indexes these), for the beams' weight tables.
 * @param columns row-major: the screen columns (a power of two, from 0) the
 *   buffer keeps the previous line for; the line above any other reads black.
 * @param colorBits input pixel channel width (8 for PSX/SNES, 6 for Saturn).
 *   When <= 6, the shared scan buffer is 36 bits wide (2 RAMB36 instead of 3):
 *   column-major stores two `colorBits`-bit RGB pixels (lossless), and
 *   row-major stores 3 x 12-bit linear light and recovers 4-bit brightness via
 *   exact thresholds.
 * @param piecewiseGamma when true, uses the 0-BRAM Q8.4 piecewise-linear sRGB
 *   gamma conversion instead of a 4096 x 8 ROM (exact round-trip on all 256
 *   8-bit values, <= 1 LSB difference everywhere).
 */
class Crt(
  phases: Seq[Int] = Crt.AllPhases,
  columns: Int = 1024,
  colorBits: Int = 8,
  piecewiseGamma: Boolean = false,
) extends Module {
  import Crt._
  require(isPow2(columns))
  require(colorBits == 8 || colorBits == 6 || colorBits == 5, s"unsupported colorBits $colorBits")
  val phaseBits = log2Ceil(phases.length).max(1)
  /** The weight tables' phases: `phases`, padded to a power of two (`in.phase` indexes them). */
  val tablePhases = phases.padTo(1 << phaseBits, phases.last)
  /** Entries of the buffer across the scan: a pixel pair per screen row (column-major), or a pixel per screen column for each of two lines (row-major). */
  val bufferEntries = (2 * columns).max(512)
  /** Pack the scan buffer into 36 bits (2 RAMB36 at 2048 entries) when the pixel pair fits. */
  val compactBuffer = colorBits <= 6
  val bufferWidth = if (compactBuffer) 36 else 48

  val io = IO(new Bundle {
    val settings = Input(new Settings)
    /** Scanlines may be drawn: a source line spans more than one screen row. */
    val scanlinesAllowed = Input(Bool())
    /** The scan order: down each screen column (the LCD), or (low) along each row (HDMI). */
    val columnMajor = Input(Bool())
    val in = Input(new Pixel(phaseBits, colorBits))
    /** The pixel's color, [[Crt.Latency]] cycles later. */
    val out = Output(ColorRGB(8, 8, 8))
  })

  def channels(c: ColorRGB): Seq[UInt] = Seq(c.r, c.g, c.b)
  /** `x` from the input, delayed to stage `n`. */
  def delayed[T <: Data](x: T, n: Int): T = ShiftRegister(x, n)
  def expand8(c: UInt): UInt = colorBits match {
    case 8 => c
    case 6 => Cat(c, c(5, 4))
    case 5 => Cat(c, c(4, 2))
  }
  def brightnessFromLight(l: UInt): UInt = {
    val t = BrightnessThresholds.map(_.U(LinearBits.W))
    val b3 = l >= t(7)
    val b2 = l >= Mux(b3, t(11), t(3))
    val b1 = l >= MuxLookup(Cat(b3, b2), t(1))(Seq(0.U -> t(1), 1.U -> t(5), 2.U -> t(9), 3.U -> t(13)))
    val b0 = l >= MuxLookup(Cat(b3, b2, b1), t(0))(Seq(
      0.U -> t(0), 1.U -> t(2), 2.U -> t(4), 3.U -> t(6),
      4.U -> t(8), 5.U -> t(10), 6.U -> t(12), 7.U -> t(14),
    ))
    Cat(b3, b2, b1, b0)
  }

  val strength = Mux(io.scanlinesAllowed, io.settings.scanlines, 0.U)
  val maskColumn = Mux(io.settings.maskPattern === 1.U, io.in.column(0), io.in.column % 3.U)
  val maskWeights = VecInit(MaskWeights.flatten.flatten.map(ws => VecInit(ws.map(_.U(10.W)))))
  val maskWeight = maskWeights(Cat(io.settings.maskPattern, maskColumn(1, 0), io.settings.mask))

  // Buffer across the scan: column-major, a row's pixel pair (`RowPixels`);
  // row-major, a column's previous-line pixel (`BeamPixel`, or its 36-bit
  // linear light when `compactBuffer` is set).
  val buffer = SRAM(
    bufferEntries,
    UInt(bufferWidth.W),
    readPortClocks = Seq(clock),
    writePortClocks = Seq(clock),
    readwritePortClocks = Seq(),
  )
  buffer.readPorts(0).enable := true.B

  // Stage 1: the source pixel to the left (previous one, or the stored
  // current one, if a source column starts here): column-major, the row's
  // pixels from the buffer; row-major, the last pixel's.
  val color1 = RegNext(io.in.color)
  val row1 = RegNext(io.in.row)
  val columnStart1 = RegNext(io.in.columnStart)
  val blurWeight1 = RegNext(Mux(io.settings.blur === 1.U, io.in.columnWeight, 256.U(9.W)))
  val lastPixels = Reg(new RowPixels(colorBits))
  val rowPixelsWidth = (new RowPixels(colorBits)).getWidth
  val stored = Mux(io.columnMajor, buffer.readPorts(0).data(rowPixelsWidth - 1, 0).asTypeOf(new RowPixels(colorBits)), lastPixels)
  // (Black in the blanking, as the pixels there are: column-major, the
  // buffer's address is the row's low bits.)
  val left1 = Mux(row1 >= Rows.U, 0.U.asTypeOf(stored.current), Mux(columnStart1, stored.current, stored.previous))
  val pixels1 = Wire(new RowPixels(colorBits))
  pixels1.previous := left1
  pixels1.current := color1
  lastPixels := pixels1

  // Stage 2: into linear light.
  val toLinear = VecInit(Seq.tabulate(1 << colorBits)(c => ToLinear(expandChannel(c, colorBits)).U(LinearBits.W)))
  def linePixel(c: ColorRGB): LinePixel = {
    val p = Wire(new LinePixel)
    p.light := VecInit(channels(c).map(toLinear(_)))
    p.value := VecInit(channels(c).map(expand8))
    p
  }
  val current2 = RegNext(linePixel(color1))
  val left2 = RegNext(linePixel(left1))
  val blurWeight2 = RegNext(blurWeight1)

  // Stage 3: the two source columns blended, in light, and in value (for
  // the beams' widths).
  def blend(left: UInt, current: UInt, width: Int): UInt =
    ((left * (256.U - blurWeight2) +& current * blurWeight2) >> 8)(width - 1, 0)
  val pixel3 = Reg(new LinePixel)
  for (i <- 0 until 3) {
    pixel3.light(i) := blend(left2.light(i), current2.light(i), LinearBits)
    pixel3.value(i) := blend(left2.value(i), current2.value(i), 8)
  }
  def brightness(value: UInt): UInt = value(7, 8 - BrightnessBits)
  val beam3 = Wire(new BeamPixel)
  beam3.light := pixel3.light
  beam3.brightness := VecInit(pixel3.value.map(brightness))
  val lineStart3 = delayed(io.in.lineStart, 3)
  // Row-major: the previous line's pixel in this column, from the other
  // half of the buffer.
  val lineParity2 = delayed(io.in.lineParity, 2)
  val column2 = delayed(io.in.column, 2)
  val lineParity3 = delayed(io.in.lineParity, 3)
  val column3 = delayed(io.in.column, 3)
  val kept3 = column3 < columns.U
  val above3 = Wire(new BeamPixel)
  if (compactBuffer) {
    val aboveLight3 = Mux(kept3, buffer.readPorts(0).data, 0.U).asTypeOf(Vec(3, UInt(LinearBits.W)))
    above3.light := aboveLight3
    above3.brightness := VecInit(aboveLight3.map(brightnessFromLight))
  } else {
    above3 := Mux(kept3, buffer.readPorts(0).data, 0.U).asTypeOf(new BeamPixel)
  }

  // The buffer's port, by scan order.
  when (io.columnMajor) {
    buffer.readPorts(0).address := io.in.row(8, 0)
    buffer.writePorts(0).enable := row1 < Rows.U
    buffer.writePorts(0).address := row1(8, 0)
    buffer.writePorts(0).data := pixels1.asUInt.pad(bufferWidth)
  } .otherwise {
    buffer.readPorts(0).address := Cat(~lineParity2, column2(log2Ceil(columns) - 1, 0))
    buffer.writePorts(0).enable := kept3
    buffer.writePorts(0).address := Cat(lineParity3, column3(log2Ceil(columns) - 1, 0))
    buffer.writePorts(0).data := (if (compactBuffer) beam3.light.asUInt else beam3.asUInt)
  }

  // Stage 4: the previous source line's pixel: column-major, the last one
  // when a line starts, kept for the rest of it; row-major, from the buffer.
  val last = RegNext(beam3)
  val previousLine = Reg(new BeamPixel)
  when (lineStart3) {
    previousLine := last
  }
  val current4 = RegNext(beam3)
  val previous4 = RegNext(Mux(io.columnMajor, Mux(lineStart3, last, previousLine), above3))
  val phase4 = delayed(io.in.phase, 4)
  val strength4 = delayed(strength, 4)

  val lineWeight4 = delayed(io.in.lineWeight, 4)

  // Stage 5: the beams' weights, by their lines' brightness (ROMs, from the
  // registers above); without scanlines, the lines' own weights.
  val currentWeights = VecInit(beamWeights(previous = false, tablePhases).flatten.flatten.map(_.U(9.W)))
  val previousWeights = VecInit(beamWeights(previous = true, tablePhases).flatten.flatten.map(_.U(9.W)))
  val noBeams4 = strength4 === 0.U
  val currentWeight5 = current4.brightness.map(b =>
    RegNext(Mux(noBeams4, lineWeight4, currentWeights(Cat(strength4, phase4, b)))))
  val previousWeight5 = previous4.brightness.map(b =>
    RegNext(Mux(noBeams4, 256.U - lineWeight4, previousWeights(Cat(strength4, phase4, b)))))
  val current5 = RegNext(current4.light)
  val previous5 = RegNext(previous4.light)

  // Stage 6: the beams (a row's weights add up to 256 at most).
  val beams6 = (0 until 3).map { i =>
    RegNext(((current5(i) * currentWeight5(i) +& previous5(i) * previousWeight5(i)) >> 8)(LinearBits - 1, 0))
  }
  val maskWeight6 = delayed(maskWeight, 6)

  // Stage 7: the mask, clipped at full light.
  val masked7 = beams6.zip(maskWeight6).map { case (l, w) =>
    val x = (l * w) >> 8
    RegNext(Mux(x > LinearMax.U, LinearMax.U, x(LinearBits - 1, 0)))
  }

  // Stage 8: back to 8-bit values.
  val out8 = if (piecewiseGamma) {
    val exactLow = VecInit(GammaExactLow.map(_.U(8.W)))
    val segBase = VecInit(GammaSegBaseQ4.map(_.U(12.W)))
    val segDelta = VecInit(GammaSegDeltaQ4.map(_.U(8.W)))
    masked7.map { l =>
      val seg = l(11, 5)
      val frac = l(4, 0)
      val y = ((segBase(seg) << 5) +& (segDelta(seg) * frac) +& 256.U) >> 9
      val clamped = Mux(y > 255.U, 255.U(8.W), y(7, 0))
      RegNext(Mux(l < 64.U, exactLow(l(5, 0)), clamped))
    }
  } else {
    val toGamma = VecInit(ToGamma.map(_.U(8.W)))
    masked7.map(l => RegNext(toGamma(l)))
  }
  io.out.r := out8(0)
  io.out.g := out8(1)
  io.out.b := out8(2)
}
