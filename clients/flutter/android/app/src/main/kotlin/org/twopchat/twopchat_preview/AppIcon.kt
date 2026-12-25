package org.twopchat.twopchat_preview

import android.content.ComponentName
import android.content.Context
import android.content.pm.PackageManager

/**
 * Launcher icon and label. Each choice is an activity-alias of MainActivity in
 * the manifest; exactly one of them is enabled at a time.
 */
internal object AppIcon {
    const val DEFAULT = "default"

    // Choice id to alias class; the first entry is enabled in the manifest.
    private val aliases = linkedMapOf(
        DEFAULT to "LauncherDefault",
        "blue" to "LauncherBlue",
        "noir" to "LauncherNoir",
        "neon" to "LauncherNeon",
        "currency" to "LauncherCurrency",
    )

    val ids: List<String> get() = aliases.keys.toList()

    private fun component(context: Context, alias: String) =
        ComponentName(context.packageName, "${MainActivity::class.java.`package`!!.name}.$alias")

    fun current(context: Context): String {
        val pm = context.packageManager
        for ((id, alias) in aliases) {
            val state = pm.getComponentEnabledSetting(component(context, alias))
            val enabled = state == PackageManager.COMPONENT_ENABLED_STATE_ENABLED ||
                (state == PackageManager.COMPONENT_ENABLED_STATE_DEFAULT && id == DEFAULT)
            if (enabled) return id
        }
        return DEFAULT
    }

    /** Enables the chosen alias before disabling the others, so a launcher entry always exists. */
    fun set(context: Context, id: String): Boolean {
        val target = aliases[id] ?: return false
        val pm = context.packageManager
        pm.setComponentEnabledSetting(
            component(context, target),
            PackageManager.COMPONENT_ENABLED_STATE_ENABLED,
            PackageManager.DONT_KILL_APP,
        )
        for (alias in aliases.values) {
            if (alias == target) continue
            pm.setComponentEnabledSetting(
                component(context, alias),
                PackageManager.COMPONENT_ENABLED_STATE_DISABLED,
                PackageManager.DONT_KILL_APP,
            )
        }
        return true
    }
}
