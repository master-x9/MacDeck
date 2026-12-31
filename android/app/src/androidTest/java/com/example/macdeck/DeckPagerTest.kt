package com.example.macdeck

import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.Typeface
import android.os.Build
import android.util.Base64
import android.view.SoundEffectConstants
import android.view.View
import androidx.compose.foundation.layout.size
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.semantics.SemanticsProperties
import androidx.biometric.BiometricManager.Authenticators
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.toPixelMap
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.StateRestorationTester
import androidx.compose.ui.test.junit4.createComposeRule
import androidx.compose.ui.unit.dp
import org.junit.Assert.*
import org.junit.Rule
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.runner.RunWith
import org.junit.Test
import java.io.ByteArrayOutputStream

@RunWith(AndroidJUnit4::class)
class DeckPagerTest {
    @get:Rule val compose = createComposeRule()
    private val page = DeckPage("main", "Main", 1, listOf(
        DeckTile("volume", 0, SystemControlTile("volumeUp"), "Level", "invalid!"),
        DeckTile("play", 1, SystemControlTile("playPause"), "Play")
    ))
    private val state = mutableStateOf(AppUiState.Paired(listOf(page)))
    private val rows = mutableStateOf(2)
    private val presses = mutableListOf<String>()
    private val seen = mutableListOf<String?>()
    private val levels = mutableListOf<Int>()
    private val inputs = mutableListOf<KeyInput>()

    private fun squareKey(node: SemanticsNodeInteraction) {
        val bounds = node.fetchSemanticsNode().boundsInRoot
        assertTrue(bounds.width > 0)
        assertEquals(bounds.width, bounds.height, 1f)
    }

    private fun bottomControls(keys: Int) {
        val root = compose.onRoot().fetchSemanticsNode().boundsInRoot
        val controls = listOf("Stream Deck", "Switch to MacDeck").map { label ->
            compose.onNodeWithContentDescription(label, useUnmergedTree = true).assertIsDisplayed().assertHasClickAction()
                .assertWidthIsAtLeast(48.dp).assertHeightIsAtLeast(48.dp).fetchSemanticsNode().boundsInRoot
        }
        assertTrue(controls.first().center.x < root.width * .25f)
        assertTrue(controls.last().center.x > root.width * .75f)
        assertTrue(controls.all { it.center.y > root.height * .75f })
        for (index in 1..keys) {
            val key = compose.onNodeWithContentDescription("Stream Deck key $index").fetchSemanticsNode().boundsInRoot
            assertFalse(controls.any { it.overlaps(key) })
        }
    }

    private fun currentPage(name: String) {
        val pages = state.value.pages
        val index = pages.indexOfFirst { it.name == name }
        compose.onNodeWithContentDescription("Choose page")
            .assert(hasStateDescription(name + ", page " + (index + 1) + " of " + pages.size))
    }

    private fun choose(name: String) {
        compose.onNodeWithContentDescription("Choose page").performClick()
        compose.onNodeWithText(name).performClick()
    }

    private fun render(showNames: Boolean = true) {
        compose.setContent {
            DeckPager(state.value, rows.value, rememberDeckImages(),
                { _, _, tile -> presses.add(tile.id) },
                { state.value = state.value.copy(targetPageID = null) }, {}, {}, { _, _, _, value -> levels.add(value) },
                showNames = showNames, onVisible = { seen.add(it) }, onInput = { _, _, _, value -> inputs.add(value) })
        }
    }

    @Test fun addingFirstKeyToDraftKeepsVisiblePageEvenWhenInsertedBeforeIt() {
        val draft = DeckPage("draft", "Draft", 1, emptyList())
        val ready = draft.copy(tiles = listOf(DeckTile("new", 0, ShortcutTile("New key"))))
        render()
        compose.runOnIdle { state.value = state.value.withPages(listOf(draft, page), 2) }
        currentPage("Main")
        compose.onNodeWithContentDescription("Previous page").assertDoesNotExist()
        compose.runOnIdle { state.value = state.value.withPages(listOf(ready, page), 2) }
        currentPage("Main")
        compose.runOnIdle { assertEquals(setOf("main"), seen.toSet()) }
        choose("Draft")
        compose.onNodeWithText("New key").assertIsDisplayed()
        compose.runOnIdle { state.value = state.value.withPages(listOf(draft, page), 2) }
        currentPage("Main")
    }

    @Test fun addressDialogOnlyConnectsToALocalComputer() {
        var chosen: DiscoveredMac? = null
        compose.setContent { AddressDialog(AppUiState.EnterAddress(""), { chosen = it }, {}) }
        val field = compose.onNode(hasSetTextAction())
        val connect = compose.onNodeWithText("Connect")
        field.performTextInput("example.com")
        connect.assertIsNotEnabled()
        field.performImeAction()
        compose.runOnIdle { assertNull(chosen) }
        field.performTextReplacement("10.0.2.2")
        field.performImeAction()
        compose.runOnIdle {
            assertEquals(localComputer("10.0.2.2"), chosen)
            chosen = null
        }
        connect.assertIsEnabled().performClick()
        compose.runOnIdle { assertEquals(localComputer("10.0.2.2"), chosen) }
    }

    @Test fun labelsAndSettingsStayAccessibleAndDisconnectDisablesKeys() {
        render()
        compose.onNodeWithText("Level").assertIsDisplayed().performClick()
        compose.onNodeWithContentDescription("Settings").assertDoesNotExist()
        compose.onNodeWithContentDescription("Choose page").performClick()
        compose.onNodeWithContentDescription("Sync deck").assertIsDisplayed()
        compose.onNodeWithContentDescription("Settings").assertIsDisplayed().performClick()
        compose.runOnIdle {
            assertEquals(listOf("volume"), presses)
            state.value = state.value.copy(isDisconnected = true)
        }
        compose.onNodeWithText("Level").assertIsNotEnabled()
    }

    @Test fun iconOnlyKeysKeepAccessibleNamesAndActions() {
        render(showNames = false)
        compose.onNodeWithText("Level").assertDoesNotExist()
        compose.onNodeWithText("Play").assertDoesNotExist()
        compose.onNodeWithContentDescription("Play").assertIsDisplayed().performClick()
        compose.runOnIdle { assertEquals(listOf("play"), presses) }
        currentPage("Main")
    }

