package com.example.macdeck

import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import com.example.macdeck.ui.theme.Ice
import com.example.macdeck.ui.theme.Panel
import com.example.macdeck.ui.theme.SecondaryText
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.pager.HorizontalPager
import androidx.compose.foundation.pager.rememberPagerState
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowLeft
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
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

    // Resolve by ID before reporting visibility. An insertion can change the page at the old index.
    val reportPage by rememberUpdatedState(onVisible)
    LaunchedEffect(ids, state.targetPageID, state.isDisconnected) {
        val requested = state.targetPageID
        val index = when {
            requested in ids -> ids.indexOf(requested)
            lastPage in ids -> ids.indexOf(lastPage)
            lastUserPage in ids -> ids.indexOf(lastUserPage)
            else -> firstUser
        }
        if (index != pager.currentPage || pager.isScrollInProgress) pager.scrollToPage(index)
        lastPage = ids[index]
        if (requested == lastPage) onPageShown(lastPage)
        snapshotFlow { pager.settledPage }.collect { settled ->
            val page = pages.getOrNull(settled) ?: return@collect
            lastPage = page.id
            if (!state.isDisconnected) reportPage(page.id)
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
            state = pager, modifier = Modifier.fillMaxWidth().weight(1f).alpha(if (state.isDisconnected) 0.4f else 1f),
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
            contentColor = SecondaryText, disabledContentColor = Color(0xFF495263)
        )
        Row(
            Modifier.fillMaxWidth().height(52.dp).padding(horizontal = 8.dp),
            verticalAlignment = Alignment.CenterVertically
        ) {
            IconButton(onClick = onSync, colors = colors, enabled = !state.isDisconnected) {
                Icon(Icons.Default.Refresh, "Sync deck", modifier = Modifier.size(22.dp))
            }
            Row(Modifier.weight(1f), horizontalArrangement = Arrangement.Center,
                verticalAlignment = Alignment.CenterVertically) {
                IconButton(colors = colors, onClick = { goTo(current - 1) },
                    enabled = !state.isDisconnected && current > 0) {
                    Icon(Icons.AutoMirrored.Filled.KeyboardArrowLeft, "Previous page", Modifier.size(28.dp))
                }
                Box(Modifier.weight(1f, fill = false)) {
                    Column(Modifier.widthIn(min = 112.dp).heightIn(min = 48.dp)
                        .clip(RoundedCornerShape(14.dp)).clickable(enabled = !state.isDisconnected,
                            role = Role.Button, onClickLabel = "Choose page") { menuOpen = true }
                        .semantics { stateDescription = "Page " + (current + 1) + " of " + pages.size }
                        .padding(horizontal = 6.dp), horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.Center) {
                        Row(verticalAlignment = Alignment.CenterVertically) {
                            Text(currentPage.name, fontSize = 15.sp, lineHeight = 18.sp, fontWeight = FontWeight.Bold,
                                color = Color.White, maxLines = 1, overflow = TextOverflow.Ellipsis,
                                modifier = Modifier.weight(1f, fill = false))
                            Icon(Icons.Default.ExpandMore, "Choose page", Modifier.size(18.dp), tint = SecondaryText)
                        }
                        if (pages.size in 2..9) {
                            Row(Modifier.padding(top = 5.dp), horizontalArrangement = Arrangement.spacedBy(5.dp)) {
                                repeat(pages.size) { i ->
                                    Box(Modifier.size(if (i == current) 16.dp else 5.dp, 5.dp)
                                        .background(if (i == current) Ice else Color(0xFF465060), RoundedCornerShape(50)))
                                }
                            }
                        } else if (pages.size > 9) {
                            Text((current + 1).toString() + " of " + pages.size, color = SecondaryText,
                                fontSize = 11.sp, lineHeight = 12.sp)
                        }
                    }
                    DropdownMenu(expanded = menuOpen && !state.isDisconnected, onDismissRequest = { menuOpen = false },
                        shape = RoundedCornerShape(18.dp), containerColor = Panel, modifier = Modifier.widthIn(min = 200.dp)) {
                        pages.forEachIndexed { i, page ->
                            DropdownMenuItem(
                                leadingIcon = { if (page.pageNumber > 0)
                                    Text(page.pageNumber.toString().padStart(2, '0'), color = SecondaryText, fontSize = 12.sp)
                                    else Icon(Icons.Default.Bolt, null, Modifier.size(18.dp), tint = Ice) },
                                text = { Text(page.name, color = if (i == current) Ice else Color.White,
                                    maxLines = 1, overflow = TextOverflow.Ellipsis) },
                                modifier = Modifier.semantics { selected = i == current },
                                trailingIcon = { if (i == current) Icon(Icons.Default.Check, null, tint = Ice) },
                                onClick = { menuOpen = false; goTo(i) }
                            )
                        }
                    }
                }
                IconButton(colors = colors, onClick = { goTo(current + 1) },
                    enabled = !state.isDisconnected && current < pages.lastIndex) {
                    Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, "Next page", Modifier.size(28.dp))
                }
            }
            IconButton(onClick = onSettings, colors = colors) {
                Icon(Icons.Default.Settings, "Settings", modifier = Modifier.size(22.dp))
            }
        }
    }
}
