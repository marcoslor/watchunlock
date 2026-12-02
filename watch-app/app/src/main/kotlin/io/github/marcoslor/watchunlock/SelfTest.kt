package io.github.marcoslor.watchunlock

import android.content.Context
import android.util.Log

/**
 * Off-BLE self-test for R5/R8. Triggered by `adb shell am startservice
 * -a io.github.marcoslor.watchunlock.SELFTEST io.github.marcoslor.watchunlock/.WatchUnlockService`.
 * Logs one line per key/gate/op to logcat under the `WatchUnlockSelfTest` tag.
 */
object SelfTest {
    const val TAG = "WatchUnlockSelfTest"

    fun run(context: Context, gates: Gates) {
        val s = gates.snapshot()
        Log.i(TAG, "GATES onBody=${s.onBody} keyguardLocked=${s.keyguardLocked} bedtime=${s.bedtimeMode} theater=${s.theaterMode} batterySaver=${s.batterySaver}") // log-ok: gate states (booleans) only
        Log.i(TAG, "R8 Settings.Global bedtime_raw=${android.provider.Settings.Global.getInt(context.contentResolver, "setting_bedtime_mode_running_state", -1)} theater_raw=${android.provider.Settings.Global.getInt(context.contentResolver, "theater_mode_on", -1)}") // log-ok: two system setting values (integers)

        val digest = ByteArray(32) { 0x42 }
        val message = ByteArray(32) { 0x43 }

        for (alias in listOf(Keys.KEY1, Keys.KEY1_UNLOCKED)) {
            timed("$alias.signMessage(SHA256withECDSA)") { Keys.signMessageSha256(alias, message).size }
        }
        timed("${Keys.KEY1_NONE}.signDigest(NONEwithECDSA)") { Keys.signDigest(Keys.KEY1_NONE, digest).size }
        val peer = Keys.publicKey(Keys.KEY2) // self-ECDH peer is fine for a smoke test
        for (alias in listOf(Keys.KEY2, Keys.KEY2_UNLOCKED)) {
            timed("$alias.ecdh") {
                Keys.ecdh(alias, peer).size
            }
        }
        Log.i(TAG, "SELFTEST DONE")
    }

    private inline fun timed(label: String, block: () -> Int) {
        val t0 = System.nanoTime()
        try {
            val n = block()
            val ms = (System.nanoTime() - t0) / 1_000_000
            Log.i(TAG, "PASS $label -> $n B in ${ms}ms") // log-ok: label is a fixed key alias and operation
        } catch (e: Exception) {
            val ms = (System.nanoTime() - t0) / 1_000_000
            Log.w(TAG, "FAIL $label in ${ms}ms : ${e.javaClass.simpleName}") // log-ok: fixed alias and the exception type; never its message
        }
    }
}
