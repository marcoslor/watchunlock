package io.github.marcoslor.watchunlock

/**
 * Protocol v4 framing for every BLE request/response (PROTOCOL.md, "Frame").
 * Mirrors `smartcard-poc/Sources/Shared/WatchProtocol.swift` exactly.
 *
 *   [0..1]   magic "WU"
 *   [2]      version = 4
 *   [3]      type
 *   [4..11]  sender's 64-bit rolling counter, big-endian
 *   [12..19] timestamp, ms since epoch, big-endian
 *   [20..31] IV, 12 bytes
 *   [32..35] ciphertext length, big-endian, unsigned (payload length + 16)
 *   [36..]   AES-256-GCM(K_dir, IV, payload, AAD = frame[0..20) || requestCounter(8))
 *
 * K_dir is K_m2w in a request and K_w2m in a reply. The three pairing messages
 * keep the unauthenticated v2-style 56-byte layout with an all-zero MAC field:
 * no encryption. PAIR_FINISH's confirmation uses an HMAC with K_mac on it.
 */
object Framing {
    const val MAGIC0 = 0x57
    const val MAGIC1 = 0x55
    const val VERSION = 4
    const val LEGACY_VERSION = 2
    const val HEADER_LEN = 36
    const val LEGACY_HEADER_LEN = 56
    const val IV_LEN = 12
    const val TAG_LEN = 16
    const val MAX_FRAME_LEN = 512

    const val TYPE_PUBLIC_KEYS = 1
    const val TYPE_SIGN = 2
    const val TYPE_ECDH = 3
    const val TYPE_STATUS = 4
    const val TYPE_ERROR = 5
    const val TYPE_APPROVE = 6
    const val TYPE_PING = 7
    const val TYPE_PAIR_HELLO = 8
    const val TYPE_PAIR_KEY = 9
    const val TYPE_PAIR_FINISH = 10

    /** AAD = frame[0..<20] || big-endian requestCounter (8 bytes). */
    fun aad(header20: ByteArray, requestCounter: Long): ByteArray =
        header20 + ByteArray(8) { i -> (requestCounter ushr (8 * (7 - i))).toByte() }

    /** Builds an encrypted v4 frame. The caller persists the counter first.
     *  A null IV lets the production Keystore sealer choose it (it goes in the
     *  frame); tests pass a fixed IV. `sealer` is K_w2m for replies (production)
     *  or K_m2w for test requests. */
    fun encode(
        type: Int,
        payload: ByteArray,
        counter: Long,
        timestampMs: Long,
        iv: ByteArray?,
        requestCounter: Long,
        sealer: AesGcmSealer,
    ): ByteArray {
        require(payload.size + TAG_LEN <= MAX_FRAME_LEN - HEADER_LEN)
        val out = ByteArray(HEADER_LEN + payload.size + TAG_LEN)
        out[0] = MAGIC0.toByte()
        out[1] = MAGIC1.toByte()
        out[2] = VERSION.toByte()
        out[3] = type.toByte()
        writeBe(out, 4, 8, counter)
        writeBe(out, 12, 8, timestampMs)
        val sealed = sealer.seal(payload, aad(out.copyOfRange(0, 20), requestCounter), iv)
        require(sealed.iv.size == IV_LEN)
        require(sealed.ciphertext.size == payload.size + TAG_LEN)
        System.arraycopy(sealed.iv, 0, out, 20, IV_LEN)
        writeBe(out, 32, 4, sealed.ciphertext.size.toLong())
        System.arraycopy(sealed.ciphertext, 0, out, HEADER_LEN, sealed.ciphertext.size)
        return out
    }

