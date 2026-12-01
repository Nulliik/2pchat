package org.twopchat.twopchat_preview

import java.net.InetAddress
import java.net.ServerSocket
import java.net.Socket
import kotlin.concurrent.thread
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class SystemMeshProxyTest {
    /** Stands in for the mesh address. */
    private val mesh = InetAddress.getByName("127.0.0.2")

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

    private fun ask(proxy: SystemMeshProxy, vararg request: Int): ByteArray =
        Socket("127.0.0.1", proxy.socksPort).use { socket ->
            socket.soTimeout = 5000
            socket.getOutputStream().write(byteArrayOf(5, 1, 0))
            assertArrayEquals(byteArrayOf(5, 0), socket.getInputStream().readNBytes(2))
            socket.getOutputStream().write(ByteArray(request.size) { request[it].toByte() })
            socket.getInputStream().readNBytes(2)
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

    @Test
    fun closingEndsEverything() {
        val port = port()
        val proxy = SystemMeshProxy(mesh, port)
        val socks = proxy.socksPort
        val waiting = Socket("127.0.0.1", socks).apply { soTimeout = 5000 }
        Thread.sleep(100)
        proxy.close()
        assertTrue(runCatching { waiting.getInputStream().read() }.getOrDefault(-1) == -1)
        assertTrue(runCatching { Socket("127.0.0.1", socks) }.isFailure)
        assertTrue(runCatching { Socket(mesh, port) }.isFailure)
    }
}
