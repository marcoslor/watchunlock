package io.github.marcoslor.watchunlock

/**
 * Transport authentication for protocol v4 requests (pure JVM, unit-tested).
 *
 * A request is accepted only if:
 *   - version == 4,
 *   - a decrypt-only K_m2w opener exists (the watch is paired),
 *   - it decrypts with that key and its AAD (which names its own counter),
 *   - its counter is higher than the last accepted counter from the Mac and
 *     has its top bit clear,
 *   - |now - timestamp| <= [maxSkewMs] (default 5 s).
 *
 * The received counter is saved before the frame is acted on, and survives a
 * restart ([storage]); there is no in-memory nonce cache. If it cannot be
 * saved the request is refused (`internal:counter`) and no plaintext is set.
 *
 * @param opener null when the watch is not paired.
 */
class RequestAuth(
    private val opener: AesGcmOpener?,
    private val storage: CounterStorage,
    private val now: () -> Long = System::currentTimeMillis,
    private val maxSkewMs: Long = 5_000,
) {
    /** Returns null if the request is authentic, otherwise a reason ("auth:…"). */
    @Synchronized
    fun check(f: Framing.Frame): String? {
        if (f.version != Framing.VERSION) return "auth:version"
        val c = opener ?: return "auth:not-paired"
        val plain = try {
            c.open(f.iv, f.ciphertext, Framing.aad(f.raw.copyOfRange(0, 20), f.counter))
        } catch (e: Exception) {
            return "auth:decrypt"
        }
        if (f.counter < 0 || f.counter <= storage.loadReceived()) return "auth:replay"
        val t = now()
        val skew = t - f.timestampMs
        if (skew > maxSkewMs) return "auth:stale"
        if (skew < -maxSkewMs) return "auth:future"
        try {
            storage.saveReceived(f.counter)
        } catch (e: Exception) {
            return "internal:counter"
        }
        f.plaintext = plain
        return null
    }
}