    @Test fun liveGraphUpdatesKeepBothMemoryValuesAndShortcutButtonsTappable() {
        val memory = DeckTile("memory", 0, ShortcutTile("Memory"),
            detail = "7.5 GB used\n8.5 GB left", samples = listOf(47))
        val keys = listOf(memory, DeckTile("find", 1, ShortcutTile("MACRO|3|1048576"), "Find"),
            DeckTile("desktop", 2, SystemControlTile("desktop"), "Desktop"))
        state.value = AppUiState.Paired(listOf(page.copy(tiles = keys)))
        rows.value = 4
        render(showNames = false)
        compose.onNodeWithText("7.5 GB used").assertIsDisplayed()
        val change = memory.copy(detail = "8.0 GB used\n8.0 GB left", samples = (-1..101).toList())
        compose.runOnIdle {
            state.value = state.value.withPages(listOf(page.copy(tiles = listOf(change) + keys.drop(1))), 4)
        }
        compose.onNodeWithText("8.0 GB used").assertIsDisplayed()
        compose.onNodeWithText("8.0 GB left").assertIsDisplayed()
        compose.onNodeWithContentDescription("Find").performTouchInput { click() }
        compose.onNodeWithContentDescription("Desktop").performTouchInput { click() }
        compose.runOnIdle { assertEquals(listOf("find", "desktop"), presses) }
    }

    @Test fun mixerDragSendsTheFinalLevelWithoutTriggeringMute() {
        val key = DeckTile("mixer", 0, ShortcutTile("Mixer"), level = 30, control = "slider")
        state.value = AppUiState.Paired(listOf(page.copy(tiles = listOf(key))))
        render()
        val mixer = compose.onNodeWithText("Mixer")
        mixer.performTouchInput { swipe(bottomCenter, topCenter, durationMillis = 310) }
        compose.runOnIdle {
            assertTrue("Levels $levels", levels.size in 1..6)
            assertTrue(levels.last() >= 98)
            assertTrue(presses.isEmpty())
            state.value = AppUiState.Paired(listOf(page.copy(tiles = listOf(key.copy(control = "dial", level = 80)))))
        }
        mixer.performTouchInput { swipe(center, bottomCenter, durationMillis = 310) }
        compose.runOnIdle {
            assertTrue(levels.last() in 20..60)
            assertTrue(presses.isEmpty())
        }
        mixer.performClick()
        compose.runOnIdle { assertEquals(listOf("mixer"), presses) }
    }

    @Test fun boundGesturesOverrideRepeatAndSwipeOnlyInTheirDirection() {
        val key = page.tiles.first()!!.copy(span = "wide",
            gestureLabels = mapOf("hold" to "Hold", "left" to "Next app", "double" to "Double", "up" to "Up"))
        state.value = AppUiState.Paired(listOf(page.copy(tiles = listOf(key)), page.copy(id = "later", name = "Later")))
        render()
        val button = compose.onNodeWithText("Level")
        button.performTouchInput { swipe(centerRight, centerLeft) }
        button.performTouchInput { swipe(bottomCenter, topCenter) }
        button.performTouchInput { doubleClick() }
        compose.mainClock.advanceTimeBy(600)
        button.performTouchInput { down(center) }
        compose.mainClock.advanceTimeBy(800)
        button.performTouchInput { up() }
        compose.runOnIdle {
            assertEquals(listOf("left", "up", "double", "hold"), inputs.map { it.kind })
            assertTrue(presses.isEmpty())
        }
        currentPage("Main")
        choose("Later")
        currentPage("Later")
    }

    @Test fun trackpadConsumesTouchesAndClosesWhenKeyIsRemoved() {
        val key = DeckTile("pad", 0, ShortcutTile("Control"), control = "trackpad", span = "large")
        state.value = AppUiState.Paired(listOf(page.copy(tiles = listOf(key))))
        render()
        compose.onNodeWithText("Control").performClick()
        val pad = compose.onNodeWithContentDescription("Trackpad surface")
        pad.performTouchInput { click() }
        pad.performTouchInput { swipe(center, centerRight, durationMillis = 160) }
        pad.performTouchInput {
            down(0, centerLeft + Offset(25f, 0f))
            down(1, center)
            moveBy(0, Offset(0f, 50f))
            moveBy(1, Offset(0f, 50f))
            up(1)
            up(0)
        }
        compose.onNodeWithText("Right click").performClick()
        compose.onNodeWithContentDescription("Next app").performClick()
        compose.runOnIdle {
            assertEquals(listOf("click", "move", "scroll", "rightClick", "nextApp"), inputs.map { it.kind }.distinct())
            assertTrue(inputs.filter { it.kind == "move" }.sumOf { it.dx } > 0)
            assertTrue(inputs.all { it.dx in -512..512 && it.dy in -512..512 })
            assertTrue(presses.isEmpty())
            state.value = AppUiState.Paired(listOf(page))
        }
        pad.assertDoesNotExist()
    }

    @Test fun unlockPromptRequiresStrongBiometricsOrDeviceAuthentication() {
        val prompt = unlockPrompt()
        val strong = Authenticators.BIOMETRIC_STRONG
        if (Build.VERSION.SDK_INT in 28..29) {
            assertEquals(strong, prompt.allowedAuthenticators)
            assertEquals("Cancel", prompt.negativeButtonText)
        } else {
            assertEquals(strong or Authenticators.DEVICE_CREDENTIAL, prompt.allowedAuthenticators)
        }
    }

    @Test fun layoutSettingsOnlyApplyOnSave() {
        var saved: Pair<String, Int>? = null
        var allowPortrait = false
        var showNames = true
        var device = false
        compose.setContent { SettingsDialog("My phone", 2, false, true, {}, { name, count, portrait, names, enabled ->
            device = enabled
            saved = name to count
            allowPortrait = portrait
            showNames = names
        }, {}, {}, {}) }
        compose.onNodeWithText("Stream Deck device").performScrollTo().assertIsOff().performClick()
        compose.onNodeWithText("Allow portrait").performScrollTo().assertIsOff().performClick()
        compose.onNodeWithText("Allow portrait").assertIsOn()
        compose.onNodeWithText("Show key names").performScrollTo().assertIsOn().performClick()
        compose.onNodeWithText("Show key names").assertIsOff()
        for (count in 2..4) compose.onNodeWithText("5 × $count").performScrollTo().performClick()
        compose.onNodeWithText("Neo").assertDoesNotExist()
        compose.onNodeWithText("MK.2").assertDoesNotExist()
        compose.runOnIdle { assertNull(saved); assertFalse(allowPortrait); assertTrue(showNames) }
        compose.onNodeWithText("Save").performClick()
        compose.runOnIdle { assertEquals("My phone" to 4, saved); assertTrue(allowPortrait); assertFalse(showNames); assertTrue(device) }
    }

