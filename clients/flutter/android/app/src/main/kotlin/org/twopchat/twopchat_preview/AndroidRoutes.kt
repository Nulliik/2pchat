package org.twopchat.twopchat_preview

import android.content.Context
import android.os.Build
import com.example.twopchat.yggdrasil.GomobileMeshTransport
import com.example.twopchat.yggdrasil.YggdrasilUserSpaceStack
import java.io.File
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.net.URI
import java.util.UUID
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicInteger
import java.util.concurrent.atomic.AtomicReference
import kotlin.concurrent.thread
import mobile.Mobile
import mobile.Yggdrasil
import org.json.JSONArray
import org.json.JSONObject

// Called on PreviewApplication's route worker. One route owns its external
// process and local proxies, independently of the chat UI.
internal class AndroidRoutes(private val context: Context) {
    private var runtime: RunningRoute? = null
    private var token = 0L

    /**
     * [key] is a long-lived overlay key; without it the address ends with the
     * route. [bridges] are lines the application checked.
     */
    fun open(
        route: String,
        port: Int,
        meshPeer: String,
        generation: Long,
        key: String? = null,
        bridges: List<String> = emptyList(),
        proxy: String = "",
        vpn: Boolean = false,
    ): Map<String, Any> {
        require(port in 1..65535 && generation > token)
        close()
        token = generation
        val next = when (route) {
            "tor" -> TorRoute(context, port, key, bridges)
            "yggdrasil" -> MeshRoute(context, port, meshPeer, key, proxy, vpn)
            else -> error("Unknown route")
        }
        runtime = next
        return next.status()
    }

    fun status(generation: Long) = runtime?.takeIf { token == generation }?.status()
        ?: mapOf("ready" to false, "failed" to true)

    fun close(generation: Long? = null) {
        if (generation != null && generation != token) return
        val old = runtime
        runtime = null
        old?.close()
    }
}

private interface RunningRoute : AutoCloseable {
    fun status(): Map<String, Any>
}

