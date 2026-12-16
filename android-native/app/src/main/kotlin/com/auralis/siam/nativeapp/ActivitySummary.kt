package com.auralis.siam.nativeapp

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Row
import androidx.compose.material3.FilterChip
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import app.auralis.core.MediaRepository
import java.io.IOException
import org.json.JSONArray
import org.json.JSONException
import org.json.JSONObject
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

private data class RecentActivity(val title: String, val detail: String)
private data class ActivityDay(val date: String, val plays: Long = 0, val milliseconds: Long = 0)
private data class ActivityReport(
    val plays: Long,
    val time: Long,
    val history: List<RecentActivity>,
    val artists: List<Pair<String, Long>> = emptyList(),
    val watched: Int? = null,
    val days: List<ActivityDay> = emptyList(),
)

@Composable
internal fun ActivitySummary(telegramReady: Boolean) {
    val runtime = (LocalContext.current.applicationContext as NativeApplication).runtime
    val revision by runtime.activityRevision.collectAsStateWithLifecycle()
    val writeError by runtime.activityError.collectAsStateWithLifecycle()
    var selected by rememberSaveable { mutableStateOf("") }
    var retry by rememberSaveable { mutableStateOf(0) }
    var report by androidx.compose.runtime.remember(selected) { mutableStateOf<ActivityReport?>(null) }
    var imported by androidx.compose.runtime.remember(telegramReady) { mutableStateOf<JSONObject?>(null) }
    var synced by androidx.compose.runtime.remember(selected) { mutableStateOf<JSONObject?>(null) }
    var migrated by androidx.compose.runtime.remember(selected) { mutableStateOf<JSONObject?>(null) }
    var failed by androidx.compose.runtime.remember(selected) { mutableStateOf(false) }
    LaunchedEffect(selected, revision, retry, telegramReady) {
        if (selected.isEmpty()) return@LaunchedEffect
        report = withContext(Dispatchers.IO) {
            try {
                val data = runtime.activity.snapshot()
                if (selected == "Watching") watchingReport(data) else listeningReport(data)
            } catch (_: IOException) {
                null
            } catch (_: JSONException) {
                null
            }
        }
        imported = if (selected == "Watching" && telegramReady) {
            withContext(Dispatchers.IO) { runtime.importedVideoHistory() }
        } else null
        synced = try {
            runtime.syncedActivity()?.optJSONObject(if (selected == "Watching") "watching" else "listening")
        } catch (_: app.auralis.core.AuralisError) { null }
        migrated = try {
            runtime.syncedActivity(imported = true)?.optJSONObject(if (selected == "Watching") "watching" else "listening")
        } catch (_: app.auralis.core.AuralisError) { null }
        failed = report == null
    }
    Text("Playback activity", style = MaterialTheme.typography.titleMedium)
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        for (name in listOf("Listening", "Watching")) {
            FilterChip(selected = name == selected, onClick = { selected = if (selected == name) "" else name },
                label = { Text(name) })
        }
    }
    if (writeError) Text("Playback activity could not be saved.", color = MaterialTheme.colorScheme.error)
    if (selected.isEmpty()) return
    if (failed) {
        Text("Saved activity could not be read.")
        TextButton(onClick = { retry++ }) { Text("Retry") }
    } else if (report == null) {
        Text("Loading activity…")
    }
    report?.let { data ->
        Text("${data.plays} plays · ${data.time / 60000} minutes")
        data.watched?.let { Text("$it marked watched") }
        if (data.artists.isNotEmpty()) {
            Text("Top artists", style = MaterialTheme.typography.titleSmall)
            for ((artist, plays) in data.artists) Text("$artist · $plays plays")
        }
        if (data.days.isNotEmpty()) {
            Text("Recent activity by day", style = MaterialTheme.typography.titleSmall)
            for (day in data.days) {
                Text("${day.date} · ${day.plays} plays · ${day.milliseconds / 60000} minutes")
            }
        }
        Text("Recent history", style = MaterialTheme.typography.titleSmall)
        if (data.history.isEmpty()) Text("No recorded activity.")
        for (item in data.history) {
            ListItem(headlineContent = { Text(item.title) }, supportingContent = { Text(item.detail) })
        }
    }
    for ((title, summary) in listOf("Synced activity" to synced, "Imported Flutter activity" to migrated)) {
        summary ?: continue
        Text(title, style = MaterialTheme.typography.titleSmall)
        Text("${summary.optLong("plays")} plays · ${summary.optLong("milliseconds") / 60000} minutes")
        for (day in summary.optJSONArray("days").objects()) {
            Text("${day.optString("date")} · ${day.optLong("plays")} plays · ${day.optLong("milliseconds") / 60000} minutes")
        }
        for (track in summary.optJSONArray("recent").objects()) {
            ListItem(headlineContent = { Text(track.optString("title")) }, supportingContent = {
                val detail = if (selected == "Watching") {
                    listOf(track.optString("artist"), if (track.optBoolean("watched")) "Watched" else "").filter(String::isNotBlank)
                } else listOf(track.optString("artist"), "${track.optLong("plays")} plays",
                    "${track.optLong("milliseconds") / 60000} min").filter(String::isNotBlank)
                Text(detail.joinToString(" · "))
            })
        }
    }
    if (selected == "Watching" && telegramReady) imported?.let { history ->
        val rows = history.optJSONArray("recent").objects().filter { it.optBoolean("imported") }
        val markers = history.optLong("imported_watched")
        if (rows.isNotEmpty() || markers > 0) {
            Text("Imported Telegram history", style = MaterialTheme.typography.titleSmall)
            Text("$markers imported watched markers")
            for (row in rows) {
                ListItem(headlineContent = { Text(row.optString("title")) },
                    supportingContent = {
                        val detail = row.optString("artist")
                        Text(if (row.optBoolean("watched")) "$detail · Watched" else detail)
                    })
            }
        }
    }
}

