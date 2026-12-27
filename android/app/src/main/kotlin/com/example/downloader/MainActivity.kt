package com.example.downloader

import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {

    private val channel = "com.example.downloader/mediastore"

    /** Copies finished downloads off the main thread, one at a time. */
    private val saveExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channel).setMethodCallHandler { call, result ->
            when (call.method) {
                "saveToDownloads" -> {
                    val tempPath = call.argument<String>("tempPath")
                    val fileName = call.argument<String>("fileName")
                    val mimeType = call.argument<String>("mimeType") ?: ""
                    if (tempPath == null || fileName == null) {
                        result.error("INVALID_ARGS", "tempPath and fileName are required", null)
                        return@setMethodCallHandler
                    }
                    val appContext = applicationContext
                    saveExecutor.execute {
                        // Channel results must be delivered on the main thread.
                        try {
                            val savedUri = MediaStoreHelper.saveToDownloads(
                                appContext,
                                tempPath,
                                fileName,
                                mimeType
                            )
                            mainHandler.post { result.success(savedUri) }
                        } catch (e: Exception) {
                            mainHandler.post { result.error("SAVE_FAILED", e.message, null) }
                        }
                    }
                }
                "getSdkVersion" -> {
                    result.success(Build.VERSION.SDK_INT)
                }
                else -> {
                    result.notImplemented()
                }
            }
        }
    }

    override fun onDestroy() {
        // Lets a save already in progress finish, then ends the thread.
        saveExecutor.shutdown()
        super.onDestroy()
    }
}
