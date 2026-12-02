package io.github.marcoslor.watchunlock

import android.Manifest
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import android.util.Log

/**
 * Restarts [WatchUnlockService] after the watch reboots or the app updates (WATCH-8).
 */
class BootReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent?) {
        val action = intent?.action ?: return
        if (action == Intent.ACTION_BOOT_COMPLETED || action == Intent.ACTION_MY_PACKAGE_REPLACED) {
            if (!hasNearbyPermissions(context)) {
                Log.i(WatchUnlockService.TAG, "boot/update skipped; nearby permissions not granted yet")
                return
            }
            Log.i(WatchUnlockService.TAG, "boot/update received; starting service")
            val svc = Intent(context, WatchUnlockService::class.java).setAction(WatchUnlockService.ACTION_START)
            context.startForegroundService(svc)
        }
    }

    private fun hasNearbyPermissions(context: Context): Boolean {
        if (Build.VERSION.SDK_INT < 31) return true
        return context.checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED &&
            context.checkSelfPermission(Manifest.permission.BLUETOOTH_ADVERTISE) == PackageManager.PERMISSION_GRANTED
    }
}
