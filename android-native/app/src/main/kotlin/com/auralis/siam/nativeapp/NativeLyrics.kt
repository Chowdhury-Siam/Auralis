package com.auralis.siam.nativeapp

import android.net.Uri
import android.text.Html
import app.auralis.core.AuralisSession
import app.auralis.core.MediaRepository
import java.io.ByteArrayOutputStream
import java.io.IOException
import java.net.URL
import java.nio.ByteBuffer
import java.nio.ByteOrder
import javax.net.ssl.HttpsURLConnection
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import org.json.JSONArray
import org.json.JSONObject

internal data class LyricPiece(val text: String, val start: Long?, val end: Long?)
internal data class Cue(val timestamp: Long, val pieces: List<LyricPiece>) {
    val text get() = pieces.joinToString("") { it.text }
}

internal fun decodeLyricTiming(text: String, encoded: ByteArray, relative: Boolean): List<Cue> {
    if (encoded.size % Int.SIZE_BYTES != 0) return emptyList()
    val words = ByteBuffer.wrap(encoded).order(ByteOrder.LITTLE_ENDIAN).asIntBuffer()
    val cues = mutableListOf<Cue>()
    while (words.remaining() >= 2) {
        val stamps = words.get()
        val segments = words.get()
        if (stamps <= 0 || segments <= 0 || stamps.toLong() + segments.toLong() * 4 > words.remaining()) return emptyList()
        val times = LongArray(stamps) { Integer.toUnsignedLong(words.get()) }
        val pieces = ArrayList<LyricPiece>(segments)
        repeat(segments) {
            val from = words.get()
            val to = words.get()
            val start = words.get()
            val end = words.get()
            if (from !in 0..text.length || to !in from..text.length) return emptyList()
            if (from != to) pieces += LyricPiece(text.substring(from, to),
                start.takeUnless { it == -1 }?.let(Integer::toUnsignedLong),
                end.takeUnless { it == -1 }?.let(Integer::toUnsignedLong))
        }
        for (time in times) {
            val shift = if (relative) time - times.first() else 0L
            cues += Cue(time, if (shift == 0L) pieces else pieces.map { piece ->
                piece.copy(start = piece.start?.plus(shift), end = piece.end?.plus(shift))
            })
        }
    }
    return if (words.hasRemaining()) emptyList() else cues.sortedBy(Cue::timestamp)
}

internal fun isQrcLyrics(text: String): Boolean =
    text.lineSequence().any { it.trimStart().matches(Regex("""\[\d+,\d+].*""")) }

internal fun parseCues(text: String, qrc: Boolean = isQrcLyrics(text)): List<Cue> {
    MediaRepository.lyricTiming(text, qrc)?.let { timing ->
        val decoded = decodeLyricTiming(text, timing, relative = !qrc)
        if (decoded.isNotEmpty()) return decoded
    }
    val spans = MediaRepository.lrcCues(text) ?: return emptyList()
    return (0 until spans.size step 3).map { index ->
        Cue(spans[index].toLong(), listOf(LyricPiece(text.substring(spans[index + 1], spans[index + 2]), null, null)))
    }.sortedBy(Cue::timestamp)
}

internal enum class LyricSource(val preference: String, val wire: String, val label: String) {
    Lrclib("lrclib", "lrclib", "LRCLIB"),
    LyricsOvh("lyricsOvh", "lyrics_ovh", "lyrics.ovh"),
    JapaneseCatalogs("japaneseCatalogs", "japanese_catalogs", "Japanese catalogues");

    companion object {
        fun fromPreference(value: String): LyricSource? = entries.firstOrNull { it.preference == value }
    }
}

internal enum class LyricTranslator(val preference: String, val wire: String, val label: String) {
    Google("google", "google", "Google Translate"),
    MyMemory("myMemory", "my_memory", "MyMemory"),
}

private val lyricLanguageCode = Regex("[A-Za-z]{2,3}(?:-[A-Za-z]{2,8})*")

internal fun validLanguage(code: String): Boolean =
    code.length <= 10 && lyricLanguageCode.matches(code)

