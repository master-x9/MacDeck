package com.example.macdeck

import org.junit.Assert.*
import org.junit.Test
import java.io.DataInputStream
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.ByteOrder

class NetworkDeckProtocolTest {
    @Test fun bothClientsUseTheSameDockButKeepSeparateModels() {
        val suffix = neo.serial.drop(2)
        val tablet = NetworkDeckProtocol(DeckModel.NEO, "tablet", suffix)
        val sharedMk2 = NetworkDeckProtocol(DeckModel.MK2, "tablet", suffix)
        assertEquals(neo.discovery, tablet.discovery)
        assertEquals(neo.keypad, tablet.keypad)
        assertEquals(mk2.keypad, sharedMk2.keypad)
        assertEquals(tablet.serial, sharedMk2.serial)
        assertNotEquals(tablet.keypad, sharedMk2.keypad)
        assertEquals(neo.serial, NetworkDeckProtocol(DeckModel.NEO, "sample", "invalid").serial)
    }

    private val neo = NetworkDeckProtocol(DeckModel.NEO, "sample")
    private val mk2 = NetworkDeckProtocol(DeckModel.MK2, "sample")

    @Test fun discoveryMatchesTheReportedDockAndConnectedKeypad() {
        for (dock in listOf(neo, mk2)) {
            val neoMode = dock === neo
            fun query(code: Int) = dock.reply(DockFrame(byteArrayOf(3, code.toByte()), id = 44), false)!!
            val firmware = query(0x83).data.decodeToString(8, 16)
            assertEquals("1.01.016", firmware)
            assertEquals(mapOf("dt" to "215", "vid" to "4057", "pid" to if (neoMode) "154" else "128",
                "sn" to dock.serial, "fw" to firmware), dock.discovery)
            assertEquals(dock.serial, query(0x84).data.decodeToString(4, 16))
            val caps = query(0x1c)
            assertEquals(44, caps.id)
            assertEquals(0x100, caps.flags)
            assertEquals(1024, caps.data.size)
            assertArrayEquals(if (neoMode) byteArrayOf(2, 4, 8, 96, 0, 96, 0)
                else byteArrayOf(3, 5, 15, 72, 0, 72, 0), caps.data.copyOfRange(5, 12))
            val data = ByteBuffer.wrap(caps.data).order(ByteOrder.LITTLE_ENDIAN)
            assertEquals(0x0fd9, data.getShort(26).toInt())
            assertEquals(if (neoMode) 0x9a else 0x80, data.getShort(28).toInt())
            val product = if (neoMode) "Stream Deck Neo" else "Stream Deck MK.2"
            assertEquals(product, caps.data.decodeToString(62, 62 + product.length))
            for (code in listOf(0x0b, 0xa1)) {
                val frame = DockFrame(byteArrayOf(code.toByte()), 0x8000, 2, 11)
                val id = ByteBuffer.wrap(dock.reply(frame, true)!!.data).order(ByteOrder.LITTLE_ENDIAN)
                assertEquals(0x0fd9, id.getShort(2).toInt())
                assertEquals(if (neoMode) 154 else 128, id.getShort(4).toInt())
            }
            assertEquals(5344, data.getShort(126).toInt())
            val serial = dock.reply(DockFrame(byteArrayOf(6, 0), 0xc000, 2, 99), true)!!
            assertEquals(0x8100, serial.flags)
            assertEquals(99, serial.id)
            assertEquals(dock.keypad, serial.data.decodeToString(2, 14))
            assertEquals(dock.keypad, caps.data.decodeToString(94, 106))
        }
        assertEquals(neo.serial, mk2.serial)
        assertNotEquals(neo.keypad, mk2.keypad)
        assertNotEquals(neo.serial, NetworkDeckProtocol(DeckModel.NEO, "second").serial)
        assertEquals(mk2.keypad, NetworkDeckProtocol(DeckModel.MK2, "sample").keypad)
    }

    @Test fun byteStreamUsesLittleEndianFramesWithBoundedPayloads() {
        val frame = DockFrame(byteArrayOf(2, 7), 0xc000, 0, 0x12345678)
        val encoded = frame.encode()
        assertArrayEquals(byteArrayOf(0x43, -109, -118, 0x41, 0, -64, 0, 0, 0x78, 0x56, 0x34, 0x12, 2, 0, 0, 0, 2, 7), encoded)
        val stream = DataInputStream((encoded + DockFrame.heartbeat(256).encode()).inputStream())
        val first = DockFrame.read(stream)
        assertArrayEquals(encoded, first.encode())
        val ack = neo.reply(first, true)!!
        assertEquals(0x8200, ack.flags)
        assertEquals(frame.id, ack.id)
        assertArrayEquals(ByteArray(4), ack.data)
        assertNull(neo.reply(ack, true))
        val next = DockFrame.read(stream)
        assertEquals(0, next.id)
        assertArrayEquals(byteArrayOf(1, 10, 2, 0, 1, 0), next.data.take(6).toByteArray())
        for (invalid in listOf(encoded.copyOf(17), encoded.clone().apply { this[0] = 0 },
            encoded.clone().apply { this[15] = -1 }, encoded.clone().apply { this[14] = 3 })) {
            assertThrows(IOException::class.java) { DockFrame.read(DataInputStream(invalid.inputStream())) }
        }
    }

    @Test fun fullButtonStateIncludesBothNeoSensorsAndLastMk2Key() {
        val pressed = neo.input(1 or (1 shl 8) or (1 shl 9)).data
        assertEquals(512, pressed.size)
        assertArrayEquals(byteArrayOf(1, 0, 10, 0, 1, 0, 0, 0, 0, 0, 0, 0, 1, 1), pressed.copyOf(14))
        val last = mk2.input(1 shl 14).data
        assertEquals(15, last[2].toInt())
        assertEquals(1, last[18].toInt())
        assertTrue(mk2.input(0).data.drop(4).all { it.toInt() == 0 })
    }

    @Test fun interleavedImagesDoNotMixAndBrokenSequencesNeverCommit() {
        val images = DeckImages(DeckModel.NEO)
        val complete = mutableListOf<Pair<DeckImages.Region, List<Byte>>>()
        fun push(vararg b: Int) = images.accept(b.map { it.toByte() }.toByteArray()) { area, bytes ->
            complete.add(area to bytes.toList())
        }
        push(2, 7, 0, 0, 2, 0, 0, 0, 1, 2)
        push(2, 7, 7, 1, 1, 0, 0, 0, 4, 0)
        push(2, 7, 0, 1, 1, 0, 1, 0, 3)
        assertEquals(listOf(7, 0), complete.map { it.first.index })
        assertEquals(listOf<Byte>(1, 2, 3), complete.last().second)
        push(2, 7, 1, 0, 1, 0, 0, 0, 2)
        push(2, 7, 1, 1, 1, 0, 2, 0, 3)
        push(2, 7, 1, 1, 1, 0, 1, 0, 4)
        push(2, 7, 8, 1, 1, 0, 0, 0, 3)
        push(2, 7, 0, 1, 65, 0, 0, 0, 3)
        push(2, 12, 244, 0, 0, 0, 30, 0, 6, 0, 1, 0, 0, 1, 0, 0, 2)
        assertEquals(2, complete.size)
        push(2, 11, 0, 1, 1, 0, 0, 0, 9)
        assertEquals(DeckImages.Region(8, 248, 58), complete.last().first)
        push(2, 12, 12, 0, 2, 0, 30, 0, 6, 0, 1, 0, 0, 1, 0, 0, 2)
        assertEquals(DeckImages.Region(8, 30, 6, 12, 2), complete.last().first)
    }
}
