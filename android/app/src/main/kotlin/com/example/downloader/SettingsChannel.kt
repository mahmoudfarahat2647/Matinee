package com.example.downloader

import android.app.NotificationManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.provider.Settings
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel

/** Reads and opens Matinee's notification settings for the Settings screen. */
class SettingsChannel(context: Context, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler {

    private val appContext = context.applicationContext
    private var launchContext: Context? = context
    private val channel = MethodChannel(messenger, "com.example.downloader/settings")

    init {
        channel.setMethodCallHandler(this)
    }

    /** Detaches the handler; nothing needs the activity after this. */
    fun detach() {
        launchContext = null
        channel.setMethodCallHandler(null)
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "areNotificationsEnabled" -> {
                val manager =
                    appContext.getSystemService(Context.NOTIFICATION_SERVICE) as NotificationManager
                result.success(manager.areNotificationsEnabled())
            }
            "openNotificationSettings" -> openNotificationSettings(result)
            else -> result.notImplemented()
        }
    }

    private fun openNotificationSettings(result: MethodChannel.Result) {
        val context = launchContext
        if (context == null) {
            result.error("NO_ACTIVITY", "No activity to open notification settings", null)
            return
        }
        val details = Intent(
            Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
            Uri.parse("package:${appContext.packageName}")
        ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        val intent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            try {
                context.startActivity(
                    Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                        .putExtra(Settings.EXTRA_APP_PACKAGE, appContext.packageName)
                        .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                )
                result.success(null)
                return
            } catch (e: Exception) {
                details
            }
        } else {
            details
        }
        try {
            context.startActivity(intent)
            result.success(null)
        } catch (e: Exception) {
            result.error("OPEN_FAILED", e.message, null)
        }
    }
}
