package io.github.marcoslor.watchunlock

/**
 * Pure mapping from the app's state to what the Compose screens draw
 * (docs/UX.md §4, docs/specs/watch-app.md WATCH-1, -9, -10, -11, PAIR-3, PAIR-7).
 *
 * [WatchNavMachine] and [PairingState] stay the source of truth: this only
 * describes them for the screens in [WatchScreens].
 */
object WatchUiModel {
    const val PAIRING_WINDOW_SECONDS = 120

    /** Everything the screens read, rebuilt by MainActivity whenever an input changes. */
    data class State(
        val nav: WatchNavMachine.State,
        val home: Home,
        val pairing: Pairing,
        /** The stored Mac's name for Mac detail and Remove, "Mac" if none (SessionKey.macName). */
        val macName: String,
        val version: String,
    )

    data class Home(
        val status: WatchStatus.Display,
        val pairedMac: String?,
        val paused: Boolean,
        /** "14:10" in the watch's time format, or null before the first unlock (WATCH-11). */
        val lastUnlocked: String?,
    ) {
        val action: HomeAction? get() = homeAction(status, pairedMac)
    }

    /** The one fix or next step Home offers under its status line. */
    enum class HomeAction { ALLOW_NEARBY, SCREEN_LOCK, PAIR_MAC }

    fun homeAction(status: WatchStatus.Display, pairedMac: String?): HomeAction? = when {
        status.needsNearbyPermission -> HomeAction.ALLOW_NEARBY
        status.needsScreenLock -> HomeAction.SCREEN_LOCK
        pairedMac == null -> HomeAction.PAIR_MAC
        else -> null
    }

    sealed interface Pairing {
        /** Window open, no Mac yet: a ring counts down the 120 s (PAIR-3). */
        data class Waiting(val remainingSeconds: Int, val totalSeconds: Int) : Pairing {
            val fraction: Float
                get() = (remainingSeconds.toFloat() / totalSeconds).coerceIn(0f, 1f)
        }
        /** PAIR-7: "Replace {old Mac}?" */
        data class Replace(val oldMac: String?) : Pairing
        /** "Pair with {Mac}?", the grouped code, then ✓ and ✕. */
        data class Code(val macName: String, val groupedCode: String) : Pairing
        data object Declined : Pairing
        data object TimedOut : Pairing
        data class Paired(val macName: String?) : Pairing
        /** Nothing to show yet (e.g. waiting for the Nearby devices prompt). */
        data object Idle : Pairing
    }

    fun pairing(
        status: PairingState.Status,
        remainingSeconds: Int,
        oldMacToReplace: String?,
        sessionMacName: String?,
        sessionCode: String?,
        pairedMacName: String?,
    ): Pairing = when (status) {
        PairingState.Status.WAITING_FOR_MAC -> Pairing.Waiting(remainingSeconds, PAIRING_WINDOW_SECONDS)
        PairingState.Status.REPLACE_PROMPT -> Pairing.Replace(oldMacToReplace)
        PairingState.Status.CODE_SHOWN ->
            if (sessionMacName != null && sessionCode != null) {
                Pairing.Code(sessionMacName, groupCode(sessionCode))
            } else {
                Pairing.Idle
            }
        PairingState.Status.REJECTED -> Pairing.Declined
        PairingState.Status.TIMED_OUT -> Pairing.TimedOut
        PairingState.Status.CONFIRMED -> Pairing.Paired(pairedMacName)
        PairingState.Status.IDLE -> Pairing.Idle
    }

    /** "123456" -> "123 456" (DESIGN.md §2). */
    fun groupCode(code: String): String = code.chunked(3).joinToString(" ")

    /** Remaining pairing time as "m:ss". */
    fun countdown(remainingSeconds: Int): String {
        val s = remainingSeconds.coerceAtLeast(0)
        return "%d:%02d".format(s / 60, s % 60)
    }

    /**
     * Where a swipe right leads (WATCH-9): the screen [WatchNavMachine]'s Back
     * leads to, or null when the swipe is not ours to handle. Root screens leave
     * it to the system (Back there exits the app), and the pairing prompts
     * answer only with a tap on ✓ or ✕.
     */
    fun swipeBackTarget(state: WatchNavMachine.State, pairing: Pairing): WatchNavMachine.Screen? {
        if (state.screen == WatchNavMachine.Screen.PAIRING &&
            (pairing is Pairing.Code || pairing is Pairing.Replace)
        ) {
            return null
        }
        val back = WatchNavMachine.step(state, WatchNavMachine.Event.Back)
        if (WatchNavMachine.Action.ExitActivity in back.actions) return null
        return back.state.screen
    }
}
