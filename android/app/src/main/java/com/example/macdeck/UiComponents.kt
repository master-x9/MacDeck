package com.example.macdeck

import android.os.Build
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import kotlin.math.abs
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.text.style.TextAlign
import kotlin.math.roundToInt
import android.util.Base64
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.interaction.MutableInteractionSource
import androidx.compose.foundation.interaction.collectIsPressedAsState
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.*
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.graphics.vector.rememberVectorPainter
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil.ImageLoader
import coil.compose.AsyncImage
import coil.decode.GifDecoder
import coil.decode.ImageDecoderDecoder
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.withContext

private val directions = setOf("left", "right", "up", "down")
private val activeLight = Color(0xFF59E1BA)

@Composable
internal fun rememberDeckImages(): ImageLoader {
    val app = LocalContext.current.applicationContext
    val loader = remember(app) {
        ImageLoader.Builder(app).components {
            if (Build.VERSION.SDK_INT >= 28) add(ImageDecoderDecoder.Factory())
            else add(GifDecoder.Factory())
        }.build()
    }
    DisposableEffect(loader) { onDispose { loader.shutdown() } }
    return loader
}

@Composable
internal fun FullScreenGrid(
    page: DeckPage,
    gridRows: Int,
    images: ImageLoader,
    enabled: Boolean,
    onTileClick: (Int, DeckTile) -> Unit,
    modifier: Modifier = Modifier,
    onLevel: (Int, DeckTile, Int) -> Unit = { _, _, _ -> },
    onInput: (Int, DeckTile, KeyInput) -> Unit = { _, _, _ -> }
) {
    BoxWithConstraints(modifier.fillMaxSize().padding(8.dp), contentAlignment = Alignment.Center) {
        val portrait = maxHeight > maxWidth
        val columns = if (portrait) gridRows else 5
        val rows = if (portrait) 5 else gridRows
        val gap = (minOf(maxWidth, maxHeight) * 0.033f).coerceIn(6.dp, 16.dp)
        val width = (maxWidth - gap * (columns - 1)) / columns
        val height = (maxHeight - gap * (rows - 1)) / rows
        val side = minOf(width, height)
        val cellWidth = minOf(width, side * 1.48f)
        val cellHeight = minOf(height, side * 1.3f)
        Box(Modifier.size((cellWidth + gap) * columns - gap, (cellHeight + gap) * rows - gap)) {
            val cells = remember(columns, rows, page.tiles.map { it?.span ?: if (it != null) "single" else null }) {
                page.cells(columns, rows)
            }
            cells.forEach { cell ->
                val slot = cell.index
                val tile = page.tiles.getOrNull(slot)
                val size = Modifier.offset((cellWidth + gap) * (cell.position % columns), (cellHeight + gap) * (cell.position / columns))
                    .size((cellWidth + gap) * cell.width - gap, (cellHeight + gap) * cell.height - gap)
                if (tile == null) {
                    Box(size.background(Color(0xFF101216), RoundedCornerShape(side * 0.17f)))
                } else key(slot, tile.id, tile.tileType, tile.gestureLabels, tile.control) {
                    val contentSide = if (cell.width == 2 && cell.height == 2) side * 1.65f else side
                    GridTile(tile, contentSide, images, enabled, size,
                        { onLevel(slot, tile, it) }, { onInput(slot, tile, KeyInput(it)) }) {
                        onTileClick(slot, tile)
                    }
                }
            }
        }
    }
}

