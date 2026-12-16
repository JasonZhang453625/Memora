package com.passagesapp.passages_aggregation_app

import android.content.Intent
import android.net.Uri
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File

class MainActivity : FlutterActivity() {
    private var embeddingChannel: EmbeddingChannel? = null
    private val backupChannel = "app.articlehub/backup"
    private val shareChannel = "app.memora/share"
    private val shareEventsChannel = "app.memora/share_events"
    private val updateChannel = "app.memora/update"
    private val updateEventsChannel = "app.memora/update_events"
    private var updateHandler: AppUpdateHandler? = null
    private val shareIntentHandler by lazy { ShareIntentHandler(applicationContext) }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        shareIntentHandler.captureIntent(intent)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        embeddingChannel?.dispose()
        embeddingChannel = EmbeddingChannel(flutterEngine.dartExecutor.binaryMessenger, assets)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, backupChannel).setMethodCallHandler { call, result ->
            if (call.method == "getInitialBackupFile") {
                result.success(getSharedFilePath(intent))
            } else {
                result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, shareChannel)
            .setMethodCallHandler(shareIntentHandler::handleMethodCall)
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, shareEventsChannel)
            .setStreamHandler(shareIntentHandler)
        shareIntentHandler.captureIntent(intent)
        updateHandler?.dispose()
        val handler = AppUpdateHandler(this)
        updateHandler = handler
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, updateChannel)
            .setMethodCallHandler(handler::handle)
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, updateEventsChannel)
            .setStreamHandler(handler)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        embeddingChannel?.dispose()
        embeddingChannel = null
        shareIntentHandler.detachChannels()
        updateHandler?.dispose()
        updateHandler = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onResume() {
        super.onResume()
        UpdateInstallEvents.attachActivity(this)
    }

    override fun onDestroy() {
        UpdateInstallEvents.detachActivity(this)
        super.onDestroy()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        shareIntentHandler.captureIntent(intent)
    }

    private fun getSharedFilePath(intent: Intent?): String? {
        if (intent == null) return null

        return when (intent.action) {
            Intent.ACTION_VIEW -> {
                intent.data?.let { uri ->
                    copyToTemp(uri)
                }
            }
            Intent.ACTION_SEND -> {
                if (intent.type == "application/json") {
                    intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM)?.let { uri ->
                        copyToTemp(uri)
                    }
                } else {
                    null
                }
            }
            else -> null
        }
    }

    /// Copy a content:// URI to a temp file so Flutter can read it (File API
    /// cannot read content URIs directly).
    private fun copyToTemp(uri: Uri): String? {
        return try {
            val input = contentResolver.openInputStream(uri) ?: return null
            val temp = File.createTempFile("backup_import_", ".json", cacheDir)
            temp.outputStream().use { output -> input.copyTo(output) }
            input.close()
            temp.absolutePath
        } catch (e: Exception) {
            null
        }
    }
}
