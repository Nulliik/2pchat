package org.twopchat.twopchat_preview

/**
 * Lets packets of Yggdrasil through in VPN mode. Everyone on the mesh may send to this device, and
 * every service on it listens there too: only answers come in, and connections to [port].
 */
internal class MeshFilter(private val port: Int, private val now: () -> Long) {
    private data class Flow(val remote: List<Byte>, val remotePort: Int, val localPort: Int)

    private val flows = LinkedHashMap<Flow, Long>(16, .75f, true)

    /** Whether a packet of this device belongs to the mesh. */
    fun outgoing(packet: ByteArray, length: Int): Boolean {
        if (!valid(packet, length) || !mesh(packet[DESTINATION])) return false
        if (packet[PROTOCOL].toInt() == UDP && length >= HEADER + 8) {
            synchronized(flows) {
                flows[Flow(address(packet, DESTINATION), word(packet, HEADER + 2), word(packet, HEADER))] = now()
                if (flows.size > MAX_FLOWS) flows.remove(flows.keys.first())
            }
        }
        return true
    }

    /** Whether a packet of the mesh may reach this device. */
    fun incoming(packet: ByteArray, length: Int): Boolean {
        if (!valid(packet, length) || !mesh(packet[SOURCE]) || !mesh(packet[DESTINATION])) return false
        return when (packet[PROTOCOL].toInt() and 0xff) {
            ICMP -> true
            // The system knows its connections; only beginning one needs a decision.
            TCP -> length >= HEADER + 20 &&
                ((packet[HEADER + 13].toInt() and (SYN or ACK)) != SYN || word(packet, HEADER + 2) == port)
            UDP -> length >= HEADER + 8 && synchronized(flows) {
                val since = flows[Flow(address(packet, SOURCE), word(packet, HEADER), word(packet, HEADER + 2))]
                since != null && now() - since < UDP_MILLIS
            }
            else -> false // also parts of packets, which show no port
        }
    }

    private fun valid(packet: ByteArray, length: Int) =
        length in HEADER..packet.size && (packet[0].toInt() shr 4) and 0xf == 6

    private fun mesh(first: Byte) = first.toInt() and 0xfe == 2

    private fun address(packet: ByteArray, at: Int) = packet.slice(at until at + 16)

    private fun word(packet: ByteArray, at: Int) =
        ((packet[at].toInt() and 0xff) shl 8) or (packet[at + 1].toInt() and 0xff)

    private companion object {
        const val HEADER = 40
        const val PROTOCOL = 6
        const val SOURCE = 8
        const val DESTINATION = 24
        const val TCP = 6
        const val UDP = 17
        const val ICMP = 58
        const val SYN = 2
        const val ACK = 16
        const val MAX_FLOWS = 256
        const val UDP_MILLIS = 120_000L
    }
}
