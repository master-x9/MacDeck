package com.example.macdeck

import android.graphics.*
import android.os.Build
import android.util.Base64
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.test.platform.app.InstrumentationRegistry
import java.io.ByteArrayOutputStream
import org.junit.Rule
import org.junit.Test

class KeypadRenderTest {
    @get:Rule val compose = createComposeRule()

    @Test fun render() {
        if (Build.VERSION.SDK_INT < 26 || InstrumentationRegistry.getArguments().getString("render") != "1") return
        val labels = listOf("Mic", "Video", "Share", "Record", "Live", "Previous", "Play", "Next", "Volume", "Mute", "Edit", "Search", "Focus", "Mail", "Home")
        val glyphs = listOf("M", "V", "↑", "●", "◎", "◀", "▶", "▶▶", "+", "−", "✎", "⌕", "☾", "✉", "⌂")
        val panel = mutableStateOf(DeckDisplay(DeckModel.MK2))
        compose.setContent {
            DeviceSurface(panel.value, panel.value.model.rows, panel.value.model == DeckModel.MK2, "", true, {}, {}, {}, true)
        }
        for (model in DeckModel.entries) {
            val display = DeckDisplay(model)
            val n = model.pixels
            val keys = List(model.keys) { slot ->
                val bitmap = Bitmap.createBitmap(432,432,Bitmap.Config.ARGB_8888)
                val canvas = Canvas(bitmap)
                val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                    textSize = if (slot == 7) 120f else 164f
                    textAlign = Paint.Align.CENTER
                    color = Color.WHITE
                }
                val app = slot < 2
                if (app) {
                    paint.color = if (slot == 0) 0xff268ff5.toInt() else 0xffef6045.toInt()
                    canvas.drawRoundRect(32f,32f,400f,400f,82f,82f,paint)
                    paint.color = Color.WHITE
                } else if (model == DeckModel.MK2) {
                    canvas.drawColor(if (slot == 6) 0xff14734a.toInt() else 0xff101113.toInt())
                }
                val y = if (model == DeckModel.NEO || app) 216f else 181f
                canvas.drawText(glyphs[slot],216f,y - (paint.descent()+paint.ascent())/2,paint)
                val tiny = Bitmap.createBitmap(n,n,Bitmap.Config.ARGB_8888)
                Canvas(tiny).apply {
                    rotate(180f,n/2f,n/2f)
                    drawBitmap(bitmap,null,Rect(0,0,n,n),Paint(Paint.FILTER_BITMAP_FLAG))
                }
                val jpeg = ByteArrayOutputStream().apply { tiny.compress(Bitmap.CompressFormat.JPEG,94,this) }
                display.draw(DeckImages.Region(slot,n,n),jpeg.toByteArray())
                val png = ByteArrayOutputStream().apply { bitmap.compress(Bitmap.CompressFormat.PNG,100,this) }
                StreamDeckArtwork(slot,Base64.encodeToString(png.toByteArray(),Base64.NO_WRAP),labels[slot],10, appIcon = app)
            }
            if (model == DeckModel.NEO) {
                val strip = Bitmap.createBitmap(248,58,Bitmap.Config.ARGB_8888)
                Canvas(strip).apply {
                    rotate(180f,124f,29f)
                    drawColor(Color.BLACK)
                    drawText("03:09",124f,41f,Paint(Paint.ANTI_ALIAS_FLAG).apply {
                        color = Color.WHITE
                        textAlign = Paint.Align.CENTER
                        typeface = Typeface.MONOSPACE
                        textSize = 32f
                    })
                }
                display.tiles.last().value = strip
            }
            display.applyArtwork(KeyArtwork(display.revision, keys))
            check(display.faces.all { it.value?.bitmap?.width == 432 })
            compose.runOnIdle { panel.value = display }
            compose.waitForIdle()
            fun capture(suffix: String): Bitmap {
                val image = compose.onRoot().captureToImage().asAndroidBitmap()
                InstrumentationRegistry.getInstrumentation().targetContext.openFileOutput(model.name + suffix + ".png",0).use {
                    check(image.compress(Bitmap.CompressFormat.PNG,100,it))
                }
                return image
            }
            val resting = capture("")
            if (model == DeckModel.NEO) {
                val clock = compose.onNodeWithContentDescription("Stream Deck display").fetchSemanticsNode().boundsInRoot
                check(clock.width in clock.height * 3f..clock.height * 4f)
            }
            val key = compose.onNodeWithContentDescription("Stream Deck key 1")
            val bounds = key.fetchSemanticsNode().boundsInRoot
            check(bounds.width >= resting.height * if (model == DeckModel.NEO) .33f else .28f)
            key.performTouchInput { down(center) }
            compose.waitForIdle()
            val pressed = capture("-down")
            key.performTouchInput { up() }
            check(!pressed.sameAs(resting))
            check(display.events.tryReceive().getOrNull() == 1 && display.events.tryReceive().getOrNull() == 0)
            check(display.events.tryReceive().isFailure)
        }
    }
}
