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
        val short = minOf(maxWidth, maxHeight)
        val margin = (short * .011f).coerceIn(3.dp, 6.dp)
        val pad = (short * .024f).coerceIn(7.dp, 16.dp)
        val gap = (short * .018f).coerceIn(5.dp, 12.dp)
        val base = margin + pad
        val lip = 3.dp
        val innerWidth = maxWidth - base * 2
        val innerHeight = maxHeight - base * 2 - lip
        val bar = if (neo) maxOf(48.dp, short * .115f) else 48.dp
        val gridWidth = innerWidth - gap * (columns - 1)
        val gridHeight = innerHeight - gap * (lines - 1)
        // Put the controls alongside the MK.2 grid only when that gives the keys more room.
        val below = minOf(gridWidth / columns, (gridHeight - bar - bottom) / lines)
        val beside = minOf((gridWidth - (52.dp - base) * 2) / columns, gridHeight / lines)
        val rails = !neo && beside > below
        val side = (if (rails) beside else below).coerceAtLeast(1.dp)
        val room = if (rails) innerWidth - (52.dp - base) * 2 else innerWidth
        val height = if (rails) innerHeight else innerHeight - bar - bottom
        val dx = side + minOf((room - side * columns) / (columns - 1), side * .16f)
        val dy = side + minOf((height - side * lines) / (lines - 1), side * .12f)
        val x = (maxWidth - dx * (columns - 1) - side) / 2 - margin
        val y = pad + (height - dy * (lines - 1) - side) / 2
        val frame = RoundedCornerShape(minOf(32.dp, side * .22f))
        Box(Modifier.fillMaxSize().padding(margin)
            .background(Color(0xff94a5ba), frame).padding(bottom = lip)
            .background(silver, frame).border(1.dp, edge, frame)) {
            repeat(lines * columns) { slot ->
                val cell = Modifier.offset(x + dx * (slot % columns), y + dy * (slot / columns))
                    .size(side).deckArrival(arrival, slot % columns, columns, fromRight = true)
                DeviceKey(panel, slot, active, showNames, cell)
            }
            if (neo && panel != null) {
                Box(Modifier.align(Alignment.BottomCenter).padding(start = 50.dp, end = 50.dp, bottom = bottom)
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
        val control = Modifier.offset(y = -(bottom + margin + lip + (bar - 48.dp) / 2)).size(48.dp).drawWithCache {
            val outline = Stroke(1.dp.toPx())
            val radius = 16.dp.toPx()
            onDrawBehind {
                drawCircle(Color(0xff1a283c), radius)
                drawCircle(Color(0xff667285), radius, style = outline)
            }
        }
        IconButton(onClick = { picker = true }, enabled = active,
            modifier = control.align(Alignment.BottomStart).semantics {
                contentDescription = "Stream Deck"
                stateDescription = if (neo) "Neo, 4 by 2" else "MK.2, 5 by 3"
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
                            Text(if (count == 3) "MK.2" else "Neo", color = Color.White, fontWeight = FontWeight.SemiBold)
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
