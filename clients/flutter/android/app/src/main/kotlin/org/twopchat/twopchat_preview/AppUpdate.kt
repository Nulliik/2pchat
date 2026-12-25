package org.twopchat.twopchat_preview

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri

/**
 * Opens the release page in the browser. The application does not install
 * packages itself, so it needs no install-packages permission.
 */
internal object AppUpdate {
    fun open(context: Context, page: String): Boolean {
        val uri = Uri.parse(page)
        if (uri.scheme != "https" || uri.host.isNullOrEmpty()) return false
        return try {
            context.startActivity(
                Intent(Intent.ACTION_VIEW, uri).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
            true
        } catch (_: ActivityNotFoundException) {
            false
        }
    }
}
