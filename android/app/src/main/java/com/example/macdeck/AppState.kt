package com.example.macdeck

import android.app.Application
import android.content.Context
import android.net.ConnectivityManager
import androidx.core.content.edit
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.setValue
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.util.UUID

sealed class AppUiState {
    object Searching : AppUiState()
    object DiscoveryFailed : AppUiState()
    data class EnterAddress(val initial: String, val failed: Boolean = false) : AppUiState()
    /** Multiple Macs found and no preferred one is on the network — let the user pick. */
    data class SelectingMac(val macs: List<DiscoveredMac>) : AppUiState()
    data class Connecting(val hostName: String) : AppUiState()
    data class PairingPending(val hostName: String) : AppUiState()
    data class EnterPairingCode(val hostName: String, val digits: String? = null, val confirmed: Boolean = false) : AppUiState()
    data class PairingDenied(val hostName: String) : AppUiState()
    data class VersionMismatch(val requiredVersion: Int) : AppUiState()
    data class Paired(
        val pages: List<DeckPage> = emptyList(),
        val isDisconnected: Boolean = false,
        val isLocked: Boolean = false,
        val targetPageID: String? = null,
        val error: String? = null,
        val hasSnapshot: Boolean = pages.isNotEmpty()
    ) : AppUiState() {
        fun withPages(snapshot: List<DeckPage>, rows: Int): Paired {
            if (isLocked) return this
            // Filter after the transport restores partial updates and reused artwork.
            val visible = snapshot.filter { page ->
                (0 until minOf(rows * 5, page.tiles.size)).any { page.tiles[it] != null }
            }
            return copy(pages = visible, hasSnapshot = true,
                targetPageID = targetPageID?.takeIf { id -> visible.any { it.id == id } })
        }

        fun requestPage(id: String): Paired {
            if (isLocked || id == LockedPage.ID || (hasSnapshot && pages.none { it.id == id })) return this
            return copy(targetPageID = id)
        }
    }
}

class AppViewModel(application: Application) : AndroidViewModel(application) {
    private val prefs = application.getSharedPreferences("macdeck_prefs", Context.MODE_PRIVATE)
    private val pairing = application.getSharedPreferences("macdeck_pairing", Context.MODE_PRIVATE)

    private val _uiState = MutableStateFlow<AppUiState>(AppUiState.Searching)
    val uiState: StateFlow<AppUiState> = _uiState.asStateFlow()

    private var clientID: String = prefs.getString("client_id", null) ?: run {
        val newID = UUID.randomUUID().toString()
        prefs.edit { putString("client_id", newID) }
        newID
    }

    var deviceName: String = prefs.getString("device_name", android.os.Build.MODEL) ?: android.os.Build.MODEL
        private set

    var gridRows by mutableIntStateOf(prefs.getInt("grid_rows", 2).coerceIn(2, 4))
        private set
    var allowPortrait: Boolean = prefs.getBoolean("allow_portrait", false)
        private set
    var showKeyNames: Boolean = prefs.getBoolean("show_key_names", true)
        private set
    private var syncLayout = false
    private var dockSuffix: String? = null
    var streamDeckEnabled by mutableStateOf(prefs.getBoolean("network_deck", false))
        private set
    var streamDeckRows by mutableIntStateOf(prefs.getInt("elgato_rows", gridRows).coerceIn(2, 3))
        private set
    var preferElgato by mutableStateOf(prefs.getBoolean("elgato_view", false))
        private set

    fun selectElgato(selected: Boolean) {
        if (selected && !streamDeckEnabled) {
            streamDeckEnabled = true
            prefs.edit { putBoolean("network_deck", true) }
            refreshNetworkDeck()
        }
        preferElgato = selected
        prefs.edit { putBoolean("elgato_view", selected) }
    }

