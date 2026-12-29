package com.example.macdeck

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assume.assumeNotNull
import org.junit.Test
import org.junit.runner.RunWith
import java.io.DataInputStream
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.Socket
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

@RunWith(AndroidJUnit4::class)
class HostConnectionTest {
    @Test fun streamDeckSocketsForBothLayouts() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val address = DatagramSocket().use {
            it.connect(InetAddress.getByName("10.0.2.2"), NetworkDeckProtocol.PORT)
            it.localAddress
        }
        for (model in DeckModel.entries) {
            val protocol = NetworkDeckProtocol(model, "phone", "ABCDEF0123")
            NetworkDeck(context, protocol).use { deck ->
                val ready = LinkedBlockingQueue<Boolean>()
                deck.start(address.hostAddress!!) { ready.add(true) }
                check(ready.poll(10, TimeUnit.SECONDS) == true) { "$model failed to start on $address. ${deck.status}" }
                for (port in listOf(NetworkDeckProtocol.PORT, NetworkDeckProtocol.CHILD_PORT)) {
                    Socket(address, port).use { socket ->
                        socket.soTimeout = 5000
                        val input = DataInputStream(socket.getInputStream())
                        socket.getOutputStream().write(DockFrame(byteArrayOf(3, 0x1c), id = 512).encode())
                        val reply = generateSequence { DockFrame.read(input) }.take(4).first { it.id == 512 }
                        check(reply.data[7].toInt() == model.keys)
                        val pid = if (model == DeckModel.MK2) 128 else 154
                        check((reply.data[28].toInt() and 255) == pid && reply.data[29].toInt() == 0)
                        check(protocol.discovery["pid"] == pid.toString())
                        check(String(reply.data, 94, 12, Charsets.US_ASCII) == protocol.keypad)
                    }
                }
            }
        }
    }

    @Test fun connectAndOpenFolderOnWinDeck() {
        val fixture = InstrumentationRegistry.getArguments().getString("testHost")
        assumeNotNull(fixture)
        val (port, id, hostId, code) = fixture!!.split(",")
        val events = LinkedBlockingQueue<Any>()
        fun read() = events.poll(10, TimeUnit.SECONDS) ?: error("Timed out waiting for WinDeck")
        val address = if (InstrumentationRegistry.getArguments().getString("usb") == "1") "127.0.0.1" else "10.0.2.2"
        fun client(expected: String) = WebSocketManager(id, "Android test", 4, { host -> if (host == hostId) code else null },
            { events.add(it) }, { events.add("challenge") },
            { host, _ -> events.add(host ?: "missing ID") }, { events.add("disconnected") }, expected)
        val stale = client("a different host")
        try {
            stale.connect(address, port.toInt())
            check(read() is PairingPending)
            check(read() == "disconnected")
        } finally {
            stale.disconnect()
        }
        val connection = client(hostId)
        try {
            connection.connect(address, port.toInt())
            check(read() is PairingPending)
            check(read() == hostId)
            check(read() is PairingApproved)
            val layout = read() as GridLayout
            check(layout.gridRows == 4 && layout.dockSuffix == NetworkDeckProtocol(DeckModel.NEO, id).serial.drop(2))
            val (main, folder) = (read() as PageSync).page
            val key = checkNotNull(main.tiles.first())
            check(main.tiles.size == 20 && key.label == "Studio" && !key.iconData.isNullOrEmpty())
            connection.pageVisible(main.id)
            connection.triggerSlot(main.id, 0, key.id)
            check((read() as SwitchToPage).pageID == folder.id)
            connection.triggerSlot(folder.id, 0, checkNotNull(folder.tiles.first()).id)
            check((read() as SwitchToPage).pageID == main.id)
            connection.requestSync()
            check((read() as PageSync).page.first() == main)
            for (rows in listOf(2, 4)) {
                connection.setGrid(rows)
                check((read() as GridLayout).gridRows == rows)
                check((read() as PageSync).page.first().tiles.size == 5 * rows)
            }
        } finally {
            connection.disconnect()
        }
    }
}
