package com.example.macdeck

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.net.wifi.WifiManager
import android.os.SystemClock
import android.util.Base64
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.core.graphics.createBitmap
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.awaitCancellation
import kotlinx.coroutines.cancel
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.io.Closeable
import java.io.DataInputStream
import java.io.IOException
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import javax.jmdns.JmDNS
import javax.jmdns.ServiceInfo
import kotlin.math.abs

// The live JPEG is inverted and already includes the title. Compare the artwork
// outside the label before letting a static file replace a live plugin image.
private fun matchesKey(raw: Bitmap, art: Bitmap, key: StreamDeckArtwork): Boolean {
    val n = raw.width
    val live = IntArray(n * n)
    val source = IntArray(n * n)
    raw.getPixels(live, 0, n, 0, 0, n, n)
    Bitmap.createScaledBitmap(art, n, n, true).getPixels(source, 0, n, 0, 0, n, n)
    val hasText = !key.title.isNullOrBlank()
    val both = key.title?.contains('\n') == true
    var samples = 0
    var error = 0
    var different = 0
    for (y in 0 until n step 2) {
        if (hasText && when {
            both -> y < n / 4 || y >= 3 * n / 4
            key.alignment == "top" -> y < n / 4
            key.alignment == "bottom" -> y >= 3 * n / 4
            else -> y in n / 3..2 * n / 3
        }) continue
        for (x in 0 until n step 2) {
            val i = y * n + x
            val a = source[i]
            val b = live[live.lastIndex - i]
            val alpha = Color.alpha(a)
            if (key.overlay && alpha < 245) continue
            val diff = abs(Color.red(a) * alpha / 255 - Color.red(b)) +
                abs(Color.green(a) * alpha / 255 - Color.green(b)) +
                abs(Color.blue(a) * alpha / 255 - Color.blue(b))
            samples++
            error += diff
            if (diff > 150) different++
        }
    }
    return samples >= n * n / 100 && error < 45 * samples && different * 12 < samples
}

internal class DeckDisplay(val model: DeckModel) {
    val tiles = List(model.keys + 1) { mutableStateOf<Bitmap?>(null) }
    private val frames = arrayOfNulls<ByteArray>(model.keys)
    private val scaler = KeyScaler(model.pixels)
    data class Face(val bitmap: Bitmap, val title: String?, val fontSize: Int, val alignment: String, val color: String,
                    val overlay: Boolean, val monitor: MonitorKey? = null)
    val faces = List(model.keys) { mutableStateOf<Face?>(null) }
    val changes = Channel<Unit>(Channel.CONFLATED)
    private val changed = LongArray(model.keys)
    @Volatile var revision = SystemClock.elapsedRealtimeNanos()
        private set
    var brightness by mutableFloatStateOf(1f)
    val events = Channel<Int>(64)
    private var held = 0

    @Synchronized fun changedSince(last: Long): Int {
        var mask = 0
        for (i in changed.indices) if (changed[i] > last && faces[i].value == null) mask = mask or (1 shl i)
        return mask
    }

    fun key(index: Int, down: Boolean) {
        if (index !in 0 until model.inputs) return
        val mask = 1 shl index
        val next = if (down) held or mask else held and mask.inv()
        if (next == held) return
        held = next
        if (!events.trySend(held).isSuccess) events.close(IOException("Key queue full"))
    }

    @Synchronized fun draw(region: DeckImages.Region, jpeg: ByteArray) {
        val key = region.index < model.keys
        if (key && frames[region.index].contentEquals(jpeg)) return
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(jpeg, 0, jpeg.size, bounds)
        if (bounds.outMimeType != "image/jpeg" || bounds.outWidth != region.width || bounds.outHeight != region.height) return
        val image = BitmapFactory.decodeByteArray(jpeg, 0, jpeg.size) ?: return
        val tile = tiles[region.index]
        val face = faces.getOrNull(region.index)?.value
        val meter = face?.monitor?.render(image)
        // The HID images already come rotated 180°. Keep them in that orientation until display.
        tile.value = if (key) {
            if (meter == null) scaler.scale(image) else image
        } else if (region.width != 248 || region.height != 58) {
            val bar = tile.value?.copy(Bitmap.Config.ARGB_8888, true) ?: createBitmap(248, 58)
            Canvas(bar).drawBitmap(image, (248 - region.x - region.width).toFloat(), (58 - region.y - region.height).toFloat(), null)
            bar
        } else image
        if (key) {
            frames[region.index] = jpeg
            revision = SystemClock.elapsedRealtimeNanos()
            changed[region.index] = revision
            faces[region.index].value = if (meter == null) null else face.copy(bitmap = meter)
            if (meter == null) changes.trySend(Unit)
        }
    }

