package org.twopchat.twopchat_preview

import android.app.Application
import android.util.Log
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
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
    private val worker = Executors.newSingleThreadExecutor()
    private val routeWorker = Executors.newSingleThreadExecutor()
    private val discovery by lazy { DiscoveryLease(this) }

    override fun onCreate() {
        super.onCreate()
        val engine = FlutterEngine(this)
        val messenger = engine.dartExecutor.binaryMessenger
        HistoryProtection.channel(messenger)
        notifications = MessageNotifications(this, messenger)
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
                                // Only the class name: messages may contain paths.
                                Log.w(TAG, "engine open failed: ${it.javaClass.simpleName}")
                                result.error("profile", "Could not open the engine", null)
                            },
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
                "installUpdate" -> {
                    val path = call.argument<String>("path") ?: ""
                    worker.execute {
                        val reply = runCatching { AppUpdate.install(this, path) }
                        MainThread.post {
                            reply.fold(
                                onSuccess = { result.success(it) },
                                onFailure = {
                                    Log.w(TAG, "update failed: ${it.javaClass.simpleName}")
                                    result.error("update", "Could not install the update", null)
                                },
                            )
                        }
                    }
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

private object MainThread {
    private val handler = android.os.Handler(android.os.Looper.getMainLooper())
    fun post(block: () -> Unit) {
        handler.post(block)
    }
}
