package com.example.downloader

import android.content.Intent
import android.os.Build
import android.os.Bundle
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

    /** Intents that arrived before the Flutter side could listen for shares. */
    private val earlyIntents = mutableListOf<Intent>()
    private var uiReady = false

    private var ytDlp: YtDlpBridge? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        // Android starts a killed app again with the intent that first opened
        // it. That share was handled back then, so it must not open again.
        val isReplay = savedInstanceState != null ||
            (intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0
        if (isReplay && intent.action == Intent.ACTION_SEND) {
            setIntent(Intent(this, MainActivity::class.java).setAction(Intent.ACTION_MAIN))
        }
        super.onCreate(savedInstanceState)
    }

    override fun onNewIntent(intent: Intent) {
        // The share plugin drops intents that arrive while Flutter is starting,
        // as when a share brings back a killed app.
        if (uiReady) super.onNewIntent(intent) else earlyIntents.add(intent)
    }

    override fun onFlutterUiDisplayed() {
        super.onFlutterUiDisplayed()
        uiReady = true
        earlyIntents.forEach { super.onNewIntent(it) }
        earlyIntents.clear()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        ytDlp = YtDlpBridge(this, flutterEngine.dartExecutor.binaryMessenger)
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

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        ytDlp?.detach()
        ytDlp = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        // Lets a save already in progress finish, then ends the thread.
        saveExecutor.shutdown()
        super.onDestroy()
    }
}