    private fun decodeArtwork(encoded: String, meter: Boolean): Bitmap? {
        if (encoded.length > 350000) return null
        val bytes = try { Base64.decode(encoded, Base64.DEFAULT) } catch (_: IllegalArgumentException) { return null }
        val size = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, size)
        if (size.outMimeType != "image/png") return null
        if (meter) {
            if (size.outWidth != model.pixels * 5 || size.outHeight != model.pixels / 4 * 21) return null
        } else if (size.outWidth !in 97..512 || size.outHeight != size.outWidth) return null
        return BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
    }

    fun applyArtwork(message: KeyArtwork) {
        if (message.keys.size > model.keys || message.revision > revision) return
        for (key in message.keys) {
            val i = key.slot
            if (i !in faces.indices || (key.title?.length ?: 0) > 256) continue
            if (key.meter && (key.overlay || key.title !in listOf("CPU", "RAM"))) continue
            if (key.alternate != null && !key.overlay) continue
            val raw = synchronized(this) {
                if (changed[i] > message.revision || faces[i].value != null) null else tiles[i].value
            } ?: continue
            val art = decodeArtwork(key.image, key.meter) ?: continue
            val monitor = if (key.meter) MonitorKey(model.pixels, art) else null
            val bitmap = if (monitor != null) {
                val jpeg = synchronized(this) { frames[i] } ?: continue
                val frame = BitmapFactory.decodeByteArray(jpeg, 0, jpeg.size) ?: continue
                monitor.render(frame) ?: continue
            } else {
                val first = art.takeIf { matchesKey(raw, it, key) }
                val other = key.alternate?.let { decodeArtwork(it, false) }?.takeIf { matchesKey(raw, it, key) }
                // Bright album art can match both masks. Keep the live image if ambiguous.
                if (first != null && other != null) continue
                first ?: other ?: continue
            }
            synchronized(this) {
                if (tiles[i].value === raw) faces[i].value = Face(bitmap, key.title, key.fontSize, key.alignment, key.color, key.overlay, monitor)
            }
        }
    }
}

// Only advertise while the authenticated MacDeck session is visible and unlocked.
// CORA has no pairing step, so accept sockets only from that session's computer.
internal class NetworkDeck(context: Context, private val protocol: NetworkDeckProtocol) : Closeable {
    private val wifi = context.applicationContext.getSystemService(WifiManager::class.java)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val sockets = mutableSetOf<Closeable>()
    private companion object { val registration = Mutex() }
    var display by mutableStateOf<DeckDisplay?>(null)
        private set
    var status by mutableStateOf("Starting network device…")
        private set

    fun applyArtwork(message: KeyArtwork) {
        val panel = display ?: return
        scope.launch(Dispatchers.Default) { panel.applyArtwork(message) }
    }

    fun start(host: String) {
        scope.launch {
            try {
                val peer = InetAddress.getByName(host)
                val local = DatagramSocket().use {
                    it.connect(peer, NetworkDeckProtocol.PORT)
                    it.localAddress
                }
                if (local.isAnyLocalAddress || local.isLoopbackAddress) throw IOException()
                val servers = listOf(NetworkDeckProtocol.PORT, NetworkDeckProtocol.CHILD_PORT).map { port ->
                    ServerSocket().also {
                        if (!track(it)) return@launch
                        it.reuseAddress = true
                        it.bind(InetSocketAddress(local, port), 4)
                    }
                }
                servers.forEachIndexed { index, server -> launch { listen(server, peer, index == 1) } }
                launch { advertise(local) }
            } catch (_: Exception) {
                status = "Couldn’t start the network device. Check Wi-Fi or reconnect."
                close()
            }
        }
    }

