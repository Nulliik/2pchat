package org.twopchat.twopchat_preview

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.os.Build
import java.io.File

/**
 * Hands a downloaded package, which the core has verified, to the system. The
 * system asks the user and takes only a package signed with the same key.
 */
internal object AppUpdate {
    private var answer: ((Boolean) -> Unit)? = null

    /**
     * Copies the package; not for the main thread. [done] is called on the main
     * thread with whether the system has taken the package and asks the user.
     */
    fun install(context: Context, file: File, done: (Boolean) -> Unit) {
        val installer = context.packageManager.packageInstaller
        // What an earlier try left.
        for (old in installer.mySessions) runCatching { installer.abandonSession(old.sessionId) }
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
        params.setAppPackageName(context.packageName)
        params.setSize(file.length())
        val id = installer.createSession(params)
        try {
            installer.openSession(id).use { session ->
                file.inputStream().use { input ->
                    session.openWrite("update", 0, file.length()).use { output ->
                        input.copyTo(output)
                        session.fsync(output)
                    }
                }
                // The system adds the status, so the intent must be mutable.
                val mutable = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) PendingIntent.FLAG_MUTABLE else 0
                val status = PendingIntent.getBroadcast(
                    context,
                    id,
                    Intent(context, UpdateStatusReceiver::class.java),
                    PendingIntent.FLAG_UPDATE_CURRENT or mutable,
                )
                MainThread.post { answer = done }
                session.commit(status.intentSender)
            }
        } catch (failure: Exception) {
            MainThread.post { answer = null }
            runCatching { installer.abandonSession(id) }
            throw failure
        }
    }

    /** Only the first status answers: after it the system speaks to the user itself. */
    fun status(context: Context, intent: Intent) {
        val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
        val asked = status == PackageInstaller.STATUS_PENDING_USER_ACTION && runCatching {
            @Suppress("DEPRECATION")
            val question = checkNotNull(intent.getParcelableExtra<Intent>(Intent.EXTRA_INTENT))
            context.startActivity(question.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        }.isSuccess
        answer?.invoke(asked || status == PackageInstaller.STATUS_SUCCESS)
        answer = null
    }
}

/** Not exported: only the system answers here, through the pending intent. */
class UpdateStatusReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) = AppUpdate.status(context, intent)
}
