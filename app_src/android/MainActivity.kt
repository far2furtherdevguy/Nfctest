package com.touchshare.customnfc

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.location.LocationManager
import android.os.Build
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {
    private var sink: EventChannel.EventSink? = null
    private var engine: CustomNfcEngine? = null
    private var pendingPerm: MethodChannel.Result? = null
    private val permCode = 4711

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger

        EventChannel(messenger, "custom_nfc/events").setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    sink = events
                }

                override fun onCancel(arguments: Any?) {
                    sink = null
                }
            }
        )

        MethodChannel(messenger, "custom_nfc/control").setMethodCallHandler { call, result ->
            when (call.method) {
                "requestPermissions" -> requestPerms(result)
                "start" -> {
                    val wantUltra = call.argument<Boolean>("ultrasound") ?: true
                    engine?.stop()
                    val e = CustomNfcEngine(this) { m -> sink?.success(m) }
                    engine = e
                    val micOk = granted(Manifest.permission.RECORD_AUDIO)
                    val res = e.start(wantUltra && micOk)
                    if (!wantUltra) {
                        // nothing to warn about
                    } else if (!micOk) {
                        sink?.success(
                            mapOf(
                                "type" to "state", "key" to "mic", "ok" to false,
                                "msg" to "Microphone permission denied - ultrasound off"
                            )
                        )
                    }
                    if (Build.VERSION.SDK_INT < 31 && !locationOn()) {
                        sink?.success(
                            mapOf(
                                "type" to "state", "key" to "loc", "ok" to false,
                                "msg" to "Location is OFF - turn it on or Android hides nearby Bluetooth devices"
                            )
                        )
                    }
                    result.success(res)
                }
                "stop" -> {
                    engine?.stop()
                    engine = null
                    result.success(true)
                }
                "manualTap" -> {
                    engine?.manualTap()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun granted(p: String): Boolean =
        ContextCompat.checkSelfPermission(this, p) == PackageManager.PERMISSION_GRANTED

    private fun btPerms(): List<String> =
        if (Build.VERSION.SDK_INT >= 31) {
            listOf(
                Manifest.permission.BLUETOOTH_SCAN,
                Manifest.permission.BLUETOOTH_ADVERTISE,
                Manifest.permission.BLUETOOTH_CONNECT
            )
        } else {
            listOf(Manifest.permission.ACCESS_FINE_LOCATION)
        }

    private fun requestPerms(result: MethodChannel.Result) {
        val missing = (btPerms() + Manifest.permission.RECORD_AUDIO).filter { !granted(it) }
        if (missing.isEmpty()) {
            result.success(true)
            return
        }
        if (pendingPerm != null) {
            result.success(false)
            return
        }
        pendingPerm = result
        ActivityCompat.requestPermissions(this, missing.toTypedArray(), permCode)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == permCode) {
            val r = pendingPerm
            pendingPerm = null
            r?.success(btPerms().all { granted(it) })
        }
    }

    private fun locationOn(): Boolean {
        return try {
            val lm = getSystemService(Context.LOCATION_SERVICE) as LocationManager
            if (Build.VERSION.SDK_INT >= 28) {
                lm.isLocationEnabled
            } else {
                lm.isProviderEnabled(LocationManager.GPS_PROVIDER) ||
                    lm.isProviderEnabled(LocationManager.NETWORK_PROVIDER)
            }
        } catch (e: Exception) {
            true
        }
    }

    override fun onDestroy() {
        engine?.stop()
        engine = null
        super.onDestroy()
    }
}
