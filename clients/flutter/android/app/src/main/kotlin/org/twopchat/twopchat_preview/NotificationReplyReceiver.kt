package org.twopchat.twopchat_preview

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.app.RemoteInput
import android.os.Handler
import android.os.Looper

/** Runs the actions of a notice: a typed reply, or "mark as read". */
class NotificationReplyReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val conversation = intent.getStringExtra(CONVERSATION).orEmpty()
        val read = intent.action.orEmpty().startsWith(READ)
        val peer = intent.getStringExtra(PEER).orEmpty()
        val text = RemoteInput.getResultsFromIntent(intent)
            ?.getCharSequence(KEY_TEXT)?.toString()?.trim().orEmpty()
        if (if (read) conversation.isBlank() else peer.isBlank() || text.isBlank()) return
        val app = context.applicationContext as? PreviewApplication ?: return
        val pending = goAsync()
        // Also ended without an answer, when the messenger could not open: a
        // broadcast that takes longer counts as the application hanging.
        val handler = Handler(Looper.getMainLooper())
        var open = true
        val finish = Runnable {
            if (open) {
                open = false
                pending.finish()
            }
        }
        handler.postDelayed(finish, TIMEOUT_MS)
        val done = {
            handler.removeCallbacks(finish)
            finish.run()
        }
        if (read) app.notifications.read(conversation, done)
        else app.notifications.reply(conversation, peer, text, done)
    }

    companion object {
        private const val TIMEOUT_MS = 8_000L
        const val REPLY = "org.twopchat.notice.REPLY:"
        const val READ = "org.twopchat.notice.READ:"
        const val CONVERSATION = "notice_conversation"
        const val PEER = "reply_peer"
        const val KEY_TEXT = "reply_text"
    }
}
