package com.example.macdeck

/**
 * Mirrors the Mac's `LockedPageProvider.lockedPage` exactly: same stable
 * page ID, same slot layout. Defined locally rather than received via
 * PAGE_SYNC because the Mac deliberately never includes this page in the
 * synced list (it's not one of the user's editable pages) — the phone
 * switches to it purely based on `LockStateChanged`.
 */
object LockedPage {

    const val ID = "00000000-0000-0000-0000-000000000002"

    /** The slot the "Unlock Mac" tile sits in — gated behind biometric auth. */
    const val UNLOCK_SLOT_INDEX = 2

    private fun controlTile(slot: Int, action: String): DeckTile = DeckTile(
        id = "locked-slot-$slot",
        slotIndex = slot,
        tileType = SystemControlTile(action = action),
        hasCustomIcon = false
    )

    val page: DeckPage = DeckPage(
        id = ID,
        name = "Locked",
        pageNumber = -1,
        tiles = listOf(
            controlTile(0, "brightnessUp"),
            controlTile(1, "sleepMac"),
            controlTile(UNLOCK_SLOT_INDEX, "unlockMac"),
            controlTile(3, "keepAwake"),
            controlTile(4, "volumeUp"),
            controlTile(5, "brightnessDown"),
            controlTile(6, "previousTrack"),
            controlTile(7, "playPause"),
            controlTile(8, "nextTrack"),
            controlTile(9, "volumeDown")
        )
    )
}
