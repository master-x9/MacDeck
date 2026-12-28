package com.example.macdeck

import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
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
import androidx.compose.ui.window.Dialog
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
    onInput: (String, Int, DeckTile, KeyInput) -> Unit = { _, _, _, _ -> },
    showNames: Boolean = true
) {
    val pages = remember(state.pages, rows) { state.pages.screens(rows) }
    val ids = pages.map { it.id }
    val firstUser = pages.indexOfFirst { it.page.pageNumber > 0 }.coerceAtLeast(0)
    val pager = rememberPagerState(initialPage = firstUser, pageCount = { pages.size })
    val scope = rememberCoroutineScope()
    var menuOpen by remember { mutableStateOf(false) }
    var lastUserPage by rememberSaveable { mutableStateOf(pages[firstUser].id) }
    var lastPage by rememberSaveable { mutableStateOf(pages[firstUser].id) }

    // Resolve by ID before reporting visibility. An insertion can change the page at the old index.
    val reportPage by rememberUpdatedState(onVisible)
    LaunchedEffect(ids, state.targetPageID, state.isDisconnected) {
        fun restored(id: String): Int? {
            val exact = ids.indexOf(id)
            if (exact >= 0) return exact
            return pages.indexOfFirst { it.page.id == id.substringAfter(':') }.takeIf { it >= 0 }
        }
        val requested = pages.indexOfFirst { it.page.id == state.targetPageID }
        val index = requested.takeIf { it >= 0 } ?: restored(lastPage) ?: restored(lastUserPage) ?: firstUser
        if (index != pager.currentPage || pager.isScrollInProgress) pager.scrollToPage(index)
        lastPage = ids[index]
        if (requested >= 0) onPageShown(pages[index].page.id)
        snapshotFlow { pager.settledPage }.collect { settled ->
            val item = pages.getOrNull(settled) ?: return@collect
            lastPage = item.id
            if (!state.isDisconnected && !state.isLocked) reportPage(item.page.id)
            if (item.page.pageNumber > 0) lastUserPage = item.id
        }
    }

    val current = pager.currentPage.coerceIn(pages.indices)
    fun goTo(index: Int) {
        if (index in pages.indices) scope.launch { pager.animateScrollToPage(index, animationSpec = tween(160)) }
    }

    val screen = pages[current]
    val currentPage = screen.page
    var trackpad by remember(screen.id, state.isDisconnected) { mutableStateOf<DeckTile?>(null) }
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
            val item = pages[index]
            val pageID = item.page.id
            FullScreenGrid(item.grid, rows, images, showNames = showNames, enabled = !state.isDisconnected && !pager.isScrollInProgress,
                onLevel = { slot, tile, value -> onLevel(pageID, item.offset + slot, tile, value) },
                onInput = { slot, tile, input -> onInput(pageID, item.offset + slot, tile, input) },
                onTileClick = { slot, tile ->
                    if (tile.control == "trackpad") trackpad = tile
                    else onTileClick(pageID, item.offset + slot, tile)
                })
        }
        val picker = if (state.isLocked) Modifier else Modifier
            .clickable(role = Role.Button) { menuOpen = true }
            .semantics {
                contentDescription = "Choose page"
                stateDescription = screen.name + ", page " + (current + 1) + " of " + pages.size
            }
        if (rows == 2) {
            NeoBar(screen.name, current, pages.size, !state.isDisconnected, picker, ::goTo)
        } else if (!state.isLocked) {
            val count = minOf(9, pages.size)
            val first = (current - count / 2).coerceIn(0, pages.size - count)
            Row(Modifier.align(Alignment.CenterHorizontally).widthIn(min = 148.dp).height(22.dp)
                .clip(RoundedCornerShape(50))
                .then(picker),
                horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally),
                verticalAlignment = Alignment.CenterVertically) {
                repeat(count) { i ->
                    val index = first + i
                    val edge = i == 0 && first > 0 || i == count - 1 && index < pages.lastIndex
                    val diameter = when {
                        index == current -> 5.dp
                        edge -> 3.dp
                        else -> 4.dp
                    }
                    Box(Modifier.size(diameter).background(
                        if (index == current) Color.White else Color(0xFF60646B), RoundedCornerShape(50)))
                }
            }
        }
    }

    if (menuOpen && !state.isLocked) Dialog(onDismissRequest = { menuOpen = false }) {
        Surface(modifier = Modifier.padding(vertical = 10.dp), color = Panel, shape = RoundedCornerShape(22.dp)) {
            Column(Modifier.widthIn(max = 360.dp).fillMaxWidth().padding(vertical = 8.dp)) {
                Row(Modifier.padding(start = 20.dp, end = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text("Pages", Modifier.weight(1f), color = Color.White, fontSize = 20.sp, fontWeight = FontWeight.Bold)
                    IconButton(onClick = { menuOpen = false; onSync() }, enabled = !state.isDisconnected) {
                        Icon(Icons.Default.Refresh, "Sync deck")
                    }
                    IconButton(onClick = { menuOpen = false; onSettings() }) {
                        Icon(Icons.Default.Settings, "Settings")
                    }
                }
                LazyColumn(Modifier.weight(1f, fill = false).padding(horizontal = 8.dp),
                    state = rememberLazyListState(initialFirstVisibleItemIndex = (current - 3).coerceAtLeast(0))) {
                    itemsIndexed(pages, key = { _, item -> item.id }) { index, item ->
                        val selectedPage = index == current
                        val ink = if (selectedPage) Ice else Color.White
                        val page = item.page
                        DropdownMenuItem(
                            leadingIcon = {
                                if (page.pageNumber > 0) Text(page.pageNumber.toString().padStart(2, '0'),
                                    color = SecondaryText, fontSize = 12.sp)
                                else Icon(Icons.Default.Bolt, null, Modifier.size(18.dp), tint = Ice)
                            },
                            text = { Text(item.name, color = ink, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                            modifier = Modifier.clip(RoundedCornerShape(12.dp))
                                .background(if (selectedPage) Ice.copy(alpha = 0.1f) else Color.Transparent)
                                .semantics { selected = selectedPage },
                            enabled = !state.isDisconnected,
                            trailingIcon = { if (selectedPage) Icon(Icons.Default.Check, null, tint = Ice) },
                            onClick = { menuOpen = false; goTo(index) }
                        )
                    }
                }
            }
        }
    }
}

@Composable
private fun NeoBar(name: String, current: Int, total: Int, enabled: Boolean, modifier: Modifier, goTo: (Int) -> Unit) {
    Row(Modifier.fillMaxWidth().height(48.dp), verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.Center) {
        if (total > 1) {
            IconButton(onClick = { goTo((current + total - 1) % total) }, enabled = enabled) {
                Icon(Icons.Default.ChevronLeft, "Previous page", tint = Color.White)
            }
        }
        Row(Modifier.weight(1f, fill = false).widthIn(max = 280.dp).fillMaxWidth().fillMaxHeight().then(modifier)
            .padding(vertical = 8.dp).clip(RoundedCornerShape(8.dp)).background(Color.Black)
            .border(1.dp, Color(0xFF26292C), RoundedCornerShape(8.dp)).padding(horizontal = 14.dp),
            verticalAlignment = Alignment.CenterVertically) {
            Text(name, Modifier.weight(1f), color = Color.White, fontWeight = FontWeight.Medium, fontSize = 13.sp,
                maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text("${current + 1} / $total", color = SecondaryText, fontSize = 12.sp)
        }
        if (total > 1) {
            IconButton(onClick = { goTo((current + 1) % total) }, enabled = enabled) {
                Icon(Icons.Default.ChevronRight, "Next page", tint = Color.White)
            }
        }
    }
}
