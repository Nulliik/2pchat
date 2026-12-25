package org.twopchat.twopchat_preview

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class MeshFilterTest {
    private var time = 0L
    private val filter = MeshFilter(41000) { time }

    private fun packet(protocol: Int, from: Int, to: Int, flags: Int = 0, source: Int = 2, destination: Int = 3) =
        ByteArray(60).also {
            it[0] = 0x60
            it[6] = protocol.toByte()
            it[8] = source.toByte()
            it[23] = 7
            it[24] = destination.toByte()
            it[39] = 9
            it[40] = (from shr 8).toByte()
            it[41] = from.toByte()
            it[42] = (to shr 8).toByte()
            it[43] = to.toByte()
            it[53] = flags.toByte()
        }

    private fun incoming(packet: ByteArray) = filter.incoming(packet, packet.size)

    @Test
    fun onlyTheListenerTakesConnections() {
        assertTrue(incoming(packet(TCP, 5, 41000, SYN)))
        assertFalse(incoming(packet(TCP, 5, 22, SYN)))
        // Other flags do not make it an answer.
        assertFalse(incoming(packet(TCP, 5, 22, SYN or 8 or 32)))
        assertTrue(incoming(packet(TCP, 22, 5, SYN or ACK)))
        assertTrue(incoming(packet(TCP, 22, 5, ACK)))
    }

    @Test
    fun onlyAskedDatagramsComeIn() {
        assertFalse(incoming(packet(UDP, 53, 6000)))
        val asked = packet(UDP, 6000, 53).also {
            it[8] = 3
            it[23] = 9
            it[24] = 2
            it[39] = 7
        }
        assertTrue(filter.outgoing(asked, asked.size))
        assertTrue(incoming(packet(UDP, 53, 6000)))
        assertFalse(incoming(packet(UDP, 54, 6000)))
        assertFalse(incoming(packet(UDP, 53, 6001)))
        assertFalse(incoming(packet(UDP, 53, 6000).also { it[23] = 8 }))
        time = 200_000
        assertFalse(incoming(packet(UDP, 53, 6000)))
    }

    @Test
    fun memoryOfDatagramsIsBounded() {
        for (port in 1..5000) {
            val out = packet(UDP, port, 53)
            assertTrue(filter.outgoing(out, out.size))
        }
        val flows = MeshFilter::class.java.getDeclaredField("flows").apply { isAccessible = true }.get(filter) as Map<*, *>
        assertTrue(flows.size <= 256)
    }

    @Test
    fun onlyPacketsOfTheMeshPass() {
        assertTrue(incoming(packet(ICMP, 0, 0)))
        assertFalse(incoming(packet(ICMP, 0, 0, source = 0x20)))
        assertFalse(incoming(packet(ICMP, 0, 0, destination = 0xfe)))
        assertFalse(incoming(packet(44, 0, 0))) // a fragment
        assertFalse(incoming(packet(0, 0, 0)))
        assertFalse(incoming(packet(TCP, 5, 41000, SYN).also { it[0] = 0x45 }))
        val other = packet(TCP, 5, 6, SYN, destination = 0x20)
        assertFalse(filter.outgoing(other, other.size))
        // Cut off, and of a length that is not true.
        val whole = packet(TCP, 5, 41000, SYN)
        for (length in 0 until 60) assertFalse(filter.incoming(whole, length))
        assertFalse(filter.incoming(whole, 61))
        assertFalse(filter.incoming(whole, -1))
        for (length in 0 until 40) assertFalse(filter.outgoing(whole, length))
    }

    private companion object {
        const val TCP = 6
        const val UDP = 17
        const val ICMP = 58
        const val SYN = 2
        const val ACK = 16
    }
}