private class TorRoute(
    context: Context,
    private val port: Int,
    key: String?,
    bridges: List<String>,
) : RunningRoute {
    private val socksPort = localPort()
    private val progress = AtomicInteger()
    private val bootstrapIssue = AtomicReference<String>()
    private val networkDir = File(context.noBackupFilesDir, "preview-tor-state")
    private val directory = File(context.noBackupFilesDir, "tor-preview-${UUID.randomUUID()}")
    private val serviceDir = File(directory, "onion")
    private val process: Process

    init {
        val executable = File(context.applicationInfo.nativeLibraryDir, "libtor.so")
        check(executable.canExecute()) { "Tor executable unavailable" }
        check(networkDir.isDirectory || networkDir.mkdir()) { "Cannot open Tor network state" }
        removeStale(context.noBackupFilesDir)
        check(directory.mkdir()) { "Cannot create Tor directory" }
        synchronized(live) { live.add(directory.name) }
        try {
            if (key != null) writeKey(key)
            val config = File(directory, "torrc")
            config.writeText("""
                DataDirectory ${networkDir.absolutePath}
                SocksPort 127.0.0.1:$socksPort IsolateDestAddr IsolateDestPort
                SafeSocks 1
                SafeLogging 1
                ClientOnly 1
                HiddenServiceDir ${serviceDir.absolutePath}
                HiddenServicePort $port 127.0.0.1:$port
                HiddenServiceVersion 3
                __OwningControllerProcess ${android.os.Process.myPid()}
            """.trimIndent() + "\n" + bridgeConfig(context, bridges))
            process = ProcessBuilder(executable.absolutePath, "-f", config.absolutePath)
                .redirectErrorStream(true).start()
        } catch (error: Exception) {
            discard()
            throw error
        }
        thread(name = "Preview-Tor", isDaemon = true) {
            val pattern = Regex("Bootstrapped (\\d+)%")
            try {
                process.inputStream.bufferedReader().useLines { lines ->
                    lines.forEach { line ->
                        pattern.find(line)?.groupValues?.get(1)?.toIntOrNull()?.let(progress::set)
                        if (line.contains("Problem bootstrapping")) {
                            bootstrapIssue.set(classifyBootstrapIssue(line))
                        }
                    }
                }
            } catch (_: java.io.IOException) {
                // Closing the process also closes its log stream.
            }
        }
    }

    override fun status(): Map<String, Any> {
        val host = File(serviceDir, "hostname").takeIf(File::isFile)?.readText()?.trim()
        val running = isRunning()
        val ready = running && progress.get() == 100 && host?.matches(Regex("[a-z2-7]{56}\\.onion")) == true
        return buildMap {
            put("ready", ready)
            put("progress", progress.get())
            put("failed", !running)
            if (!ready) bootstrapIssue.get()?.let { put("bootstrapIssue", it) }
            if (ready) {
                put("endpoint", "$host:$port")
                put("proxy", "127.0.0.1:$socksPort")
            }
        }
    }

    override fun close() {
        process.destroy()
        if (Build.VERSION.SDK_INT >= 26 && !process.waitFor(1, TimeUnit.SECONDS)) {
            process.destroyForcibly()
            process.waitFor(1, TimeUnit.SECONDS)
        }
        if (!isRunning()) discard()
    }

    private fun bridgeConfig(context: Context, bridges: List<String>): String {
        if (bridges.isEmpty()) return ""
        val plugin = File(context.applicationInfo.nativeLibraryDir, "liblyrebird.so")
        check(plugin.canExecute()) { "Bridge transport unavailable" }
        require(bridges.size <= 20)
        for (line in bridges) require(line.none { it.isISOControl() } && '#' !in line)
        val transports = bridges.map { it.substringBefore(' ') }.distinct()
        require(transports.all { it in listOf("obfs4", "snowflake", "webtunnel") })
        return buildString {
            append("UseBridges 1\n")
            append("ClientTransportPlugin ${transports.joinToString(",")} exec ${plugin.absolutePath}\n")
            for (line in bridges) append("Bridge $line\n")
        }
    }

    private fun discard() {
        directory.deleteRecursively()
        synchronized(live) { live.remove(directory.name) }
    }

    // Tor reads the key from a private file, which exists only while it runs.
    private fun writeKey(key: String) {
        val expanded = android.util.Base64.decode(key, android.util.Base64.NO_WRAP)
        try {
            require(expanded.size == 64)
            check(serviceDir.mkdir())
            android.system.Os.chmod(directory.absolutePath, 448) // 0700
            android.system.Os.chmod(serviceDir.absolutePath, 448)
            val file = File(serviceDir, "hs_ed25519_secret_key")
            check(file.createNewFile())
            android.system.Os.chmod(file.absolutePath, 384) // 0600
            val header = "== ed25519v1-secret: type0 ==".toByteArray(Charsets.US_ASCII).copyOf(32)
            file.outputStream().use {
                it.write(header)
                it.write(expanded)
                it.fd.sync()
            }
        } finally {
            expanded.fill(0)
        }
    }

    private companion object {
        // Directories of routes in this process; others are left by a killed one.
        val live = mutableSetOf<String>()

        fun removeStale(root: File) = synchronized(live) {
            root.listFiles { file -> file.name.startsWith("tor-preview-") && file.name !in live }
                ?.forEach { it.deleteRecursively() }
        }
    }

    private fun isRunning() = try { process.exitValue(); false } catch (_: IllegalThreadStateException) { true }

    private fun classifyBootstrapIssue(line: String): String {
        val reason = line.lowercase()
        return when {
            "clock" in reason || "skew" in reason -> "clock"
            "timed out" in reason || "timeout" in reason -> "timeout"
            "refused" in reason -> "refused"
            "network" in reason || "unreachable" in reason -> "network"
            "handshake" in reason || "tls" in reason -> "handshake"
            else -> "bootstrap"
        }
    }
}

