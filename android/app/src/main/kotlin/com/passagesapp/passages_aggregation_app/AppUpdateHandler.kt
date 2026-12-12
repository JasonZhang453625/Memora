package com.passagesapp.passages_aggregation_app

import android.app.Activity
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInfo
import android.content.pm.PackageInstaller
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.FileOutputStream
import java.io.IOException
import java.lang.ref.WeakReference
import java.net.HttpURLConnection
import java.net.SocketTimeoutException
import java.net.URL
import java.security.MessageDigest
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.max
import kotlin.math.roundToInt

class AppUpdateHandler(activity: Activity) : EventChannel.StreamHandler {
    private val appContext: Context = activity.applicationContext
    private val activityRef = WeakReference(activity)
    private val mainHandler = Handler(Looper.getMainLooper())
    private val executor = Executors.newCachedThreadPool()
    private val nextDownloadId = AtomicLong(1L)

    @Volatile
    private var eventSink: EventChannel.EventSink? = null

    @Volatile
    private var activeDownload: ActiveDownload? = null

    private class ActiveDownload(
        val id: Long,
        val partFile: File,
        val cancelled: AtomicBoolean = AtomicBoolean(false),
        @Volatile var connection: HttpURLConnection? = null,
    ) {
        fun cancel(discardPartial: Boolean) {
            cancelled.set(true)
            try {
                connection?.disconnect()
            } catch (_: Exception) {
                // Ignore socket close races during cancellation.
            }
            if (discardPartial && partFile.exists()) {
                partFile.delete()
            }
        }
    }

    init {
        UpdateInstallEvents.attachActivity(activity)
        UpdateInstallEvents.setListener { event -> emitEvent(event) }
    }

