package net.gamebub.framework.interface

import chisel3._
import lib.video.ColorRGB

object VideoFilterScalerV0 {
  /** Display clock cycles from a frame position (`frameX`, `frameY`) to that pixel in `dataIn`: the frame buffer's read. */
  val ReadLatency = 3
}

/**
 * A video filter that scales the frame itself, for pictures the framework's
 * whole-number scaling does not make (another aspect ratio, interpolation)
 * and effects drawn across the scaled picture (scanlines, a CRT's mask): the
 * framework keeps the core's frame ([[VideoV0]]) and scans the screen, one
 * pixel per display clock cycle, and for each screen pixel the core names
 * the frame pixel to read, then turns that pixel into the color shown.
 *
 * Screen coordinates `(x, y)` are in landscape orientation, 0 <= x <
 * `screenWidth`, 0 <= y < `screenHeight`, outside that range in the blanking
 * (10-bit counters that wrap), with the display revision's screen offset
 * already applied. The screen pixel's color is shown `latency` cycles after
 * its position: the core gives the frame position (`frameX`, `frameY`) some
 * cycles after it, the framework reads that pixel and gives it in `dataIn`
 * [[VideoFilterScalerV0.ReadLatency]] cycles later, and the core's color
 * (`dataOut`) is shown the rest of the `latency` later.
 *
 * The core draws all of the screen, its border too: the framework shows
 * `dataOut` everywhere (and its overlay, the menus, on top).
 */
class VideoFilterScalerV0(
  /// Color depth of the input video (red channel), must match Video interface
  val colorInDepthR: Int,
  /// Color depth of the input video (green channel), must match Video interface
  val colorInDepthG: Int,
  /// Color depth of the input video (blue channel), must match Video interface
  val colorInDepthB: Int,
  /// Display clock cycles from a screen position (`x`, `y`) to its color (`dataOut`)
  val latency: Int,
) extends Bundle {
  /** The display clock: everything here is in its domain. */
  val clock = Input(Clock())
  val reset = Input(Reset())

  val x = Input(UInt(10.W))
  val y = Input(UInt(10.W))
  val screenWidth = Input(UInt(10.W))
  val screenHeight = Input(UInt(10.W))
  val columnMajor = Input(Bool())
  val hdmi = Input(Bool())

  /** The frame pixel to show at a screen position. */
  val frameX = Output(UInt(10.W))
  val frameY = Output(UInt(10.W))
  /** The frame pixel at (`frameX`, `frameY`), [[VideoFilterScalerV0.ReadLatency]] cycles after it. */
  val dataIn = Input(ColorRGB(colorInDepthR, colorInDepthG, colorInDepthB))

  val dataOut = Output(ColorRGB(8))
}
