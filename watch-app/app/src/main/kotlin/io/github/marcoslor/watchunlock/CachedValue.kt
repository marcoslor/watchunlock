package io.github.marcoslor.watchunlock

/**
 * A value read once and kept until [invalidate] (WATCH-9). The screen refresh
 * runs every second on the main thread; values behind a Keystore or
 * PackageManager call go through this, so a tick costs no IPC.
 */
class CachedValue<T>(private val read: () -> T) {
    private class Box<T>(val value: T)

    private var box: Box<T>? = null

    fun get(): T = (box ?: Box(read()).also { box = it }).value

    fun invalidate() {
        box = null
    }
}
