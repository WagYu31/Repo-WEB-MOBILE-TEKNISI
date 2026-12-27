package com.loewix.sales_loewix

import android.Manifest
import android.app.AlarmManager
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.content.pm.ServiceInfo
import android.location.Location
import android.location.LocationListener
import android.location.LocationManager
import android.os.BatteryManager
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import androidx.core.content.ContextCompat
import org.json.JSONObject
import java.io.OutputStreamWriter
import java.net.HttpURLConnection
import java.net.URL
import java.util.Calendar
import java.util.Locale
import java.util.TimeZone
import java.util.concurrent.CountDownLatch
import java.util.concurrent.Executors
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicReference
import kotlin.math.abs

class LiveLocationService : Service(), LocationListener {

    companion object {
        const val PREFS_NAME = "loewix_sales_tracking_prefs"
        const val KEY_SALES_ID = "sales_id"
        const val KEY_ENABLED = "tracking_enabled"

        private const val CHANNEL_ID = "loewix_sales_sync_service"
        private const val ALERT_CHANNEL_ID = "loewix_sales_gps_status"
        private const val NOTIFICATION_ID = 901
        private const val ALERT_NOTIFICATION_ID = 902
        private const val UPDATE_URL = "https://sales.id-giti.com/modul-aplikasi-sales/update_sales_location.php"

        // Jam operasional pemantauan wajib: 06:00 s/d 20:00 WIB
        const val WORK_START_HOUR = 6
        const val WORK_END_HOUR = 20

        @Volatile
        private var lastPostedLocation: Location? = null

        @Volatile
        private var lastPostedTimeMs: Long = 0L

        fun isBetterLocation(incoming: Location, current: Location?): Boolean {
            if (incoming.latitude.isNaN() || incoming.longitude.isNaN()) return false
            if (abs(incoming.latitude) < 0.00001 && abs(incoming.longitude) < 0.00001) return false
            if (incoming.accuracy <= 0f) return false

            val now = System.currentTimeMillis()
            val ageMs = now - incoming.time
            if (current == null) {
                return incoming.accuracy <= 350f && ageMs <= 600_000L
            }
            if (ageMs > 300_000L) return false
            if (incoming.accuracy > 200f && current.accuracy <= 100f) return false

            val timeDelta = incoming.time - current.time
            if (timeDelta < -120_000L) return false

            // Tolak lompatan tidak masuk akal / teleport (>180 km/jam dalam <= 90 detik)
            if (timeDelta in 1L..90_000L) {
                val distM = current.distanceTo(incoming)
                val impliedKmh = (distM / (timeDelta / 1000.0)) * 3.6
                val snappingBackFromCoarse = current.accuracy > 100f && incoming.accuracy <= 30f
                if (distM > 500f && impliedKmh > 180.0 && !snappingBackFromCoarse) {
                    return false
                }
            }

            // Jangan biarkan sinyal NETWORK_PROVIDER kasar (>60m) menimpa fix GPS/fused akurat (<=30m)
            val isIncomingNetwork = incoming.provider == LocationManager.NETWORK_PROVIDER
            val isCurrentPrecise = current.accuracy <= 30f && current.provider != LocationManager.NETWORK_PROVIDER
            if (isIncomingNetwork && isCurrentPrecise && incoming.accuracy > 60f && timeDelta < 120_000L) {
                return false
            }

            val accuracyDelta = incoming.accuracy - current.accuracy
            val isMoreAccurate = accuracyDelta <= 0f
            val isSignificantlyLessAccurate = accuracyDelta > 50f || (incoming.accuracy > 80f && current.accuracy <= 30f)
            val isNewer = timeDelta > 0L
            val isSignificantlyNewer = timeDelta > 120_000L

            if (isMoreAccurate && isNewer) return true
            if (isNewer && !isSignificantlyLessAccurate) return true
            if (isSignificantlyNewer && incoming.accuracy <= 120f) return true
            return false
        }

        private fun isTeleportJump(incoming: Location, prev: Location, elapsedMs: Long): Boolean {
            if (elapsedMs !in 1L..120_000L) return false
            val distM = prev.distanceTo(incoming)
            if (distM <= 500f) return false
            val impliedKmh = (distM / (elapsedMs / 1000.0)) * 3.6
            val snappingBackFromCoarse = prev.accuracy > 100f && incoming.accuracy <= 30f
            return impliedKmh > 180.0 && !snappingBackFromCoarse
        }

        fun isWithinWorkingHours(): Boolean {
            val cal = Calendar.getInstance(TimeZone.getTimeZone("Asia/Jakarta"))
            val hour = cal.get(Calendar.HOUR_OF_DAY)
            return hour in WORK_START_HOUR until WORK_END_HOUR
        }

        fun getSavedSalesId(context: Context): String? {
            val prefs = context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
            val enabled = prefs.getBoolean(KEY_ENABLED, false)
            val directId = prefs.getString(KEY_SALES_ID, null)?.trim()
            if (enabled && !directId.isNullOrEmpty() && directId != "0") {
                return directId
            }
            // Fallback ke SharedPreferences Flutter (sales_id disimpan sebagai Long oleh shared_preferences)
            val flutterPrefs = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            return try {
                val idLong = flutterPrefs.getLong("flutter.sales_id", -1L)
                if (idLong > 0L) idLong.toString() else null
            } catch (_: Throwable) {
                val idStr = flutterPrefs.getString("flutter.sales_id", null)?.trim()
                if (!idStr.isNullOrEmpty() && idStr != "0") idStr else null
            }
        }

        fun saveTrackingState(context: Context, salesId: String?, enabled: Boolean) {
            context.getSharedPreferences(PREFS_NAME, Context.MODE_PRIVATE)
                .edit()
                .putString(KEY_SALES_ID, salesId ?: "")
                .putBoolean(KEY_ENABLED, enabled)
                .apply()
        }

        fun hasForegroundLocationPermission(context: Context): Boolean {
            val fine = ContextCompat.checkSelfPermission(context, Manifest.permission.ACCESS_FINE_LOCATION) == PackageManager.PERMISSION_GRANTED
            val coarse = ContextCompat.checkSelfPermission(context, Manifest.permission.ACCESS_COARSE_LOCATION) == PackageManager.PERMISSION_GRANTED
            return fine || coarse
        }

        fun hasBackgroundLocationPermission(context: Context): Boolean {
            if (!hasForegroundLocationPermission(context)) return false
            return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                ContextCompat.checkSelfPermission(context, Manifest.permission.ACCESS_BACKGROUND_LOCATION) == PackageManager.PERMISSION_GRANTED
            } else {
                true
            }
        }

