package com.example.macdeck

import kotlinx.serialization.SerialName
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json

@Serializable
sealed class TileType

@Serializable
@SerialName("app")
data class AppTile(val bundleIdentifier: String, val name: String) : TileType()

@Serializable
@SerialName("systemControl")
data class SystemControlTile(val action: String) : TileType()

@Serializable
@SerialName("browserControl")
data class BrowserControlTile(val action: String) : TileType()

@Serializable
@SerialName("website")
data class WebsiteTile(val url: String, val name: String) : TileType()

@Serializable
@SerialName("shortcut")
data class ShortcutTile(val name: String) : TileType()

/** Mirrors the Swift side's `TileType.defaultLabel` fallback. */
fun TileType.defaultLabel(): String = when (this) {
    is AppTile -> name
    is WebsiteTile -> name
    is ShortcutTile -> name
    is SystemControlTile -> when (action) {
        "volumeUp" -> "Vol +"
        "volumeDown" -> "Vol −"
        "brightnessUp" -> "Bright"
        "brightnessDown" -> "Dim"
        "kbBrightnessUp" -> "KB Bright"
        "kbBrightnessDown" -> "KB Dim"
        "playPause" -> "Play"
        "nextTrack" -> "Next"
        "previousTrack" -> "Previous"
        "keepAwake" -> "Keep Awake"
        "dnd" -> "Do Not Disturb"
        else -> action.readable()
    }
    is BrowserControlTile -> action.readable()
}

private val wordBoundary = Regex("([a-z])([A-Z])")
private fun String.readable() = replace(wordBoundary, "$1 $2").replaceFirstChar { it.uppercase() }

@Serializable
data class DeckTile(
    val id: String,
    val slotIndex: Int,
    val tileType: TileType,
    val customLabel: String? = null,
    val iconData: String? = null,
    val keyColor: String? = null,
    val isActive: Boolean = false,
    val reuseIcon: Boolean = false,
    val detail: String? = null,
    val control: String? = null,
    val level: Int? = null,
    val progress: Int? = null,
    val span: String? = null,
    val gestureLabels: Map<String, String> = emptyMap(),
    val hasCustomIcon: Boolean? = null,
    val samples: List<Int>? = null
) {
    val label get() = customLabel?.takeIf { it.isNotBlank() } ?: tileType.defaultLabel()
    val adjustable get() = (control == "dial" || control == "slider") && level != null && level in 0..100
    val repeats get() = tileType is SystemControlTile && when (tileType.action) {
        "volumeUp", "volumeDown", "brightnessUp", "brightnessDown", "kbBrightnessUp", "kbBrightnessDown" -> true
        else -> false
    }
}

@Serializable
data class DeckPage(
    val id: String,
    val name: String,
    val pageNumber: Int,
    val tiles: List<DeckTile?>
)

internal data class KeyCell(val index: Int, val width: Int, val height: Int, val position: Int = index)

internal fun deckColumns(rows: Int) = if (rows == 2) 4 else 5

// Keep the original page and slot for all host messages, including the two legacy slots.
internal data class DeckScreen(val page: DeckPage, val offset: Int = 0, val name: String = page.name) {
    val id = "$offset:" + page.id
    val grid = if (offset == 0) page else page.copy(tiles = page.tiles.drop(offset).take(2))
}

internal fun List<DeckPage>.screens(rows: Int): List<DeckScreen> = buildList {
    for (page in this@screens) {
        val more = rows == 2 && (page.tiles.getOrNull(8) != null || page.tiles.getOrNull(9) != null)
        val first = !more || (0..7).any { page.tiles.getOrNull(it) != null }
        if (first) add(DeckScreen(page))
        if (more) add(DeckScreen(page, 8, if (first) page.name + " · 2" else page.name))
    }
}

internal fun DeckPage.cells(columns: Int, rows: Int): List<KeyCell> {
    // Transpose expanded layouts as a unit so a portrait display preserves every reserved space.
    if (columns < rows && tiles.any { it?.span != null }) {
        val landscape = cells(rows, columns)
        if (landscape.size < rows * columns) return landscape.map {
            KeyCell(it.index, it.height, it.width, (it.index % rows) * columns + it.index / rows)
        }
    }
    val used = BooleanArray(rows * columns)
    return buildList {
        for (index in used.indices) {
            if (used[index]) continue
            val span = tiles.getOrNull(index)?.span
            val wide = span == "wide" || span == "large"
            val tall = span == "tall" || span == "large"
            fun free(slot: Int) = slot in used.indices && !used[slot] && tiles.getOrNull(slot) == null
            val fits = (!wide || index % columns < columns - 1 && free(index + 1)) &&
                (!tall || free(index + columns)) && (!wide || !tall || free(index + columns + 1))
            if (fits && wide) used[index + 1] = true
            if (fits && tall) used[index + columns] = true
            if (fits && wide && tall) used[index + columns + 1] = true
            add(KeyCell(index, if (fits && wide) 2 else 1, if (fits && tall) 2 else 1))
        }
    }
}

@Serializable
sealed class ClientCommand

@Serializable
@SerialName("HELLO")
data class HelloCommand(
    val clientID: String,
    val deviceName: String,
    val protocolVersion: Int = 1,
    val gridRows: Int = 2,
    val nonce: String = "",
    val supportsIconReuse: Boolean = false,
    val reportsPage: Boolean = false
) : ClientCommand()

