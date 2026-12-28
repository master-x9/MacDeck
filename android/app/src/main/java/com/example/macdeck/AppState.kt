package com.example.macdeck

import android.app.Application
import android.content.Context
import androidx.core.content.edit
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
    data class EnterPairingCode(val hostName: String) : AppUiState()
    data class PairingDenied(val hostName: String) : AppUiState()
    data class VersionMismatch(val requiredVersion: Int) : AppUiState()
    data class Paired(
        val pages: List<DeckPage> = emptyList(),
        val isDisconnected: Boolean = false,
        val isLocked: Boolean = false,
        val targetPageID: String? = null,
        val error: String? = null
    ) : AppUiState()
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

    var gridRows: Int = prefs.getInt("grid_rows", 2).coerceIn(2, 4)
        private set

    /** hostId of the Mac the user last intentionally connected to. */
    private var preferredHostId: String = prefs.getString("preferred_host_id", "") ?: ""

    private var webSocketManager: WebSocketManager? = null
    private var lockGeneration = 0

    private var chooseManually = false

    /** serviceName (Bonjour instance name) → DiscoveredMac, so lost events can remove by name. */
    private val macByServiceName = mutableMapOf<String, DiscoveredMac>()

    /** The Mac we are currently connected / connecting to. */
    private var activeMac: DiscoveredMac? = null
    private var visible = false
    private var visiblePage: String? = null
    private var connectionGeneration = 0
    private var discoverySettle: Job? = null

    private val discoveryManager = DiscoveryManager(application,
        onServiceResolved = { mac ->
            macByServiceName[mac.serviceName] = mac
            if (discoverySettle?.isActive != true) {
                discoverySettle = viewModelScope.launch {
                    delay(800)
                    if (visible && activeMac == null) evaluateDiscoveredMacs()
                }
            }
        },
        onServiceLost = { name ->
            macByServiceName.remove(name)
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

    private fun clearConnection() {
        connectionGeneration++
        discoverySettle?.cancel()
        discoverySettle = null
        webSocketManager?.disconnect()
        webSocketManager = null
        activeMac = null
        visiblePage = null
        lockGeneration++
    }

    // ---------------------------------------------------------------------------
    // Discovery events
    // ---------------------------------------------------------------------------

    private fun evaluateDiscoveredMacs() {
        val computers = macByServiceName.values.distinctBy { it.hostId.ifEmpty { "${it.host}:${it.port}" } }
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
        val saved = pairing.getString("direct_address", null)?.let(::localComputer)
        if (saved != null && !chooseManually) connectToMac(saved) else startDiscovery()
    }

    fun enterAddress() {
        discoveryManager.stopDiscovery()
        clearConnection()
        _uiState.value = AppUiState.EnterAddress(pairing.getString("direct_address", null).orEmpty())
    }

    fun startDiscovery() {
        if (!visible) return
        discoveryManager.stopDiscovery()
        discoverySettle?.cancel()
        macByServiceName.clear()
        _uiState.value = AppUiState.Searching
        discoveryManager.startDiscovery()
    }

    fun connectToMac(mac: DiscoveredMac) {
        if (!visible) return
        clearConnection()
        val generation = connectionGeneration
        chooseManually = false
        activeMac = mac
        _uiState.value = AppUiState.Connecting(mac.name)
        discoveryManager.stopDiscovery()
        // Discovery and manual IP connections should share one authenticated pairing.
        fun codeKey(hostId: String?): String? {
            val id = if (mac.isManual || mac.hostId.isEmpty()) hostId ?: mac.hostId else mac.hostId
            return id.takeIf { it.isNotEmpty() }?.let { "pairing_code.$it" }
        }
        webSocketManager = WebSocketManager(
            clientID = clientID,
            deviceName = deviceName.trim().take(64).ifEmpty { "Android" },
            gridRows = gridRows,
            savedCode = { hostId -> codeKey(hostId)?.let { pairing.getString(it, null) } },
            onMessage = { message -> viewModelScope.launch {
                if (generation == connectionGeneration) handleServerMessage(message, mac.name)
            } },
            onCodeRequested = { viewModelScope.launch {
                if (generation == connectionGeneration) _uiState.value = AppUiState.EnterPairingCode(mac.name)
            } },
            onPaired = { hostId, code -> viewModelScope.launch {
                if (generation == connectionGeneration) {
                    codeKey(hostId)?.let { key -> pairing.edit { putString(key, code) } }
                }
            } },
            onDisconnected = { viewModelScope.launch {
                if (generation == connectionGeneration) {
                    val previous = _uiState.value
                    clearConnection()
                    if (mac.isManual && (previous is AppUiState.Connecting || previous is AppUiState.PairingPending)) {
                        _uiState.value = AppUiState.EnterAddress(mac.host, failed = true)
                        return@launch
                    }
                    _uiState.value = when (previous) {
                        is AppUiState.Paired -> previous.copy(isDisconnected = true)
                        is AppUiState.EnterPairingCode -> AppUiState.PairingDenied(mac.name)
                        else -> AppUiState.Searching
                    }
                    delay(if (previous is AppUiState.EnterPairingCode) 3000 else 1500)
                    if (generation + 1 == connectionGeneration) {
                        if (previous is AppUiState.Paired) reconnectOrDiscover() else startDiscovery()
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

    fun submitPairingCode(code: String): Boolean = webSocketManager?.submitCode(code) == true

    fun chooseAnotherComputer() {
        chooseManually = true
        pairing.edit { remove("direct_address") }
        clearConnection()
        preferredHostId = ""
        prefs.edit { remove("preferred_host_id") }
        startDiscovery()
    }

    private fun handleServerMessage(message: ServerMessage, hostName: String) {
        when (message) {
            is PairingPending -> _uiState.value = AppUiState.PairingPending(hostName)
            is PairingApproved -> {
                activeMac?.let { mac ->
                    // Only remember a manual address after the host proves the pairing.
                    pairing.edit { putString("direct_address", mac.host.takeIf { mac.isManual }) }
                    preferredHostId = if (mac.isManual) "" else mac.hostId
                    prefs.edit { putString("preferred_host_id", preferredHostId) }
                }
                // Both hosts push the first snapshot as soon as pairing succeeds.
                _uiState.value = AppUiState.Paired()
            }
            is PairingDenied -> _uiState.value = AppUiState.PairingDenied(hostName)
            is VersionMismatch -> {
                _uiState.value = AppUiState.VersionMismatch(message.requiredVersion)
                webSocketManager?.disconnect()
            }
            is PageSync -> paired { if (it.isLocked) it else it.copy(pages = message.page) }
            is SwitchToPage -> paired {
                if (it.isLocked || message.pageID == LockedPage.ID) it else it.copy(targetPageID = message.pageID)
            }
            is LockStateChanged -> paired {
                if (it.isLocked == message.isLocked) it else {
                    lockGeneration++
                    visiblePage = null
                    it.copy(isLocked = message.isLocked, pages = emptyList(), targetPageID = null, error = null)
                }
            }
            is ErrorMessage -> paired { it.copy(error = message.message) }
            is PongMessage -> Unit
        }
    }

    private fun paired(update: (AppUiState.Paired) -> AppUiState.Paired) {
        val current = _uiState.value as? AppUiState.Paired ?: return
        if (!current.isDisconnected) _uiState.value = update(current)
    }

    fun pageSwitchHandled(id: String) = paired {
        if (it.targetPageID == id) it.copy(targetPageID = null) else it
    }

    fun pageVisible(id: String) {
        val paired = _uiState.value as? AppUiState.Paired ?: return
        if (!paired.isLocked && !paired.isDisconnected && paired.pages.any { it.id == id }) {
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

    fun requestSync() { webSocketManager?.requestSync() }

    fun updateSettings(input: String, rows: Int) {
        val name = input.trim()
        if (name.isEmpty() || name.length > 64 || rows !in 2..4 || (deviceName == name && gridRows == rows)) return
        deviceName = name
        gridRows = rows
        prefs.edit { putString("device_name", name).putInt("grid_rows", rows) }
        clearConnection()
        reconnectOrDiscover()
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