internal suspend fun findLyrics(track: Track, primary: LyricSource, fallback: LyricSource?): String? {
    return AuralisSession(null, null).use { core ->
        val sources = core.query(json("op" to "lyrics_source_order", "first" to primary.wire,
            "fallback" to fallback?.wire)).getJSONArray("sources")
        var lastError: IOException? = null
        for (index in 0 until sources.length()) {
            currentCoroutineContext().ensureActive()
            val source = sources.getString(index)
            val title = track.title.take(1000)
            val artist = track.artist.take(1000)
            val duration = track.duration.coerceAtLeast(0)
            val request = core.query(json("op" to "lyric_lookup", "source" to source, "title" to title,
                "artist" to artist, "duration_ms" to duration))
            val url = request.opt("url") as? String ?: continue
            try {
                val result = JSONObject(get(Uri.parse(url)) ?: continue)
                val lyrics = core.query(json("op" to "lyric_response", "source" to source, "title" to title,
                    "artist" to artist, "duration_ms" to duration, "response" to result)).opt("lyrics") as? String
                if (!lyrics.isNullOrBlank()) return@use lyrics
            } catch (error: IOException) {
                lastError = error
            } catch (error: org.json.JSONException) {
                lastError = IOException("Invalid lyric provider response", error)
            } catch (error: app.auralis.core.AuralisError) {
                lastError = IOException("Invalid lyric provider response", error)
            }
        }
        lastError?.let { throw it }
        null
    }
}

internal suspend fun translateLyrics(
    lines: List<String>, target: String, provider: LyricTranslator, source: String,
): List<String> {
    require(validLanguage(target))
    require(validLanguage(source) || (source == "auto" && provider == LyricTranslator.Google))
    val clean = lines.take(500)
    val output = MutableList(clean.size) { "" }
    val batches = AuralisSession(null, null).use { core ->
        core.query(json("op" to "translation_batches", "provider" to provider.wire,
            "lengths" to JSONArray(clean.map { line ->
                if (provider == LyricTranslator.Google) Uri.encode(line).length else line.toByteArray(Charsets.UTF_8).size
            }))).getJSONArray("batches")
    }
    fun request(group: List<Int>): List<String>? {
        val text = group.joinToString("\n") { clean[it] }
        val builder = Uri.Builder().scheme("https")
        val translated = when (provider) {
            LyricTranslator.Google -> {
                val uri = builder.authority("translate.googleapis.com")
                    .appendPath("translate_a").appendPath("single").appendQueryParameter("client", "gtx")
                    .appendQueryParameter("sl", source).appendQueryParameter("tl", target)
                    .appendQueryParameter("dt", "t").appendQueryParameter("q", text).build()
                val segments = get(uri)?.let { JSONArray(it).optJSONArray(0) } ?: return null
                buildString {
                    for (index in 0 until segments.length()) append(segments.getJSONArray(index).getString(0))
                }
            }
            LyricTranslator.MyMemory -> {
                val uri = builder.authority("api.mymemory.translated.net").appendPath("get")
                    .appendQueryParameter("q", text).appendQueryParameter("langpair", "$source|$target")
                    .appendQueryParameter("mt", "1").build()
                val result = get(uri)?.let(::JSONObject) ?: return null
                if (result.optInt("responseStatus") != 200 || result.optBoolean("quotaFinished")) return null
                val value = result.optJSONObject("responseData")?.opt("translatedText") as? String ?: return null
                // Preserve logical line boundaries while decoding the provider's entities.
                value.lines().joinToString("\n") { Html.fromHtml(it, Html.FROM_HTML_MODE_LEGACY).toString() }
            }
        }
        return translated.trim().lines().takeIf { it.size == group.size && it.none(String::isBlank) }
    }
    for (index in 0 until batches.length()) {
        currentCoroutineContext().ensureActive()
        val batch = batches.getJSONArray(index)
        val ids = List(batch.length()) { batch.getInt(it) }.filter { clean[it].isNotBlank() }
        if (ids.isEmpty()) continue
        val translated = request(ids)
        if (translated != null) ids.zip(translated).forEach { (id, text) -> output[id] = text }
    }
    return output
}

private fun get(uri: Uri): String? {
    val connection = URL(uri.toString()).openConnection() as HttpsURLConnection
    try {
        connection.connectTimeout = 6_000
        connection.readTimeout = 6_000
        connection.instanceFollowRedirects = false
        connection.setRequestProperty("User-Agent", "Auralis Android/${com.auralis.siam.BuildConfig.VERSION_NAME}")
        val code = connection.responseCode
        if (code == 404) return null
        if (code != 200) throw IOException("Lyrics provider returned HTTP $code")
        return connection.inputStream.use { input ->
            val output = ByteArrayOutputStream()
            val bytes = ByteArray(4096)
            while (true) {
                val count = input.read(bytes)
                if (count < 0) break
                check(output.size() + count <= 256 * 1024)
                output.write(bytes, 0, count)
            }
            output.toByteArray().decodeToString(throwOnInvalidSequence = true)
        }
    } finally { connection.disconnect() }
}
