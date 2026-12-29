package org.twopchat.twopchat_preview

import android.content.res.AssetManager
import java.nio.ByteBuffer
import kotlin.concurrent.thread
import org.json.JSONArray
import org.json.JSONObject

/**
 * The sound of one recording at 16 kHz, in memory only. All of it is kept until the recording ends,
 * so that dictation can begin in the middle or start again in another language.
 */
internal class Speech(private val rate: Int) {
    @Suppress("PLATFORM_CLASS_MAPPED_TO_KOTLIN") // for wait and notifyAll
    private val lock = Object()
    private val seconds = ArrayList<ShortArray>()
    private var used = 0
    private var ended = false
    private var phase = 0
    private var weighted = 0L

    /** Averages over each 16 kHz interval and carries the fraction to the next call. */
    fun add(pcm: ShortArray) = synchronized(lock) {
        if (!ended) for (value in pcm) {
            var remaining = RATE
            while (remaining > 0) {
                val take = minOf(rate - phase, remaining)
                weighted += take.toLong() * value
                phase += take
                remaining -= take
                if (phase == rate) {
                    if (used % RATE == 0) seconds += ShortArray(RATE)
                    seconds[used / RATE][used % RATE] = (weighted / rate).toInt().toShort()
                    used++
                    weighted = 0
                    phase = 0
                }
            }
        }
        lock.notifyAll()
    }

    fun end() = synchronized(lock) {
        ended = true
        lock.notifyAll()
    }

    /** Wakes a reader that should look whether it is still wanted. */
    fun wake() = synchronized(lock) { lock.notifyAll() }

    /** Forgets the sound. */
    fun clear() = synchronized(lock) {
        ended = true
        seconds.forEach { it.fill(0) }
        seconds.clear()
        used = 0
        lock.notifyAll()
    }

    /** Copies what follows [from] into [into], waiting for at least [least] samples; 0 at the end. */
    fun read(from: Int, into: FloatArray, least: Int, wanted: () -> Boolean): Int = synchronized(lock) {
        while (!ended && wanted() && used - from < least) lock.wait()
        val count = if (wanted()) (used - from).coerceIn(0, into.size) else 0
        for (i in 0 until count) into[i] = seconds[(from + i) / RATE][(from + i) % RATE] / 32768f
        count
    }

    companion object {
        const val RATE = 16_000
    }
}

/** The words of a dictation: those that are final, and those that may still change. */
internal class DictatedText {
    private val settled = StringBuilder()
    private var open = ""

    fun apply(events: String) {
        val list = JSONArray(events)
        for (i in 0 until list.length()) {
            val event = list.getJSONObject(i)
            when (event.getString("type")) {
                "commit" -> settled.append(words(settled.isEmpty(), event.getJSONArray("words")))
                "replace" -> {
                    settled.setLength(0)
                    settled.append(words(true, event.getJSONArray("words")))
                }
                "partial" -> open = words(settled.isEmpty(), event.getJSONArray("open"), event.getJSONArray("tail"))
            }
        }
    }

    private fun words(first: Boolean, vararg lists: JSONArray): String {
        val text = StringBuilder()
        for (list in lists) {
            for (i in 0 until list.length()) {
                val word: JSONObject = list.getJSONObject(i)
                if (!(first && text.isEmpty()) && !word.optBoolean("join")) text.append(' ')
                text.append(word.getString("text"))
            }
        }
        return text.toString()
    }

    /** The recognizer marks an unfinished sentence with dots that nobody dictated. */
    override fun toString() = "$settled$open".trim().removeSuffix("...").removeSuffix("…")
}

/** Turns [speech] into text while it is being recorded. Everything happens on the device. */
internal class Dictation(
    private val assets: AssetManager,
    private val packs: SpeechPacks,
    private val language: String,
    private val speech: Speech,
) {
    private external fun begin(assets: AssetManager, language: String, weights: ByteBuffer?): Long
    private external fun push(handle: Long, samples: FloatArray, count: Int): ByteArray?
    private external fun end(handle: Long)

    @Volatile var text = ""
        private set

    @Volatile private var wanted = true

    /** [ready] is called once the model is loaded, [done] at the end; both on the worker thread. */
    fun start(ready: () -> Unit, done: (Result<String>) -> Unit) {
        thread(name = "2PChat-Dictation") { done(runCatching { listen(ready) }) }
    }

    fun cancel() {
        wanted = false
        speech.wake()
    }

    private fun listen(ready: () -> Unit): String {
        val handle = begin(assets, language, packs.weights(language))
        check(handle != 0L)
        val block = FloatArray(Speech.RATE)
        try {
            ready()
            val words = DictatedText()
            var at = 0
            while (true) {
                val count = speech.read(at, block, Speech.RATE / 10) { wanted }
                if (!wanted) return text
                at += count
                push(handle, block, count)?.let { words.apply(String(it, Charsets.UTF_8)) }
                text = words.toString()
                if (count == 0) return text
            }
        } finally {
            block.fill(0f)
            end(handle)
        }
    }

    private companion object {
        init { System.loadLibrary("voice_asr") }
    }
}
