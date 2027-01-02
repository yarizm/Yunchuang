package com.yarizm.yunchuang

import android.content.Context
import android.content.Intent
import android.os.BatteryManager
import android.os.Bundle
import android.provider.Settings
import android.view.KeyEvent
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

class MainActivity : AudioServiceActivity() {
    private var volumeKeyChannel: MethodChannel? = null
    private var volumeKeyInterceptEnabled: Boolean = false

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // 冷启动就是被「打开方式」或分享拉起来的，先把文件收下。
        SharedFileReceiver.handleIntent(this, intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        // launchMode 是 singleTop，应用已在前台时再分享一本书走这里。
        setIntent(intent)
        SharedFileReceiver.handleIntent(this, intent)
    }

    override fun dispatchKeyEvent(event: KeyEvent): Boolean {
        if (volumeKeyInterceptEnabled &&
            (event.keyCode == KeyEvent.KEYCODE_VOLUME_UP ||
                event.keyCode == KeyEvent.KEYCODE_VOLUME_DOWN)
        ) {
            if (event.action == KeyEvent.ACTION_DOWN && event.repeatCount == 0) {
                val direction = if (event.keyCode == KeyEvent.KEYCODE_VOLUME_UP) "up" else "down"
                volumeKeyChannel?.invokeMethod("onVolumeKey", direction)
            }
            return true
        }
        return super.dispatchKeyEvent(event)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            SHARED_FILES_CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "consumePending" -> result.success(SharedFileReceiver.consumePending())
                else -> result.notImplemented()
            }
        }
        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            BRIGHTNESS_CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getBrightness" -> {
                    val windowBrightness = window.attributes.screenBrightness
                    if (windowBrightness >= 0f) {
                        result.success(windowBrightness.toDouble())
                    } else {
                        val systemBrightness = try {
                            Settings.System.getInt(
                                contentResolver,
                                Settings.System.SCREEN_BRIGHTNESS,
                            ) / 255.0
                        } catch (_: Settings.SettingNotFoundException) {
                            0.5
                        }
                        result.success(systemBrightness.coerceIn(0.05, 1.0))
                    }
                }

                "setBrightness" -> {
                    val value = call.argument<Number>("value")?.toFloat()
                    if (value == null) {
                        result.error("invalid_brightness", "Missing brightness value.", null)
                        return@setMethodCallHandler
                    }
                    val attributes = window.attributes
                    attributes.screenBrightness = value.coerceIn(0.05f, 1.0f)
                    window.attributes = attributes
                    result.success(null)
                }

                "resetBrightness" -> {
                    val attributes = window.attributes
                    attributes.screenBrightness =
                        android.view.WindowManager.LayoutParams.BRIGHTNESS_OVERRIDE_NONE
                    window.attributes = attributes
                    result.success(null)
                }

                else -> result.notImplemented()
            }
        }

        volumeKeyChannel = MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            VOLUME_KEY_CHANNEL,
        ).also { channel ->
            channel.setMethodCallHandler { call, result ->
                when (call.method) {
                    "setEnabled" -> {
                        volumeKeyInterceptEnabled = call.argument<Boolean>("enabled") ?: false
                        result.success(null)
                    }

                    else -> result.notImplemented()
                }
            }
        }

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            DEVICE_STATUS_CHANNEL,
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "getBatteryLevel" -> {
                    val batteryManager =
                        getSystemService(Context.BATTERY_SERVICE) as? BatteryManager
                    val level = batteryManager?.getIntProperty(
                        BatteryManager.BATTERY_PROPERTY_CAPACITY,
                    )
                    if (level != null && level in 0..100) {
                        result.success(level)
                    } else {
                        result.success(null)
                    }
                }

                "getAppVersion" -> {
                    val versionName = try {
                        val info = if (android.os.Build.VERSION.SDK_INT >= android.os.Build.VERSION_CODES.TIRAMISU) {
                            packageManager.getPackageInfo(
                                packageName,
                                android.content.pm.PackageManager.PackageInfoFlags.of(0),
                            )
                        } else {
                            @Suppress("DEPRECATION")
                            packageManager.getPackageInfo(packageName, 0)
                        }
                        info.versionName
                    } catch (_: Exception) {
                        null
                    }
                    result.success(versionName)
                }

                "openUrl" -> {
                    val rawUrl = call.argument<String>("url")?.trim()
                    val uri = rawUrl?.let { android.net.Uri.parse(it) }
                    if (uri == null || uri.scheme?.lowercase() != "https" || uri.host.isNullOrBlank()) {
                        result.success(false)
                        return@setMethodCallHandler
                    }
                    val opened = try {
                        val viewIntent = Intent(Intent.ACTION_VIEW, uri).apply {
                            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                        }
                        startActivity(viewIntent)
                        true
                    } catch (_: Exception) {
                        false
                    }
                    result.success(opened)
                }

                else -> result.notImplemented()
            }
        }
    }

    companion object {
        private const val BRIGHTNESS_CHANNEL = "yunchuang/screen_brightness"
        private const val SHARED_FILES_CHANNEL = "yunchuang/shared_files"
        private const val VOLUME_KEY_CHANNEL = "yunchuang/volume_key"
        private const val DEVICE_STATUS_CHANNEL = "yunchuang/device_status"
    }
}
