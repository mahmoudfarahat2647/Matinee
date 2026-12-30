package com.example.downloader

import android.annotation.SuppressLint
import android.app.Service
import android.content.Context
import android.content.Intent
import android.content.pm.ServiceInfo
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.os.PowerManager
import android.os.SystemClock
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import org.json.JSONObject

/**
 * Keeps downloads running when the app is closed.
 *
 * It hosts a Flutter engine without a screen; `downloadServiceMain` in Dart
 * does the work and reports back over [worker].
 */
class DownloadService : Service() {

    private lateinit var notification: DownloadNotification
    private lateinit var wakeLock: PowerManager.WakeLock
    private val mainHandler = Handler(Looper.getMainLooper())

    private var engine: FlutterEngine? = null
    private var worker: MethodChannel? = null
    private var mediaStore: MediaStoreChannel? = null
    private var ytDlp: YtDlpBridge? = null

    /** Jobs that arrived before the Dart side was ready for them. */
    private val earlyJobs = mutableListOf<String>()
    private var workerReady = false
    private var jobsSent = 0

    /** Whether the worker has nothing to do and nothing is on its way to it. */
    private var isIdle = false
    private var lastStartId = 0

    private var lastPhase: String? = null
    private var lastShownAt = 0L
    private var delayedUpdate: Runnable? = null

    override fun onBind(intent: Intent?): IBinder? = null

    // Held only while downloading: the service stops itself when idle.
    @SuppressLint("WakelockTimeout")
    override fun onCreate() {
        super.onCreate()
        notification = DownloadNotification(this)
        wakeLock = getSystemService(PowerManager::class.java)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "downloader:downloads")
        wakeLock.acquire()
        DownloadHub.service = this
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        lastStartId = startId
        val job = intent?.getStringExtra(EXTRA_JOB)
        val resume = intent?.getBooleanExtra(EXTRA_RESUME, false) == true
        if (job != null || resume) {
            // Android expects this within seconds of every foreground start.
            if (engine == null) goForeground()
            startEngine()
            if (job != null) {
                if (workerReady) send(job) else earlyJobs.add(job)
            } else if (workerReady && isIdle) {
                stopSelf(startId)
            }
        } else {
            intent?.getStringExtra(EXTRA_CANCEL_ID)?.let(::cancelJob)
            // A stale notification button can start the service with no work,
            // or arrive just as it stops, which this start then prevented.
            if (engine == null || isIdle) stopSelf(startId)
        }
        return START_NOT_STICKY
    }

    fun cancelJob(id: String) {
        if (workerReady) {
            worker?.invokeMethod("cancel", id)
        } else if (earlyJobs.removeAll { JSONObject(it).getString("id") == id }) {
            val cancelled = JSONObject()
                .put("jobId", id).put("name", "").put("phase", "cancelled")
            DownloadHub.publish(cancelled.toString(), isFinal = true)
        }
    }

    private fun goForeground() {
        val starting = notification.starting()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            startForeground(
                DownloadNotification.ONGOING_ID,
                starting,
                ServiceInfo.FOREGROUND_SERVICE_TYPE_DATA_SYNC
            )
        } else {
            startForeground(DownloadNotification.ONGOING_ID, starting)
        }
    }

    private fun startEngine() {
        if (engine != null) return
        val created = FlutterEngine(this)
        val messenger = created.dartExecutor.binaryMessenger
        mediaStore = MediaStoreChannel(this, messenger)
        ytDlp = YtDlpBridge(this, messenger)
        worker = MethodChannel(messenger, "com.example.downloader/download_worker").apply {
            setMethodCallHandler { call, result ->
                var reply: Any? = null
                when (call.method) {
                    "ready" -> {
                        workerReady = true
                        val recovered = (call.arguments as? Int) ?: 0
                        jobsSent += recovered
                        earlyJobs.forEach(::send)
                        earlyJobs.clear()
                        // Every early job may have been cancelled meanwhile and
                        // nothing may have been waiting in the database.
                        if (jobsSent == 0) stopIdle()
                    }
                    "snapshot" -> onSnapshot(call.arguments as String)
                    "isWatched" -> reply = DownloadHub.isWatched
                    "idle" -> onIdle(call.arguments as Int)
                }
                result.success(reply)
            }
        }
        created.dartExecutor.executeDartEntrypoint(
            DartExecutor.DartEntrypoint(
                FlutterInjector.instance().flutterLoader().findAppBundlePath(),
                "package:downloader/download_service_main.dart",
                "downloadServiceMain"
            )
        )
        engine = created
    }

    private fun send(job: String) {
        jobsSent++
        isIdle = false
        worker?.invokeMethod("add", job)
    }

    /** The worker ran out of jobs, having received [jobsReceived] so far. */
    private fun onIdle(jobsReceived: Int) {
        // A job on its way to the worker will bring another idle report, and
        // one still on its way to this service keeps stopSelfResult from
        // stopping it.
        if (jobsReceived == jobsSent) stopIdle()
    }

    private fun stopIdle() {
        isIdle = true
        stopSelfResult(lastStartId)
    }

    private fun onSnapshot(json: String) {
        val snapshot = JSONObject(json)
        val phase = snapshot.getString("phase")
        val isFinal = phase == "done" || phase == "failed" || phase == "cancelled"
        DownloadHub.publish(json, isFinal)
        if (isFinal) {
            clearDelayedUpdate()
            lastPhase = null
            notification.showResult(snapshot)
        } else {
            showProgress(snapshot, phase)
        }
    }

    /** Android drops notification updates that come too fast. */
    private fun showProgress(snapshot: JSONObject, phase: String) {
        clearDelayedUpdate()
        val wait = lastShownAt + MIN_UPDATE_GAP_MS - SystemClock.elapsedRealtime()
        if (phase != lastPhase || wait <= 0) {
            lastPhase = phase
            lastShownAt = SystemClock.elapsedRealtime()
            notification.showProgress(snapshot)
        } else {
            delayedUpdate = Runnable { showProgress(snapshot, phase) }
                .also { mainHandler.postDelayed(it, wait) }
        }
    }

    private fun clearDelayedUpdate() {
        delayedUpdate?.let(mainHandler::removeCallbacks)
        delayedUpdate = null
    }

    override fun onDestroy() {
        clearDelayedUpdate()
        DownloadHub.service = null
        ytDlp?.detach()
        mediaStore?.detach()
        engine?.destroy()
        wakeLock.release()
        super.onDestroy()
    }

    companion object {
        private const val EXTRA_JOB = "job"
        private const val EXTRA_RESUME = "resume"
        private const val EXTRA_CANCEL_ID = "cancelId"
        private const val MIN_UPDATE_GAP_MS = 500L

        /** Hands [job] (JSON) to the service, starting it if needed. */
        fun add(context: Context, job: String) {
            start(context, Intent(context, DownloadService::class.java).putExtra(EXTRA_JOB, job))
        }

        /** Starts the service so unfinished rows in the database continue. */
        fun resume(context: Context) {
            start(context, Intent(context, DownloadService::class.java).putExtra(EXTRA_RESUME, true))
        }

        private fun start(context: Context, intent: Intent) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                context.startForegroundService(intent)
            } else {
                context.startService(intent)
            }
        }

        fun cancelIntent(context: Context, jobId: String): Intent =
            Intent(context, DownloadService::class.java).putExtra(EXTRA_CANCEL_ID, jobId)
    }
}
