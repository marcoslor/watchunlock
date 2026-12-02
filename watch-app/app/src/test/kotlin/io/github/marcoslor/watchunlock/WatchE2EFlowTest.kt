package io.github.marcoslor.watchunlock

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.security.KeyPairGenerator
import java.security.spec.ECGenParameterSpec

/**
 * Simulated end-to-end functional tests for the watch side, walking through
 * real user journeys from first-open permissions and pairing through unlock,
 * gates, pause, replace, and timeout.
 */
class WatchE2EFlowTest {
    private class WatchHarness {
        var nearbyGranted = false
        var hasScreenLock = false
        var pairedMac: String? = null
        var paused = false
        var onBody: Boolean? = false
        var keyguardLocked = true
        var bedtime = false
        var theater = false
        var batterySaver = false

        var m2wKey: ByteArray? = null
        var w2mKey: ByteArray? = null
        val counterStorage = MemoryCounterStorage()
        var pairingState = PairingMachine.State.IDLE
        var windowState: ApprovalWindowMachine.State = ApprovalWindowMachine.State.Closed
        var hapticCount = 0

        fun status(): WatchStatus.Display = WatchStatus.resolve(
            WatchStatus.Input(
                nearbyPermissionGranted = nearbyGranted,
                hasScreenLock = hasScreenLock,
                pairedMacName = pairedMac,
                paused = paused,
                onBody = onBody,
                keyguardLocked = keyguardLocked,
                bedtimeMode = bedtime,
                theaterMode = theater,
                batterySaver = batterySaver,
            ),
        )

        fun isAdvertising(pairingWindowOpen: Boolean, macConnected: Boolean): Boolean {
            if (!nearbyGranted || macConnected) return false
            if (pairingWindowOpen) return true
            if (pairedMac == null || !hasScreenLock || paused) return false
            if (onBody == false || keyguardLocked || bedtime || theater || batterySaver) return false
            return true
        }

        fun gateDecision(): ApprovalWindowMachine.GatesDecision {
            val reasons = mutableListOf<String>()
            if (!hasScreenLock) reasons += "no-screen-lock"
            if (paused) reasons += "paused"
            if (onBody == false) reasons += "off-body"
            if (keyguardLocked) reasons += "keyguard-locked"
            if (bedtime) reasons += "bedtime"
            if (theater) reasons += "theater"
            if (batterySaver) reasons += "battery-saver"
            return ApprovalWindowMachine.GatesDecision(reasons.isEmpty(), reasons)
        }

        fun handleAuthenticated(frameBytes: ByteArray, nowMs: Long): ByteArray {
            val opener = m2wKey?.let { SecretKeyAesGcm(it) }
            val sealer = w2mKey?.let { SecretKeyAesGcm(it) }
            val decoded = Framing.decode(frameBytes)
                ?: return Framing.legacyEncode(Framing.TYPE_ERROR, "bad-frame".toByteArray())
            val auth = RequestAuth(opener, counterStorage, now = { nowMs })
            auth.check(decoded)?.let { reason ->
                return if (sealer != null) {
                    val sc = counterStorage.loadSend() + 1
                    counterStorage.saveSend(sc)
                    Framing.encode(Framing.TYPE_ERROR, reason.toByteArray(), sc, nowMs, ByteArray(12) { 1 }, decoded.counter, sealer)
                } else {
                    Framing.legacyEncode(Framing.TYPE_ERROR, reason.toByteArray(), nonce = decoded.nonce)
                }
            }

            fun reply(type: Int, payload: ByteArray): ByteArray {
                val sc = counterStorage.loadSend() + 1
                counterStorage.saveSend(sc)
                return Framing.encode(type, payload, sc, nowMs, ByteArray(12) { 2 }, decoded.counter, sealer!!)
            }

            if (decoded.type == Framing.TYPE_PING) return reply(Framing.TYPE_PING, ByteArray(0))

            val decision = gateDecision()
            return when (decoded.type) {
                Framing.TYPE_APPROVE -> {
                    val rssi = decoded.plaintext?.getOrNull(0)?.toInt() ?: -127
                    val res = if (!decision.allowed) {
                        ApprovalWindowMachine.step(windowState, ApprovalWindowMachine.Event.ApproveRefused(decision.reasons))
                    } else if (rssi < WatchUnlockService.RSSI_MIN) {
                        ApprovalWindowMachine.step(windowState, ApprovalWindowMachine.Event.ApproveRefused(listOf("rssi($rssi<${WatchUnlockService.RSSI_MIN})")))
                    } else {
                        ApprovalWindowMachine.step(windowState, ApprovalWindowMachine.Event.ApproveAllowed(nowMs))
                    }
                    windowState = res.state
                    val refused = res.actions.filterIsInstance<ApprovalWindowMachine.Action.ReplyRefused>().firstOrNull()
                    if (refused != null) return reply(Framing.TYPE_ERROR, refused.reason.toByteArray())
                    if (res.actions.contains(ApprovalWindowMachine.Action.PlayUnlockHaptic)) hapticCount += 1
                    reply(Framing.TYPE_APPROVE, byteArrayOf(1))
                }
                Framing.TYPE_SIGN, Framing.TYPE_ECDH -> {
                    val res = ApprovalWindowMachine.step(windowState, ApprovalWindowMachine.Event.SignOrEcdh(nowMs, decision))
                    windowState = res.state
                    val refused = res.actions.filterIsInstance<ApprovalWindowMachine.Action.ReplyRefused>().firstOrNull()
                    if (refused != null) return reply(Framing.TYPE_ERROR, refused.reason.toByteArray())
                    reply(decoded.type, byteArrayOf(0, 0xAA.toByte()))
                }
                else -> reply(Framing.TYPE_ERROR, "unknown-type:${decoded.type}".toByteArray())
            }
        }
    }

