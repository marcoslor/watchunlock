package io.github.marcoslor.watchunlock

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import java.math.BigInteger
import java.security.KeyFactory
import java.security.KeyPair
import java.security.KeyPairGenerator
import java.security.KeyStore
import java.security.Signature
import java.security.interfaces.ECPublicKey
import java.security.spec.ECFieldFp
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECParameterSpec
import java.security.spec.ECPoint
import java.security.spec.ECPublicKeySpec
import java.security.spec.EllipticCurve
import javax.crypto.KeyAgreement

/**
 * P-256 keys in the Android Keystore, one pair per role and per
 * "unlocked-device-required" variant.
 *
 *   key-1            : login key, PURPOSE_SIGN (ECDSA), no unlock requirement
 *   key-2            : wrap key, PURPOSE_AGREE_KEY (ECDH), no unlock requirement
 *   key-1-unlocked   : same as key-1 but setUnlockedDeviceRequired(true)
 *   key-2-unlocked   : same as key-2 but setUnlockedDeviceRequired(true)
 */
object Keys {
    const val KEYSTORE = "AndroidKeyStore"

    const val KEY1 = "watch-key-1"
    const val KEY2 = "watch-key-2"
    const val KEY1_UNLOCKED = "watch-key-1-unlocked"
    const val KEY2_UNLOCKED = "watch-key-2-unlocked"
    const val KEY1_NONE = "watch-key-1-none" // DIGEST_NONE for raw-digest (NONEwithECDSA)
    const val KEY1_NONE_UNLOCKED = "watch-key-1-none-unlocked"

    /** P-256 (secp256r1) domain parameters, for decoding a raw peer point. */
    private val P256: ECParameterSpec by lazy {
        val p = BigInteger("FFFFFFFF00000001000000000000000000000000FFFFFFFFFFFFFFFFFFFFFFFF", 16)
        val a = BigInteger("FFFFFFFF00000001000000000000000000000000FFFFFFFFFFFFFFFFFFFFFFFC", 16)
        val b = BigInteger("5AC635D8AA3A93E7B3EBBD55769886BC651D06B0CC53B0F63BCE3C3E27D2604B", 16)
        val gx = BigInteger("6B17D1F2E12C4247F8BCE6E563A440F277037D812DEB33A0F4A13945D898C296", 16)
        val gy = BigInteger("4FE342E2FE1A7F9B8EE7EB4A7C0F9E162BCE33576B315ECECBB6406837BF51F5", 16)
        val n = BigInteger("FFFFFFFF00000000FFFFFFFFFFFFFFFFBCE6FAADA7179E84F3B9CAC2FC632551", 16)
        ECParameterSpec(EllipticCurve(ECFieldFp(p), a, b), ECPoint(gx, gy), n, 1)
    }

    /** The keys the protocol uses: both require an unlocked device (R5). */
    const val SIGN_ALIAS = KEY1_NONE_UNLOCKED
    const val AGREE_ALIAS = KEY2_UNLOCKED

    val signAliases = listOf(KEY1, KEY1_UNLOCKED)
    val agreeAliases = listOf(KEY2, KEY2_UNLOCKED)

    fun ensureGenerated() {
        generateIfAbsent(KEY1, KeyProperties.PURPOSE_SIGN, unlockedRequired = false)
        generateIfAbsent(KEY1_UNLOCKED, KeyProperties.PURPOSE_SIGN, unlockedRequired = true)
        generateIfAbsent(KEY1_NONE, KeyProperties.PURPOSE_SIGN, unlockedRequired = false,
            digests = arrayOf(KeyProperties.DIGEST_NONE))
        generateIfAbsent(KEY1_NONE_UNLOCKED, KeyProperties.PURPOSE_SIGN, unlockedRequired = true,
            digests = arrayOf(KeyProperties.DIGEST_NONE))
        generateIfAbsent(KEY2, KeyProperties.PURPOSE_AGREE_KEY, unlockedRequired = false)
        generateIfAbsent(KEY2_UNLOCKED, KeyProperties.PURPOSE_AGREE_KEY, unlockedRequired = true)
    }