    fun dispose() {
        activeDownload?.cancel(discardPartial = false)
        activeDownload = null
        UpdateInstallEvents.setListener(null)
        activityRef.get()?.let(UpdateInstallEvents::detachActivity)
        eventSink = null
        executor.shutdownNow()
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "getSupportedAbis" -> result.success(Build.SUPPORTED_ABIS.toList())
            "findCachedUpdate" -> findCachedUpdate(call, result)
            "startDownload" -> startDownload(call, result)
            "cancelDownload" -> cancelDownload(call, result)
            "verifyUpdate" -> verifyUpdate(call, result)
            "cleanupStaleUpdates" -> cleanupStaleUpdates(call, result)
            "canRequestPackageInstalls" -> result.success(canRequestPackageInstalls())
            "openInstallPermissionSettings" -> openInstallPermissionSettings(result)
            "installUpdate" -> installUpdate(call, result)
            else -> result.notImplemented()
        }
    }

    private fun findCachedUpdate(call: MethodCall, result: MethodChannel.Result) {
        val version = call.argument<String>("version")
        val expectedVersionCode = call.argument<Number>("expectedVersionCode")?.toLong()
        val expectedSize = call.argument<Number>("expectedSize")?.toLong()
        val expectedSha256 = call.argument<String>("expectedSha256")?.lowercase()
        if (version == null || !VERSION_PATTERN.matches(version) ||
            expectedVersionCode == null || expectedSize == null ||
            expectedSha256 == null || !SHA256_PATTERN.matches(expectedSha256)
        ) {
            result.success(null)
            return
        }

        executor.execute {
            val candidate = managedApkFile(version, expectedSha256)
            if (!candidate.isFile) {
                postSuccess(result, null)
                return@execute
            }
            try {
                verifyApkInternal(
                    file = candidate,
                    expectedVersionCode = expectedVersionCode,
                    expectedSize = expectedSize,
                    expectedSha256 = expectedSha256,
                )
                postSuccess(result, candidate.absolutePath)
            } catch (_: Exception) {
                // Corrupt or mismatched cached file: remove so a fresh download succeeds.
                candidate.delete()
                postSuccess(result, null)
            }
        }
    }

    private fun startDownload(call: MethodCall, result: MethodChannel.Result) {
        val rawUrl = call.argument<String>("url")
        val version = call.argument<String>("version")
        val expectedSize = call.argument<Number>("expectedSize")?.toLong()
        val expectedSha256 = call.argument<String>("expectedSha256")?.lowercase()
        val url = rawUrl?.let(Uri::parse)

        if (url == null || url.scheme != "https" || url.host.isNullOrBlank()) {
            result.error("INVALID_URL", "Update URL must use HTTPS", null)
            return
        }
        if (version == null || !VERSION_PATTERN.matches(version)) {
            result.error("INVALID_VERSION", "Invalid update version", null)
            return
        }
        if (expectedSize == null || expectedSize <= 0L ||
            expectedSha256 == null || !SHA256_PATTERN.matches(expectedSha256)
        ) {
            result.error("INVALID_METADATA", "Invalid expected size or SHA-256", null)
            return
        }

        val updateDir = managedUpdateDirectory()
        if (!updateDir.exists() && !updateDir.mkdirs()) {
            result.error("STORAGE_UNAVAILABLE", "Could not create update directory", null)
            return
        }

        val finalFile = managedApkFile(version, expectedSha256)
        val partFile = File(updateDir, "${finalFile.name}.part")

        // Cancel any previous download task before starting a new one.
        activeDownload?.cancel(discardPartial = false)

        val downloadId = nextDownloadId.getAndIncrement()
        val task = ActiveDownload(id = downloadId, partFile = partFile)
        activeDownload = task

        result.success(mapOf("id" to downloadId, "filePath" to finalFile.absolutePath))

        executor.execute {
            runResumableDownload(
                task = task,
                initialUrl = rawUrl,
                finalFile = finalFile,
                expectedSize = expectedSize,
            )
        }
    }

    private fun runResumableDownload(
        task: ActiveDownload,
        initialUrl: String,
        finalFile: File,
        expectedSize: Long,
    ) {
        try {
            val updateDir = finalFile.parentFile ?: managedUpdateDirectory()
            if (task.partFile.exists() && task.partFile.length() > expectedSize) {
                task.partFile.delete()
            }

            // If the partial file already reached expectedSize, promote and let verifyUpdate validate it.
            if (task.partFile.exists() && task.partFile.length() == expectedSize) {
                promotePartFile(task.partFile, finalFile)
                if (!task.cancelled.get()) {
                    emitEvent(
                        mapOf(
                            "type" to "downloadCompleted",
                            "downloadId" to task.id,
                            "filePath" to finalFile.absolutePath,
                        ),
                    )
                }
                return
            }

            var existingBytes = if (task.partFile.isFile) task.partFile.length() else 0L
            var retriedFromZero = false

            while (true) {
                if (task.cancelled.get()) {
                    emitEvent(mapOf("type" to "downloadCancelled", "downloadId" to task.id))
                    return
                }

                val remainingNeeded = max(0L, expectedSize - existingBytes)
                if (updateDir.usableSpace < remainingNeeded + STORAGE_SAFETY_MARGIN_BYTES) {
                    emitEvent(
                        mapOf(
                            "type" to "downloadFailed",
                            "downloadId" to task.id,
                            "errorCode" to "insufficient-storage",
                            "message" to "Not enough free storage space for update",
                            "canResume" to (existingBytes > 0L),
                        ),
                    )
                    return
                }

                val connection = openHttpsConnectionWithRedirects(
                    initialUrl = initialUrl,
                    rangeStart = if (existingBytes > 0L) existingBytes else null,
                    task = task,
                )

                try {
                    val statusCode = connection.responseCode
                    if (statusCode == 416 && existingBytes > 0L && !retriedFromZero) {
                        // Partial file offset is invalid on server; reset and retry once from byte 0.
                        task.partFile.delete()
                        existingBytes = 0L
                        retriedFromZero = true
                        continue
                    }

                    val appendMode: Boolean
                    val totalBytes: Long
                    when (statusCode) {
                        HttpURLConnection.HTTP_PARTIAL -> {
                            appendMode = existingBytes > 0L
                            val contentLength = connection.contentLengthLong
                            totalBytes = parseTotalFromContentRange(
                                connection.getHeaderField("Content-Range"),
                            ) ?: if (contentLength > 0L) existingBytes + contentLength else expectedSize
                        }
                        HttpURLConnection.HTTP_OK -> {
                            appendMode = false
                            existingBytes = 0L
                            val contentLength = connection.contentLengthLong
                            totalBytes = if (contentLength > 0L) contentLength else expectedSize
                        }
                        else -> {
                            emitEvent(
                                mapOf(
                                    "type" to "downloadFailed",
                                    "downloadId" to task.id,
                                    "errorCode" to "download-http-$statusCode",
                                    "message" to "HTTP $statusCode",
                                    "canResume" to (existingBytes > 0L),
                                ),
                            )
                            return
                        }
                    }

                    var downloaded = existingBytes
                    var lastEmitMs = 0L
                    var sampleStartMs = System.nanoTime() / 1_000_000L
                    var sampleStartBytes = downloaded
                    var smoothedBytesPerSec = 0.0

                    emitProgress(
                        downloadId = task.id,
                        downloadedBytes = downloaded,
                        totalBytes = totalBytes,
                        bytesPerSecond = null,
                        etaSeconds = null,
                    )

                    connection.inputStream.use { input ->
                        FileOutputStream(task.partFile, appendMode).use { output ->
                            val buffer = ByteArray(DOWNLOAD_BUFFER_SIZE)
                            while (true) {
                                if (task.cancelled.get()) {
                                    output.flush()
                                    emitEvent(
                                        mapOf(
                                            "type" to "downloadCancelled",
                                            "downloadId" to task.id,
                                        ),
                                    )
                                    return
                                }
                                val read = input.read(buffer)
                                if (read < 0) break
                                if (read == 0) continue
                                output.write(buffer, 0, read)
                                downloaded += read

                                val nowMs = System.nanoTime() / 1_000_000L
                                if (nowMs - lastEmitMs >= PROGRESS_EMIT_INTERVAL_MS) {
                                    val elapsedMs = nowMs - sampleStartMs
                                    if (elapsedMs >= 300L) {
                                        val deltaBytes = downloaded - sampleStartBytes
                                        val instantRate = deltaBytes * 1000.0 / elapsedMs
                                        smoothedBytesPerSec = if (smoothedBytesPerSec <= 0.0) {
                                            instantRate
                                        } else {
                                            smoothedBytesPerSec * 0.65 + instantRate * 0.35
                                        }
                                        sampleStartMs = nowMs
                                        sampleStartBytes = downloaded
                                    }
                                    val etaSec = if (smoothedBytesPerSec > 100.0 && totalBytes > downloaded) {
                                        ((totalBytes - downloaded) / smoothedBytesPerSec).roundToInt()
                                    } else {
                                        null
                                    }
                                    emitProgress(
                                        downloadId = task.id,
                                        downloadedBytes = downloaded,
                                        totalBytes = totalBytes,
                                        bytesPerSecond = if (smoothedBytesPerSec > 0.0) smoothedBytesPerSec else null,
                                        etaSeconds = etaSec,
                                    )
                                    lastEmitMs = nowMs
                                }
                            }
                            output.flush()
                        }
                    }

                    if (task.cancelled.get()) {
                        emitEvent(mapOf("type" to "downloadCancelled", "downloadId" to task.id))
                        return
                    }

                    if (downloaded < expectedSize) {
                        emitEvent(
                            mapOf(
                                "type" to "downloadFailed",
                                "downloadId" to task.id,
                                "errorCode" to "download-failed",
                                "message" to "Download stream ended early ($downloaded / $expectedSize)",
                                "canResume" to (downloaded > 0L),
                            ),
                        )
                        return
                    }
                    if (downloaded > expectedSize) {
                        task.partFile.delete()
                        emitEvent(
                            mapOf(
                                "type" to "downloadFailed",
                                "downloadId" to task.id,
                                "errorCode" to "verification-failed",
                                "message" to "Downloaded bytes exceeded expected size",
                                "canResume" to false,
                            ),
                        )
                        return
                    }

                    emitProgress(
                        downloadId = task.id,
                        downloadedBytes = downloaded,
                        totalBytes = expectedSize,
                        bytesPerSecond = if (smoothedBytesPerSec > 0.0) smoothedBytesPerSec else null,
                        etaSeconds = 0,
                    )

                    promotePartFile(task.partFile, finalFile)
                    emitEvent(
                        mapOf(
                            "type" to "downloadCompleted",
                            "downloadId" to task.id,
                            "filePath" to finalFile.absolutePath,
                        ),
                    )
                    return
                } finally {
                    task.connection = null
                    connection.disconnect()
                }
            }
        } catch (error: Exception) {
            if (task.cancelled.get()) {
                emitEvent(mapOf("type" to "downloadCancelled", "downloadId" to task.id))
                return
            }
            val errorCode = when {
                error is SocketTimeoutException -> "network-timeout"
                isInsufficientStorageError(error) -> "insufficient-storage"
                else -> "download-failed"
            }
            emitEvent(
                mapOf(
                    "type" to "downloadFailed",
                    "downloadId" to task.id,
                    "errorCode" to errorCode,
                    "message" to error.message,
                    "canResume" to (task.partFile.isFile && task.partFile.length() > 0L),
                ),
            )
        } finally {
            if (activeDownload === task) {
                activeDownload = null
            }
        }
    }

    private fun openHttpsConnectionWithRedirects(
        initialUrl: String,
        rangeStart: Long?,
        task: ActiveDownload,
    ): HttpURLConnection {
        var currentUrl = initialUrl
        for (hop in 0..MAX_REDIRECTS) {
            val parsed = URL(currentUrl)
            if (!parsed.protocol.equals("https", ignoreCase = true)) {
                throw IOException("Refusing non-HTTPS update download URL")
            }
            val connection = (parsed.openConnection() as HttpURLConnection).apply {
                instanceFollowRedirects = false
                connectTimeout = CONNECT_TIMEOUT_MS
                readTimeout = READ_TIMEOUT_MS
                requestMethod = "GET"
                setRequestProperty("User-Agent", "Memora-Android-Updater")
                setRequestProperty("Accept", "*/*")
                if (rangeStart != null && rangeStart > 0L) {
                    setRequestProperty("Range", "bytes=$rangeStart-")
                }
            }
            task.connection = connection
            val code = connection.responseCode
            if (code == HttpURLConnection.HTTP_MOVED_PERM ||
                code == HttpURLConnection.HTTP_MOVED_TEMP ||
                code == HttpURLConnection.HTTP_SEE_OTHER ||
                code == 307 ||
                code == 308
            ) {
                val location = connection.getHeaderField("Location")
                connection.disconnect()
                task.connection = null
                if (location.isNullOrBlank()) {
                    throw IOException("Redirect without Location header")
                }
                currentUrl = URL(parsed, location).toString()
                continue
            }
            return connection
        }
        throw IOException("Too many redirects while downloading update")
    }

    private fun cancelDownload(call: MethodCall, result: MethodChannel.Result) {
        val requestedId = call.argument<Number>("id")?.toLong()
        val discardPartial = call.argument<Boolean>("discardPartial") ?: false
        val current = activeDownload
        if (current != null && (requestedId == null || current.id == requestedId)) {
            current.cancel(discardPartial = discardPartial)
            activeDownload = null
        }
        result.success(null)
    }

    private fun verifyUpdate(call: MethodCall, result: MethodChannel.Result) {
        val filePath = call.argument<String>("filePath")
        val expectedVersionCode = call.argument<Number>("expectedVersionCode")?.toLong()
        val expectedSize = call.argument<Number>("expectedSize")?.toLong()
        val expectedSha256 = call.argument<String>("expectedSha256")?.lowercase()
        if (filePath == null || expectedVersionCode == null || expectedSize == null ||
            expectedSha256 == null || !SHA256_PATTERN.matches(expectedSha256)
        ) {
            result.error("INVALID_VERIFICATION", "Invalid update verification values", null)
            return
        }

        executor.execute {
            try {
                verifyApkInternal(
                    file = File(filePath),
                    expectedVersionCode = expectedVersionCode,
                    expectedSize = expectedSize,
                    expectedSha256 = expectedSha256,
                )
                postSuccess(result, null)
            } catch (error: VerificationFailure) {
                postError(result, error.code, error.message)
            } catch (error: Exception) {
                postError(result, "VERIFY_FAILED", error.message)
            }
        }
    }

    private class VerificationFailure(val code: String, message: String) : Exception(message)

    private fun verifyApkInternal(
        file: File,
        expectedVersionCode: Long,
        expectedSize: Long,
        expectedSha256: String,
    ) {
        if (!isManagedUpdateFile(file)) {
            throw VerificationFailure("VERIFY_FAILED", "Update file is outside managed storage")
        }
        if (!file.isFile) {
            throw VerificationFailure("VERIFY_FAILED", "Downloaded APK is missing")
        }
        if (file.length() != expectedSize) {
            throw VerificationFailure("VERIFY_FAILED", "APK file size does not match")
        }
        if (sha256(file) != expectedSha256) {
            throw VerificationFailure("VERIFY_FAILED", "APK SHA-256 does not match")
        }

        val archiveInfo = packageArchiveInfo(file)
            ?: throw VerificationFailure("VERIFY_FAILED", "Could not read APK package information")
        if (archiveInfo.packageName != appContext.packageName) {
            throw VerificationFailure("VERIFY_FAILED", "APK package name does not match")
        }
        val archiveVersionCode = versionCode(archiveInfo)
        if (archiveVersionCode != expectedVersionCode) {
            throw VerificationFailure("VERIFY_FAILED", "APK versionCode does not match manifest")
        }

        val installedInfo = installedPackageInfo()
        if (archiveVersionCode <= versionCode(installedInfo)) {
            throw VerificationFailure("VERIFY_FAILED", "APK versionCode is not newer than installed app")
        }
        val archiveSigners = signingDigests(archiveInfo)
        val installedSigners = signingDigests(installedInfo)
        if (archiveSigners.isEmpty() || archiveSigners != installedSigners) {
            throw VerificationFailure("SIGNATURE_MISMATCH", "APK signing certificate does not match")
        }
    }

    private fun cleanupStaleUpdates(call: MethodCall, result: MethodChannel.Result) {
        val keepSha256 = call.argument<String>("keepSha256")?.lowercase()
        val keepSuffix = keepSha256?.take(SHA_FILENAME_PREFIX_LEN)

        executor.execute {
            try {
                val updateDir = managedUpdateDirectory()
                if (updateDir.isDirectory) {
                    updateDir.listFiles()?.forEach { file ->
                        val keepThis = keepSuffix != null && file.name.contains("-$keepSuffix.apk")
                        if (!keepThis) {
                            file.delete()
                        }
                    }
                }
                // Clean up legacy external download folder from earlier versions.
                val legacyDownloads = appContext.getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS)
                val legacyDir = legacyDownloads?.let { File(it, "updates") }
                if (legacyDir != null && legacyDir.isDirectory) {
                    legacyDir.listFiles()?.forEach { it.delete() }
                }
                abandonStaleInstallSessions()
                postSuccess(result, null)
            } catch (_: Exception) {
                postSuccess(result, null)
            }
        }
    }

    private fun canRequestPackageInstalls(): Boolean {
        return Build.VERSION.SDK_INT < Build.VERSION_CODES.O ||
            appContext.packageManager.canRequestPackageInstalls()
    }

    private fun openInstallPermissionSettings(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) {
            result.success(null)
            return
        }
        try {
            val intent = Intent(
                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                Uri.parse("package:${appContext.packageName}"),
            )
            val activity = activityRef.get()
            if (activity != null && !activity.isFinishing && !activity.isDestroyed) {
                activity.startActivity(intent)
            } else {
                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                appContext.startActivity(intent)
            }
            result.success(null)
        } catch (error: Exception) {
            result.error("SETTINGS_FAILED", error.message, null)
        }
    }

    private fun installUpdate(call: MethodCall, result: MethodChannel.Result) {
        val filePath = call.argument<String>("filePath")
        if (filePath == null) {
            result.error("INVALID_INSTALL", "Missing update file", null)
            return
        }
        if (!canRequestPackageInstalls()) {
            result.error("INSTALL_PERMISSION_REQUIRED", "Install permission is required", null)
            return
        }

        executor.execute {
            var session: PackageInstaller.Session? = null
            try {
                val file = File(filePath)
                require(isManagedUpdateFile(file) && file.isFile) {
                    "Update file is invalid"
                }
                abandonStaleInstallSessions()

                val installer = appContext.packageManager.packageInstaller
                val parameters = PackageInstaller.SessionParams(
                    PackageInstaller.SessionParams.MODE_FULL_INSTALL,
                ).apply {
                    setAppPackageName(appContext.packageName)
                    setSize(file.length())
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        setInstallReason(PackageManager.INSTALL_REASON_USER)
                    }
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                        setRequireUserAction(PackageInstaller.SessionParams.USER_ACTION_NOT_REQUIRED)
                    }
                }
                val sessionId = installer.createSession(parameters)
                val openedSession = installer.openSession(sessionId)
                session = openedSession
                file.inputStream().use { input ->
                    openedSession.openWrite("base.apk", 0, file.length()).use { output ->
                        input.copyTo(output, DOWNLOAD_BUFFER_SIZE)
                        openedSession.fsync(output)
                    }
                }
                val statusIntent = Intent(appContext, UpdateInstallReceiver::class.java).apply {
                    action = UpdateInstallReceiver.ACTION_INSTALL_STATUS
                }
                val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
                    PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE
                } else {
                    PendingIntent.FLAG_UPDATE_CURRENT
                }
                val pendingIntent = PendingIntent.getBroadcast(
                    appContext,
                    sessionId,
                    statusIntent,
                    flags,
                )
                openedSession.commit(pendingIntent.intentSender)
                openedSession.close()
                session = null
                // Keep verified APK on disk so user cancellation or transient
                // failures can retry installation immediately without re-downloading.
                postSuccess(result, sessionId)
            } catch (error: Exception) {
                try {
                    session?.abandon()
                    session?.close()
                } catch (_: Exception) {
                    // Best-effort session cleanup.
                }
                val code = if (isInsufficientStorageError(error)) {
                    "INSUFFICIENT_STORAGE"
                } else {
                    "INSTALL_FAILED"
                }
                postError(result, code, error.message)
            }
        }
    }

    private fun abandonStaleInstallSessions() {
        try {
            val installer = appContext.packageManager.packageInstaller
            for (info in installer.mySessions) {
                if (info.appPackageName == appContext.packageName && !info.isActive) {
                    try {
                        installer.abandonSession(info.sessionId)
                    } catch (_: Exception) {
                        // Session may already be gone.
                    }
                }
            }
        } catch (_: Exception) {
            // Ignore PackageInstaller query issues on OEM ROMs.
        }
    }

    private fun managedUpdateDirectory(): File {
        return File(appContext.filesDir, "updates")
    }

    private fun managedApkFile(version: String, sha256: String): File {
        val shaPrefix = sha256.lowercase().take(SHA_FILENAME_PREFIX_LEN)
        return File(managedUpdateDirectory(), "Memora-v$version-$shaPrefix.apk")
    }

    private fun isManagedUpdateFile(file: File): Boolean {
        val directory = managedUpdateDirectory()
        val rootPath = directory.canonicalFile.path + File.separator
        return file.canonicalFile.path.startsWith(rootPath)
    }

    private fun promotePartFile(partFile: File, finalFile: File) {
        if (finalFile.exists()) finalFile.delete()
        if (!partFile.renameTo(finalFile)) {
            partFile.copyTo(finalFile, overwrite = true)
            partFile.delete()
        }
    }

    private fun parseTotalFromContentRange(header: String?): Long? {
        if (header.isNullOrBlank()) return null
        val slashIndex = header.lastIndexOf('/')
        if (slashIndex < 0 || slashIndex + 1 >= header.length) return null
        val totalPart = header.substring(slashIndex + 1).trim()
        if (totalPart == "*") return null
        return totalPart.toLongOrNull()
    }

    private fun isInsufficientStorageError(error: Throwable): Boolean {
        val msg = error.message?.lowercase() ?: return false
        return msg.contains("enospc") ||
            msg.contains("no space left") ||
            msg.contains("not enough space") ||
            msg.contains("storage")
    }

    private fun emitProgress(
        downloadId: Long,
        downloadedBytes: Long,
        totalBytes: Long,
        bytesPerSecond: Double?,
        etaSeconds: Int?,
    ) {
        emitEvent(
            mapOf(
                "type" to "downloadProgress",
                "downloadId" to downloadId,
                "downloadedBytes" to downloadedBytes,
                "totalBytes" to totalBytes,
                "bytesPerSecond" to bytesPerSecond,
                "etaSeconds" to etaSeconds,
            ),
        )
    }

    private fun emitEvent(payload: Map<String, Any?>) {
        mainHandler.post {
            eventSink?.success(payload)
        }
    }

    private fun postSuccess(result: MethodChannel.Result, value: Any?) {
        mainHandler.post { result.success(value) }
    }

    private fun postError(result: MethodChannel.Result, code: String, message: String?) {
        mainHandler.post { result.error(code, message, null) }
    }

    private fun sha256(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buffer = ByteArray(DOWNLOAD_BUFFER_SIZE)
            while (true) {
                val read = input.read(buffer)
                if (read < 0) break
                digest.update(buffer, 0, read)
            }
        }
        return digest.digest().joinToString("") { byte -> "%02x".format(byte) }
    }

    private fun packageArchiveInfo(file: File): PackageInfo? {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            appContext.packageManager.getPackageArchiveInfo(
                file.absolutePath,
                PackageManager.PackageInfoFlags.of(PackageManager.GET_SIGNING_CERTIFICATES.toLong()),
            )
        } else {
            @Suppress("DEPRECATION")
            val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                PackageManager.GET_SIGNING_CERTIFICATES
            } else {
                PackageManager.GET_SIGNATURES
            }
            @Suppress("DEPRECATION")
            appContext.packageManager.getPackageArchiveInfo(file.absolutePath, flags)
        }
    }

    private fun installedPackageInfo(): PackageInfo {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            appContext.packageManager.getPackageInfo(
                appContext.packageName,
                PackageManager.PackageInfoFlags.of(PackageManager.GET_SIGNING_CERTIFICATES.toLong()),
            )
        } else {
            @Suppress("DEPRECATION")
            val flags = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                PackageManager.GET_SIGNING_CERTIFICATES
            } else {
                PackageManager.GET_SIGNATURES
            }
            @Suppress("DEPRECATION")
            appContext.packageManager.getPackageInfo(appContext.packageName, flags)
        }
    }

    @Suppress("DEPRECATION")
    private fun versionCode(info: PackageInfo): Long {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            info.longVersionCode
        } else {
            info.versionCode.toLong()
        }
    }

    @Suppress("DEPRECATION")
    private fun signingDigests(info: PackageInfo): Set<String> {
        val signatures = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
            val signingInfo = info.signingInfo ?: return emptySet()
            if (signingInfo.hasMultipleSigners()) {
                signingInfo.apkContentsSigners
            } else {
                signingInfo.signingCertificateHistory
            }
        } else {
            info.signatures ?: emptyArray()
        }
        return signatures.map { signature ->
            val digest = MessageDigest.getInstance("SHA-256").digest(signature.toByteArray())
            digest.joinToString("") { byte -> "%02x".format(byte) }
        }.toSet()
    }

    companion object {
        private const val DOWNLOAD_BUFFER_SIZE = 32 * 1024
        private const val CONNECT_TIMEOUT_MS = 15_000
        private const val READ_TIMEOUT_MS = 25_000
        private const val MAX_REDIRECTS = 5
        private const val PROGRESS_EMIT_INTERVAL_MS = 150L
        private const val STORAGE_SAFETY_MARGIN_BYTES = 32L * 1024L * 1024L
        private const val SHA_FILENAME_PREFIX_LEN = 12
        private val VERSION_PATTERN = Regex("^\\d+\\.\\d+\\.\\d+$")
        private val SHA256_PATTERN = Regex("^[a-f0-9]{64}$")
    }
}