    private fun decodeReply(raw: ByteArray, w2m: ByteArray, reqCounter: Long): Pair<Int, ByteArray> {
        val f = Framing.decode(raw)!!
        val plain = SecretKeyAesGcm(w2m).open(
            f.iv,
            f.ciphertext,
            Framing.aad(raw.copyOfRange(0, 20), reqCounter),
        )
        return f.type to plain
    }

    @Test fun fullUserJourneyOnboardingPairUnlockPauseGatesAndReplace() {
        val watch = WatchHarness()
        val now = 1_794_800_000_000L

        // 1. Fresh install: permissions missing -> screen lock missing -> unpaired.
        assertTrue(watch.status().needsNearbyPermission)
        assertFalse(watch.isAdvertising(pairingWindowOpen = false, macConnected = false))

        watch.nearbyGranted = true
        assertTrue(watch.status().needsScreenLock)

        watch.hasScreenLock = true
        assertEquals("Not paired with a Mac", watch.status().text)
        assertFalse(watch.isAdvertising(pairingWindowOpen = false, macConnected = false))

        // 2. User taps Pair a Mac: advertising turns on, pairing succeeds with code match.
        assertTrue(watch.isAdvertising(pairingWindowOpen = true, macConnected = false))
        val session = PairingSession("MacBook Air")
        val h = PairingMachine.step(watch.pairingState, PairingMachine.Event.PairHello(windowOpen = true))
        watch.pairingState = h.state
        assertTrue(h.actions.contains(PairingMachine.Action.AnswerCommit))

        val macKp = KeyPairGenerator.getInstance("EC").apply { initialize(ECGenParameterSpec("secp256r1")) }.generateKeyPair()
        val macPub = PairingCrypto.keyToPoint(macKp.public as java.security.interfaces.ECPublicKey)
        val nm = ByteArray(16) { 0x12 }
        val k = PairingMachine.step(watch.pairingState, PairingMachine.Event.PairKey(windowOpen = true, alreadyPaired = false))
        watch.pairingState = k.state
        assertEquals(listOf(PairingMachine.Action.AnswerReveal(askReplaceFirst = false)), k.actions)

        val reveal = session.onKey(macPub + nm)
        val watchPub = reveal.copyOfRange(0, 65)
        val nw = reveal.copyOfRange(65, 81)
        assertArrayEquals(session.commitment, PairingCrypto.commit(watchPub, nw))
        val macCode = PairingCrypto.code(PairingCrypto.transcript(macPub, watchPub, nm, nw))
        assertEquals(session.code, macCode)

        val confirm = PairingMachine.step(watch.pairingState, PairingMachine.Event.Confirm)
        watch.pairingState = confirm.state
        assertTrue(confirm.actions.contains(PairingMachine.Action.StoreSessionKeys))
        watch.m2wKey = session.m2wKey
        watch.w2mKey = session.w2mKey
        watch.pairedMac = "MacBook Air"
        watch.counterStorage.reset()

        val finish = PairingMachine.step(watch.pairingState, PairingMachine.Event.PairFinishPoll)
        assertEquals(listOf(PairingMachine.Action.AnswerFinish(1, macWithKMac = true)), finish.actions)

        // 3. Watch off wrist / locked -> status tells user why, advertising stays off.
        assertEquals("Put your watch on", watch.status().text)
        assertFalse(watch.isAdvertising(pairingWindowOpen = false, macConnected = false))

        watch.onBody = true
        assertEquals("Unlock your watch first", watch.status().text)

        watch.keyguardLocked = false
        assertEquals("Ready to unlock MacBook Air", watch.status().text)
        assertTrue(watch.isAdvertising(pairingWindowOpen = false, macConnected = false))

        // 4. Hand-typed PIN without prior APPROVE is refused (UNLOCK-6).
        val unapprovedSign = Framing.encode(
            Framing.TYPE_SIGN,
            byteArrayOf(0) + ByteArray(32),
            counter = 1,
            timestampMs = now,
            iv = ByteArray(12) { 3 },
            requestCounter = 1,
            sealer = SecretKeyAesGcm(watch.m2wKey!!),
        )
        val (errType, errPlain) = decodeReply(watch.handleAuthenticated(unapprovedSign, now), watch.w2mKey!!, 1)
        assertEquals(Framing.TYPE_ERROR, errType)
        assertEquals("gate:not-approved", String(errPlain))

        // 5. Real touch unlock: APPROVE -> haptic once -> SIGN + ECDH inside 15 s.
        val approve = Framing.encode(
            Framing.TYPE_APPROVE,
            byteArrayOf((-52).toByte()) + "MacBook Air".toByteArray(),
            counter = 2,
            timestampMs = now,
            iv = ByteArray(12) { 4 },
            requestCounter = 2,
            sealer = SecretKeyAesGcm(watch.m2wKey!!),
        )
        val (appType, appPlain) = decodeReply(watch.handleAuthenticated(approve, now), watch.w2mKey!!, 2)
        assertEquals(Framing.TYPE_APPROVE, appType)
        assertEquals(1, appPlain[0].toInt())
        assertEquals(1, watch.hapticCount)

        val sign = Framing.encode(
            Framing.TYPE_SIGN,
            byteArrayOf(0) + ByteArray(32),
            counter = 3,
            timestampMs = now + 500,
            iv = ByteArray(12) { 5 },
            requestCounter = 3,
            sealer = SecretKeyAesGcm(watch.m2wKey!!),
        )
        val (signType, _) = decodeReply(watch.handleAuthenticated(sign, now + 500), watch.w2mKey!!, 3)
        assertEquals(Framing.TYPE_SIGN, signType)

        // 6. Link drop closes window immediately (WATCH-3).
        watch.windowState = ApprovalWindowMachine.step(watch.windowState, ApprovalWindowMachine.Event.LinkDropped).state
        val lateEcdh = Framing.encode(
            Framing.TYPE_ECDH,
            byteArrayOf(0) + ByteArray(65) { 4 },
            counter = 4,
            timestampMs = now + 1000,
            iv = ByteArray(12) { 6 },
            requestCounter = 4,
            sealer = SecretKeyAesGcm(watch.m2wKey!!),
        )
        val (lateType, latePlain) = decodeReply(watch.handleAuthenticated(lateEcdh, now + 1000), watch.w2mKey!!, 4)
        assertEquals(Framing.TYPE_ERROR, lateType)
        assertEquals("gate:not-approved", String(latePlain))

        // 7. Pause stops advertising and refuses APPROVE with gate:paused (WATCH-2).
        watch.paused = true
        watch.windowState = ApprovalWindowMachine.step(watch.windowState, ApprovalWindowMachine.Event.PauseOn).state
        assertEquals("Paused", watch.status().text)
        assertFalse(watch.isAdvertising(pairingWindowOpen = false, macConnected = false))
        val pausedApprove = Framing.encode(
            Framing.TYPE_APPROVE,
            byteArrayOf((-50).toByte()) + "MacBook Air".toByteArray(),
            counter = 5,
            timestampMs = now + 2000,
            iv = ByteArray(12) { 7 },
            requestCounter = 5,
            sealer = SecretKeyAesGcm(watch.m2wKey!!),
        )
        val (pausedType, pausedPlain) = decodeReply(watch.handleAuthenticated(pausedApprove, now + 2000), watch.w2mKey!!, 5)
        assertEquals(Framing.TYPE_ERROR, pausedType)
        assertEquals("gate:paused", String(pausedPlain))

        // 8. Resume + Replace {old Mac}? flow (PAIR-7).
        watch.paused = false
        assertEquals("Ready to unlock MacBook Air", watch.status().text)
        val h2 = PairingMachine.step(PairingMachine.State.IDLE, PairingMachine.Event.PairHello(windowOpen = true))
        val k2 = PairingMachine.step(h2.state, PairingMachine.Event.PairKey(windowOpen = true, alreadyPaired = true))
        assertEquals(listOf(PairingMachine.Action.AnswerReveal(askReplaceFirst = true)), k2.actions)
    }
}
