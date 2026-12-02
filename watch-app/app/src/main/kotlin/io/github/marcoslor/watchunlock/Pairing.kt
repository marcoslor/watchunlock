package io.github.marcoslor.watchunlock

import java.math.BigInteger
import java.security.KeyFactory
import java.security.KeyPairGenerator
import java.security.MessageDigest
import java.security.SecureRandom
import java.security.interfaces.ECPublicKey
import java.security.spec.ECFieldFp
import java.security.spec.ECGenParameterSpec
import java.security.spec.ECParameterSpec
import java.security.spec.ECPoint
import java.security.spec.ECPublicKeySpec
import java.security.spec.EllipticCurve
import javax.crypto.KeyAgreement
import javax.crypto.Mac
import javax.crypto.spec.SecretKeySpec

/**
 * Pairing crypto (watch side, pure JVM). Mirrors `WatchPairingCrypto` in
 * `WatchProtocol.swift`; see there for the message flow. The ephemeral key is
 * a software key that lives only for one pairing attempt; the derived channel
 * keys are imported into Android Keystore by [SessionKey].
 */
object PairingCrypto {
    private val P256: ECParameterSpec by lazy {
        val p = BigInteger("FFFFFFFF00000001000000000000000000000000FFFFFFFFFFFFFFFFFFFFFFFF", 16)
        val a = BigInteger("FFFFFFFF00000001000000000000000000000000FFFFFFFFFFFFFFFFFFFFFFFC", 16)
        val b = BigInteger("5AC635D8AA3A93E7B3EBBD55769886BC651D06B0CC53B0F63BCE3C3E27D2604B", 16)
        val gx = BigInteger("6B17D1F2E12C4247F8BCE6E563A440F277037D812DEB33A0F4A13945D898C296", 16)
        val gy = BigInteger("4FE342E2FE1A7F9B8EE7EB4A7C0F9E162BCE33576B315ECECBB6406837BF51F5", 16)
        val n = BigInteger("FFFFFFFF00000000FFFFFFFFFFFFFFFFBCE6FAADA7179E84F3B9CAC2FC632551", 16)
        ECParameterSpec(EllipticCurve(ECFieldFp(p), a, b), ECPoint(gx, gy), n, 1)
    }

    fun sha256(vararg parts: ByteArray): ByteArray {
        val md = MessageDigest.getInstance("SHA-256")
        parts.forEach(md::update)
        return md.digest()
    }

    fun commit(watchPub: ByteArray, nonceW: ByteArray) = sha256("WU-commit".toByteArray(), watchPub, nonceW)

    fun transcript(macPub: ByteArray, watchPub: ByteArray, nonceM: ByteArray, nonceW: ByteArray) =
        macPub + watchPub + nonceM + nonceW

    fun code(transcript: ByteArray): String {
        val h = sha256("WU-code".toByteArray(), transcript)
        val v = ((h[0].toLong() and 0xFF) shl 24) or ((h[1].toLong() and 0xFF) shl 16) or
            ((h[2].toLong() and 0xFF) shl 8) or (h[3].toLong() and 0xFF)
        return "%06d".format(v % 1_000_000)
    }

    fun hmacSha256(key: ByteArray, data: ByteArray): ByteArray =
        Mac.getInstance("HmacSHA256").apply { init(SecretKeySpec(key, "HmacSHA256")) }.doFinal(data)

    /** RFC 5869 HKDF-SHA256. */
    fun hkdf(ikm: ByteArray, salt: ByteArray, info: ByteArray, len: Int): ByteArray {
        val prk = hmacSha256(salt, ikm)
        var t = ByteArray(0)
        val out = java.io.ByteArrayOutputStream()
        var i = 1
        while (out.size() < len) {
            t = hmacSha256(prk, t + info + byteArrayOf(i.toByte()))
            out.write(t); i++
        }
        return out.toByteArray().copyOf(len)
    }

