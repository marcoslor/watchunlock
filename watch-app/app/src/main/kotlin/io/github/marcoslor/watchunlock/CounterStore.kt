package io.github.marcoslor.watchunlock

import android.content.Context

/**
 * Persisted 64-bit rolling counters, one pair per pairing (PROTOCOL.md,
 * "Rolling counters (replay)"). The send counter is saved before a frame
 * leaves; the received counter is saved before the watch acts on a frame.
 */
interface CounterStorage {
    fun loadSend(): Long
    fun saveSend(value: Long)
    fun loadReceived(): Long
    fun saveReceived(value: Long)

    /** A new pairing starts both counters at 0; the first frame sent is 1. */
    fun reset() {
        saveSend(0)
        saveReceived(0)
    }
}

/** In-memory storage for JVM unit tests. */
class MemoryCounterStorage : CounterStorage {
    @Volatile private var send = 0L
    @Volatile private var received = 0L
    override fun loadSend() = send
    override fun loadReceived() = received
    override fun saveSend(value: Long) { send = value }
    override fun saveReceived(value: Long) { received = value }
}

/** App-private SharedPreferences, written synchronously before send/act. */
class PrefsCounterStorage(context: Context) : CounterStorage {
    private val prefs = context.getSharedPreferences("rolling-counters", Context.MODE_PRIVATE)

    override fun loadSend(): Long = prefs.getLong("send", 0L)
    override fun loadReceived(): Long = prefs.getLong("received", 0L)

    /** commit() is synchronous: a false result must never look like a saved counter. */
    override fun saveSend(value: Long) {
        check(prefs.edit().putLong("send", value).commit()) { "counter commit failed" }
    }
    override fun saveReceived(value: Long) {
        check(prefs.edit().putLong("received", value).commit()) { "counter commit failed" }
    }
}
