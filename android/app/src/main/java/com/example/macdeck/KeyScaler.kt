package com.example.macdeck

import android.graphics.Bitmap
import android.graphics.Color

// Keep photography smooth. For high-contrast gauges and glyphs, refine edges at 4×
// without guessing a digit or substituting a different computer reading.
internal class KeyScaler(private val side: Int) {
    private val maxWidth = if (side <= 96) 4 * side else 2 * side
    private val pixels = IntArray(maxWidth * maxWidth)
    private val rows = IntArray(pixels.size / 2)
    private val levels = ByteArray(pixels.size)

    @Synchronized fun scale(image: Bitmap): Bitmap {
        require(image.width == side && image.height == side)
        image.getPixels(pixels, 0, side, 0, 0, side, side)
        // Filter transparent logos in premultiplied space to avoid dark outlines.
        val translucent = image.hasAlpha() && (0 until side * side).any { Color.alpha(pixels[it]) < 255 }
        if (translucent) for (i in 0 until side * side) {
            val c = pixels[i]
            val alpha = Color.alpha(c)
            pixels[i] = Color.argb(alpha, Color.red(c) * alpha / 255, Color.green(c) * alpha / 255, Color.blue(c) * alpha / 255)
        }
        var dark = 0
        var bright = 0
        var edges = 0
        // A white label on a saturated background can have identical peak brightness.
        if (side <= 96) {
            for (i in side + 1 until side * side step 3) {
                val level = luma(pixels[i])
                if (level <= 45) dark++
                if (level >= 140) bright++
                if (kotlin.math.abs(level - luma(pixels[i - side])) > 80 ||
                    kotlin.math.abs(level - luma(pixels[i - 1])) > 80) edges++
            }
        }
        var width = side
        expandAndTranspose(pixels, rows, width, width)
        expandAndTranspose(rows, pixels, width, width * 2)
        width *= 2
        if (translucent) {
            for (i in 0 until width * width) {
                val c = pixels[i]
                val alpha = Color.alpha(c)
                if (alpha == 255) continue
                pixels[i] = if (alpha == 0) 0 else Color.argb(alpha,
                    minOf(255, Color.red(c) * 255 / alpha), minOf(255, Color.green(c) * 255 / alpha),
                    minOf(255, Color.blue(c) * 255 / alpha))
            }
        } else if (edges > side / 2 || dark * 5 > side * side && bright > side / 3) {
            expandAndTranspose(pixels, rows, width, width)
            expandAndTranspose(rows, pixels, width, width * 2)
            width *= 2
            sharpen(width)
        }
        return Bitmap.createBitmap(pixels, width, width, Bitmap.Config.ARGB_8888)
    }

    private fun luma(c: Int) = (77 * Color.red(c) + 150 * Color.green(c) + 29 * Color.blue(c)) shr 8

    private fun sharpen(width: Int) {
        for (i in pixels.indices) levels[i] = luma(pixels[i]).toByte()
        fun level(index: Int) = levels[index].toInt() and 255
        for (y in 3 until width - 3) {
            val row = y * width
            for (i in row + 3 until row + width - 3) {
                val v = level(i)
                val l = level(i - 3)
                val r = level(i + 3)
                val t = level(i - 3 * width)
                val b = level(i + 3 * width)
                val low = minOf(minOf(l, r), minOf(t, b))
                val high = maxOf(maxOf(l, r), maxOf(t, b))
                if (high - low < 72 || v <= low || v >= high) continue
                val delta = (2 * v - (l + r + t + b) / 4).coerceIn(low, high) - v
                val c = pixels[i]
                pixels[i] = Color.rgb((Color.red(c) + delta).coerceIn(0, 255),
                    (Color.green(c) + delta).coerceIn(0, 255), (Color.blue(c) + delta).coerceIn(0, 255))
            }
        }
    }

    private fun expandAndTranspose(src: IntArray, dst: IntArray, side: Int, height: Int) {
        for (y in 0 until height) {
            val base = y * side
            for (x in 0 until side) {
                val left = src[base + (x - 1).coerceAtLeast(0)]
                val center = src[base + x]
                val right = src[base + (x + 1).coerceAtMost(side - 1)]
                val index = 2 * x * height + y
                dst[index] = quarter(right, center, left, src[base + (x - 2).coerceAtLeast(0)])
                dst[index + height] = quarter(left, center, right, src[base + (x + 2).coerceAtMost(side - 1)])
            }
        }
    }

    // Slightly sharpen the quarter-pixel samples to compensate for JPEG and the final bilinear fit.
    private fun quarter(a: Int, b: Int, c: Int, d: Int): Int {
        if (a == b && b == c && c == d) return b
        fun channel(shift: Int): Int {
            val sum = -13 * (a ushr shift and 255) + 119 * (b ushr shift and 255) +
                27 * (c ushr shift and 255) - 5 * (d ushr shift and 255)
            return ((sum + 64) shr 7).coerceIn(0, 255)
        }
        val alpha = if ((a and b and c and d) ushr 24 == 255) 255 else channel(24)
        return Color.argb(alpha, channel(16), channel(8), channel(0))
    }
}
