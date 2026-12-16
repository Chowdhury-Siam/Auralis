package com.auralis.siam.nativeapp

import android.util.AtomicFile
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException
import java.security.MessageDigest
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale
import java.util.TimeZone
import java.util.UUID
import org.json.JSONArray
import org.json.JSONObject
import app.auralis.core.AuralisSession

internal data class ActivitySample(val milliseconds: Long, val newPlay: Boolean)

/** Uses observed media advancement and monotonic time, independent of the UI. */
internal class PlaybackActivitySampler(private val video: Boolean, private val policy: AuralisSession) {
    private var previous: JSONObject? = null
    private var count = json("milliseconds" to 0, "counted" to false)

    fun resetPosition() { previous = null }

    fun sample(clock: Long, position: Long, duration: Long, speed: Float): ActivitySample? {
        if (!speed.isFinite() || speed <= 0 || position < 0) {
            resetPosition()
            return null
        }
        val frame = json("clock_ms" to clock, "position_ms" to position,
            "duration_ms" to duration.coerceAtLeast(0), "speed" to speed.toDouble())
        val result = policy.query(json("op" to "measure_playback_activity", "video" to video,
            "previous" to previous, "frame" to frame, "count" to count))
        previous = frame
        count = result.getJSONObject("count")
        val amount = result.getLong("milliseconds")
        return if (amount > 0) ActivitySample(amount, result.getBoolean("new_play")) else null
    }
}

internal data class PlaybackActivity(
    val item: NowPlaying,
    val sample: ActivitySample,
    val at: Long,
    val position: Long,
    val duration: Long,
)

/** Writes only the activity fields of the settings file also consumed by Flutter. */
internal class PlaybackActivityStore(root: File) {
    private val file = AtomicFile(File(root, "settings.json"))
    private val utc = TimeZone.getTimeZone("UTC")
    private val stamp = SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", Locale.ROOT).apply { timeZone = utc }
    private val messageId = Regex("-?\\d{1,19}:\\d{1,19}")
    private val originId = Regex("[a-f0-9]{32}")

    @Synchronized
    fun snapshot(): JSONObject = read()

    @Synchronized
    fun record(batch: List<PlaybackActivity>) {
        if (batch.isEmpty()) return
        val settings = read()
        for (entry in batch) {
            if (entry.item.video) watching(settings, entry)
            else listening(settings.child("listening"), entry)
        }
        val bytes = settings.toString().toByteArray(Charsets.UTF_8)
        val output = file.startWrite()
        try {
            output.write(bytes)
            file.finishWrite(output)
        } catch (error: IOException) {
            file.failWrite(output)
            throw error
        }
    }

    private fun read(): JSONObject {
        return try {
            JSONObject(file.readFully().toString(Charsets.UTF_8))
        } catch (error: FileNotFoundException) {
            if (file.baseFile.exists()) throw error
            JSONObject()
        }
    }

    private fun listening(settings: JSONObject, entry: PlaybackActivity) {
        val track = entry.item.track
        val row = settings.child("tracks").child(track.id)
        row.put("title", track.title.take(1000))
        row.put("artist", track.artist.take(1000))
        row.put("source", track.source.take(1000))
        row.put("lastListened", stamp.format(Date(entry.at)))
        counter(row, entry.sample.milliseconds, if (entry.sample.newPlay) 1 else 0, (1L shl 53) - 1)
        val days = settings.child("days")
        daily(entry, TimeZone.getDefault()) { key, time, plays ->
            counter(days.child(key), time, plays, (1L shl 53) - 1)
        }
    }

    private fun watching(root: JSONObject, entry: PlaybackActivity) {
        val settings = root.child("_videoPlayback")
        val track = entry.item.track
        val telegram = messageId.matches(track.id)
        val kind = if (telegram) "telegram" else "local"
        val origins = settings.child("watchingOrigins")
        val counters = root.optJSONObject("videoWatching") ?: watchingCounters(settings)
        root.put("videoWatching", counters)
        settings.put("videoWatching", counters)
        val origin = origins.optString(kind).takeIf {
            originId.matches(it) && counters.optJSONObject(it)?.optString("source") == kind
        } ?: UUID.randomUUID().toString().replace("-", "").also { origins.put(kind, it) }
        val row = counters.child(origin).put("source", kind)
        counter(row, entry.sample.milliseconds, if (entry.sample.newPlay) 1 else 0, 1L shl 42)
        val days = settings.child("watchingDays")
        daily(entry, utc) { key, time, plays ->
            counter(days.child("$key:$origin").put("source", kind), time, plays, 1L shl 42)
        }
        if (entry.sample.newPlay) videoHistory(settings, entry, telegram)
        val uri = entry.item.uri
        val id = when {
            telegram -> "telegram:${track.id}"
            uri.scheme == "content" || uri.scheme == "file" -> "file:${sha256(uri.toString())}"
            else -> return
        }
        val position = entry.position.coerceIn(0, 31_536_000_000L)
        settings.child("positions").put(id, position)
        val watched = entry.duration > 0 && entry.position.toDouble() / entry.duration >= 0.85
        if (watched) {
            if (telegram) addWatched(settings, "watched", track.id, 50_000)
            else addWatched(settings, "watchedFiles", id, 300)
        }
        val portable = root.optJSONObject("videoActivity") ?: return
        val recent = portable.optJSONObject("recent") ?: return
        if (!telegram || portable.optJSONArray("watched") == null) return
        if (entry.sample.newPlay) {
            recent.put(track.id, json("title" to track.title.take(512), "channel" to track.source.take(256),
                "openedAt" to entry.at, "position" to position))
            if (recent.length() == 301) {
                recent.keys().asSequence().minByOrNull { recent.optJSONObject(it)?.optLong("openedAt") ?: 0 }
                    ?.let { recent.remove(it) }
            }
        } else {
            recent.optJSONObject(track.id)?.put("position", position)
        }
        if (watched) addWatched(portable, "watched", track.id, 50_000)
    }

