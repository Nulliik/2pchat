package org.twopchat.twopchat_preview

import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.VpnService
import android.os.Bundle
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// The Flutter engine belongs to PreviewApplication and outlives this activity.
// Only channels that need a window (the document picker) are attached here.
class MainActivity : FlutterActivity() {
    private var attachmentFiles: AttachmentFiles? = null
    private var videoFrames: VideoFrames? = null
    private var transcoder: VideoTranscoder? = null
    private var media: MediaChannel? = null

    private val app get() = application as PreviewApplication

    override fun getCachedEngineId(): String = PreviewApplication.ENGINE_ID

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        app.notifications.activity = this
        app.applySecure(this)
        BackgroundMode.apply(this)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        attachmentFiles = AttachmentFiles(this, flutterEngine.dartExecutor.binaryMessenger)
        videoFrames = VideoFrames(flutterEngine.dartExecutor.binaryMessenger)
        transcoder = VideoTranscoder(flutterEngine.dartExecutor.binaryMessenger)
        media = MediaChannel(this, flutterEngine.dartExecutor.binaryMessenger, flutterEngine.renderer)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        attachmentFiles?.close()
        attachmentFiles = null
        videoFrames?.close()
        videoFrames = null
        transcoder?.close()
        transcoder = null
        media?.close()
        media = null
        super.cleanUpFlutterEngine(flutterEngine)
    }

    private var vpnResult: MethodChannel.Result? = null

    /** Whether the user lets this application be a VPN; the system asks. */
    @Suppress("DEPRECATION")
    internal fun askVpn(result: MethodChannel.Result) {
        val question = VpnService.prepare(this)
        if (question == null || vpnResult != null) {
            result.success(question == null)
            return
        }
        vpnResult = result
        try {
            startActivityForResult(question, VPN)
        } catch (_: ActivityNotFoundException) {
            vpnResult = null
            result.success(false)
        }
    }

    private var scanResult: MethodChannel.Result? = null

    /** Scans a QR code; the scanner asks for the camera itself. */
    @Suppress("DEPRECATION")
    internal fun scanInvite(result: MethodChannel.Result) {
        if (scanResult != null) {
            result.success(null)
            return
        }
        scanResult = result
        try {
            startActivityForResult(InviteLinks.scanner(this), SCAN)
        } catch (_: ActivityNotFoundException) {
            scanResult = null
            result.error("scan", "No scanner", null)
        }
    }

    @Suppress("DEPRECATION")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == VPN) {
            vpnResult?.success(resultCode == RESULT_OK)
            vpnResult = null
            return
        }
        if (requestCode == SCAN) {
            scanResult?.success(InviteLinks.scanned(resultCode, data))
            scanResult = null
            return
        }
        attachmentFiles?.onActivityResult(requestCode, resultCode, data)
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        app.notifications.onRequestPermissionsResult(requestCode)
        media?.onRequestPermissionsResult(requestCode)
    }

    override fun onDestroy() {
        vpnResult?.success(false)
        vpnResult = null
        scanResult?.success(null)
        scanResult = null
        if (app.notifications.activity === this) app.notifications.activity = null
        super.onDestroy()
    }

    private companion object {
        const val VPN = 7301
        const val SCAN = 7302
    }
}
