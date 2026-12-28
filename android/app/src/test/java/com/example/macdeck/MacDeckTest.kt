package com.example.macdeck

import kotlinx.serialization.json.Json
import kotlinx.serialization.json.jsonObject
import kotlinx.serialization.json.jsonPrimitive
import org.junit.Assert.*
import org.junit.Test

class MacDeckTest {
    private val key = DeckTile("one", 0, SystemControlTile("volumeUp"), iconData = "YWJj")
    private val page = DeckPage("main", "Main", 1, listOf(key, null))

    @Test fun neoKeepsBothLegacySlotsAndNeverCreatesAnEmptyScreen() {
        val keys = List(20) { key.copy(id = "key$it", slotIndex = it) }
        for (rows in 2..4) {
            val columns = deckColumns(rows)
            assertEquals(listOf(4, 5, 5)[rows - 2], columns)
            val screens = listOf(page.copy(tiles = keys)).screens(rows)
            assertEquals(if (rows == 2) 2 else 1, screens.size)
            assertEquals(screens.size, screens.map { it.id }.distinct().size)
            val visible = screens.flatMap { it.grid.tiles.take(columns * rows) }.filterNotNull()
            assertEquals(keys.take(rows * 5), visible)
            assertTrue(screens.all { it.page.id == "main" })
        }
        val later = page.copy(tiles = List(9) { null } + keys[9])
        val only = listOf(later).screens(2).single()
        assertEquals(8, only.offset)
        assertEquals(page.name, only.name)
        assertEquals(9, only.grid.tiles[1]?.slotIndex)
        assertEquals(1, listOf(page).screens(2).size)
        assertEquals(2, listOf(LockedPage.page).screens(2).size)
    }

    @Test fun draftsAreFilteredAfterSyncAndStaleSwitchesAreIgnored() {
        val draft = DeckPage("draft", "New", 2, List(19) { null } + key.copy(slotIndex = 19))
        val waiting = AppUiState.Paired()
        assertFalse(waiting.hasSnapshot)
        val empty = waiting.requestPage("draft").withPages(listOf(draft), 2)
        assertTrue(empty.hasSnapshot)
        assertTrue(empty.pages.isEmpty())
        assertNull(empty.targetPageID)
        assertSame(empty, empty.requestPage("draft"))
        val phone = empty.withPages(listOf(page, draft), 3)
        assertEquals(listOf(page), phone.pages)
        val added = phone.withPages(listOf(page, draft), 4)
        assertNull(added.targetPageID)
        assertEquals(listOf(page, draft), added.pages)
        assertEquals("draft", added.requestPage("draft").targetPageID)
        val locked = AppUiState.Paired(isLocked = true)
        assertSame(locked, locked.withPages(listOf(page), 2).requestPage(page.id))
    }

    @Test fun manualAddressesStayOnTheLocalNetwork() {
        for (value in listOf("10.0.2.2", "192.168.0.9", "172.16.0.1", "172.31.255.10", "169.254.3.8")) {
            val host = checkNotNull(localComputer(" $value "))
            assertTrue(host.isManual)
            assertEquals(value, host.host)
            assertEquals(62233, host.port)
        }
        for (value in listOf("", "8.8.8.8", "127.0.0.1", "172.32.0.1", "localhost", "10.01.1.2", "10.1.+2.3",
                             "10.0.1", "10.0.1.256", "10.0.1.1:80", "https://10.0.1.1")) {
            assertNull(value, localComputer(value))
        }
    }

    @Test fun onlyRetryTheSameAdvertisedServiceAtAPrivateAddress() {
        val host = "studio-uuid"
        val saved = rememberedComputer("Studio", "Studio", "192.168.1.9", host)!!
        assertFalse(saved.isManual)
        assertEquals(host, saved.hostId)
        assertNull(rememberedComputer("Other", "Studio", saved.host, host))
        assertNull(rememberedComputer("Studio", "Studio", "8.8.8.8", host))
        assertNull(rememberedComputer("Studio", "Studio", null, host))
        assertNull(rememberedComputer("Studio", "Studio", saved.host, ""))
    }

