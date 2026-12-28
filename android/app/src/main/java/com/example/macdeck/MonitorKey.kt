package com.example.macdeck

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Path
import android.graphics.Typeface
import androidx.core.graphics.createBitmap
import kotlin.math.abs
import kotlin.math.roundToInt
import kotlin.math.sqrt

// Native Hardware Monitor sends its whole chart as a JPEG. Use its actual history
// and accept a percentage only if the glyphs and the graph endpoint agree.
internal class MonitorKey(private val n: Int, sheet: Bitmap) {
    private val height = n / 4
    private val samples = IntArray(sheet.width * sheet.height)
    private val frame = IntArray(n * n)
    private val ink = IntArray(n * n)
    private var header: IntArray? = null
    private fun peak(c: Int) = maxOf(Color.red(c), Color.green(c), Color.blue(c))

    init {
        require((n == 72 || n == 96) && sheet.width == n * 5 && sheet.height == height * 21)
        sheet.getPixels(samples, 0, sheet.width, 0, 0, sheet.width, sheet.height)
        for (i in samples.indices) samples[i] = (peak(samples[i]) - 26).coerceAtLeast(0)
    }

    internal fun percentage(pixels: IntArray, endpoint: Int): Int? {
        val top = (n * 20 + 72) / 144
        // JPEG retains fine edges in luma even when red and orange chroma are subsampled.
        var brightest = 0
        for (i in (top - 1) * n until (top + height + 1) * n) {
            val c = pixels[i]
            val y = (77 * Color.red(c) + 150 * Color.green(c) + 29 * Color.blue(c)) shr 8
            ink[i] = (y - 26).coerceAtLeast(0)
            brightest = maxOf(brightest, ink[i])
        }
        if (brightest < 64) return null
        var best = 1.0
        var second = 1.0
        var number = -1
        for (value in 0..100) {
            val start = value / 5 * height * n * 5 + value % 5 * n
            var score = 1.0
            // JPEG resampling and font hinting can move the numeral by a pixel or two.
            for (dy in -1..1) for (dx in -2..2) {
                var dot = 0
                var observed = 0
                var expected = 0
                for (y in 0 until height) {
                    val row = (top + dy + y) * n + dx
                    val ref = start + y * n * 5
                    for (x in n / 7 until n - n / 7) {
                        val a = ink[row + x]
                        val b = samples[ref + x]
                        dot += a * b
                        observed += a * a
                        expected += b * b
                    }
                }
                if (dot > 0) score = minOf(score, 1.0 - dot / sqrt(observed.toDouble() * expected))
            }
            if (score < best) {
                second = best
                best = score
                number = value
            } else second = minOf(second, score)
        }
        return number.takeIf { best < 0.09 && second - best > 0.009 && abs(it - endpoint) <= 5 }
    }

    fun render(raw: Bitmap): Bitmap? {
        raw.getPixels(frame, 0, n, 0, 0, n, n)
        frame.reverse()
        val head = frame.copyOf(n * (n * 14 / 100))
        header?.let { old ->
            if (head.indices.count { abs(peak(head[it]) - peak(old[it])) > 80 } > n / 4) return null
        }
        val chart = Path()
        val scale = 144f / n
        var end = 0f
        for (x in (17 / scale).toInt()..(127 / scale).toInt()) {
            var weight = 0
            var sum = 0
            for (y in (67 / scale).toInt()..(132 / scale).toInt()) {
                val ink = (peak(frame[y * n + x]) - 93).coerceAtLeast(0)
                sum += y * ink
                weight += ink
            }
            if (weight == 0) return null
            end = (sum.toFloat() / weight + .5f) * scale
            if (chart.isEmpty) chart.moveTo(17f, end) else chart.lineTo((x + .5f) * scale, end)
        }
        val value = percentage(frame, ((130 - end) * 100 / 60).roundToInt()) ?: return null
        val signal = frame[(n * (n / 6) until n * (n / 3)).maxBy { peak(frame[it]) }]
        val color = when {
            Color.green(signal) > Color.red(signal) -> 0xff44ff44.toInt()
            Color.green(signal) > 120 -> 0xffffaa00.toInt()
            else -> 0xffff4444.toInt()
        }
        header = head
        val bitmap = createBitmap(432, 432)
        val canvas = Canvas(bitmap)
        canvas.scale(3f, 3f)
        canvas.drawColor(0xff1a1a1a.toInt())
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            this.color = color
            textAlign = Paint.Align.CENTER
            textSize = 36f
            typeface = Typeface.DEFAULT_BOLD
        }
        canvas.drawText("$value%", 72f, 51f, paint)
        paint.style = Paint.Style.STROKE
        paint.strokeWidth = 2.5f
        paint.strokeJoin = Paint.Join.ROUND
        paint.strokeCap = Paint.Cap.ROUND
        canvas.drawPath(chart, paint)
        chart.lineTo(127f, 130f)
        chart.lineTo(17f, 130f)
        chart.close()
        paint.style = Paint.Style.FILL
        paint.alpha = 60
        canvas.drawPath(chart, paint)
        return bitmap
    }
}
