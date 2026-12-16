package com.auralis.siam.nativeapp

import java.nio.ByteBuffer
import java.nio.ByteOrder
import org.junit.Assert.assertEquals
import org.junit.Test

class TelegramFramesTest {
    @Test
    fun readsJsonAroundBinaryFrames() {
        val buffer = ByteBuffer.allocate(40).order(ByteOrder.LITTLE_ENDIAN)
        buffer.putInt(3).putInt(-1).put("one".encodeToByteArray())
        buffer.putInt(3).putInt(4).put("key".encodeToByteArray()).putInt(123)
        buffer.putInt(3).putInt(-1).put("দ".encodeToByteArray())
        assertEquals(listOf("one", "দ"), TelegramFrames.jsonFrames(buffer.array().copyOf(buffer.position()))
            .map { it.decodeToString() })
    }

    @Test
    fun returnsBinaryMediaAndRequestKeyWithoutBase64() {
        val key = "auralis-media:123".encodeToByteArray()
        val sound = byteArrayOf(0, -128, 117, -1)
        val buffer = ByteBuffer.allocate(8 + key.size + sound.size).order(ByteOrder.LITTLE_ENDIAN)
        buffer.putInt(key.size).putInt(sound.size).put(key).put(sound)
        val frame = TelegramFrames.decode(buffer.array()).single() as TelegramFrames.Frame.Part
        assertEquals("auralis-media:123", frame.key)
        org.junit.Assert.assertArrayEquals(sound, frame.body)
    }

    @Test(expected = IllegalArgumentException::class)
    fun rejectsTruncatedBinaryPayload() {
        val buffer = ByteBuffer.allocate(12).order(ByteOrder.LITTLE_ENDIAN)
        buffer.putInt(1).putInt(10).put(1.toByte())
        TelegramFrames.jsonFrames(buffer.array())
    }
}
