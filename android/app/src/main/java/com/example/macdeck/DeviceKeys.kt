package com.example.macdeck

import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Typeface
import android.view.HapticFeedbackConstants
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.ArrowForward
import androidx.compose.material3.Text
import androidx.compose.material3.Icon
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.BiasAlignment
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.*
import androidx.compose.ui.unit.dp
import androidx.core.graphics.toColorInt

@Composable
private fun Modifier.deviceInput(panel: DeckDisplay, slot: Int, label: String, enabled: Boolean = true): Modifier {
    if (!enabled) return this
    var pressed by remember(panel, slot) { mutableStateOf(false) }
    val view = LocalView.current
    val travel = animateFloatAsState(if (pressed) 1f else 0f, tween(if (pressed) 45 else 135), label = "Key travel")
    return graphicsLayer {
        scaleX = 1f - .046f * travel.value
        scaleY = scaleX
        translationY = 1.5.dp.toPx() * travel.value
    }.drawWithCache {
        val radius = CornerRadius(size.minDimension * .16f)
        val edge = 1.dp.toPx()
        val outline = Stroke(1.4.dp.toPx())
        onDrawWithContent {
            drawContent()
            val depth = travel.value
            if (depth > 0f) {
                drawRoundRect(Color.White.copy(alpha = .1f * depth), cornerRadius = radius)
                drawRoundRect(Color.White.copy(alpha = .8f * depth), Offset(edge, edge),
                    Size(size.width - 2 * edge, size.height - 2 * edge), radius, style = outline)
            }
        }
    }.semantics {
        role = Role.Button
        contentDescription = label
        onClick {
            panel.key(slot, true)
            panel.key(slot, false)
            true
        }
    }.pointerInput(panel, slot) {
        awaitEachGesture {
            val down = awaitFirstDown()
            down.consume()
            pressed = true
            view.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY)
            panel.key(slot, true)
            try {
                while (true) {
                    val change = awaitPointerEvent().changes.firstOrNull { it.id == down.id } ?: break
                    change.consume()
                    if (!change.pressed || change.position.x !in 0f..size.width.toFloat() ||
                        change.position.y !in 0f..size.height.toFloat()) break
                }
            } finally {
                pressed = false
                panel.key(slot, false)
            }
        }
    }
}

@Composable
private fun DeviceImage(panel: DeckDisplay, slot: Int, showNames: Boolean = false) {
    val face = panel.faces.getOrNull(slot)?.value
    val bitmap = face?.bitmap ?: panel.tiles[slot].value ?: return
    val title = face?.title?.takeIf { it.isNotBlank() }
    Spacer(Modifier.fillMaxSize().semantics { if (title != null) stateDescription = title }.drawWithCache {
        val factor = minOf(size.width / bitmap.width, size.height / bitmap.height)
        val scale = when {
            face == null -> -factor
            face.appIcon -> factor * .68f
            face.overlay && face.background != null -> factor * .65f
            else -> factor
        }
        val transform = Matrix().apply {
            setScale(scale, scale)
            postTranslate((size.width - bitmap.width * scale) / 2, (size.height - bitmap.height * scale) / 2)
        }
        val cover = if (face?.overlay == true) face.background ?: panel.tiles[slot].value else null
        val coverTransform = cover?.let {
            Matrix().apply {
                if (face?.background != null) setScale(size.width / it.width, size.height / it.height)
                else {
                    setScale(-size.width / it.width, -size.height / it.height)
                    postTranslate(size.width, size.height)
                }
            }
        }
        val paint = Paint(Paint.FILTER_BITMAP_FLAG or Paint.ANTI_ALIAS_FLAG).apply {
            alpha = if (cover != null) 255 else (255 * panel.brightness).toInt()
        }
        val lines = if (showNames && title != null) title.lines().take(5) else emptyList()
        val label = if (lines.isEmpty() || face == null) null else Paint(Paint.ANTI_ALIAS_FLAG).apply {
            typeface = if (face.monitor != null) Typeface.DEFAULT_BOLD else Typeface.create("sans-serif-medium", Typeface.NORMAL)
            textAlign = Paint.Align.CENTER
            color = runCatching { face.color.toColorInt() }.getOrDefault(android.graphics.Color.WHITE)
            alpha = (255 * panel.brightness).toInt()
            textSize = minOf(size.width, size.height) * face.fontSize.coerceIn(7, 20) / 72f
            val width = lines.maxOf { measureText(it) }.coerceAtLeast(1f)
            textSize *= minOf(1f, size.width * .9f / width, size.height * .94f / (fontSpacing * lines.size))
            setShadowLayer(2f * density, 0f, density, 0x99000000.toInt())
        }
        onDrawBehind {
            drawIntoCanvas { canvas ->
                val composite = if (cover != null && coverTransform != null) {
                    val saved = if (panel.brightness < 1f) canvas.nativeCanvas.saveLayerAlpha(
                        0f, 0f, size.width, size.height, (255 * panel.brightness).toInt()) else null
                    canvas.nativeCanvas.drawBitmap(cover, coverTransform, paint)
                    // Cover the low-resolution glyph and keep the white vector legible on light artwork.
                    if (face?.background != null) drawCircle(Color(0xC0080808), radius = size.minDimension * .205f)
                    else drawCircle(Color(0xEE080808), radius = size.minDimension * .31f)
                    saved
                } else null
                canvas.nativeCanvas.drawBitmap(bitmap, transform, paint)
                if (composite != null) canvas.nativeCanvas.restoreToCount(composite)
                if (label != null) {
                    val height = label.descent() - label.ascent() + (lines.size - 1) * label.fontSpacing
                    val top = when (face?.alignment) {
                        "top" -> size.height * (if (face.monitor != null) .006f else .04f)
                        "bottom" -> size.height * .96f - height
                        else -> (size.height - height) / 2
                    }
                    lines.forEachIndexed { i, text ->
                        canvas.nativeCanvas.drawText(text, size.width / 2, top - label.ascent() + i * label.fontSpacing, label)
                    }
                }
            }
        }
    })
}