    // Stream Deck caches the SRV hostname. Android NSD rotates it when the app returns
    // from the background. Advertise one stable IPv4 target on the paired interface.
    private suspend fun advertise(local: InetAddress) = registration.withLock {
        val address = local.hostAddress
        status = "Add by IP in Stream Deck · $address"
        var multicast: WifiManager.MulticastLock? = null
        try {
            multicast = wifi?.createMulticastLock("MacDeck:NetworkDeck")
            multicast?.acquire()
            val name = "MacDeck " + protocol.serial.takeLast(4)
            val info = ServiceInfo.create("_elg._tcp.local.", "Network $name", NetworkDeckProtocol.PORT,
                0, 0, protocol.discovery)
            // Supply the name on the address too so JmDNS never waits for a reverse DNS lookup.
            val hostname = "macdeck-" + protocol.serial.lowercase()
            JmDNS.create(InetAddress.getByAddress(hostname, local.address), hostname).use { dns ->
                dns.registerService(info)
                status = "Add Network Device → $name · $address"
                awaitCancellation()
            }
        } catch (error: Exception) {
            if (scope.isActive) status = "Add by IP in Stream Deck · $address"
        } finally {
            if (multicast?.isHeld == true) multicast.release()
        }
    }

    @Synchronized private fun track(socket: Closeable): Boolean {
        if (scope.isActive && sockets.size < 8) return sockets.add(socket)
        socket.close()
        return false
    }

    private suspend fun listen(server: ServerSocket, peer: InetAddress, child: Boolean) {
        while (scope.isActive) {
            val client = try { server.accept() } catch (_: IOException) { return }
            if (client.inetAddress != peer) {
                runCatching { client.close() }
                continue
            }
            if (!track(client)) continue
            scope.launch {
                val panel = if (child) DeckDisplay(protocol.model) else null
                try {
                    client.use { exchange(it, panel) }
                } catch (_: IOException) {
                    // The desktop also opens short-lived discovery connections.
                } finally {
                    synchronized(this@NetworkDeck) {
                        sockets.remove(client)
                        if (display === panel) display = null
                    }
                    panel?.events?.close()
                    panel?.changes?.close()
                }
            }
        }
    }

    private suspend fun exchange(socket: Socket, panel: DeckDisplay?) = coroutineScope {
        socket.soTimeout = 14000
        socket.tcpNoDelay = true
        val input = DataInputStream(socket.getInputStream().buffered())
        val output = socket.getOutputStream()
        fun send(frame: DockFrame) = synchronized(output) { output.write(frame.encode()) }
        val images = DeckImages(protocol.model)
        val heartbeat = launch {
            var seq = 0
            while (isActive) {
                send(DockFrame.heartbeat(seq++))
                delay(2000)
            }
        }
        val keys = panel?.let { launch { for (states in it.events) send(protocol.input(states)) } }
        try {
            while (isActive) {
                val f = DockFrame.read(input)
                val data = f.data
                protocol.reply(f, panel != null)?.let(::send)
                if (data.size < 2 || data[0] == 3.toByte() && data[1] == 26.toByte()) continue
                if (panel == null || f.flags and 0x0300 != 0) continue
                if (data.size >= 3 && data[0] == 3.toByte() && data[1] == 8.toByte()) {
                    panel.brightness = (data[2].toInt() / 100f).coerceIn(0.1f, 1f)
                }
                images.accept(data) { region, bytes ->
                    panel.draw(region, bytes)
                    if (panel.tiles[region.index].value != null && display !== panel) {
                        synchronized(this@NetworkDeck) { if (scope.isActive) display = panel }
                    }
                }
            }
        } finally {
            keys?.cancel()
            heartbeat.cancel()
        }
    }

    @Synchronized override fun close() {
        scope.cancel()
        sockets.forEach { runCatching { it.close() } }
        sockets.clear()
        display = null
    }
}
