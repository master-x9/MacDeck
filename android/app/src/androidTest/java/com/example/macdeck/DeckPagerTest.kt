package com.example.macdeck

import android.os.Build
import androidx.biometric.BiometricManager.Authenticators
import androidx.compose.runtime.mutableStateOf
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.test.*
import androidx.compose.ui.test.junit4.StateRestorationTester
import androidx.compose.ui.test.junit4.createComposeRule
import org.junit.Assert.*
import org.junit.Rule
import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.runner.RunWith
import org.junit.Test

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
    private val seen = mutableListOf<String>()
    private val levels = mutableListOf<Int>()
    private val inputs = mutableListOf<KeyInput>()

    private fun render() {
        compose.setContent {
            DeckPager(state.value, rows.value, rememberDeckImages(),
                { _, _, tile -> presses.add(tile.id) },
                { state.value = state.value.copy(targetPageID = null) }, {}, {}, { _, _, _, value -> levels.add(value) },
                onVisible = { seen.add(it) }, onInput = { _, _, _, value -> inputs.add(value) })
        }
    }

    @Test fun addingFirstKeyToDraftKeepsVisiblePageEvenWhenInsertedBeforeIt() {
        val draft = DeckPage("draft", "Draft", 1, emptyList())
        val ready = draft.copy(tiles = listOf(DeckTile("new", 0, ShortcutTile("New key"))))
        render()
        compose.runOnIdle { state.value = state.value.withPages(listOf(draft, page), 2) }
        compose.onNodeWithContentDescription("Previous page").assertIsNotEnabled()
        compose.runOnIdle { state.value = state.value.withPages(listOf(ready, page), 2) }
        compose.onNodeWithText("Main").assertIsDisplayed()
        compose.runOnIdle { assertEquals(setOf("main"), seen.toSet()) }
        compose.onNodeWithContentDescription("Choose page").performClick()
        compose.onNodeWithText("Draft").performClick()
        compose.onNodeWithText("New key").assertIsDisplayed()
        compose.runOnIdle { state.value = state.value.withPages(listOf(draft, page), 2) }
        compose.onNodeWithText("Main").assertIsDisplayed()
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
        compose.onNodeWithContentDescription("Settings").assertIsDisplayed()
        compose.runOnIdle {
            assertEquals(listOf("volume"), presses)
            state.value = state.value.copy(isDisconnected = true)
        }
        compose.onNodeWithText("Level").assertIsNotEnabled()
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
        compose.onNodeWithText("Main").assertIsDisplayed()
        compose.onNodeWithContentDescription("Next page").performClick()
        compose.onNodeWithText("Later").assertIsDisplayed()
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
        compose.setContent { SettingsDialog("My phone", 2, false, {}, { name, count, portrait ->
            saved = name to count
            allowPortrait = portrait
        }, {}, {}, {}) }
        compose.onNodeWithText("Allow portrait").performScrollTo().assertIsOff().performClick()
        compose.onNodeWithText("Allow portrait").assertIsOn()
        compose.onNodeWithText("20").performScrollTo().performClick()
        compose.runOnIdle { assertNull(saved); assertFalse(allowPortrait) }
        compose.onNodeWithText("Save").performClick()
        compose.runOnIdle { assertEquals("My phone" to 4, saved); assertTrue(allowPortrait) }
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
        compose.onNodeWithContentDescription("Previous page").performClick()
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
        compose.onNodeWithText("Studio").assertIsDisplayed()
        restore.emulateSavedInstanceStateRestore()
        compose.onNodeWithText("Studio").assertIsDisplayed()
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
        compose.onNodeWithText("Main").assertIsDisplayed()
        compose.onNodeWithContentDescription("Next page").performClick()
        compose.onNodeWithText("Music").assertIsDisplayed()
        compose.runOnIdle { state.value = AppUiState.Paired(listOf(page, second)) }
        compose.onNodeWithText("Music").assertIsDisplayed()
        compose.runOnIdle { state.value = AppUiState.Paired(listOf(live, page, second), targetPageID = live.id) }
        compose.onNodeWithText("Running").assertIsDisplayed()
        compose.runOnIdle { state.value = AppUiState.Paired(listOf(page, second)) }
        compose.onNodeWithText("Music").assertIsDisplayed()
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

    @Test fun everyLayoutLeavesTheLastKeyClearOfNavigationAndSwipesDoNotTap() {
        val keys = List(20) { DeckTile("k$it", it, ShortcutTile("Key ${it + 1}")) }
        state.value = AppUiState.Paired(listOf(page.copy(tiles = keys), DeckPage("two", "Music", 2, emptyList())))
        render()
        for (count in 2..4) {
            compose.runOnIdle { rows.value = count }
            compose.onNodeWithText("Key ${count * 5}").assertIsDisplayed().performClick()
        }
        compose.onRoot().performTouchInput {
            swipe(Offset(width * 0.8f, height * 0.4f), Offset(width * 0.1f, height * 0.4f), 250)
        }
        compose.onNodeWithText("Music").assertIsDisplayed()
        compose.runOnIdle { assertEquals(listOf("k9", "k14", "k19"), presses) }
    }
}
