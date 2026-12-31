package com.example.downloader

import android.content.Context
import android.os.Handler
import android.os.Looper
import com.yausername.ffmpeg.FFmpeg
import com.yausername.youtubedl_android.YoutubeDL
import com.yausername.youtubedl_android.YoutubeDLRequest
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.security.MessageDigest
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.Executors
import java.util.zip.ZipInputStream

/** Runs, cancels and replaces yt-dlp for one Flutter engine. */
class YtDlpBridge(context: Context, messenger: BinaryMessenger) :
    MethodChannel.MethodCallHandler {

    private val appContext = context.applicationContext
    private val channel = MethodChannel(messenger, "com.example.downloader/ytdlp")
    private val mainHandler = Handler(Looper.getMainLooper())

    /** Only touched on the main thread. */
    private var attached = true

    init {
        channel.setMethodCallHandler(this)
    }

    /** Stops answering; runs already started finish on their own. */
    fun detach() {
        attached = false
        channel.setMethodCallHandler(null)
    }

    /** Unpacks yt-dlp, Python and FFmpeg on a background thread so the first link is faster. */
    fun prepareInBackground() {
        if (YtDlpEngine.isReady) return
        executor.execute { YtDlpEngine.prepareInBackground(appContext) }
    }

    override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "run" -> run(call, result)
            "cancel" -> {
                val id = call.argument<String>("id")
                if (id != null) executor.execute { YtDlpEngine.cancel(id) }
                result.success(null)
            }
            "install" -> install(call, result)
            else -> result.notImplemented()
        }
    }

    private fun run(call: MethodCall, result: MethodChannel.Result) {
        val id = call.argument<String>("id")
        val args = call.argument<List<String>>("args")
        if (id == null || args == null) {
            result.error("INVALID_ARGS", "id and args are required", null)
            return
        }
        val onLine: ((String) -> Unit)? =
            if (call.argument<Boolean>("streamLines") == true) {
                { line -> post { channel.invokeMethod("onLine", mapOf("id" to id, "line" to line)) } }
            } else {
                null
            }
        // Known from here on, so that a cancel sent right after is not lost.
        YtDlpEngine.register(id)
        executor.execute {
            val reply = YtDlpEngine.run(appContext, id, args, onLine)
            post { result.success(reply) }
        }
    }

    private fun install(call: MethodCall, result: MethodChannel.Result) {
        val path = call.argument<String>("path")
        val sha256 = call.argument<String>("sha256")
        val version = call.argument<String>("version")
        if (path == null || sha256 == null || version == null) {
            result.error("INVALID_ARGS", "path, sha256 and version are required", null)
            return
        }
        executor.execute {
            try {
                YtDlpEngine.install(appContext, File(path), sha256, version)
                post { result.success(null) }
            } catch (e: YtDlpEngine.InstallException) {
                post { result.error(e.code, e.message, null) }
            } catch (e: Exception) {
                post { result.error("INSTALL_FAILED", e.message, null) }
            }
        }
    }

    /** Channels may only be used on the main thread, while the engine lives. */
    private fun post(action: () -> Unit) {
        mainHandler.post { if (attached) action() }
    }

    private companion object {
        val executor = Executors.newCachedThreadPool()
    }
}

/** The yt-dlp copy shared by every Flutter engine of the app. */
private object YtDlpEngine {

    class InstallException(val code: String, message: String) : Exception(message)

    /** Version of `res/raw/ytdlp`; keep in step with `android/ytdlp.sha256`. */
    private const val BUNDLED = "2026.12.12"
    private const val PREFS = "ytdlp"
    private const val VERSION_KEY = "version"
    private const val EXIT_CANCELLED = 130

    private val lock = Any()
    @Volatile
    private var ready = false
    private var activeRuns = 0
    private val activeIds: MutableSet<String> = ConcurrentHashMap.newKeySet()
    private val cancelledIds: MutableSet<String> = ConcurrentHashMap.newKeySet()

    val isReady: Boolean get() = ready

    /**
     * Runs [prepare] quietly; a failure leaves [ready] false so the next link
     * tries again.
     */
    fun prepareInBackground(context: Context) {
        if (ready) return
        try {
            synchronized(lock) {
                prepare(context)
            }
        } catch (_: Throwable) {
            // Silent during warm-up; the next real run retries and reports any error.
        }
    }

    /** Announces the run [id]; [run] must follow. */
    fun register(id: String) {
        activeIds.add(id)
    }

