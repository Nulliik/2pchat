package org.twopchat.twopchat_preview

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.app.RemoteInput
import io.flutter.plugin.common.MethodChannel

class NotificationReplyReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val peer = intent.getStringExtra(PEER).orEmpty()
        val text = RemoteInput.getResultsFromIntent(intent)
            ?.getCharSequence(KEY_TEXT)?.toString()?.trim().orEmpty()
        if (peer.isBlank() || text.isBlank()) return
        val app = context.applicationContext as? PreviewApplication ?: return
        val pending = goAsync()
        app.notifications.reply(peer, text, object : MethodChannel.Result {
                override fun success(result: Any?) { pending.finish() }
                override fun error(code: String, message: String?, details: Any?) { pending.finish() }
                override fun notImplemented() { pending.finish() }
            })
    }

    companion object {
        const val PEER = "reply_peer"
        const val KEY_TEXT = "reply_text"
    }
}
