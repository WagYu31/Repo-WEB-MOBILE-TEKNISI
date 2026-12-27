package com.loewix.sales_loewix

import android.content.Context
import android.content.Intent
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.net.Uri
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import android.view.WindowManager
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import kotlin.math.abs
import kotlin.math.atan2

class MainActivity : FlutterActivity() {
    private val CHANNEL = "com.loewix.sales/live_tracking"
    private val COMPASS_CHANNEL = "com.loewix.sales/compass"

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "startTracking" -> {
                        val salesId = call.argument<String>("salesId")?.trim() ?: ""
                        if (salesId.isNotEmpty() && salesId != "0") {
                            LiveLocationService.saveTrackingState(applicationContext, salesId, true)
                            LiveLocationService.startOrSchedule(applicationContext, fromBackground = false)
                            result.success(true)
                        } else {
                            result.success(false)
                        }
                    }
                    "stopTracking" -> {
                        LiveLocationService.stopAll(applicationContext)
                        result.success(true)
                    }
                    "isIgnoringBatteryOptimizations" -> {
                        val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
                        val ignoring = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M && pm != null) {
                            pm.isIgnoringBatteryOptimizations(packageName)
                        } else {
                            true
                        }
                        result.success(ignoring)
                    }
                    "requestIgnoreBatteryOptimizations" -> {
                        try {
                            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                                val pm = getSystemService(Context.POWER_SERVICE) as? PowerManager
                                if (pm != null && !pm.isIgnoringBatteryOptimizations(packageName)) {
                                    val intent = Intent(Settings.ACTION_REQUEST_IGNORE_BATTERY_OPTIMIZATIONS).apply {
                                        data = Uri.parse("package:$packageName")
                                    }
                                    startActivity(intent)
                                }
                            }
                            result.success(true)
                        } catch (_: Throwable) {
                            try {
                                startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS))
                            } catch (_: Throwable) {}
                            result.success(false)
                        }
                    }
                    "isLocationEnabled" -> {
                        result.success(LiveLocationService.isLocationProviderEnabled(applicationContext))
                    }
                    "setKeepScreenOn" -> {
                        val keepOn = call.argument<Boolean>("enabled") ?: false
                        runOnUiThread {
                            if (keepOn) {
                                window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            } else {
                                window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                            }
                        }
                        result.success(true)
                    }
                    else -> result.notImplemented()
                }
            }

        // Native Fused Compass Stream (Rotation Vector + Accel/Mag fallback)
        // Tilt-compensated: works seamlessly both flat in hand & mounted vertically on motorcycle
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, COMPASS_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                private var sensorManager: SensorManager? = null
                private var listener: SensorEventListener? = null

                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    val sm = getSystemService(Context.SENSOR_SERVICE) as? SensorManager ?: return
                    sensorManager = sm

                    val rotSensor = sm.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)
                    val accelSensor = sm.getDefaultSensor(Sensor.TYPE_ACCELEROMETER)
                    val magSensor = sm.getDefaultSensor(Sensor.TYPE_MAGNETIC_FIELD)

                    val rotMatrix = FloatArray(9)
                    val accelValues = FloatArray(3)
                    val magValues = FloatArray(3)
                    var hasAccel = false
                    var hasMag = false
                    var smoothAzimuth: Double? = null
                    var lastEmitMs = 0L

                    fun emitFromMatrix(r: FloatArray) {
                        val now = System.currentTimeMillis()
                        if (now - lastEmitMs < 40L) return

                        // Column 1 (R[1], R[4], R[7]) = device +Y (top edge) in world (East, North, Up)
                        // Neg Column 2 (-R[2], -R[5]) = device -Z (back camera) in world (East, North)
                        val upY = r[7].toDouble()
                        val east: Double
                        val north: Double
                        if (abs(upY) > 0.82) {
                            // Phone held vertically (e.g. handlebar mount): use back-camera forward axis
                            east = -r[2].toDouble()
                            north = -r[5].toDouble()
                        } else {
                            // Phone held flat or comfortably tilted: use top edge axis
                            east = r[1].toDouble()
                            north = r[4].toDouble()
                        }

                        if (abs(east) < 1e-4 && abs(north) < 1e-4) return
                        val rawDeg = ((Math.toDegrees(atan2(east, north)) % 360.0) + 360.0) % 360.0

                        val smoothed = if (smoothAzimuth == null) {
                            rawDeg
                        } else {
                            var diff = rawDeg - smoothAzimuth!!
                            while (diff > 180.0) diff -= 360.0
                            while (diff < -180.0) diff += 360.0
                            ((smoothAzimuth!! + diff * 0.28) % 360.0 + 360.0) % 360.0
                        }
                        smoothAzimuth = smoothed
                        lastEmitMs = now
                        runOnUiThread {
                            events?.success(smoothed)
                        }
                    }

                    val sel = object : SensorEventListener {
                        override fun onSensorChanged(event: SensorEvent) {
                            when (event.sensor.type) {
                                Sensor.TYPE_ROTATION_VECTOR -> {
                                    SensorManager.getRotationMatrixFromVector(rotMatrix, event.values)
                                    emitFromMatrix(rotMatrix)
                                }
                                Sensor.TYPE_ACCELEROMETER -> {
                                    System.arraycopy(event.values, 0, accelValues, 0, 3)
                                    hasAccel = true
                                    if (hasMag && SensorManager.getRotationMatrix(rotMatrix, null, accelValues, magValues)) {
                                        emitFromMatrix(rotMatrix)
                                    }
                                }
                                Sensor.TYPE_MAGNETIC_FIELD -> {
                                    System.arraycopy(event.values, 0, magValues, 0, 3)
                                    hasMag = true
                                    if (hasAccel && SensorManager.getRotationMatrix(rotMatrix, null, accelValues, magValues)) {
                                        emitFromMatrix(rotMatrix)
                                    }
                                }
                            }
                        }

                        override fun onAccuracyChanged(sensor: Sensor?, accuracy: Int) {}
                    }

                    listener = sel
                    if (rotSensor != null) {
                        sm.registerListener(sel, rotSensor, SensorManager.SENSOR_DELAY_UI)
                    } else if (accelSensor != null && magSensor != null) {
                        sm.registerListener(sel, accelSensor, SensorManager.SENSOR_DELAY_UI)
                        sm.registerListener(sel, magSensor, SensorManager.SENSOR_DELAY_UI)
                    }
                }

                override fun onCancel(arguments: Any?) {
                    listener?.let { sensorManager?.unregisterListener(it) }
                    listener = null
                    sensorManager = null
                }
            })
    }
}
