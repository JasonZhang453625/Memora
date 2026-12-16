package com.passagesapp.passages_aggregation_app

import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.Parcelable
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.net.URLConnection
import java.util.UUID

/**
 * Buffers Android share intents (cold start and warm onNewIntent) in a native
 * queue until Dart explicitly drains them.
 *
 * This avoids losing warm shares when the Flutter EventChannel has no active
 * listener yet (process wake-up, engine startup, or route/account rebuilds)
 * and extracts text from CharSequence/ClipData/EXTRA_SUBJECT in addition to
 * plain String EXTRA_TEXT.
 */
class ShareIntentHandler(private val appContext: Context) : EventChannel.StreamHandler {
    private val lock = Any()
    private val mainHandler = Handler(Looper.getMainLooper())
    private val pendingShares = ArrayDeque<List<Map<String, Any?>>>()

    @Volatile
    private var eventSink: EventChannel.EventSink? = null

    private var lastCapturedIntent: Intent? = null

    fun handleMethodCall(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "drainPendingShares" -> {
                val drained = synchronized(lock) {
                    val copy = pendingShares.toList()
                    pendingShares.clear()
                    copy
                }
                result.success(drained)
            }
            else -> result.notImplemented()
        }
    }

    override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
        eventSink = events
        val hasPending = synchronized(lock) { pendingShares.isNotEmpty() }
        if (hasPending) {
            notifyPending()
        }
    }

    override fun onCancel(arguments: Any?) {
        eventSink = null
    }

    fun detachChannels() {
        eventSink = null
    }

    fun captureIntent(intent: Intent?) {
        if (intent == null) return
        if ((intent.flags and Intent.FLAG_ACTIVITY_LAUNCHED_FROM_HISTORY) != 0) {
            return
        }
        synchronized(lock) {
            if (intent === lastCapturedIntent) return
        }

        val items = extractItems(intent)
        if (items.isEmpty()) return

        synchronized(lock) {
            if (intent === lastCapturedIntent) return
            lastCapturedIntent = intent
            pendingShares.addLast(items)
        }
        notifyPending()
    }

    private fun notifyPending() {
        mainHandler.post {
            eventSink?.success("pending")
        }
    }

    private fun extractItems(intent: Intent): List<Map<String, Any?>> {
        return when (intent.action) {
            Intent.ACTION_SEND -> extractSingleSend(intent)
            Intent.ACTION_SEND_MULTIPLE -> extractMultipleSend(intent)
            Intent.ACTION_VIEW -> extractBackupView(intent)
            else -> emptyList()
        }
    }

    private fun extractSingleSend(intent: Intent): List<Map<String, Any?>> {
        val mimeType = intent.type?.lowercase()
        val textCandidates = extractTextCandidates(intent)
        val streamUri = intent.parcelableExtra<Uri>(Intent.EXTRA_STREAM)
            ?: firstClipUri(intent)

        val prefersBinary = mimeType != null && (
            mimeType.startsWith("image/") ||
                mimeType == "application/pdf" ||
                mimeType == "application/json"
            )

        if (prefersBinary && streamUri != null) {
            uriToItem(streamUri, mimeType)?.let { return listOf(it) }
        }

        if (textCandidates.isNotEmpty()) {
            return textCandidates.map { text ->
                mapOf(
                    "path" to text,
                    "mimeType" to (mimeType ?: "text/plain"),
                    "type" to "text",
                )
            }
        }

        if (streamUri != null) {
            uriToItem(streamUri, mimeType)?.let { return listOf(it) }
        }

        return emptyList()
    }

    private fun extractMultipleSend(intent: Intent): List<Map<String, Any?>> {
        val uris = intent.parcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)
            ?.takeIf { it.isNotEmpty() }
            ?: allClipUris(intent)
        val mimeTypes = intent.getStringArrayExtra(Intent.EXTRA_MIME_TYPES)
        val fallbackMime = intent.type?.lowercase()

        if (uris.isNotEmpty()) {
            val items = uris.mapIndexedNotNull { index, uri ->
                val itemMime = mimeTypes?.getOrNull(index)?.lowercase() ?: fallbackMime
                uriToItem(uri, itemMime)
            }
            if (items.isNotEmpty()) return items
        }

        val textCandidates = extractTextCandidates(intent)
        if (textCandidates.isNotEmpty()) {
            return textCandidates.map { text ->
                mapOf(
                    "path" to text,
                    "mimeType" to (fallbackMime ?: "text/plain"),
                    "type" to "text",
                )
            }
        }

        return emptyList()
    }

    private fun extractBackupView(intent: Intent): List<Map<String, Any?>> {
        val uri = intent.data ?: return emptyList()
        if (uri.scheme.equals("memora", ignoreCase = true)) return emptyList()

        val mimeType = intent.type?.lowercase()
        val looksJson = mimeType == "application/json" ||
            uri.lastPathSegment?.lowercase()?.endsWith(".json") == true
        if (!looksJson) return emptyList()

        val item = uriToItem(uri, "application/json") ?: return emptyList()
        return listOf(item)
    }

    private fun extractTextCandidates(intent: Intent): List<String> {
        val candidates = LinkedHashSet<String>()

        fun add(raw: CharSequence?) {
            val trimmed = raw?.toString()?.trim()
            if (!trimmed.isNullOrEmpty()) {
                candidates.add(trimmed)
            }
        }

        add(intent.getCharSequenceExtra(Intent.EXTRA_TEXT))
        add(intent.getCharSequenceExtra(Intent.EXTRA_HTML_TEXT))
        add(intent.getCharSequenceExtra(Intent.EXTRA_SUBJECT))

        val clipData = intent.clipData
        if (clipData != null) {
            for (i in 0 until clipData.itemCount) {
                val item = clipData.getItemAt(i)
                add(item.text)
                if (item.uri == null && item.text == null) {
                    try {
                        add(item.coerceToText(appContext))
                    } catch (_: Exception) {
                        // Ignore unreadable clip items.
                    }
                }
            }
        }

        return candidates.toList()
    }

    private fun firstClipUri(intent: Intent): Uri? {
        val clipData = intent.clipData ?: return null
        for (i in 0 until clipData.itemCount) {
            val uri = clipData.getItemAt(i).uri
            if (uri != null) return uri
        }
        return null
    }

    private fun allClipUris(intent: Intent): List<Uri> {
        val clipData = intent.clipData ?: return emptyList()
        val uris = ArrayList<Uri>()
        for (i in 0 until clipData.itemCount) {
            val uri = clipData.getItemAt(i).uri
            if (uri != null) uris.add(uri)
        }
        return uris
    }

    private fun uriToItem(uri: Uri, hintMimeType: String?): Map<String, Any?>? {
        val resolvedMime = resolveMimeType(uri, hintMimeType)
        val localPath = copyUriToCache(uri, resolvedMime) ?: return null
        val type = when {
            resolvedMime?.startsWith("image/") == true -> "image"
            resolvedMime?.startsWith("video/") == true -> "video"
            resolvedMime?.startsWith("text/") == true -> "text"
            else -> "file"
        }
        return mapOf(
            "path" to localPath,
            "mimeType" to resolvedMime,
            "type" to type,
        )
    }

    private fun resolveMimeType(uri: Uri, hintMimeType: String?): String? {
        val fromResolver = try {
            appContext.contentResolver.getType(uri)?.lowercase()
        } catch (_: Exception) {
            null
        }
        if (!fromResolver.isNullOrBlank() && fromResolver != "*/*") {
            return fromResolver
        }
        if (!hintMimeType.isNullOrBlank() && hintMimeType != "*/*") {
            return hintMimeType
        }
        val guessed = uri.lastPathSegment?.let {
            URLConnection.guessContentTypeFromName(it)?.lowercase()
        }
        return guessed
    }

    private fun copyUriToCache(uri: Uri, mimeType: String?): String? {
        if (uri.scheme.equals("file", ignoreCase = true)) {
            return uri.path?.takeIf { it.isNotBlank() }
        }
        return try {
            val input = appContext.contentResolver.openInputStream(uri) ?: return null
            val dir = File(appContext.cacheDir, "shared_media")
            if (!dir.exists()) dir.mkdirs()

            val displayName = queryDisplayName(uri)
            val baseName = sanitizeFileName(displayName)
                ?: "shared_${UUID.randomUUID().toString().substring(0, 8)}"
            val fileName = ensureExtension(baseName, mimeType)
            val target = File(dir, "${System.currentTimeMillis()}_$fileName")

            input.use { stream ->
                target.outputStream().use { out ->
                    stream.copyTo(out)
                }
            }
            target.absolutePath
        } catch (_: Exception) {
            null
        }
    }

    private fun queryDisplayName(uri: Uri): String? {
        return try {
            appContext.contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME),
                null,
                null,
                null,
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (idx >= 0) cursor.getString(idx) else null
                } else {
                    null
                }
            }
        } catch (_: Exception) {
            null
        }
    }

    private fun sanitizeFileName(name: String?): String? {
        val trimmed = name?.trim()?.takeIf { it.isNotEmpty() } ?: return null
        val cleaned = trimmed.replace(Regex("[^a-zA-Z0-9._-]"), "_")
        return cleaned.takeLast(80).takeIf { it.isNotEmpty() && it != "." && it != ".." }
    }

    private fun ensureExtension(fileName: String, mimeType: String?): String {
        if (fileName.contains('.') && !fileName.endsWith('.')) {
            return fileName
        }
        val ext = when (mimeType) {
            "application/json" -> "json"
            "application/pdf" -> "pdf"
            else -> mimeType?.let { MimeTypeMap.getSingleton().getExtensionFromMimeType(it) }
        }
        return if (!ext.isNullOrBlank()) "$fileName.$ext" else fileName
    }

    private inline fun <reified T : Parcelable> Intent.parcelableExtra(key: String): T? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            getParcelableExtra(key, T::class.java)
        } else {
            @Suppress("DEPRECATION")
            getParcelableExtra(key) as? T
        }

    private inline fun <reified T : Parcelable> Intent.parcelableArrayListExtra(
        key: String,
    ): ArrayList<T>? =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            getParcelableArrayListExtra(key, T::class.java)
        } else {
            @Suppress("DEPRECATION")
            getParcelableArrayListExtra(key)
        }
}
