package com.example.macdeck.ui.theme

import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.ui.graphics.Color

private val deckColors = darkColorScheme(
    primary = Ice, onPrimary = Color(0xFF06182F),
    primaryContainer = Color(0xFF203C5E), onPrimaryContainer = Color(0xFFD4E8FF),
    secondary = Mint, onSecondary = Chassis,
    background = Chassis, surface = Panel, surfaceContainerHigh = Color(0xFF20252E),
    surfaceContainer = Panel, surfaceVariant = Color(0xFF282F3A),
    onSurface = Color(0xFFF4F7FD), onSurfaceVariant = SecondaryText,
    outline = Color(0xFF68758B), outlineVariant = Color(0xFF343D4B),
    error = Color(0xFFFF9498)
)

@Composable
fun MacDeckTheme(content: @Composable () -> Unit) {
    MaterialTheme(colorScheme = deckColors, typography = Typography, content = content)
}
