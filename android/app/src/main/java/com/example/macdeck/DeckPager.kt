package com.example.macdeck

import androidx.compose.animation.AnimatedContent
import androidx.compose.animation.EnterExitState
import androidx.compose.animation.core.LinearEasing
import androidx.compose.animation.core.animateFloat
import androidx.compose.animation.core.LinearOutSlowInEasing
import androidx.compose.animation.core.tween
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.animation.scaleOut
import androidx.compose.animation.togetherWith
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
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.zIndex
import coil.ImageLoader
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeoutOrNull

// One frame clock for both surfaces. Only the arriving deck needs per-key layers.
internal fun Modifier.deckArrival(progress: State<Float>?, column: Int, columns: Int, fromRight: Boolean): Modifier {
    if (progress == null) return this
    val order = if (fromRight) columns - 1 - column else column
    val direction = if (fromRight) 1f else -1f
    return graphicsLayer {
        val fraction = ((progress.value - order * .065f) / .74f).coerceIn(0f, 1f)
        val remaining = 1f - LinearOutSlowInEasing.transform(fraction)
        translationX = direction * size.width * .19f * remaining
        rotationY = direction * 24f * remaining
        scaleX = 1f - remaining * .16f
        scaleY = scaleX
        alpha = 1f - remaining
    }
}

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
    onDeckChange: ((Boolean) -> Unit)? = null,
    onArtwork: (Long, Int) -> Unit = { _, _ -> },
    onLayoutChange: (Int) -> Unit = {},
    deviceRows: Int = rows.coerceAtMost(3)
) {
    val device = display?.takeIf { !state.isLocked && !state.isDisconnected && it.model.rows == deviceRows }
    val pages = state.pages
    val available = !state.isLocked && !state.isDisconnected && (device != null || deviceStatus != null)
    val elgato = available && (preferElgato || pages.isEmpty())
    if (pages.isEmpty() && !elgato) return
    val ids = pages.map { it.id }
    val firstUser = pages.indexOfFirst { it.pageNumber > 0 }.coerceAtLeast(0)
    val pager = rememberPagerState(initialPage = firstUser, pageCount = { pages.size })
    val scope = rememberCoroutineScope()
    var menuOpen by remember(elgato) { mutableStateOf(false) }
    var lastUserPage by rememberSaveable { mutableStateOf(ids.getOrNull(firstUser).orEmpty()) }
    var lastPage by rememberSaveable { mutableStateOf(lastUserPage) }

    // Resolve by ID before reporting visibility. An insertion can change the page at the old index.
    val reportPage by rememberUpdatedState(onVisible)
    LaunchedEffect(device, elgato) {
        if (!elgato || device == null) return@LaunchedEffect
        // Collect a whole layout burst in one request. Animations must never delay key events.
        var last = 0L
        var pending = 0
        while (true) {
            delay(8)
            device.changes.tryReceive()
            val revision = device.revision
            val changed = device.changedSince(last)
            last = revision
            // Retry missed keys with the next batch even if a live meter never goes idle.
            val requested = changed or (pending and device.changedSince(0))
            pending = changed
            if (requested != 0) onArtwork(revision, requested)
            delay(110)
            // The editor may publish the layer after a burst of LCD frames. Retry only
            // unresolved slots once it settles, including the last batch of a page change.
            val more = withTimeoutOrNull(230) { device.changes.receiveCatching().isSuccess }
            if (more == false) break
            if (more == true) continue
            val missing = pending and device.changedSince(0)
            pending = 0
            if (missing != 0) {
                onArtwork(device.revision, missing)
                delay(110)
                // Newly placed keys can reach the LCD before the profile is written.
                val newer = withTimeoutOrNull(1250) { device.changes.receiveCatching().isSuccess }
                if (newer == false) break
                if (newer == true) continue
                val late = missing and device.changedSince(0)
                if (late != 0) onArtwork(device.revision, late)
            }
            if (device.changes.receiveCatching().isClosed) break
        }
    }
    LaunchedEffect(ids, state.targetPageID, state.isDisconnected, elgato) {
        if (elgato) {
            state.targetPageID?.let(onPageShown)
            reportPage(null)
            return@LaunchedEffect
        }
        fun restored(id: String) = ids.indexOf(id).takeIf { it >= 0 }
        val requested = pages.indexOfFirst { it.id == state.targetPageID }
        val index = if (requested >= 0) requested else restored(lastPage) ?: restored(lastUserPage) ?: firstUser
        if (index != pager.currentPage || pager.isScrollInProgress) pager.scrollToPage(index)
        lastPage = ids[index]
        if (requested >= 0) onPageShown(pages[requested].id)
        snapshotFlow { pager.settledPage }.collect { settled ->
            val item = pages.getOrNull(settled) ?: return@collect
            lastPage = item.id
            if (!state.isDisconnected && !state.isLocked) reportPage(item.id)
            if (item.pageNumber > 0) lastUserPage = item.id
        }
    }

    AnimatedContent(
        targetState = elgato,
        modifier = Modifier.fillMaxSize(),
        transitionSpec = {
            fadeIn(tween(100)) togetherWith (fadeOut(tween(94)) + scaleOut(tween(114), targetScale = .945f))
        },
        label = "Switch decks"
    ) { showDevice ->
        val reveal = transition.animateFloat({ tween(224, easing = LinearEasing) }, label = "Key cascade") {
            if (it == EnterExitState.PreEnter) 0f else 1f
        }
        val arrival = reveal.takeIf { transition.currentState == EnterExitState.PreEnter && transition.targetState == EnterExitState.Visible }
        // Both surfaces are drawn briefly. Only the selected deck may send key events.
        if (showDevice) {
            DeviceSurface(device, deviceRows, showNames, deviceStatus.orEmpty(), pages.isNotEmpty(),
                onLayoutChange, onSettings, onBack = { onDeckChange?.invoke(false) }, active = elgato, arrival = arrival)
            return@AnimatedContent
        }
        if (pages.isEmpty()) return@AnimatedContent
        val current = pager.currentPage.coerceIn(0, pages.lastIndex)
        fun goTo(index: Int) {
            if (index !in pages.indices) return
            scope.launch { pager.animateScrollToPage(index, animationSpec = tween(160)) }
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
                key = { pages[it].id }, userScrollEnabled = !elgato && !state.isDisconnected
            ) { index ->
                val item = pages[index]
                val pageID = item.id
                FullScreenGrid(item, rows, images, arrival = arrival, showNames = showNames, enabled = !elgato && !state.isDisconnected && !pager.isScrollInProgress,
                    onLevel = { slot, tile, value -> onLevel(pageID, slot, tile, value) },
                    onInput = { slot, tile, input -> onInput(pageID, slot, tile, input) },
                    onTileClick = { slot, tile ->
                        if (tile.control == "trackpad") trackpad = tile
                        else onTileClick(pageID, slot, tile)
                    })
            }
            val picker = if (elgato || state.isLocked) Modifier else Modifier
                .clickable(role = Role.Button) { menuOpen = true }
                .semantics {
                    contentDescription = "Choose page"
                    stateDescription = currentPage.name + ", page " + (current + 1) + " of " + pages.size
                }
            if (!state.isLocked) {
                val switch = onDeckChange != null && !state.isDisconnected
                val height = if (switch) 38.dp else 22.dp
                // Keep the page picker's expanded touch area out of the bottom row.
                BoxWithConstraints(Modifier.fillMaxWidth().height(height).zIndex(-1f), contentAlignment = Alignment.Center) {
                    val compact = switch && maxWidth < 590.dp
                    val room = if (compact) Modifier.fillMaxWidth().padding(end = 104.dp) else Modifier
                    Box(room, contentAlignment = Alignment.Center) {
                        PageDots(current, pages.size, picker)
                    }
                    if (switch) DeckSwitch(Modifier.align(Alignment.CenterEnd).padding(end = 8.dp), enabled = !elgato) {
                        onDeckChange?.invoke(true)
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
}

@Composable
private fun DeckSwitch(modifier: Modifier, enabled: Boolean, onClick: () -> Unit) {
    val shape = RoundedCornerShape(50)
    Row(modifier.fillMaxHeight().width(94.dp).clip(shape)
        .clickable(enabled = enabled, role = Role.Button, onClick = onClick)
        .semantics { contentDescription = "Switch to Elgato Stream Deck" }
        .padding(vertical = 5.dp).heightIn(max = 29.dp)
        .background(Color(0xff1b1d20), shape).border(1.dp, Color(0xff3c3f43), shape),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(5.dp, Alignment.CenterHorizontally)) {
        Icon(Icons.Default.SwapHoriz, null, Modifier.size(17.dp), tint = Color.White)
        Text("Elgato", color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 12.sp, maxLines = 1)
    }
}

@Composable
private fun PageDots(current: Int, total: Int, modifier: Modifier) {
    val count = minOf(9, total)
    val first = (current - count / 2).coerceIn(0, total - count)
    Row(Modifier.widthIn(min = 148.dp).fillMaxHeight()
        .clip(RoundedCornerShape(50))
        .then(modifier),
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
