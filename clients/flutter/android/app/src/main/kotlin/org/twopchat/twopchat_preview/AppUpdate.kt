package org.twopchat.twopchat_preview

import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.pm.PackageInstaller
import android.net.Uri
import android.os.Build
import android.provider.Settings
import android.widget.Toast
import java.io.File

/**
 * Hands a package the engine has verified to the installer of the system, which
 * asks the user and takes only one signed with the same key as this application.
 */
internal object AppUpdate {
    private const val STATUS = "org.twopchat.twopchat_preview.UPDATE_STATUS"

    /** "permission" if the user has yet to let this application install others. */
    fun install(context: Context, path: String): String {
        val folder = File(context.cacheDir, "updates").canonicalFile
        val file = File(path).canonicalFile
        require(file.parentFile == folder && file.isFile)
        if (Build.VERSION.SDK_INT >= 26 && !context.packageManager.canRequestPackageInstalls()) {
            context.startActivity(
                Intent(Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES, Uri.parse("package:${context.packageName}"))
                    .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            )
            return "permission"
        }
        val installer = context.packageManager.packageInstaller
        installer.mySessions.forEach { runCatching { installer.abandonSession(it.sessionId) } }
        val params = PackageInstaller.SessionParams(PackageInstaller.SessionParams.MODE_FULL_INSTALL)
        params.setAppPackageName(context.packageName)
        params.setSize(file.length())
        val id = installer.createSession(params)
        installer.openSession(id).use { session ->
            session.openWrite("update", 0, file.length()).use { out ->
                file.inputStream().use { it.copyTo(out) }
                session.fsync(out)
            }
            // The installer adds its answer, so the intent must be changeable; it
            // names its receiver, so nobody else gets it.
            val flags = PendingIntent.FLAG_UPDATE_CURRENT or
                if (Build.VERSION.SDK_INT >= 31) PendingIntent.FLAG_MUTABLE else 0
            val status = Intent(STATUS).setClass(context, UpdateStatusReceiver::class.java)
            session.commit(PendingIntent.getBroadcast(context, id, status, flags).intentSender)
        }
        return "started"
    }
}

/** The installer wants to ask the user, or has ended. */
class UpdateStatusReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val status = intent.getIntExtra(PackageInstaller.EXTRA_STATUS, PackageInstaller.STATUS_FAILURE)
        if (status != PackageInstaller.STATUS_PENDING_USER_ACTION) {
            // Saying no is no failure.
            if (status != PackageInstaller.STATUS_SUCCESS && status != PackageInstaller.STATUS_FAILURE_ABORTED) {
                Toast.makeText(context, R.string.update_failed, Toast.LENGTH_LONG).show()
            }
            return
        }
        @Suppress("DEPRECATION")
        val question = if (Build.VERSION.SDK_INT >= 33) {
            intent.getParcelableExtra(Intent.EXTRA_INTENT, Intent::class.java)
        } else {
            intent.getParcelableExtra(Intent.EXTRA_INTENT)
        }
        question?.let { context.startActivity(it.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
    }
}
