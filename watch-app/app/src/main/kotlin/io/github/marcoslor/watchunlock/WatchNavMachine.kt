package io.github.marcoslor.watchunlock

/**
 * Pure state machine governing MainActivity screen navigation, onboarding
 * permission chaining, pairing entry/exit, and Mac removal (WATCH-10, WATCH-11, PAIR-3).
 *
 * Replaces ad-hoc `screen` + `onboardingNeedNotifAfterNearby` mutations across
 * Activity callbacks.
 */
object WatchNavMachine {
    enum class Screen { ONBOARDING, HOME, PAIRING, MAC_DETAIL, CONFIRM_REMOVE, ABOUT }

    data class State(
        val screen: Screen = Screen.HOME,
        val chainNotifAfterNearby: Boolean = false,
    )

    sealed interface Event {
        data class Launch(
            val actionPair: Boolean,
            val onboardingDone: Boolean,
            val nearbyGranted: Boolean,
            val activePairingFlow: Boolean = false,
        ) : Event
        data class Resume(
            val activePairingFlow: Boolean,
            val isPaired: Boolean,
        ) : Event
        data class ContinueOnboarding(val nearbyGranted: Boolean, val notifGranted: Boolean) : Event
        data class NearbyPermissionResult(val granted: Boolean, val notifGranted: Boolean) : Event
        data object NotifPermissionResult : Event
        data class TapPairMac(val nearbyGranted: Boolean) : Event
        data object PairingConfirmed : Event
        data object TapMacRow : Event
        data object TapRemove : Event
        data object ConfirmRemove : Event
        data object CancelRemove : Event
        data object TapAbout : Event
        data object Back : Event
    }

    sealed interface Action {
        data object RequestNearbyPermissions : Action
        data object RequestNotificationPermission : Action
        data object MarkOnboardingDone : Action
        data object StartLinkService : Action
        data object OpenPairingWindow : Action
        data object CancelPairingWindow : Action
        data object ForgetPairedMac : Action
        data object ExitActivity : Action
    }

    data class Transition(val state: State, val actions: List<Action>)

    fun step(state: State, event: Event): Transition = when (event) {
        is Event.Launch -> {
            val actions = mutableListOf<Action>()
            if (event.nearbyGranted) actions += Action.StartLinkService
            when {
                event.activePairingFlow -> {
                    // Activity was recreated or reopened mid-pairing: resume the live
                    // pairing screen WITHOUT resetting PairingState's code/session!
                    Transition(State(screen = Screen.PAIRING), actions)
                }
                event.actionPair -> {
                    actions += Action.MarkOnboardingDone
                    if (event.nearbyGranted) {
                        actions += Action.OpenPairingWindow
                    } else {
                        actions += Action.RequestNearbyPermissions
                    }
                    Transition(State(screen = Screen.PAIRING), actions)
                }
                !event.onboardingDone -> Transition(State(screen = Screen.ONBOARDING), actions)
                else -> Transition(State(screen = Screen.HOME), actions)
            }
        }

        is Event.Resume -> {
            when {
                event.activePairingFlow && state.screen != Screen.PAIRING ->
                    Transition(state.copy(screen = Screen.PAIRING), emptyList())
                !event.isPaired && (state.screen == Screen.MAC_DETAIL || state.screen == Screen.CONFIRM_REMOVE) ->
                    Transition(state.copy(screen = Screen.HOME), emptyList())
                else -> Transition(state, emptyList())
            }
        }

        is Event.ContinueOnboarding -> when {
            !event.nearbyGranted -> Transition(
                state.copy(chainNotifAfterNearby = true),
                listOf(Action.RequestNearbyPermissions),
            )
            !event.notifGranted -> Transition(
                state.copy(chainNotifAfterNearby = false),
                listOf(Action.RequestNotificationPermission),
            )
            else -> Transition(
                State(screen = Screen.HOME, chainNotifAfterNearby = false),
                listOf(Action.MarkOnboardingDone, Action.StartLinkService),
            )
        }

        is Event.NearbyPermissionResult -> {
            val actions = mutableListOf<Action>()
            if (event.granted) actions += Action.StartLinkService
            if (state.chainNotifAfterNearby && !event.notifGranted) {
                actions += Action.RequestNotificationPermission
                Transition(state.copy(chainNotifAfterNearby = false), actions)
            } else if (state.screen == Screen.ONBOARDING) {
                actions += Action.MarkOnboardingDone
                Transition(State(screen = Screen.HOME, chainNotifAfterNearby = false), actions)
            } else if (state.screen == Screen.PAIRING && event.granted) {
                actions += Action.OpenPairingWindow
                Transition(state.copy(chainNotifAfterNearby = false), actions)
            } else {
                Transition(state.copy(chainNotifAfterNearby = false), actions)
            }
        }

        Event.NotifPermissionResult -> {
            if (state.screen == Screen.ONBOARDING) {
                Transition(
                    State(screen = Screen.HOME, chainNotifAfterNearby = false),
                    listOf(Action.MarkOnboardingDone),
                )
            } else {
                Transition(state.copy(chainNotifAfterNearby = false), emptyList())
            }
        }

        is Event.TapPairMac -> {
            if (!event.nearbyGranted) {
                Transition(state, listOf(Action.RequestNearbyPermissions))
            } else {
                Transition(
                    state.copy(screen = Screen.PAIRING),
                    listOf(Action.StartLinkService, Action.OpenPairingWindow),
                )
            }
        }

        Event.PairingConfirmed -> Transition(state.copy(screen = Screen.HOME), emptyList())

        Event.TapMacRow -> Transition(state.copy(screen = Screen.MAC_DETAIL), emptyList())

        Event.TapRemove -> Transition(state.copy(screen = Screen.CONFIRM_REMOVE), emptyList())

        Event.ConfirmRemove -> Transition(
            state.copy(screen = Screen.HOME),
            listOf(Action.ForgetPairedMac, Action.StartLinkService),
        )

        Event.CancelRemove -> Transition(state.copy(screen = Screen.MAC_DETAIL), emptyList())

        Event.TapAbout -> Transition(state.copy(screen = Screen.ABOUT), emptyList())

        Event.Back -> when (state.screen) {
            Screen.PAIRING -> Transition(state.copy(screen = Screen.HOME), listOf(Action.CancelPairingWindow))
            Screen.MAC_DETAIL, Screen.ABOUT -> Transition(state.copy(screen = Screen.HOME), emptyList())
            Screen.CONFIRM_REMOVE -> Transition(state.copy(screen = Screen.MAC_DETAIL), emptyList())
            Screen.ONBOARDING, Screen.HOME -> Transition(state, listOf(Action.ExitActivity))
        }
    }
}
