package com.example.macdeck

import android.util.Base64
import okhttp3.*
import okio.ByteString
import okio.ByteString.Companion.toByteString
import org.json.JSONObject
import java.security.SecureRandom
import java.util.concurrent.TimeUnit

class WebSocketManager(
    private val clientID: String,
    private val deviceName: String,
    private val gridRows: Int,
    private val savedCode: (String?) -> String?,
    private val onMessage: (ServerMessage) -> Unit,
    private val onCodeRequested: () -> Unit,
    private val onPaired: (String?, String) -> Unit,
    private val onDisconnected: () -> Unit,
    private val expectedHost: String? = null,
    private val allowNewPairing: Boolean = expectedHost == null,
    private val onCompare: (String) -> Unit = {}
) {
    companion object {
        private val sharedClient = OkHttpClient.Builder().pingInterval(5, TimeUnit.SECONDS).build()
        private val random = SecureRandom()
    }

    private val clientNonce = ByteArray(32).also(random::nextBytes)
    private var hostNonce: ByteArray? = null
    private var hostId: String? = null
    private var webSocket: WebSocket? = null
    private var session: SecureDeckSession? = null
    private var code: String? = null
    private var exchange: PairingExchange? = null
    private var comparison: Pair<String, String>? = null
    private var paired = false
    private var lastPages = emptyList<DeckPage>()
    @Volatile private var reportsPage = false

    @Synchronized
    fun connect(host: String, port: Int) {
        val url = HttpUrl.Builder().scheme("http").host(host).port(port).build()
        val request = Request.Builder().url(url).build()
        webSocket = sharedClient.newWebSocket(request, object : WebSocketListener() {
            private var waitingForSnapshot = false

            override fun onOpen(webSocket: WebSocket, response: Response): Unit = synchronized(this@WebSocketManager) {
                if (this@WebSocketManager.webSocket === webSocket) {
                    val commitment = try {
                        PairingExchange().also { exchange = it }.commitment
                    } catch (_: java.security.GeneralSecurityException) {
                        closeCurrent(webSocket)
                        return@synchronized
                    }
                    val hello = HelloCommand(clientID, deviceName, 2, gridRows,
                        Base64.encodeToString(clientNonce, Base64.NO_WRAP), supportsIconReuse = true, reportsPage = true,
                        supportsSharedDock = true, pairingCommitment = Base64.encodeToString(commitment, Base64.NO_WRAP))
                    webSocket.send(clientJson.encodeToString(ClientCommand.serializer(), hello))
                }
            }

            override fun onMessage(webSocket: WebSocket, text: String): Unit = synchronized(this@WebSocketManager) {
                if (this@WebSocketManager.webSocket !== webSocket || paired) return@synchronized
                try {
                    val message = JSONObject(text)
                    when (message.optString("type")) {
                        "secureChallenge" -> {
                            require(hostNonce == null)
                            hostNonce = Base64.decode(message.getString("nonce"), Base64.NO_WRAP).also {
                                require(it.size == 32)
                            }
                            hostId = message.optString("hostId").takeIf {
                                it.length == 36 && runCatching { java.util.UUID.fromString(it) }.isSuccess
                            }
                            require(expectedHost == null || hostId == expectedHost)
                            val initial = message.getBoolean("needsCode")
                            val pending = requireNotNull(exchange)
                            exchange = null
                            if (message.has("comparisonKey")) {
                                require(initial && allowNewPairing && hostId != null)
                                val remote = Base64.decode(message.getString("comparisonKey"), Base64.NO_WRAP)
                                val result = pending.finish(remote, clientNonce, requireNotNull(hostNonce))
                                comparison = result
                                check(webSocket.send(pending.publicKey.toByteString()))
                                onCompare(result.second)
                                return@synchronized
                            }
                            val known = if (initial) null else savedCode(hostId)
                            // Never prompt or start a new pairing at a remembered network address.
                            if (!allowNewPairing) require(known != null && submitCode(known))
                            else if (known == null || !submitCode(known)) onCodeRequested()
                            Unit
                        }
                        "versionMismatch", "pairingPending" -> if (hostNonce == null) {
                            onMessage(json.decodeFromString<ServerMessage>(text))
                        } else Unit
                        else -> Unit
                    }
                } catch (_: Exception) {
                    closeCurrent(webSocket)
                }
            }

            override fun onMessage(webSocket: WebSocket, bytes: ByteString) {
                val manager = this@WebSocketManager
                try {
                    val active = synchronized(manager) {
                        if (manager.webSocket !== webSocket) return
                        requireNotNull(session)
                    }
                    // OkHttp serializes reads. Large artwork must not hold the UI send lock.
                    val plaintext = active.open(bytes.toByteArray())
                    val message = json.decodeFromString<ServerMessage>(plaintext.decodeToString())
                    synchronized(manager) {
                        if (manager.webSocket !== webSocket) return
                        if (!paired) {
                            require(message is PairingApproved)
                            paired = true
                            onPaired(hostId, requireNotNull(code))
                        }
                    }
                    if (message is PageSync) {
                        if (waitingForSnapshot && message.partial) return
                        val restored = message.restoreIcons(lastPages)
                        if (restored == null) {
                            check(!waitingForSnapshot)
                            waitingForSnapshot = true
                            requestSync()
                            return
                        }
                        waitingForSnapshot = false
                        lastPages = restored.page
                        reportsPage = restored.reportsPage
                        onMessage(restored)
                    } else {
                        if (message is LockStateChanged && message.isLocked) lastPages = emptyList()
                        onMessage(message)
                    }
                } catch (_: Exception) {
                    synchronized(manager) { closeCurrent(webSocket) }
                }
            }

            override fun onClosing(webSocket: WebSocket, code: Int, reason: String) =
                synchronized(this@WebSocketManager) { closeCurrent(webSocket) }

            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) =
                synchronized(this@WebSocketManager) { closeCurrent(webSocket) }
        })
    }

    @Synchronized
    fun confirmMatch(digits: String): Boolean {
        val result = comparison ?: return false
        if (digits != result.second) return false
        comparison = null
        return submitCode(result.first)
    }

    @Synchronized
    fun submitCode(input: String): Boolean {
        if (comparison != null) return false
        val nonce = hostNonce ?: return false
        val socket = webSocket ?: return false
        val hex = input.filterNot(Char::isWhitespace).lowercase()
        if (session != null || !Regex("[0-9a-f]{32}").matches(hex)) return false
        val secret = hex.chunked(2).map { it.toInt(16).toByte() }.toByteArray()
        val secureSession = SecureDeckSession(secret, clientNonce, nonce)
        session = secureSession
        code = hex
        if (socket.send(secureSession.seal("pair".encodeToByteArray()).toByteString())) return true
        closeCurrent(socket)
        return false
    }

    @Synchronized
    private fun send(command: ClientCommand) {
        if (!paired) return
        val socket = webSocket ?: return
        val message = clientJson.encodeToString(ClientCommand.serializer(), command)
        if (session?.let { socket.send(it.seal(message.encodeToByteArray()).toByteString()) } != true) {
            closeCurrent(socket)
        }
    }

    fun pageVisible(pageID: String?, artwork: Long? = null, slots: Int? = null, samples: String? = null,
                    dockOnline: Boolean? = null, deckPID: Int? = null) {
        if (reportsPage) send(PageVisibleCommand(pageID, artwork, slots, samples, dockOnline, deckPID))
    }

    fun keyInput(pageID: String, index: Int, tileID: String, input: KeyInput) =
        send(KeyInputCommand(pageID, index, tileID, input))

    fun setLevel(pageID: String, index: Int, tileID: String, value: Int) = send(SetLevelCommand(pageID, index, tileID, value))

    fun triggerSlot(pageID: String, index: Int, tileID: String?) = send(TriggerSlotCommand(pageID, index, tileID))
    fun requestSync() = send(RequestSyncCommand())
    fun setGrid(rows: Int) = send(SetGridCommand(rows))

    private fun closeCurrent(socket: WebSocket) {
        if (webSocket !== socket) return
        disconnect()
        onDisconnected()
    }

    @Synchronized
    fun disconnect() {
        val socket = webSocket
        webSocket = null
        paired = false
        socket?.close(1000, "Disconnected")
    }
}
