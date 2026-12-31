package com.example.macdeck

import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Typeface
import android.os.Build
import android.os.SystemClock
import android.view.HapticFeedbackConstants
import android.view.SoundEffectConstants
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.animation.core.spring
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
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.drawIntoCanvas
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.*
import androidx.compose.ui.unit.dp
import androidx.core.graphics.toColorInt
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

@Composable
private fun Modifier.deviceInput(panel: DeckDisplay, slot: Int, label: String, enabled: Boolean = true): Modifier {
    if (!enabled) return this
    val view = LocalView.current
    val scope = rememberCoroutineScope()
    var pressed by remember(panel, slot) { mutableStateOf(false) }
    var release by remember(panel, slot) { mutableStateOf<Job?>(null) }
    val travel = animateFloatAsState(if (pressed) 1f else 0f,
        if (pressed) tween(42) else spring(dampingRatio = .74f, stiffness = 960f), label = "Key travel")
    fun push(): Long {
        release?.cancel()
        pressed = true
        panel.key(slot, true)
        view.playSoundEffect(SoundEffectConstants.CLICK)
        view.performHapticFeedback(if (Build.VERSION.SDK_INT >= 30) HapticFeedbackConstants.CONFIRM
            else HapticFeedbackConstants.VIRTUAL_KEY)
        return SystemClock.uptimeMillis()
    }
    fun lift(start: Long) {
        panel.key(slot, false)
        // Even a tap shorter than one frame must depress the cap. Never delay the key-up report.
        val remaining = 72L - (SystemClock.uptimeMillis() - start)
        if (remaining <= 0L) pressed = false
        else release = scope.launch {
            delay(remaining)
            pressed = false
        }
    }
    val key = slot < panel.model.keys
    val shape = remember { RoundedCornerShape(18) }
    return semantics {
        role = Role.Button
        contentDescription = label
        onClick {
            lift(push())
            true
        }
    }.pointerInput(panel, slot) {
        awaitEachGesture {
            val down = awaitFirstDown()
            down.consume()
            val start = push()
            try {
                while (true) {
                    val change = awaitPointerEvent().changes.firstOrNull { it.id == down.id } ?: break
                    change.consume()
                    if (!change.pressed || change.position.x !in 0f..size.width.toFloat() ||
                        change.position.y !in 0f..size.height.toFloat()) break
                }
            } finally {
                lift(start)
            }
        }
    }.then(if (key) Modifier.background(Color(0xff08090b), shape) else Modifier)
        .graphicsLayer {
            val depth = travel.value.coerceIn(0f, 1f)
            scaleX = 1f - depth * if (key) .055f else .12f
            scaleY = scaleX
            translationY = minOf(size.height * .024f, 3.5.dp.toPx()) * depth
            if (key) {
                this.shape = shape
                shadowElevation = (1f - depth) * 5.dp.toPx()
            }
        }.drawWithCache {
            val shade = Brush.verticalGradient(listOf(Color(0x6b000000), Color(0x19000000), Color(0x28000000)))
            onDrawWithContent {
                drawContent()
                val depth = travel.value
                if (key && depth > 0f) drawRoundRect(shade, alpha = depth,
                    cornerRadius = CornerRadius(size.minDimension * .18f))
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
            face.appIcon -> factor * if (showNames && title != null) .68f else .78f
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
    Box(input.background(Color(0xff07090c), rim),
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
        val arrow = maxOf(48.dp, maxWidth * .155f)
        val glyph = Modifier.size((maxHeight * .32f).coerceIn(20.dp, 40.dp))
        val ink = Color(0xff142039)
        val strip = RoundedCornerShape(24)
        val ratio = 248f / 58f
        val displayWidth = minOf(maxHeight * .84f * ratio, (maxWidth - arrow * 2).coerceAtLeast(0.dp))
        Row(Modifier.fillMaxSize(), horizontalArrangement = Arrangement.SpaceBetween,
            verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.width(arrow).fillMaxHeight().deviceInput(panel, 8, "Previous Stream Deck page", enabled), Alignment.Center) {
                Icon(Icons.AutoMirrored.Filled.ArrowBack, null, glyph, tint = ink)
            }
            Box(Modifier.width(displayWidth).fillMaxHeight()
                .semantics { contentDescription = "Stream Deck display" }
                .clickable(enabled, onClickLabel = "Choose key layout", role = Role.Button, onClick = onLayout),
                Alignment.Center) {
                Box(Modifier.fillMaxWidth().aspectRatio(ratio).clip(strip)
                    .background(Color(0xff101820)).border(1.dp, Color(0xff495565), strip), Alignment.Center) {
                    if (panel.tiles.last().value != null) DeviceImage(panel, panel.model.keys)
                    else {
                        val context = LocalContext.current
                        val time by produceState("", context) {
                            while (true) {
                                val now = System.currentTimeMillis()
                                value = android.text.format.DateFormat.getTimeFormat(context).format(java.util.Date(now))
                                delay(60_000L - now % 60_000L)
                            }
                        }
                        val size = with(LocalDensity.current) { (displayWidth * .12f).toSp() }
                        Text(time, fontFamily = FontFamily.Monospace, fontSize = size,
                            color = Color.White.copy(alpha = panel.brightness), maxLines = 1)
                    }
                }
            }
            Box(Modifier.width(arrow).fillMaxHeight().deviceInput(panel, 9, "Next Stream Deck page", enabled), Alignment.Center) {
                Icon(Icons.AutoMirrored.Filled.ArrowForward, null, glyph, tint = ink)
            }
        }
    }
}
