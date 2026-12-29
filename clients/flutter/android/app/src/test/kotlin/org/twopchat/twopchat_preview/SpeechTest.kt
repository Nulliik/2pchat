package org.twopchat.twopchat_preview

import org.junit.Assert.assertEquals
import org.junit.Test

class SpeechTest {
    @Test
    fun `sound is brought to 16 kHz without losing a part between the blocks`() {
        val speech = Speech(44_100)
        repeat(441) { speech.add(ShortArray(1000) { 8192 }) } // ten seconds
        speech.end()
        val into = FloatArray(16_000)
        var at = 0
        while (true) {
            val count = speech.read(at, into, 1600) { true }
            if (count == 0) break
            for (i in 0 until count) assertEquals(.25f, into[i], .0001f)
            at += count
        }
        assertEquals(160_000, at)
    }

    @Test
    fun `a reader that is no longer wanted does not wait`() {
        assertEquals(0, Speech(44_100).read(0, FloatArray(10), 1) { false })
    }

    @Test
    fun `cleared sound cannot be read or added to`() {
        val speech = Speech(16_000)
        speech.add(ShortArray(100) { 1 })
        speech.clear()
        speech.add(ShortArray(100) { 1 })
        assertEquals(0, speech.read(0, FloatArray(10), 1) { true })
    }
}
