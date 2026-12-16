package com.auralis.siam.nativeapp

import androidx.test.ext.junit.runners.AndroidJUnit4
import app.auralis.core.AuralisSession
import app.auralis.core.MediaRepository
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class StandaloneCoreTest {
    @Test
    fun boxedStateEventsAndUnicodeLyricOffsets() {
        AuralisSession(null, "বাংলা").use { app ->
            val sub = app.subscribe()
            val state = app.query(json("op" to "state"))
            assertEquals("বাংলা", state.getString("account"))
            app.command(state.getLong("generation"), json("op" to "set_volume", "volume" to 55))
            assertTrue(app.poll(sub).getJSONArray("events").length() > 0)
            assertTrue(app.unsubscribe(sub))
        }
        val text = "[00:09.250]বাংলা"
        val span = checkNotNull(MediaRepository.lrcCues(text))
        assertEquals(9250, span[0])
        assertEquals("বাংলা", text.substring(span[1], span[2]))
    }
}