    @Test fun commandsIdentifyTheVisibleKeyAndOptIntoIconReuse() {
        val trigger = TriggerSlotCommand("main", 0, key.id)
        val command = Json.parseToJsonElement(clientJson.encodeToString(ClientCommand.serializer(), trigger)).jsonObject
        assertEquals("TRIGGER_SLOT", command["command"]?.jsonPrimitive?.content)
        assertEquals("one", command["tileID"]?.jsonPrimitive?.content)
        val hello = HelloCommand("phone", "Test", 2, 2, "nonce", supportsIconReuse = true, reportsPage = true)
        val encoded = clientJson.encodeToString(ClientCommand.serializer(), hello)
        assertEquals(hello, clientJson.decodeFromString<ClientCommand>(encoded))
        assertTrue(encoded.contains("\"supportsIconReuse\":true"))
        assertTrue(encoded.contains("\"reportsPage\":true"))
        val pause = clientJson.encodeToString(ClientCommand.serializer(), PageVisibleCommand(null))
        assertEquals(PageVisibleCommand(null), clientJson.decodeFromString<ClientCommand>(pause))
        val request = PageVisibleCommand(null, 199, 5)
        val encodedRequest = clientJson.encodeToString(ClientCommand.serializer(), request)
        assertEquals(request, clientJson.decodeFromString<ClientCommand>(encodedRequest))
        assertEquals("199", Json.parseToJsonElement(encodedRequest).jsonObject["artwork"]?.jsonPrimitive?.content)
        val answer = """{"type":"keyArtwork","revision":199,"keys":[{"slot":7,"image":"YWJj","title":"Mute"}]}"""
        assertEquals(KeyArtwork(199, listOf(StreamDeckArtwork(7, "YWJj", "Mute"))), json.decodeFromString<ServerMessage>(answer))
    }

    @Test fun expandingKeysNeverHideAssignedSlotsInEitherOrientation() {
        val wide = key.copy(span = "large")
        val layout = page.copy(tiles = listOf(wide, null, key.copy(id = "two", slotIndex = 2)))
        assertEquals(KeyCell(0, 2, 2), layout.cells(5, 2).first())
        assertEquals(7, layout.cells(5, 2).size)
        val portrait = layout.cells(2, 5)
        assertEquals(KeyCell(0, 2, 2), portrait.first())
        assertEquals(7, portrait.size)
        assertEquals(4, portrait.first { it.index == 2 }.position)
        assertEquals(7, portrait.map { it.position }.distinct().size)
        assertEquals(5, layout.cells(4, 2).size)
        assertEquals(5, layout.cells(2, 4).size)
        assertEquals(4, layout.cells(2, 4).first { it.index == 2 }.position)
        val neoEdge = page.copy(tiles = listOf(null, null, null, wide))
        assertEquals(8, neoEdge.cells(4, 2).size)
        val crowded = layout.copy(tiles = listOf(wide, key.copy(slotIndex = 1)))
        assertEquals(10, crowded.cells(2, 5).size)
        assertEquals(KeyCell(1, 1, 1), crowded.cells(2, 5)[1])
        val boundary = page.copy(tiles = listOf(null, null, null, null, wide))
        assertEquals(10, boundary.cells(5, 2).size)
        val input = KeyInputCommand("main", 0, key.id, KeyInput("hold"))
        val json = clientJson.encodeToString(ClientCommand.serializer(), input)
        assertTrue(json.contains("\"dx\":0") && json.contains("\"dy\":0"))
        assertEquals(input, clientJson.decodeFromString<ClientCommand>(json))
    }