    @Test fun aHostSwitchCanReachANewPageAfterInitialComposition() {
        render()
        val second = page.copy(id = "later", name = "Later", tiles = listOf(
            DeckTile("link", 0, ShortcutTile("Go back"))
        ))
        compose.runOnIdle {
            state.value = AppUiState.Paired(listOf(page, second), targetPageID = second.id)
        }
        compose.onNodeWithText("Go back").assertIsDisplayed().performClick()
        compose.runOnIdle {
            assertEquals(listOf("link"), presses)
            assertEquals(second.id, seen.last())
        }
        choose("Main")
        compose.onNodeWithText("Play").assertIsDisplayed()
        compose.runOnIdle {
            assertEquals(page.id, seen.last())
            state.value = AppUiState.Paired(listOf(second))
        }
        compose.onNodeWithText("Go back").assertIsDisplayed()
    }

    @Test fun hostSwitchStaysOnAnExistingFolderAfterRecreation() {
        val restore = StateRestorationTester(compose)
        val folder = page.copy(id = "folder", name = "Studio", tiles = emptyList())
        state.value = AppUiState.Paired(listOf(page, folder))
        restore.setContent {
            DeckPager(state.value, rows.value, rememberDeckImages(), { _, _, _ -> },
                { state.value = state.value.copy(targetPageID = null) }, {}, {}, onVisible = { seen.add(it) })
        }
        compose.runOnIdle { state.value = state.value.copy(targetPageID = folder.id) }
        currentPage("Studio")
        restore.emulateSavedInstanceStateRestore()
        currentPage("Studio")
        compose.runOnIdle { assertEquals(folder.id, seen.last()) }
    }

    @Test fun holdingVolumeRepeatsButHoldingPlayRunsOnce() {
        render()
        compose.onNodeWithText("Level").performTouchInput { down(center) }
        compose.mainClock.advanceTimeBy(1050)
        compose.onNodeWithText("Level").performTouchInput { up() }
        compose.waitForIdle()
        val count = presses.size
        assertTrue("Expected repeated adjustments, got $count", count > 1)
        compose.mainClock.advanceTimeBy(400)
        assertEquals(count, presses.size)
        compose.onNodeWithText("Play").performTouchInput { longClick() }
        compose.runOnIdle { assertEquals(1, presses.count { it == "play" }) }
    }

    @Test fun livePagesDoNotDisplaceTheUsersPage() {
        val live = DeckPage("live", "Running", 0, emptyList())
        val second = DeckPage("two", "Music", 2, emptyList())
        state.value = AppUiState.Paired(listOf(live, page, second))
        render()
        currentPage("Main")
        choose("Music")
        currentPage("Music")
        compose.runOnIdle { state.value = AppUiState.Paired(listOf(page, second)) }
        currentPage("Music")
        compose.runOnIdle { state.value = AppUiState.Paired(listOf(live, page, second), targetPageID = live.id) }
        currentPage("Running")
        compose.runOnIdle { state.value = AppUiState.Paired(listOf(page, second)) }
        currentPage("Music")
    }

    @Test fun changingAnActionWhileHeldStopsTheGesture() {
        assertHoldStops(page.tiles.first()!!.copy(tileType = SystemControlTile("volumeDown")))
    }

    @Test fun assigningAHoldGestureStopsAnExistingRepeat() {
        assertHoldStops(page.tiles.first()!!.copy(gestureLabels = mapOf("hold" to "Play")))
    }

    private fun assertHoldStops(changed: DeckTile) {
        render()
        val key = compose.onNodeWithText("Level")
        compose.mainClock.autoAdvance = false
        key.performTouchInput { down(center) }
        // Replace the key immediately after a repeat, before the next one is due.
        compose.mainClock.advanceTimeUntil(timeoutMillis = 2_000) { presses.size >= 3 }
        val count = compose.runOnIdle {
            assertTrue(presses.size > 1)
            state.value = AppUiState.Paired(listOf(page.copy(tiles = listOf(changed))))
            presses.size
        }
        compose.mainClock.advanceTimeByFrame()
        compose.waitForIdle()
        compose.mainClock.advanceTimeBy(500)
        key.performTouchInput { up() }
        compose.mainClock.autoAdvance = true
        compose.runOnIdle {
            assertEquals(count, presses.size)
            assertTrue(inputs.isEmpty())
        }
    }

    @Test fun twoRowsKeepAllTenMacDeckSlotsOnOnePage() {
        val keys = List(8) { DeckTile("k$it", it, ShortcutTile("Key " + (it + 1))) } + listOf(
            DeckTile("nine", 8, ShortcutTile("Nine"), gestureLabels = mapOf("hold" to "Hold")),
            DeckTile("ten", 9, ShortcutTile("Ten"), control = "slider", level = 30))
        state.value = AppUiState.Paired(listOf(page.copy(tiles = keys)))
        val events = mutableListOf<String>()
        compose.setContent {
            DeckPager(state.value, 2, rememberDeckImages(),
                { id, slot, _ -> events.add("$id-$slot") }, {}, {}, {},
                onVisible = { seen.add(it) },
                onInput = { id, slot, _, input -> events.add("$id-$slot-" + input.kind) },
                onLevel = { id, slot, _, _ -> events.add("$id-$slot-level") })
        }
        currentPage("Main")
        compose.onNodeWithText("Key 8").assertIsDisplayed()
        compose.onNodeWithContentDescription("Next page").assertDoesNotExist()
        compose.onNodeWithText("Nine").performClick().performTouchInput { longClick() }
        compose.onNodeWithText("Ten").performTouchInput { swipe(bottomCenter, topCenter, durationMillis = 350) }
        compose.runOnIdle {
            assertEquals(listOf("main-8", "main-8-hold", "main-9-level"), events.distinct())
            assertEquals(setOf("main"), seen.toSet())
        }
        compose.runOnIdle { state.value = AppUiState.Paired(listOf(page)) }
        currentPage("Main")
    }