    /** The v2-style unencrypted frame kept for the three pairing messages. */
    fun legacyEncode(
        type: Int,
        payload: ByteArray,
        nonce: ByteArray? = null,
        timestampMs: Long = System.currentTimeMillis(),
        mac: ((ByteArray) -> ByteArray)? = null,
    ): ByteArray {
        val out = ByteArray(LEGACY_HEADER_LEN + payload.size)
        out[0] = MAGIC0.toByte()
        out[1] = MAGIC1.toByte()
        out[2] = LEGACY_VERSION.toByte()
        out[3] = type.toByte()
        val n = nonce ?: ByteArray(8).also { SecureRandomHolder.rng.nextBytes(it) }
        System.arraycopy(n, 0, out, 4, 8)
        writeBe(out, 12, 8, timestampMs)
        writeBe(out, 52, 4, payload.size.toLong())
        System.arraycopy(payload, 0, out, LEGACY_HEADER_LEN, payload.size)
        if (mac != null) {
            val m = mac(legacyMacInput(out))
            require(m.size == 32)
            System.arraycopy(m, 0, out, 20, 32)
        }
        return out
    }

    fun legacyMacInput(frame: ByteArray): ByteArray =
        frame.copyOfRange(0, 20) + frame.copyOfRange(52, frame.size)

    /** Parses a frame strictly (PROTOCOL.md, "Frame"/"Sizes"): exact size,
     *  unsigned lengths, at most 512 bytes, never throws. An unknown version
     *  still decodes so the caller can answer `auth:version`. */
    fun decode(frame: ByteArray): Frame? {
        if (frame.size < 4 || frame.size > MAX_FRAME_LEN) return null
        if ((frame[0].toInt() and 0xFF) != MAGIC0 || (frame[1].toInt() and 0xFF) != MAGIC1) return null
        val version = frame[2].toInt() and 0xFF
        if (version == LEGACY_VERSION) {
            if (frame.size < LEGACY_HEADER_LEN) return null
            val len = readBe(frame, 52, 4)          // Long: 0xFFFFFFFF must not become -1
            if (len > MAX_FRAME_LEN - LEGACY_HEADER_LEN) return null
            val total = LEGACY_HEADER_LEN + len.toInt()
            if (frame.size != total) return null
            return Frame(
                version = version,
                type = frame[3].toInt() and 0xFF,
                counter = 0,
                timestampMs = readBe(frame, 12, 8),
                iv = ByteArray(IV_LEN),
                ciphertext = ByteArray(0),
                raw = frame.copyOfRange(0, total),
                plaintext = frame.copyOfRange(LEGACY_HEADER_LEN, total),
                nonce = frame.copyOfRange(4, 12),
                legacyMac = frame.copyOfRange(20, 52),
            )
        }
        if (frame.size < HEADER_LEN) return null
        val len = readBe(frame, 32, 4)
        if (len < TAG_LEN || len > MAX_FRAME_LEN - HEADER_LEN) return null
        val total = HEADER_LEN + len.toInt()
        if (frame.size != total) return null
        return Frame(
            version = version,
            type = frame[3].toInt() and 0xFF,
            counter = readBe(frame, 4, 8),
            timestampMs = readBe(frame, 12, 8),
            iv = frame.copyOfRange(20, 32),
            ciphertext = frame.copyOfRange(HEADER_LEN, total),
            raw = frame.copyOfRange(0, total),
            plaintext = null,
        )
    }

    private object SecureRandomHolder {
        val rng = java.security.SecureRandom()
    }

    private fun writeBe(out: ByteArray, at: Int, n: Int, v: Long) {
        for (i in 0 until n) out[at + i] = ((v ushr (8 * (n - 1 - i))) and 0xFF).toByte()
    }

    private fun readBe(frame: ByteArray, at: Int, n: Int): Long {
        var v = 0L
        for (i in 0 until n) v = (v shl 8) or (frame[at + i].toLong() and 0xFF)
        return v
    }

    class Frame(
        val version: Int,
        val type: Int,
        val counter: Long,
        val timestampMs: Long,
        val iv: ByteArray,
        val ciphertext: ByteArray,
        val raw: ByteArray,
        /** Set by RequestAuth after decryption (or at decode for legacy frames). */
        var plaintext: ByteArray?,
        val nonce: ByteArray? = null,
        val legacyMac: ByteArray? = null,
    )
}
