package tech.intrador.tailterm.vnc

import javax.crypto.Cipher
import javax.crypto.spec.SecretKeySpec

/** VNC Authentication (RFC 6143 §7.2.2) over the platform DES provider. */
internal object VncAuth {
    private const val KEY_LENGTH = 8
    private const val CHALLENGE_LENGTH = 16

    /**
     * Derives the DES key from the first eight Latin-1 characters of [password], with each
     * byte's bits reversed as VNC Authentication requires; shorter passwords are NUL-padded.
     */
    fun keyFromPassword(password: CharArray): ByteArray {
        val key = ByteArray(KEY_LENGTH)
        val count = minOf(password.size, KEY_LENGTH)
        for (i in 0 until count) {
            key[i] = reverseBits((password[i].code and 0xff).toByte())
        }
        return key
    }

    /** Encrypts the 16-byte [challenge] with [key] using DES/ECB/NoPadding. */
    fun encryptChallenge(challenge: ByteArray, key: ByteArray): ByteArray {
        require(challenge.size == CHALLENGE_LENGTH) { "VNC challenge must be 16 bytes" }
        require(key.size == KEY_LENGTH) { "VNC key must be 8 bytes" }
        val cipher = Cipher.getInstance("DES/ECB/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "DES"))
        return cipher.doFinal(challenge)
    }

    private fun reverseBits(byte: Byte): Byte {
        var value = byte.toInt() and 0xff
        var reversed = 0
        repeat(8) {
            reversed = (reversed shl 1) or (value and 1)
            value = value ushr 1
        }
        return reversed.toByte()
    }
}
