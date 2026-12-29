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
    private val bundled = listOf("ru", "en", "uk")
    private val catalog by lazy {
        assets.open("asr/languages.json").bufferedReader().use { JSONObject(it.readText()) }
    }
    private val models by lazy {
        buildMap<String, String> {
            for (id in catalog.keys()) {
                val codes = catalog.getJSONObject(id).getJSONArray("languages")
                for (i in 0 until codes.length()) put(codes.getString(i), id)
            }
        }
    }

    private val codes get() = bundled + models.keys
    // Ukrainian shares weights with Russian and English, but is manual only.
    val candidates get() = codes.filterNot { it == "uk" }.joinToString(",")

    private fun title(code: String, locale: Locale = Locale.getDefault()): String {
        val name = Locale.forLanguageTag(code).getDisplayName(locale)
        return if (code.startsWith("ku-")) "$name ($code)" else name
    }

    fun languages() = codes.associateWith { title(it) }

    // Only catalog entries can resolve to a removable file. Never accept a path
    // from the UI, and never delete the APK's bundled multilingual model.
    private fun modelFile(id: String): File {
        val hash = catalog.getJSONObject(id).getString("sha256")
        return File(dir, "$hash.tzf")
    }

    private fun installed(id: String) = modelFile(id).let {
        it.isFile && it.length() == catalog.getJSONObject(id).getLong("raw")
    }

    fun ready() = codes.filter { it in bundled || installed(models.getValue(it)) }

    private fun details(id: String, locale: Locale): Map<String, Any> {
        val pack = catalog.getJSONObject(id)
        val languages = models.filterValues { it == id }.keys
        return mapOf(
            "name" to id, "path" to dir.path, "bytes" to pack.getLong("bytes"),
            "raw" to pack.getLong("raw"), "installed" to installed(id),
            "codes" to languages.map { it.substringBefore('-') },
            "languages" to languages.joinToString { title(it, locale) },
        )
    }

    fun list(language: String): List<Map<String, Any>> {
        val locale = Locale.forLanguageTag(language)
        val raw = assets.openFd("asr/en-ru-uk.tzf").use { it.length }
        return buildList {
            add(mapOf(
                "name" to "en-ru-uk", "bundled" to true, "installed" to true, "raw" to raw,
                "codes" to bundled,
                "languages" to bundled.joinToString { title(it, locale) },
            ))
            for (id in catalog.keys()) add(details(id, locale))
        }
    }

    @Synchronized
    fun delete(id: String) {
        val file = modelFile(id)
        check(!file.exists() || file.delete())
    }

    /** The model of [bundled] is not compressed in the APK, so it is mapped from there. */
    private fun bundledWeights(): ByteBuffer = assets.openFd("asr/en-ru-uk.tzf").use { file ->
        file.createInputStream().use {
            it.channel.map(FileChannel.MapMode.READ_ONLY, file.startOffset, file.declaredLength)
        }
    }

    @Synchronized
    fun weights(code: String, unsure: Boolean = false): ByteBuffer {
        if (code in bundled) return bundledWeights()
        val id = requireNotNull(models[code])
        val pack = catalog.getJSONObject(id)
        val hash = pack.getString("sha256")
        val file = modelFile(id)
        if (file.isFile && file.length() == pack.getLong("raw")) {
            file.inputStream().channel.use { channel ->
                val data = channel.map(FileChannel.MapMode.READ_ONLY, 0, channel.size())
                val digest = MessageDigest.getInstance("SHA-256")
                digest.update(data.duplicate())
                if (digest.digest().joinToString("") { "%02x".format(it) } == hash) return data
            }
        }
        throw MissingPack(details(id, Locale.getDefault()) + mapOf("code" to code, "title" to title(code), "unsure" to unsure))
    }
}
