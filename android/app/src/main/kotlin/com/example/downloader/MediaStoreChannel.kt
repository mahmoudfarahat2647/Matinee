package com.example.downloader

import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

/** Saves finished downloads and thumbnails for one Flutter engine. */
class MediaStoreChannel(context: Context, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler {

    private val appContext = context.applicationContext
    private var launchContext: Context? = context
    private val channel = MethodChannel(messenger, "com.example.downloader/mediastore")

    /** Copies finished downloads and builds thumbnails off the main thread. */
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
        launchContext = null
        channel.setMethodCallHandler(null)
        saveExecutor.shutdown()
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "saveToDownloads" -> save(call, result)
            "saveThumbnail" -> saveThumbnail(call, result)
            "openFile" -> openFile(call, result)
            "shareFile" -> shareFile(call, result)
            "deleteFile" -> deleteFile(call, result)
            "checkFiles" -> checkFiles(call, result)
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
                val saved =
                    MediaStoreHelper.saveToDownloads(appContext, tempPath, fileName, mimeType)
                post {
                    result.success(
                        mapOf(
                            "uri" to saved.uri,
                            "fileName" to saved.fileName,
                            "sizeBytes" to saved.sizeBytes,
                            "mimeType" to saved.mimeType
                        )
                    )
                }
            } catch (e: Exception) {
                post { result.error("SAVE_FAILED", e.message, null) }
            }
        }
    }

    private fun saveThumbnail(call: MethodCall, result: MethodChannel.Result) {
        val jobId = call.argument<String>("jobId")
        val savedUri = call.argument<String>("savedUri")
        val mimeType = call.argument<String>("mimeType")
        val thumbnailUrl = call.argument<String>("thumbnailUrl")
        if (jobId.isNullOrBlank() || savedUri.isNullOrBlank()) {
            result.success(null)
            return
        }
        saveExecutor.execute {
            val path = MediaStoreHelper.saveThumbnail(
                appContext,
                jobId,
                savedUri,
                mimeType,
                thumbnailUrl
            )
            post { result.success(path) }
        }
    }

    private fun openFile(call: MethodCall, result: MethodChannel.Result) {
        val uri = call.argument<String>("uri")
        val fileName = call.argument<String>("fileName")
        val mimeType = call.argument<String>("mimeType")
        if (uri.isNullOrBlank()) {
            result.success(MediaStoreHelper.OPEN_MISSING)
            return
        }
        saveExecutor.execute {
            val check = MediaStoreHelper.checkFile(appContext, uri)
            if (check.status == MediaStoreHelper.STATUS_MISSING) {
                post { result.success(MediaStoreHelper.OPEN_MISSING) }
                return@execute
            }
            val intent = MediaStoreHelper.prepareOpenIntent(appContext, uri, fileName, mimeType)
            post {
                val target = launchContext ?: appContext
                val outcome = MediaStoreHelper.startOpenIntent(target, intent)
                result.success(outcome)
            }
        }
    }

    private fun shareFile(call: MethodCall, result: MethodChannel.Result) {
        val uri = call.argument<String>("uri")
        val fileName = call.argument<String>("fileName")
        val mimeType = call.argument<String>("mimeType")
        if (uri.isNullOrBlank()) {
            result.success(MediaStoreHelper.SHARE_MISSING)
            return
        }
        saveExecutor.execute {
            val check = MediaStoreHelper.checkFile(appContext, uri)
            if (check.status == MediaStoreHelper.STATUS_MISSING) {
                post { result.success(MediaStoreHelper.SHARE_MISSING) }
                return@execute
            }
            val intent = MediaStoreHelper.prepareShareIntent(appContext, uri, fileName, mimeType)
            post {
                val target = launchContext ?: appContext
                val outcome = MediaStoreHelper.startShareIntent(target, intent)
                result.success(outcome)
            }
        }
    }

    private fun deleteFile(call: MethodCall, result: MethodChannel.Result) {
        val uri = call.argument<String>("uri")
        if (uri.isNullOrBlank()) {
            result.success(MediaStoreHelper.DELETE_NOT_DELETED)
            return
        }
        saveExecutor.execute {
            val outcome = MediaStoreHelper.deleteFile(appContext, uri)
            post { result.success(outcome) }
        }
    }

    private fun checkFiles(call: MethodCall, result: MethodChannel.Result) {
        val uris = call.argument<List<String>>("uris") ?: emptyList()
        if (uris.isEmpty()) {
            result.success(emptyMap<String, Any>())
            return
        }
        saveExecutor.execute {
            val map = HashMap<String, Map<String, Any?>>(uris.size)
            for (uri in uris) {
                val check = MediaStoreHelper.checkFile(appContext, uri)
                map[uri] = mapOf(
                    "status" to check.status,
                    "fileName" to check.fileName,
                    "sizeBytes" to check.sizeBytes
                )
            }
            post { result.success(map) }
        }
    }

    /** Results must be delivered on the main thread, while the engine lives. */
    private fun post(action: () -> Unit) {
        mainHandler.post { if (attached) action() }
    }
}
