package com.example.macdeck

import android.os.Build
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.text.BasicText
import androidx.compose.foundation.text.TextAutoSize
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.text.TextStyle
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
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.platform.LocalView
import androidx.core.view.ViewCompat
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.example.macdeck.ui.theme.SecondaryText
import coil.ImageLoader
import coil.compose.AsyncImage
import coil.decode.DataSource
import coil.decode.GifDecoder
import coil.decode.ImageDecoderDecoder
import coil.decode.ImageSource
import coil.fetch.Fetcher
import coil.fetch.SourceResult
import coil.request.ImageRequest
import kotlinx.coroutines.delay
import okio.Buffer

private val directions = setOf("left", "right", "up", "down")
private val volumeActions = setOf("volumeDown", "volumeUp", "mute")
private data class DeckIcon(val encoded: String)

@Composable
internal fun rememberDeckImages(): ImageLoader {
    val app = LocalContext.current.applicationContext
    val loader = remember(app) {
        ImageLoader.Builder(app).components {
            // Let Coil check memory first and decode inline artwork off the UI thread.
            add(Fetcher.Factory<DeckIcon> { icon, _, _ ->
                Fetcher {
                    val bytes = Base64.decode(icon.encoded.substringAfter(','), Base64.DEFAULT)
                    SourceResult(ImageSource(Buffer().write(bytes), app), null, DataSource.MEMORY)
                }
            })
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
    onInput: (Int, DeckTile, KeyInput) -> Unit = { _, _, _ -> },
    showNames: Boolean = true
) {
    BoxWithConstraints(modifier.fillMaxSize().padding(horizontal = 7.dp).padding(top = 7.dp),
        contentAlignment = Alignment.Center) {
        val portrait = maxHeight > maxWidth
        val columns = if (portrait) gridRows else deckColumns(gridRows)
        val rows = if (portrait) deckColumns(gridRows) else gridRows
        val gap = (minOf(maxWidth, maxHeight) * 0.022f).coerceIn(5.dp, 12.dp)
        val cellWidth = ((maxWidth - gap * (columns - 1)) / columns).coerceAtLeast(1.dp)
        val cellHeight = ((maxHeight - gap * (rows - 1)) / rows).coerceAtLeast(1.dp)
        val side = minOf(cellWidth, cellHeight)
        val density = LocalDensity.current
        val cutouts = ViewCompat.getRootWindowInsets(LocalView.current)?.displayCutout?.boundingRects.orEmpty()
        val padding = WindowInsets.displayCutout.asPaddingValues()
        val start = padding.calculateStartPadding(LocalLayoutDirection.current)
        val end = padding.calculateEndPadding(LocalLayoutDirection.current)
        Box(Modifier.size((cellWidth + gap) * columns - gap, (cellHeight + gap) * rows - gap)) {
            val cells = remember(columns, rows, page.tiles.map { it?.span ?: if (it != null) "single" else null }) {
                page.cells(columns, rows)
            }
            cells.forEach { cell ->
                val slot = cell.index
                val tile = page.tiles.getOrNull(slot)
                val column = cell.position % columns
                val top = (cellHeight + gap) * (cell.position / columns)
                val height = (cellHeight + gap) * cell.height - gap
                val width = (cellWidth + gap) * cell.width - gap
                val size = Modifier.offset((cellWidth + gap) * column, top).size(width, height)
                if (tile == null) {
                    Box(size.background(Color(0xFF101113), RoundedCornerShape(side * 0.145f)))
                } else key(slot, tile.id, tile.tileType, tile.gestureLabels, tile.control) {
                    val contentSide = minOf(cellWidth * cell.width, cellHeight * cell.height, side * 1.65f)
                    // Only the edge key beside the camera needs clearance, not its whole column.
                    val edge = maxOf(if (column == 0) start else 0.dp, if (column + cell.width == columns) end else 0.dp)
                    val camera = if (edge > 0.dp && cutouts.any { rect ->
                        with(density) { rect.bottom.toDp() > top + 7.dp && rect.top.toDp() < top + height + 7.dp }
                    }) minOf(edge, width / 4) else 0.dp
                    GridTile(tile, contentSide, images, enabled, showNames, size, camera,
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
    tile: DeckTile, side: Dp, images: ImageLoader, enabled: Boolean, showNames: Boolean, modifier: Modifier,
    camera: Dp, onLevel: (Int) -> Unit, onGesture: (String) -> Unit, onClick: () -> Unit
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
    val shape = RoundedCornerShape((side * 0.145f).coerceAtMost(24.dp))
    val surface = when (tile.keyColor) {
        "blue" -> Color(0xFF183D68)
        "teal" -> Color(0xFF124B50)
        "violet" -> Color(0xFF453C56)
        "amber" -> Color(0xFF68411B)
        "red" -> Color(0xFF6D2937)
        else -> Color(0xFF191B1E)
    }
    val border = when {
        pressed -> Color.White
        tile.isActive -> Color.White.copy(alpha = 0.68f)
        else -> Color(0xFF33363A)
    }
    Box(
        modifier.graphicsLayer {
            scaleX = scale
            scaleY = scale
            translationY = (1f - scale) * size.height * 0.26f
        }.clip(shape)
            .background(surface)
            .border(if (pressed || tile.isActive) 1.75.dp else 1.dp, border, shape)
            .then(adjust).then(swipe)
            .semantics(mergeDescendants = true) {
                if (!showNames) contentDescription = tile.label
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
            ).then(if (camera > 0.dp) Modifier.recalculateWindowInsets() else Modifier),
        contentAlignment = Alignment.Center
    ) {
        val captionSize = (side.value * 0.087f).coerceIn(9f, 13f).sp
        val volume = tile.tileType is SystemControlTile && tile.tileType.action in volumeActions
        val caption = if (tile.progress != null && tile.detail != null) tile.detail else tile.label.takeIf { showNames }
        val inset = (side * 0.04f).coerceIn(2.dp, 10.dp)
        val safe = if (camera > 0.dp) Modifier.displayCutoutPadding() else Modifier
        Column(Modifier.fillMaxSize().padding(horizontal = 5.dp, vertical = inset),
            horizontalAlignment = Alignment.CenterHorizontally) {
            Box(Modifier.fillMaxWidth().weight(1f).then(
                if (tile.tileType is SystemControlTile && tile.hasCustomIcon == false) Modifier else safe
            ), contentAlignment = Alignment.Center) {
                when {
                    tile.adjustable -> LevelGauge(preview ?: currentLevel, tile.control == "dial",
                        tile.isActive && preview == null, side)
                    tile.detail != null && !tile.samples.isNullOrEmpty() ->
                        MonitorGauge(tile.detail, tile.samples, side)
                    tile.detail != null && !volume && tile.progress == null ->
                        Text(tile.detail, color = Color.White,
                            fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center, maxLines = 2,
                            fontSize = (side.value * (if (tile.detail.length < 7) 0.24f else 0.16f)).coerceIn(10f, 36f).sp,
                            overflow = TextOverflow.Ellipsis)
                    else -> TileArtwork(tile, images, Modifier.fillMaxSize(
                        if (tile.tileType is SystemControlTile && tile.hasCustomIcon == false) 0.84f else 0.97f))
                }
            }
            if (volume && tile.detail != null) {
                Text(tile.detail, color = Color.White, fontSize = captionSize, lineHeight = captionSize,
                    fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            if (tile.progress != null) {
                Box(Modifier.fillMaxWidth(0.8f).height(3.dp).clip(RoundedCornerShape(2.dp)).background(Color.White.copy(alpha = 0.2f))) {
                    Box(Modifier.fillMaxWidth(tile.progress.coerceIn(0, 100) / 100f).fillMaxHeight().background(Color.White))
                }
            }
            if (caption != null) {
                Spacer(Modifier.height(2.dp))
                BasicText(caption, modifier = safe, maxLines = 1, overflow = TextOverflow.Ellipsis,
                    style = TextStyle(color = Color(0xFFEBEDEF), fontWeight = FontWeight.Medium, lineHeight = captionSize * 1.12f),
                    autoSize = TextAutoSize.StepBased(8.sp, captionSize))
            }
        }
        if (tile.isActive) {
            Box(Modifier.align(Alignment.TopStart).then(safe).padding((side * 0.095f).coerceIn(6.dp, 16.dp))
                .size((side * 0.06f).coerceIn(5.dp, 9.dp)).background(Color.White, RoundedCornerShape(50)))
        }
        if (bindings.isNotEmpty()) {
            Icon(Icons.Default.TouchApp, "Gesture shortcuts", tint = SecondaryText,
                modifier = Modifier.align(Alignment.TopEnd).then(safe).padding((side * 0.073f).coerceIn(6.dp, 16.dp)).size((side * 0.14f).coerceIn(11.dp, 20.dp)))
        }
        if (pressed) Box(Modifier.matchParentSize().background(Color.White.copy(alpha = 0.12f)))
    }
}

@Composable
private fun MonitorGauge(detail: String, samples: List<Int>, side: Dp) {
    val lines = detail.split('\n', limit = 2)
    Column(Modifier.fillMaxSize().padding(horizontal = side * 0.055f, vertical = side * 0.045f),
        horizontalAlignment = Alignment.CenterHorizontally) {
        lines.forEachIndexed { index, line ->
            val scale = if (lines.size == 1) 0.235f else if (index == 0) 0.155f else 0.13f
            BasicText(line, maxLines = 1, style = TextStyle(
                color = Color.White.copy(alpha = if (index == 0) 1f else 0.76f),
                fontWeight = if (index == 0) FontWeight.SemiBold else FontWeight.Medium,
                fontFeatureSettings = "tnum", textAlign = TextAlign.Center),
                autoSize = TextAutoSize.StepBased(7.sp, (side.value * scale).coerceIn(8f, 38f).sp))
        }
        Canvas(Modifier.fillMaxWidth().weight(1f).padding(vertical = side * 0.04f)) {
            if (size.minDimension <= 0f) return@Canvas
            val values = samples.takeLast(30)
            val line = Path()
            var point = Offset.Zero
            values.forEachIndexed { index, value ->
                val x = if (values.size == 1) size.width else size.width * index / values.lastIndex
                point = Offset(x, size.height * (1f - value.coerceIn(0, 100) / 100f))
                if (index == 0) line.moveTo(x, point.y) else line.lineTo(x, point.y)
            }
            val stroke = (side.toPx() * 0.018f).coerceAtLeast(1.2.dp.toPx())
            if (values.size > 1) {
                drawPath(line, Color.White, style = Stroke(stroke, cap = StrokeCap.Round, join = StrokeJoin.Round))
                line.lineTo(size.width, size.height)
                line.lineTo(0f, size.height)
                line.close()
                drawPath(line, Color.White.copy(alpha = 0.14f))
            }
            drawCircle(Color.White, stroke * 1.4f, point)
        }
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
                if (level > 0) drawArc(Color.White, 126f, 2.88f * level, false, style = stroke)
            }
        } else {
            Box(Modifier.align(Alignment.BottomCenter).padding(bottom = 4.dp).fillMaxWidth().height(5.dp)
                .clip(RoundedCornerShape(3.dp)).background(track)) {
                Box(Modifier.fillMaxWidth(level / 100f).fillMaxHeight().background(Color.White))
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
        "brightnessUp" -> Icons.Default.LightMode
        "volumeDown" -> Icons.AutoMirrored.Filled.VolumeDown
        "volumeUp" -> Icons.AutoMirrored.Filled.VolumeUp
        "kbBrightnessDown" -> Icons.Default.KeyboardArrowDown
        "kbBrightnessUp" -> Icons.Default.KeyboardArrowUp
        "playPause" -> Icons.Default.PlayCircle
        "previousTrack" -> Icons.Default.SkipPrevious
        "nextTrack" -> Icons.Default.SkipNext
        "mute" -> Icons.AutoMirrored.Filled.VolumeOff
        "unlockMac" -> Icons.Default.LockOpen
        "lockScreen" -> Icons.Default.Lock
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
    if (icon == null) {
        Icon(symbol, contentDescription = null, modifier = modifier.padding(3.dp), tint = Color.White)
        return
    }
    val context = LocalContext.current
    val request = remember(context, tile.id, icon) {
        val cacheKey = tile.id + ":" + icon.length + ":" + icon.hashCode()
        ImageRequest.Builder(context).data(DeckIcon(icon))
            .memoryCacheKey(cacheKey).placeholderMemoryCacheKey(cacheKey).build()
    }
    var ready by remember(request) { mutableStateOf(false) }
    val template = tile.tileType is SystemControlTile && tile.hasCustomIcon == false
    Box(if (template) modifier else modifier.clip(RoundedCornerShape(16)), contentAlignment = Alignment.Center) {
        if (!ready) Icon(symbol, contentDescription = null, modifier = Modifier.fillMaxSize(0.7f), tint = Color.White)
        AsyncImage(
            model = request, imageLoader = images, contentDescription = null, contentScale = ContentScale.Fit,
            colorFilter = if (template) ColorFilter.tint(Color.White) else null,
            onSuccess = { ready = true }, onError = { ready = false }, modifier = Modifier.fillMaxSize()
        )
    }
}
