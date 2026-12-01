package org.twopchat.twopchat_preview

import java.io.DataInputStream
import java.io.IOException
import java.net.BindException
import java.net.DatagramPacket
import java.net.DatagramSocket
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.Semaphore
import kotlin.concurrent.thread

/**
 * What the engine uses of Yggdrasil in VPN mode, in place of the user-space stack: a loopback SOCKS5
 * proxy and UDP relay, and connections to [port] forwarded to its listener. Every socket is bound
 * to the mesh address, so that nothing leaves by another network when the VPN ends.
 */
internal class SystemMeshProxy(private val address: InetAddress, private val port: Int) : AutoCloseable {
    private val loopback = InetAddress.getByName("127.0.0.1")
    private val slots = Semaphore(MAX_CONNECTIONS)
    private val open = mutableSetOf<AutoCloseable>()
    private var closed = false
    private val socks = keep(ServerSocket(0, 16, loopback))
    private val relay = keep(DatagramSocket(0, loopback))
    val socksPort get() = socks.localPort
    val relayPort get() = relay.localPort

    init {
        try {
            val incoming = keep(listen())
            accept("2PChat-MeshAccept", incoming, ::serveMesh)
            accept("2PChat-MeshSocks", socks, ::serveSocks)
            thread(name = "2PChat-MeshUdp", isDaemon = true) { runCatching { serveUdp() } }
        } catch (error: Exception) {
            close()
            throw error
        }
    }

    /** The system may need a moment to know the address. */
    private fun listen(): ServerSocket {
        var tries = 0
        while (true) {
            try {
                return ServerSocket(port, 16, address)
            } catch (error: BindException) {
                if (++tries == 20) throw error
                Thread.sleep(100)
            }
        }
    }

    private fun <T : AutoCloseable> keep(socket: T): T {
        synchronized(open) {
            if (closed) {
                socket.close()
                throw IOException("Closed")
            }
            open.add(socket)
        }
        return socket
    }

    private fun drop(socket: AutoCloseable) {
        synchronized(open) { open.remove(socket) }
        runCatching { socket.close() }
    }

    private fun accept(name: String, server: ServerSocket, serve: (Socket) -> Unit) {
        thread(name = name, isDaemon = true) {
            runCatching {
                while (true) {
                    val client = server.accept()
                    if (!slots.tryAcquire()) {
                        client.close()
                        continue
                    }
                    thread(isDaemon = true) {
                        try {
                            serve(keep(client))
                        } catch (_: Exception) {
                            // The other side sees the connection end.
                        } finally {
                            drop(client)
                            slots.release()
                        }
                    }
                }
            }
        }
    }

    private fun serveMesh(client: Socket) {
        val local = keep(Socket())
        try {
            local.connect(InetSocketAddress(loopback, port), 3000)
            join(client, local)
        } finally {
            drop(local)
        }
    }

    /** CONNECT to a numeric Yggdrasil address only; there is no resolver. */
    private fun serveSocks(client: Socket) {
        client.soTimeout = 12_000
        val input = DataInputStream(client.getInputStream())
        val output = client.getOutputStream()
        if (input.readUnsignedByte() != 5) return
        val methods = ByteArray(input.readUnsignedByte()).also(input::readFully)
        if (0.toByte() !in methods) {
            output.write(byteArrayOf(5, -1))
            return
        }
        output.write(byteArrayOf(5, 0))
        val request = ByteArray(4).also(input::readFully)
        if (request[0].toInt() != 5 || request[1].toInt() != 1 || request[3].toInt() != 4) {
            reply(client, 8)
            return
        }
        val raw = ByteArray(16).also(input::readFully)
        val target = input.readUnsignedShort()
        if (target == 0 || raw[0].toInt() and 0xfe != 2) {
            reply(client, 2)
            return
        }
        val remote = keep(Socket())
        try {
            try {
                remote.bind(InetSocketAddress(address, 0))
                remote.connect(InetSocketAddress(InetAddress.getByAddress(raw), target), 10_000)
            } catch (_: IOException) {
                reply(client, 4)
                return
            }
            reply(client, 0)
            join(client, remote)
        } finally {
            drop(remote)
        }
    }

    private fun reply(client: Socket, code: Byte) =
        client.getOutputStream().write(byteArrayOf(5, code, 0, 1, 0, 0, 0, 0, 0, 0))

    private fun join(a: Socket, b: Socket) {
        a.soTimeout = 0
        for (socket in listOf(a, b)) socket.tcpNoDelay = true
        val back = thread(isDaemon = true) { pump(b, a) }
        pump(a, b)
        back.join()
    }

    private fun pump(from: Socket, to: Socket) {
        try {
            from.getInputStream().copyTo(to.getOutputStream(), 1 shl 16)
            to.shutdownOutput()
        } catch (_: IOException) {
            runCatching { from.close() }
            runCatching { to.close() }
        }
    }

    private data class Flow(val client: InetSocketAddress, val target: InetSocketAddress)

    /** The engine's datagrams begin with "YUDP", the address and the port of the tracker. */
    private fun serveUdp() {
        val flows = mutableMapOf<Flow, DatagramSocket>()
        val packet = DatagramPacket(ByteArray(65535), 65535)
        while (true) {
            packet.length = packet.data.size
            relay.receive(packet)
            val data = packet.data
            val client = packet.socketAddress as InetSocketAddress
            if (packet.length <= HEADER || packet.length > HEADER + MAX_PAYLOAD || !client.address.isLoopbackAddress ||
                String(data, 0, 4, Charsets.US_ASCII) != "YUDP" || data[4].toInt() and 0xfe != 2
            ) {
                continue
            }
            val to = (data[20].toInt() and 0xff shl 8) or (data[21].toInt() and 0xff)
            if (to == 0) continue
            val target = InetSocketAddress(InetAddress.getByAddress(data.copyOfRange(4, 20)), to)
            runCatching {
                val flow = Flow(client, target)
                val socket = synchronized(flows) {
                    flows[flow] ?: if (flows.size >= MAX_FLOWS) null else openFlow(flows, flow)
                }
                socket?.send(DatagramPacket(data, HEADER, packet.length - HEADER))
            }
        }
    }

    private fun openFlow(flows: MutableMap<Flow, DatagramSocket>, flow: Flow): DatagramSocket {
        val socket = keep(DatagramSocket(InetSocketAddress(address, 0)))
        // Answers of others are not taken.
        socket.connect(flow.target)
        socket.soTimeout = 8000
        flows[flow] = socket
        thread(isDaemon = true) {
            val reply = DatagramPacket(ByteArray(MAX_PAYLOAD + 1), MAX_PAYLOAD + 1)
            runCatching {
                while (true) {
                    reply.length = reply.data.size
                    socket.receive(reply)
                    if (reply.length in 1..MAX_PAYLOAD) {
                        relay.send(DatagramPacket(reply.data, reply.length, flow.client))
                    }
                }
            }
            synchronized(flows) { flows.remove(flow) }
            drop(socket)
        }
        return socket
    }

    override fun close() {
        val all = synchronized(open) {
            closed = true
            open.toList().also { open.clear() }
        }
        for (socket in all) runCatching { socket.close() }
    }

    private companion object {
        const val MAX_CONNECTIONS = 128 // three threads each
        const val MAX_FLOWS = 32
        const val HEADER = 22
        const val MAX_PAYLOAD = 1280 - 48
    }
}