    @Test fun quickTapsAndSlidesGiveOneClickAndPulseWithoutDelayingKeyUp() {
        val panel = DeckDisplay(DeckModel.MK2)
        val sounds = mutableListOf<Int>()
        val haptics = mutableListOf<Int>()
        compose.setContent {
            val context = LocalView.current.context
            val feedback = remember {
                object : View(context) {
                    override fun playSoundEffect(soundConstant: Int) { sounds.add(soundConstant) }
                    override fun performHapticFeedback(feedbackConstant: Int): Boolean = haptics.add(feedbackConstant)
                }
            }
            CompositionLocalProvider(LocalView provides feedback) {
                DeviceKey(panel, 0, true, false, Modifier.size(100.dp))
            }
        }
        val cap = compose.onNodeWithContentDescription("Stream Deck key 1")
        compose.mainClock.autoAdvance = false
        cap.performTouchInput { click() }
        assertEquals(listOf(1, 0), List(2) { panel.events.tryReceive().getOrNull() })
        cap.performTouchInput { down(center) }
        compose.mainClock.advanceTimeBy(120)
        assertEquals(1, panel.events.tryReceive().getOrNull())
        cap.performTouchInput { moveBy(Offset(width.toFloat(), 0f)); up() }
        assertEquals(0, panel.events.tryReceive().getOrNull())
        cap.performClick()
        assertEquals(listOf(1, 0), List(2) { panel.events.tryReceive().getOrNull() })
        compose.mainClock.autoAdvance = true
        compose.waitForIdle()
        assertTrue(panel.events.tryReceive().isFailure)
        assertEquals(List(3) { SoundEffectConstants.CLICK }, sounds)
        assertEquals(3, haptics.size)
    }

    @Test fun nativeKeysReleaseOnCancelAndTheEditorDoesNotStealTheChosenPage() {
        val neo = DeckDisplay(DeckModel.NEO)
        val device = mutableStateOf<DeckDisplay?>(null)
        val elgato = mutableStateOf(false)
        compose.setContent {
            DeckPager(state.value, 2, rememberDeckImages(), { _, _, _ -> fail("Unexpected MacDeck tap") },
                { state.value = state.value.copy(targetPageID = null) }, {}, {},
                onVisible = { seen.add(it) }, display = device.value, deviceStatus = "Connecting",
                preferElgato = elgato.value, onDeckChange = { elgato.value = it })
        }
        currentPage("Main")
        compose.runOnIdle { device.value = neo }
        currentPage("Main")
        compose.onNodeWithContentDescription("Switch to Elgato Stream Deck").performClick()
        val key = compose.onNodeWithContentDescription("Stream Deck key 8")
        squareKey(key)
        bottomControls(8)
        key.assertIsDisplayed().performTouchInput { down(center) }
        assertEquals(128, neo.events.tryReceive().getOrNull())
        key.performTouchInput { cancel() }
        assertEquals(0, neo.events.tryReceive().getOrNull())
        compose.onNodeWithContentDescription("Previous Stream Deck page").performClick()
        compose.onNodeWithContentDescription("Next Stream Deck page").performTouchInput { click() }
        assertEquals(listOf(256, 0, 512, 0), List(4) { neo.events.tryReceive().getOrNull() })
        compose.runOnIdle { assertNull(seen.last()) }
        compose.runOnIdle { state.value = state.value.copy(targetPageID = page.id) }
        key.assertIsDisplayed()
        compose.runOnIdle {
            assertNull(state.value.targetPageID)
            device.value = null
        }
        compose.onNodeWithText("Connecting").assertIsDisplayed()
        compose.runOnIdle { device.value = neo }
        key.assertIsDisplayed()
        compose.onNodeWithContentDescription("Switch to MacDeck").performClick()
        compose.onNodeWithText("Play").assertIsDisplayed()
        compose.runOnIdle { device.value = null }
        currentPage("Main")
        compose.runOnIdle { device.value = DeckDisplay(DeckModel.NEO) }
        compose.onNodeWithText("Play").assertIsDisplayed()
        compose.runOnIdle { assertEquals("main", seen.last()) }
        compose.onNodeWithContentDescription("Switch to Elgato Stream Deck").performClick()
        key.assertIsDisplayed()
        compose.runOnIdle { state.value = state.value.copy(isDisconnected = true) }
        key.assertDoesNotExist()
        compose.onNodeWithContentDescription("Switch to MacDeck").assertDoesNotExist()
    }

    @Test fun newTabletShowsItsOwnPairingNameAndManualAddress() {
        val setup = setupInstructions("MD123456ABCD", "192.0.2.5")
        compose.setContent { DeviceSurface(null, 2, true, setup, true, {}, {}, {}, true) }
        compose.onNodeWithText("MacDeck ABCD", substring = true).assertIsDisplayed()
        compose.onNodeWithText("192.0.2.5", substring = true).assertIsDisplayed()
        compose.onNodeWithContentDescription("Switch to MacDeck").assertIsDisplayed()
    }

    @Test fun firstUseOffersElgatoBeforeADeviceConnectionExists() {
        var selected = false
        compose.setContent {
            DeckPager(state.value, 2, rememberDeckImages(), { _, _, _ -> fail("Unexpected MacDeck tap") },
                {}, {}, {}, onDeckChange = { selected = it })
        }
        compose.onNodeWithContentDescription("Switch to Elgato Stream Deck").assertIsDisplayed().performClick()
        compose.runOnIdle { check(selected) }
    }

    @Test fun comparisonKeepsLeadingZerosAndWaitsForConfirmation() {
        val prompt = mutableStateOf(AppUiState.EnterPairingCode("Mac", "004859"))
        compose.setContent {
            CompareCode(prompt.value, { prompt.value = prompt.value.copy(confirmed = true) }, { fail("Cancelled") })
        }
        compose.onNodeWithText("004859").assertIsDisplayed()
        compose.onNodeWithText("Codes match").performClick()
        compose.onNodeWithText("Codes match").assertDoesNotExist()
        compose.onNodeWithText("Cancel").assertIsDisplayed()
    }

    @Test fun oneTapSwitchRestoresTheExactMacDeckPageAndNeverSendsAKey() {
        val elgato = mutableStateOf(false)
        val panel = DeckDisplay(DeckModel.MK2)
        val other = page.copy(id = "other", name = "Work", pageNumber = 2)
        state.value = AppUiState.Paired(listOf(page, other))
        rows.value = 3
        compose.setContent {
            DeckPager(state.value, 3, rememberDeckImages(), { _, _, _ -> fail("Unexpected MacDeck tap") },
                {}, {}, {}, display = panel, preferElgato = elgato.value, onDeckChange = { elgato.value = it })
        }
        choose("Work")
        currentPage("Work")
        compose.onNodeWithText("Level").assertIsDisplayed()
        repeat(2) {
            compose.onNodeWithContentDescription("Switch to Elgato Stream Deck").performTouchInput { click() }
            for (slot in 1..15) {
                squareKey(compose.onNodeWithContentDescription("Stream Deck key $slot").assertIsDisplayed())
            }
            compose.onNodeWithContentDescription("Switch to MacDeck").performTouchInput { click() }
            currentPage("Work")
        }
        assertTrue(panel.events.tryReceive().isFailure)
    }