    fun selectStreamDeckLayout(rows: Int) {
        if (rows !in 2..3 || rows == streamDeckRows) return
        selectElgato(true)
        streamDeckRows = rows
        prefs.edit { putInt("elgato_rows", rows) }
        stopNetworkDeck()
        refreshNetworkDeck()
    }

    internal var networkDeck by mutableStateOf<NetworkDeck?>(null)
        private set

    /** hostId of the Mac the user last intentionally connected to. */
    private var preferredHostId: String = prefs.getString("preferred_host_id", "") ?: ""

    private var webSocketManager: WebSocketManager? = null
    private var lockGeneration = 0

    private var chooseManually = false

    // Bonjour and the local broadcast can independently discover and lose the same computer.
    private val macByServiceName = mutableMapOf<String, DiscoveredMac>()

    /** The Mac we are currently connected / connecting to. */
    private var activeMac: DiscoveredMac? = null
    private var visible = false
    private var visiblePage: String? = null
    private var connectionGeneration = 0
    private var discoverySettle: Job? = null
    private var addressRetry: Job? = null
    private val connectivity = application.getSystemService(ConnectivityManager::class.java)
    private val networkHandle get() = connectivity?.activeNetwork?.networkHandle ?: 0L

    private fun retryAddress(service: String) {
        if (chooseManually || addressRetry != null) return
        val known = rememberedComputer(service, pairing.getString("last_service", null),
            pairing.getString("last_address", null), preferredHostId) ?: return
        scheduleRetry(known, 2600)
    }

    private fun scheduleRetry(known: DiscoveredMac, wait: Long) {
        val network = networkHandle
        addressRetry = viewModelScope.launch {
            delay(wait)
            val state = _uiState.value
            if (visible && activeMac == null && network == networkHandle && macByServiceName.isEmpty() &&
                (state == AppUiState.Searching || state == AppUiState.DiscoveryFailed)) connect(known, retry = true)
        }
    }

    private val discoveryManager = DiscoveryManager(application,
        onServiceFound = ::retryAddress,
        onServiceResolved = { mac ->
            macByServiceName[mac.serviceName] = mac
            if (!chooseManually && visible && activeMac == null && mac.isLanReply && mac.hostId == preferredHostId) {
                connectToMac(mac)
            } else if (discoverySettle?.isActive != true) {
                discoverySettle = viewModelScope.launch {
                    delay(800)
                    if (visible && activeMac == null) evaluateDiscoveredMacs()
                }
            }
        },
        onServiceLost = { name ->
            macByServiceName.remove(name)
            if (name == pairing.getString("last_service", null)) cancelAddressRetry()
            if (visible && activeMac == null) evaluateDiscoveredMacs()
        },
        onFailure = {
            discoverySettle?.cancel()
            _uiState.value = AppUiState.DiscoveryFailed
        }
    )

    private var scanningGeneration: Int? = null

    fun beginPairingScan() {
        scanningGeneration = connectionGeneration
    }

    fun finishPairingScan(payload: String?): Boolean {
        val current = scanningGeneration == connectionGeneration
        scanningGeneration = null
        if (!current || payload == null || !payload.startsWith("MACDECK:2:")) return false
        return submitPairingCode(payload.removePrefix("MACDECK:2:"))
    }

    fun setVisible(isVisible: Boolean) {
        visible = isVisible
        refreshNetworkDeck()
        if (visible) {
            if (_uiState.value is AppUiState.EnterAddress) return
            if (activeMac == null) reconnectOrDiscover() else visiblePage?.let(::pageVisible)
        } else {
            if (visiblePage != null) webSocketManager?.pageVisible(null)
            discoveryManager.stopDiscovery()
            // A device-credential prompt can cover the activity during remote unlock.
            if (_uiState.value !is AppUiState.Paired && scanningGeneration != connectionGeneration) clearConnection()
        }
    }

    private fun cancelAddressRetry() {
        addressRetry?.cancel()
        addressRetry = null
    }

