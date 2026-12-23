package org.twopchat.twopchat_preview

import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import android.os.Bundle
import com.journeyapps.barcodescanner.ScanIntentResult
import com.journeyapps.barcodescanner.ScanOptions
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/**
 * Hands invitation links and scanned codes to Dart, which checks them. It lives
 * as long as the engine: a link can start the process, and waits here until
 * the chats are open.
 */
internal class InviteLinks(messenger: BinaryMessenger, private val window: () -> MainActivity?) {
    private val channel = MethodChannel(messenger, "2pchat/invite")
    private var opened: String? = null

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "take" -> {
                    result.success(opened)
                    opened = null
                }
                "scan" -> {
                    val activity = window()
                    if (activity == null) result.success(null) else activity.scanInvite(result)
                }
                else -> result.notImplemented()
            }
        }
    }

    fun open(link: Uri) {
        val text = link.toString()
        if (text.length > MAX_LENGTH) return
        opened = text
        channel.invokeMethod("opened", null)
    }

    companion object {
        const val MAX_LENGTH = 1024

        /** Reads QR codes on the device, without Google services. */
        fun scanner(activity: Activity): Intent = ScanOptions()
            .setDesiredBarcodeFormats(ScanOptions.QR_CODE)
            .setPrompt("")
            .setBeepEnabled(false)
            .setOrientationLocked(false)
            .createScanIntent(activity)

        fun scanned(resultCode: Int, data: Intent?): String? =
            ScanIntentResult.parseActivityResult(resultCode, data).contents?.takeIf { it.length <= MAX_LENGTH }
    }
}

/**
 * Takes twopchat://invite links from other applications. It shows nothing and
 * brings up the one window, so that a link never opens a second one.
 */
class InviteLinkActivity : Activity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val link = intent?.data
        if (savedInstanceState == null && intent?.action == Intent.ACTION_VIEW &&
            link?.scheme == "twopchat" && link.host == "invite"
        ) {
            (application as PreviewApplication).invites.open(link)
            val main = Intent(this, MainActivity::class.java)
                .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP or Intent.FLAG_ACTIVITY_SINGLE_TOP)
            try {
                startActivity(main)
            } catch (_: ActivityNotFoundException) {
                // The link waits for the next start.
            }
        }
        finish()
    }
}
