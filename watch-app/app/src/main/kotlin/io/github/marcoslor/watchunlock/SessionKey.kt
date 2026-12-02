package io.github.marcoslor.watchunlock

import android.content.Context
import android.security.keystore.KeyProperties
import android.security.keystore.KeyProtection
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/**
 * The watch half of the paired channel (protocol v4). K_m2w is imported into
 * Android Keystore as a decrypt-only AES-256-GCM key; K_w2m as an encrypt-only
 * key, so the Keystore itself refuses to use either one in the wrong direction.
 * Keys are non-exportable after import. The paired Mac's display name is kept
 * in SharedPreferences (not secret). K_mac is never stored here: it exists
 * only until the PAIR_FINISH confirmation.
 */
object SessionKey {
    private const val M2W_ALIAS = "watch-key-m2w"
    private const val W2M_ALIAS = "watch-key-w2m"
    /** v3's single-key slot; removed on store and on forget, never read. */
    private const val OLD_ALIAS = "watch-session-key"
    private const val PREFS = "pairing"
    private const val STATE_PREFS = "watch_state"
    private const val KEY_PAUSED = "paused"
    private const val KEY_LAST_UNLOCKED_MS = "lastUnlockedAt"
    private const val KEY_ONBOARDING_DONE = "onboardingDone"

    private fun ks() = KeyStore.getInstance(Keys.KEYSTORE).apply { load(null) }

    fun store(context: Context, m2w: ByteArray, w2m: ByteArray, macName: String) {
        val store = ks()
        store.deleteEntry(OLD_ALIAS)
        store.setEntry(
            M2W_ALIAS,
            KeyStore.SecretKeyEntry(SecretKeySpec(m2w, "AES")),
            KeyProtection.Builder(KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .build(),
        )
        store.setEntry(
            W2M_ALIAS,
            KeyStore.SecretKeyEntry(SecretKeySpec(w2m, "AES")),
            KeyProtection.Builder(KeyProperties.PURPOSE_ENCRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .build(),
        )
        m2w.fill(0)
        w2m.fill(0)
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putString("macName", macName)
            .remove(KEY_LAST_UNLOCKED_MS)
            .apply()
    }

    fun isPaired(): Boolean {
        val store = ks()
        return store.containsAlias(M2W_ALIAS) && store.containsAlias(W2M_ALIAS)
    }

    fun macName(context: Context): String =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getString("macName", null) ?: "Mac"

    fun pairedMacNameOrNull(context: Context): String? =
        if (isPaired()) macName(context) else null

    fun recordUnlocked(context: Context, nowMs: Long = System.currentTimeMillis()) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putLong(KEY_LAST_UNLOCKED_MS, nowMs)
            .apply()
    }

    fun lastUnlockedAt(context: Context): Long? {
        val v = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getLong(KEY_LAST_UNLOCKED_MS, -1L)
        return if (v > 0L) v else null
    }

    fun isPaused(context: Context): Boolean =
        context.getSharedPreferences(STATE_PREFS, Context.MODE_PRIVATE).getBoolean(KEY_PAUSED, false)

    fun setPaused(context: Context, paused: Boolean) {
        context.getSharedPreferences(STATE_PREFS, Context.MODE_PRIVATE).edit()
            .putBoolean(KEY_PAUSED, paused)
            .commit()
    }

    fun statePrefs(context: Context) =
        context.getSharedPreferences(STATE_PREFS, Context.MODE_PRIVATE)

    fun isOnboardingDone(context: Context): Boolean =
        context.getSharedPreferences(STATE_PREFS, Context.MODE_PRIVATE).getBoolean(KEY_ONBOARDING_DONE, false)

    fun setOnboardingDone(context: Context, done: Boolean = true) {
        context.getSharedPreferences(STATE_PREFS, Context.MODE_PRIVATE).edit()
            .putBoolean(KEY_ONBOARDING_DONE, done)
            .apply()
    }

    /** Decrypt-only K_m2w, or null when the watch is not paired. */
    fun opener(): AesGcmOpener? {
        val key = ks().getKey(M2W_ALIAS, null) as? SecretKey ?: return null
        return object : AesGcmOpener {
            override fun open(iv: ByteArray, ciphertext: ByteArray, aad: ByteArray): ByteArray =
                Cipher.getInstance("AES/GCM/NoPadding").apply {
                    init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(128, iv))
                    updateAAD(aad)
                }.doFinal(ciphertext)
        }
    }

    /** Encrypt-only K_w2m, or null when the watch is not paired. */
    fun sealer(): AesGcmSealer? {
        val key = ks().getKey(W2M_ALIAS, null) as? SecretKey ?: return null
        return object : AesGcmSealer {
            override fun seal(plaintext: ByteArray, aad: ByteArray, iv: ByteArray?): SealedAesGcm {
                require(iv == null) { "the Keystore chooses the IV on encrypt" }
                val c = Cipher.getInstance("AES/GCM/NoPadding").apply { init(Cipher.ENCRYPT_MODE, key) }
                c.updateAAD(aad)
                val ciphertext = c.doFinal(plaintext)
                // The IV in the frame must be the one the cipher used; never invent one.
                val chosen = c.iv ?: error("Keystore returned no GCM IV")
                return SealedAesGcm(chosen, ciphertext)
            }
        }
    }

    fun forget(context: Context) {
        val store = ks()
        store.deleteEntry(M2W_ALIAS)
        store.deleteEntry(W2M_ALIAS)
        store.deleteEntry(OLD_ALIAS)
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().clear().apply()
    }
}
