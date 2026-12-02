package io.github.marcoslor.watchunlock

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Test
import java.math.BigInteger
import java.security.KeyFactory
import java.security.spec.ECPrivateKeySpec
import javax.crypto.KeyAgreement

/**
 * Cross-checks the watch's pairing crypto against vectors produced by the
 * Mac's Swift implementation (WatchPairingCrypto). Frame vectors live in
 * [ProtocolV4Test]. Generator: docs/research/spike-results.md.
 */
class ProtocolTest {
    private fun unhex(s: String) = ByteArray(s.length / 2) { s.substring(2 * it, 2 * it + 2).toInt(16).toByte() }

    private val watchPriv = "519b423d715f8b581f4fa8ee59f4771a5b44c8130b4e3eacca54a56dda72b464"
    private val macPub = unhex("0460fed4ba255a9d31c961eb74c6356d68c049b8923b61fa6ce669622e60f29fb67903fe1008b8bc99a41ae9e95628bc64f2f1b20c2d7e9f5177a3c294d4462299")
    private val watchPub = unhex("041ccbe91c075fc7f4f033bfa248db8fccd3565de94bbfb12f3c59ff46c271bf83ce4014c68811f9a21a1fdb2c0e6113e06db7ca93b7404e78dc7ccd5ca89a4ca9")
    private val nm = unhex("11111111111111111111111111111111")
    private val nw = unhex("22222222222222222222222222222222")
    private val z = unhex("874cc88baf56772eba61b4ccb240ed93d96f2345b346d0e7f9d58a3a555535d0")
    private val commit = unhex("4695c247d0e2d1153a5094a023122501ba1c45fd9285021ae91c70c65c1e13c7")
    private val code = "931394"
    private val sessionKey = unhex("3c1e6c11f21e93d128e5bb303c24f57cb547ef5c6294d2a1e94020d2a095f6e5")
    // The same two key bytes are hard-coded in Tests/ProtocolCheck/main.swift.
    private val m2wKey = unhex("c4c49167ec00a6111752198f339d45c0f4b49d1840aadf7a4923012401b46c7b")
    private val w2mKey = unhex("b047236f6b8b434d880ad9085c3ce30660b212aed31d16f523e444f29a79d732")

    @Test fun pairingVectorsStillMatchSwift() {
        assertArrayEquals(commit, PairingCrypto.commit(watchPub, nw))
        assertEquals(code, PairingCrypto.code(PairingCrypto.transcript(macPub, watchPub, nm, nw)))
        assertArrayEquals(sessionKey, PairingCrypto.sessionKey(z, macPub, watchPub, nm, nw))
        // The watch's ECDH (software key) gives the same Z as CryptoKit.
        val spec = ECPrivateKeySpec(BigInteger(watchPriv, 16), PairingCrypto.pointToKey(watchPub).params)
        val priv = KeyFactory.getInstance("EC").generatePrivate(spec)
        val ka = KeyAgreement.getInstance("ECDH").apply { init(priv); doPhase(PairingCrypto.pointToKey(macPub), true) }
        assertArrayEquals(z, ka.generateSecret())
    }

    @Test fun directionalChannelKeyDerivationMatchesSwift() {
        assertArrayEquals(m2wKey, PairingCrypto.m2wKey(z, macPub, watchPub, nm, nw))
        assertArrayEquals(w2mKey, PairingCrypto.w2mKey(z, macPub, watchPub, nm, nw))
    }

    @Test fun pairingSessionRoundTrip() {
        val s = PairingSession("Test Mac")
        assertArrayEquals(PairingCrypto.commit(s.watchPub, s.nonceW), s.commitment)
        val reveal = s.onKey(macPub + nm)
        assertArrayEquals(s.watchPub + s.nonceW, reveal)
        assertEquals(6, s.code!!.length)
        assertEquals(32, s.sessionKey!!.size)
        assertEquals(32, s.m2wKey!!.size)
        assertEquals(32, s.w2mKey!!.size)
    }
}