        fun isLocationProviderEnabled(context: Context): Boolean {
            val lm = context.getSystemService(Context.LOCATION_SERVICE) as? LocationManager ?: return false
            return try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    lm.isLocationEnabled
                } else {
                    lm.isProviderEnabled(LocationManager.GPS_PROVIDER) || lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER)
                }
            } catch (_: Throwable) {
                false
            }
        }

        fun startOrSchedule(context: Context, fromBackground: Boolean = false) {
            val salesId = getSavedSalesId(context)
            if (salesId.isNullOrEmpty()) {
                cancelWatchdogAlarms(context)
                return
            }

            scheduleNextCheckAlarm(context)

            if (!isWithinWorkingHours()) {
                dismissGpsOffWarning(context)
                try {
                    context.stopService(Intent(context, LiveLocationService::class.java))
                } catch (_: Throwable) {}
                return
            }

            val canStart = if (fromBackground) {
                hasBackgroundLocationPermission(context)
            } else {
                hasForegroundLocationPermission(context)
            }
            if (!canStart) return

            try {
                val intent = Intent(context, LiveLocationService::class.java)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    context.startForegroundService(intent)
                } else {
                    context.startService(intent)
                }
            } catch (_: Throwable) {
                // Jika Android 12+ menolak startForegroundService di background,
                // TrackingScheduleReceiver tetap mengirim lokasi lewat sendDirectBackgroundPing()
            }
        }

        fun sendDirectBackgroundPing(context: Context) {
            val salesId = getSavedSalesId(context) ?: return
            if (!isWithinWorkingHours()) {
                dismissGpsOffWarning(context)
                return
            }

            val bm = context.getSystemService(Context.BATTERY_SERVICE) as? BatteryManager
            val batPct = bm?.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY)

            if (!isLocationProviderEnabled(context) || !hasForegroundLocationPermission(context)) {
                showGpsOffWarning(context)
                postJsonSync(JSONObject().apply {
                    put("sales_id", salesId)
                    put("gps_disabled", 1)
                    if (batPct != null && batPct in 0..100) put("battery", batPct.toString())
                })
                return
            }

            dismissGpsOffWarning(context)

            val nowMs = System.currentTimeMillis()
            if ((nowMs - lastPostedTimeMs) < 35_000L) {
                return
            }

            val lm = context.getSystemService(Context.LOCATION_SERVICE) as? LocationManager ?: return
            var freshLoc: Location? = null

            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                val providers = mutableListOf<String>()
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && lm.allProviders.contains("fused")) {
                    providers.add("fused")
                }
                if (lm.allProviders.contains(LocationManager.GPS_PROVIDER)) {
                    providers.add(LocationManager.GPS_PROVIDER)
                }
                if (lm.allProviders.contains(LocationManager.NETWORK_PROVIDER)) {
                    providers.add(LocationManager.NETWORK_PROVIDER)
                }
                for (prov in providers) {
                    try {
                        if (!lm.isProviderEnabled(prov) && prov != "fused") continue
                        val latch = CountDownLatch(1)
                        val ref = AtomicReference<Location?>(null)
                        @Suppress("MissingPermission")
                        lm.getCurrentLocation(prov, null, ContextCompat.getMainExecutor(context)) { loc ->
                            ref.set(loc)
                            latch.countDown()
                        }
                        latch.await(4500L, TimeUnit.MILLISECONDS)
                        val got = ref.get()
                        if (got != null && isBetterLocation(got, freshLoc)) {
                            freshLoc = got
                            if (got.accuracy <= 50f) break
                        }
                    } catch (_: Throwable) {}
                }
            }

            if (freshLoc == null || freshLoc.accuracy > 65f) {
                val allProvs = listOf("fused", LocationManager.GPS_PROVIDER, LocationManager.NETWORK_PROVIDER, LocationManager.PASSIVE_PROVIDER)
                for (prov in allProvs) {
                    try {
                        if (!lm.allProviders.contains(prov)) continue
                        @Suppress("MissingPermission")
                        val loc = lm.getLastKnownLocation(prov)
                        if (loc != null && isBetterLocation(loc, freshLoc)) {
                            freshLoc = loc
                        }
                    } catch (_: Throwable) {}
                }
            }

            val chosenRaw = freshLoc ?: return
            val prevPosted = lastPostedLocation
            val chosen = if (prevPosted != null) {
                val elapsedMs = nowMs - lastPostedTimeMs
                if (isTeleportJump(chosenRaw, prevPosted, elapsedMs)) {
                    return
                }
                if (chosenRaw.accuracy > 150f && prevPosted.accuracy <= 100f && elapsedMs <= 1_800_000L) {
                    prevPosted
                } else {
                    chosenRaw
                }
            } else {
                chosenRaw
            }

            lastPostedLocation = chosen
            lastPostedTimeMs = System.currentTimeMillis()

            val isMock = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                chosen.isMock
            } else {
                @Suppress("DEPRECATION")
                chosen.isFromMockProvider
            }
            val speedKmh = if (chosen.hasSpeed()) (chosen.speed * 3.6f) else 0f
            val heading = if (chosen.hasBearing()) chosen.bearing else 0f

            postJsonSync(JSONObject().apply {
                put("sales_id", salesId)
                put("latitude", chosen.latitude.toString())
                put("longitude", chosen.longitude.toString())
                put("accuracy", String.format(Locale.US, "%.1f", chosen.accuracy))
                put("speed", String.format(Locale.US, "%.1f", speedKmh))
                put("heading", String.format(Locale.US, "%.1f", heading))
                put("is_mock", if (isMock) 1 else 0)
                put("gps_disabled", 0)
                if (batPct != null && batPct in 0..100) {
                    put("battery", batPct.toString())
                }
            })
        }

        fun postJsonSync(payload: JSONObject) {
            var conn: HttpURLConnection? = null
            try {
                conn = (URL(UPDATE_URL).openConnection() as HttpURLConnection).apply {
                    requestMethod = "POST"
                    connectTimeout = 9_000
                    readTimeout = 9_000
                    doOutput = true
                    setRequestProperty("Content-Type", "application/json; charset=UTF-8")
                }
                OutputStreamWriter(conn.outputStream, Charsets.UTF_8).use { writer ->
                    writer.write(payload.toString())
                    writer.flush()
                }
                conn.responseCode
            } catch (_: Throwable) {
            } finally {
                conn?.disconnect()
            }
        }

        fun showGpsOffWarning(context: Context) {
            try {
                val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    val ch = NotificationChannel(
                        ALERT_CHANNEL_ID,
                        "Status Layanan Lokasi Sales",
                        NotificationManager.IMPORTANCE_HIGH
                    ).apply {
                        description = "Pemberitahuan agar absensi kunjungan dan pelacakan lokasi tetap aktif"
                        enableVibration(true)
                    }
                    nm.createNotificationChannel(ch)
                }
                val openIntent = Intent(context, MainActivity::class.java).apply {
                    flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
                }
                val piFlags = PendingIntent.FLAG_UPDATE_CURRENT or
                    (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)
                val contentPi = PendingIntent.getActivity(context, 902, openIntent, piFlags)

                val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                    Notification.Builder(context, ALERT_CHANNEL_ID)
                } else {
                    @Suppress("DEPRECATION")
                    Notification.Builder(context)
                }
                nm.notify(
                    ALERT_NOTIFICATION_ID,
                    builder
                        .setContentTitle("Layanan Lokasi (GPS) Nonaktif")
                        .setContentText("Aktifkan kembali GPS agar kunjungan & rute sales berfungsi normal.")
                        .setSmallIcon(R.mipmap.ic_launcher)
                        .setContentIntent(contentPi)
                        .setOngoing(true)
                        .build()
                )
            } catch (_: Throwable) {}
        }

        fun dismissGpsOffWarning(context: Context) {
            try {
                val nm = context.getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
                nm.cancel(ALERT_NOTIFICATION_ID)
            } catch (_: Throwable) {}
        }

        fun stopAll(context: Context) {
            saveTrackingState(context, "", false)
            cancelWatchdogAlarms(context)
            dismissGpsOffWarning(context)
            try {
                context.stopService(Intent(context, LiveLocationService::class.java))
            } catch (_: Throwable) {}
        }

        fun scheduleNextCheckAlarm(context: Context, delayMsOverride: Long? = null) {
            val am = context.getSystemService(Context.ALARM_SERVICE) as? AlarmManager ?: return
            val intent = Intent(context, TrackingScheduleReceiver::class.java).apply {
                action = TrackingScheduleReceiver.ACTION_CHECK_TRACKING
            }
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)
            val pi = PendingIntent.getBroadcast(context, 9001, intent, flags)

            val nowWib = Calendar.getInstance(TimeZone.getTimeZone("Asia/Jakarta"))
            val hour = nowWib.get(Calendar.HOUR_OF_DAY)

            val triggerAtMillis: Long = if (hour in WORK_START_HOUR until WORK_END_HOUR) {
                System.currentTimeMillis() + (delayMsOverride ?: 70_000L)
            } else {
                val nextStart = Calendar.getInstance(TimeZone.getTimeZone("Asia/Jakarta")).apply {
                    if (hour >= WORK_END_HOUR) {
                        add(Calendar.DAY_OF_YEAR, 1)
                    }
                    set(Calendar.HOUR_OF_DAY, WORK_START_HOUR)
                    set(Calendar.MINUTE, 0)
                    set(Calendar.SECOND, 5)
                    set(Calendar.MILLISECOND, 0)
                }
                nextStart.timeInMillis
            }

            try {
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                    am.setExactAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, triggerAtMillis, pi)
                } else {
                    am.setExact(AlarmManager.RTC_WAKEUP, triggerAtMillis, pi)
                }
            } catch (_: Throwable) {
                try {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                        am.setAndAllowWhileIdle(AlarmManager.RTC_WAKEUP, triggerAtMillis, pi)
                    } else {
                        am.set(AlarmManager.RTC_WAKEUP, triggerAtMillis, pi)
                    }
                } catch (_: Throwable) {}
            }
        }

        private fun cancelWatchdogAlarms(context: Context) {
            val am = context.getSystemService(Context.ALARM_SERVICE) as? AlarmManager ?: return
            val intent = Intent(context, TrackingScheduleReceiver::class.java).apply {
                action = TrackingScheduleReceiver.ACTION_CHECK_TRACKING
            }
            val flags = PendingIntent.FLAG_NO_CREATE or
                (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)
            val pi = PendingIntent.getBroadcast(context, 9001, intent, flags)
            if (pi != null) {
                am.cancel(pi)
                pi.cancel()
            }
        }
    }

    private val mainHandler = Handler(Looper.getMainLooper())
    private val ioExecutor = Executors.newSingleThreadExecutor()
    private var locationManager: LocationManager? = null
    private var wakeLock: PowerManager.WakeLock? = null
    private var bestLocation: Location? = null
    private var lastSentTimeMs: Long = 0L
    private var lastSentLocation: Location? = null
    private var listenersRegistered = false

    private val heartbeatRunnable = object : Runnable {
        override fun run() {
            val salesId = getSavedSalesId(this@LiveLocationService)
            if (salesId.isNullOrEmpty() || !isWithinWorkingHours() || !hasForegroundLocationPermission(this@LiveLocationService)) {
                scheduleNextCheckAlarm(this@LiveLocationService)
                stopSelfCleanly()
                return
            }

            scheduleNextCheckAlarm(this@LiveLocationService)

            if (!isLocationProviderEnabled(this@LiveLocationService)) {
                showGpsOffWarning(this@LiveLocationService)
                val bm = getSystemService(Context.BATTERY_SERVICE) as? BatteryManager
                val batPct = bm?.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY)
                ioExecutor.execute {
                    postJsonSync(JSONObject().apply {
                        put("sales_id", salesId)
                        put("gps_disabled", 1)
                        if (batPct != null && batPct in 0..100) put("battery", batPct.toString())
                    })
                }
                mainHandler.postDelayed(this, 25_000L)
                return
            }

            dismissGpsOffWarning(this@LiveLocationService)
            ensureLocationListeners()

            val candidate = pickBestAvailableLocation()
            if (candidate != null) {
                postLocationAsync(salesId, candidate, forceHeartbeat = true)
            }

            mainHandler.postDelayed(this, 25_000L)
        }
    }

    override fun onCreate() {
        super.onCreate()
        createNotificationChannel()
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        val salesId = getSavedSalesId(this)
        if (salesId.isNullOrEmpty() || !hasForegroundLocationPermission(this) || !isWithinWorkingHours()) {
            scheduleNextCheckAlarm(this)
            stopSelfCleanly()
            return START_NOT_STICKY
        }

        try {
            val notification = buildNotification()
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_LOCATION)
            } else {
                startForeground(NOTIFICATION_ID, notification)
            }
        } catch (_: Throwable) {
            stopSelf()
            return START_NOT_STICKY
        }

        acquirePartialWakeLock()
        ensureLocationListeners()
        scheduleNextCheckAlarm(this)

        mainHandler.removeCallbacks(heartbeatRunnable)
        mainHandler.post(heartbeatRunnable)

        return START_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        val salesId = getSavedSalesId(this)
        if (!salesId.isNullOrEmpty() && isWithinWorkingHours()) {
            scheduleNextCheckAlarm(applicationContext, delayMsOverride = 3_000L)
            val am = getSystemService(Context.ALARM_SERVICE) as? AlarmManager
            val restartIntent = Intent(applicationContext, TrackingScheduleReceiver::class.java).apply {
                action = TrackingScheduleReceiver.ACTION_CHECK_TRACKING
            }
            val flags = PendingIntent.FLAG_ONE_SHOT or
                (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)
            val pi = PendingIntent.getBroadcast(applicationContext, 9002, restartIntent, flags)
            if (am != null) {
                try {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                        am.setExactAndAllowWhileIdle(AlarmManager.ELAPSED_REALTIME_WAKEUP, SystemClock.elapsedRealtime() + 3_000L, pi)
                    } else {
                        am.set(AlarmManager.ELAPSED_REALTIME_WAKEUP, SystemClock.elapsedRealtime() + 3_000L, pi)
                    }
                } catch (_: Throwable) {}
            }
        }
        super.onTaskRemoved(rootIntent)
    }

    override fun onDestroy() {
        mainHandler.removeCallbacks(heartbeatRunnable)
        removeLocationListeners()
        releaseWakeLock()
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onLocationChanged(location: Location) {
        if (!isWithinWorkingHours()) {
            scheduleNextCheckAlarm(this)
            stopSelfCleanly()
            return
        }
        dismissGpsOffWarning(this)
        updateBestLocation(location)
        val salesId = getSavedSalesId(this) ?: return
        val chosen = bestLocation ?: location
        postLocationAsync(salesId, chosen, forceHeartbeat = false)
    }

    @Deprecated("Deprecated in Java")
    override fun onStatusChanged(provider: String?, status: Int, extras: Bundle?) {}
    override fun onProviderEnabled(provider: String) {
        dismissGpsOffWarning(this)
    }
    override fun onProviderDisabled(provider: String) {
        if (isWithinWorkingHours() && !isLocationProviderEnabled(this)) {
            showGpsOffWarning(this)
        }
    }

    private fun updateBestLocation(incoming: Location) {
        if (isBetterLocation(incoming, bestLocation)) {
            bestLocation = incoming
        }
    }

    private fun pickBestAvailableLocation(): Location? {
        val lm = locationManager ?: (getSystemService(Context.LOCATION_SERVICE) as? LocationManager) ?: return bestLocation
        var candidate: Location? = bestLocation
        for (provider in listOf("fused", LocationManager.GPS_PROVIDER, LocationManager.NETWORK_PROVIDER, LocationManager.PASSIVE_PROVIDER)) {
            try {
                if (!lm.allProviders.contains(provider)) continue
                if (hasForegroundLocationPermission(this)) {
                    @Suppress("MissingPermission")
                    val loc = lm.getLastKnownLocation(provider)
                    if (loc != null && isBetterLocation(loc, candidate)) {
                        candidate = loc
                    }
                }
            } catch (_: Throwable) {}
        }
        if (candidate != null) bestLocation = candidate
        return candidate
    }

    private fun ensureLocationListeners() {
        if (listenersRegistered || !hasForegroundLocationPermission(this)) return
        val lm = (getSystemService(Context.LOCATION_SERVICE) as? LocationManager) ?: return
        locationManager = lm
        var fusedRegistered = false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            try {
                @Suppress("MissingPermission")
                if (lm.allProviders.contains("fused")) {
                    lm.requestLocationUpdates("fused", 15_000L, 10f, this, Looper.getMainLooper())
                    fusedRegistered = true
                }
            } catch (_: Throwable) {}
        }
        try {
            @Suppress("MissingPermission")
            if (lm.allProviders.contains(LocationManager.GPS_PROVIDER)) {
                lm.requestLocationUpdates(LocationManager.GPS_PROVIDER, 15_000L, 12f, this, Looper.getMainLooper())
            }
        } catch (_: Throwable) {}
        if (!fusedRegistered) {
            try {
                @Suppress("MissingPermission")
                if (lm.allProviders.contains(LocationManager.NETWORK_PROVIDER)) {
                    lm.requestLocationUpdates(LocationManager.NETWORK_PROVIDER, 25_000L, 25f, this, Looper.getMainLooper())
                }
            } catch (_: Throwable) {}
        }
        listenersRegistered = true
    }

    private fun removeLocationListeners() {
        if (!listenersRegistered) return
        try {
            locationManager?.removeUpdates(this)
        } catch (_: Throwable) {}
        listenersRegistered = false
    }

    private fun postLocationAsync(salesId: String, location: Location, forceHeartbeat: Boolean) {
        val now = System.currentTimeMillis()
        val prevLoc = lastSentLocation ?: lastPostedLocation
        val prevTime = maxOf(lastSentTimeMs, lastPostedTimeMs)

        if (prevLoc != null && isTeleportJump(location, prevLoc, now - prevTime)) {
            return
        }

        val toSend = if (prevLoc != null && location.accuracy > 150f && prevLoc.accuracy <= 100f && (now - prevTime) <= 1_800_000L) {
            if (!forceHeartbeat) return
            prevLoc
        } else {
            location
        }

        if (!forceHeartbeat && prevLoc != null) {
            val movedMeters = prevLoc.distanceTo(toSend)
            val elapsedSec = (now - prevTime) / 1000L
            if (movedMeters < 10f && elapsedSec < 18L) {
                return
            }
        }
        if (forceHeartbeat && (now - prevTime) < 18_000L) {
            return
        }

        lastSentTimeMs = now
        lastSentLocation = toSend
        lastPostedTimeMs = now
        lastPostedLocation = toSend

        val isMock = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            toSend.isMock
        } else {
            @Suppress("DEPRECATION")
            toSend.isFromMockProvider
        }
        val speedKmh = if (toSend.hasSpeed()) (toSend.speed * 3.6f) else 0f
        val heading = if (toSend.hasBearing()) toSend.bearing else 0f
        val bm = getSystemService(Context.BATTERY_SERVICE) as? BatteryManager
        val batPct = bm?.getIntProperty(BatteryManager.BATTERY_PROPERTY_CAPACITY)

        ioExecutor.execute {
            postJsonSync(JSONObject().apply {
                put("sales_id", salesId)
                put("latitude", toSend.latitude.toString())
                put("longitude", toSend.longitude.toString())
                put("accuracy", String.format(Locale.US, "%.1f", toSend.accuracy))
                put("speed", String.format(Locale.US, "%.1f", speedKmh))
                put("heading", String.format(Locale.US, "%.1f", heading))
                put("is_mock", if (isMock) 1 else 0)
                put("gps_disabled", 0)
                if (batPct != null && batPct in 0..100) {
                    put("battery", batPct.toString())
                }
            })
        }
    }

    private fun acquirePartialWakeLock() {
        if (wakeLock?.isHeld == true) return
        try {
            val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager ?: return
            wakeLock = pm.newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "LoewixSales::LiveGpsWakeLock").apply {
                setReferenceCounted(false)
                acquire(14 * 60 * 60 * 1000L)
            }
        } catch (_: Throwable) {}
    }

    private fun releaseWakeLock() {
        try {
            if (wakeLock?.isHeld == true) {
                wakeLock?.release()
            }
        } catch (_: Throwable) {}
        wakeLock = null
    }

    private fun stopSelfCleanly() {
        removeLocationListeners()
        releaseWakeLock()
        try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.N) {
                stopForeground(STOP_FOREGROUND_REMOVE)
            } else {
                @Suppress("DEPRECATION")
                stopForeground(true)
            }
        } catch (_: Throwable) {}
        stopSelf()
    }

    private fun createNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = getSystemService(Context.NOTIFICATION_SERVICE) as? NotificationManager ?: return
            val channel = NotificationChannel(
                CHANNEL_ID,
                "Sinkronisasi Kunjungan & Lokasi Sales",
                NotificationManager.IMPORTANCE_LOW
            ).apply {
                description = "Menjaga koneksi jadwal kunjungan & pelacakan GPS sales tetap lancar"
                setShowBadge(false)
            }
            nm.createNotificationChannel(channel)
        }
    }

    private fun buildNotification(): Notification {
        val openIntent = Intent(this, MainActivity::class.java).apply {
            flags = Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP
        }
        val piFlags = PendingIntent.FLAG_UPDATE_CURRENT or
            (if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) PendingIntent.FLAG_IMMUTABLE else 0)
        val contentPi = PendingIntent.getActivity(this, 0, openIntent, piFlags)

        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }

        return builder
            .setContentTitle("Loewix Sales Terhubung")
            .setContentText("Sinkronisasi kunjungan & lokasi GPS aktif")
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentIntent(contentPi)
            .setOngoing(true)
            .build()
    }
}