    fun run(
        context: Context,
        id: String,
        args: List<String>,
        onLine: ((String) -> Unit)?
    ): Map<String, Any> {
        var started = false
        try {
            synchronized(lock) {
                prepare(context)
                activeRuns++
                started = true
            }
            if (id in cancelledIds) return reply(EXIT_CANCELLED, "", "")
            val request = YoutubeDLRequest(emptyList<String>()).addCommands(args)
            // The library only splits output into lines when given a callback.
            val callback: ((Float, Long, String) -> Unit)? =
                onLine?.let { report -> { _, _, line -> report(line) } }
            val response = YoutubeDL.execute(request, id, false, callback)
            return reply(response.exitCode, response.out, response.err)
        } catch (_: YoutubeDL.CanceledException) {
            return reply(EXIT_CANCELLED, "", "")
        } catch (e: Throwable) {
            // Errors too: the browser works without yt-dlp.
            return if (id in cancelledIds) {
                reply(EXIT_CANCELLED, "", "")
            } else {
                reply(1, "", e.message ?: e.toString())
            }
        } finally {
            activeIds.remove(id)
            cancelledIds.remove(id)
            if (started) synchronized(lock) { activeRuns-- }
        }
    }

    fun cancel(id: String) {
        if (id !in activeIds) return
        cancelledIds.add(id)
        // The process may still be starting, when there is nothing to stop yet.
        while (id in activeIds && !YoutubeDL.destroyProcessById(id)) {
            Thread.sleep(100)
        }
        if (id !in activeIds) cancelledIds.remove(id)
    }

    fun install(context: Context, file: File, sha256: String, version: String) {
        synchronized(lock) {
            if (activeRuns > 0) throw InstallException("BUSY", "yt-dlp is in use")
            // Checked and unpacked from a copy that nothing else can change.
            val release = File(installedCopy(context).parentFile, "yt-dlp.zip")
            try {
                file.copyTo(release, overwrite = true)
                if (!sha256Of(release).equals(sha256, ignoreCase = true)) {
                    throw InstallException("CHECKSUM_MISMATCH", "The file is damaged")
                }
                release.inputStream().use { replaceCopy(context, it) }
            } finally {
                release.delete()
            }
            saveVersion(context, version)
        }
    }

    /** Unpacks Python, FFmpeg and yt-dlp. Call with [lock] held. */
    private fun prepare(context: Context) {
        val isInstalled = installedCopy(context).isDirectory
        if (ready && isInstalled) return
        val saved = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .getString(VERSION_KEY, null)
        // Versions are dates, so they sort as text.
        if (!isInstalled || saved == null || saved < BUNDLED) {
            context.resources.openRawResource(R.raw.ytdlp).use { replaceCopy(context, it) }
            saveVersion(context, BUNDLED)
        }
        // Finds yt-dlp in place, so it does not add its own packed copy.
        YoutubeDL.init(context)
        FFmpeg.init(context)
        ready = true
    }

    /** Installs the yt-dlp [release] file in place of the current copy. */
    private fun replaceCopy(context: Context, release: InputStream) {
        val target = installedCopy(context)
        val staged = File(target.parentFile, "yt-dlp.new")
        val old = File(target.parentFile, "yt-dlp.old")
        try {
            staged.deleteRecursively()
            old.deleteRecursively()
            unpack(release, staged)
            // Only a complete copy ever gets the name that is run.
            if (target.exists() && !target.renameTo(old)) {
                throw IOException("Could not replace yt-dlp")
            }
            if (!staged.renameTo(target)) {
                old.renameTo(target)
                throw IOException("Could not replace yt-dlp")
            }
        } finally {
            staged.deleteRecursively()
            old.deleteRecursively()
        }
    }

    /** Unpacks [release], a zip file behind a `#!` line, into [folder]. */
    private fun unpack(release: InputStream, folder: File) {
        val input = release.buffered()
        input.mark(1)
        var byte = input.read()
        if (byte == '#'.code) {
            while (byte >= 0 && byte != '\n'.code) byte = input.read()
        } else {
            input.reset()
        }
        val root = folder.canonicalPath + File.separator
        val zip = ZipInputStream(input)
        while (true) {
            val entry = zip.nextEntry ?: break
            val file = File(folder, entry.name)
            if (!file.canonicalPath.startsWith(root)) throw IOException("yt-dlp is damaged")
            if (entry.isDirectory) {
                file.mkdirs()
            } else {
                file.parentFile?.mkdirs()
                file.outputStream().use { zip.copyTo(it) }
            }
        }
        if (!File(folder, "__main__.py").isFile) throw IOException("yt-dlp is damaged")
    }

    private fun saveVersion(context: Context, version: String) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .edit().putString(VERSION_KEY, version).commit()
    }

    /**
     * The folder the library runs as if it were the yt-dlp file.
     *
     * Python keeps compiled code next to unpacked modules. From the packed file
     * it compiles everything again on every run, which doubles the start-up time.
     */
    private fun installedCopy(context: Context) = File(
        context.noBackupFilesDir,
        "${YoutubeDL.baseName}/${YoutubeDL.ytdlpDirName}/${YoutubeDL.ytdlpBin}"
    )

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

    private fun reply(exitCode: Int, out: String, err: String): Map<String, Any> =
        mapOf("exitCode" to exitCode, "stdout" to out, "stderr" to err)
}
