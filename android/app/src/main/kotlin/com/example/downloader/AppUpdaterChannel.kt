package com.example.downloader

import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest
import java.util.concurrent.Executors

/**
 * Reads installed app info, verifies downloaded update APKs, and hands them
 * to Android's package installer via FileProvider.
 */
class AppUpdaterChannel(context: Context, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler {

    private val appContext = context.applicationContext
    private var launchContext: Context? = context
    private val channel = MethodChannel(messenger, "com.example.downloader/app_updater")
    private val executor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())
    private var attached = true

    init {
        channel.setMethodCallHandler(this)
    }

    /** Detaches the handler and stops accepting new work. */
    fun detach() {
        attached = false
        launchContext = null
        channel.setMethodCallHandler(null)
        executor.shutdown()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getAppInfo" -> getAppInfo(result)
            "verifyApk" -> verifyApk(call, result)
            "canInstallPackages" -> result.success(canRequestPackageInstalls())
            "installApk" -> installApk(call, result)
            else -> result.notImplemented()
        }
    }

    private fun getAppInfo(result: MethodChannel.Result) {
        try {
            val info = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                appContext.packageManager.getPackageInfo(
                    appContext.packageName,
                    PackageManager.PackageInfoFlags.of(0)
                )
            } else {
                @Suppress("DEPRECATION")
                appContext.packageManager.getPackageInfo(appContext.packageName, 0)
            }
            result.success(
                mapOf(
                    "versionName" to (info.versionName ?: ""),
                    "supportedAbis" to Build.SUPPORTED_ABIS.toList()
                )
            )
        } catch (e: Exception) {
            result.error("APP_INFO_FAILED", e.message, null)
        }
    }

    private fun verifyApk(call: MethodCall, result: MethodChannel.Result) {
        val path = call.argument<String>("path")
        val expectedSize = call.argument<Number>("expectedSize")?.toLong()
        val expectedSha256 = call.argument<String>("expectedSha256")
        if (path.isNullOrBlank() || expectedSize == null || expectedSize <= 0L || expectedSha256.isNullOrBlank()) {
            result.success(false)
            return
        }
        executor.execute {
            val valid = try {
                isValidApkFile(File(path), expectedSize, expectedSha256)
            } catch (_: Exception) {
                false
            }
            post { result.success(valid) }
        }
    }

    private fun installApk(call: MethodCall, result: MethodChannel.Result) {
        val path = call.argument<String>("path")
        val expectedSize = call.argument<Number>("expectedSize")?.toLong()
        val expectedSha256 = call.argument<String>("expectedSha256")
        if (path.isNullOrBlank() || expectedSize == null || expectedSize <= 0L || expectedSha256.isNullOrBlank()) {
            result.success(RESULT_INVALID_APK)
            return
        }
        executor.execute {
            val apk = File(path)
            val valid = try {
                isInsideUpdatesDir(apk) && isValidApkFile(apk, expectedSize, expectedSha256)
            } catch (_: Exception) {
                false
            }
            post {
                if (!valid) {
                    result.success(RESULT_INVALID_APK)
                    return@post
                }
                if (!canRequestPackageInstalls()) {
                    openUnknownAppSourcesSettings()
                    result.success(RESULT_PERMISSION_NEEDED)
                    return@post
                }
                result.success(launchInstaller(apk))
            }
        }
    }

    private fun canRequestPackageInstalls(): Boolean {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            appContext.packageManager.canRequestPackageInstalls()
        } else {
            true
        }
    }

    private fun openUnknownAppSourcesSettings() {
        val target = launchContext ?: appContext
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            try {
                target.startActivity(
                    Intent(
                        Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                        Uri.parse("package:${appContext.packageName}")
                    ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                )
            } catch (_: Exception) {
                // Fall back to app details if the device hides the dedicated page.
                try {
                    target.startActivity(
                        Intent(
                            Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                            Uri.parse("package:${appContext.packageName}")
                        ).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    )
                } catch (_: Exception) {}
            }
        }
    }

    private fun launchInstaller(apk: File): String {
        val target = launchContext ?: appContext
        return try {
            val uri = FileProvider.getUriForFile(
                appContext,
                "${appContext.packageName}.fileprovider",
                apk
            )
            val intent = Intent(Intent.ACTION_VIEW)
                .setDataAndType(uri, APK_MIME_TYPE)
                .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            target.startActivity(intent)
            RESULT_LAUNCHED
        } catch (_: Exception) {
            RESULT_FAILED
        }
    }

    private fun isInsideUpdatesDir(file: File): Boolean {
        val updatesRoot = File(appContext.filesDir, UPDATES_DIR_NAME).canonicalFile
        val canonical = file.canonicalFile
        return canonical.path.startsWith(updatesRoot.path + File.separator)
    }

    private fun isValidApkFile(file: File, expectedSize: Long, expectedSha256: String): Boolean {
        if (!file.isFile || file.length() != expectedSize) return false
        return sha256Of(file).equals(expectedSha256, ignoreCase = true)
    }

    private fun sha256Of(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buffer = ByteArray(64 * 1024)
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                digest.update(buffer, 0, count)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }

    private fun post(block: () -> Unit) {
        mainHandler.post {
            if (attached) block()
        }
    }

    companion object {
        private const val UPDATES_DIR_NAME = "app_updates"
        private const val APK_MIME_TYPE = "application/vnd.android.package-archive"
        private const val RESULT_LAUNCHED = "launched"
        private const val RESULT_PERMISSION_NEEDED = "permissionNeeded"
        private const val RESULT_INVALID_APK = "invalidApk"
        private const val RESULT_FAILED = "failed"
    }
}
