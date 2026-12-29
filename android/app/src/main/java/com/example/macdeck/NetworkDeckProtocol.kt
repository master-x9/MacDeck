package com.example.macdeck

import java.io.ByteArrayOutputStream
import java.io.DataInputStream
import java.io.IOException
import java.nio.ByteBuffer
import java.nio.ByteOrder

internal fun streamDeckColumns(rows: Int) = if (rows == 2) 4 else 5

// Elgato HID reports over CORA. Wire reference: DeckBridge (see assets/DeckBridge-LICENSE.txt).
internal enum class DeckModel(val rows: Int, val pid: Int, val pixels: Int, val product: String) {
    NEO(2, 0x009a, 96, "Stream Deck Neo"),
    MK2(3, 0x0080, 72, "Stream Deck MK.2");

    val keys = rows * streamDeckColumns(rows)
    val inputs = if (rows == 2) 10 else keys
}

private fun ByteArray.u8(at: Int) = this[at].toInt() and 255
private fun ByteArray.u16(at: Int) = u8(at) or (u8(at + 1) shl 8)
private fun ByteArray.put16(at: Int, value: Int) {
    this[at] = value.toByte()
    this[at + 1] = (value ushr 8).toByte()
}
private fun ByteArray.ascii(at: Int, value: String) = value.toByteArray(Charsets.US_ASCII).copyInto(this, at)
private fun packet(size: Int, vararg fields: Int) = ByteArray(size).apply {
    fields.forEachIndexed { i, n -> this[i] = n.toByte() }
}

internal class DockFrame(val data: ByteArray, val flags: Int = 0, val op: Int = 0, val id: Int = 0) {
    fun encode(): ByteArray = ByteBuffer.allocate(16 + data.size).order(ByteOrder.LITTLE_ENDIAN)
        .putInt(MAGIC).putShort(flags.toShort()).put(op.toByte()).put(0)
        .putInt(id).putInt(data.size).put(data).array()

    companion object {
        private const val MAGIC = 0x418a9343
        fun read(input: DataInputStream): DockFrame {
            val header = ByteBuffer.wrap(ByteArray(16).also(input::readFully)).order(ByteOrder.LITTLE_ENDIAN)
            val size = header.getInt(12)
            if (header.int != MAGIC || size !in 0..131072) throw IOException("Invalid dock frame")
            return DockFrame(ByteArray(size).also(input::readFully), header.getShort(4).toInt() and 65535,
                header.get(6).toInt() and 255, header.getInt(8))
        }

        fun heartbeat(seq: Int) = DockFrame(packet(32, 1, 10, 2, 0, 1, seq), id = seq and 255)
    }
}

internal class NetworkDeckProtocol(val model: DeckModel, installId: String, sharedSuffix: String? = null) {
    companion object {
        const val PORT = 5343
        const val CHILD_PORT = PORT + 1
        const val VID = 0x0fd9
        private const val DOCK_VERSION = "1.01.016"
        private const val VERSION = "1.01.000"
    }

    // Recent hosts share a dock across paired clients. Older hosts keep the original per-install identity.
    private val suffix = sharedSuffix?.takeIf { it.matches(Regex("[A-F0-9]{10}")) }
        ?: java.util.UUID.nameUUIDFromBytes(installId.toByteArray()).toString()
            .replace("-", "").take(10).uppercase()
    val serial = "MD" + suffix
    // Keep the original serial across the 15-key model change. Only the product ID changes.
    val keypad = (if (model == DeckModel.NEO) "MN" else "MC") + suffix
    // Stream Deck 8 silently excludes services missing the dock firmware field from discovery.
    val discovery = mapOf("dt" to "215", "vid" to VID.toString(), "pid" to model.pid.toString(),
        "sn" to serial, "fw" to DOCK_VERSION)

    private fun capabilities() = packet(1024, 1, 11, 0, 2, 2, model.rows, streamDeckColumns(model.rows), model.keys).apply {
        put16(8, model.pixels)
        put16(10, model.pixels)
        put16(26, VID)
        put16(28, model.pid)
        ascii(30, "Elgato")
        ascii(62, model.product)
        ascii(94, keypad)
        put16(126, CHILD_PORT)
    }

