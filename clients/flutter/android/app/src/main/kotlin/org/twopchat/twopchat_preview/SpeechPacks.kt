package org.twopchat.twopchat_preview

import android.content.Context
import java.io.File
import java.nio.ByteBuffer
import java.nio.channels.FileChannel
import java.security.MessageDigest
import java.util.Locale
import org.json.JSONObject

internal class MissingPack(val details: Map<String, Any>) : Exception()

internal class SpeechPacks(context: Context) {
    private val dir = File(context.noBackupFilesDir, "speech")
    private val assets = context.assets
    private val models by lazy {
        val catalog = assets.open("asr/languages.json").bufferedReader().use { JSONObject(it.readText()) }
        buildMap<String, String> {
            for (id in catalog.keys()) {
                val codes = catalog.getJSONObject(id).getJSONArray("languages")
                for (i in 0 until codes.length()) put(codes.getString(i), id)
            }
        } to catalog
    }

    private val codes get() = listOf("ru", "en", "uk") + models.first.keys
    // Ukrainian shares weights with Russian and English, but is manual only.
    val candidates get() = codes.filterNot { it == "uk" }.joinToString(",")

    private fun title(code: String): String {
        val name = Locale.forLanguageTag(code).getDisplayName(Locale.getDefault())
        return if (code.startsWith("ku-")) "$name ($code)" else name
    }

    fun languages() = codes.associateWith(::title)

    fun weights(code: String): ByteBuffer? {
        require(code in codes)
        val id = models.first[code] ?: return null
        val pack = models.second.getJSONObject(id)
        val hash = pack.getString("sha256")
        val file = File(dir, "$hash.tzf")
        if (file.isFile && file.length() == pack.getLong("raw")) {
            file.inputStream().channel.use { channel ->
                val data = channel.map(FileChannel.MapMode.READ_ONLY, 0, channel.size())
                val digest = MessageDigest.getInstance("SHA-256")
                digest.update(data.duplicate())
                if (digest.digest().joinToString("") { "%02x".format(it) } == hash) return data
            }
        }
        throw MissingPack(mapOf(
            "code" to code, "title" to title(code), "name" to id, "path" to dir.path,
            "bytes" to pack.getLong("bytes"),
            "languages" to models.first.filterValues { it == id }.keys.joinToString { title(it) },
        ))
    }
}
