package com.example.twopchat.yggdrasil

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.net.InetSocketAddress
import java.util.concurrent.TimeUnit

class UdpRelaySessionsTest {
    @Test
    fun `replies must match the tracker and an unexpired flow`() {
        var now = 0L
        val sessions = UdpRelaySessions { now }
        val client = InetSocketAddress("127.0.0.1", 43210)
        val tracker = InetSocketAddress("200::1", 6969)
        val differentPort = InetSocketAddress("200::1", 6970)
        val differentAddress = InetSocketAddress("200::2", 6969)
        val port = checkNotNull(sessions.open(client, tracker))

        assertEquals(port, sessions.open(client, tracker))
        assertNotEquals(port, sessions.open(client, differentPort))
        assertEquals(client, sessions.clientFor(port, tracker))
        assertNull(sessions.clientFor(port, differentPort))
        assertNull(sessions.clientFor(port, differentAddress))

        now = TimeUnit.SECONDS.toNanos(8)
        assertNull(sessions.clientFor(port, tracker))
        assertNotEquals(port, sessions.open(client, tracker))
    }

    @Test
    fun `expired flows release capacity`() {
        var now = 0L
        val sessions = UdpRelaySessions { now }
        val tracker = InetSocketAddress("200::1", 6969)
        for (port in 40000 until 40032) {
            checkNotNull(sessions.open(InetSocketAddress("127.0.0.1", port), tracker))
        }
        val next = InetSocketAddress("127.0.0.1", 40032)
        assertNull(sessions.open(next, tracker))
        now = TimeUnit.SECONDS.toNanos(8)
        checkNotNull(sessions.open(next, tracker))
    }
}
