package com.passagesapp.passages_aggregation_app

import android.content.res.AssetManager
import android.os.Process
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.nio.channels.FileChannel
import java.util.concurrent.Executors

/** One lazily created, CPU-only session shared by index writes and search. */
class EmbeddingChannel(messenger: BinaryMessenger, private val assets: AssetManager) {
    private val channel = MethodChannel(messenger, "app.memora/embedding")
    private val worker = Executors.newSingleThreadExecutor()
    private var encoder: BgeEncoder? = null

    init {
        channel.setMethodCallHandler { call, result ->
            val text = call.arguments as? String
            if (call.method != "embed" || text == null) {
                result.notImplemented()
            } else {
                worker.execute {
                    try {
                        Process.setThreadPriority(Process.THREAD_PRIORITY_BACKGROUND)
                        val model = encoder ?: loadEncoder().also { encoder = it }
                        result.success(model.encode(text))
                    } catch (_: Exception) {
                        // A model load failure applies to the entire index, not just this text.
                        result.error(if (encoder == null) "runtime" else "inference",
                            "Local embedding unavailable", null)
                    } catch (_: LinkageError) {
                        result.error("runtime", "Local runtime unavailable", null)
                    }
                }
            }
        }
    }

    private fun loadEncoder(): BgeEncoder {
        val model = assets.openFd("bge-zh/model.onnx").use { fd ->
            fd.createInputStream().use { stream ->
                stream.channel.map(FileChannel.MapMode.READ_ONLY, fd.startOffset, fd.length)
            }
        }
        return assets.open("bge-zh/vocab.txt").use { BgeEncoder(model, it) }
    }

    fun dispose() {
        channel.setMethodCallHandler(null)
        worker.execute { encoder?.close() }
        worker.shutdown()
    }
}
