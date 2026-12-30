package com.example.downloader

import android.content.Context
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel

/**
 * Connects the app's screen with [DownloadService].
 *
 * Either side may be missing: the service runs on after the app is closed, and
 * the app is usually open without downloading. Main thread only.
 */
object DownloadHub : EventChannel.StreamHandler {

    /** The running service, if any. */
    var service: DownloadService? = null

    private var uiMessenger: BinaryMessenger? = null
    private var sink: EventChannel.EventSink? = null

    /** Whether a screen is there to show what happens. */
    val isWatched get() = sink != null

    /** State of the running download, for a screen that opens later. */
    private var latest: String? = null

    fun attachUi(context: Context, messenger: BinaryMessenger) {
        val appContext = context.applicationContext
        uiMessenger = messenger
        EventChannel(messenger, "com.example.downloader/download_events").setStreamHandler(this)
        MethodChannel(messenger, "com.example.downloader/downloads")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "enqueue" -> {
                        val job = call.argument<String>("job")
                        if (job == null) {
                            result.error("INVALID_ARGS", "job is required", null)
                        } else {
                            try {
                                DownloadService.add(appContext, job)
                                result.success(null)
                            } catch (e: IllegalStateException) {
                                // Android refuses while the app is hidden.
                                result.error("NOT_ALLOWED", e.message, null)
                            }
                        }
                    }
                    "cancel" -> {
                        call.argument<String>("id")?.let { service?.cancelJob(it) }
                        result.success(null)
                    }
                    "resume" -> {
                        if (service == null) {
                            try {
                                DownloadService.resume(appContext)
                            } catch (e: IllegalStateException) {
                                result.error("NOT_ALLOWED", e.message, null)
                                return@setMethodCallHandler
                            }
                        }
                        result.success(null)
                    }
                    "isRunning" -> result.success(service != null)
                    else -> result.notImplemented()
                }
            }
    }

    fun detachUi(messenger: BinaryMessenger) {
        // A new screen may already have taken over.
        if (uiMessenger !== messenger) return
        uiMessenger = null
        sink = null
    }

    /** Passes on a snapshot; [isFinal] when its download has ended. */
    fun publish(snapshot: String, isFinal: Boolean) {
        latest = if (isFinal) null else snapshot
        sink?.success(snapshot)
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        sink = events
        latest?.let { events?.success(it) }
    }

    override fun onCancel(arguments: Any?) {
        sink = null
    }
}
