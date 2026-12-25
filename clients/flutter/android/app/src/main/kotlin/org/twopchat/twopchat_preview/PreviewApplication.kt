package org.twopchat.twopchat_preview

import android.app.Application
import android.util.Log
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.util.concurrent.Executors

/**
 * Owns one Flutter engine for the process, so the Dart MessengerHub keeps
 * storing and acknowledging messages after the activity is destroyed. Channels
 * that must work without a window are registered here once.
 */
class PreviewApplication : Application() {
    lateinit var engine: FlutterEngine
        private set
    internal lateinit var notifications: MessageNotifications
        private set
    internal lateinit var invites: InviteLinks
        private set
    private val worker = Executors.newSingleThreadExecutor()
    private val routeWorker = Executors.newSingleThreadExecutor()
    private val discovery by lazy { DiscoveryLease(this) }

    override fun onCreate() {
        super.onCreate()
        val engine = FlutterEngine(this)
        val messenger = engine.dartExecutor.binaryMessenger
        HistoryProtection.channel(messenger)
        notifications = MessageNotifications(this, messenger)
        invites = InviteLinks(messenger) { notifications.activity as? MainActivity }
        MethodChannel(messenger, "2pchat/engine").setMethodCallHandler { call, result ->
            when (call.method) {
                "oneTimeSecure" -> {
                    oneTimeSecure = call.arguments as? Boolean == true
                    notifications.activity?.let(::applySecure)
                    result.success(null)
                }
                "open" -> worker.execute {
                    val reply = runCatching { PreviewIdentity.openEngine(this) }
                    MainThread.post {
                        reply.fold(
                            onSuccess = {
                                Log.i(TAG, "engine opened")
                                result.success(it)
                            },
                            onFailure = {
                                val code = previewFailureCode(it)
                                Log.w(TAG, "engine open failed: $code")
                                result.error(
                                    "engine",
                                    "Could not open the engine",
                                    mapOf("diagnosticCode" to code),
                                )
                            },
                        )
                    }
                }
                // Both only while the engine is closed.
                "forgetIdentity", "restoreIdentity" -> worker.execute {
                    val reply = runCatching {
                        if (call.method == "forgetIdentity") {
                            PreviewIdentity.forget(this)
                        } else {
                            PreviewIdentity.restore(this)
                            null
                        }
                    }
                    MainThread.post {
                        reply.fold(
                            onSuccess = { result.success(it) },
                            onFailure = { result.error("identity", "Could not replace the identity", null) },
                        )
                    }
                }
                "background" -> result.success(BackgroundMode.enabled(this))
                "setBackground" -> {
                    BackgroundMode.set(this, call.argument<Boolean>("enabled") == true)
                    result.success(null)
                }
                "routeOpen", "routeStatus", "routeClose" -> {
                    val route = call.argument<String>("route") ?: ""
                    if (route != "yggdrasil" && route != "tor") {
                        result.error("route", "Unknown route", null)
                        return@setMethodCallHandler
                    }
                    routeWorker.execute {
                        val reply = runCatching { engineRoute(call.method, route, call) }
                        MainThread.post {
                            reply.fold(
                                onSuccess = { result.success(it) },
                                onFailure = { result.error("route", "Route operation failed", null) },
                            )
                        }
                    }
                }
                "installUpdate" -> worker.execute {
                    runCatching {
                        AppUpdate.install(this, File(checkNotNull(call.argument<String>("path")))) { result.success(it) }
                    }.onFailure { MainThread.post { result.success(false) } }
                }
                "appIcon" -> result.success(
                    mapOf("current" to AppIcon.current(this), "available" to AppIcon.ids),
                )
                "setAppIcon" -> {
                    val id = call.argument<String>("id") ?: ""
                    val changed = runCatching { AppIcon.set(this, id) }.getOrDefault(false)
                    if (changed) result.success(null) else result.error("appIcon", "Unknown icon", null)
                }
                "erase" -> {
                    // Component states survive clearing data: bring the launcher entry back first.
                    runCatching { AppIcon.set(this, AppIcon.DEFAULT) }
                    // Removes files, preferences and Keystore entries, then ends the process.
                    val manager = getSystemService(android.app.ActivityManager::class.java)
                    result.success(manager.clearApplicationUserData())
                }
                "secure" -> {
                    secure = call.argument<Boolean>("enabled") == true
                    notifications.activity?.let(::applySecure)
                    result.success(null)
                }
                "vpnReady" -> result.success(android.net.VpnService.prepare(this) == null)
                "vpnAsk" -> {
                    val window = notifications.activity as? MainActivity
                    if (window == null) result.success(false) else window.askVpn(result)
                }
                "multicast" -> {
                    if (call.argument<Boolean>("enabled") == true) discovery.acquire() else discovery.release()
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        engine.dartExecutor.executeDartEntrypoint(DartExecutor.DartEntrypoint.createDefault())
        FlutterEngineCache.getInstance().put(ENGINE_ID, engine)
        this.engine = engine
    }

    // One process per overlay route for the engine, independent of the
    // previous per-screen routes owned by MainActivity. Runs on routeWorker.
    private val engineRoutes = mutableMapOf<String, Pair<AndroidRoutes, Long>>()

    private fun engineRoute(method: String, route: String, call: io.flutter.plugin.common.MethodCall): Map<String, Any>? {
        val current = engineRoutes[route]
        return when (method) {
            "routeOpen" -> {
                val routes = current?.first ?: AndroidRoutes(this)
                val generation = (current?.second ?: 0L) + 1
                engineRoutes[route] = routes to generation
                routes.open(route, call.argument<Int>("port") ?: 0, call.argument<String>("meshPeer") ?: "", generation, call.argument<String>("key"), call.argument<List<String>>("bridges").orEmpty(), call.argument<String>("proxy").orEmpty(), call.argument<Boolean>("vpn") == true)
            }
            "routeStatus" -> current?.let { (routes, generation) -> routes.status(generation) }
                ?: mapOf("ready" to false, "failed" to true)
            else -> {
                current?.first?.close()
                null
            }
        }
    }

    private var secure = false
    private var oneTimeSecure = false

    /** Keeps the window out of screenshots and the list of applications while a code is set. */
    internal fun applySecure(activity: android.app.Activity) {
        val flag = android.view.WindowManager.LayoutParams.FLAG_SECURE
        if (secure || oneTimeSecure) activity.window.addFlags(flag)
        else activity.window.clearFlags(flag)
    }

    companion object {
        const val ENGINE_ID = "2pchat_main"
        private const val TAG = "2PChat"
    }
}

internal object MainThread {
    private val handler = android.os.Handler(android.os.Looper.getMainLooper())
    fun post(block: () -> Unit) {
        handler.post(block)
    }
}
