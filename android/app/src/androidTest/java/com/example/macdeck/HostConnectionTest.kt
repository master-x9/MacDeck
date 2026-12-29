package com.example.macdeck

import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assume.assumeNotNull
import org.junit.Test
import org.junit.runner.RunWith
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit

@RunWith(AndroidJUnit4::class)
class HostConnectionTest {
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
            check((read() as GridLayout).gridRows == 4)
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