private fun listeningReport(data: JSONObject): ActivityReport {
    val listening = data.optJSONObject("listening")
    val days = activityDays(listening?.optJSONObject("days"))
    val entries = listening?.optJSONObject("tracks") ?: return ActivityReport(0, 0, emptyList(), days = days)
    val rows = JSONArray()
    val recent = mutableListOf<Pair<String, RecentActivity>>()
    for (id in entries.keys()) {
        val row = entries.optJSONObject(id) ?: continue
        val artist = row.optString("artist").trim().ifBlank { "Unknown artist" }
        val title = row.optString("title")
        val at = row.opt("lastListened") as? String
        rows.put(json("id" to id, "title" to title.lowercase(), "artist" to artist, "artist_key" to artist.lowercase(),
            "milliseconds" to row.optLong("milliseconds"), "plays" to row.optLong("plays")))
        if (at != null) recent += at to RecentActivity(title, "$artist · ${at.take(10)}")
    }
    val summary = MediaRepository.listeningSummary(rows)
    val artists = summary?.optJSONArray("artists_by_plays")
    return ActivityReport(summary?.optLong("plays") ?: 0, summary?.optLong("milliseconds") ?: 0,
        recent.sortedByDescending { it.first }.take(20).map { it.second },
        if (artists == null) emptyList() else List(minOf(artists.length(), 5)) {
            artists.getJSONArray(it).let { row -> row.getString(0) to row.getLong(1) }
        }, days = days)
}

private fun watchingReport(data: JSONObject): ActivityReport {
    val video = data.optJSONObject("_videoPlayback") ?: return ActivityReport(0, 0, emptyList())
    val counters = data.optJSONObject("videoWatching") ?: video.optJSONObject("videoWatching")
    val legacy = video.optJSONObject("watching")
    var milliseconds = 0L
    var plays = 0L
    if (counters != null) {
        for (key in counters.keys()) {
            val row = counters.optJSONObject(key) ?: continue
            milliseconds += row.optLong("milliseconds")
            plays += row.optLong("plays")
        }
    } else {
        for (source in listOf("telegram", "local")) {
            val row = legacy?.optJSONArray(source) ?: continue
            milliseconds += row.optLong(0)
            plays += row.optLong(1)
        }
    }
    val history = video.optJSONArray("history").objects().mapNotNull { row ->
        val source = row.optJSONObject("source") ?: return@mapNotNull null
        val at = row.optString("at")
        at to RecentActivity(source.optString("title"), at.take(10))
    }.sortedByDescending { it.first }.take(20).map { it.second }
    val watched = data.optJSONObject("videoActivity")?.optJSONArray("watched") ?: video.optJSONArray("watched")
    return ActivityReport(plays, milliseconds, history, watched =
        (watched?.length() ?: 0) + (video.optJSONArray("watchedFiles")?.length() ?: 0),
        days = activityDays(video.optJSONObject("watchingDays")))
}

private fun activityDays(data: JSONObject?): List<ActivityDay> {
    if (data == null) return emptyList()
    val days = java.util.TreeMap<String, ActivityDay>()
    val limit = (1L shl 53) - 1
    val dateKey = Regex("[0-9]{4}-[0-9]{2}-[0-9]{2}")
    for (key in data.keys()) {
        val date = key.substringBefore(':')
        if (!dateKey.matches(date) || (days.size == 7 && date < days.firstKey())) continue
        val row = data.optJSONObject(key) ?: continue
        val day = days[date] ?: ActivityDay(date)
        days[date] = day.copy(
            plays = (day.plays + row.optLong("plays").coerceIn(0, limit)).coerceAtMost(limit),
            milliseconds = (day.milliseconds + row.optLong("milliseconds").coerceIn(0, limit)).coerceAtMost(limit),
        )
        if (days.size > 7) days.pollFirstEntry()
    }
    return days.descendingMap().values.toList()
}
