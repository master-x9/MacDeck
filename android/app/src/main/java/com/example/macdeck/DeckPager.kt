package com.example.macdeck

import androidx.compose.animation.core.tween
import androidx.compose.foundation.background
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
            FullScreenGrid(page, rows, images, showNames = showNames, enabled = !state.isDisconnected && !pager.isScrollInProgress,
                onLevel = { slot, tile, value -> onLevel(page.id, slot, tile, value) },
                onInput = { slot, tile, input -> onInput(page.id, slot, tile, input) },
                onTileClick = { slot, tile ->
                    if (tile.control == "trackpad") trackpad = tile
                    else onTileClick(page.id, slot, tile)
                })
        }
        val count = minOf(9, pages.size)
        val first = (current - count / 2).coerceIn(0, pages.size - count)
        Row(Modifier.align(Alignment.CenterHorizontally).widthIn(min = 148.dp).height(22.dp)
            .clip(RoundedCornerShape(50))
            .clickable(role = Role.Button) { menuOpen = true }
            .semantics {
                contentDescription = "Choose page"
                stateDescription = currentPage.name + ", page " + (current + 1) + " of " + pages.size
            },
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

    if (menuOpen) Dialog(onDismissRequest = { menuOpen = false }) {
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
                    itemsIndexed(pages, key = { _, page -> page.id }) { index, page ->
                        val selectedPage = index == current
                        val ink = if (selectedPage) Ice else Color.White
                        DropdownMenuItem(
                            leadingIcon = {
                                if (page.pageNumber > 0) Text(page.pageNumber.toString().padStart(2, '0'),
                                    color = SecondaryText, fontSize = 12.sp)
                                else Icon(Icons.Default.Bolt, null, Modifier.size(18.dp), tint = Ice)
                            },
                            text = { Text(page.name, color = ink, maxLines = 1, overflow = TextOverflow.Ellipsis) },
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
