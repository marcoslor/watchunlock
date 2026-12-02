package io.github.marcoslor.watchunlock

import org.junit.Assert.assertEquals
import org.junit.Test

/** WATCH-9: the 1 s screen refresh reads the Keystore only when told the pairing may have changed. */
class CachedValueTest {
    @Test
    fun readsOnceUntilInvalidated() {
        var reads = 0
        val cache = CachedValue { reads++; "Mac $reads" }
        assertEquals("Mac 1", cache.get())
        assertEquals("Mac 1", cache.get())
        assertEquals(1, reads)
        cache.invalidate()
        assertEquals("Mac 2", cache.get())
        assertEquals(2, reads)
    }

    @Test
    fun cachesNullToo() {
        var reads = 0
        val cache = CachedValue<String?> { reads++; null }
        cache.get(); cache.get()
        assertEquals(1, reads)
    }
}