    private fun addWatched(settings: JSONObject, key: String, id: String, limit: Int) {
        val existing = settings.optJSONArray(key) ?: JSONArray()
        if ((0 until existing.length()).any { existing.optString(it) == id }) return
        if (existing.length() == limit) existing.remove(0)
        existing.put(id)
        settings.put(key, existing)
    }

    private fun watchingCounters(settings: JSONObject): JSONObject {
        settings.optJSONObject("videoWatching")?.let { return it }
        val counters = JSONObject()
        val legacy = settings.optJSONObject("watching")
        for (kind in listOf("telegram", "local")) {
            val row = legacy?.optJSONArray(kind)?.takeIf { it.length() == 2 } ?: continue
            val time = row.optLong(0, -1)
            val plays = row.optLong(1, -1)
            if (time !in 0..(1L shl 42) || plays !in 0..(1L shl 42)) continue
            val id = sha256(JSONArray(listOf("legacy-watch", kind, row)).toString()).take(32)
            counters.put(id, json("source" to kind, "milliseconds" to time, "plays" to plays))
        }
        return counters.also { settings.put("videoWatching", it) }
    }

    private fun videoHistory(settings: JSONObject, entry: PlaybackActivity, telegram: Boolean) {
        val track = entry.item.track
        val uri = entry.item.uri
        val source = when {
            telegram -> json("title" to track.title, "message" to track.id, "channel" to track.source)
            uri.scheme == "content" || uri.scheme == "file" -> json("title" to track.title, "uri" to uri.toString())
            else -> return
        }
        val previous = settings.optJSONArray("history").objects().filter {
            val saved = it.optJSONObject("source") ?: return@filter true
            if (telegram) saved.opt("message") != track.id else saved.opt("uri") != uri.toString()
        }
        val history = JSONArray()
        var localCount = if (telegram) 0 else 1
        val keep = previous.asReversed().filter {
            it.optJSONObject("source")?.has("message") == true || ++localCount <= 300
        }
        keep.asReversed().forEach { history.put(it) }
        history.put(json("source" to source, "at" to stamp.format(Date(entry.at))))
        settings.put("history", history)
    }

    private fun daily(entry: PlaybackActivity, zone: TimeZone, add: (String, Long, Int) -> Unit) {
        val formatter = SimpleDateFormat("yyyy-MM-dd", Locale.ROOT).apply { timeZone = zone }
        val midnight = Calendar.getInstance(zone, Locale.ROOT)
        var cursor = entry.at - entry.sample.milliseconds
        while (cursor < entry.at) {
            midnight.timeInMillis = cursor
            midnight.set(Calendar.HOUR_OF_DAY, 0)
            midnight.set(Calendar.MINUTE, 0)
            midnight.set(Calendar.SECOND, 0)
            midnight.set(Calendar.MILLISECOND, 0)
            midnight.add(Calendar.DATE, 1)
            val end = minOf(entry.at, midnight.timeInMillis)
            if (end <= cursor) break
            add(formatter.format(Date(cursor)), end - cursor, 0)
            cursor = end
        }
        if (entry.sample.newPlay) add(formatter.format(Date(entry.at)), 0, 1)
    }

    private fun counter(row: JSONObject, time: Long, plays: Int, limit: Long) {
        row.put("milliseconds", (row.optLong("milliseconds").coerceIn(0, limit) + time).coerceAtMost(limit))
        row.put("plays", (row.optLong("plays").coerceIn(0, limit) + plays).coerceAtMost(limit))
    }

    private fun JSONObject.child(key: String): JSONObject =
        optJSONObject(key) ?: JSONObject().also { put(key, it) }

    private fun sha256(text: String): String = MessageDigest.getInstance("SHA-256")
        .digest(text.toByteArray(Charsets.UTF_8)).joinToString("") { "%02x".format(Locale.ROOT, it.toInt() and 0xff) }
}