    private fun clearConnection() {
        stopNetworkDeck()
        connectionGeneration++
        syncLayout = false
        dockSuffix = null
        cancelAddressRetry()
        discoverySettle?.cancel()
        discoverySettle = null
        webSocketManager?.disconnect()
        webSocketManager = null
        activeMac = null
        visiblePage = null
        lockGeneration++
    }

    private fun stopNetworkDeck() {
        val deck = networkDeck ?: return
        deck.close()
        networkDeck = null
        webSocketManager?.pageVisible(visiblePage, dockOnline = false)
    }

    private fun refreshNetworkDeck() {
        val state = _uiState.value as? AppUiState.Paired
        val mac = activeMac
        val model = DeckModel.entries.first { it.rows == streamDeckRows }
        if (!visible || !streamDeckEnabled || state == null || !state.hasSnapshot || state.isLocked ||
            state.isDisconnected || mac == null || localComputer(mac.host) == null) {
            stopNetworkDeck()
        } else if (networkDeck == null) {
            networkDeck = NetworkDeck(getApplication(), NetworkDeckProtocol(model, clientID, dockSuffix)).apply {
                start(mac.host) { webSocketManager?.pageVisible(visiblePage, dockOnline = true) }
            }
        }
    }

    // ---------------------------------------------------------------------------
    // Discovery events
    // ---------------------------------------------------------------------------

    private fun evaluateDiscoveredMacs() {
        // A Mac can advertise multiple interfaces. The replying address is directly reachable.
        val computers = macByServiceName.values.sortedByDescending { it.isLanReply }
            .distinctBy { it.hostId.ifEmpty { "${it.host}:${it.port}" } }
        val preferred = computers.firstOrNull { preferredHostId.isNotEmpty() && it.hostId == preferredHostId }
        when {
            computers.isEmpty() -> _uiState.value = AppUiState.Searching
            chooseManually -> _uiState.value = AppUiState.SelectingMac(computers)
            preferred != null -> connectToMac(preferred)
            computers.size == 1 -> connectToMac(computers.first())
            else -> _uiState.value = AppUiState.SelectingMac(computers)
        }
    }

    // ---------------------------------------------------------------------------
    // Connection management
    // ---------------------------------------------------------------------------

    private fun reconnectOrDiscover() {
        if (chooseManually) return startDiscovery()
        val service = pairing.getString("last_service", null)
        val network = networkHandle
        val saved = if (network != 0L && pairing.getLong("last_network", 0L) == network && service != null)
            rememberedComputer(service, service, pairing.getString("last_address", null), preferredHostId) else null
        if (saved != null) return connect(saved, retry = true)
        startDiscovery()
        // Older versions saved only the IP after manual pairing. Let a fresh address win.
        pairing.getString("direct_address", null)?.let(::localComputer)?.let { scheduleRetry(it, 1500) }
    }

    private fun retryDiscovery(mac: DiscoveredMac) {
        startDiscovery()
        // A cold start can race Wi-Fi. Retry the paired manual IP once, with host verification.
        if (!mac.isManual && visible && pairing.getString("direct_address", null) == mac.host) {
            localComputer(mac.host)?.let { scheduleRetry(it, 1500) }
        }
    }

    fun enterAddress() {
        discoveryManager.stopDiscovery()
        clearConnection()
        _uiState.value = AppUiState.EnterAddress(pairing.getString("direct_address", null)
            ?: pairing.getString("last_address", null).orEmpty())
    }

    fun startDiscovery() {
        if (!visible) return
        cancelAddressRetry()
        discoveryManager.stopDiscovery()
        discoverySettle?.cancel()
        macByServiceName.clear()
        _uiState.value = AppUiState.Searching
        discoveryManager.startDiscovery()
        // On the same Android network, the multicast announcement itself can also go missing.
        val previousNetwork = pairing.getLong("last_network", 0L)
        if (previousNetwork != 0L && previousNetwork == networkHandle) {
            pairing.getString("last_service", null)?.let(::retryAddress)
        }
    }

