package io.github.marcoslor.watchunlock

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.fail
import org.junit.Test

/**
 * Protocol v4 cross-language vectors and request-authentication properties.
 * Every hard-coded key and frame byte here is also in
 * `smartcard-poc/Tests/ProtocolCheck/main.swift`; both sides must agree.
 */
class ProtocolV4Test {
    private fun unhex(s: String) = ByteArray(s.length / 2) { s.substring(2 * it, 2 * it + 2).toInt(16).toByte() }

    // Fixed Z, Nm, Nw, macPub, watchPub (the v3 pairing vectors).
    private val z = unhex("874cc88baf56772eba61b4ccb240ed93d96f2345b346d0e7f9d58a3a555535d0")
    private val macPub = unhex("0460fed4ba255a9d31c961eb74c6356d68c049b8923b61fa6ce669622e60f29fb67903fe1008b8bc99a41ae9e95628bc64f2f1b20c2d7e9f5177a3c294d4462299")
    private val watchPub = unhex("041ccbe91c075fc7f4f033bfa248db8fccd3565de94bbfb12f3c59ff46c271bf83ce4014c68811f9a21a1fdb2c0e6113e06db7ca93b7404e78dc7ccd5ca89a4ca9")
    private val nm = unhex("11111111111111111111111111111111")
    private val nw = unhex("22222222222222222222222222222222")

    private val m2w = unhex("c4c49167ec00a6111752198f339d45c0f4b49d1840aadf7a4923012401b46c7b")
    private val w2m = unhex("b047236f6b8b434d880ad9085c3ce30660b212aed31d16f523e444f29a79d732")
    private val wrongKey = ByteArray(32) { 9 }

    private val ts = 1_794_800_000_123L
    private val replyTs = 1_794_800_000_456L
    private val ivReq = unhex("000102030405060708090a0b")
    private val ivRsp = unhex("0c0d0e0f1011121314151617")
    private val reqPayload = byteArrayOf(0) + ByteArray(32) { 0xAB.toByte() }
    private val replyPayload = byteArrayOf(0) + ByteArray(32) { 0xCD.toByte() }

    private val requestFrame = unhex(
        "575504020000000000000001000001a1e26a9c7b000102030405060708090a0b00000031" +
        "17bbe9331d8b74c663c9d741fbd2348c2de0384ca6e2b928e51888173f636da6b7f3b65" +
        "73826e8988bba0e190b921dbb14"
    )
    private val replyFrame = unhex(
        "575504020000000000000007000001a1e26a9dc80c0d0e0f101112131415161700000031" +
        "ea23f594814f84508b217a7e3b5fb7fde8993fe480753a12c310229b26e10ef98bc03187" +
        "acf8d1bb8b67c99e2afe9eca39"
    )

    private fun opener(key: ByteArray = m2w): AesGcmOpener = SecretKeyAesGcm(key)
    private fun sealer(key: ByteArray = w2m): AesGcmSealer = SecretKeyAesGcm(key)
    private fun auth(
        storage: CounterStorage = MemoryCounterStorage(),
        key: ByteArray = m2w,
        now: () -> Long = { ts + 1_000 },
    ) = RequestAuth(opener(key), storage, now)

    /** A request sealed under K_m2w; requestCounter defaults to the frame's own counter. */
    private fun encodeRequest(
        type: Int, counter: Long, timestampMs: Long = ts, iv: ByteArray = ivReq,
        payload: ByteArray = reqPayload, requestCounter: Long = counter, key: ByteArray = m2w,
    ) = Framing.encode(type, payload, counter, timestampMs, iv, requestCounter, sealer(key))

    /** A reply sealed under K_w2m, bound to the request's counter. */
    private fun encodeReply(
        type: Int, counter: Long, timestampMs: Long = replyTs, iv: ByteArray = ivRsp,
        payload: ByteArray = replyPayload, requestCounter: Long = 1, key: ByteArray = w2m,
    ) = Framing.encode(type, payload, counter, timestampMs, iv, requestCounter, sealer(key))

    private fun setLength(frame: ByteArray, value: Long) {
        for (i in 0 until 4) frame[32 + i] = ((value ushr (8 * (3 - i))) and 0xFF).toByte()
    }

