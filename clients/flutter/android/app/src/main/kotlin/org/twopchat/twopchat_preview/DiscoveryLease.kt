package org.twopchat.twopchat_preview

import android.content.Context
import android.net.wifi.WifiManager

internal class DiscoveryLease(private val context: Context) {
    private var lock: WifiManager.MulticastLock? = null

    fun acquire() {
        if (lock != null) return
        val wifi = context.applicationContext.getSystemService(WifiManager::class.java) ?: return
        val next = wifi.createMulticastLock("2pchat-preview-discovery")
        next.setReferenceCounted(false)
        next.acquire()
        lock = next
    }

    fun release() {
        val current = lock ?: return
        if (current.isHeld) current.release()
        lock = null
    }
}