@Serializable
@SerialName("REQUEST_SYNC")
class RequestSyncCommand : ClientCommand()

@Serializable
@SerialName("PING")
class PingCommand : ClientCommand()

@Serializable
@SerialName("TRIGGER_SLOT")
data class TriggerSlotCommand(
    val pageID: String,
    val slotIndex: Int,
    val tileID: String? = null
) : ClientCommand()

@Serializable
@SerialName("PAGE_VISIBLE")
data class PageVisibleCommand(val pageID: String?, val artwork: Long? = null, val slots: Int? = null) : ClientCommand()

@Serializable
data class KeyInput(val kind: String, val dx: Int, val dy: Int) {
    constructor(kind: String) : this(kind, 0, 0)
}

@Serializable
@SerialName("KEY_INPUT")
data class KeyInputCommand(
    val pageID: String, val slotIndex: Int, val tileID: String, val input: KeyInput
) : ClientCommand()

@Serializable
@SerialName("SET_LEVEL")
data class SetLevelCommand(
    val pageID: String,
    val slotIndex: Int,
    val tileID: String,
    val value: Int
) : ClientCommand()

@Serializable
sealed class ServerMessage

@Serializable
@SerialName("pairingPending")
class PairingPending : ServerMessage()

@Serializable
@SerialName("pairingApproved")
class PairingApproved : ServerMessage()

@Serializable
@SerialName("pairingDenied")
class PairingDenied : ServerMessage()

@Serializable
@SerialName("versionMismatch")
data class VersionMismatch(
    val requiredVersion: Int
) : ServerMessage()

@Serializable
@SerialName("pong")
class PongMessage : ServerMessage()

@Serializable
data class StreamDeckArtwork(
    val slot: Int, val image: String, val title: String? = null, val fontSize: Int = 11,
    val alignment: String = "bottom", val color: String = "#ffffff", val overlay: Boolean = false,
    val meter: Boolean = false, val alternate: String? = null
)

@Serializable
@SerialName("keyArtwork")
data class KeyArtwork(val revision: Long, val keys: List<StreamDeckArtwork>) : ServerMessage()

@Serializable
@SerialName("error")
data class ErrorMessage(val message: String) : ServerMessage()

@Serializable
@SerialName("pageSync")
data class PageSync(
    val page: List<DeckPage>,
    val partial: Boolean = false,
    val reportsPage: Boolean = false
) : ServerMessage() {
    // The host references only the preceding snapshot on this encrypted connection.
    fun restoreIcons(previous: List<DeckPage>): PageSync? {
        val ids = HashSet<String>()
        var referencesArtwork = false
        for (current in page) {
            if (current.id.isBlank() || !ids.add(current.id) || current.tiles.size > 20) return null
            current.tiles.forEachIndexed { index, tile ->
                if (tile != null) {
                    if (tile.id.isBlank() || tile.slotIndex != index) return null
                    if (tile.reuseIcon) referencesArtwork = true
                }
            }
        }
        if (!partial && !referencesArtwork) return this
        val prior = previous.associateBy { it.id }
        if (partial && (previous.isEmpty() || page.any { it.id !in prior })) return null
        val restored = page.map { current ->
            val old = prior[current.id]
            val tiles = current.tiles.mapIndexed { index, tile ->
                if (tile?.reuseIcon != true) tile else {
                    val icon = old?.tiles?.getOrNull(index)?.iconData ?: return null
                    tile.copy(iconData = icon, reuseIcon = false)
                }
            }
            if (old != null && old.tiles == tiles && old.pageNumber == current.pageNumber && old.name == current.name) old
            else current.copy(tiles = tiles)
        }
        if (!partial) return copy(page = restored)
        val updates = restored.associateBy { it.id }
        return copy(page = previous.map { updates[it.id] ?: it }, partial = false)
    }
}

@Serializable
@SerialName("switchToPage")
data class SwitchToPage(
    val pageID: String
) : ServerMessage()

@Serializable
@SerialName("lockStateChanged")
data class LockStateChanged(
    val isLocked: Boolean
) : ServerMessage()

val json = Json {
    ignoreUnknownKeys = true
    classDiscriminator = "type"
}

val clientJson = Json {
    ignoreUnknownKeys = true
    classDiscriminator = "command"
}

/** A single MacDeck host discovered via Bonjour / NSD. */
data class DiscoveredMac(
    val name: String,     // Localized computer name from TXT record (or service name fallback)
    val hostId: String,   // Advertised UUID or a separate key for a manually entered address
    val host: String,
    val port: Int,
    val serviceName: String = name
) {
    val isManual get() = serviceName.isEmpty()
}

internal fun localComputer(input: String): DiscoveredMac? {
    val address = input.trim()
    val parts = address.split('.')
    if (parts.size != 4) return null
    val octets = parts.map {
        val value = it.toIntOrNull() ?: return null
        if (value !in 0..255 || it != value.toString()) return null
        value.toByte()
    }.toByteArray()
    val host = java.net.InetAddress.getByAddress(octets)
    if (!host.isSiteLocalAddress && !host.isLinkLocalAddress) return null
    return DiscoveredMac(address, "ip:$address", address, 62233, serviceName = "")
}

internal fun rememberedComputer(service: String, lastService: String?, address: String?, hostId: String): DiscoveredMac? {
    if (service.isBlank() || service != lastService || hostId.isBlank() || address == null) return null
    return localComputer(address)?.copy(name = service, serviceName = service, hostId = hostId)
}
