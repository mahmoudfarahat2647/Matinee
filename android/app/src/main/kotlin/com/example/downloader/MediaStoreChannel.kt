package com.example.downloader

import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/** Saves finished downloads for one Flutter engine. */
class MediaStoreChannel(context: Context, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler {

    private val appContext = context.applicationContext
    private val channel = MethodChannel(messenger, "com.example.downloader/mediastore")

    /** Copies finished downloads off the main thread, one at a time. */
    private val saveExecutor = Executors.newSingleThreadExecutor()
    private val mainHandler = Handler(Looper.getMainLooper())

    /** Only touched on the main thread. */
    private var attached = true

    init {
        channel.setMethodCallHandler(this)
    }

    /** Lets a save already in progress finish, then ends the thread. */
    fun detach() {
        attached = false
        channel.setMethodCallHandler(null)
        saveExecutor.shutdown()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "saveToDownloads" -> save(call, result)
            "getSdkVersion" -> result.success(Build.VERSION.SDK_INT)
            else -> result.notImplemented()
        }
    }

    private fun save(call: MethodCall, result: MethodChannel.Result) {
        val tempPath = call.argument<String>("tempPath")
        val fileName = call.argument<String>("fileName")
        val mimeType = call.argument<String>("mimeType") ?: ""
        if (tempPath == null || fileName == null) {
            result.error("INVALID_ARGS", "tempPath and fileName are required", null)
            return
        }
        saveExecutor.execute {
            try {
                val savedUri =
                    MediaStoreHelper.saveToDownloads(appContext, tempPath, fileName, mimeType)
                post { result.success(savedUri) }
            } catch (e: Exception) {
                post { result.error("SAVE_FAILED", e.message, null) }
            }
        }
    }

    /** Results must be delivered on the main thread, while the engine lives. */
    private fun post(action: () -> Unit) {
        mainHandler.post { if (attached) action() }
    }
}