    @Test fun switchingMovesEachDeckInFromItsOwnSideAndReleasesHeldKeys() {
        val selected = mutableStateOf(false)
        val device = DeckDisplay(DeckModel.MK2)
        compose.setContent {
            DeckPager(state.value, 3, rememberDeckImages(), { _, _, _ -> fail("Unexpected MacDeck tap") },
                {}, {}, {}, display = device, preferElgato = selected.value, onDeckChange = { selected.value = it })
        }
        val motion = Build.VERSION.SDK_INT < 26 || android.animation.ValueAnimator.areAnimatorsEnabled()
        val play = compose.onNodeWithText("Play")
        val first = compose.onNodeWithContentDescription("Stream Deck key 1")
        compose.mainClock.autoAdvance = false
        compose.onNodeWithContentDescription("Switch to Elgato Stream Deck").performClick()
        compose.mainClock.advanceTimeBy(64)
        val entering = first.fetchSemanticsNode().boundsInRoot.left
        if (motion) play.assertIsNotEnabled()
        compose.mainClock.advanceTimeBy(320)
        if (motion) assertTrue(entering > first.fetchSemanticsNode().boundsInRoot.left)
        first.performTouchInput { down(1, center) }
        assertEquals(1, device.events.tryReceive().getOrNull())
        compose.onNodeWithContentDescription("Switch to MacDeck").performClick()
        compose.mainClock.advanceTimeBy(64)
        val returning = play.fetchSemanticsNode().boundsInRoot.left
        assertEquals(0, device.events.tryReceive().getOrNull())
        compose.onRoot().performTouchInput { cancel() }
        compose.mainClock.advanceTimeBy(320)
        compose.mainClock.autoAdvance = true
        if (motion) assertTrue(returning < play.fetchSemanticsNode().boundsInRoot.left)
        currentPage("Main")
        assertTrue(device.events.tryReceive().isFailure)
    }

    @Test fun neoStripKeepsTheLiveDisplayAndLayoutPickerClearOfTheCornerControls() {
        val panel = DeckDisplay(DeckModel.NEO)
        compose.setContent { DeviceSurface(panel, 2, false, "", true, {}, {}, {}, true) }
        val left = compose.onNodeWithContentDescription("Previous Stream Deck page").fetchSemanticsNode().boundsInRoot
        val right = compose.onNodeWithContentDescription("Next Stream Deck page").fetchSemanticsNode().boundsInRoot
        val display = compose.onNodeWithContentDescription("Stream Deck display")
        val clock = compose.onNode(SemanticsMatcher.keyIsDefined(SemanticsProperties.Text), useUnmergedTree = true)
        val text = clock.assertIsDisplayed().fetchSemanticsNode().config[SemanticsProperties.Text].single().text
        assertTrue(text.count { it.isDigit() } >= 3)
        val center = display.assertHeightIsAtLeast(48.dp).fetchSemanticsNode().boundsInRoot
        assertTrue(left.right <= center.left && right.left >= center.right)
        assertTrue(center.width <= center.height * 248f / 58f + 1f)
        assertEquals(compose.onRoot().fetchSemanticsNode().boundsInRoot.center.x, center.center.x, 1f)
        for (label in listOf("Stream Deck", "Switch to MacDeck")) {
            val bounds = compose.onNodeWithContentDescription(label).fetchSemanticsNode().boundsInRoot
            assertFalse(bounds.overlaps(left) || bounds.overlaps(right))
        }
        compose.runOnIdle {
            panel.tiles.last().value = Bitmap.createBitmap(248, 58, Bitmap.Config.ARGB_8888).apply { eraseColor(Color.GREEN) }
        }
        clock.assertDoesNotExist()
        assertEquals(center, display.fetchSemanticsNode().boundsInRoot)
        display.performTouchInput { click() }
        compose.onNodeWithText("Key layout").assertIsDisplayed()
        assertTrue(panel.events.tryReceive().isFailure)
    }

    @Test fun streamDeckPickerChangesLayoutWithoutOpeningMacDeckPages() {
        var layout = 3
        val device = DeckDisplay(DeckModel.MK2)
        compose.setContent {
            DeckPager(state.value, 3, rememberDeckImages(), { _, _, _ -> fail() }, {}, {}, {},
                display = device, preferElgato = true, onLayoutChange = { layout = it })
        }
        bottomControls(15)
        compose.onNodeWithContentDescription("Stream Deck").performClick()
        compose.onNodeWithText("Key layout").assertIsDisplayed()
        compose.onNodeWithText("Pages").assertDoesNotExist()
        compose.onNodeWithText("MK.2").assertIsSelected()
        compose.onNodeWithText("4 × 2").performClick()
        compose.onNodeWithText("Key layout").assertDoesNotExist()
        compose.runOnIdle {
            assertEquals(2, layout)
            assertTrue(device.events.tryReceive().isFailure)
        }
    }

    @Test fun twentyKeyMacDeckStillSwitchesToASeparateNeoLayout() {
        val elgato = mutableStateOf(false)
        val device = DeckDisplay(DeckModel.NEO)
        compose.setContent {
            DeckPager(state.value, 4, rememberDeckImages(), { _, _, _ -> fail() }, {}, {}, {},
                display = device, preferElgato = elgato.value, deviceRows = 2, onDeckChange = { elgato.value = it })
        }
        compose.onNodeWithContentDescription("Switch to Elgato Stream Deck").performClick()
        squareKey(compose.onNodeWithContentDescription("Stream Deck key 8"))
        compose.onNodeWithContentDescription("Stream Deck key 9").assertDoesNotExist()
        compose.onNodeWithContentDescription("Switch to MacDeck").performClick()
        compose.onNodeWithText("Play").assertIsDisplayed()
        assertTrue(device.events.tryReceive().isFailure)
    }