    fun connectToMac(mac: DiscoveredMac) = connect(mac, retry = false)

    private fun connect(mac: DiscoveredMac, retry: Boolean) {
        if (!visible) return
        clearConnection()
        val generation = connectionGeneration
        chooseManually = false
        activeMac = mac
        _uiState.value = AppUiState.Connecting(mac.name)
        discoveryManager.stopDiscovery()
        if (retry) {
            // A stale address gets one bounded attempt. Only a successful pairing restores it.
            addressRetry = viewModelScope.launch {
                delay(3200)
                if (generation == connectionGeneration) {
                    pairing.edit { remove("last_address") }
                    clearConnection()
                    retryDiscovery(mac)
                }
            }
        }
        // Discovery and manual IP connections should share one authenticated pairing.
        fun codeKey(hostId: String?) = (hostId ?: mac.hostId).takeIf { it.isNotEmpty() }?.let { "pairing_code.$it" }
        webSocketManager = WebSocketManager(
            clientID = clientID,
            deviceName = deviceName.trim().take(64).ifEmpty { "Android" },
            gridRows = gridRows,
            expectedHost = if (mac.isManual) preferredHostId.takeIf { retry && it.isNotEmpty() }
                           else mac.hostId.takeIf { it.isNotEmpty() },
            allowNewPairing = !retry,
            savedCode = { hostId -> codeKey(hostId)?.let { pairing.getString(it, null) } },
            onMessage = { message -> viewModelScope.launch {
                if (generation == connectionGeneration) handleServerMessage(message, mac.name)
            } },
            onCompare = { digits -> viewModelScope.launch {
                if (generation == connectionGeneration) _uiState.value = AppUiState.EnterPairingCode(mac.name, digits)
            } },
            onCodeRequested = { viewModelScope.launch {
                if (generation == connectionGeneration) _uiState.value = AppUiState.EnterPairingCode(mac.name)
            } },
            onPaired = { hostId, code -> viewModelScope.launch {
                if (generation == connectionGeneration) {
                    cancelAddressRetry()
                    // A successful encrypted handshake binds both discovery paths and manual IP to one host.
                    val wasManual = mac.isManual || (preferredHostId == hostId && pairing.contains("direct_address"))
                    preferredHostId = hostId.orEmpty()
                    prefs.edit { putString("preferred_host_id", preferredHostId) }
                    val remember = hostId != null && mac.port == LanDiscovery.PORT && localComputer(mac.host) != null
                    pairing.edit {
                        putString("direct_address", mac.host.takeIf { wasManual })
                        val service = if (mac.isLanReply || mac.isManual) mac.name else mac.serviceName
                        putString("last_service", service.takeIf { remember })
                        putString("last_address", mac.host.takeIf { remember })
                        putLong("last_network", if (remember) networkHandle else 0L)
                        codeKey(hostId)?.let { key -> putString(key, code) }
                    }
                }
            } },
            onDisconnected = { viewModelScope.launch {
                if (generation == connectionGeneration) {
                    val previous = _uiState.value
                    clearConnection()
                    if (retry && previous !is AppUiState.Paired) pairing.edit { remove("last_address") }
                    if (!retry && mac.isManual && (previous is AppUiState.Connecting || previous is AppUiState.PairingPending)) {
                        _uiState.value = AppUiState.EnterAddress(mac.host, failed = true)
                        return@launch
                    }
                    _uiState.value = when (previous) {
                        is AppUiState.Paired -> previous.copy(isDisconnected = true)
                        is AppUiState.EnterPairingCode -> AppUiState.PairingDenied(mac.name)
                        else -> AppUiState.Searching
                    }
                    delay(when {
                        previous is AppUiState.EnterPairingCode -> 3000L
                        previous is AppUiState.Connecting && retry -> 100L
                        else -> 1500L
                    })
                    if (generation + 1 == connectionGeneration) {
                        when {
                            previous is AppUiState.Paired -> reconnectOrDiscover()
                            retry -> retryDiscovery(mac)
                            else -> startDiscovery()
                        }
                    }
                }
            } }
        )
        try {
            webSocketManager?.connect(mac.host, mac.port)
        } catch (_: IllegalArgumentException) {
            clearConnection()
            startDiscovery()
        }
    }

