package io.github.marcoslor.watchunlock

import android.content.Context
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.provider.Settings
import android.content.BroadcastReceiver
import android.content.Intent
import android.content.IntentFilter
import android.database.ContentObserver
import android.os.Handler
import android.os.Looper

/**
 * The request gates. A sign/ECDH request is allowed only when all enforced
 * gates pass. Each gate is logged individually so the parent can see which one
 * blocked a request.
 */
class Gates(context: Context) : SensorEventListener {

    private val app = context.applicationContext
    private val sensorManager = app.getSystemService(Context.SENSOR_SERVICE) as SensorManager
    private val powerManager = app.getSystemService(Context.POWER_SERVICE) as android.os.PowerManager
    private val keyguardManager = app.getSystemService(Context.KEYGUARD_SERVICE) as android.app.KeyguardManager

    /** Off-body sensor (type 34): 1.0 on-body, 0.0 off-body. null = unknown. */
    @Volatile var onBody: Boolean? = null
        private set

    private val offBodySensor: Sensor? = sensorManager.getDefaultSensor(Sensor.TYPE_LOW_LATENCY_OFFBODY_DETECT)

    /** Called (main thread) whenever a gate input may have changed. Used to
     *  advertise only while an unlock could succeed (battery). */
    var onChange: (() -> Unit)? = null
    private val main = Handler(Looper.getMainLooper())
    private fun changed() { main.post { onChange?.invoke() } }

    private val settingsObserver = object : ContentObserver(main) {
        override fun onChange(selfChange: Boolean) { changed() }
    }
    private val receiver = object : BroadcastReceiver() {
        override fun onReceive(c: Context, i: Intent) { changed() }
    }
    private val prefsListener = android.content.SharedPreferences.OnSharedPreferenceChangeListener { _, _ ->
        changed()
    }

    fun start() {
        offBodySensor?.let { sensorManager.registerListener(this, it, SensorManager.SENSOR_DELAY_NORMAL) }
        val cr = app.contentResolver
        cr.registerContentObserver(Settings.Global.getUriFor("setting_bedtime_mode_running_state"), false, settingsObserver)
        cr.registerContentObserver(Settings.Global.getUriFor("theater_mode_on"), false, settingsObserver)
        SessionKey.statePrefs(app).registerOnSharedPreferenceChangeListener(prefsListener)
        val f = IntentFilter().apply {
            addAction(android.os.PowerManager.ACTION_POWER_SAVE_MODE_CHANGED)
            addAction(Intent.ACTION_USER_PRESENT)     // keyguard unlocked
            addAction(Intent.ACTION_SCREEN_ON)
            addAction(Intent.ACTION_SCREEN_OFF)
        }
        app.registerReceiver(receiver, f, Context.RECEIVER_NOT_EXPORTED)
    }

    fun stop() {
        sensorManager.unregisterListener(this)
        try { app.contentResolver.unregisterContentObserver(settingsObserver) } catch (_: Exception) {}
        try { SessionKey.statePrefs(app).unregisterOnSharedPreferenceChangeListener(prefsListener) } catch (_: Exception) {}
        try { app.unregisterReceiver(receiver) } catch (_: Exception) {}
    }

    override fun onSensorChanged(event: SensorEvent) {
        if (event.sensor.type == Sensor.TYPE_LOW_LATENCY_OFFBODY_DETECT) {
            // values[0]: 1.0 = on body, 0.0 = off body.
            onBody = event.values.getOrNull(0)?.let { it >= 0.5f }
            changed()
        }
    }

    override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}

    val hasScreenLock: Boolean get() = keyguardManager.isDeviceSecure

    val paused: Boolean get() = SessionKey.isPaused(app)

    val keyguardLocked: Boolean get() = keyguardManager.isDeviceLocked

    val isKeyguardLockedCompat: Boolean
        get() = keyguardManager.isKeyguardLocked || keyguardManager.isDeviceLocked

    // R8: bedtime / theater mode via Settings.Global (no Shizuku).
    val bedtimeMode: Boolean
        get() = Settings.Global.getInt(app.contentResolver, "setting_bedtime_mode_running_state", 0) != 0

    val theaterMode: Boolean
        get() = Settings.Global.getInt(app.contentResolver, "theater_mode_on", 0) != 0

    val batterySaver: Boolean get() = powerManager.isPowerSaveMode

    data class Snapshot(
        val hasScreenLock: Boolean,
        val paused: Boolean,
        val onBody: Boolean?,
        val keyguardLocked: Boolean,
        val bedtimeMode: Boolean,
        val theaterMode: Boolean,
        val batterySaver: Boolean,
    )

    fun snapshot(): Snapshot = Snapshot(
        hasScreenLock = hasScreenLock,
        paused = paused,
        onBody = onBody,
        keyguardLocked = keyguardLocked,
        bedtimeMode = bedtimeMode,
        theaterMode = theaterMode,
        batterySaver = batterySaver,
    )

    /** Decision + the reason(s). Enforces: screen-lock, !paused, on-body, unlocked, !bedtime, !theater, !battery-saver. */
    fun decision(enforceOnBody: Boolean = true): Decision {
        val reasons = mutableListOf<String>()
        if (!hasScreenLock) reasons += "no-screen-lock"
        if (paused) reasons += "paused"
        if (enforceOnBody && onBody == false) reasons += "off-body"
        if (keyguardLocked) reasons += "keyguard-locked"
        if (bedtimeMode) reasons += "bedtime"
        if (theaterMode) reasons += "theater"
        if (batterySaver) reasons += "battery-saver"
        return Decision(reasons.isEmpty(), reasons)
    }

    data class Decision(val allowed: Boolean, val reasons: List<String>)
}
