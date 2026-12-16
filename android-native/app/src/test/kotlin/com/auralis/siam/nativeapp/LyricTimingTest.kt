package com.auralis.siam.nativeapp

import java.nio.ByteBuffer
import java.nio.ByteOrder
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class LyricTimingTest {
    private fun words(vararg entries: Int): ByteArray =
        ByteBuffer.allocate(entries.size * 4).order(ByteOrder.LITTLE_ENDIAN).apply {
            entries.forEach { putInt(it) }
        }.array()

    @Test
    fun sharedCueShiftsSyllablesAndPreservesUnicode() {
        val cues = decodeLyricTiming("সে🎵", words(2, 2, 1000, 3000, 0, 2, 1000, 1300, 2, 4, 1300, -1), true)
        assertEquals(listOf("সে🎵", "সে🎵"), cues.map(Cue::text))
        assertEquals(LyricPiece("🎵", 3300L, null), cues.last().pieces.last())
        assertTrue(decodeLyricTiming("abc", words(1, 1, 100, 1, 9, 100, -1), true).isEmpty())
    }
}
