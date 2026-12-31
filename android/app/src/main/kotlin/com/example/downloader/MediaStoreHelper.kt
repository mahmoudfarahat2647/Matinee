package com.example.downloader

import android.Manifest
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ContentUris
import android.content.ContentValues
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaScannerConnection
import android.media.ThumbnailUtils
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.provider.OpenableColumns
import android.util.Size
import android.webkit.MimeTypeMap
import androidx.annotation.RequiresApi
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileInputStream
import java.io.FileNotFoundException
import java.io.FileOutputStream
import java.io.IOException
import java.net.HttpURLConnection
import java.net.URL
import java.util.concurrent.FutureTask
import java.util.concurrent.TimeUnit

object MediaStoreHelper {

    const val DOWNLOAD_SUBFOLDER = "Matinee"
    const val OPEN_OPENED = "opened"
    const val OPEN_NO_APP = "no_app"
    const val OPEN_MISSING = "missing"
    const val OPEN_FAILED = "failed"
    const val SHARE_SHARED = "shared"
    const val SHARE_MISSING = "missing"
    const val SHARE_FAILED = "failed"
    const val DELETE_DELETED = "deleted"
    const val DELETE_NOT_DELETED = "not_deleted"
    const val DELETE_FAILED = "failed"
    const val STATUS_EXISTS = "exists"
    const val STATUS_MISSING = "missing"
    const val STATUS_UNKNOWN = "unknown"
    private const val THUMBNAIL_DIR = "thumbnails"
    private const val MAX_THUMBNAIL_PX = 480
    private const val THUMBNAIL_QUALITY = 80
    private const val THUMBNAIL_TIMEOUT_MS = 8000
    private const val THUMBNAIL_TOTAL_MS = 10_000L
    private const val MAX_THUMBNAIL_BYTES = 5 * 1024 * 1024

    data class SavedFile(
        val uri: String,
        val fileName: String?,
        val sizeBytes: Long?,
        val mimeType: String?
    )

    data class FileCheckResult(
        val status: String,
        val fileName: String? = null,
        val sizeBytes: Long? = null
    )

