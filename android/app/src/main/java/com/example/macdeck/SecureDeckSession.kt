package com.example.macdeck

import java.nio.ByteBuffer
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.spec.ECGenParameterSpec
import java.security.spec.X509EncodedKeySpec
import javax.crypto.KeyAgreement
import javax.crypto.Cipher
import javax.crypto.Mac
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

// Commit before receiving the computer key. Only the comparison digits are shown to the user.
internal class PairingExchange {
    private val key = KeyPairGenerator.getInstance("EC").apply {
        initialize(ECGenParameterSpec("secp256r1"))
    }.generateKeyPair()
    val publicKey: ByteArray = key.public.encoded
    val commitment: ByteArray = MessageDigest.getInstance("SHA-256").digest(publicKey)

    fun finish(remote: ByteArray, clientNonce: ByteArray, hostNonce: ByteArray): Pair<String, String> {
        require(remote.size == 91)
        val computer = KeyFactory.getInstance("EC").generatePublic(X509EncodedKeySpec(remote))
        val shared = KeyAgreement.getInstance("ECDH").run {
            init(key.private)
            doPhase(computer, true)
            generateSecret()
        }
        val material = Mac.getInstance("HmacSHA256").run {
            init(SecretKeySpec(shared, "HmacSHA256"))
            doFinal("MacDeck/2/compare".encodeToByteArray() + clientNonce + hostNonce + publicKey + remote)
        }
        val number = ByteBuffer.wrap(material).getInt(28).toUInt() % 1_000_000u
        val secret = material.take(16).joinToString("") { (it.toInt() and 255).toString(16).padStart(2, '0') }
        return secret to number.toString().padStart(6, '0')
    }
}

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