@Composable
internal fun DeviceKey(panel: DeckDisplay?, slot: Int, enabled: Boolean, showNames: Boolean, modifier: Modifier) {
    val rim = remember { RoundedCornerShape(18) }
    val lens = remember { RoundedCornerShape(16) }
    val graphite = remember { Brush.linearGradient(listOf(Color(0xff303135), Color(0xff1e1f22))) }
    val bevel = remember { Brush.verticalGradient(listOf(Color(0x66ffffff), Color(0x23ffffff), Color(0x12ffffff))) }
    val reflection = remember { Brush.verticalGradient(listOf(Color(0x1cffffff), Color(0x08ffffff), Color.Transparent)) }
    val input = if (panel == null) modifier else modifier.deviceInput(panel, slot, "Stream Deck key " + (slot + 1), enabled)
    Box(input.shadow(5.dp, rim, clip = false).background(Color(0xff07090c), rim),
        contentAlignment = BiasAlignment(0f, -.32f)) {
        Box(Modifier.fillMaxSize(.946f).clip(lens).background(graphite)) {
            if (panel != null) DeviceImage(panel, slot, showNames)
            Spacer(Modifier.matchParentSize().background(reflection).border(1.dp, bevel, lens))
        }
    }
}

@Composable
internal fun DeviceBar(panel: DeckDisplay, enabled: Boolean, onLayout: () -> Unit) {
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val arrow = maxOf(48.dp, maxWidth * .17f)
        val glyph = Modifier.size((maxHeight * .32f).coerceIn(20.dp, 40.dp))
        val ink = Color(0xff142039)
        val strip = RoundedCornerShape(24)
        val text = with(LocalDensity.current) { (maxHeight * .235f).coerceIn(12.dp, 32.dp).toSp() }
        Row(Modifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.width(arrow).fillMaxHeight().deviceInput(panel, 8, "Previous Stream Deck page", enabled), Alignment.Center) {
                Icon(Icons.AutoMirrored.Filled.ArrowBack, null, glyph, tint = ink)
            }
            Box(Modifier.weight(1f).fillMaxHeight()
                .semantics { contentDescription = "Stream Deck display" }
                .clickable(enabled, onClickLabel = "Choose key layout", role = Role.Button, onClick = onLayout),
                Alignment.Center) {
                val live = panel.tiles.last().value != null
                Box(Modifier.fillMaxWidth().fillMaxHeight(.59f).clip(strip)
                    .background(if (live) Color.Black else Color(0xff101820)), Alignment.Center) {
                    if (live) DeviceImage(panel, panel.model.keys)
                    else Text("Neo · 4 × 2", fontFamily = FontFamily.Monospace, fontSize = text,
                        color = Color.White, maxLines = 1)
                }
            }
            Box(Modifier.width(arrow).fillMaxHeight().deviceInput(panel, 9, "Next Stream Deck page", enabled), Alignment.Center) {
                Icon(Icons.AutoMirrored.Filled.ArrowForward, null, glyph, tint = ink)
            }
        }
    }
}
