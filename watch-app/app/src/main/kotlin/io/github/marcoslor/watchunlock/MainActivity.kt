package io.github.marcoslor.watchunlock

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.text.format.DateFormat
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.addCallback
import androidx.activity.compose.setContent
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.util.Date

/**
 * Wear OS UI for WatchUnlock (docs/UX.md §4, docs/DESIGN.md §2, docs/specs/watch-app.md).
 *
 * [WatchNavMachine] decides the screen and [PairingState] the pairing step. This
 * activity feeds them events, runs their actions, and hands a [WatchUiModel.State]
 * to the Compose screens in [WatchApp].
 *
 * Screens:
 *  - First-open onboarding (WATCH-10)
 *  - Home: status line (WATCH-1, WATCH-4, WATCH-10), Pause (WATCH-2),
 *    {Mac} row with last unlocked (WATCH-11) or Pair a Mac, About
 *  - Mac detail + full-screen Remove confirm (WATCH-11)
 *  - Pairing: waiting (120 s), Replace {old Mac}? (PAIR-7), code "123 456" with ✓ / ✕ (PAIR-3)
 *  - About
 */
class MainActivity : ComponentActivity(), WatchActions {
    companion object {
        const val ACTION_PAIR = "io.github.marcoslor.watchunlock.PAIR"
    }

    private var navState = WatchNavMachine.State()
    private var uiState by mutableStateOf<WatchUiModel.State?>(null)

    private lateinit var gates: Gates

    // Keystore and PackageManager reads are IPC; the 1 s refresh must not repeat them (WATCH-9).
    private val pairedMacName = CachedValue { try { SessionKey.pairedMacNameOrNull(this) } catch (_: Exception) { null } }
    private val appVersion = CachedValue { versionName() }
    private val main = Handler(Looper.getMainLooper())
    private val refreshTick = object : Runnable {
        override fun run() {
            refresh()
            main.postDelayed(this, 1_000L)
        }
    }