    @Test fun latePageFramesRetryAndSkipAlreadyResolvedKeys() {
        val display = DeckDisplay(DeckModel.MK2)
        val requests = mutableListOf<Int>()
        val image = Bitmap.createBitmap(72, 72, Bitmap.Config.ARGB_8888)
        image.eraseColor(Color.RED)
        val jpeg = ByteArrayOutputStream().apply { image.compress(Bitmap.CompressFormat.JPEG, 98, this) }.toByteArray()
        display.draw(DeckImages.Region(0, 72, 72), jpeg)
        compose.mainClock.autoAdvance = false
        compose.setContent {
            DeckPager(state.value, 3, rememberDeckImages(), { _, _, _ -> fail() }, {}, {}, {},
                display = display, preferElgato = true, onArtwork = { _, slots -> requests.add(slots) })
        }
        compose.mainClock.advanceTimeBy(120)
        compose.runOnIdle {
            assertEquals(listOf(1), requests)
            display.faces[0].value = DeckDisplay.Face(image, null, 12, "bottom", "#ffffff", false)
            display.draw(DeckImages.Region(1, 72, 72), jpeg)
        }
        compose.mainClock.advanceTimeBy(1500)
        compose.runOnIdle { assertEquals(listOf(1, 2, 2), requests) }
        compose.mainClock.advanceTimeBy(500)
        compose.runOnIdle { assertEquals(listOf(1, 2, 2, 2), requests) }
        compose.mainClock.autoAdvance = true
    }

    @Test fun staticArtworkGetsARetryWhileAnotherKeyIsAnimating() {
        val panel = DeckDisplay(DeckModel.MK2)
        fun frame(slot: Int, color: Int) {
            val image = Bitmap.createBitmap(72, 72, Bitmap.Config.ARGB_8888).apply { eraseColor(color) }
            panel.draw(DeckImages.Region(slot, 72, 72), ByteArrayOutputStream().apply {
                image.compress(Bitmap.CompressFormat.JPEG, 100, this)
            }.toByteArray())
        }
        frame(0, Color.RED)
        val requests = mutableListOf<Int>()
        compose.mainClock.autoAdvance = false
        compose.setContent {
            DeckPager(state.value, 3, rememberDeckImages(), { _, _, _ -> fail() }, {}, {}, {},
                display = panel, preferElgato = true, onArtwork = { _, slots -> requests.add(slots) })
        }
        compose.mainClock.advanceTimeBy(90)
        if (Build.VERSION.SDK_INT >= 26) {
            val pixels = compose.onNodeWithContentDescription("Stream Deck key 1").captureToImage().toPixelMap()
            assertTrue(pixels[pixels.width / 2, pixels.height / 2].red > .95f)
        }
        frame(1, Color.BLUE)
        compose.mainClock.advanceTimeBy(210)
        assertEquals(listOf(1, 3), requests)
        frame(1, Color.GREEN)
        compose.mainClock.advanceTimeBy(220)
        assertEquals(listOf(1, 3, 2), requests)
        compose.mainClock.autoAdvance = true
    }

    @Test fun pageBurstCommitsTogetherAndReusesReturningKeyImages() {
        val panel = DeckDisplay(DeckModel.MK2)
        fun jpeg(color: Int) = ByteArrayOutputStream().apply {
            Bitmap.createBitmap(72, 72, Bitmap.Config.ARGB_8888).apply { eraseColor(color) }
                .compress(Bitmap.CompressFormat.JPEG, 98, this)
        }.toByteArray()
        val first = jpeg(Color.GREEN)
        val second = jpeg(Color.BLUE)
        val batch = List(15) { DeckImages.Region(it, 72, 72) to first }
        panel.drawBatch(batch + (batch[0].first to second))
        assertEquals(0x7fff, panel.changedSince(0))
        assertEquals(Unit, panel.changes.tryReceive().getOrNull())
        assertTrue(panel.changes.tryReceive().isFailure)
        val blue = panel.tiles.first().value
        val green = panel.tiles[1].value
        assertNotNull(blue)
        assertNotSame(green, blue)
        assertSame(green, panel.tiles[14].value)
        panel.drawBatch(batch)
        assertSame(green, panel.tiles[0].value)
        panel.draw(batch[0].first, second)
        assertSame(blue, panel.tiles[0].value)
    }

    @Test fun installedAppArtworkSupportsPaddingButRejectsDifferentIcons() {
        val panel = DeckDisplay(DeckModel.MK2)
        val lcd = Bitmap.createBitmap(72, 72, Bitmap.Config.ARGB_8888)
        lcd.eraseColor(Color.BLACK)
        Canvas(lcd).drawRect(12f, 12f, 60f, 60f, Paint().apply { color = Color.WHITE })
        fun encode(image: Bitmap, format: Bitmap.CompressFormat) = ByteArrayOutputStream().apply {
            image.compress(format, 98, this)
        }.toByteArray()
        panel.draw(DeckImages.Region(0,72,72), encode(lcd, Bitmap.CompressFormat.JPEG))
        fun apply(color: Int) {
            val image = Bitmap.createBitmap(384,384,Bitmap.Config.ARGB_8888)
            Canvas(image).drawRect(32f, 32f, 352f, 352f, Paint().apply { this.color = color })
            val art = Base64.encodeToString(encode(image, Bitmap.CompressFormat.PNG), Base64.NO_WRAP)
            panel.applyArtwork(KeyArtwork(panel.revision, listOf(StreamDeckArtwork(0, art, appIcon = true))))
        }
        apply(Color.RED)
        assertNull(panel.faces[0].value)
        apply(Color.WHITE)
        assertEquals(384, panel.faces[0].value?.bitmap?.width)
    }

    @Test fun originalsMustMatchTheLiveKeyAndItsRevision() {
        val panel = DeckDisplay(DeckModel.MK2)
        val region = DeckImages.Region(0, 72, 72)
        fun image(size: Int, color: Int, type: Bitmap.CompressFormat): ByteArray {
            val bitmap = Bitmap.createBitmap(size, size, Bitmap.Config.ARGB_8888)
            bitmap.eraseColor(color)
            val out = ByteArrayOutputStream()
            assertTrue(bitmap.compress(type, 98, out))
            return out.toByteArray()
        }
        fun draw(color: Int) = panel.draw(region, image(72, color, Bitmap.CompressFormat.JPEG))
        fun original(color: Int, size: Int = 144): KeyArtwork {
            val png = Base64.encodeToString(image(size, color, Bitmap.CompressFormat.PNG), Base64.NO_WRAP)
            return KeyArtwork(panel.revision, listOf(StreamDeckArtwork(0, png, "Mute")))
        }
        draw(Color.RED)
        assertEquals(1, panel.changedSince(0))
        val red = original(Color.RED)
        assertEquals(144, panel.tiles[0].value?.width)
        panel.applyArtwork(original(Color.BLUE))
        panel.applyArtwork(original(Color.RED, 72))
        assertNull(panel.faces[0].value)
        panel.applyArtwork(red)
        assertEquals(288, panel.faces[0].value?.bitmap?.width)
        assertEquals(0, panel.changedSince(0))
        draw(Color.RED)
        assertEquals(red.revision, panel.revision)
        assertNotNull(panel.faces[0].value)
        draw(Color.BLUE)
        assertNull(panel.faces[0].value)
        panel.applyArtwork(red)
        assertNull(panel.faces[0].value)
        draw(Color.RED)
        assertEquals("Mute", panel.faces[0].value?.title)
        val play = red.keys.single()
        val pause = original(Color.BLUE).keys.single().image
        fun overlay(alternate: String) = KeyArtwork(panel.revision, listOf(play.copy(overlay = true, alternate = alternate)))
        draw(Color.BLUE)
        panel.applyArtwork(overlay(pause))
        assertEquals(Color.BLUE, panel.faces[0].value?.bitmap?.getPixel(0, 0))
        draw(Color.rgb(245, 0, 0))
        panel.applyArtwork(overlay(play.image))
        assertNull(panel.faces[0].value)
        panel.applyArtwork(overlay(pause))
        assertEquals(Color.RED, panel.faces[0].value?.bitmap?.getPixel(0, 0))
    }

