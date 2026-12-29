package com.example.macdeck

import android.os.Build
import android.os.SystemClock
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assume.assumeTrue
import org.junit.Test
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.NetworkInterface
import java.util.UUID
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

class DiscoveryTest {
    // Pass discoveryId to check a real desktop. Otherwise answer our own broadcast on the emulator.
    @Test fun discoverComputerWithoutAnAddress() {
        val desktop = InstrumentationRegistry.getArguments().getString("discoveryId")
        assumeTrue(desktop != null || Build.VERSION.SDK_INT >= 29)
        val id = desktop ?: UUID.randomUUID().toString()
        val app = InstrumentationRegistry.getInstrumentation()
        val results = LinkedBlockingQueue<DiscoveredMac>()
        val start = SystemClock.elapsedRealtime()
        val discovery = DiscoveryManager(app.targetContext, {}, { if (it.hostId == id) results.offer(it) }, {}, {})
        val responder = if (desktop == null) DatagramSocket(62233) else null
        try {
            app.runOnMainSync { discovery.startDiscovery() }
            responder?.let { socket ->
                socket.soTimeout = 6000
                fun reply(name: String): DatagramPacket {
                    val packet = DatagramPacket(ByteArray(193), 193)
                    socket.receive(packet)
                    check(NetworkInterface.getByInetAddress(packet.address) != null)
                    val query = String(packet.data, 0, packet.length).trimEnd()
                    check(packet.length == 192 && query.startsWith("MACDECK/2? "))
                    val token = UUID.fromString(query.substringAfter(' '))
                    val data = "MACDECK/2! $token $id $name".toByteArray()
                    return DatagramPacket(data, data.size, packet.socketAddress)
                }
                // The first scan may send before cancellation. Reply to both scans in a known order.
                val stale = reply("Previous scan")
                app.runOnMainSync {
                    discovery.stopDiscovery()
                    discovery.startDiscovery()
                }
                socket.send(stale)
                socket.send(reply("Studio Mac"))
            }
            val host = checkNotNull(results.poll(10, TimeUnit.SECONDS)) { "No matching discovery response" }
            check(!host.isManual && host.port == 62233 && localComputer(host.host) != null)
            if (responder != null) check(host.name == "Studio Mac")
            android.util.Log.i("MacDeckCheck", "Host found after " + (SystemClock.elapsedRealtime() - start) + " ms")
        } finally {
            responder?.close()
            app.runOnMainSync { discovery.stopDiscovery() }
        }
    }
}
