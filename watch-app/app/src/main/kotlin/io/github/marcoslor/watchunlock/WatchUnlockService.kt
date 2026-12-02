package io.github.marcoslor.watchunlock

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothGatt
import android.bluetooth.BluetoothGattCharacteristic
import android.bluetooth.BluetoothGattServer
import android.bluetooth.BluetoothGattServerCallback
import android.bluetooth.BluetoothGattService
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothProfile
import android.bluetooth.le.AdvertiseCallback
import android.bluetooth.le.AdvertiseData
import android.bluetooth.le.AdvertiseSettings
import android.bluetooth.le.BluetoothLeAdvertiser
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.IBinder
import android.os.PowerManager
import android.util.Log
import java.util.UUID
import java.util.concurrent.Executors

/**
 * Foreground service (type `connectedDevice`) that runs the BLE GATT server +
 * advertising for the Mac to connect to. Keys are in the Android Keystore.
 *
 * Protocol v4: every request except pairing is AES-256-GCM encrypted with the
 * paired K_m2w and checked by [RequestAuth] (counter above the last accepted,
 * ≤5 s old). Replies are sealed with K_w2m, carry a fresh persisted counter and
 * are bound to the request's counter in the AAD. Sign / ECDH / approve then pass the gates
 * (on-wrist, keyguard unlocked, !bedtime, !theater, !battery-saver); approve
 * additionally needs the Mac's RSSI ≥ [RSSI_MIN], buzzes and posts
 * "Unlocking <Mac>". SIGN / ECDH are only served within
 * [APPROVAL_WINDOW_MS] of an APPROVE.
 */
class WatchUnlockService : Service() {

    companion object {
        const val TAG = "WatchUnlock"
        const val ACTION_START = "io.github.marcoslor.watchunlock.START"
        const val ACTION_SELFTEST = "io.github.marcoslor.watchunlock.SELFTEST"

        // Custom 128-bit GATT UUIDs.
        val SERVICE_UUID: UUID = UUID.fromString("8d53dc1d-1db7-4cd3-868b-8a527460aa84")
        val CHAR_PUBLIC_KEYS: UUID = UUID.fromString("8d53dc1d-1db7-4cd3-868b-8a527460aa85")
        val CHAR_STATUS: UUID = UUID.fromString("8d53dc1d-1db7-4cd3-868b-8a527460aa86")
        val CHAR_SIGN_REQ: UUID = UUID.fromString("8d53dc1d-1db7-4cd3-868b-8a527460aa87")
        val CHAR_SIGN_RSP: UUID = UUID.fromString("8d53dc1d-1db7-4cd3-868b-8a527460aa88")
        val CHAR_ECDH_REQ: UUID = UUID.fromString("8d53dc1d-1db7-4cd3-868b-8a527460aa89")
        val CHAR_ECDH_RSP: UUID = UUID.fromString("8d53dc1d-1db7-4cd3-868b-8a527460aa8a")

        /** Minimum RSSI (dBm, as measured by the Mac) for an unlock approval. */
        const val RSSI_MIN = -80
        /** SIGN / ECDH are only served this long after an APPROVE (closes the "type the PIN by hand" bypass). */
        const val APPROVAL_WINDOW_MS = 15_000L
    }

    @Volatile private var windowState: ApprovalWindowMachine.State = ApprovalWindowMachine.State.Closed
    private val connected = java.util.concurrent.ConcurrentHashMap.newKeySet<String>()
    @Volatile private var advState: WatchAdvertisingMachine.State = WatchAdvertisingMachine.State.STOPPED

