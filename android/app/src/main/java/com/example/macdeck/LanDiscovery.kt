package com.example.macdeck

import android.net.ConnectivityManager
import android.net.NetworkCapabilities
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import java.io.IOException
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.Inet4Address
import java.net.InetAddress
import java.net.SocketTimeoutException
import java.util.UUID
import java.util.concurrent.TimeUnit

/** Local broadcast fallback for Wi-Fi networks that filter Bonjour. */
internal object LanDiscovery {
    const val PORT = 62233
    const val SIZE = 192

    fun request(token: UUID) = "MACDECK/2? $token".padEnd(SIZE).toByteArray()

    fun parse(packet: DatagramPacket, token: UUID): DiscoveredMac? {
        if (packet.port != PORT || packet.length !in 1..SIZE) return null
        val address = packet.address?.hostAddress?.let(::localComputer) ?: return null
        val fields = String(packet.data, packet.offset, packet.length, Charsets.UTF_8).split(' ', limit = 4)
        if (fields.size != 4 || fields[0] != "MACDECK/2!" || fields[1] != token.toString()) return null
        val id = fields[2]
        if (id.length != 36 || runCatching { UUID.fromString(id) }.isFailure) return null
        val name = fields[3].trim()
        if (name.isEmpty() || name.any { it.isISOControl() || it == '\uFFFD' }) return null
        // Use only the source address. The WebSocket still has to prove the pairing.
        return address.copy(name = name, hostId = id, serviceName = "lan:$id")
    }

    suspend fun search(connectivity: ConnectivityManager, found: (DiscoveredMac) -> Unit) {
        var interval = 500L
        while (currentCoroutineContext().isActive) {
            try {
                probe(connectivity, found)
            } catch (_: IOException) {
                // Wi-Fi may have changed while the socket was open. Recheck on the next probe.
            } catch (_: SecurityException) {
                return
            }
            delay(interval)
            interval = minOf(interval * 2, 5000L)
        }
    }

    private suspend fun probe(connectivity: ConnectivityManager, found: (DiscoveredMac) -> Unit) {
        val network = connectivity.activeNetwork ?: return
        val caps = connectivity.getNetworkCapabilities(network) ?: return
        if (!caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) &&
            !caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET)) return
        val local = connectivity.getLinkProperties(network)?.linkAddresses?.firstOrNull {
            it.address is Inet4Address && (it.address.isSiteLocalAddress || it.address.isLinkLocalAddress)
        } ?: return
        DatagramSocket(0, local.address).use { socket ->
            network.bindSocket(socket)
            socket.broadcast = true
            val token = UUID.randomUUID()
            val query = request(token)
            socket.send(DatagramPacket(query, query.size, InetAddress.getByName("255.255.255.255"), PORT))
            val buffer = ByteArray(SIZE + 1)
            val deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(750)
            while (currentCoroutineContext().isActive) {
                val left = TimeUnit.NANOSECONDS.toMillis(deadline - System.nanoTime())
                if (left <= 0) break
                socket.soTimeout = left.toInt()
                val packet = DatagramPacket(buffer, buffer.size)
                try { socket.receive(packet) } catch (_: SocketTimeoutException) { break }
                parse(packet, token)?.let(found)
            }
        }
    }
}
