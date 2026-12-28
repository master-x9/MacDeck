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
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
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
    onLayout: (Int) -> Unit, onSettings: () -> Unit, onBack: () -> Unit
) {
    var picker by remember { mutableStateOf(false) }
    val choose = Modifier.clickable(role = Role.Button) { picker = true }.semantics {
        contentDescription = "Stream Deck"
        stateDescription = if (rows == 2) "Neo, 4 by 2" else "Classic, 5 by 3"
    }
    val back = Modifier.clickable(role = Role.Button, onClick = onBack)
        .semantics { contentDescription = "Switch to MacDeck" }
    val inset = WindowInsets.displayCutout.asPaddingValues()
    val direction = LocalLayoutDirection.current
    val edgeInset = maxOf(inset.calculateStartPadding(direction), inset.calculateEndPadding(direction))
    BoxWithConstraints(Modifier.fillMaxSize().background(Color(0xff08090a))
        .padding(horizontal = edgeInset), contentAlignment = Alignment.Center) {
        val portrait = maxHeight > maxWidth
        val columns = if (portrait) rows else streamDeckColumns(rows)
        val lines = if (portrait) streamDeckColumns(rows) else rows
        val neo = rows == 2
        val rails = !portrait && maxWidth - (maxHeight - if (neo) 48.dp else 0.dp) * columns / lines >= 96.dp
        val bar = if (neo) 48.dp else 0.dp
        val gap = (minOf(maxWidth, maxHeight) * if (neo) .015f else .021f).coerceIn(5.dp, 11.dp)
        // Android can clip accessibility bounds at the hidden gesture bar on immersive displays.
        val bottom = WindowInsets.navigationBarsIgnoringVisibility.asPaddingValues().calculateBottomPadding()
        val footer = when {
            neo -> 0.dp
            !rails -> 48.dp
            else -> (bottom - gap).coerceIn(0.dp, 12.dp)
        }
        val side = minOf((maxWidth - gap * (columns + 1)) / columns,
            (maxHeight - footer - bar - gap * (lines + 1)) / lines).coerceAtLeast(1.dp)
        val step = side + gap
        val width = step * columns + gap
        val height = step * lines + gap
        val frame = RoundedCornerShape(side * .19f)
        Box(Modifier.padding(bottom = footer).size(width, height + bar)
            .background(Brush.verticalGradient(listOf(Color(0xff292b2e), Color(0xff141518))), frame)
            .border(1.dp, Color(0xff383a3d), frame)) {
            repeat(lines * columns) { slot ->
                val cell = Modifier.offset(gap + step * (slot % columns), gap + step * (slot / columns)).size(side)
                if (panel == null) Box(cell.background(Color(0xff08090b), RoundedCornerShape(15)))
                else DeviceKey(panel, slot, true, showNames, cell)
            }
            if (neo && panel != null) {
                Box(Modifier.align(Alignment.BottomCenter).padding(horizontal = if (rails) 12.dp else 48.dp)) {
                    DeviceBar(panel, if (rails) Modifier.clickable { picker = true } else choose)
                }
            }
            if (panel == null) {
                Row(Modifier.align(Alignment.Center).clip(RoundedCornerShape(18.dp)).background(Color(0xff202124))
                    .padding(18.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    CircularProgressIndicator(Modifier.size(18.dp), color = Color.White, strokeWidth = 2.dp)
                    Text(status.ifBlank { "Connecting to Stream Deck…" }, color = Color.White, fontSize = 14.sp)
                }
            }
        }
        if (rails) {
            val edge = Modifier.width((maxWidth - width) / 2).height(88.dp).clip(RoundedCornerShape(20.dp))
            Column(edge.align(Alignment.CenterStart).then(choose), horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterVertically)) {
                LayoutGlyph(rows, Modifier.size(36.dp, 22.dp))
                Text("Stream Deck", color = Color.White, fontSize = 11.sp, lineHeight = 13.sp, textAlign = TextAlign.Center, maxLines = 2)
                Icon(Icons.Default.ExpandMore, null, Modifier.size(16.dp), tint = Color.White)
            }
            if (canSwitch) Column(edge.align(Alignment.CenterEnd).then(back), horizontalAlignment = Alignment.CenterHorizontally,
                verticalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterVertically)) {
                Icon(Icons.Default.SwapHoriz, null, Modifier.size(26.dp), tint = Color.White)
                Text("MacDeck", color = Color.White, fontSize = 11.sp, maxLines = 1)
            }
        } else {
            Row(Modifier.align(Alignment.BottomCenter).fillMaxWidth().height(48.dp), verticalAlignment = Alignment.CenterVertically) {
                if (!neo || panel == null) Row(Modifier.fillMaxHeight().then(choose).padding(horizontal = 16.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    LayoutGlyph(rows, Modifier.size(24.dp, 16.dp))
                    Text("Stream Deck", color = Color.White, fontSize = 13.sp)
                    Icon(Icons.Default.ExpandMore, null, Modifier.size(16.dp), tint = Color.White)
                }
                Spacer(Modifier.weight(1f))
                if (canSwitch) Row(Modifier.fillMaxHeight().then(back).padding(horizontal = 12.dp),
                    verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                    Icon(Icons.Default.SwapHoriz, null, tint = Color.White)
                    if (!neo) Text("MacDeck", color = Color.White, fontSize = 13.sp)
                }
            }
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
                        Column(Modifier.weight(1f).clip(shape).background(Color(0xff0c0d0f))
                            .border(1.dp, if (current) Color.White else Color(0xff36373a), shape)
                            .clickable(role = Role.RadioButton) {
                                picker = false
                                if (!current) onLayout(count)
                            }.semantics { selected = current }.padding(vertical = 16.dp),
                            horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(6.dp)) {
                            LayoutGlyph(count, Modifier.size(80.dp, 48.dp))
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
private fun LayoutGlyph(rows: Int, modifier: Modifier) {
    Canvas(modifier) {
        val cols = streamDeckColumns(rows)
        val step = minOf(size.width / cols, size.height / rows)
        val cell = step * .77f
        for (y in 0 until rows) for (x in 0 until cols) {
            drawRoundRect(Color.White, Offset((size.width - step * cols) / 2 + x * step + (step - cell) / 2,
                (size.height - step * rows) / 2 + y * step + (step - cell) / 2),
                Size(cell, cell), CornerRadius(cell * .18f))
        }
    }
}
