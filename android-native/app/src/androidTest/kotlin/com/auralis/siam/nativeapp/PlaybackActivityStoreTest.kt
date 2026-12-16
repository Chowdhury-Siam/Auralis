package com.auralis.siam.nativeapp

import android.net.Uri
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import java.io.File
import java.nio.file.Files
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class PlaybackActivityStoreTest {
    @Test fun newActivityRetainsFlutterStateAndSurvivesReopen() {
        val cache = InstrumentationRegistry.getInstrumentation().targetContext.cacheDir
        val root = Files.createTempDirectory(cache.toPath(), "activity-test").toFile()
        try {
            val file = File(root, "settings.json")
            file.writeText("""
                {
                    "volume": 43,
                    "_sync": {"cursor": 4},
                    "videoActivity": {"recent": {}, "watched": ["-9:1"]},
                    "videoWatching": {"11111111111111111111111111111111":
                        {"source":"local","milliseconds":2000,"plays":1}}
                }
            """.trimIndent())
            val song = Track("local-song", "Song", "Artist", "On Device", "audio/flac", 0, 4000, 0, null, null)
            val episode = Track("-9:42", "Series - S01E01", "", "Series", "video/mp4", 0, 100_000, 0, null, null)
            val at = 1_800_000_000_000L
            PlaybackActivityStore(root).record(listOf(
                PlaybackActivity(NowPlaying(1, Uri.parse("content://test/song"), song, false),
                    ActivitySample(2000, true), at, 2000, 4000),
                PlaybackActivity(NowPlaying(2, Uri.parse("content://test/video"), episode, true),
                    ActivitySample(1000, true), at, 86_000, 100_000),
            ))
            val saved = PlaybackActivityStore(root).snapshot()
            assertEquals(43, saved.getInt("volume"))
            assertEquals(4, saved.getJSONObject("_sync").getInt("cursor"))
            val track = saved.getJSONObject("listening").getJSONObject("tracks").getJSONObject(song.id)
            assertEquals(2000L, track.getLong("milliseconds"))
            assertEquals(1, track.getInt("plays"))
            val video = saved.getJSONObject("_videoPlayback")
            val history = video.getJSONArray("history").getJSONObject(0).getJSONObject("source")
            assertEquals(episode.id, history.getString("message"))
            val stats = saved.getJSONObject("videoWatching")
            assertEquals(2, stats.length())
            assertEquals(2000L, stats.getJSONObject("11111111111111111111111111111111").getLong("milliseconds"))
            val activity = saved.getJSONObject("videoActivity")
            assertEquals(86_000L, activity.getJSONObject("recent").getJSONObject(episode.id).getLong("position"))
            assertEquals(2, activity.getJSONArray("watched").length())
            assertTrue(activity.getJSONArray("watched").toString().contains(episode.id))
        } finally {
            root.deleteRecursively()
        }
    }
}
