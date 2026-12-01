package org.twopchat.twopchat_preview

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.net.VpnService
import android.os.Binder
import android.os.Build
import android.os.IBinder
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.system.ErrnoException
import android.system.Os
import android.system.OsConstants
import android.system.StructPollfd
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit
import kotlin.concurrent.thread
import mobile.Yggdrasil

/** Makes Yggdrasil a network of the system, for other applications too. */
class MeshVpnService : VpnService() {
    internal var onRevoked: (() -> Unit)? = null

    internal inner class Local : Binder() {
        val service get() = this@MeshVpnService
    }

    // The system binds it as a VPN, the application as its own service.
    override fun onBind(intent: Intent?): IBinder? = if (intent?.action == LOCAL) Local() else super.onBind(intent)

    override fun onRevoke() {
        onRevoked?.invoke()
        super.onRevoke()
    }

    internal fun establish(address: String, mtu: Int): ParcelFileDescriptor {
        val builder = Builder()
            .addAddress(address, 7)
            // All of Yggdrasil and nothing else; other traffic goes as before.
            .addRoute("200::", 7)
            .allowFamily(OsConstants.AF_INET)
            .allowFamily(OsConstants.AF_INET6)
            .allowBypass()
            .setBlocking(false)
            .setMtu(mtu)
            .setSession("Yggdrasil")
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) builder.setMetered(false)
        return checkNotNull(builder.establish()) { "The VPN is not allowed" }
    }

    internal companion object {
        const val LOCAL = "org.twopchat.twopchat_preview.MESH"
    }
}

/** Carries packets between the system and a node while it is open. */
internal class MeshTunnel(
    private val context: Context,
    private val mesh: Yggdrasil,
    port: Int,
) : AutoCloseable {
    private val filter = MeshFilter(port, SystemClock::elapsedRealtime)
    private val bound = CountDownLatch(1)
    private val workers = mutableListOf<Thread>()
    private var device: ParcelFileDescriptor? = null

    @Volatile private var service: MeshVpnService? = null

    @Volatile private var running = true

    @Volatile var revoked = false
        private set

    private val connection = object : ServiceConnection {
        override fun onServiceConnected(name: ComponentName?, binder: IBinder?) {
            service = (binder as? MeshVpnService.Local)?.service
            bound.countDown()
        }

        override fun onServiceDisconnected(name: ComponentName?) {
            revoked = true
        }
    }

    init {
        check(VpnService.prepare(context) == null) { "The VPN is not allowed" }
        val intent = Intent(context, MeshVpnService::class.java).setAction(MeshVpnService.LOCAL)
        try {
            check(context.bindService(intent, connection, Context.BIND_AUTO_CREATE))
            check(bound.await(5, TimeUnit.SECONDS))
            val vpn = checkNotNull(service)
            vpn.onRevoked = { revoked = true }
            // Larger packets were lost on some ways through the mesh.
            val tunnel = vpn.establish(mesh.addressString, MTU)
            device = tunnel
            workers += thread(name = "2PChat-MeshOut") { guarded { send(tunnel) } }
            workers += thread(name = "2PChat-MeshIn") { guarded { receive(tunnel) } }
        } catch (error: Exception) {
            close()
            throw error
        }
    }

    private fun guarded(work: () -> Unit) {
        try {
            work()
        } catch (_: Exception) {
            if (running) revoked = true
        }
    }

    // Each direction has a thread of its own, and only this one writes to the node: a write may wait
    // until received packets are taken.
    private fun send(tunnel: ParcelFileDescriptor) {
        val packet = ByteArray(MTU)
        val ready = StructPollfd().apply {
            fd = tunnel.fileDescriptor
            events = OsConstants.POLLIN.toShort()
        }
        while (running) {
            // Closing a descriptor does not wake whoever reads it.
            if (Os.poll(arrayOf(ready), 500) == 0) continue
            val length = Os.read(tunnel.fileDescriptor, packet, 0, packet.size)
            if (length > 0 && filter.outgoing(packet, length)) {
                // The node refuses some packets, for example from a link-local address.
                runCatching { mesh.sendBuffer(packet, length.toLong()) }
            }
        }
    }

    private fun receive(tunnel: ParcelFileDescriptor) {
        val packet = ByteArray(65535)
        while (running) {
            val length = mesh.recvBuffer(packet).toInt()
            if (!running) return
            if (length <= 0) {
                Thread.sleep(10) // the node stops, or had nothing
            } else if (filter.incoming(packet, length)) {
                write(tunnel, packet, length)
            }
        }
    }

    /** What the system does not take concerns that packet only; anyone may send a bad one. */
    private fun write(tunnel: ParcelFileDescriptor, packet: ByteArray, length: Int) {
        try {
            Os.write(tunnel.fileDescriptor, packet, 0, length)
        } catch (error: ErrnoException) {
            if (error.errno == OsConstants.EBADF) throw error
        }
    }

    /** The node must have been stopped, or it goes on waiting for packets. */
    override fun close() {
        running = false
        for (worker in workers) worker.join(2000)
        runCatching { device?.close() }
        device = null
        service?.onRevoked = null
        service = null
        runCatching { context.unbindService(connection) }
    }

    private companion object {
        const val MTU = 1280
    }
}
