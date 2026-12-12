package com.passagesapp.passages_aggregation_app

import android.app.Activity
import java.lang.ref.WeakReference

/**
 * Process-scoped bridge connecting [UpdateInstallReceiver] broadcasts back to
 * the active [AppUpdateHandler] and foreground [Activity].
 */
object UpdateInstallEvents {
    private val lock = Any()
    private var listener: ((Map<String, Any?>) -> Unit)? = null
    private var foregroundActivity: WeakReference<Activity>? = null

    fun attachActivity(activity: Activity) {
        synchronized(lock) {
            foregroundActivity = WeakReference(activity)
        }
    }

    fun detachActivity(activity: Activity) {
        synchronized(lock) {
            if (foregroundActivity?.get() === activity) {
                foregroundActivity = null
            }
        }
    }

    fun currentActivity(): Activity? {
        synchronized(lock) {
            val activity = foregroundActivity?.get() ?: return null
            if (activity.isFinishing || activity.isDestroyed) return null
            return activity
        }
    }

    fun setListener(callback: ((Map<String, Any?>) -> Unit)?) {
        synchronized(lock) {
            listener = callback
        }
    }

    fun emit(event: Map<String, Any?>) {
        val currentListener = synchronized(lock) { listener }
        currentListener?.invoke(event)
    }
}
