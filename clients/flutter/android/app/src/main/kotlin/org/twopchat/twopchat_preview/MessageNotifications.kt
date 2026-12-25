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
    private val replyChannel = MethodChannel(messenger, "2pchat/notification_reply")
    private val manager = context.getSystemService(NotificationManager::class.java)
    /** What is shown now, by conversation. */
    private val shown = mutableMapOf<String, Notification>()
    private var permissionRequest: MethodChannel.Result? = null

    /** The visible activity, set while one is attached. */
    @Volatile var activity: Activity? = null

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "enable" -> enable(result)
                "clear", "disable" -> {
                    clear()
                    result.success(null)
                }
                "show" -> {
                    val data = call.arguments as? Map<*, *>
                    if (data != null) show(data)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    /** Sends a reply typed in the notice of [conversation], then calls [done]. */
    fun reply(conversation: String, peer: String, text: String, done: () -> Unit) =
        act(conversation, "notificationReply", mapOf("peer" to peer, "text" to text), done)

    /** Marks [conversation] as read, then calls [done]. */
    fun read(conversation: String, done: () -> Unit) =
        act(conversation, "notificationRead", mapOf("conversation" to conversation), done)

    private fun act(conversation: String, method: String, arguments: Map<String, String>, done: () -> Unit) {
        val answered = shown[conversation]
        fun finish(sent: Boolean) {
            // The system shows a reply as being sent until the notice changes.
            // A newer one, about another message, stays.
            if (shown[conversation] === answered) {
                if (sent) cancel(conversation) else if (answered != null) post(conversation, answered)
            }
            done()
        }
        replyChannel.invokeMethod(method, arguments, object : MethodChannel.Result {
            override fun success(result: Any?) = finish(result == true)
            override fun error(code: String, message: String?, details: Any?) = finish(false)
            override fun notImplemented() = finish(false)
        })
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

    private fun show(data: Map<*, *>) {
        if (!manager.areNotificationsEnabled()) return
        val peer = (data["peer"] as? String).orEmpty().take(128)
        val conversation = (data["conversation"] as? String).orEmpty().take(160)
        val title = (data["title"] as? String).orEmpty().take(80).ifBlank { "2PChat" }
        val text = (data["message"] as? String).orEmpty().take(256)
        val generic = (data["generic"] as? String).orEmpty().take(128).ifBlank { "New message" }
        val showText = data["showText"] == true
        val quickReply = data["quickReply"] == true && peer.isNotBlank()
        val open = Intent(context, MainActivity::class.java).apply {
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            // Intents that differ only in extras count as one.
            action = "$OPEN$conversation"
            putExtra("notification_peer", peer)
        }
        val contentIntent = PendingIntent.getActivity(context, NOTICE, open, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val builder = if (Build.VERSION.SDK_INT >= 26) {
            manager.createNotificationChannel(NotificationChannel(CHANNEL, "2PChat", NotificationManager.IMPORTANCE_DEFAULT))
            Notification.Builder(context, CHANNEL)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(context)
        }
        builder.setSmallIcon(R.drawable.ic_notification)
            .setContentTitle(title)
            .setContentText(if (showText && text.isNotBlank()) text else generic)
            .setContentIntent(contentIntent)
            .setVisibility(Notification.VISIBILITY_PRIVATE)
            .setAutoCancel(true)
        if (quickReply) {
            val replyIntent = Intent(context, NotificationReplyReceiver::class.java)
                .setAction("${NotificationReplyReceiver.REPLY}$conversation")
                .putExtra(NotificationReplyReceiver.PEER, peer)
                .putExtra(NotificationReplyReceiver.CONVERSATION, conversation)
            val replyPendingIntent = PendingIntent.getBroadcast(
                context,
                NOTICE + 1,
                replyIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_MUTABLE,
            )
            val remoteInput = android.app.RemoteInput.Builder(NotificationReplyReceiver.KEY_TEXT)
                .setLabel(context.getString(R.string.notification_reply))
                .build()
            builder.addAction(
                Notification.Action.Builder(
                    android.R.drawable.ic_menu_send,
                    context.getString(R.string.notification_reply),
                    replyPendingIntent,
                )
                    .addRemoteInput(remoteInput)
                    .setAllowGeneratedReplies(true)
                    .build(),
            )
        }
        if (conversation.isNotEmpty()) {
            val readIntent = Intent(context, NotificationReplyReceiver::class.java)
                .setAction("${NotificationReplyReceiver.READ}$conversation")
                .putExtra(NotificationReplyReceiver.CONVERSATION, conversation)
            val readPendingIntent = PendingIntent.getBroadcast(
                context,
                NOTICE + 2,
                readIntent,
                PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE,
            )
            builder.addAction(
                Notification.Action.Builder(
                    android.R.drawable.ic_menu_view,
                    context.getString(R.string.notification_read),
                    readPendingIntent,
                ).build(),
            )
        }
        post(conversation, builder.build())
    }

    /** Takes back every notice, also those of an earlier process. */
    private fun clear() {
        shown.clear()
        for (notice in manager.activeNotifications) {
            if (notice.id == NOTICE) manager.cancel(notice.tag, NOTICE)
        }
    }

    private fun cancel(conversation: String) {
        shown.remove(conversation)
        manager.cancel(conversation, NOTICE)
    }

    private fun post(conversation: String, notification: Notification) {
        shown[conversation] = notification
        try {
            manager.notify(conversation, NOTICE, notification)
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
        const val OPEN = "org.twopchat.notice.OPEN:"
        const val CHANNEL = "peer_messages"
    }
}
