package io.github.marcoslor.watchunlock

import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/** Ciphertext || 16-byte tag, with the IV the encrypting side chose. */
data class SealedAesGcm(val iv: ByteArray, val ciphertext: ByteArray)

/**
 * The reply side of the paired channel (K_w2m): encrypt only. Production uses
 * the Android Keystore key, which picks the IV on encrypt when [seal] is called
 * with a null IV; JVM unit tests use [SecretKeyAesGcm] with a fixed IV.
 */
interface AesGcmSealer {
    fun seal(plaintext: ByteArray, aad: ByteArray, iv: ByteArray? = null): SealedAesGcm
}

/** The request side of the paired channel (K_m2w): decrypt only. */
interface AesGcmOpener {
    fun open(iv: ByteArray, ciphertext: ByteArray, aad: ByteArray): ByteArray
}

/** Test-only key: implements both halves so vectors can exercise either side. */
class SecretKeyAesGcm(private val key: ByteArray) : AesGcmSealer, AesGcmOpener {
    private val rng = SecureRandom()

    override fun seal(plaintext: ByteArray, aad: ByteArray, iv: ByteArray?): SealedAesGcm {
        val chosen = iv ?: ByteArray(Framing.IV_LEN).also(rng::nextBytes)
        require(chosen.size == Framing.IV_LEN)
        val ct = Cipher.getInstance("AES/GCM/NoPadding").apply {
            init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, chosen))
            updateAAD(aad)
        }.doFinal(plaintext)
        return SealedAesGcm(chosen, ct)
    }

    override fun open(iv: ByteArray, ciphertext: ByteArray, aad: ByteArray): ByteArray {
        require(iv.size == Framing.IV_LEN)
        return Cipher.getInstance("AES/GCM/NoPadding").apply {
            init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, iv))
            updateAAD(aad)
        }.doFinal(ciphertext)
    }
}
