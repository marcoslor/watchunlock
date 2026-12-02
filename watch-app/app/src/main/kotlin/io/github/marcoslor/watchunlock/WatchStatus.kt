package io.github.marcoslor.watchunlock

/**
 * Pure status resolver for the watch Home screen (WATCH-1, WATCH-4, WATCH-10,
 * CONV-WU-02). Most-blocking condition wins.
 */
object WatchStatus {
    data class Input(
        val nearbyPermissionGranted: Boolean,
        val hasScreenLock: Boolean,
        val pairedMacName: String?,
        val paused: Boolean,
        val onBody: Boolean?,
        val keyguardLocked: Boolean,
        val bedtimeMode: Boolean,
        val theaterMode: Boolean,
        val batterySaver: Boolean,
    )

    data class Display(
        val text: String,
        val isReady: Boolean,
        val needsNearbyPermission: Boolean = false,
        val needsScreenLock: Boolean = false,
    )

    fun resolve(input: Input): Display {
        if (!input.nearbyPermissionGranted) {
            return Display(
                text = "WatchUnlock needs Nearby devices to talk to your Mac",
                isReady = false,
                needsNearbyPermission = true,
            )
        }
        if (!input.hasScreenLock) {
            return Display(
                text = "Set a screen lock to use WatchUnlock",
                isReady = false,
                needsScreenLock = true,
            )
        }
        val mac = input.pairedMacName ?: return Display(
            text = "Not paired with a Mac",
            isReady = false,
        )
        if (input.paused) {
            return Display(text = "Paused", isReady = false)
        }
        if (input.onBody == false) {
            return Display(text = "Put your watch on", isReady = false)
        }
        if (input.keyguardLocked) {
            return Display(text = "Unlock your watch first", isReady = false)
        }
        if (input.bedtimeMode) {
            return Display(text = "Off during Bedtime mode", isReady = false)
        }
        if (input.theaterMode) {
            return Display(text = "Off during theater mode", isReady = false)
        }
        if (input.batterySaver) {
            return Display(text = "Off in power saving mode", isReady = false)
        }
        return Display(text = "Ready to unlock $mac", isReady = true)
    }
}
