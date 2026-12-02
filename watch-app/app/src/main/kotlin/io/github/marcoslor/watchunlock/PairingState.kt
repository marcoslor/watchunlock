package io.github.marcoslor.watchunlock

import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log

/**
 * Shared pairing state between the BLE service (which receives the pairing
 * messages) and MainActivity (which shows Replace? / the code / Confirm / Reject).
 *
 * Delegates state transitions to [PairingMachine] and enforces the 120 s timeout
 * (PAIR-3) and PAIR-7 ("Replace {old Mac}?").
 */
object PairingState {
    enum class Status { IDLE, WAITING_FOR_MAC, REPLACE_PROMPT, CODE_SHOWN, CONFIRMED, REJECTED, TIMED_OUT }

    @Volatile var status = Status.IDLE; private set
    @Volatile var session: PairingSession? = null; private set
    @Volatile var oldMacToReplace: String? = null; private set
    @Volatile private var windowOpenUntil = 0L
    /** Key bytes held only between confirmation and the Mac's next PAIR_FINISH poll. */
    @Volatile private var confirmedKey: ByteArray? = null
    private var machineState = PairingMachine.State.IDLE

    var listener: (() -> Unit)? = null
    var advertisingListener: (() -> Unit)? = null

    private val main = Handler(Looper.getMainLooper())
    private val timeoutRunnable = Runnable { onTimeout() }

    private fun notifyUi() = main.post { listener?.invoke() }
    private fun notifyAdvertising() = main.post { advertisingListener?.invoke() }

    @Synchronized
    fun openWindow(seconds: Int = 120) {
        windowOpenUntil = System.currentTimeMillis() + seconds * 1000L
        session = null
        confirmedKey = null
        oldMacToReplace = null
        machineState = PairingMachine.step(machineState, PairingMachine.Event.OpenWindow).state
        status = Status.WAITING_FOR_MAC
        main.removeCallbacks(timeoutRunnable)
        main.postDelayed(timeoutRunnable, seconds * 1000L)
        Log.i(WatchUnlockService.TAG, "pairing window open seconds=$seconds")
        notifyUi()
        notifyAdvertising()
    }

    @Synchronized
    fun cancelWindow() {
        main.removeCallbacks(timeoutRunnable)
        windowOpenUntil = 0L
        session = null
        confirmedKey = null
        oldMacToReplace = null
        machineState = PairingMachine.step(machineState, PairingMachine.Event.OpenWindow).state
        status = Status.IDLE
        notifyUi()
        notifyAdvertising()
    }

    @Synchronized
    private fun onTimeout() {
        if (status == Status.IDLE || status == Status.CONFIRMED) return
        val res = PairingMachine.step(machineState, PairingMachine.Event.Timeout120s)
        machineState = res.state
        windowOpenUntil = 0L
        session = null
        confirmedKey = null
        oldMacToReplace = null
        status = Status.TIMED_OUT
        Log.i(WatchUnlockService.TAG, "pairing timed out")
        notifyUi()
        notifyAdvertising()
    }

    fun windowOpen() = System.currentTimeMillis() < windowOpenUntil

    /** True while a user-initiated pairing flow is actively waiting or prompting on the watch. */
    fun hasActiveFlow(): Boolean =
        windowOpen() && (
            status == Status.WAITING_FOR_MAC ||
                status == Status.REPLACE_PROMPT ||
                status == Status.CODE_SHOWN
            )

    fun remainingSeconds(): Int =
        ((windowOpenUntil - System.currentTimeMillis() + 999L) / 1000L).coerceAtLeast(0L).toInt()

    /** PAIR_HELLO reply: 32-byte commitment followed by the watch's name (UTF-8). */
    @Synchronized
    fun onHello(context: Context, macName: String): ByteArray? {
        val res = PairingMachine.step(machineState, PairingMachine.Event.PairHello(windowOpen()))
        machineState = res.state
        if (!res.actions.contains(PairingMachine.Action.AnswerCommit)) return null
        val s = PairingSession(macName.take(64))
        session = s
        oldMacToReplace = SessionKey.pairedMacNameOrNull(context)
        return s.commitment + deviceName(context).toByteArray(Charsets.UTF_8)
    }

