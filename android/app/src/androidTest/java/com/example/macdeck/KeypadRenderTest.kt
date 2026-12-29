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
        val panel = mutableStateOf(DeckDisplay(DeckModel.CLASSIC))
        compose.setContent {
            DeviceSurface(panel.value, panel.value.model.rows, true, "", true, {}, {}, {}, true)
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
                canvas.drawColor(if (slot == 6) 0xff14734a.toInt() else 0xff101113.toInt())
                canvas.drawText(glyphs[slot],216f,181f - (paint.descent()+paint.ascent())/2,paint)
                val tiny = Bitmap.createBitmap(n,n,Bitmap.Config.ARGB_8888)
                Canvas(tiny).apply {
                    rotate(180f,n/2f,n/2f)
                    drawBitmap(bitmap,null,Rect(0,0,n,n),Paint(Paint.FILTER_BITMAP_FLAG))
                }
                val jpeg = ByteArrayOutputStream().apply { tiny.compress(Bitmap.CompressFormat.JPEG,94,this) }
                display.draw(DeckImages.Region(slot,n,n),jpeg.toByteArray())
                val png = ByteArrayOutputStream().apply { bitmap.compress(Bitmap.CompressFormat.PNG,100,this) }
                StreamDeckArtwork(slot,Base64.encodeToString(png.toByteArray(),Base64.NO_WRAP),labels[slot],10)
            }
            display.applyArtwork(KeyArtwork(display.revision, keys))
            check(display.faces.all { it.value?.bitmap?.width == 432 })
            compose.runOnIdle { panel.value = display }
            compose.waitForIdle()
            val image = compose.onRoot().captureToImage().asAndroidBitmap()
            InstrumentationRegistry.getInstrumentation().targetContext.openFileOutput(model.name + ".png",0).use {
                check(image.compress(Bitmap.CompressFormat.PNG,100,it))
            }
        }
    }
}
