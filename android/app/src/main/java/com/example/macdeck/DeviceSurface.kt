package com.example.macdeck

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.draw.drawWithCache
import androidx.compose.ui.draw.shadow
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog

@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun DeviceSurface(
    panel: DeckDisplay?, rows: Int, showNames: Boolean, status: String, canSwitch: Boolean,
    onLayout: (Int) -> Unit, onSettings: () -> Unit, onBack: () -> Unit, active: Boolean,
    arrival: State<Float>? = null
) {
    var picker by remember { mutableStateOf(false) }
    val inset = WindowInsets.displayCutout.asPaddingValues()
    val direction = LocalLayoutDirection.current
    val edgeInset = maxOf(inset.calculateStartPadding(direction), inset.calculateEndPadding(direction))
    val backdrop = remember { Brush.verticalGradient(listOf(Color(0xff102440), Color(0xff1e3656))) }
    val silver = remember { Brush.linearGradient(listOf(Color(0xfffdfdfd), Color(0xffe6ebf2), Color(0xffc5d0de))) }
    val edge = remember { Brush.verticalGradient(listOf(Color.White, Color(0x45ffffff), Color(0x18ffffff))) }
    BoxWithConstraints(Modifier.fillMaxSize().background(backdrop)
        .padding(horizontal = edgeInset), contentAlignment = Alignment.Center) {
        val portrait = maxHeight > maxWidth
        val columns = if (portrait) rows else streamDeckColumns(rows)
        val lines = if (portrait) streamDeckColumns(rows) else rows
        val neo = rows == 2
        val bottom = WindowInsets.navigationBarsIgnoringVisibility.asPaddingValues().calculateBottomPadding()
        val margin = minOf(maxWidth, maxHeight) * .035f
        // Measure the shell in key widths so the gutters and rounded ends scale together.
        val across = columns + .5f + .09f * (columns - 1)
        val down = lines + .09f * (lines - 1) + .25f + .06f + if (neo) .06f else .25f
        val available = maxHeight - bottom - margin * 2
        val controlsBelow = if (neo) maxWidth < 320.dp else maxWidth - available * (across / down) < 96.dp
        val room = available - if (controlsBelow) 48.dp else 0.dp
        val vertical = if (neo) minOf(room / (down + .66f), (room - 48.dp) / down) else room / down
        val side = minOf((maxWidth - margin * 2) / across, vertical).coerceAtLeast(1.dp)
        val step = side * 1.09f
        val insetKey = side * .25f
        val width = side * across
        val bar = if (neo) maxOf(48.dp, side * .66f) else 0.dp
        val frame = RoundedCornerShape(side * .29f)
        Box(Modifier.offset(y = -(bottom + if (controlsBelow) 48.dp else 0.dp) / 2)
            .size(width, side * down + bar)
            .shadow(minOf(side * .1f, 24.dp), frame, clip = false)
            .background(Color(0xff94a5ba), frame).padding(bottom = side * .06f)
            .background(silver, frame).border(maxOf(.8.dp, side * .009f), edge, frame)) {
            repeat(lines * columns) { slot ->
                val cell = Modifier.offset(insetKey + step * (slot % columns), insetKey + step * (slot / columns))
                    .size(side).deckArrival(arrival, slot % columns, columns, fromRight = true)
                DeviceKey(panel, slot, active, showNames, cell)
            }
            if (neo && panel != null) {
                // Leave the outer corners free for the two deck controls on narrow screens.
                val clear = if (controlsBelow) 0.dp else 50.dp - (this@BoxWithConstraints.maxWidth - width) / 2
                val pad = maxOf(width * .03f, clear)
                Box(Modifier.align(Alignment.BottomCenter).padding(start = pad, end = pad, bottom = side * .06f)
                    .fillMaxWidth().height(bar)) {
                    DeviceBar(panel, active) { picker = true }
                }
            }
            if (panel == null) {
                val card = RoundedCornerShape(18.dp)
                Row(Modifier.align(Alignment.Center).padding(12.dp).widthIn(max = 390.dp)
                    .background(Color(0xfa1b1c1f), card).border(1.dp, Color(0xff505256), card)
                    .padding(18.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    if (status.isBlank()) CircularProgressIndicator(Modifier.size(18.dp), color = Color.White, strokeWidth = 2.dp)
                    Text(status.ifBlank { "Connecting to Stream Deck…" }, color = Color.White, fontSize = 14.sp,
                        textAlign = TextAlign.Center, modifier = Modifier.verticalScroll(rememberScrollState()))
                }
            }
        }
        val control = Modifier.offset(y = -bottom).size(48.dp).drawWithCache {
            val outline = Stroke(1.dp.toPx())
            val radius = 16.dp.toPx()
            onDrawBehind {
                drawCircle(Color(0xc2112239), radius)
                drawCircle(Color(0x50e0ebfc), radius, style = outline)
            }
        }
        IconButton(onClick = { picker = true }, enabled = active,
            modifier = control.align(Alignment.BottomStart).semantics {
                contentDescription = "Stream Deck"
                stateDescription = if (neo) "Neo, 4 by 2" else "Classic, 5 by 3"
            }) {
            LayoutGlyph(rows, Modifier.size(17.dp, 12.dp))
        }
        if (canSwitch) IconButton(onClick = onBack, enabled = active,
            modifier = control.align(Alignment.BottomEnd).semantics { contentDescription = "Switch to MacDeck" }) {
            Icon(Icons.Default.SwapHoriz, null, Modifier.size(20.dp), tint = Color.White)
        }
    }
    if (picker) Dialog(onDismissRequest = { picker = false }) {
        Surface(color = Color(0xff18191b), shape = RoundedCornerShape(22.dp)) {
            Column(Modifier.widthIn(max = 380.dp).verticalScroll(rememberScrollState()).padding(16.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text("Key layout", Modifier.weight(1f), color = Color.White, fontWeight = FontWeight.Bold, fontSize = 20.sp)
                    IconButton(onClick = { picker = false; onSettings() }) { Icon(Icons.Default.Settings, "Settings", tint = Color.White) }
                    IconButton(onClick = { picker = false }) { Icon(Icons.Default.Close, "Close", tint = Color.White) }
                }
                Row(Modifier.padding(top = 12.dp), horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    for (count in listOf(3, 2)) {
                        val current = count == rows
                        val shape = RoundedCornerShape(15.dp)
                        Column(Modifier.weight(1f).clip(shape).background(if (current) Color(0xff303236) else Color(0xff101113))
                            .border(if (current) 1.5.dp else 1.dp, if (current) Color.White else Color(0xff3b3c3f), shape)
                            .clickable(role = Role.RadioButton) {
                                picker = false
                                if (!current) onLayout(count)
                            }.semantics { selected = current }.padding(vertical = 16.dp),
                            horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            LayoutGlyph(count, Modifier.size(92.dp, 54.dp), miniature = true)
                            Text(if (count == 3) "Classic" else "Neo", color = Color.White, fontWeight = FontWeight.SemiBold)
                            Text(if (count == 3) "5 × 3" else "4 × 2", color = Color.LightGray, fontSize = 13.sp)
                        }
                    }
                }
            }
        }
    }
}

@Composable
internal fun LayoutGlyph(rows: Int, modifier: Modifier, miniature: Boolean = false) {
    Canvas(modifier) {
        val cols = streamDeckColumns(rows)
        val step = minOf(size.width / cols, size.height / rows)
        val cell = step * .77f
        for (y in 0 until rows) for (x in 0 until cols) {
            val origin = Offset((size.width - step * cols) / 2 + x * step + (step - cell) / 2,
                (size.height - step * rows) / 2 + y * step + (step - cell) / 2)
            val corners = CornerRadius(cell * .2f)
            if (miniature) {
                drawRoundRect(Color.Black, origin + Offset(0f, 1.dp.toPx()), Size(cell, cell), corners)
                drawRoundRect(Color(0xff26282c), origin, Size(cell, cell), corners)
                drawRoundRect(Color(0xff85888e), origin, Size(cell, cell), corners, style = Stroke(1.dp.toPx()))
            } else drawRoundRect(Color.White, origin, Size(cell, cell), corners)
        }
    }
}