    // ---- fixed vectors shared with Swift ------------------------------------

    @Test fun directionalKeysMatchSwiftBytes() {
        assertArrayEquals(m2w, PairingCrypto.m2wKey(z, macPub, watchPub, nm, nw))
        assertArrayEquals(w2m, PairingCrypto.w2mKey(z, macPub, watchPub, nm, nw))
    }

    @Test fun fixedIvRequestMatchesSwiftByteForByte() {
        assertArrayEquals(requestFrame, encodeRequest(Framing.TYPE_SIGN, 1))
    }

    @Test fun fixedIvReplyMatchesSwiftByteForByte() {
        assertArrayEquals(replyFrame, encodeReply(Framing.TYPE_SIGN, 7))
    }

    // ---- authentication -----------------------------------------------------

    @Test fun validRequestDecrypts() {
        val f = Framing.decode(requestFrame)!!
        assertNull(auth().check(f))
        assertArrayEquals(reqPayload, f.plaintext)
    }

    @Test fun replySealedWithW2mFailsRequestAuth() {
        // Reflection: the watch's own reply must not decrypt as a request.
        assertEquals("auth:decrypt", auth().check(Framing.decode(replyFrame)!!))
    }

    @Test fun reflectedReplyWithEqualCountersFailsOnlyBecauseOfDirectionalKeys() {
        // A reply to request 1 that carries its own counter 1 has the same
        // header bytes and AAD a request would, so only the key separates them.
        val reflected = Framing.decode(encodeReply(Framing.TYPE_SIGN, 1, requestCounter = 1))!!
        assertEquals("auth:decrypt", auth().check(reflected))
        // Control: under one shared key (v3) the same frame was accepted as a request.
        val again = Framing.decode(encodeReply(Framing.TYPE_SIGN, 1, requestCounter = 1))!!
        assertNull(auth(key = w2m).check(again))
    }

    @Test fun wrongKeyFailsRequestAuth() {
        assertEquals("auth:decrypt", auth(key = wrongKey).check(Framing.decode(requestFrame)!!))
    }

    @Test fun notPairedFailsRequestAuth() {
        val a = RequestAuth(null, MemoryCounterStorage(), now = { ts })
        assertEquals("auth:not-paired", a.check(Framing.decode(requestFrame)!!))
    }

    @Test fun replayedRequestIsRefused() {
        val storage = MemoryCounterStorage()
        assertNull(auth(storage).check(Framing.decode(requestFrame)!!))
        assertEquals("auth:replay", auth(storage).check(Framing.decode(requestFrame)!!))
    }

    @Test fun recordedRequestStaysRefusedAfterRestart() {
        val storage = MemoryCounterStorage()
        assertNull(auth(storage).check(Framing.decode(requestFrame)!!))
        assertEquals("auth:replay", auth(storage).check(Framing.decode(requestFrame)!!))
    }

    @Test fun outOfOrderCounterIsRefused() {
        val storage = MemoryCounterStorage()
        val five = encodeRequest(Framing.TYPE_PING, 5, payload = ByteArray(0))
        val four = encodeRequest(Framing.TYPE_PING, 4, payload = ByteArray(0))
        assertNull(auth(storage).check(Framing.decode(five)!!))
        assertEquals("auth:replay", auth(storage).check(Framing.decode(four)!!))
    }

    @Test fun topBitCounterIsReplay() {
        val frame = encodeRequest(Framing.TYPE_PING, Long.MIN_VALUE, payload = ByteArray(0))
        assertEquals("auth:replay", auth().check(Framing.decode(frame)!!))
    }

    @Test fun requestBoundToAnotherCounterIsRefused() {
        // The AAD names counter 7 while the header claims 8: not a valid request.
        val frame = encodeRequest(Framing.TYPE_PING, 8, payload = ByteArray(0), requestCounter = 7)
        assertEquals("auth:decrypt", auth().check(Framing.decode(frame)!!))
    }

    @Test fun versionThreeRequestIsRefused() {
        val v3 = requestFrame.copyOf().also { it[2] = 3 }
        assertEquals("auth:version", auth().check(Framing.decode(v3)!!))
    }

