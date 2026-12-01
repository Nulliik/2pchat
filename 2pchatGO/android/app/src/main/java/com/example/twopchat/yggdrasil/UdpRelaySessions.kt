package com.example.twopchat.yggdrasil

import java.net.InetSocketAddress
import java.util.concurrent.TimeUnit

/** Owns temporary mesh source ports for local UDP flows. */
internal class UdpRelaySessions(
    private val now: () -> Long = System::nanoTime,
) {
    private data class Session(
        val client: InetSocketAddress,
        val target: InetSocketAddress,
        val deadline: Long,
    )

    private val sessions = mutableMapOf<Int, Session>()
    private var nextPort = 40000

    @Synchronized
    fun open(client: InetSocketAddress, target: InetSocketAddress): Int? {
        val time = now()
        sessions.entries.removeAll { time - it.value.deadline >= 0 }
        sessions.entries.firstOrNull { (_, session) ->
            session.client == client && session.target == target
        }?.let { return it.key }
        if (sessions.size >= 32) return null
        while (nextPort in sessions) advance()
        val port = nextPort
        advance()
        sessions[port] = Session(client, target, time + TimeUnit.SECONDS.toNanos(8))
        return port
    }

    @Synchronized
    fun clientFor(port: Int, source: InetSocketAddress): InetSocketAddress? {
        val session = sessions[port] ?: return null
        if (now() - session.deadline >= 0) {
            sessions.remove(port)
            return null
        }
        return session.client.takeIf { session.target == source }
    }

    @Synchronized
    fun clear() = sessions.clear()

    private fun advance() {
        nextPort = if (nextPort == 60000) 40000 else nextPort + 1
    }
}