    fun confirmPairing(state: AppUiState.EnterPairingCode) {
        if (_uiState.value !== state || state.confirmed) return
        if (webSocketManager?.confirmMatch(state.digits ?: return) == true) {
            _uiState.value = state.copy(confirmed = true)
        }
    }

    fun submitPairingCode(code: String): Boolean = webSocketManager?.submitCode(code) == true

    fun chooseAnotherComputer() {
        chooseManually = true
        pairing.edit {
            remove("direct_address")
            remove("last_service")
            remove("last_address")
            remove("last_network")
        }
        clearConnection()
        preferredHostId = ""
        prefs.edit { remove("preferred_host_id") }
        startDiscovery()
    }

    private fun handleServerMessage(message: ServerMessage, hostName: String) {
        when (message) {
            is PairingPending -> _uiState.value = AppUiState.PairingPending(hostName)
            is PairingApproved -> {
                // Both hosts push the first snapshot as soon as pairing succeeds.
                _uiState.value = AppUiState.Paired()
            }
            is PairingDenied -> _uiState.value = AppUiState.PairingDenied(hostName)
            is VersionMismatch -> {
                _uiState.value = AppUiState.VersionMismatch(message.requiredVersion)
                webSocketManager?.disconnect()
            }
            is GridLayout -> if (message.gridRows in 2..4) {
                if (!syncLayout) dockSuffix = message.dockSuffix
                syncLayout = true
                if (gridRows != message.gridRows) {
                    gridRows = message.gridRows
                    prefs.edit { putInt("grid_rows", gridRows) }
                }
            }
            is PageSync -> paired { current ->
                current.withPages(message.page, gridRows).also { next ->
                    if (visiblePage != null && next.pages.none { it.id == visiblePage }) {
                        visiblePage = null
                        if (visible) webSocketManager?.pageVisible(null)
                    }
                }
            }
            is SwitchToPage -> paired { it.requestPage(message.pageID) }
            is LockStateChanged -> paired {
                if (it.isLocked == message.isLocked) it else {
                    lockGeneration++
                    visiblePage = null
                    AppUiState.Paired(isLocked = message.isLocked)
                }
            }
            is ErrorMessage -> paired { it.copy(error = message.message) }
            is KeyArtwork -> networkDeck?.applyArtwork(message)
            is PongMessage -> Unit
        }
        if (message is PageSync || message is LockStateChanged || message is PairingDenied ||
            message is VersionMismatch || message is PairingApproved) refreshNetworkDeck()
    }

    private fun paired(update: (AppUiState.Paired) -> AppUiState.Paired) {
        val current = _uiState.value as? AppUiState.Paired ?: return
        if (!current.isDisconnected) _uiState.value = update(current)
    }

    fun pageSwitchHandled(id: String) = paired {
        if (it.targetPageID == id) it.copy(targetPageID = null) else it
    }

    fun pageVisible(id: String?) {
        val paired = _uiState.value as? AppUiState.Paired ?: return
        if (!paired.isLocked && !paired.isDisconnected && (id == null || paired.pages.any { it.id == id })) {
            visiblePage = id
            if (visible) webSocketManager?.pageVisible(id)
        }
    }

    fun clearError() = paired { it.copy(error = null) }