    @Test fun verifiedCoverUsesUprightSamplesAndOnlyUpgradesTheMatchingFrame() {
        val display = DeckDisplay(DeckModel.MK2)
        fun encode(bitmap: Bitmap, format: Bitmap.CompressFormat) = ByteArrayOutputStream().apply {
            assertTrue(bitmap.compress(format, 98, this))
        }.toByteArray()
        fun cover(n: Int, inverted: Boolean): ByteArray {
            val bitmap = Bitmap.createBitmap(n, n, Bitmap.Config.ARGB_8888)
            val canvas = Canvas(bitmap)
            val white = Paint().apply { color = Color.WHITE }
            if (inverted) canvas.drawRect(0f, n / 2f, n.toFloat(), n.toFloat(), white)
            else canvas.drawRect(0f, 0f, n.toFloat(), n / 2f, white)
            canvas.drawCircle(n / 2f, n / 2f, n * .14f, white)
            return encode(bitmap, Bitmap.CompressFormat.JPEG)
        }
        val region = DeckImages.Region(0, 72, 72)
        display.draw(region, cover(72, true))
        val preview = Base64.decode(display.samples(1), Base64.DEFAULT)
        assertEquals(15 * 64, preview.size)
        assertTrue((preview[0].toInt() and 255) > 250 && preview[63].toInt() == 0)
        assertTrue(Base64.decode(display.samples(0), Base64.DEFAULT).all { it == 0.toByte() })
        val glyph = Bitmap.createBitmap(144, 144, Bitmap.Config.ARGB_8888)
        Canvas(glyph).drawCircle(72f, 72f, 16f, Paint().apply { color = Color.WHITE })
        val png = Base64.encodeToString(encode(glyph, Bitmap.CompressFormat.PNG), Base64.NO_WRAP)
        val revision = display.revision
        fun upgrade(size: Int, inverted: Boolean = false) {
            val data = Base64.encodeToString(cover(size, inverted), Base64.NO_WRAP)
            display.applyArtwork(KeyArtwork(revision, listOf(StreamDeckArtwork(0, png, overlay = true, background = data))))
        }
        upgrade(144, true)
        assertNotNull(display.faces[0].value)
        assertNull(display.faces[0].value?.background)
        assertEquals(1, display.changedSince(0))
        upgrade(144)
        assertEquals(0, display.changedSince(0))
        assertEquals(144, display.faces[0].value?.coverPixels)
        assertEquals(288, display.faces[0].value?.background?.width)
        upgrade(640)
        upgrade(144)
        assertEquals(640, display.faces[0].value?.background?.width)
        display.draw(region, cover(72, false))
        upgrade(640)
        assertNull(display.faces[0].value)
        // While a track plays the plugin can temporarily remove the glyph entirely.
        val art = Base64.encodeToString(cover(640, true), Base64.NO_WRAP)
        val bare = StreamDeckArtwork(0, png, overlay = true, alternate = png, background = art)
        display.applyArtwork(KeyArtwork(display.revision, listOf(bare)))
        assertEquals(640, display.faces[0].value?.bitmap?.width)
        assertEquals(false, display.faces[0].value?.overlay)
    }

    @Test fun playbackGlyphKeepsContrastOnAWhiteCover() {
        if (Build.VERSION.SDK_INT < 26) return
        val panel = DeckDisplay(DeckModel.MK2)
        val cover = Bitmap.createBitmap(72, 72, Bitmap.Config.ARGB_8888).apply { eraseColor(Color.WHITE) }
        val glyph = Bitmap.createBitmap(144, 144, Bitmap.Config.ARGB_8888)
        Canvas(glyph).drawCircle(72f, 72f, 16f, Paint().apply { color = Color.WHITE })
        panel.tiles[0].value = cover
        panel.faces[0].value = DeckDisplay.Face(glyph, null, 12, "bottom", "#ffffff", true)
        compose.setContent { DeviceKey(panel, 0, true, true, androidx.compose.ui.Modifier) }
        val pixels = compose.onNodeWithContentDescription("Stream Deck key 1").captureToImage().toPixelMap()
        val y = pixels.height / 2
        val x = pixels.width / 2
        val side = minOf(pixels.width, pixels.height)
        assertTrue(pixels[x, y].red > .9f)
        assertTrue(pixels[x + side / 5, y].red < .2f)
        assertTrue(pixels[x + side * 2 / 5, y].red > .9f)
    }