private class MeshRoute(
    context: Context,
    private val port: Int,
    peer: String,
    key: String?,
    proxy: String,
    vpn: Boolean,
) : RunningRoute {
    private val mesh = Yggdrasil()
    private val socksPort = localPort()

    // Other apps reach loopback ports too: the proxy asks for the secret of this run.
    private val socksSecret = ByteArray(16).also(java.security.SecureRandom()::nextBytes)
        .joinToString("") { "%02x".format(it) }
    private val stack =
        if (vpn) null else YggdrasilUserSpaceStack(
            GomobileMeshTransport(mesh), socksPort, port, udpRelayPort = 0, socksSecret = socksSecret,
        )
    private var tunnel: MeshTunnel? = null
    private var system: SystemMeshProxy? = null

    init {
        val peers = JSONArray()
        val uris = peer.split(',').filter(String::isNotBlank)
        require(uris.size <= 16)
        for (text in uris) {
            val uri = URI(text)
            require(text.length <= 320 && uri.scheme in listOf("tcp", "tls") && uri.host != null && uri.port in 1..65535 &&
                uri.userInfo == null && uri.path.isEmpty() && uri.fragment == null &&
                (uri.query == null || uri.query.matches(Regex("key=[0-9a-f]{64}"))))
            peers.put(if (proxy.isEmpty()) uri.toASCIIString() else throughProxy(uri, proxy))
        }
        val config = JSONObject(String(Mobile.generateConfigJSON(), Charsets.UTF_8))
            .put("Peers", peers)
            // No listener for other nodes: on loopback any app could peer with this one.
            .put("Listen", JSONArray())
            .put("AdminListen", "none")
            .put("IfName", "none")
            .put("NodeInfoPrivacy", true)
            .put("MulticastInterfaces", JSONArray())
        if (key != null) {
            require(key.length == 128)
            config.put("PrivateKey", key)
        }
        try {
            mesh.startJSON(config.toString().toByteArray(Charsets.UTF_8))
            if (stack == null) {
                tunnel = MeshTunnel(context, mesh, port)
                system = SystemMeshProxy(InetAddress.getByName(mesh.addressString), port)
            } else {
                stack.start()
                check(stack.isRunning)
                Socket().use { it.connect(InetSocketAddress("127.0.0.1", socksPort), 1500) }
            }
        } catch (error: Exception) {
            close()
            throw error
        }
    }

    /** The proxy dials the node and resolves its name. */
    private fun throughProxy(uri: URI, proxy: String): String {
        val address = URI("socks://$proxy")
        require(address.host != null && address.port in 1..65535 && address.userInfo == null && address.path.isEmpty())
        val named = uri.scheme == "tls" && !uri.host.startsWith("[") && !uri.host.matches(Regex("[0-9.]+"))
        val query = listOfNotNull(uri.query, if (named) "sni=${uri.host}" else null).joinToString("&")
        val scheme = if (uri.scheme == "tls") "sockstls" else "socks"
        return "$scheme://$proxy/${uri.host}:${uri.port}" + if (query.isEmpty()) "" else "?$query"
    }

    override fun status(): Map<String, Any> = buildMap {
        // Another VPN took its place, or the user ended it.
        if (tunnel?.revoked == true) {
            put("ready", false)
            put("failed", true)
            put("bootstrapIssue", "vpnRevoked")
            return@buildMap
        }
        put("ready", true)
        put("endpoint", "[${mesh.addressString}]:$port")
        put("proxy", system?.socksAddress ?: "2pchat:$socksSecret@127.0.0.1:$socksPort")
        links()?.let { put("links", it) }
        system?.relayAddress?.let { put("udpRelay", it) }
    }

    /** To how many nodes this one is connected. */
    private fun links(): Int? = try {
        val peers = JSONArray(mesh.peersJSON)
        (0 until peers.length()).count { peers.optJSONObject(it)?.optBoolean("Up") == true }
    } catch (_: Exception) {
        null
    }

    override fun close() {
        // Close the Go node too so a blocked gomobile receive can unwind.
        try {
            stack?.stop()
            system?.close()
        } finally {
            mesh.stop()
            tunnel?.close()
        }
    }
}

private fun localPort(): Int = ServerSocket(0, 1, InetAddress.getByName("127.0.0.1")).use { it.localPort }