    private fun currentKey(pageID: String, index: Int, tile: DeckTile): DeckTile? {
        val current = _uiState.value as? AppUiState.Paired ?: return null
        if (current.isDisconnected || current.isLocked || index !in 0 until gridRows * 5) return null
        val key = current.pages.find { it.id == pageID }?.tiles?.getOrNull(index)
        return key?.takeIf {
            it.id == tile.id && it.tileType == tile.tileType &&
                it.gestureLabels == tile.gestureLabels && it.control == tile.control
        }
    }

    fun triggerSlot(pageID: String, index: Int, tile: DeckTile) {
        if (currentKey(pageID, index, tile) != null) webSocketManager?.triggerSlot(pageID, index, tile.id)
    }

    fun keyInput(pageID: String, index: Int, tile: DeckTile, input: KeyInput) {
        val key = currentKey(pageID, index, tile) ?: return
        if (key.control == "trackpad" || input.kind in key.gestureLabels) {
            webSocketManager?.keyInput(pageID, index, tile.id, input)
        }
    }

    fun setLevel(pageID: String, index: Int, tile: DeckTile, value: Int) {
        if (value in 0..100 && currentKey(pageID, index, tile)?.adjustable == true) {
            webSocketManager?.setLevel(pageID, index, tile.id, value)
        }
    }

    fun triggerLockedSlot(index: Int, authenticate: (() -> Unit) -> Unit) {
        val current = _uiState.value as? AppUiState.Paired ?: return
        if (!current.isLocked || current.isDisconnected || LockedPage.page.tiles.getOrNull(index) == null) return
        val generation = lockGeneration
        val send = {
            val state = _uiState.value as? AppUiState.Paired
            if (generation == lockGeneration && state?.isLocked == true && !state.isDisconnected) {
                webSocketManager?.triggerSlot(LockedPage.ID, index, null)
            }
        }
        if (index == LockedPage.UNLOCK_SLOT_INDEX) authenticate(send) else send()
    }

    fun requestArtwork(revision: Long, slots: Int) {
        val display = networkDeck?.display ?: return
        if (visible && visiblePage == null) webSocketManager?.pageVisible(null, revision, slots, display.samples(slots), deckPID = display.model.pid)
    }

    fun requestSync() { webSocketManager?.requestSync() }

    fun updateSettings(input: String, rows: Int, portrait: Boolean, names: Boolean, device: Boolean) {
        val name = input.trim()
        if (name.isEmpty() || name.length > 64 || rows !in 2..4) return
        if (allowPortrait != portrait || showKeyNames != names) {
            allowPortrait = portrait
            showKeyNames = names
            prefs.edit {
                putBoolean("allow_portrait", portrait)
                putBoolean("show_key_names", names)
            }
        }
        if (streamDeckEnabled != device) {
            streamDeckEnabled = device
            if (!device) selectElgato(false)
            prefs.edit { putBoolean("network_deck", device) }
        }
        if (deviceName == name && gridRows == rows) return refreshNetworkDeck()
        val live = syncLayout && _uiState.value is AppUiState.Paired
        if (live && rows != gridRows) webSocketManager?.setGrid(rows)
        if (live && deviceName == name) return refreshNetworkDeck()
        deviceName = name
        gridRows = rows
        prefs.edit { putString("device_name", name).putInt("grid_rows", rows) }
        val current = activeMac
        if (current != null && _uiState.value is AppUiState.Paired) {
            connect(current, retry = !current.isManual && current.hostId.isNotEmpty())
        } else {
            clearConnection()
            reconnectOrDiscover()
        }
    }

    fun resetPairing() {
        clientID = UUID.randomUUID().toString()
        pairing.edit { clear() }
        prefs.edit { putString("client_id", clientID) }
        preferredHostId = ""
        prefs.edit { remove("preferred_host_id") }
        clearConnection()
        startDiscovery()
    }

    override fun onCleared() {
        super.onCleared()
        discoveryManager.stopDiscovery()
        clearConnection()
    }

}