    @Test fun liveKeyScalingKeepsOrientationAndDoesNotOverwriteAnEarlierFrame() {
        val scaler = KeyScaler(4)
        val image = Bitmap.createBitmap(4, 4, Bitmap.Config.ARGB_8888)
        image.eraseColor(Color.BLACK)
        image.setPixel(0, 3, Color.RED)
        image.setPixel(3, 0, Color.BLUE)
        val first = scaler.scale(image)
        image.eraseColor(Color.WHITE)
        assertEquals(Color.WHITE, scaler.scale(image).getPixel(4, 4))
        assertEquals(Color.RED, first.getPixel(0, first.height - 1))
        assertEquals(Color.BLUE, first.getPixel(first.width - 1, 0))
        assertEquals(Color.BLACK, first.getPixel(0, 0))
        val gauge = Bitmap.createBitmap(72, 72, Bitmap.Config.ARGB_8888)
        gauge.eraseColor(Color.BLACK)
        for (x in 20..45) for (y in 10..15) gauge.setPixel(x, y, Color.GREEN)
        val output = KeyScaler(72).scale(gauge)
        assertEquals(288, output.width)
        assertEquals(Color.GREEN, output.getPixel(126, 51))
        assertEquals(Color.BLACK, output.getPixel(126, 70))
        // Saturated blue and white have identical max channel values.
        gauge.eraseColor(Color.BLUE)
        for (x in 10..61) for (y in 24..47) gauge.setPixel(x, y, Color.WHITE)
        val colored = KeyScaler(72).scale(gauge)
        assertEquals(288, colored.width)
        assertEquals(Color.BLUE, colored.getPixel(80, 35))
        assertEquals(Color.WHITE, colored.getPixel(80, 142))
        val mask = Bitmap.createBitmap(144, 144, Bitmap.Config.ARGB_8888)
        mask.eraseColor(Color.WHITE)
        mask.setPixel(32, 40, Color.TRANSPARENT)
        val logo = KeyScaler(144).scale(mask)
        assertEquals(288, logo.width)
        val edge = logo.getPixel(64, 80)
        assertTrue(Color.alpha(edge) in 1..254)
        assertEquals(255, Color.red(edge))
        assertEquals(Color.WHITE, logo.getPixel(12, 10))
    }

    @Test fun nativeMeterRequiresDistinctTextAndACorroboratingGraph() {
        for (n in listOf(72, 96)) {
            val reference = Bitmap.createBitmap(n * 5, n / 4 * 21, Bitmap.Config.ARGB_8888)
            val image = Bitmap.createBitmap(n, n, Bitmap.Config.ARGB_8888)
            val ink = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                typeface = Typeface.DEFAULT_BOLD
                textAlign = Paint.Align.CENTER
                textSize = n / 4f
                color = Color.WHITE
            }
            val chart = Canvas(reference)
            val panel = Canvas(image)
            val pixels = IntArray(n * n)
            val background = Color.rgb(26, 26, 26)
            reference.eraseColor(background)
            for (v in 0..100) {
                chart.drawText("$v%", (v % 5 + .5f) * n, (v / 5) * (n / 4) + n * 30 / 144f, ink)
            }
            val meter = MonitorKey(n, reference)
            assertNull(meter.percentage(pixels, 0))
            image.eraseColor(background)
            panel.drawText("25%", n / 2f, n * 30 / 144f + (n * 20 + 72) / 144, ink)
            image.getPixels(pixels, 0, n, 0, 0, n, n)
            assertEquals(25, meter.percentage(pixels, 25))
            assertNull(meter.percentage(pixels, 90))
            assertNull(meter.render(image))
            image.eraseColor(background)
            ink.color = Color.rgb(255, 68, 68)
            panel.drawText("86%", n / 2f, n * 30 / 144f + (n * 20 + 72) / 144, ink)
            val jpeg = ByteArrayOutputStream().apply { image.compress(Bitmap.CompressFormat.JPEG, 60, this) }.toByteArray()
            android.graphics.BitmapFactory.decodeByteArray(jpeg, 0, jpeg.size).getPixels(pixels, 0, n, 0, 0, n, n)
            assertEquals(86, meter.percentage(pixels, 84))
            assertNull(meter.percentage(pixels, 66))
            // Give 25 and 86 identical glyphs. Even a matching endpoint must not break a tie.
            val duplicate = IntArray(n * n / 4)
            reference.getPixels(duplicate, 0, n, n, n / 4 * 17, n, n / 4)
            reference.setPixels(duplicate, 0, n, 0, n / 4 * 5, n, n / 4)
            assertNull(MonitorKey(n, reference).percentage(pixels, 86))
        }
    }

    @Test fun moduleRunsWithoutSavedPagesAndKeepsHeldKeysIndependent() {
        val device = DeckDisplay(DeckModel.MK2)
        compose.setContent {
            DeckPager(AppUiState.Paired(hasSnapshot = true), 3, rememberDeckImages(),
                { _, _, _ -> fail("Unexpected MacDeck tap") }, {}, {}, {}, display = device)
        }
        compose.onNodeWithContentDescription("Stream Deck key 15").assertIsDisplayed().performClick()
        compose.onNodeWithContentDescription("Stream Deck key 16").assertDoesNotExist()
        assertEquals(1 shl 14, device.events.tryReceive().getOrNull())
        assertEquals(0, device.events.tryReceive().getOrNull())
        compose.runOnIdle {
            device.key(0, true)
            device.key(0, true)
            device.key(1, true)
            device.key(0, false)
            device.key(1, false)
            assertEquals(listOf(1, 3, 2, 0), List(4) { device.events.tryReceive().getOrNull() })
            assertTrue(device.events.tryReceive().isFailure)
        }
    }

    @Test fun twoRowLockScreenKeepsVolumeAndMediaWithoutExposingSettings() {
        state.value = AppUiState.Paired(listOf(LockedPage.page), isLocked = true)
        render()
        compose.onNodeWithContentDescription("Choose page").assertDoesNotExist()
        compose.onNodeWithContentDescription("Next page").assertDoesNotExist()
        compose.onNodeWithText("Vol −").assertIsDisplayed().performClick()
        compose.runOnIdle { assertEquals(listOf("locked-slot-9"), presses); assertTrue(seen.isEmpty()) }
    }

    @Test fun everyLayoutLeavesTheLastKeyClearOfNavigationAndSwipesDoNotTap() {
        val keys = List(20) { DeckTile("k$it", it, ShortcutTile("Key ${it + 1}")) }
        state.value = AppUiState.Paired(listOf(page.copy(tiles = keys), DeckPage("two", "Music", 2, emptyList())))
        render()
        for (count in 2..4) {
            compose.runOnIdle { rows.value = count }
            val last = compose.onNodeWithText("Key " + count * MACDECK_COLUMNS).assertIsDisplayed()
            val grid = compose.onRoot().fetchSemanticsNode().boundsInRoot
            val first = compose.onNodeWithText("Key 1").fetchSemanticsNode().boundsInRoot
            val end = last.fetchSemanticsNode().boundsInRoot
            assertTrue("MacDeck should fill the width", end.right - first.left > grid.width * .8f)
            assertTrue("MacDeck should fill the height", end.bottom - first.top > grid.height * .8f)
            last.performClick()
        }
        compose.onRoot().performTouchInput {
            swipe(Offset(width * 0.8f, height * 0.4f), Offset(width * 0.1f, height * 0.4f), 250)
        }
        currentPage("Music")
        compose.runOnIdle { assertEquals(listOf("k9", "k14", "k19"), presses) }
    }
}