    @Test fun legacyFrameIsRefusedAsWrongVersion() {
        val v2 = Framing.legacyEncode(Framing.TYPE_SIGN, reqPayload, timestampMs = ts)
        assertEquals("auth:version", auth().check(Framing.decode(v2)!!))
    }

    @Test fun timestampsAtFiveSecondsAreAcceptedAndBeyondAreRefused() {
        assertNull(auth(now = { ts + 5_000 }).check(Framing.decode(requestFrame)!!))
        assertNull(auth(now = { ts - 5_000 }).check(Framing.decode(requestFrame)!!))
        assertEquals("auth:stale", auth(now = { ts + 5_001 }).check(Framing.decode(requestFrame)!!))
        assertEquals("auth:future", auth(now = { ts - 5_001 }).check(Framing.decode(requestFrame)!!))
    }

    private class FailingSaveStorage : CounterStorage {
        override fun loadSend() = 0L
        override fun saveSend(value: Long) = Unit
        override fun loadReceived() = 0L
        override fun saveReceived(value: Long) = throw IllegalStateException("counter commit failed")
    }

    @Test fun counterSaveFailureReturnsInternalCounterAndLeavesNoPlaintext() {
        val f = Framing.decode(requestFrame)!!
        assertEquals("internal:counter", auth(FailingSaveStorage()).check(f))
        assertNull(f.plaintext)
    }

    @Test fun newPairingInvalidatesOldFramesAndResetsCounters() {
        val oldFrame = encodeRequest(Framing.TYPE_PING, 1, payload = ByteArray(0), key = ByteArray(32) { 7 })
        assertEquals("auth:decrypt", auth().check(Framing.decode(oldFrame)!!))
        val storage = MemoryCounterStorage()
        storage.saveSend(42)
        storage.saveReceived(42)
        storage.reset()
        assertEquals(0L, storage.loadSend())
        assertEquals(0L, storage.loadReceived())
    }

    // ---- strict parsing: refuse, never throw --------------------------------

    @Test fun flippingEveryByteIsRefusedWithoutThrowing() {
        for (i in requestFrame.indices) {
            val bad = requestFrame.copyOf().also { it[i] = (it[i].toInt() xor 0x01).toByte() }
            val f = try {
                Framing.decode(bad)
            } catch (e: Exception) {
                fail("byte $i threw ${e.javaClass.simpleName}")
                return
            }
            val reason = if (f == null) "bad-frame" else try {
                auth().check(f)
            } catch (e: Exception) {
                fail("byte $i threw ${e.javaClass.simpleName}")
                return
            }
            assertNotNull("byte $i was accepted", reason)
            if (f != null) assertNull("byte $i set plaintext", f.plaintext)
        }
    }

    @Test fun everyPrefixAndOneExtraByteIsRefusedWithoutThrowing() {
        for (n in 0 until requestFrame.size) {
            val prefix = requestFrame.copyOf(n)
            assertNull("prefix $n decoded", try { Framing.decode(prefix) } catch (e: Exception) {
                fail("prefix $n threw ${e.javaClass.simpleName}"); return
            })
        }
        val longer = requestFrame.copyOf(requestFrame.size + 1)
        assertNull("one extra byte decoded", try { Framing.decode(longer) } catch (e: Exception) {
            fail("extra byte threw ${e.javaClass.simpleName}"); return
        })
    }

    @Test fun hostileLengthFieldsAreRefusedWithoutThrowing() {
        for (len in listOf(0xFFFFFFFFL, 0x80000000L, 0x7FFFFFFFL, 15L)) {
            val bad = requestFrame.copyOf().also { setLength(it, len) }
            assertNull("length $len decoded", try { Framing.decode(bad) } catch (e: Exception) {
                fail("length $len threw ${e.javaClass.simpleName}"); return
            })
        }
    }

    @Test fun frameOver512BytesIsRefused() {
        val big = ByteArray(513)
        System.arraycopy(requestFrame, 0, big, 0, requestFrame.size)
        setLength(big, 477) // 36 + 477 = 513, but the frame limit is 512.
        assertNull(try { Framing.decode(big) } catch (e: Exception) {
            fail("513-byte frame threw ${e.javaClass.simpleName}"); return
        })
    }
}