    private fun generateIfAbsent(alias: String, purposes: Int, unlockedRequired: Boolean, digests: Array<String>? = null) {
        val ks = KeyStore.getInstance(KEYSTORE).apply { load(null) }
        if (ks.containsAlias(alias)) return
        val builder = KeyGenParameterSpec.Builder(alias, purposes)
            .setAlgorithmParameterSpec(ECGenParameterSpec("secp256r1"))
        if (purposes == KeyProperties.PURPOSE_SIGN) {
            if (digests != null) builder.setDigests(*digests)
            else builder.setDigests(
                KeyProperties.DIGEST_SHA256,
                KeyProperties.DIGEST_SHA384,
                KeyProperties.DIGEST_SHA512,
            )
        }
        if (unlockedRequired) builder.setUnlockedDeviceRequired(true)
        val kpg = KeyPairGenerator.getInstance(KeyProperties.KEY_ALGORITHM_EC, KEYSTORE)
        kpg.initialize(builder.build())
        kpg.generateKeyPair()
    }

    fun privateKey(alias: String): java.security.PrivateKey {
        val ks = KeyStore.getInstance(KEYSTORE).apply { load(null) }
        return ks.getKey(alias, null) as java.security.PrivateKey
    }

    /** X9.63 uncompressed point (04 || X || Y), 65 bytes. */
    fun publicKey(alias: String): ByteArray {
        val ks = KeyStore.getInstance(KEYSTORE).apply { load(null) }
        val cert = ks.getCertificate(alias) ?: throw IllegalStateException("no cert for $alias")
        return (cert.publicKey as ECPublicKey).encodedPointUncompressed()
    }

    /** Signs a 32-byte digest directly (ECDSA, no hashing). Returns DER(r,s). */
    fun signDigest(alias: String, digest: ByteArray): ByteArray {
        val sig = Signature.getInstance("NONEwithECDSA")
        sig.initSign(privateKey(alias))
        sig.update(digest)
        return sig.sign()
    }

    /** Signs a message with SHA-256 (ECDSA-SHA256). Returns DER(r,s). */
    fun signMessageSha256(alias: String, message: ByteArray): ByteArray {
        val sig = Signature.getInstance("SHA256withECDSA")
        sig.initSign(privateKey(alias))
        sig.update(message)
        return sig.sign()
    }

    /** Raw ECDH shared secret (32 bytes) for the given 65-byte peer point. */
    fun ecdh(alias: String, peerPoint65: ByteArray): ByteArray {
        val ka = KeyAgreement.getInstance("ECDH")
        ka.init(privateKey(alias))
        ka.doPhase(ecPublicKeyFromPoint(peerPoint65), true)
        return ka.generateSecret()
    }

    /** Decodes a raw 65-byte uncompressed point into an ECPublicKey. */
    fun ecPublicKeyFromPoint(point: ByteArray): ECPublicKey {
        require(point.size == 65 && point[0] == 0x04.toByte()) { "expected 65-byte 04||X||Y" }
        val x = BigInteger(1, point.copyOfRange(1, 33))
        val y = BigInteger(1, point.copyOfRange(33, 65))
        val spec = ECPublicKeySpec(ECPoint(x, y), P256)
        return KeyFactory.getInstance("EC").generatePublic(spec) as ECPublicKey
    }

    private fun ECPublicKey.encodedPointUncompressed(): ByteArray {
        val w = this.w
        val x = w.affineX.toByteArray().padStart(32)
        val y = w.affineY.toByteArray().padStart(32)
        return byteArrayOf(0x04) + x + y
    }

    private fun ByteArray.padStart(len: Int): ByteArray {
        if (size >= len) return copyOfRange(size - len, size)
        return ByteArray(len - size) + this
    }
}
