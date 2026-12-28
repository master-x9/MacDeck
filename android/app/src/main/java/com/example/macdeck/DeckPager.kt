package com.example.macdeck

import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.automirrored.filled.ArrowForward
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil.ImageLoader
import kotlinx.coroutines.launch

@Composable
internal fun DeckPager(
    state: AppUiState.Paired,
    rows: Int,
    images: ImageLoader,
    onTileClick: (String, Int, DeckTile) -> Unit,
    onPageShown: (String) -> Unit,
    onSync: () -> Unit,
    onSettings: () -> Unit,
    onLevel: (String, Int, DeckTile, Int) -> Unit = { _, _, _, _ -> },
    onVisible: (String) -> Unit = {},
    onInput: (String, Int, DeckTile, KeyInput) -> Unit = { _, _, _, _ -> }
) {
    val pages = state.pages
    val ids = pages.map { it.id }
    val firstUser = pages.indexOfFirst { it.pageNumber > 0 }.coerceAtLeast(0)
    val pager = rememberPagerState(initialPage = firstUser, pageCount = { pages.size })
    val scope = rememberCoroutineScope()
    var menuOpen by remember { mutableStateOf(false) }
    var lastUserPage by rememberSaveable { mutableStateOf(pages[firstUser].id) }
    var lastPage by rememberSaveable { mutableStateOf(pages[firstUser].id) }

    // Observe the latest page IDs, even if a switch arrived before the pager was mounted.
    LaunchedEffect(ids, state.targetPageID) {
        val requested = state.targetPageID
        val index = when {
            requested in ids -> ids.indexOf(requested)
            lastPage in ids -> ids.indexOf(lastPage)
            lastUserPage in ids -> ids.indexOf(lastUserPage)
            else -> firstUser
        }
        if (index != pager.currentPage) pager.scrollToPage(index)
        if (requested == ids[index]) {
            // Clearing the request can recompose before the pager reports its new settled page.
            lastPage = requested
            onPageShown(requested)
        }
    }
    LaunchedEffect(pager.settledPage, ids, state.isDisconnected) {
        pages.getOrNull(pager.settledPage)?.let { page ->
            lastPage = page.id
            if (!state.isDisconnected) onVisible(page.id)
            if (page.pageNumber > 0) lastUserPage = page.id
        }
    }

    val current = pager.currentPage.coerceIn(pages.indices)
    fun goTo(index: Int) {
        if (index in pages.indices) scope.launch { pager.animateScrollToPage(index, animationSpec = tween(160)) }
    }

    val currentPage = pages[current]
    var trackpad by remember(currentPage.id, state.isDisconnected) { mutableStateOf<DeckTile?>(null) }
    trackpad?.let { tile ->
        val key = currentPage.tiles.getOrNull(tile.slotIndex)
        if (key?.id == tile.id && key.control == "trackpad" && !state.isDisconnected && !state.isLocked) {
            Trackpad(tile.label, { onInput(currentPage.id, tile.slotIndex, key, it) }, { trackpad = null })
        } else LaunchedEffect(tile.id) { trackpad = null }
    }

    Column(Modifier.fillMaxSize()) {
        HorizontalPager(
            state = pager, modifier = Modifier.fillMaxWidth().weight(1f),
            key = { pages[it].id }, userScrollEnabled = !state.isDisconnected
        ) { index ->
            val page = pages[index]
            FullScreenGrid(page, rows, images, enabled = !state.isDisconnected && !pager.isScrollInProgress,
                onLevel = { slot, tile, value -> onLevel(page.id, slot, tile, value) },
                onInput = { slot, tile, input -> onInput(page.id, slot, tile, input) },
                onTileClick = { slot, tile ->
                    if (tile.control == "trackpad") trackpad = tile
                    else onTileClick(page.id, slot, tile)
                })
        }
        val colors = IconButtonDefaults.iconButtonColors(
            contentColor = Color(0xFFE2EBF7), disabledContentColor = Color(0xFF647183)
        )
        Row(
            Modifier.fillMaxWidth().height(48.dp).background(Color(0xFF101216)),
            verticalAlignment = Alignment.CenterVertically
        ) {
            IconButton(onClick = onSync, colors = colors, enabled = !state.isDisconnected) {
                Icon(Icons.Default.Refresh, "Sync deck")
            }
            Row(
                Modifier.weight(1f), horizontalArrangement = Arrangement.Center,
                verticalAlignment = Alignment.CenterVertically
            ) {
                IconButton(colors = colors, onClick = { goTo(current - 1) }, enabled = current > 0) {
                    Icon(Icons.AutoMirrored.Filled.ArrowBack, "Previous page")
                }
                Box(Modifier.weight(1f, fill = false)) {
                    TextButton(onClick = { menuOpen = true }, contentPadding = PaddingValues(horizontal = 6.dp)) {
                        Text(pages[current].name, fontSize = 14.sp, fontWeight = FontWeight.SemiBold,
                            color = Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis,
                            modifier = Modifier.weight(1f, fill = false))
                        Text("  ${current + 1}/${pages.size}", fontSize = 12.sp, color = Color(0xFFA7BCD6))
                        Icon(Icons.Default.ArrowDropDown, "Choose page", tint = Color.White)
                    }
                    DropdownMenu(expanded = menuOpen, onDismissRequest = { menuOpen = false }) {
                        pages.forEachIndexed { i, page ->
                            DropdownMenuItem(
                                text = { Text(page.name, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                                modifier = Modifier.semantics { selected = i == current },
                                trailingIcon = { if (i == current) Icon(Icons.Default.Check, null) },
                                onClick = { menuOpen = false; goTo(i) }
                            )
                        }
                    }
                }
                IconButton(colors = colors, onClick = { goTo(current + 1) }, enabled = current < pages.lastIndex) {
                    Icon(Icons.AutoMirrored.Filled.ArrowForward, "Next page")
                }
            }
            IconButton(onClick = onSettings, colors = colors) {
                Icon(Icons.Default.Settings, "Settings")
            }
        }
    }
}
