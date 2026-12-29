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

    private val codes get() = BUNDLED + models.first.keys
    // Ukrainian shares weights with Russian and English, but is manual only.
    val candidates get() = codes.filterNot { it == "uk" }.joinToString(",")

    private fun title(code: String): String {
        val name = Locale.forLanguageTag(code).getDisplayName(Locale.getDefault())
        return if (code.startsWith("ku-")) "$name ($code)" else name
    }

    fun languages() = codes.associateWith(::title)

    private fun file(id: String) =
        File(dir, "${models.second.getJSONObject(id).getString("sha256")}.tzf")

    private fun installed(id: String) =
        file(id).let { it.isFile && it.length() == models.second.getJSONObject(id).getLong("raw") }

    /** The languages that need no download. */
    fun ready() = codes.filter { it in BUNDLED || installed(models.first.getValue(it)) }

    /** The packs that were downloaded. */
    fun list(): List<Map<String, Any>> = models.second.keys().asSequence().filter(::installed).map { id ->
        mapOf("name" to id, "languages" to languagesOf(id), "bytes" to file(id).length())
    }.toList()

    /** A recognition that runs keeps the weights it has mapped. */
    fun delete(id: String) {
        require(models.second.has(id))
        val file = file(id)
        check(file.delete() || !file.exists())
    }

    private fun languagesOf(id: String) =
        models.first.filterValues { it == id }.keys.joinToString { title(it) }

    /** The model of [BUNDLED] is not compressed in the APK, so it is mapped from there. */
    private fun bundled(): ByteBuffer = assets.openFd("asr/en-ru-uk.tzf").use { file ->
        file.createInputStream().use {
            it.channel.map(FileChannel.MapMode.READ_ONLY, file.startOffset, file.declaredLength)
        }
    }

    fun weights(code: String, unsure: Boolean = false): ByteBuffer {
        if (code in BUNDLED) return bundled()
        val id = requireNotNull(models.first[code])
        val pack = models.second.getJSONObject(id)
        val hash = pack.getString("sha256")
        val file = file(id)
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
            "languages" to languagesOf(id), "unsure" to unsure,
        ))
    }

    private companion object {
        val BUNDLED = listOf("ru", "en", "uk")
    }
}