@Composable
private fun GridTile(
    tile: DeckTile, side: Dp, images: ImageLoader, enabled: Boolean, modifier: Modifier,
    onLevel: (Int) -> Unit, onGesture: (String) -> Unit, onClick: () -> Unit
) {
    val interaction = remember { MutableInteractionSource() }
    val pressed by interaction.collectIsPressedAsState()
    val scale by animateFloatAsState(if (pressed) 0.945f else 1f, tween(if (pressed) 45 else 90), label = "Press")
    val click by rememberUpdatedState(onClick)
    val gesture by rememberUpdatedState(onGesture)
    val bindings = tile.gestureLabels
    val swipe = if (!enabled || bindings.keys.none { it in directions }) Modifier else Modifier.pointerInput(bindings) {
        awaitEachGesture {
            val down = awaitFirstDown(requireUnconsumed = false)
            var claimed = false
            while (true) {
                val event = awaitPointerEvent()
                val change = event.changes.singleOrNull()?.takeIf { it.id == down.id } ?: break
                val delta = change.position - down.position
                val kind = if (abs(delta.x) > abs(delta.y)) {
                    if (delta.x < 0) "left" else "right"
                } else if (delta.y < 0) "up" else "down"
                if (!change.pressed) {
                    if (claimed && kind in bindings && delta.getDistance() >= viewConfiguration.touchSlop * 2) gesture(kind)
                    break
                }
                if (change.isConsumed) break
                if (claimed || delta.getDistance() > viewConfiguration.touchSlop) {
                    if (!claimed && kind !in bindings) break
                    claimed = true
                    change.consume()
                }
            }
        }
    }
    val setLevel by rememberUpdatedState(onLevel)
    val currentLevel by rememberUpdatedState(tile.level ?: 0)
    var preview by remember(enabled, tile.control) { mutableStateOf<Int?>(null) }
    val adjust = if (!tile.adjustable || !enabled) Modifier else Modifier
        .semantics {
            progressBarRangeInfo = ProgressBarRangeInfo(currentLevel.toFloat(), 0f..100f, 99)
            setProgress { value ->
                if (!value.isFinite()) false else {
                    setLevel(value.roundToInt().coerceIn(0, 100))
                    true
                }
            }
        }
        .pointerInput(tile.control) {
            var start = 0f
            var lastSent = -1
            var lastTime = 0L
            detectVerticalDragGestures(
                onDragStart = { offset ->
                    start = currentLevel + 100f * offset.y / size.height
                    lastSent = -1
                },
                onDragEnd = {
                    preview?.takeIf { it != lastSent }?.let { setLevel(it) }
                    preview = null
                },
                onDragCancel = { preview = null }
            ) { change, _ ->
                change.consume()
                val base = if (tile.control == "dial") start else 100f
                val value = (base - 100f * change.position.y / size.height).roundToInt().coerceIn(0, 100)
                preview = value
                if (lastSent == -1 || (value != lastSent && change.uptimeMillis - lastTime >= 75)) {
                    lastTime = change.uptimeMillis
                    lastSent = value
                    setLevel(value)
                }
            }
        }
    var repeating by remember { mutableStateOf(false) }
    if (tile.repeats) {
        LaunchedEffect(pressed, repeating, enabled) {
            if (!pressed || !enabled) repeating = false
            else if (repeating) while (true) {
                delay(125)
                click()
            }
        }
    }
    val shape = RoundedCornerShape(side * 0.17f)
    val surface = remember(tile.keyColor) {
        val color = when (tile.keyColor) {
            "blue" -> Color(0xFF1D4267)
            "teal" -> Color(0xFF1D5158)
            "violet" -> Color(0xFF513568)
            "amber" -> Color(0xFF70451F)
            "red" -> Color(0xFF702F38)
            else -> Color(0xFF252930)
        }
        Brush.verticalGradient(listOf(androidx.compose.ui.graphics.lerp(color, Color.White, 0.075f),
            androidx.compose.ui.graphics.lerp(color, Color.Black, 0.22f)))
    }
    val border = when {
        pressed -> Color(0xFF98CBFF)
        tile.isActive -> activeLight
        else -> Color.White.copy(alpha = 0.18f)
    }
    Box(
        modifier.graphicsLayer {
            scaleX = scale
            scaleY = scale
            alpha = if (enabled) 1f else 0.42f
        }.clip(shape)
            .background(surface)
            .border(if (pressed || tile.isActive) 2.dp else 1.dp, border, shape)
            .then(adjust).then(swipe)
            .semantics(mergeDescendants = true) {
                if (tile.detail != null) stateDescription = tile.detail
                else if (tile.isActive) stateDescription = "Active"
                if (enabled && bindings.isNotEmpty()) {
                    customActions = bindings.mapNotNull { (kind, label) ->
                        val title = when (kind) {
                            "double" -> "Double tap"
                            in directions -> "Swipe $kind"
                            else -> return@mapNotNull null
                        }
                        CustomAccessibilityAction("$title, $label") { gesture(kind); true }
                    }
                }
            }
            .combinedClickable(
                interactionSource = interaction, indication = null, enabled = enabled, role = Role.Button,
                onLongClickLabel = bindings["hold"] ?: if (tile.repeats) "Repeat while held" else null,
                onLongClick = when {
                    "hold" in bindings -> ({ gesture("hold") })
                    tile.repeats -> ({ click(); repeating = true })
                    else -> null
                },
                onDoubleClick = if ("double" in bindings) ({ gesture("double") }) else null,
                onClick = { click() }
            ),
        contentAlignment = Alignment.Center
    ) {
        Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.padding(horizontal = 5.dp)) {
            when {
                tile.adjustable -> LevelGauge(preview ?: currentLevel, tile.control == "dial",
                    tile.isActive && preview == null, side)
                tile.detail != null && tile.progress == null -> Box(Modifier.height(side * 0.55f), contentAlignment = Alignment.Center) {
                    Text(tile.detail, color = if (tile.isActive) activeLight else Color.White,
                        fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center, maxLines = 2,
                        fontSize = (side.value * (if (tile.detail.length < 7) 0.22f else 0.15f)).coerceIn(10f, 30f).sp,
                        overflow = TextOverflow.Ellipsis)
                }
                else -> key(tile.iconData) { TileArtwork(tile, images, Modifier.size(side * 0.55f)) }
            }
            Spacer(Modifier.height(side * 0.035f))
            if (tile.progress != null) {
                Box(Modifier.fillMaxWidth(0.8f).height(3.dp).clip(RoundedCornerShape(2.dp)).background(Color.White.copy(alpha = 0.2f))) {
                    Box(Modifier.fillMaxWidth(tile.progress.coerceIn(0, 100) / 100f).fillMaxHeight().background(activeLight))
                }
                Spacer(Modifier.height(side * 0.025f))
            }
            val caption = if (tile.progress == null) tile.label else tile.detail ?: tile.label
            Text(caption, color = Color(0xFFF4F6FA), fontWeight = FontWeight.SemiBold,
                fontSize = (side.value * 0.13f).coerceIn(10f, 17f).sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        if (tile.isActive) {
            Box(Modifier.align(Alignment.TopCenter).padding(top = 5.dp).size(side * 0.28f, 3.dp)
                .background(activeLight, RoundedCornerShape(2.dp)))
        }
        if (bindings.isNotEmpty()) {
            Icon(Icons.Default.TouchApp, "Gesture shortcuts", tint = Color.White.copy(alpha = 0.7f),
                modifier = Modifier.align(Alignment.TopEnd).padding((side * 0.073f).coerceIn(6.dp, 16.dp)).size((side * 0.14f).coerceIn(11.dp, 20.dp)))
        }
        if (pressed) Box(Modifier.matchParentSize().background(Color.White.copy(alpha = 0.12f)))
    }
}

@Composable
private fun LevelGauge(level: Int, dial: Boolean, muted: Boolean, side: Dp) {
    Box(Modifier.size(side * 0.55f), contentAlignment = Alignment.Center) {
        val track = Color.White.copy(alpha = 0.18f)
        if (dial) {
            Canvas(Modifier.fillMaxSize().padding(3.dp)) {
                val stroke = Stroke(size.width * 0.095f, cap = StrokeCap.Round)
                drawArc(track, 126f, 288f, false, style = stroke)
                if (level > 0) drawArc(activeLight, 126f, 2.88f * level, false, style = stroke)
            }
        } else {
            Box(Modifier.align(Alignment.BottomCenter).padding(bottom = 4.dp).fillMaxWidth().height(5.dp)
                .clip(RoundedCornerShape(3.dp)).background(track)) {
                Box(Modifier.fillMaxWidth(level / 100f).fillMaxHeight().background(activeLight))
            }
        }
        Text(if (muted) "Mute" else "$level%", color = Color.White, maxLines = 1,
            fontSize = (side.value * 0.145f).coerceIn(10f, 24f).sp, fontWeight = FontWeight.Bold)
    }
}

private fun TileType.symbol() = when (this) {
    is WebsiteTile -> Icons.Default.Language
    is AppTile -> Icons.Default.Apps
    is ShortcutTile -> Icons.Default.Bolt
    is SystemControlTile -> when (action) {
        "brightnessDown" -> Icons.Default.BrightnessLow
        "brightnessUp" -> Icons.Default.BrightnessHigh
        "volumeDown" -> Icons.AutoMirrored.Filled.VolumeDown
        "volumeUp" -> Icons.AutoMirrored.Filled.VolumeUp
        "kbBrightnessDown", "kbBrightnessUp" -> Icons.Default.Keyboard
        "playPause" -> Icons.Default.PlayArrow
        "previousTrack" -> Icons.Default.SkipPrevious
        "nextTrack" -> Icons.Default.SkipNext
        "mute" -> Icons.AutoMirrored.Filled.VolumeOff
        "unlockMac" -> Icons.Default.LockOpen
        "screenshot" -> Icons.Default.ScreenshotMonitor
        "screenRecord" -> Icons.Default.Videocam
        "keepAwake" -> Icons.Default.Coffee
        "desktop" -> Icons.Default.DesktopWindows
        "emptyTrash" -> Icons.Default.Delete
        "missionControl" -> Icons.Default.GridView
        "sleepMac" -> Icons.Default.Bedtime
        "quitFrontmostApp" -> Icons.Default.Close
        "dnd" -> Icons.Default.DoNotDisturbOn
        else -> Icons.Default.Settings
    }
    is BrowserControlTile -> when (action) {
        "back" -> Icons.AutoMirrored.Filled.ArrowBack
        "forward" -> Icons.AutoMirrored.Filled.ArrowForward
        "refresh" -> Icons.Default.Refresh
        "newTab" -> Icons.Default.Add
        "closeTab" -> Icons.Default.Close
        else -> Icons.Default.Language
    }
}

@Composable
private fun TileArtwork(tile: DeckTile, images: ImageLoader, modifier: Modifier) {
    val symbol = tile.tileType.symbol()
    val icon = tile.iconData
    val bytes by produceState<ByteArray?>(null, icon) {
        value = if (icon == null) null else withContext(Dispatchers.Default) {
            try {
                Base64.decode(icon.substringAfter(','), Base64.DEFAULT)
            } catch (_: IllegalArgumentException) {
                null
            }
        }
    }
    if (bytes == null) {
        Icon(symbol, contentDescription = null, modifier = modifier.padding(5.dp), tint = Color.White)
    } else {
        AsyncImage(
            model = bytes, imageLoader = images, contentDescription = null, contentScale = ContentScale.Fit,
            error = rememberVectorPainter(symbol), modifier = modifier.clip(RoundedCornerShape(16))
        )
    }
}
