package com.nioma.nioma_remote

import android.os.Build
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : FlutterActivity() {

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.nioma.remote/device",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getDeviceInfo" -> result.success(deviceInfo())
                else -> result.notImplemented()
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            "com.nioma.remote/timely",
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "isSupported" -> result.success(Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
                "isRunning" -> result.success(TimelyService.running)
                "start" -> result.success(TimelyService.start(applicationContext))
                "stop" -> result.success(TimelyService.stop(applicationContext))
                else -> result.notImplemented()
            }
        }
    }

    private fun deviceInfo(): Map<String, String> {
        val configured = runCatching {
            Settings.Global.getString(contentResolver, Settings.Global.DEVICE_NAME)
        }.getOrNull()?.trim().orEmpty()
        val model = Build.MODEL.orEmpty().trim()
        val manufacturer = Build.MANUFACTURER.orEmpty().trim()
        val name = configured.ifEmpty { model.ifEmpty { "Android 手机" } }
        val modelLabel = if (
            model.isEmpty() ||
            manufacturer.isEmpty() ||
            manufacturer.equals("unknown", ignoreCase = true) ||
            model.startsWith(manufacturer, ignoreCase = true)
        ) {
            model
        } else {
            "$manufacturer $model"
        }
        return mapOf("name" to name, "model" to modelLabel)
    }
}
