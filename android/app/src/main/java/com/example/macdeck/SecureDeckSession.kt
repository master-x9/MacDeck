package com.example.macdeck

import java.nio.ByteBuffer
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

internal class SecureDeckSession(secret: ByteArray, clientNonce: ByteArray, hostNonce: ByteArray) {
    private fun derive(secret: ByteArray, clientNonce: ByteArray, hostNonce: ByteArray, direction: String): SecretKeySpec {
        val hmac = Mac.getInstance("HmacSHA256")
        hmac.init(SecretKeySpec(secret, "HmacSHA256"))
        val context = "MacDeck/2/$direction".encodeToByteArray() + clientNonce + hostNonce
        return SecretKeySpec(hmac.doFinal(context), "AES")
    }

    private val outgoing = derive(secret, clientNonce, hostNonce, "phone")
    private val incoming = derive(secret, clientNonce, hostNonce, "host")
    private var sent = 0L
    private var received = 0L

    fun seal(data: ByteArray) = crypt(Cipher.ENCRYPT_MODE, outgoing, sent, data).also { sent++ }
    fun open(data: ByteArray) = crypt(Cipher.DECRYPT_MODE, incoming, received, data).also { received++ }

    private fun crypt(mode: Int, key: SecretKeySpec, sequence: Long, data: ByteArray): ByteArray {
        val nonce = ByteBuffer.allocate(12).putInt(0).putLong(sequence).array()
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(mode, key, GCMParameterSpec(128, nonce))
        return cipher.doFinal(data)
    }
}
