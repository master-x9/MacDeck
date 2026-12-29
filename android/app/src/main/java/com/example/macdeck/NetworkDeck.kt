package com.example.macdeck

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.net.wifi.WifiManager
import android.os.SystemClock
import android.util.Base64
import android.util.LruCache
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshots.Snapshot
import androidx.core.graphics.createBitmap
import androidx.core.graphics.scale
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
import java.net.BindException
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
    art.scale(n, n).getPixels(source, 0, n, 0, 0, n, n)
    val hasText = !key.title.isNullOrBlank()
    val both = key.title?.contains('\n') == true
    var samples = 0
    var error = 0
    var different = 0
    // Thin playback symbols have too few opaque pixels after subsampling.
    val stride = if (key.overlay) 1 else 2
    for (y in 0 until n step stride) {
        if (hasText && when {
            both -> y < n / 4 || y >= 3 * n / 4
            key.alignment == "top" -> y < n / 4
            key.alignment == "bottom" -> y >= 3 * n / 4
            else -> y in n / 3..2 * n / 3
        }) continue
        for (x in 0 until n step stride) {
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
    val minimum = when {
        key.appIcon -> n * n / 8
        key.overlay -> n * n / 40
        else -> n * n / 100
    }
    return samples >= minimum && error < 45 * samples && different * 12 < samples
}

// The Open Application action adds padding around the OS icon. Compare only
// opaque pixels at plausible insets and require a substantial matched foreground.
private fun matchesApp(raw: Bitmap, art: Bitmap, key: StreamDeckArtwork): Boolean {
    val preview = createBitmap(raw.width, raw.height)
    val canvas = Canvas(preview)
    val paint = Paint(Paint.FILTER_BITMAP_FLAG)
    val mask = key.copy(overlay = true)
    val n = raw.width.toFloat()
    for (p in 0..8) {
        val pad = n * p / 40f
        preview.eraseColor(Color.TRANSPARENT)
        canvas.drawBitmap(art, null, RectF(pad, pad, n - pad, n - pad), paint)
        if (matchesKey(raw, preview, mask)) return true
    }
    return false
}

// Compare color in blocks so JPEG ringing and small font differences don't reject a match.
private fun matchesBlocks(raw: Bitmap, art: Bitmap, cover: Boolean, centerOnly: Boolean = false): Boolean {
    fun blocks(bitmap: Bitmap, inverted: Boolean): IntArray {
        val pixels = IntArray(72 * 72)
        bitmap.scale(72, 72).getPixels(pixels, 0, 72, 0, 0, 72, 72)
        val result = IntArray(64 * 3)
        for (i in pixels.indices) {
            val c = pixels[if (inverted) pixels.lastIndex - i else i]
            val block = (i / 648 * 8 + i % 72 / 9) * 3
            result[block] += Color.red(c)
            result[block + 1] += Color.green(c)
            result[block + 2] += Color.blue(c)
        }
        return result
    }
    val live = blocks(raw, true)
    val original = blocks(art, false)
    var error = 0
    for (i in live.indices) {
        val x = i / 3 % 8 * 2 - 7
        val y = i / 24 * 2 - 7
        if (cover && (x * x + y * y < 44) != centerOnly) continue
        error += abs(live[i] - original[i])
    }
    return error < 3 * 81 * when {
        centerOnly -> 32 * 12
        cover -> 32 * 21
        else -> 64 * 20
    }
}

internal class DeckDisplay(val model: DeckModel) {
    // Compare at LCD resolution. The display copy has deliberately enhanced edges.
    private val nativeFrames = arrayOfNulls<Bitmap>(model.keys)
    val tiles = List(model.keys + 1) { mutableStateOf<Bitmap?>(null) }
    private val frames = arrayOfNulls<ByteArray>(model.keys)
    private val scaler = KeyScaler(model.pixels)
    private val artworkScaler by lazy { KeyScaler(144) }
    data class Face(val bitmap: Bitmap, val title: String?, val fontSize: Int, val alignment: String, val color: String,
                    val overlay: Boolean, val monitor: MonitorKey? = null, val background: Bitmap? = null,
                    val coverPixels: Int = background?.width ?: 0, val appIcon: Boolean = false)
    private class Frame(val slot: Int, val jpeg: ByteArray) {
        override fun equals(other: Any?) = other is Frame && slot == other.slot && jpeg.contentEquals(other.jpeg)
        override fun hashCode() = 31 * slot + jpeg.contentHashCode()
    }
    // Cache exact verified frames for this session only. A changed title invalidates the entry.
    private val originals = object : LruCache<Frame, Face>(16 * 1024 * 1024) {
        override fun sizeOf(key: Frame, value: Face) =
            key.jpeg.size + value.bitmap.byteCount + (if (value.overlay) value.background?.byteCount ?: 0 else 0)
    }
    // Revisited pages often repeat the exact same JPEG, even in a different slot.
    private class Raster(val raw: Bitmap, val scaled: Bitmap)
    private val rasters = object : LruCache<Frame, Raster>(6 * 1024 * 1024) {
        override fun sizeOf(key: Frame, value: Raster) = key.jpeg.size + value.raw.byteCount + value.scaled.byteCount
    }
    private val previews = ByteArray(model.keys * 64)
    private val samplePixels = IntArray(model.pixels * model.pixels)
    val faces = List(model.keys) { mutableStateOf<Face?>(null) }
    val changes = Channel<Unit>(Channel.CONFLATED)
    private val changed = LongArray(model.keys)
    @Volatile var revision = SystemClock.elapsedRealtimeNanos()
        private set
    var brightness by mutableFloatStateOf(1f)
    val events = Channel<Int>(64)
    private var held = 0

    // An upright 8x8 block average lets the paired Mac check covers without sending a screenshot.
    private fun sample(slot: Int, image: Bitmap) {
        val n = image.width
        val pixels = samplePixels
        image.getPixels(pixels, 0, n, 0, 0, n, n)
        val block = n / 8
        val sums = IntArray(64)
        for (y in 0 until n) for (x in 0 until n) {
            val c = pixels[pixels.lastIndex - y * n - x]
            sums[y / block * 8 + x / block] += Color.red(c) + Color.green(c) + Color.blue(c)
        }
        for (i in sums.indices) previews[slot * 64 + i] = (sums[i] / (3 * block * block)).toByte()
    }

    @Synchronized fun samples(slots: Int): String {
        val bytes = ByteArray(previews.size)
        for (i in frames.indices) if (slots and (1 shl i) != 0) previews.copyInto(bytes, i * 64, i * 64, i * 64 + 64)
        return Base64.encodeToString(bytes, Base64.NO_WRAP)
    }

    @Synchronized fun changedSince(last: Long): Int {
        var mask = 0
        for (i in changed.indices) {
            if (changed[i] <= last) continue
            val face = faces[i].value
            // An early playback glyph may arrive before its album cover.
            if (face == null || face.overlay && face.background == null) mask = mask or (1 shl i)
        }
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

    private fun decode(region: DeckImages.Region, jpeg: ByteArray): Bitmap? {
        val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(jpeg, 0, jpeg.size, bounds)
        if (bounds.outMimeType != "image/jpeg" || bounds.outWidth != region.width || bounds.outHeight != region.height) return null
        return BitmapFactory.decodeByteArray(jpeg, 0, jpeg.size)
    }

    fun draw(region: DeckImages.Region, jpeg: ByteArray) = drawBatch(listOf(region to jpeg))

    private class Rendered(val slot: Int, val jpeg: ByteArray, val raw: Bitmap, val tile: Bitmap, val face: Face?)

    // A single worker decodes the newest frame per key. The Neo strip's partial writes stay ordered.
    fun drawBatch(batch: List<Pair<DeckImages.Region, ByteArray>>) {
        val keys = arrayOfNulls<Rendered>(model.keys)
        val seen = BooleanArray(model.keys)
        var bar: Bitmap? = null
        for ((region, jpeg) in batch.asReversed()) {
            val i = region.index
            if (i >= model.keys || seen[i]) continue
            seen[i] = true
            if (frames[i].contentEquals(jpeg)) continue
            val cached = originals.get(Frame(i, jpeg))
            val id = Frame(-1, jpeg)
            val raster = rasters.get(id)
            val raw = raster?.raw ?: decode(region, jpeg) ?: continue
            if (cached != null && (!cached.overlay || cached.background != null)) {
                keys[i] = Rendered(i, jpeg, raw, raw, cached)
                continue
            }
            val prior = faces[i].value
            val meter = prior?.monitor?.render(raw)
            val face = if (meter != null) prior.copy(bitmap = meter) else cached
            val tile = when {
                meter != null -> raw
                raster != null -> raster.scaled
                else -> scaler.scale(raw).also { rasters.put(id, Raster(raw, it)) }
            }
            keys[i] = Rendered(i, jpeg, raw, tile, face)
        }
        for ((region, jpeg) in batch) {
            if (region.index != model.keys) continue
            val image = decode(region, jpeg) ?: continue
            if (region.width == 248 && region.height == 58) bar = image
            else {
                val next = (bar ?: tiles.last().value)?.copy(Bitmap.Config.ARGB_8888, true) ?: createBitmap(248, 58)
                Canvas(next).drawBitmap(image, (248 - region.x - region.width).toFloat(),
                    (58 - region.y - region.height).toFloat(), null)
                bar = next
            }
        }
        if (bar == null && keys.all { it == null }) return
        synchronized(this) {
            val now = SystemClock.elapsedRealtimeNanos()
            var needsArtwork = false
            Snapshot.withMutableSnapshot {
                if (bar != null) tiles.last().value = bar
                for (key in keys) {
                    if (key == null) continue
                    val i = key.slot
                    frames[i] = key.jpeg
                    nativeFrames[i] = key.raw
                    changed[i] = now
                    revision = now
                    tiles[i].value = key.tile
                    faces[i].value = key.face
                    if (key.face == null || key.face.overlay && key.face.background == null) {
                        sample(i, key.raw)
                        needsArtwork = true
                    }
                }
            }
            if (needsArtwork) changes.trySend(Unit)
        }
    }

    private fun decodeArtwork(encoded: String, meter: Boolean, cover: Boolean = false): Bitmap? {
        if (encoded.length > 350000) return null
        val bytes = try { Base64.decode(encoded, Base64.DEFAULT) } catch (_: IllegalArgumentException) { return null }
        val size = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, size)
        if (cover) {
            if (size.outMimeType != "image/jpeg" || size.outWidth !in 144..1024 || size.outHeight != size.outWidth) return null
            return BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
        }
        if (size.outMimeType != "image/png") return null
        if (meter) {
            if (size.outWidth != model.pixels * 5 || size.outHeight != model.pixels / 4 * 21) return null
        } else if (size.outWidth !in 97..512 || size.outHeight != size.outWidth) return null
        return BitmapFactory.decodeByteArray(bytes, 0, bytes.size)
    }

    fun applyArtwork(message: KeyArtwork) {
        if (message.keys.size > model.keys || message.revision > revision) return
        val ready = mutableListOf<Pair<Int, Face>>()
        for (key in message.keys) {
            val i = key.slot
            if (i !in faces.indices || (key.title?.length ?: 0) > 256) continue
            if (key.appIcon && (key.meter || key.queue || key.overlay)) continue
            if (key.meter && (key.overlay || key.title !in listOf("CPU", "RAM"))) continue
            if ((key.alternate != null || key.background != null) && !key.overlay) continue
            if (key.queue && (key.meter || key.overlay || key.title != null)) continue
            val raw = synchronized(this) {
                if (changed[i] > message.revision || (faces[i].value != null && key.background == null)) null else nativeFrames[i]
            } ?: continue
            val art = decodeArtwork(key.image, key.meter) ?: continue
            val monitor = if (key.meter) MonitorKey(model.pixels, art) else null
            val cover = key.background?.let { decodeArtwork(it, false, cover = true) }
                ?.takeIf { matchesBlocks(raw, it, true) }
            val bitmap = if (monitor != null) {
                monitor.render(raw) ?: continue
            } else if (key.appIcon) {
                if (!matchesApp(raw, art, key)) continue
                art
            } else if (key.queue) {
                if (!matchesBlocks(raw, art, false)) continue
                art
            } else if (cover != null && key.alternate != null && matchesBlocks(raw, cover, true, centerOnly = true)) {
                // During playback Spotify can show only the album, without a play or pause symbol.
                cover
            } else {
                // An imported transparent logo may sit on a custom key color.
                val first = art.takeIf {
                    matchesKey(raw, it, key) || (!key.overlay && it.hasAlpha() &&
                        matchesKey(raw, it, key.copy(overlay = true, appIcon = true)))
                }
                val other = key.alternate?.let { decodeArtwork(it, false) }?.takeIf { matchesKey(raw, it, key) }
                // Bright album art can match both masks. Keep the live image if ambiguous.
                if (first != null && other != null) continue
                first ?: other ?: continue
            }
            // Many profile images and first-pass album covers are exactly 144 px.
            // Filter them once per verified frame, never on the Compose draw path.
            val background = if (cover?.width == 144) artworkScaler.scale(cover) else cover
            val foreground = when {
                bitmap === cover -> checkNotNull(background)
                bitmap.width == 144 && !key.overlay -> artworkScaler.scale(bitmap)
                else -> bitmap
            }
            ready += i to Face(foreground, key.title, key.fontSize, key.alignment, key.color,
                key.overlay && bitmap !== cover, monitor, background, cover?.width ?: 0, key.appIcon)
        }
        if (ready.isEmpty()) return
        synchronized(this) {
            Snapshot.withMutableSnapshot {
                for ((i, face) in ready) {
                    val prior = faces[i].value
                    if (changed[i] > message.revision || (prior != null && prior.coverPixels >= face.coverPixels)) continue
                    faces[i].value = face
                    if (face.monitor == null) frames[i]?.let { originals.put(Frame(i, it), face) }
                }
            }
        }
    }
}

internal fun setupInstructions(serial: String, address: String) =
    "Open Stream Deck on your computer.\nChoose Add Network Device → MacDeck " +
        serial.takeLast(4) + " → Pair Device.\nIf it’s missing, select Add Manually and enter " + address

// Only advertise while the authenticated MacDeck session is visible and unlocked.
// CORA has no pairing step, so accept sockets only from that session's computer.
internal class NetworkDeck(context: Context, private val protocol: NetworkDeckProtocol) : Closeable {
    private val wifi = context.applicationContext.getSystemService(WifiManager::class.java)
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    private val sockets = mutableSetOf<Closeable>()
    private companion object { val registration = Mutex() }
    var display by mutableStateOf<DeckDisplay?>(null)
        private set
    var status by mutableStateOf("")
        private set
    var setup by mutableStateOf<String?>(null)
        private set

    fun applyArtwork(message: KeyArtwork) {
        val panel = display ?: return
        scope.launch(Dispatchers.Default) { panel.applyArtwork(message) }
    }

    // Android can retain the previous layout's listening port briefly after close().
    private suspend fun bind(address: InetSocketAddress): ServerSocket {
        var retries = 10
        while (true) {
            val server = ServerSocket()
            try {
                server.reuseAddress = true
                server.bind(address, 4)
                return server
            } catch (error: IOException) {
                server.close()
                if (error !is BindException || retries-- == 0) throw error
                delay(100)
            }
        }
    }

    fun start(host: String, onReady: () -> Unit) {
        scope.launch {
            try {
                val peer = InetAddress.getByName(host)
                val local = DatagramSocket().use {
                    it.connect(peer, NetworkDeckProtocol.PORT)
                    it.localAddress
                }
                if (local.isAnyLocalAddress || local.isLoopbackAddress) throw IOException()
                val servers = listOf(NetworkDeckProtocol.PORT, NetworkDeckProtocol.CHILD_PORT).map { port ->
                    bind(InetSocketAddress(local, port)).also { if (!track(it)) return@launch }
                }
                servers.forEachIndexed { index, server -> launch { listen(server, peer, index == 1) } }
                launch(Dispatchers.Main) { onReady() }
                launch { advertise(local) }
                delay(5000)
                status = setupInstructions(protocol.serial, local.hostAddress ?: return@launch)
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
        setup = "Add by IP in Stream Deck · $address"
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
                setup = "Add Network Device → $name · $address"
                awaitCancellation()
            }
        } catch (error: Exception) {
            if (scope.isActive) setup = "Add Manually in Stream Deck · $address"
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
        // Keep ACKs and key presses independent of JPEG scaling. Bound the queue and
        // collect a page burst until a quiet frame or the 48 ms deadline.
        val queue = Channel<Pair<DeckImages.Region, ByteArray>>(protocol.model.keys * 2)
        val painter = if (panel == null) null else launch(Dispatchers.Default) {
            for (first in queue) {
                val batch = arrayListOf(first)
                for (tick in 1..4) {
                    delay(12)
                    val before = batch.size
                    while (batch.size < protocol.model.keys * 2) batch.add(queue.tryReceive().getOrNull() ?: break)
                    if (batch.size == before || batch.size >= protocol.model.keys) break
                }
                panel.drawBatch(batch)
                if (display !== panel && panel.tiles.any { it.value != null }) {
                    synchronized(this@NetworkDeck) { if (isActive && scope.isActive) display = panel }
                }
            }
        }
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
                var completed: Pair<DeckImages.Region, ByteArray>? = null
                images.accept(data) { region, bytes -> completed = region to bytes }
                completed?.let { queue.send(it) }
            }
        } finally {
            painter?.cancel()
            queue.cancel()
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
