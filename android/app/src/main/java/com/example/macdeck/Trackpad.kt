package com.example.macdeck

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.ArrowForward
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.TouchApp
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import kotlin.math.roundToInt

@Composable
internal fun Trackpad(label: String, onInput: (KeyInput) -> Unit, close: () -> Unit) {
    val send by rememberUpdatedState(onInput)
    Dialog(close, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        Column(Modifier.fillMaxSize().background(Color(0xFF101216)).safeDrawingPadding().padding(horizontal = 12.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(label, modifier = Modifier.weight(1f), color = Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis)
                IconButton({ send(KeyInput("previousApp")) }) { Icon(Icons.AutoMirrored.Filled.ArrowBack, "Previous app") }
                IconButton({ send(KeyInput("nextApp")) }) { Icon(Icons.AutoMirrored.Filled.ArrowForward, "Next app") }
                IconButton(close) { Icon(Icons.Default.Close, "Close trackpad") }
            }
            val shape = RoundedCornerShape(24.dp)
            Box(Modifier.weight(1f).fillMaxWidth().background(Color(0xFF1D232C), shape)
                .border(1.dp, Color(0xFF435366), shape)
                .semantics(mergeDescendants = true) {
                    contentDescription = "Trackpad surface"
                    onClick("Click") { send(KeyInput("click")); true }
                }.pointerInput(Unit) {
                    awaitEachGesture {
                        val down = awaitFirstDown()
                        down.consume()
                        var previous = down.uptimeMillis
                        var moved = false
                        var scroll = false
                        var pending = Offset.Zero
                        fun flush() {
                            val dx = pending.x.roundToInt().coerceIn(-512, 512)
                            val dy = pending.y.roundToInt().coerceIn(-512, 512)
                            if (dx != 0 || dy != 0) {
                                send(KeyInput(if (scroll) "scroll" else "move", dx, dy))
                                pending = Offset(pending.x - pending.x.roundToInt(), pending.y - pending.y.roundToInt())
                            }
                        }
                        while (true) {
                            val event = awaitPointerEvent()
                            if (event.changes.any { it.isConsumed }) break
                            val time = event.changes.first().uptimeMillis
                            val pressed = event.changes.count { it.pressed }
                            if (pressed > 1 && !scroll) {
                                if (moved) flush()
                                pending = Offset.Zero
                                scroll = true
                            }
                            if (!scroll || pressed >= 2) {
                                pending += event.calculatePan() * ((if (scroll) 1.6f else 2.6f) / density)
                            }
                            if (!moved && pending.getDistance() > viewConfiguration.touchSlop / density) moved = true
                            event.changes.forEach { it.consume() }
                            if (pressed == 0) {
                                if (moved) flush()
                                else if (time - down.uptimeMillis < viewConfiguration.longPressTimeoutMillis) {
                                    send(KeyInput(if (scroll) "rightClick" else "click"))
                                }
                                break
                            }
                            if (moved && time - previous >= 16) {
                                flush()
                                previous = time
                            }
                        }
                    }
                }, contentAlignment = Alignment.Center) {
                Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.padding(12.dp)) {
                    Icon(Icons.Default.TouchApp, null, tint = Color(0xFF7ECFE5))
                    Text("Move with one finger. Scroll with two.\nTap to click or tap with two fingers to right-click.",
                        color = Color(0xFFB5C4D9), textAlign = TextAlign.Center)
                }
            }
            Row(Modifier.fillMaxWidth().padding(vertical = 6.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                FilledTonalButton({ send(KeyInput("click")) }, Modifier.weight(1f), contentPadding = PaddingValues(4.dp)) { Text("Click") }
                FilledTonalButton({ send(KeyInput("doubleClick")) }, Modifier.weight(1f), contentPadding = PaddingValues(4.dp)) { Text("Double") }
                FilledTonalButton({ send(KeyInput("rightClick")) }, Modifier.weight(1f), contentPadding = PaddingValues(4.dp)) { Text("Right click") }
            }
        }
    }
}
