package com.example.downloader

import android.content.Intent
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine

class MainActivity : FlutterActivity() {

    /** Intents that arrived before the Flutter side could listen for shares. */
    private val earlyIntents = mutableListOf<Intent>()
    private var uiReady = false

    private var ytDlp: YtDlpBridge? = null
    private var mediaStore: MediaStoreChannel? = null
    private var settings: SettingsChannel? = null
    private var appUpdater: AppUpdaterChannel? = null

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
        ytDlp?.prepareInBackground()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        ytDlp = YtDlpBridge(this, messenger)
        mediaStore = MediaStoreChannel(this, messenger)
        settings = SettingsChannel(this, messenger)
        appUpdater = AppUpdaterChannel(this, messenger)
        DownloadHub.attachUi(this, messenger)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        ytDlp?.detach()
        ytDlp = null
        mediaStore?.detach()
        mediaStore = null
        settings?.detach()
        settings = null
        appUpdater?.detach()
        appUpdater = null
        DownloadHub.detachUi(flutterEngine.dartExecutor.binaryMessenger)
        super.cleanUpFlutterEngine(flutterEngine)
    }
}