    private fun feature(code: Int): ByteArray? = when (code) {
        0x1c -> capabilities()
        0x80 -> packet(512, 3, code).apply { put16(12, VID); put16(14, 0xffff) }
        else -> packet(1024, 3, code).apply {
            when (code) {
                0x83, 0x8f -> ascii(8, DOCK_VERSION)
                0x87 -> ascii(8, VERSION)
                0x84 -> { this[3] = serial.length.toByte(); ascii(4, serial) }
                0x05 -> ascii(2, DOCK_VERSION)
                0x06 -> ascii(2, serial)
                0x85 -> {
                    this[4] = 2
                    repeat(5) { this[5 + it] = suffix.substring(it * 2, it * 2 + 2).toInt(16).toByte() }
                }
                else -> return null
            }
        }
    }

    private fun report(code: Int): ByteArray? = when (code) {
        0x08 -> packet(8, code)
        0x05 -> packet(32, code, 12, 0xf4, 0x5f, 0xed, 0xa6).ascii(6, VERSION)
        0x06 -> packet(32, code, keypad.length).ascii(2, keypad)
        0x0b, 0xa1 -> packet(32, code).apply { put16(2, VID); put16(4, model.pid) }
        0x07, 0x11, 0x13 -> packet(32, code, 8).ascii(6, VERSION)
        0x03 -> packet(32, code).ascii(5, keypad)
        0x04, 0xa4 -> packet(32, code).ascii(5, VERSION)
        else -> null
    }

    fun reply(f: DockFrame, child: Boolean): DockFrame? {
        val data = f.data
        if (data.isEmpty() || f.flags and 0x0300 != 0) return null
        val type = data.u8(0)
        if (child && f.flags and 0x8000 != 0 && (type == 8 || type == 0xa1 || type == 0xa4)) {
            return report(type)?.let { DockFrame(it, 0x8100, f.op, f.id) }
        }
        if (type == 3 && data.size >= 2) {
            val code = data.u8(1)
            if (code == 0x1a) return null
            if (!child || code == 0x1c) feature(code)?.let { return DockFrame(it, 0x0100, f.op, f.id) }
        }
        if (child && f.op == 2) return report(type)?.let { DockFrame(it, 0x8100, 0, f.id) }
        // Acknowledge each requested output before decoding. The editor waits for this ACK.
        return if (f.flags and 0x4000 != 0) DockFrame(ByteArray(4), 0x8200, f.op, f.id) else null
    }

    fun input(states: Int) = DockFrame(packet(512, 1, 0, model.inputs, 0).apply {
        repeat(model.inputs) { this[4 + it] = ((states ushr it) and 1).toByte() }
    })
}

internal class DeckImages(private val model: DeckModel) {
    data class Region(val index: Int, val width: Int, val height: Int, val x: Int = 0, val y: Int = 0)
    private class Transfer(val region: Region) {
        val bytes = ByteArrayOutputStream()
        var next = 0
    }
    private val transfers = arrayOfNulls<Transfer>(model.keys + 1)

    fun accept(data: ByteArray, complete: (Region, ByteArray) -> Unit) {
        if (data.size < 8 || data.u8(0) != 2) return
        val command = data.u8(1)
        val partial = command == 0x0c
        val region = when {
            command == 7 && data.u8(2) < model.keys -> Region(data.u8(2), model.pixels, model.pixels)
            model != DeckModel.NEO -> return
            command == 0x0b -> Region(model.keys, 248, 58)
            partial && data.size >= 16 -> {
                val area = Region(model.keys, data.u16(6), data.u16(8), data.u16(2), data.u16(4))
                if (area.width == 0 || area.height == 0 || area.x + area.width > 248 || area.y + area.height > 58) return
                area
            }
            else -> return
        }
        val offset = if (partial) 16 else 8
        val done = data.u8(if (partial) 10 else 3)
        val len = data.u16(if (partial) 13 else 4)
        val seq = data.u16(if (partial) 11 else 6)
        val i = region.index
        val transfer = if (seq == 0) Transfer(region) else transfers[i] ?: return
        transfers[i] = null
        if (done > 1 || len !in 1..data.size - offset || seq != transfer.next || seq >= 256 ||
            transfer.region != region || transfer.bytes.size() + len > 131072) return
        transfer.bytes.write(data, offset, len)
        transfer.next++
        if (done == 1) complete(region, transfer.bytes.toByteArray()) else transfers[i] = transfer
    }
}
