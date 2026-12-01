package org.twopchat.twopchat_preview

import android.Manifest
import android.app.Activity
import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

// Registered once per application engine, so a message stored while no window
// is open can still notify. Only the permission prompt needs an activity.
internal class MessageNotifications(private val context: Context, messenger: BinaryMessenger) : AutoCloseable {
    private val channel = MethodChannel(messenger, "2pchat/preview_notifications")
    private val manager = context.getSystemService(NotificationManager::class.java)
    private var permissionRequest: MethodChannel.Result? = null

    /** The visible activity, set while one is attached. */
    @Volatile var activity: Activity? = null

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "enable" -> enable(result)
                "disable" -> {
                    manager.cancel(NOTICE)
                    result.success(null)
                }
                "show" -> {
                    val text = call.arguments as? String
                    if (text != null && text.length <= 128 && text.isNotBlank()) show(text)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun enable(result: MethodChannel.Result) {
        val granted = Build.VERSION.SDK_INT < 33 ||
            context.checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED
        if (granted) {
            result.success(manager.areNotificationsEnabled())
            return
        }
        val activity = activity
        if (permissionRequest != null || activity == null) {
            result.success(false)
            return
        }
        permissionRequest = result
        try {
            activity.requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), REQUEST)
        } catch (_: RuntimeException) {
            permissionRequest = null
            result.success(false)
        }
    }

    fun onRequestPermissionsResult(requestCode: Int) {
        if (requestCode != REQUEST) return
        val result = permissionRequest ?: return
        permissionRequest = null
        result.success(manager.areNotificationsEnabled())
    }

    private fun show(text: String) {
        if (!manager.areNotificationsEnabled()) return
        val open = Intent(context, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
        }
        val action = PendingIntent.getActivity(context, NOTICE, open, PendingIntent.FLAG_IMMUTABLE)
        val builder = if (Build.VERSION.SDK_INT >= 26) {
            manager.createNotificationChannel(NotificationChannel(CHANNEL, "2PChat", NotificationManager.IMPORTANCE_DEFAULT))
            Notification.Builder(context, CHANNEL)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(context)
        }
        val notification = builder.setSmallIcon(R.drawable.ic_notification)
            .setContentTitle("2PChat").setContentText(text).setContentIntent(action)
            .setVisibility(Notification.VISIBILITY_PRIVATE).setAutoCancel(true).build()
        try {
            manager.notify(NOTICE, notification)
        } catch (_: SecurityException) {
            // The user can revoke permission between the check and delivery.
        }
    }

    override fun close() {
        channel.setMethodCallHandler(null)
        permissionRequest = null
    }

    private companion object {
        const val REQUEST = 10423
        const val NOTICE = 700
        const val CHANNEL = "peer_messages"
    }
}