    private val executor = Executors.newSingleThreadExecutor()
    // WATCH-13: held from an APPROVE until its window closes, so SIGN and ECDH
    // are served even if the watch drops into ambient mode in between.
    private val approvalWakeLock: PowerManager.WakeLock by lazy {
        (getSystemService(Context.POWER_SERVICE) as PowerManager)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "WatchUnlock:approval")
            .apply { setReferenceCounted(false) }
    }
    private lateinit var receiveCounters: CounterStorage
    private lateinit var sendCounters: CounterStorage
    private lateinit var auth: RequestAuth
    private lateinit var gates: Gates
    private var gattServer: BluetoothGattServer? = null
    private var advertiser: BluetoothLeAdvertiser? = null
    // Write-then-read results (no INDICATE/NOTIFY). Written by the sign/ecdh
    // handlers, served by onCharacteristicReadRequest.
    @Volatile private var signResult: ByteArray? = null
    @Volatile private var ecdhResult: ByteArray? = null

    private var permsGrantedOnCreate = false

    override fun onCreate() {
        super.onCreate()
        receiveCounters = PrefsCounterStorage(this)
        sendCounters = PrefsCounterStorage(this)
        auth = RequestAuth(SessionKey.opener(), receiveCounters)
        gates = Gates(this)
        if (!hasNearbyPermissions()) {
            Log.w(TAG, "nearby permissions missing; stopping service until granted")
            stopSelf()
            return
        }
        permsGrantedOnCreate = true
        gates.onChange = {
            if (gates.paused) {
                stepWindow(ApprovalWindowMachine.Event.PauseOn)
            }
            updateAdvertising()
        }
        gates.start()
        PairingState.advertisingListener = { updateAdvertising() }
        Keys.ensureGenerated()
        startForegroundCompat()
    }

    private fun hasNearbyPermissions(): Boolean {
        if (android.os.Build.VERSION.SDK_INT < 31) return true
        return checkSelfPermission(android.Manifest.permission.BLUETOOTH_CONNECT) ==
            android.content.pm.PackageManager.PERMISSION_GRANTED &&
            checkSelfPermission(android.Manifest.permission.BLUETOOTH_ADVERTISE) ==
            android.content.pm.PackageManager.PERMISSION_GRANTED
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (!permsGrantedOnCreate) {
            stopSelf()
            return START_NOT_STICKY
        }
        when (intent?.action) {
            ACTION_SELFTEST -> executor.execute { SelfTest.run(this, gates) }
            else -> setupBle()
        }
        return START_STICKY
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onDestroy() {
        PairingState.advertisingListener = null
        stopBle()
        gates.stop()
        executor.shutdown()
        if (approvalWakeLock.isHeld) approvalWakeLock.release()
        super.onDestroy()
    }

    private fun startForegroundCompat() {
        val nm = getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
        val channel = NotificationChannel(
            "watchunlock",
            getString(R.string.notification_channel_name),
            NotificationManager.IMPORTANCE_MIN,
        ).apply {
            setShowBadge(false)
            setSound(null, null)
            enableVibration(false)
        }
        nm.createNotificationChannel(channel)
        val pi = PendingIntent.getActivity(this, 0, Intent(this, MainActivity::class.java), PendingIntent.FLAG_IMMUTABLE)
        val notif = Notification.Builder(this, "watchunlock")
            .setContentTitle(getString(R.string.notification_title))
            .setSmallIcon(R.drawable.ic_stat_unlock)
            .setContentIntent(pi)
            .setOngoing(true)
            .build()
        startForeground(1, notif, ServiceInfo.FOREGROUND_SERVICE_TYPE_CONNECTED_DEVICE)
    }

    // ------------------------------------------------------------------ BLE

    private fun setupBle() {
        if (gattServer != null) { Log.i(TAG, "BLE already set up; skipping"); return }
        val btManager = getSystemService(Context.BLUETOOTH_SERVICE) as BluetoothManager
        val adapter: BluetoothAdapter? = btManager.adapter
        Log.i(TAG, "BLE adapter present=${adapter != null} enabled=${adapter?.isEnabled}") // log-ok: hardware state, not a name

        gattServer = btManager.openGattServer(this, gattCallback)
        val svc = buildService()
        val ok = gattServer?.addService(svc) ?: false
        Log.i(TAG, "addService -> $ok (${svc.characteristics.size} characteristics)")
        updateAdvertising()
        Log.i(TAG, "GATT server started, service=$SERVICE_UUID") // log-ok: the app's own fixed service UUID
    }

    private fun buildService(): BluetoothGattService {
        val svc = BluetoothGattService(SERVICE_UUID, BluetoothGattService.SERVICE_TYPE_PRIMARY)

        val publicKeys = BluetoothGattCharacteristic(CHAR_PUBLIC_KEYS, BluetoothGattCharacteristic.PROPERTY_READ, BluetoothGattCharacteristic.PERMISSION_READ)
        val status = BluetoothGattCharacteristic(CHAR_STATUS, BluetoothGattCharacteristic.PROPERTY_READ, BluetoothGattCharacteristic.PERMISSION_READ)
        val signReq = BluetoothGattCharacteristic(CHAR_SIGN_REQ, BluetoothGattCharacteristic.PROPERTY_WRITE, BluetoothGattCharacteristic.PERMISSION_WRITE)
        val signRsp = BluetoothGattCharacteristic(CHAR_SIGN_RSP, BluetoothGattCharacteristic.PROPERTY_READ, BluetoothGattCharacteristic.PERMISSION_READ)
        val ecdhReq = BluetoothGattCharacteristic(CHAR_ECDH_REQ, BluetoothGattCharacteristic.PROPERTY_WRITE, BluetoothGattCharacteristic.PERMISSION_WRITE)
        val ecdhRsp = BluetoothGattCharacteristic(CHAR_ECDH_RSP, BluetoothGattCharacteristic.PROPERTY_READ, BluetoothGattCharacteristic.PERMISSION_READ)

        svc.addCharacteristic(publicKeys)
        svc.addCharacteristic(status)
        svc.addCharacteristic(signReq)
        svc.addCharacteristic(signRsp)
        svc.addCharacteristic(ecdhReq)
        svc.addCharacteristic(ecdhRsp)
        return svc
    }

    /** Battery: advertise only while no Mac is connected AND either an unlock
     *  could succeed right now (paired + all gates pass + !paused) OR the
     *  pairing window is open (WATCH-8). */
    private fun updateAdvertising() {
        val isPaired = try { SessionKey.isPaired() } catch (_: Exception) { false }
        val isPairingWindowOpen = PairingState.windowOpen()
        val d = gates.decision()
        val prev = advState
        dispatchAdvertising(
            WatchAdvertisingMachine.Event.Evaluate(
                bleReady = gattServer != null,
                connectedCount = connected.size,
                pairingWindowOpen = isPairingWindowOpen,
                isPaired = isPaired,
                gatesAllowed = d.allowed,
            ),
        )
        if (prev != WatchAdvertisingMachine.State.STOPPED && advState == WatchAdvertisingMachine.State.STOPPED) {
            Log.i(TAG, "advertising paused reasons=${d.reasons} isPaired=$isPaired isPairing=$isPairingWindowOpen")
        }
    }

    @Synchronized
    private fun dispatchAdvertising(event: WatchAdvertisingMachine.Event) {
        val transition = WatchAdvertisingMachine.step(advState, event)
        advState = transition.state
        for (action in transition.actions) {
            when (action) {
                WatchAdvertisingMachine.Action.StartAdvertising -> performStartAdvertising()
                WatchAdvertisingMachine.Action.StopAdvertising -> performStopAdvertising()
            }
        }
    }

    private fun performStartAdvertising() {
        val adapter = (getSystemService(Context.BLUETOOTH_SERVICE) as BluetoothManager).adapter
        val bleAdvertiser = if (adapter != null && adapter.isEnabled) adapter.bluetoothLeAdvertiser else null
        if (bleAdvertiser == null) {
            Log.w(TAG, "BT disabled; not advertising")
            advState = WatchAdvertisingMachine.step(
                advState,
                WatchAdvertisingMachine.Event.StartFailed(alreadyStarted = false),
            ).state
            return
        }
        advertiser = bleAdvertiser
        // LOW_LATENCY (~100 ms): BALANCED made Mac reconnects 8.7 s p50 instead of 1.5 s (measured). MEDIUM TX.
        // Only runs while no Mac is connected (stopped on connect).
        val settings = AdvertiseSettings.Builder()
            .setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_LOW_LATENCY)
            .setTxPowerLevel(AdvertiseSettings.ADVERTISE_TX_POWER_MEDIUM)
            .setConnectable(true)
            .build()
        val data = AdvertiseData.Builder()
            .setIncludeDeviceName(false)
            .addServiceUuid(android.os.ParcelUuid(SERVICE_UUID))
            .build()
        bleAdvertiser.startAdvertising(settings, data, advertiseCallback)
    }

    private fun performStopAdvertising() {
        try { advertiser?.stopAdvertising(advertiseCallback) } catch (_: Exception) {}
        Log.i(TAG, "advertising stopped")
    }

    private fun stopBle() {
        dispatchAdvertising(WatchAdvertisingMachine.Event.ForceStop)
        try { gattServer?.clearServices() } catch (_: Exception) {}
        try { gattServer?.close() } catch (_: Exception) {}
        gattServer = null
    }

    private val advertiseCallback = object : AdvertiseCallback() {
        override fun onStartSuccess(settingsInEffect: AdvertiseSettings) {
            Log.i(TAG, "advertising started")
            dispatchAdvertising(WatchAdvertisingMachine.Event.StartSucceeded)
        }
        override fun onStartFailure(errorCode: Int) {
            Log.e(TAG, "advertising failed code=$errorCode")
            dispatchAdvertising(
                WatchAdvertisingMachine.Event.StartFailed(
                    alreadyStarted = errorCode == ADVERTISE_FAILED_ALREADY_STARTED,
                ),
            )
        }
    }

    private fun characteristic(uuid: UUID): BluetoothGattCharacteristic? {
        val svc = gattServer?.getService(SERVICE_UUID) ?: return null
        return svc.getCharacteristic(uuid)
    }

    private val gattCallback = object : BluetoothGattServerCallback() {

        override fun onConnectionStateChange(device: BluetoothDevice, status: Int, newState: Int) {
            Log.i(TAG, "conn status=$status state=$newState") // never the Mac's Bluetooth address (R-PRIV-1)
            // Battery: advertise only while no Mac is connected.
            if (newState == BluetoothProfile.STATE_CONNECTED) {
                connected.add(device.address)
                updateAdvertising()
            } else if (newState == BluetoothProfile.STATE_DISCONNECTED) {
                connected.remove(device.address)
                stepWindow(ApprovalWindowMachine.Event.LinkDropped)
                updateAdvertising()
            }
        }

        override fun onCharacteristicReadRequest(device: BluetoothDevice, requestId: Int, offset: Int, characteristic: BluetoothGattCharacteristic) {
            val framed: ByteArray? = when (characteristic.uuid) {
                // v2: no unauthenticated data; use the authenticated request types instead.
                CHAR_PUBLIC_KEYS, CHAR_STATUS -> Framing.legacyEncode(Framing.TYPE_ERROR, "auth:required".toByteArray())
                CHAR_SIGN_RSP -> signResult          // already framed in the write handler
                CHAR_ECDH_RSP -> ecdhResult          // already framed in the write handler
                else -> null
            }
            if (framed == null) {
                gattServer?.sendResponse(device, requestId, BluetoothGatt.GATT_FAILURE, 0, null)
            } else {
                gattServer?.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, offset, if (offset == 0) framed else framed.copyOfRange(offset, framed.size))
            }
        }

        override fun onCharacteristicWriteRequest(device: BluetoothDevice, requestId: Int, characteristic: BluetoothGattCharacteristic, preparedWrite: Boolean, responseNeeded: Boolean, offset: Int, value: ByteArray) {
            val isEcdhChar = characteristic.uuid == CHAR_ECDH_REQ
            fun reply(framed: ByteArray) { if (isEcdhChar) ecdhResult = framed else signResult = framed }
            fun ack() {
                if (!responseNeeded) return
                try { gattServer?.sendResponse(device, requestId, BluetoothGatt.GATT_SUCCESS, 0, null) }
                catch (e: Exception) { Log.w(TAG, "write ack failed") }
            }

            val framed = try {
                handleWrite(value)
            } catch (e: Exception) {
                // Last resort: no exception may escape the GATT request handler.
                Log.w(TAG, "write handler failed")
                Framing.legacyEncode(Framing.TYPE_ERROR, "internal:${e.javaClass.simpleName}".toByteArray())
            }
            reply(framed)
            ack()
        }
    }

    /** Parses and serves one write. Malformed frames get the legacy unauthenticated
     *  ERROR "bad-frame"; any other failure gets an encrypted internal error. */
    private fun handleWrite(value: ByteArray): ByteArray {
        val frame = Framing.decode(value) ?: return Framing.legacyEncode(
            Framing.TYPE_ERROR, "bad-frame".toByteArray())
        return try {
            handle(frame)
        } catch (e: Exception) {
            Log.w(TAG, "request type=${frame.type} failed: internal error")
            try {
                authed(Framing.TYPE_ERROR, "internal:${e.javaClass.simpleName}".toByteArray(), frame)
            } catch (e2: Exception) {
                Log.w(TAG, "error reply failed: internal error")
                Framing.legacyEncode(Framing.TYPE_ERROR, "internal:${e2.javaClass.simpleName}".toByteArray())
            }
        }
    }

    /** Builds an encrypted v4 reply with K_w2m, saving its send counter before
     *  it leaves. The AAD names the request's counter, binding reply to request. */
    private fun authed(type: Int, payload: ByteArray, req: Framing.Frame): ByteArray {
        val sealer = SessionKey.sealer() ?: return unauthError("auth:not-paired", req)
        val counter = sendCounters.loadSend() + 1
        if (counter < 0) throw IllegalStateException("send counter exhausted")
        sendCounters.saveSend(counter)
        return Framing.encode(type, payload, counter, System.currentTimeMillis(), null, req.counter, sealer)
    }

    /** Unauthenticated v2-style error, for pairing frames and unpaired replies. */
    private fun unauthError(reason: String, req: Framing.Frame): ByteArray =
        Framing.legacyEncode(Framing.TYPE_ERROR, reason.toByteArray(), nonce = req.nonce)

    @Synchronized
    private fun stepWindow(event: ApprovalWindowMachine.Event): List<ApprovalWindowMachine.Action> {
        val res = ApprovalWindowMachine.step(windowState, event)
        windowState = res.state
        for (a in res.actions) when (a) {
            is ApprovalWindowMachine.Action.KeepAwake -> {
                val ms = (a.untilMs - System.currentTimeMillis()).coerceIn(1L, ApprovalWindowMachine.WINDOW_MS)
                approvalWakeLock.acquire(ms)   // times out by itself; never outlives the window
                Log.i(TAG, "wake lock held ms=$ms")
            }
            ApprovalWindowMachine.Action.AllowSleep -> {
                if (approvalWakeLock.isHeld) approvalWakeLock.release()
                Log.i(TAG, "wake lock released")
            }
            else -> Unit
        }
        return res.actions
    }

    private fun handle(f: Framing.Frame): ByteArray {
        // ---- pairing (unauthenticated v2-style frames; on-watch window + confirm)
        when (f.type) {
            Framing.TYPE_PAIR_HELLO -> {
                if (f.version != Framing.LEGACY_VERSION) return unauthError("auth:version", f)
                val reply = PairingState.onHello(this, String(f.plaintext ?: ByteArray(0), Charsets.UTF_8))
                    ?: return unauthError("pair:closed", f)
                Log.i(TAG, "PAIR_HELLO -> commitment")
                return Framing.legacyEncode(Framing.TYPE_PAIR_HELLO, reply, nonce = f.nonce)
            }
            Framing.TYPE_PAIR_KEY -> {
                val reveal = PairingState.onKey(this, f.plaintext ?: ByteArray(0)) ?: return unauthError("pair:closed", f)
                return Framing.legacyEncode(Framing.TYPE_PAIR_KEY, reveal, nonce = f.nonce)
            }
            Framing.TYPE_PAIR_FINISH -> {
                val st = PairingState.finishStatus()
                if (st == 1) {
                    val k = PairingState.takeConfirmedKey() ?: return unauthError("pair:closed", f)
                    // K_m2w is newly available: rebuild the request verifier.
                    auth = RequestAuth(SessionKey.opener(), receiveCounters)
                    val out = Framing.legacyEncode(Framing.TYPE_PAIR_FINISH, byteArrayOf(1), nonce = f.nonce,
                        mac = { PairingCrypto.hmacSha256(k, it) })
                    k.fill(0)
                    updateAdvertising()
                    return out
                }
                return Framing.legacyEncode(Framing.TYPE_PAIR_FINISH, byteArrayOf(st.toByte()), nonce = f.nonce)
            }
        }

        // ---- everything else must be authenticated and encrypted
        auth.check(f)?.let { reason ->
            Log.w(TAG, "REJECT unauthenticated type=${f.type} reason=$reason")
            // An ERROR reply is encrypted when the watch is paired.
            return authed(Framing.TYPE_ERROR, reason.toByteArray(), f)
        }
        val body = f.plaintext ?: return authed(Framing.TYPE_ERROR, "auth:decrypt".toByteArray(), f)
        if (f.type == Framing.TYPE_PING) return authed(Framing.TYPE_PING, ByteArray(0), f)
        if (f.type == Framing.TYPE_PUBLIC_KEYS) return authed(Framing.TYPE_PUBLIC_KEYS, publicKeysPayload(), f)

        val decision = gates.decision()
        val nowMs = System.currentTimeMillis()
        Log.i(TAG, "request type=${f.type} reasons=${decision.reasons} allowed=${decision.allowed}")

        return when (f.type) {
            Framing.TYPE_APPROVE -> {
                val rssi = body.getOrNull(0)?.toInt() ?: -127   // signed int8 dBm, measured by the Mac
                val actions = if (!decision.allowed) {
                    stepWindow(ApprovalWindowMachine.Event.ApproveRefused(decision.reasons))
                } else if (rssi < RSSI_MIN) {
                    Log.i(TAG, "APPROVE denied rssi=$rssi min=$RSSI_MIN")
                    stepWindow(ApprovalWindowMachine.Event.ApproveRefused(listOf("rssi($rssi<$RSSI_MIN)")))
                } else {
                    Log.i(TAG, "APPROVE ok rssi=$rssi")
                    stepWindow(ApprovalWindowMachine.Event.ApproveAllowed(nowMs))
                }
                val refused = actions.filterIsInstance<ApprovalWindowMachine.Action.ReplyRefused>().firstOrNull()
                if (refused != null) {
                    return authed(Framing.TYPE_ERROR, refused.reason.toByteArray(), f)
                }
                if (actions.contains(ApprovalWindowMachine.Action.PlayUnlockHaptic)) {
                    UnlockHaptic.play(this)
                }
                authed(Framing.TYPE_APPROVE, byteArrayOf(1), f)
            }
            Framing.TYPE_SIGN -> {
                val actions = stepWindow(
                    ApprovalWindowMachine.Event.SignOrEcdh(
                        nowMs,
                        ApprovalWindowMachine.GatesDecision(decision.allowed, decision.reasons),
                    ),
                )
                val refused = actions.filterIsInstance<ApprovalWindowMachine.Action.ReplyRefused>().firstOrNull()
                if (refused != null) {
                    Log.i(TAG, "SIGN denied reason=${refused.reason}")
                    return authed(Framing.TYPE_ERROR, refused.reason.toByteArray(), f)
                }
                val digest = body.copyOfRange(1, body.size)
                val t0 = System.nanoTime()
                val sig = Keys.signDigest(Keys.SIGN_ALIAS, digest)
                SessionKey.recordUnlocked(this, nowMs)
                val ms = (System.nanoTime() - t0) / 1_000_000
                Log.i(TAG, "SIGN ok bytes=${sig.size} duration=${ms}ms")
                authed(Framing.TYPE_SIGN, byteArrayOf(0) + sig, f)
            }
            Framing.TYPE_ECDH -> {
                val actions = stepWindow(
                    ApprovalWindowMachine.Event.SignOrEcdh(
                        nowMs,
                        ApprovalWindowMachine.GatesDecision(decision.allowed, decision.reasons),
                    ),
                )
                val refused = actions.filterIsInstance<ApprovalWindowMachine.Action.ReplyRefused>().firstOrNull()
                if (refused != null) {
                    Log.i(TAG, "ECDH denied reason=${refused.reason}")
                    return authed(Framing.TYPE_ERROR, refused.reason.toByteArray(), f)
                }
                val peer = body.copyOfRange(1, body.size)
                val t0 = System.nanoTime()
                val secret = Keys.ecdh(Keys.AGREE_ALIAS, peer)
                val ms = (System.nanoTime() - t0) / 1_000_000
                Log.i(TAG, "ECDH ok bytes=${secret.size} duration=${ms}ms")
                authed(Framing.TYPE_ECDH, byteArrayOf(0) + secret, f)
            }
            else -> authed(Framing.TYPE_ERROR, "unknown-type:${f.type}".toByteArray(), f)
        }
    }

    /** key-1 (login, SIGN) || key-2 (wrap, AGREE_KEY); both unlocked-device-required. */
    private fun publicKeysPayload(): ByteArray =
        Keys.publicKey(Keys.SIGN_ALIAS) + Keys.publicKey(Keys.AGREE_ALIAS)

    private fun statusPayload(): ByteArray {
        val s = gates.snapshot()
        return byteArrayOf(
            (s.onBody?.let { if (it) 1 else 0 } ?: 2).toByte(),
            (if (s.keyguardLocked) 1 else 0).toByte(),
            (if (s.bedtimeMode) 1 else 0).toByte(),
            (if (s.theaterMode) 1 else 0).toByte(),
            (if (s.batterySaver) 1 else 0).toByte(),
        )
    }
}
