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
import androidx.compose.ui.draw.clipToBounds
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
import kotlinx.coroutines.delay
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
    onVisible: (String?) -> Unit = {},
    onInput: (String, Int, DeckTile, KeyInput) -> Unit = { _, _, _, _ -> },
    showNames: Boolean = true,
    display: DeckDisplay? = null,
    deviceStatus: String? = null,
    preferElgato: Boolean = false,
    onDeckChange: (Boolean) -> Unit = {},
    onArtwork: (Long, Int) -> Unit = { _, _ -> }
) {
    val device = display?.takeIf { !state.isLocked && !state.isDisconnected && it.model.rows == rows }
    val pages = remember(state.pages, rows) { state.pages.screens(rows) }
    val available = !state.isLocked && !state.isDisconnected && rows in 2..3 && (device != null || deviceStatus != null)
    val elgato = available && (preferElgato || pages.isEmpty())
    if (pages.isEmpty() && !elgato) return
    val ids = pages.map { it.id }
    val firstUser = pages.indexOfFirst { it.page.pageNumber > 0 }.coerceAtLeast(0)
    val pager = rememberPagerState(initialPage = firstUser, pageCount = { pages.size })
    val scope = rememberCoroutineScope()
    var menuOpen by remember { mutableStateOf(false) }
    var lastUserPage by rememberSaveable { mutableStateOf(ids.getOrNull(firstUser).orEmpty()) }
    var lastPage by rememberSaveable { mutableStateOf(lastUserPage) }

    // Resolve by ID before reporting visibility. An insertion can change the page at the old index.
    val reportPage by rememberUpdatedState(onVisible)
    LaunchedEffect(device, elgato) {
        if (!elgato || device == null) return@LaunchedEffect
        // Collect a whole layout burst in one request. Animations must never delay key events.
        var last = 0L
        var opening = true
        do {
            delay(180)
            device.changes.tryReceive()
            val revision = device.revision
            val changed = device.changedSince(last)
            if (changed != 0) onArtwork(revision, changed)
            // The editor can publish the visible layer just after the first LCD frame.
            if (opening) opening = false else last = revision
            delay(720)
        } while (last == 0L || device.changes.receiveCatching().isSuccess)
    }
    LaunchedEffect(ids, state.targetPageID, state.isDisconnected, elgato) {
        if (elgato) {
            state.targetPageID?.let(onPageShown)
            reportPage(null)
            return@LaunchedEffect
        }
        fun restored(id: String): Int? {
            val exact = ids.indexOf(id)
            if (exact >= 0) return exact
            return pages.indexOfFirst { it.page.id == id.substringAfter(':') }.takeIf { it >= 0 }
        }
        val requested = pages.indexOfFirst { it.page.id == state.targetPageID }
        val index = if (requested >= 0) requested else restored(lastPage) ?: restored(lastUserPage) ?: firstUser
        if (index != pager.currentPage || pager.isScrollInProgress) pager.scrollToPage(index)
        lastPage = ids[index]
        if (requested >= 0) onPageShown(pages[requested].page.id)
        snapshotFlow { pager.settledPage }.collect { settled ->
            val item = pages.getOrNull(settled) ?: return@collect
            lastPage = item.id
            if (!state.isDisconnected && !state.isLocked) reportPage(item.page.id)
            if (item.page.pageNumber > 0) lastUserPage = item.id
        }
    }

    val current = pager.currentPage.coerceIn(0, pages.lastIndex.coerceAtLeast(0))
    fun goTo(index: Int) {
        if (index !in pages.indices) return
        if (elgato) {
            lastPage = ids[index]
            onDeckChange(false)
        } else scope.launch { pager.animateScrollToPage(index, animationSpec = tween(160)) }
    }

    val screen = if (elgato) remember(rows) {
        DeckScreen(DeckPage("macdeck.network.device", "Stream Deck", 0, emptyList()))
    } else pages[current]
    val currentPage = screen.page
    var trackpad by remember(screen.id, state.isDisconnected) { mutableStateOf<DeckTile?>(null) }
    trackpad?.let { tile ->
        val key = currentPage.tiles.getOrNull(tile.slotIndex)
        if (key?.id == tile.id && key.control == "trackpad" && !state.isDisconnected && !state.isLocked) {
            Trackpad(tile.label, { onInput(currentPage.id, tile.slotIndex, key, it) }, { trackpad = null })
        } else LaunchedEffect(tile.id) { trackpad = null }
    }

    Column(Modifier.fillMaxSize()) {
        if (elgato) {
            Box(Modifier.fillMaxWidth().weight(1f), contentAlignment = Alignment.Center) {
                if (device == null) InfoScreen("Waiting for Stream Deck", deviceStatus.orEmpty(), busy = false)
                else FullScreenGrid(screen.grid, rows, images, true, { _, _ -> }, showNames = showNames, display = device)
            }
        } else HorizontalPager(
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
                stateDescription = if (elgato) "Elgato Stream Deck" else screen.name + ", page " + (current + 1) + " of " + pages.size
            }
        if (!state.isLocked || rows == 2) {
            val switch = available && pages.isNotEmpty()
            val height = when {
                rows == 2 -> 48.dp
                switch -> 38.dp
                else -> 22.dp
            }
            // Keep the page picker's expanded touch area out of the bottom row.
            BoxWithConstraints(Modifier.fillMaxWidth().height(height).clipToBounds(), contentAlignment = Alignment.Center) {
                val compact = switch && maxWidth < 590.dp
                val room = if (compact) Modifier.fillMaxWidth().padding(end = 104.dp) else Modifier
                Box(room, contentAlignment = Alignment.Center) {
                    when {
                        rows == 2 && elgato && device != null -> DeviceBar(device, picker)
                        elgato -> Row(picker.fillMaxHeight().padding(horizontal = 12.dp),
                            verticalAlignment = Alignment.CenterVertically) {
                            Text("Stream Deck", color = SecondaryText, fontSize = 12.sp)
                            Icon(Icons.Default.ExpandMore, null, Modifier.size(16.dp), tint = SecondaryText)
                        }
                        rows == 2 -> NeoBar(screen.name, current, pages.size, !state.isDisconnected, picker, ::goTo)
                        else -> PageDots(current, pages.size, picker)
                    }
                }
                if (switch) DeckSwitch(elgato, Modifier.align(Alignment.CenterEnd).padding(end = 8.dp)) {
                    onDeckChange(!elgato)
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
                        val selectedPage = !elgato && index == current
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
private fun DeckSwitch(elgato: Boolean, modifier: Modifier, onClick: () -> Unit) {
    val target = if (elgato) "MacDeck" else "Elgato"
    val shape = RoundedCornerShape(50)
    Row(modifier.fillMaxHeight().width(94.dp).clip(shape)
        .clickable(role = Role.Button, onClick = onClick)
        .semantics { contentDescription = if (elgato) "Switch to MacDeck" else "Switch to Elgato Stream Deck" }
        .padding(vertical = 5.dp).heightIn(max = 29.dp)
        .background(Color(0xff1b1d20), shape).border(1.dp, Color(0xff3c3f43), shape),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp, Alignment.CenterHorizontally)) {
        Icon(Icons.Default.SwapHoriz, null, Modifier.size(17.dp), tint = Color.White)
        Text(target, color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 12.sp, maxLines = 1)
    }
}

@Composable
private fun PageDots(current: Int, total: Int, picker: Modifier) {
    val count = minOf(9, total)
    val first = (current - count / 2).coerceIn(0, total - count)
    Row(Modifier.widthIn(min = 148.dp).fillMaxHeight()
        .clip(RoundedCornerShape(50))
        .then(picker),
        horizontalArrangement = Arrangement.spacedBy(6.dp, Alignment.CenterHorizontally),
        verticalAlignment = Alignment.CenterVertically) {
        repeat(count) { i ->
            val index = first + i
            val edge = i == 0 && first > 0 || i == count - 1 && index < total - 1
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