    /** K_mac: PAIR_FINISH confirmation only. */
    fun sessionKey(z: ByteArray, macPub: ByteArray, watchPub: ByteArray, nonceM: ByteArray, nonceW: ByteArray) =
        hkdf(z, nonceM + nonceW, "WU-session-v1".toByteArray() + macPub + watchPub, 32)

    /** K_m2w: AES-256-GCM for Mac → watch requests (protocol v4). */
    fun m2wKey(z: ByteArray, macPub: ByteArray, watchPub: ByteArray, nonceM: ByteArray, nonceW: ByteArray) =
        hkdf(z, nonceM + nonceW, "WU-m2w-v4".toByteArray() + macPub + watchPub, 32)

    /** K_w2m: AES-256-GCM for watch → Mac replies (protocol v4). */
    fun w2mKey(z: ByteArray, macPub: ByteArray, watchPub: ByteArray, nonceM: ByteArray, nonceW: ByteArray) =
        hkdf(z, nonceM + nonceW, "WU-w2m-v4".toByteArray() + macPub + watchPub, 32)

    fun pointToKey(point: ByteArray): ECPublicKey {
        require(point.size == 65 && point[0] == 0x04.toByte()) { "expected 65-byte 04||X||Y" }
        val spec = ECPublicKeySpec(ECPoint(BigInteger(1, point.copyOfRange(1, 33)), BigInteger(1, point.copyOfRange(33, 65))), P256)
        return KeyFactory.getInstance("EC").generatePublic(spec) as ECPublicKey
    }

    fun keyToPoint(k: ECPublicKey): ByteArray {
        fun pad(b: ByteArray) = if (b.size >= 32) b.copyOfRange(b.size - 32, b.size) else ByteArray(32 - b.size) + b
        return byteArrayOf(0x04) + pad(k.w.affineX.toByteArray()) + pad(k.w.affineY.toByteArray())
    }
}

/**
 * One pairing attempt on the watch. Created on PAIR_HELLO while the pairing
 * window is open; [onKey] handles PAIR_KEY and yields the code to show.
 */
class PairingSession(val macName: String, private val rng: SecureRandom = SecureRandom()) {
    private val kp = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1"), rng) }.generateKeyPair()
    val watchPub: ByteArray = PairingCrypto.keyToPoint(kp.public as ECPublicKey)
    val nonceW: ByteArray = ByteArray(16).also(rng::nextBytes)
    val commitment: ByteArray = PairingCrypto.commit(watchPub, nonceW)

    var code: String? = null; private set
    /** K_mac, for the PAIR_FINISH confirmation only. */
    var sessionKey: ByteArray? = null; private set
    /** K_m2w, for decrypting every authenticated request. */
    var m2wKey: ByteArray? = null; private set
    /** K_w2m, for sealing every authenticated reply. */
    var w2mKey: ByteArray? = null; private set

    /** Handles PAIR_KEY (macPub(65) || Nm(16)). Returns the reveal payload watchPub || Nw. */
    fun onKey(payload: ByteArray): ByteArray {
        require(payload.size == 81) { "PAIR_KEY payload must be 81 bytes" }
        check(code == null) { "PAIR_KEY already received" }
        val macPub = payload.copyOfRange(0, 65)
        val nonceM = payload.copyOfRange(65, 81)
        val ka = KeyAgreement.getInstance("ECDH")
        ka.init(kp.private)
        ka.doPhase(PairingCrypto.pointToKey(macPub), true)
        val z = ka.generateSecret()
        code = PairingCrypto.code(PairingCrypto.transcript(macPub, watchPub, nonceM, nonceW))
        sessionKey = PairingCrypto.sessionKey(z, macPub, watchPub, nonceM, nonceW)
        m2wKey = PairingCrypto.m2wKey(z, macPub, watchPub, nonceM, nonceW)
        w2mKey = PairingCrypto.w2mKey(z, macPub, watchPub, nonceM, nonceW)
        z.fill(0)
        return watchPub + nonceW
    }
}
