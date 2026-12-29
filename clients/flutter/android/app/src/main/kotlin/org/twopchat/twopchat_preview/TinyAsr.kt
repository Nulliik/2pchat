package org.twopchat.twopchat_preview

import android.content.res.AssetManager
import android.media.AudioFormat
import android.media.MediaFormat
import java.nio.ShortBuffer
import org.json.JSONArray

/** One bounded stream per recording. Only model weights are read from disk. */
internal class TinyAsr(
    private val assets: AssetManager,
    private val packs: SpeechPacks,
    private val language: String?,
) : AutoCloseable {
    private external fun detect(assets: AssetManager, samples: FloatArray, count: Int, candidates: String, confidence: FloatArray): String?
    private external fun begin(assets: AssetManager, language: String, weights: java.nio.ByteBuffer?): Long
    private external fun push(handle: Long, samples: FloatArray, count: Int)
    private external fun next(handle: Long): ByteArray?
    private external fun end(handle: Long)

    private val samples = FloatArray(16_000 * 20)
    private val text = StringBuilder()
    private var handle = 0L
    // A little context protects the first word when speech starts immediately.
    private var used = 8_000
    private var phase = 0
    private var weighted = 0f

    fun accept(format: MediaFormat, pcm: ShortBuffer) {
        val rate = format.getInteger(MediaFormat.KEY_SAMPLE_RATE)
        val channels = format.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
        require(rate in 4000..192_000 && channels in 1..8 && pcm.remaining() % channels == 0)
        require(!format.containsKey(MediaFormat.KEY_PCM_ENCODING) ||
            format.getInteger(MediaFormat.KEY_PCM_ENCODING) == AudioFormat.ENCODING_PCM_16BIT)
        // Average channels and integrate over each 16 kHz sample interval.
        // Carry the fractional frame across decoder buffers (e.g. 44.1 kHz).
        while (pcm.hasRemaining()) {
            var sum = 0
            repeat(channels) { sum += pcm.get().toInt() }
            val value = sum / (32768f * channels)
            var remaining = 16_000
            while (remaining > 0) {
                val take = minOf(rate - phase, remaining)
                weighted += take * value
                phase += take
                remaining -= take
                if (phase == rate) {
                    samples[used++] = weighted / rate
                    weighted = 0f
                    phase = 0
                    if (used == samples.size) flush()
                }
            }
        }
    }

    private fun flush() {
        if (used == 0) return
        if (handle == 0L) {
            val confidence = FloatArray(1) { 1f }
            val code = language ?: checkNotNull(detect(assets, samples, used, packs.candidates, confidence))
            if (code.isEmpty()) {
                used = 0
                return
            }
            handle = begin(assets, code, packs.weights(code, confidence[0] < SURE))
            check(handle != 0L)
        }
        push(handle, samples, used)
        used = 0
        drain()
    }

    private fun drain() {
        while (true) {
            val json = next(handle) ?: break
            val words = JSONArray(String(json, Charsets.UTF_8))
            for (i in 0 until words.length()) {
                val word = words.getJSONObject(i)
                if (text.isNotEmpty() && !word.optBoolean("join")) text.append(' ')
                text.append(word.getString("text"))
            }
        }
    }

    fun finish(): String {
        if (used > 0) {
            val padded = minOf(samples.size, used + 8_000)
            samples.fill(0f, used, padded)
            used = padded
        }
        flush()
        if (handle == 0L) return ""
        push(handle, samples, 0)
        drain()
        return text.toString().trim()
    }

    override fun close() {
        samples.fill(0f)
        if (handle != 0L) end(handle)
        handle = 0L
    }

    companion object {
        /** Below this the detected language is only a guess. */
        private const val SURE = 0.6f

        init { System.loadLibrary("voice_asr") }
    }
}