    private val nearbyRequest = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        dispatchNav(
            WatchNavMachine.Event.NearbyPermissionResult(
                granted = hasNearbyPermissions(),
                notifGranted = hasNotificationPermission(),
            ),
        )
    }
    private val notifRequest = registerForActivityResult(ActivityResultContracts.RequestPermission()) {
        dispatchNav(WatchNavMachine.Event.NotifPermissionResult)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        gates = Gates(this)
        onBackPressedDispatcher.addCallback(this) { dispatchNav(WatchNavMachine.Event.Back) }
        setContent { uiState?.let { WatchApp(it, this) } }
        dispatchNav(
            WatchNavMachine.Event.Launch(
                actionPair = intent?.action == ACTION_PAIR,
                onboardingDone = SessionKey.isOnboardingDone(this),
                nearbyGranted = hasNearbyPermissions(),
                activePairingFlow = PairingState.hasActiveFlow(),
            ),
        )
    }

    override fun onResume() {
        super.onResume()
        gates.onChange = { refresh() }
        gates.start()
        pairedMacName.invalidate()
        PairingState.listener = {
            pairedMacName.invalidate()
            if (PairingState.status == PairingState.Status.CONFIRMED) {
                dispatchNav(WatchNavMachine.Event.PairingConfirmed)
            } else {
                refresh()
            }
        }
        main.postDelayed(refreshTick, 1_000L)
        val pairedNow = pairedMacName.get() != null
        dispatchNav(
            WatchNavMachine.Event.Resume(
                activePairingFlow = PairingState.hasActiveFlow(),
                isPaired = pairedNow,
            ),
        )
    }

    override fun onPause() {
        main.removeCallbacks(refreshTick)
        PairingState.listener = null
        gates.onChange = null
        gates.stop()
        super.onPause()
    }

    private fun dispatchNav(event: WatchNavMachine.Event) {
        val transition = WatchNavMachine.step(navState, event)
        navState = transition.state
        var shouldExit = false
        for (action in transition.actions) {
            when (action) {
                WatchNavMachine.Action.RequestNearbyPermissions -> requestNearbyPermissions()
                WatchNavMachine.Action.RequestNotificationPermission -> requestNotificationPermission()
                WatchNavMachine.Action.MarkOnboardingDone -> SessionKey.setOnboardingDone(this)
                WatchNavMachine.Action.StartLinkService -> startLinkService()
                WatchNavMachine.Action.OpenPairingWindow -> PairingState.openWindow()
                WatchNavMachine.Action.CancelPairingWindow -> PairingState.cancelWindow()
                WatchNavMachine.Action.ForgetPairedMac -> {
                    SessionKey.forget(this)
                    pairedMacName.invalidate()
                    PrefsCounterStorage(this).reset()
                    SessionKey.setPaused(this, false)
                }
                WatchNavMachine.Action.ExitActivity -> shouldExit = true
            }
        }
        if (shouldExit) {
            finish()
        } else {
            refresh()
        }
    }

    /** Rebuilds what the screens show from the machines, the gates and storage. */
    private fun refresh() {
        val pairedMac = pairedMacName.get()
        val snap = gates.snapshot()
        val status = WatchStatus.resolve(
            WatchStatus.Input(
                nearbyPermissionGranted = hasNearbyPermissions(),
                hasScreenLock = snap.hasScreenLock,
                pairedMacName = pairedMac,
                paused = snap.paused,
                onBody = snap.onBody,
                keyguardLocked = snap.keyguardLocked,
                bedtimeMode = snap.bedtimeMode,
                theaterMode = snap.theaterMode,
                batterySaver = snap.batterySaver,
            ),
        )
        val lastUnlocked = SessionKey.lastUnlockedAt(this)?.let { DateFormat.getTimeFormat(this).format(Date(it)) }
        val macName = SessionKey.macName(this)
        val session = PairingState.session
        uiState = WatchUiModel.State(
            nav = navState,
            home = WatchUiModel.Home(status, pairedMac, snap.paused, lastUnlocked),
            pairing = WatchUiModel.pairing(
                status = PairingState.status,
                remainingSeconds = PairingState.remainingSeconds(),
                oldMacToReplace = PairingState.oldMacToReplace,
                sessionMacName = session?.macName,
                sessionCode = session?.code,
                pairedMacName = macName,
            ),
            macName = macName,
            version = appVersion.get(),
        )
        if (navState.screen == WatchNavMachine.Screen.PAIRING) {
            window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        } else {
            window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }
    }

    private fun versionName(): String = try {
        packageManager.getPackageInfo(packageName, 0).versionName ?: "0.1.0"
    } catch (_: Exception) {
        "0.1.0"
    }

    private fun hasNearbyPermissions(): Boolean =
        checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED &&
            checkSelfPermission(Manifest.permission.BLUETOOTH_ADVERTISE) == PackageManager.PERMISSION_GRANTED

    private fun hasNotificationPermission(): Boolean =
        checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED

    private fun requestNearbyPermissions() {
        nearbyRequest.launch(arrayOf(Manifest.permission.BLUETOOTH_CONNECT, Manifest.permission.BLUETOOTH_ADVERTISE))
    }

    private fun requestNotificationPermission() {
        notifRequest.launch(Manifest.permission.POST_NOTIFICATIONS)
    }

    private fun startLinkService() {
        startForegroundService(
            Intent(this, WatchUnlockService::class.java).setAction(WatchUnlockService.ACTION_START),
        )
    }

    // ---- WatchActions: taps from the screens ---------------------------------

    override fun continueOnboarding() = dispatchNav(
        WatchNavMachine.Event.ContinueOnboarding(
            nearbyGranted = hasNearbyPermissions(),
            notifGranted = hasNotificationPermission(),
        ),
    )

    override fun allowNearby() = requestNearbyPermissions()

    override fun openScreenLockSettings() = startActivity(Intent(Settings.ACTION_SECURITY_SETTINGS))

    override fun pairMac() = dispatchNav(WatchNavMachine.Event.TapPairMac(nearbyGranted = hasNearbyPermissions()))

    override fun setPaused(paused: Boolean) {
        SessionKey.setPaused(this, paused)
        refresh()
    }

    override fun openMac() = dispatchNav(WatchNavMachine.Event.TapMacRow)
    override fun openAbout() = dispatchNav(WatchNavMachine.Event.TapAbout)
    override fun remove() = dispatchNav(WatchNavMachine.Event.TapRemove)
    override fun confirmRemove() = dispatchNav(WatchNavMachine.Event.ConfirmRemove)
    override fun cancelRemove() = dispatchNav(WatchNavMachine.Event.CancelRemove)
    override fun confirmReplace() = PairingState.confirmReplace()
    override fun confirmCode() = PairingState.confirm(this)
    override fun rejectPairing() = PairingState.reject()
    override fun back() = dispatchNav(WatchNavMachine.Event.Back)
}