    @Test fun oldHostAndNewHostLabelsAreReadable() {
        val old = """{"type":"pageSync","page":[{"id":"p","name":"Main","pageNumber":1,"tiles":[{"id":"1","slotIndex":0,"tileType":{"type":"systemControl","action":"volumeUp"},"iconData":"YWJj"}]}]}"""
        val decoded = json.decodeFromString<ServerMessage>(old) as PageSync
        assertEquals("Vol +", decoded.page.single().tiles[0]?.label)
        assertSame(decoded, decoded.restoreIcons(emptyList()))
        assertEquals("Start Session", key.copy(customLabel = "Start Session").label)
        assertEquals("Unlock Mac", SystemControlTile("unlockMac").defaultLabel())
    }

    @Test fun iconsFollowPageIdentityAcrossReorderingAndCanBeCleared() {
        val other = page.copy(id = "other", tiles = listOf(key.copy(iconData = "eHl6")))
        val changed = key.copy(customLabel = "Music", iconData = null, reuseIcon = true, isActive = true)
        val update = PageSync(listOf(other, page.copy(tiles = listOf(changed, null))))
        val restored = update.restoreIcons(listOf(page, other))!!
        assertEquals(changed.copy(iconData = key.iconData, reuseIcon = false), restored.page[1].tiles[0])
        assertEquals("eHl6", restored.page.first().tiles[0]?.iconData)
        val cleared = PageSync(listOf(page.copy(tiles = listOf(key.copy(iconData = null)))))
        assertNull(cleared.restoreIcons(restored.page)!!.page[0].tiles[0]?.iconData)
        assertNull(update.restoreIcons(listOf(other)))
        assertNull(update.restoreIcons(listOf(page.copy(tiles = emptyList()))))
    }

    @Test fun rejectAmbiguousPageAndKeyIdentitiesBeforeRendering() {
        assertNull(PageSync(listOf(page, page)).restoreIcons(emptyList()))
        assertNull(PageSync(listOf(page.copy(id = ""))).restoreIcons(emptyList()))
        for (tiles in listOf(listOf(key.copy(slotIndex = 1)), listOf(key.copy(id = "")), List(21) { null })) {
            val invalid = listOf(page.copy(tiles = tiles))
            assertNull(PageSync(invalid).restoreIcons(emptyList()))
            assertNull(PageSync(invalid, partial = true).restoreIcons(listOf(page)))
        }
    }

    @Test fun partialUpdatesKeepOtherPagesAndRequireABase() {
        val other = page.copy(id = "second")
        val changed = key.copy(iconData = null, reuseIcon = true, detail = "55%")
        val patch = PageSync(listOf(page.copy(tiles = listOf(changed, null))), partial = true, reportsPage = true)
        val merged = patch.restoreIcons(listOf(other, page))!!
        assertFalse(merged.partial)
        assertTrue(merged.reportsPage)
        assertSame(other, merged.page.first())
        assertEquals("55%", merged.page.last().tiles[0]?.detail)
        assertEquals(key.iconData, merged.page.last().tiles[0]?.iconData)
        assertNull(patch.restoreIcons(emptyList()))
        assertNull(patch.restoreIcons(listOf(other)))
        assertNull(patch.copy(page = patch.page + patch.page).restoreIcons(listOf(page)))
    }

    @Test fun onlyContinuousAdjustmentsRepeat() {
        val locked = LockedPage.page.tiles
        assertEquals(listOf(LockedPage.UNLOCK_SLOT_INDEX),
            locked.indices.filter { locked[it]?.tileType == SystemControlTile("unlockMac") })
        assertTrue(key.repeats)
        assertTrue(key.copy(tileType = SystemControlTile("brightnessDown")).repeats)
        for (action in listOf("unlockMac", "mute", "sleepMac", "emptyTrash", "screenRecord", "playPause")) {
            assertFalse(key.copy(tileType = SystemControlTile(action)).repeats)
        }
        assertFalse(key.copy(tileType = ShortcutTile("Multi Action")).repeats)
    }
}
