package com.passagesapp.passages_aggregation_app

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.os.Build
import android.util.Log

class UpdateInstallReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != ACTION_INSTALL_STATUS) return
        val sessionId = intent.getIntExtra(PackageInstaller.EXTRA_SESSION_ID, -1)
        val status = intent.getIntExtra(
            PackageInstaller.EXTRA_STATUS,
            PackageInstaller.STATUS_FAILURE,
        )
        val message = intent.getStringExtra(PackageInstaller.EXTRA_STATUS_MESSAGE)

        if (status == PackageInstaller.STATUS_PENDING_USER_ACTION) {
            val confirmationIntent = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
            } else {
                @Suppress("DEPRECATION")
                intent.getParcelableExtra(Intent.EXTRA_INTENT)
            }
            if (confirmationIntent == null) {
                Log.e(LOG_TAG, "Missing confirmation intent for install session=$sessionId")
                UpdateInstallEvents.emit(
                    mapOf(
                        "type" to "installFailed",
                        "sessionId" to sessionId,
                        "status" to status,
                        "errorCode" to "install-launch-failed",
                        "message" to "Missing system confirmation intent",
                    ),
                )
                return
            }
            try {
                val activeActivity = UpdateInstallEvents.currentActivity()
                if (activeActivity != null) {
                    activeActivity.startActivity(confirmationIntent)
                } else {
                    confirmationIntent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                    context.startActivity(confirmationIntent)
                }
                UpdateInstallEvents.emit(
                    mapOf(
                        "type" to "installPendingUserAction",
                        "sessionId" to sessionId,
                    ),
                )
            } catch (error: Exception) {
                Log.e(LOG_TAG, "Failed to launch system installer confirmation", error)
                UpdateInstallEvents.emit(
                    mapOf(
                        "type" to "installFailed",
                        "sessionId" to sessionId,
                        "status" to status,
                        "errorCode" to "install-launch-failed",
                        "message" to error.message,
                    ),
                )
            }
            return
        }

        when (status) {
            PackageInstaller.STATUS_SUCCESS -> {
                Log.i(LOG_TAG, "App update installed successfully (session=$sessionId)")
                UpdateInstallEvents.emit(
                    mapOf(
                        "type" to "installSucceeded",
                        "sessionId" to sessionId,
                    ),
                )
            }
            PackageInstaller.STATUS_FAILURE_ABORTED -> {
                Log.i(LOG_TAG, "App update cancelled by user (session=$sessionId): $message")
                UpdateInstallEvents.emit(
                    mapOf(
                        "type" to "installCancelled",
                        "sessionId" to sessionId,
                        "message" to message,
                    ),
                )
            }
            else -> {
                val errorCode = when (status) {
                    PackageInstaller.STATUS_FAILURE_STORAGE -> "insufficient-storage"
                    PackageInstaller.STATUS_FAILURE_INCOMPATIBLE,
                    PackageInstaller.STATUS_FAILURE_CONFLICT -> "install-incompatible"
                    PackageInstaller.STATUS_FAILURE_INVALID -> "verification-failed"
                    PackageInstaller.STATUS_FAILURE_BLOCKED -> "install-blocked"
                    else -> "install-failed"
                }
                Log.e(LOG_TAG, "App update failed: session=$sessionId status=$status code=$errorCode message=$message")
                UpdateInstallEvents.emit(
                    mapOf(
                        "type" to "installFailed",
                        "sessionId" to sessionId,
                        "status" to status,
                        "errorCode" to errorCode,
                        "message" to message,
                    ),
                )
            }
        }
    }

    companion object {
        const val ACTION_INSTALL_STATUS =
            "com.passagesapp.passages_aggregation_app.UPDATE_INSTALL_STATUS"
        private const val LOG_TAG = "MemoraUpdate"
    }
}