    fun saveToDownloads(
        context: Context,
        tempPath: String,
        fileName: String,
        mimeType: String
    ): SavedFile {
        val mime = mimeType.ifBlank { mimeFromName(fileName) }
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            saveViaMediaStore(context, tempPath, fileName, mime)
        } else {
            saveLegacy(context, tempPath, fileName, mime)
        }
    }

    /**
     * Saves a small JPEG copy in `filesDir/thumbnails/<jobId>.jpg`.
     *
     * Tries [thumbnailUrl] first, then falls back to a frame from [savedUri].
     * Returns null when no thumbnail can be produced; never throws.
     */
    fun saveThumbnail(
        context: Context,
        jobId: String,
        savedUri: String,
        mimeType: String?,
        thumbnailUrl: String?
    ): String? {
        val safeId = jobId.replace(Regex("[^A-Za-z0-9._-]"), "_").ifBlank { "thumb" }
        val dir = File(context.filesDir, THUMBNAIL_DIR)
        val outFile = File(dir, "$safeId.jpg")
        val tempOut = File(dir, "$safeId.jpg.tmp")
        var source: Bitmap? = null
        var scaled: Bitmap? = null
        return try {
            val mime = mimeType?.takeIf { it.isNotBlank() } ?: mimeFromName(savedUri)
            source = sitePictureInTime(thumbnailUrl)
                ?: mediaThumbnailBitmap(context, savedUri, mime)
                ?: return null
            if (!dir.exists()) {
                dir.mkdirs()
            }
            val bitmap = scaleDown(source, MAX_THUMBNAIL_PX)
            if (bitmap !== source) scaled = bitmap
            FileOutputStream(tempOut).use { output ->
                if (!bitmap.compress(Bitmap.CompressFormat.JPEG, THUMBNAIL_QUALITY, output)) {
                    return null
                }
            }
            if (tempOut.renameTo(outFile)) {
                outFile.absolutePath
            } else {
                tempOut.copyTo(outFile, overwrite = true)
                tempOut.delete()
                outFile.absolutePath
            }
        } catch (_: Exception) {
            try {
                if (tempOut.exists()) tempOut.delete()
            } catch (_: Exception) {
            }
            null
        } finally {
            scaled?.recycle()
            source?.recycle()
        }
    }

    /**
     * Builds an ACTION_VIEW intent for a saved MediaStore URI or Android 7-9
     * file path (wrapped via FileProvider). Runs off the main thread because
     * FileProvider and ContentResolver.getType touch storage/binder.
     */
    fun prepareOpenIntent(
        context: Context,
        uriString: String,
        fileName: String?,
        mimeType: String?
    ): Intent? {
        return try {
            val uri = resolveUri(context, uriString) ?: return null
            val mime = resolveMimeType(context, uriString, uri, fileName, mimeType)
            Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, mime)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
        } catch (_: Exception) {
            null
        }
    }

    /**
     * Launches an ACTION_VIEW intent prepared by [prepareOpenIntent].
     *
     * Calls startActivity directly instead of resolveActivity so Android 11+
     * package visibility rules cannot falsely report no player app.
     */
    fun startOpenIntent(context: Context, intent: Intent?): String {
        if (intent == null) return OPEN_FAILED
        return try {
            if (context !is Activity) {
                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            context.startActivity(intent)
            OPEN_OPENED
        } catch (_: ActivityNotFoundException) {
            OPEN_NO_APP
        } catch (_: Exception) {
            OPEN_FAILED
        }
    }

    /**
     * Builds an ACTION_SEND chooser intent carrying the saved file itself.
     *
     * Attaches ClipData and FLAG_GRANT_READ_URI_PERMISSION explicitly so
     * Android 10-18+ grants read access to whichever app the user picks.
     */
    fun prepareShareIntent(
        context: Context,
        uriString: String,
        fileName: String?,
        mimeType: String?
    ): Intent? {
        return try {
            val uri = resolveUri(context, uriString) ?: return null
            val mime = resolveMimeType(context, uriString, uri, fileName, mimeType)
            val send = Intent(Intent.ACTION_SEND).apply {
                type = mime
                putExtra(Intent.EXTRA_STREAM, uri)
                clipData = ClipData.newRawUri(fileName ?: uri.lastPathSegment, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            Intent.createChooser(send, null).apply {
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
        } catch (_: Exception) {
            null
        }
    }

    /** Launches a share chooser prepared by [prepareShareIntent]. */
    fun startShareIntent(context: Context, intent: Intent?): String {
        if (intent == null) return SHARE_FAILED
        return try {
            if (context !is Activity) {
                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            context.startActivity(intent)
            SHARE_SHARED
        } catch (_: Exception) {
            SHARE_FAILED
        }
    }

    /**
     * Deletes a saved file from Downloads.
     *
     * On Android 10+ MediaStore returns 0 without throwing when a URI is gone
     * or no longer owned by this app; treat 0 as [DELETE_NOT_DELETED], never
     * as success. On Android 7-9 rescans the deleted path for gallery apps.
     */
    fun deleteFile(context: Context, uriString: String): String {
        if (uriString.isBlank()) return DELETE_NOT_DELETED
        return try {
            if (uriString.startsWith("content://")) {
                val uri = Uri.parse(uriString)
                val deleted = context.contentResolver.delete(uri, null, null)
                if (deleted > 0) DELETE_DELETED else DELETE_NOT_DELETED
            } else {
                val path = uriString.removePrefix("file://")
                val file = File(path)
                if (!file.exists()) return DELETE_NOT_DELETED
                if (!file.delete()) return DELETE_NOT_DELETED
                try {
                    MediaScannerConnection.scanFile(
                        context,
                        arrayOf(path),
                        null,
                        null
                    )
                } catch (_: Exception) {
                }
                DELETE_DELETED
            }
        } catch (_: Exception) {
            DELETE_FAILED
        }
    }

    /**
     * Checks whether [uriString] still exists and reads its current display
     * name and size from Android.
     *
     * On Android 11+ also checks `IS_TRASHED`. Any unexpected query/open error
     * returns [STATUS_UNKNOWN], never [STATUS_MISSING].
     */
    fun checkFile(context: Context, uriString: String): FileCheckResult {
        if (uriString.isBlank()) return FileCheckResult(STATUS_MISSING)
        return if (uriString.startsWith("content://")) {
            checkContentUri(context, uriString)
        } else {
            checkLegacyPath(context, uriString)
        }
    }

    private fun checkContentUri(context: Context, uriString: String): FileCheckResult {
        return try {
            val uri = Uri.parse(uriString)
            val projection = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                arrayOf(
                    OpenableColumns.DISPLAY_NAME,
                    OpenableColumns.SIZE,
                    MediaStore.MediaColumns.IS_TRASHED
                )
            } else {
                arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE)
            }
            val cursor = context.contentResolver.query(uri, projection, null, null, null)
                ?: return FileCheckResult(STATUS_UNKNOWN)
            val meta = cursor.use { c ->
                if (!c.moveToFirst()) return FileCheckResult(STATUS_MISSING)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
                    val trashedIdx = c.getColumnIndex(MediaStore.MediaColumns.IS_TRASHED)
                    if (trashedIdx >= 0 && !c.isNull(trashedIdx) && c.getInt(trashedIdx) == 1) {
                        return FileCheckResult(STATUS_MISSING)
                    }
                }
                val nameIdx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                val sizeIdx = c.getColumnIndex(OpenableColumns.SIZE)
                val name = if (nameIdx >= 0 && !c.isNull(nameIdx)) {
                    c.getString(nameIdx)?.takeIf { it.isNotEmpty() }
                } else {
                    null
                }
                val size = if (sizeIdx >= 0 && !c.isNull(sizeIdx)) {
                    c.getLong(sizeIdx)
                } else {
                    null
                }
                name to size
            }
            // On Android 10 a deleted file's MediaStore row can remain until a
            // scan; opening its descriptor confirms the underlying file exists.
            // A null descriptor means the provider failed, not that the file did.
            try {
                val fd = context.contentResolver.openAssetFileDescriptor(uri, "r")
                    ?: return FileCheckResult(STATUS_UNKNOWN)
                fd.close()
            } catch (_: FileNotFoundException) {
                return FileCheckResult(STATUS_MISSING)
            } catch (_: Exception) {
                return FileCheckResult(STATUS_UNKNOWN)
            }
            FileCheckResult(STATUS_EXISTS, meta.first, meta.second)
        } catch (_: Exception) {
            FileCheckResult(STATUS_UNKNOWN)
        }
    }

    private fun checkLegacyPath(context: Context, uriString: String): FileCheckResult {
        return try {
            val path = uriString.removePrefix("file://")
            val file = File(path)
            if (!file.exists() || !file.isFile) {
                // Without the permission or the storage every file looks gone.
                if (!canReadDownloads(context)) return FileCheckResult(STATUS_UNKNOWN)
                FileCheckResult(STATUS_MISSING)
            } else {
                FileCheckResult(
                    status = STATUS_EXISTS,
                    fileName = file.name.takeIf { it.isNotEmpty() },
                    sizeBytes = file.length()
                )
            }
        } catch (_: Exception) {
            FileCheckResult(STATUS_UNKNOWN)
        }
    }

    /** Whether Android 7-9 lets the app see the files in Downloads now. */
    private fun canReadDownloads(context: Context): Boolean {
        val state = Environment.getExternalStorageState()
        val mounted = state == Environment.MEDIA_MOUNTED ||
            state == Environment.MEDIA_MOUNTED_READ_ONLY
        return mounted && ContextCompat.checkSelfPermission(
            context,
            Manifest.permission.WRITE_EXTERNAL_STORAGE
        ) == PackageManager.PERMISSION_GRANTED
    }

    private fun resolveUri(context: Context, uriString: String): Uri? {
        return if (uriString.startsWith("content://")) {
            Uri.parse(uriString)
        } else {
            val path = uriString.removePrefix("file://")
            val file = File(path)
            if (!file.exists()) return null
            FileProvider.getUriForFile(
                context,
                "${context.packageName}.fileprovider",
                file
            )
        }
    }

    private fun resolveMimeType(
        context: Context,
        uriString: String,
        uri: Uri,
        fileName: String?,
        mimeType: String?
    ): String {
        return mimeType?.takeIf { it.isNotBlank() }
            ?: if (uriString.startsWith("content://")) {
                try {
                    context.contentResolver.getType(uri)?.takeIf { it.isNotBlank() }
                } catch (_: Exception) {
                    null
                }
            } else {
                null
            }
            ?: mimeFromName(fileName?.takeIf { it.isNotBlank() } ?: uriString)
    }

    @RequiresApi(Build.VERSION_CODES.Q)
    private fun saveViaMediaStore(
        context: Context,
        tempPath: String,
        fileName: String,
        mimeType: String
    ): SavedFile {
        val resolver = context.contentResolver
        val values = ContentValues().apply {
            put(MediaStore.Downloads.DISPLAY_NAME, fileName)
            put(MediaStore.Downloads.MIME_TYPE, mimeType)
            put(
                MediaStore.Downloads.RELATIVE_PATH,
                "${Environment.DIRECTORY_DOWNLOADS}/$DOWNLOAD_SUBFOLDER"
            )
            put(MediaStore.Downloads.IS_PENDING, 1)
        }
        val uri = resolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
            ?: throw IOException("Failed to create MediaStore entry")
        try {
            val tempFile = File(tempPath)
            resolver.openOutputStream(uri)?.use { output ->
                FileInputStream(tempFile).use { input ->
                    input.copyTo(output, 8192)
                }
            } ?: throw IOException("Failed to open output stream")
            values.clear()
            values.put(MediaStore.Downloads.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
            try {
                tempFile.delete()
            } catch (_: Exception) {
            }
            val (realName, realSize) = querySavedMeta(context, uri)
            return SavedFile(
                uri = uri.toString(),
                fileName = realName,
                sizeBytes = realSize,
                mimeType = mimeType
            )
        } catch (e: Exception) {
            try {
                resolver.delete(uri, null, null)
            } catch (_: Exception) {
            }
            if (e is IOException) throw e
            throw IOException("Failed to save to Downloads: ${e.message}", e)
        }
    }

    private fun querySavedMeta(context: Context, uri: Uri): Pair<String?, Long?> {
        return try {
            context.contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE),
                null,
                null,
                null
            )?.use { cursor ->
                if (!cursor.moveToFirst()) return null to null
                val nameIdx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                val sizeIdx = cursor.getColumnIndex(OpenableColumns.SIZE)
                val name = if (nameIdx >= 0 && !cursor.isNull(nameIdx)) {
                    cursor.getString(nameIdx)?.takeIf { it.isNotEmpty() }
                } else {
                    null
                }
                val size = if (sizeIdx >= 0 && !cursor.isNull(sizeIdx)) {
                    cursor.getLong(sizeIdx)
                } else {
                    null
                }
                name to size
            } ?: (null to null)
        } catch (_: Exception) {
            null to null
        }
    }

    @Suppress("DEPRECATION")
    private fun saveLegacy(
        context: Context,
        tempPath: String,
        fileName: String,
        mimeType: String
    ): SavedFile {
        val downloadsDir =
            Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
        val dir = File(downloadsDir, DOWNLOAD_SUBFOLDER)
        if (!dir.exists()) {
            dir.mkdirs()
        }
        val target = resolveCollision(dir, fileName)
        try {
            val tempFile = File(tempPath)
            FileInputStream(tempFile).use { input ->
                FileOutputStream(target).use { output ->
                    input.copyTo(output, 8192)
                }
            }
            try {
                tempFile.delete()
            } catch (_: Exception) {
            }
            val realName = try {
                target.name.takeIf { it.isNotEmpty() }
            } catch (_: Exception) {
                null
            }
            val realSize = try {
                if (target.exists()) target.length() else null
            } catch (_: Exception) {
                null
            }
            try {
                MediaScannerConnection.scanFile(
                    context,
                    arrayOf(target.absolutePath),
                    arrayOf(mimeType),
                    null
                )
            } catch (_: Exception) {
            }
            return SavedFile(
                uri = target.absolutePath,
                fileName = realName,
                sizeBytes = realSize,
                mimeType = mimeType
            )
        } catch (e: Exception) {
            try {
                target.delete()
            } catch (_: Exception) {
            }
            if (e is IOException) throw e
            throw IOException("Failed to save to Downloads: ${e.message}", e)
        }
    }

    /**
     * Loads the site's picture, giving up after [THUMBNAIL_TOTAL_MS] in all:
     * the timeouts of the connection only limit each wait, and the next
     * download waits for this one.
     */
    private fun sitePictureInTime(thumbnailUrl: String?): Bitmap? {
        if (thumbnailUrl.isNullOrBlank()) return null
        val task = FutureTask { downloadThumbnailBitmap(thumbnailUrl) }
        Thread(task, "thumbnail").start()
        return try {
            task.get(THUMBNAIL_TOTAL_MS, TimeUnit.MILLISECONDS)
        } catch (_: Exception) {
            // Interrupts the thread, which then stops at its next read.
            task.cancel(true)
            null
        }
    }

    private fun downloadThumbnailBitmap(thumbnailUrl: String?): Bitmap? {
        val raw = thumbnailUrl?.trim()?.takeIf { it.isNotEmpty() } ?: return null
        var connection: HttpURLConnection? = null
        return try {
            val url = URL(raw)
            if (url.protocol != "https" && url.protocol != "http") return null
            connection = (url.openConnection() as HttpURLConnection).apply {
                connectTimeout = THUMBNAIL_TIMEOUT_MS
                readTimeout = THUMBNAIL_TIMEOUT_MS
                instanceFollowRedirects = true
                requestMethod = "GET"
            }
            if (connection.responseCode !in 200..299) return null
            val bytes = connection.inputStream.use { input ->
                val buffer = ByteArray(8192)
                val out = ByteArrayOutputStream()
                var total = 0
                while (true) {
                    val read = input.read(buffer)
                    if (read == -1) break
                    if (Thread.currentThread().isInterrupted) return null
                    total += read
                    if (total > MAX_THUMBNAIL_BYTES) return null
                    out.write(buffer, 0, read)
                }
                out.toByteArray()
            }
            val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, bounds)
            if (bounds.outWidth <= 0 || bounds.outHeight <= 0) return null
            val options = BitmapFactory.Options().apply {
                inSampleSize = sampleSizeFor(bounds.outWidth, bounds.outHeight, MAX_THUMBNAIL_PX)
            }
            BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
        } catch (_: Exception) {
            null
        } finally {
            connection?.disconnect()
        }
    }

    private fun mediaThumbnailBitmap(
        context: Context,
        savedUri: String,
        mimeType: String
    ): Bitmap? {
        return try {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                val uri = Uri.parse(savedUri)
                val thumbUri = thumbnailUriFor(uri, mimeType)
                context.contentResolver.loadThumbnail(
                    thumbUri,
                    Size(MAX_THUMBNAIL_PX, MAX_THUMBNAIL_PX),
                    null
                )
            } else {
                if (!mimeType.startsWith("video/")) return null
                @Suppress("DEPRECATION")
                ThumbnailUtils.createVideoThumbnail(
                    savedUri,
                    MediaStore.Images.Thumbnails.MINI_KIND
                )
            }
        } catch (_: Exception) {
            null
        }
    }

    /**
     * Android 10 throws when `loadThumbnail` receives a `downloads` URI;
     * use the matching video/audio row URI (same numeric id).
     */
    @RequiresApi(Build.VERSION_CODES.Q)
    private fun thumbnailUriFor(uri: Uri, mimeType: String): Uri {
        if (Build.VERSION.SDK_INT != Build.VERSION_CODES.Q) return uri
        if (!uri.path.orEmpty().contains("/downloads/")) return uri
        return try {
            val id = ContentUris.parseId(uri)
            when {
                mimeType.startsWith("video/") ->
                    ContentUris.withAppendedId(MediaStore.Video.Media.EXTERNAL_CONTENT_URI, id)
                mimeType.startsWith("audio/") ->
                    ContentUris.withAppendedId(MediaStore.Audio.Media.EXTERNAL_CONTENT_URI, id)
                else -> uri
            }
        } catch (_: Exception) {
            uri
        }
    }

    private fun sampleSizeFor(width: Int, height: Int, maxPx: Int): Int {
        var sample = 1
        var longest = maxOf(width, height)
        while (longest / 2 >= maxPx) {
            sample *= 2
            longest /= 2
        }
        return sample
    }

    private fun scaleDown(bitmap: Bitmap, maxPx: Int): Bitmap {
        val longest = maxOf(bitmap.width, bitmap.height)
        if (longest <= maxPx) return bitmap
        val ratio = maxPx.toFloat() / longest.toFloat()
        val targetW = maxOf(1, Math.round(bitmap.width * ratio))
        val targetH = maxOf(1, Math.round(bitmap.height * ratio))
        return Bitmap.createScaledBitmap(bitmap, targetW, targetH, true)
    }

    private fun resolveCollision(dir: File, name: String): File {
        var candidate = File(dir, name)
        if (!candidate.exists()) return candidate
        val dotIndex = name.lastIndexOf('.')
        val base: String
        val ext: String
        if (dotIndex > 0) {
            base = name.substring(0, dotIndex)
            ext = name.substring(dotIndex)
        } else {
            base = name
            ext = ""
        }
        var i = 1
        while (true) {
            candidate = File(dir, "$base($i)$ext")
            if (!candidate.exists()) return candidate
            i++
        }
    }

    private fun mimeFromName(name: String): String {
        val dot = name.lastIndexOf('.')
        val ext = if (dot >= 0 && dot < name.length - 1) {
            name.substring(dot + 1).lowercase()
        } else {
            MimeTypeMap.getFileExtensionFromUrl(name)?.lowercase()
        }
        if (!ext.isNullOrEmpty()) {
            val mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext)
            if (!mime.isNullOrEmpty()) return mime
        }
        return "application/octet-stream"
    }
}
