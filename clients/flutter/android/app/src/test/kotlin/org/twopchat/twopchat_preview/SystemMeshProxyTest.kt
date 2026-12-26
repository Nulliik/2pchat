package org.twopchat.twopchat_preview

import java.net.BindException
import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import kotlin.concurrent.thread
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class SystemMeshProxyTest {
    /** A second local address, distinct from the listener on 127.0.0.1.
     * macOS may not have a 127.0.0.2 alias configured. */
    private val mesh = try {
        val address = InetAddress.getByName("127.0.0.2")
        ServerSocket(0, 1, address).use { address }
    } catch (_: BindException) {
        InetAddress.getByName("::1")
    }

    private fun port() = ServerSocket(0).use { it.localPort }

    @Test
    fun connectionsReachTheListener() {
        val port = port()
        ServerSocket(port, 1, InetAddress.getByName("127.0.0.1")).use { listener ->
            SystemMeshProxy(mesh, port).use {
                val echo = thread {
                    listener.accept().use { socket ->
                        val data = ByteArray(5)
                        socket.getInputStream().readNBytes(data, 0, 5)
                        socket.getOutputStream().write(data.reversedArray())
                    }
                }
                Socket(mesh, port).use { socket ->
                    socket.soTimeout = 5000
                    socket.getOutputStream().write("hello".toByteArray())
                    assertEquals("olleh", String(socket.getInputStream().readNBytes(5)))
                    assertEquals(-1, socket.getInputStream().read())
                }
                echo.join(5000)
            }
        }
    }

    /** "user:secret" and the port of the proxy. */
    private fun socks(proxy: SystemMeshProxy): Pair<String, Int> =
        proxy.socksAddress.split('@').let { it[0] to it[1].substringAfter(':').toInt() }

    private fun signIn(socket: Socket, user: String, secret: String): Int {
        socket.soTimeout = 5000
        socket.getOutputStream().write(byteArrayOf(5, 1, 2))
        assertArrayEquals(byteArrayOf(5, 2), socket.getInputStream().readNBytes(2))
        socket.getOutputStream().write(
            byteArrayOf(1, user.length.toByte()) + user.toByteArray() +
                byteArrayOf(secret.length.toByte()) + secret.toByteArray(),
        )
        return socket.getInputStream().readNBytes(2)[1].toInt()
    }

    private fun ask(proxy: SystemMeshProxy, vararg request: Int): ByteArray {
        val (login, port) = socks(proxy)
        return Socket("127.0.0.1", port).use { socket ->
            assertEquals(0, signIn(socket, login.substringBefore(':'), login.substringAfter(':')))
            socket.getOutputStream().write(ByteArray(request.size) { request[it].toByte() })
            socket.getInputStream().readNBytes(2)
        }
    }

    @Test
    fun theSecretIsRequired() {
        SystemMeshProxy(mesh, port()).use { proxy ->
            val (login, port) = socks(proxy)
            Socket("127.0.0.1", port).use { socket ->
                socket.soTimeout = 5000
                socket.getOutputStream().write(byteArrayOf(5, 1, 0))
                assertArrayEquals(byteArrayOf(5, -1), socket.getInputStream().readNBytes(2))
            }
            Socket("127.0.0.1", port).use { socket ->
                assertEquals(1, signIn(socket, login.substringBefore(':'), "0".repeat(32)))
            }
        }
    }

    @Test
    fun onlyMeshAddressesAreDialed() {
        SystemMeshProxy(mesh, port()).use { proxy ->
            // Another network, a name, and a command that is not CONNECT.
            val loopback = IntArray(16).also { it[15] = 1 }
            assertEquals(2, ask(proxy, 5, 1, 0, 4, *loopback, 0, 80)[1].toInt())
            assertEquals(8, ask(proxy, 5, 1, 0, 3, 1, 'a'.code, 0, 80)[1].toInt())
            val node = IntArray(16).also { it[0] = 2; it[15] = 1 }
            assertEquals(8, ask(proxy, 5, 2, 0, 4, *node, 0, 80)[1].toInt())
            assertEquals(2, ask(proxy, 5, 1, 0, 4, *node, 0, 0)[1].toInt())
        }
    }

    /** A closed listener still takes connections until its thread leaves accept(). */
    private fun refused(address: InetAddress, port: Int): Boolean {
        val end = System.nanoTime() + 5_000_000_000
        while (System.nanoTime() < end) {
            if (runCatching { Socket(address, port).close() }.isFailure) return true
            Thread.sleep(10)
        }
        return false
    }

    @Test
    fun closingEndsEverything() {
        val port = port()
        val proxy = SystemMeshProxy(mesh, port)
        val socks = socks(proxy).second
        val waiting = Socket("127.0.0.1", socks).apply { soTimeout = 5000 }
        Thread.sleep(100)
        proxy.close()
        assertTrue(runCatching { waiting.getInputStream().read() }.getOrDefault(-1) == -1)
        assertTrue(refused(InetAddress.getByName("127.0.0.1"), socks))
        assertTrue(refused(mesh, port))
    }
}