    private fun deviceName(context: Context): String =
        Settings.Global.getString(context.contentResolver, "device_name")
            ?.takeIf { it.isNotBlank() } ?: Build.MODEL

    @Synchronized
    fun onKey(context: Context, payload: ByteArray): ByteArray? {
        val s = session ?: return null
        val alreadyPaired = SessionKey.isPaired()
        val res = PairingMachine.step(
            machineState,
            PairingMachine.Event.PairKey(windowOpen = windowOpen(), alreadyPaired = alreadyPaired),
        )
        machineState = res.state
        val revealAction = res.actions.filterIsInstance<PairingMachine.Action.AnswerReveal>().firstOrNull()
            ?: return null
        val reveal = s.onKey(payload)
        if (revealAction.askReplaceFirst) {
            oldMacToReplace = SessionKey.macName(context)
            status = Status.REPLACE_PROMPT
            Log.i(WatchUnlockService.TAG, "pairing replace prompt shown")
        } else {
            oldMacToReplace = null
            status = Status.CODE_SHOWN
            Log.i(WatchUnlockService.TAG, "pairing code shown")
        }
        notifyUi()
        return reveal
    }

    /** User confirmed replacing the old Mac (PAIR-7); now reveal the 6-digit code. */
    @Synchronized
    fun confirmReplace() {
        if (status != Status.REPLACE_PROMPT) return
        status = Status.CODE_SHOWN
        Log.i(WatchUnlockService.TAG, "pairing replace confirmed; showing code")
        notifyUi()
    }

    /** User tapped Confirm: store K_m2w / K_w2m in Keystore; keep K_mac for the reply. */
    @Synchronized
    fun confirm(context: Context) {
        val s = session ?: return
        val key = s.sessionKey ?: return
        val m2w = s.m2wKey ?: return
        val w2m = s.w2mKey ?: return
        if (status != Status.CODE_SHOWN) return
        val res = PairingMachine.step(machineState, PairingMachine.Event.Confirm)
        machineState = res.state
        if (!res.actions.contains(PairingMachine.Action.StoreSessionKeys)) return
        confirmedKey = key.copyOf()
        SessionKey.store(context, m2w.copyOf(), w2m.copyOf(), s.macName)
        PrefsCounterStorage(context).reset()
        status = Status.CONFIRMED
        oldMacToReplace = null
        main.removeCallbacks(timeoutRunnable)
        windowOpenUntil = System.currentTimeMillis() + 30_000  // let the Mac's poll see it
        Log.i(WatchUnlockService.TAG, "pairing CONFIRMED")
        notifyUi()
        notifyAdvertising()
    }

    @Synchronized
    fun reject() {
        val res = PairingMachine.step(machineState, PairingMachine.Event.Reject)
        machineState = res.state
        status = Status.REJECTED
        session = null
        confirmedKey = null
        oldMacToReplace = null
        main.removeCallbacks(timeoutRunnable)
        windowOpenUntil = 0L
        Log.i(WatchUnlockService.TAG, "pairing REJECTED")
        notifyUi()
        notifyAdvertising()
    }

    /** PAIR_FINISH: 0 pending, 1 confirmed (reply must be MACed with K_mac), 2 rejected. */
    @Synchronized
    fun finishStatus(): Int {
        val res = PairingMachine.step(machineState, PairingMachine.Event.PairFinishPoll)
        machineState = res.state
        val action = res.actions.filterIsInstance<PairingMachine.Action.AnswerFinish>().firstOrNull()
        return action?.status ?: 2
    }

    /** One-shot: returns the confirmed key for the key-confirmation reply, then wipes it. */
    @Synchronized
    fun takeConfirmedKey(): ByteArray? {
        val k = confirmedKey ?: return null
        confirmedKey = null
        session = null
        windowOpenUntil = 0L
        machineState = PairingMachine.State.IDLE
        notifyAdvertising()
        return k
    }
}
