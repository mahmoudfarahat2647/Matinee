package com.example.downloader

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.graphics.drawable.Icon
import android.os.Build
import org.json.JSONObject

/** Builds and shows the download notifications. */
class DownloadNotification(private val context: Context) {

    private val manager = context.getSystemService(NotificationManager::class.java)

    init {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            manager.createNotificationChannel(
                NotificationChannel(CHANNEL, "Downloads", NotificationManager.IMPORTANCE_LOW)
            )
        }
    }

    /** Shown until the first download reports. */
    fun starting(): Notification = builder()
        .setContentTitle("Preparing download…")
        .setSmallIcon(android.R.drawable.stat_sys_download)
        .setProgress(0, 0, true)
        .setOngoing(true)
        .build()

    /** Updates the ongoing notification from [snapshot]. */
    fun showProgress(snapshot: JSONObject) {
        val phase = snapshot.getString("phase")
        val percent = Math.round(snapshot.optDouble("progress", 0.0) * 100).toInt()
        val status = when (phase) {
            "merging" -> "Merging…"
            "saving" -> "Saving…"
            else -> "$percent%"
        }
        val waiting = snapshot.optInt("waiting")
        val notification = builder()
            .setContentTitle(snapshot.getString("name"))
            .setContentText(if (waiting > 0) "$status · $waiting waiting" else status)
            .setSmallIcon(android.R.drawable.stat_sys_download)
            .setProgress(100, percent, phase != "downloading")
            .setOngoing(true)
        // Copying to Downloads cannot be interrupted.
        if (phase != "saving") notification.addAction(cancelAction(snapshot.getString("jobId")))
        manager.notify(ONGOING_ID, notification.build())
    }

    /** Leaves a notification about a download that ended by itself. */
    fun showResult(snapshot: JSONObject) {
        val text = when (snapshot.getString("phase")) {
            "done" -> "Saved to Downloads"
            "failed" -> "Download failed: ${snapshot.optString("message")}"
            else -> return
        }
        manager.notify(
            snapshot.getString("jobId"),
            RESULT_ID,
            builder()
                .setContentTitle(snapshot.getString("name"))
                .setContentText(text)
                .setStyle(Notification.BigTextStyle().bigText(text))
                .setSmallIcon(android.R.drawable.stat_sys_download_done)
                .setAutoCancel(true)
                .build()
        )
    }

    private fun builder(): Notification.Builder {
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(context, CHANNEL)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(context).setPriority(Notification.PRIORITY_LOW)
        }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            // Android otherwise waits ten seconds before showing it.
            builder.setForegroundServiceBehavior(Notification.FOREGROUND_SERVICE_IMMEDIATE)
        }
        return builder.setOnlyAlertOnce(true).setContentIntent(openApp())
    }

    private fun openApp(): PendingIntent = PendingIntent.getActivity(
        context,
        0,
        Intent(context, MainActivity::class.java)
            .setAction(Intent.ACTION_MAIN)
            .addCategory(Intent.CATEGORY_LAUNCHER)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
        PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
    )

    private fun cancelAction(jobId: String): Notification.Action = Notification.Action.Builder(
        Icon.createWithResource(context, android.R.drawable.ic_menu_close_clear_cancel),
        "Cancel",
        PendingIntent.getService(
            context,
            0,
            DownloadService.cancelIntent(context, jobId),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT
        )
    ).build()

    companion object {
        const val ONGOING_ID = 1
        private const val RESULT_ID = 2
        private const val CHANNEL = "downloads"
    }
}
