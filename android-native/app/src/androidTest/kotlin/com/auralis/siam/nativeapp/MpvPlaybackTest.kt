package com.auralis.siam.nativeapp

import android.net.Uri
import androidx.media3.datasource.DefaultDataSource
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import java.nio.ByteBuffer
import java.nio.ByteOrder
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
@androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
class MpvPlaybackTest {
    @Test
    fun libMpvDemuxesPrivateSeekableSourceAndReportsPosition() {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val file = File.createTempFile("mpv-stream-", ".wav", context.cacheDir)
        val size = 16_000
        val wave = ByteBuffer.allocate(44 + size).order(ByteOrder.LITTLE_ENDIAN)
        wave.put("RIFF".toByteArray()).putInt(size + 36).put("WAVEfmt ".toByteArray())
            .putInt(16).putShort(1).putShort(1).putInt(8000).putInt(16000).putShort(2).putShort(16)
            .put("data".toByteArray()).putInt(size)
        file.writeBytes(wave.array())
        val stream = MpvSource(Uri.fromFile(file), DefaultDataSource.Factory(context))
        var handle = 0L
        try {
            handle = MpvNative.create(stream, 0)
            assertTrue(handle != 0L)
            assertEquals(0, MpvNative.load(handle, 0))
            val snapshot = LongArray(7)
            fun await(condition: () -> Boolean) {
                repeat(120) {
                    MpvNative.poll(handle, snapshot)
                    if (condition()) return
                    Thread.sleep(50)
                }
                assertTrue("Unexpected libmpv state: ${snapshot.contentToString()}", false)
            }
            await { snapshot[0] == 2L && snapshot[2] == 1000L }
            MpvNative.control(handle, 1, 500.0)
            await { snapshot[1] in 450..550 }
        } finally {
            stream.cancel()
            if (handle != 0L) MpvNative.release(handle)
            file.delete()
        }
    }
}
