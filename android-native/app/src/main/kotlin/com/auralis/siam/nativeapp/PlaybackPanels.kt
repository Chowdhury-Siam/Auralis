package com.auralis.siam.nativeapp

import android.Manifest
import android.content.pm.PackageManager
import android.media.audiofx.Visualizer
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.tween
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.FilterChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.repeatOnLifecycle
import app.auralis.core.MediaRepository
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.withContext
import kotlin.math.log10

private fun japaneseLyricCharacter(char: Char): Boolean =
    char in '\u3040'..'\u30ff' || char in '\u3400'..'\u9fff' || char in '\uff66'..'\uff9f'

@Composable
internal fun PlaybackPanels(item: NowPlaying, positionMs: Long, audioSessionId: Int, playing: Boolean, settings: Screen, model: AuralisModel) {
    val media = item.track
    val mediaId = item.id
    val context = LocalContext.current
    val runtime = (context.applicationContext as NativeApplication).runtime
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    var selected by remember(mediaId) { mutableStateOf("") }
    var cues by remember(mediaId) { mutableStateOf<List<Cue>>(emptyList()) }
    var plain by remember(mediaId) { mutableStateOf("") }
    var request by remember(mediaId) { mutableStateOf<android.net.Uri?>(null) }
    var lookup by remember(mediaId) { mutableStateOf(false) }
    var failure by remember(mediaId) { mutableStateOf<String?>(null) }
    var power by remember { mutableStateOf(FloatArray(0)) }
    var waveform by remember { mutableStateOf(ByteArray(0)) }
    var waveformRate by remember { mutableStateOf(0) }
    val direction = when (settings.translationDirection) {
        "japaneseEnglish" -> "ja:en"
        "englishJapanese" -> "en:ja"
        else -> settings.translationDirection
    }
    var target by remember(mediaId, direction) { mutableStateOf(direction.substringAfter(':', "en")) }
    var sourceLanguage by remember(mediaId, direction) { mutableStateOf(direction.substringBefore(':', "ja")) }
    var translator by remember(mediaId, settings.translationFirst) { mutableStateOf(settings.translationFirst) }
    var attemptedLookup by remember(mediaId) { mutableStateOf(false) }
    var translating by remember(mediaId) { mutableStateOf(false) }
    var showDeepL by remember(mediaId) { mutableStateOf(false) }
    var deepLKey by remember(mediaId) { mutableStateOf<Pair<String, Boolean>?>(null) }
    val selectedDirection = "$sourceLanguage:$target"
    var translations by remember(mediaId, plain, selectedDirection) { mutableStateOf<List<String>>(emptyList()) }
    var loaded by remember(mediaId) { mutableStateOf(false) }
    LaunchedEffect(mediaId) {
        try {
            val saved = runtime.savedLyricSource(item, selectedDirection)
            if (saved != null) {
                val source = saved.getString("text")
                cues = withContext(Dispatchers.Default) { parseCues(source, saved.getBoolean("qrc")) }
                plain = source
            }
        } catch (error: app.auralis.core.AuralisError) {
            if (error.code != "stale_generation") failure = "Saved lyrics could not be read."
        } finally { loaded = true }
    }
    LaunchedEffect(mediaId, plain, selectedDirection, loaded) {
        if (!loaded || plain.isBlank()) return@LaunchedEffect
        try {
            val saved = runtime.savedLyricSource(item, selectedDirection)
            if (saved?.getString("text") == plain) {
                val rows = saved.optJSONArray("translation")
                if (rows != null) translations = List(rows.length(), rows::getString)
            }
        } catch (error: app.auralis.core.AuralisError) {
            if (error.code != "stale_generation") failure = "Saved translation could not be read."
        }
    }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        if (uri != null) {
            attemptedLookup = true
            lookup = false
            request = uri
        }
    }
    var requestedEffect by remember { mutableStateOf("Spectrum") }
    val permission = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {
        if (it) selected = requestedEffect
    }
    LaunchedEffect(request) {
        val uri = request ?: return@LaunchedEffect
        try {
            val text = withContext(Dispatchers.IO) {
                checkNotNull(context.contentResolver.openInputStream(uri)).use { input ->
                    val limit = 256 * 1024
                    val bytes = java.io.ByteArrayOutputStream()
                    val buffer = ByteArray(4096)
                    while (bytes.size() <= limit) {
                        val count = input.read(buffer)
                        if (count < 0) break
                        if (count == 0) continue
                        bytes.write(buffer, 0, count)
                    }
                    check(bytes.size() <= limit)
                    bytes.toByteArray().decodeToString(throwOnInvalidSequence = true).removePrefix("\uFEFF")
                }
            }
            val parsed = withContext(Dispatchers.Default) {
                parseCues(text)
            }
            plain = text
            cues = parsed
            runtime.saveLyrics(item, text, isQrcLyrics(text), publish = true)
            failure = null
        } catch (error: Exception) {
            if (error is kotlinx.coroutines.CancellationException) throw error
            failure = "The lyric file could not be loaded or saved."
        } finally {
            request = null
        }
    }
    LaunchedEffect(selected, settings.automaticLyrics, mediaId, loaded) {
        if (loaded && selected == "Lyrics" && settings.automaticLyrics && !attemptedLookup &&
            plain.isBlank() && media.artist.isNotBlank()) lookup = true
    }
    LaunchedEffect(lookup, mediaId) {
        if (!lookup) return@LaunchedEffect
        attemptedLookup = true
        try {
            val online = withContext(Dispatchers.IO) {
                findLyrics(media, settings.lyricsFirst, settings.lyricsFallback)
            }
            val spans = withContext(Dispatchers.Default) {
                if (online == null) emptyList()
                else parseCues(online)
            }
            if (online == null) failure = "No matching lyrics were found."
            else {
                failure = null
                plain = online
                cues = spans
                runtime.saveLyrics(item, online, isQrcLyrics(online))
            }
        } catch (error: Exception) {
            if (error is kotlinx.coroutines.CancellationException) throw error
            failure = "Online lyrics could not be loaded."
        } finally { lookup = false }
    }
    if (showDeepL) {
        var key by remember { mutableStateOf("") }
        var fromSync by remember { mutableStateOf(false) }
        AlertDialog(onDismissRequest = { showDeepL = false }, title = { Text("Translate with DeepL") },
            text = {
                Column {
                    TextButton(onClick = { fromSync = !fromSync; key = "" }) {
                        Text(if (fromSync) "Enter an API key" else "Use synced key")
                    }
                    OutlinedTextField(key, { key = it },
                        label = { Text(if (fromSync) "Sync passphrase" else "DeepL API Free key") },
                        singleLine = true, visualTransformation = PasswordVisualTransformation())
                }
            }, confirmButton = {
                TextButton(onClick = {
                    deepLKey = (if (fromSync) key else key.trim()) to fromSync
                    showDeepL = false
                }, enabled = if (fromSync) key.length in 1..1024 else key.trim().length in 8..256) { Text("Translate") }
            }, dismissButton = { TextButton(onClick = { showDeepL = false }) { Text("Cancel") } })
    }
    LaunchedEffect(deepLKey, selectedDirection, plain) {
        val (credential, fromSync) = deepLKey ?: return@LaunchedEffect
        try {
            translations = runtime.translateDeepL(item, selectedDirection, credential, fromSync)
            failure = if (translations.any(String::isNotBlank)) null else "No aligned translation was available."
        } catch (error: Exception) {
            if (error is kotlinx.coroutines.CancellationException) throw error
            failure = if (fromSync) "Could not use the synced DeepL key. Check the sync passphrase and run Online Sync."
                else "DeepL could not translate the saved lyrics."
        } finally { deepLKey = null }
    }
    LaunchedEffect(translating, target, plain, translator, sourceLanguage) {
        val provider = translator ?: return@LaunchedEffect
        if (!translating) return@LaunchedEffect
        try {
            val saved = runtime.savedLyricSource(item, selectedDirection)?.takeIf { it.getString("text") == plain }
            val lines = if (cues.isEmpty()) plain.removeSuffix("\n").lineSequence().toList() else cues.map(Cue::text)
            val previous = saved?.optJSONArray("translation")
            val result = withContext(Dispatchers.IO) {
                val from = if (provider == LyricTranslator.Google) "auto" else sourceLanguage
                val pending = lines.take(500).mapIndexed { index, line ->
                    if (!previous?.optString(index).isNullOrBlank() ||
                        sourceLanguage == "ja" && target == "en" && line.none(::japaneseLyricCharacter)) "" else line
                }
                if (pending.any(String::isNotBlank)) translateLyrics(pending, target, provider, from)
                else List(pending.size) { "" }
            }
            translations = result.mapIndexed { index, line -> previous?.optString(index).orEmpty().ifEmpty { line } }
            if (translations.none(String::isNotBlank)) failure = "The translation provider returned no aligned lyrics."
            else {
                failure = null
                if (saved != null && result.any(String::isNotBlank))
                    runtime.saveTranslation(item, saved.getString("revision"), selectedDirection, translations)
            }
        } catch (error: Exception) {
            if (error is kotlinx.coroutines.CancellationException) throw error
            failure = "Lyrics could not be translated."
        } finally { translating = false }
    }
    LaunchedEffect(selected, audioSessionId, playing, lifecycle, settings.visualizerFps, settings.visualizerMotion, settings.reducedMotion) {
        if (selected !in listOf("Spectrum", "Visualizer") || audioSessionId <= 0 || !playing ||
            ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) !=
                PackageManager.PERMISSION_GRANTED) return@LaunchedEffect
        lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) {
            withContext(Dispatchers.Default) {
                val effect = try { Visualizer(audioSessionId) }
                catch (_: RuntimeException) { return@withContext }
                try {
                    val range = Visualizer.getCaptureSizeRange()
                    val size = range[1].coerceAtMost(1024).coerceAtLeast(range[0])
                    effect.captureSize = size
                    effect.enabled = true
                    val wave = ByteArray(size)
                    val rate = effect.samplingRate / 1000
                    while (currentCoroutineContext().isActive) {
                        if (effect.getWaveForm(wave) == Visualizer.SUCCESS) {
                            if (selected == "Spectrum") {
                                val output = MediaRepository.spectrum(wave, rate)
                                if (output != null) withContext(Dispatchers.Main.immediate) { power = output }
                            } else {
                                val frame = wave.copyOf()
                                withContext(Dispatchers.Main.immediate) { waveform = frame; waveformRate = rate }
                            }
                        }
                        delay(if (settings.reducedMotion) 66 else 1_000L / settings.visualizerFps)
                    }
                } catch (error: RuntimeException) {
                    if (error is kotlinx.coroutines.CancellationException) throw error
                } finally {
                    effect.release()
                }
            }
        }
    }
    Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        FilterChip(selected = selected == "Lyrics", onClick = { selected = if (selected == "Lyrics") "" else "Lyrics" },
            label = { Text("Lyrics") })
        listOf("Spectrum", "Visualizer").forEach { effect ->
            FilterChip(selected = selected == effect, onClick = {
                if (selected == effect) selected = ""
                else if (ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) ==
                    PackageManager.PERMISSION_GRANTED) selected = effect
                else {
                    requestedEffect = effect
                    permission.launch(Manifest.permission.RECORD_AUDIO)
                }
            }, label = { Text(effect) })
        }
    }
    when (selected) {
        "Lyrics" -> Column {
            TextButton(onClick = { picker.launch(arrayOf("text/*", "application/octet-stream")) }, enabled = loaded && !lookup && !translating) {
                Text("Open lyric file")
            }
            TextButton(onClick = { lookup = true }, enabled = loaded && !lookup && !translating && media.artist.isNotBlank()) {
                Text(if (lookup) "Looking up lyrics…" else "Find lyrics online")
            }
            failure?.let { Text(it, color = MaterialTheme.colorScheme.error) }
            if (plain.isNotBlank()) {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    for (provider in LyricTranslator.entries) {
                        FilterChip(selected = provider == translator, enabled = !translating,
                            onClick = { translator = provider }, label = { Text(provider.label) })
                    }
                }
                if (translator == LyricTranslator.MyMemory) {
                    OutlinedTextField(value = sourceLanguage, onValueChange = { sourceLanguage = it.take(10) },
                        enabled = !translating, label = { Text("Original language code") }, singleLine = true)
                }
                OutlinedTextField(value = target, onValueChange = { target = it.take(10) },
                    enabled = !translating, label = { Text("Translation language code") }, singleLine = true)
                TextButton(onClick = { translating = true },
                    enabled = translator != null && !translating && validLanguage(target) &&
                        (translator == LyricTranslator.Google || validLanguage(sourceLanguage))) {
                    Text(if (translating) "Translating…" else "Translate lyrics")
                }
                TextButton(onClick = { showDeepL = true },
                    enabled = !translating && deepLKey == null && validLanguage(target) && validLanguage(sourceLanguage)) {
                    Text("Translate with DeepL API")
                }
            }
            if (cues.isEmpty() && plain.isNotBlank()) {
                Text(plain.take(16000))
                if (translations.isNotEmpty()) Text(translations.joinToString("\n").take(16000))
            }
            if (cues.isNotEmpty()) {
                val found = cues.binarySearchBy(positionMs, selector = Cue::timestamp)
                val index = (if (found < 0) -found - 2 else found).coerceAtLeast(0)
                for (line in (index - 2).coerceAtLeast(0)..(index + 3).coerceAtMost(cues.lastIndex)) {
                    val cue = cues[line]
                    val active = MaterialTheme.colorScheme.primary
                    val normal = MaterialTheme.colorScheme.onSurfaceVariant
                    val opacity by animateFloatAsState(if (line == index) 1f else .60f,
                        animationSpec = if (settings.reducedMotion) snap() else tween(220), label = "Lyric emphasis")
                    val lineColor by animateColorAsState(if (line == index) MaterialTheme.colorScheme.onSurface else normal,
                        animationSpec = if (settings.reducedMotion) snap() else tween(220), label = "Lyric color")
                    Text(buildAnnotatedString {
                        for (piece in cue.pieces) {
                            val current = line == index && positionMs >= (piece.start ?: cue.timestamp) &&
                                (piece.end == null || positionMs < piece.end)
                            withStyle(SpanStyle(color = if (current) active else lineColor)) { append(piece.text) }
                        }
                    }, modifier = Modifier.fillMaxWidth().padding(vertical = 7.dp).alpha(opacity),
                        style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold)
                    translations.getOrNull(line)?.takeIf(String::isNotBlank)?.let {
                        Text(it, style = MaterialTheme.typography.bodySmall)
                    }
                }
            }
        }
        "Visualizer" -> ProjectMPanel(item.track.id, playing && audioSessionId > 0, waveform,
            waveformRate, settings.visualizerSettings, settings.reducedMotion, model)
        "Spectrum" -> {
            if (!playing || audioSessionId <= 0 || power.isEmpty()) Text("Play audio to see its spectrum.")
            else {
                Canvas(Modifier.fillMaxWidth().height(120.dp)) {
                    val style = settings.spectrum
                    val count = when (style) {
                        "fine" -> 64
                        "wide" -> 16
                        else -> 32
                    }
                    val width = size.width / count
                    val line = style == "line" || style == "wave" || style == "ridge"
                    val radial = style == "radial" || style == "halo" || style == "inward"
                    var previous: Offset? = null
                    for (index in 0 until count) {
                        val start = index * power.size / count
                        val end = (index + 1) * power.size / count
                        var peak = 0f
                        for (bin in start until end) peak = maxOf(peak, power[bin])
                        val level = ((log10(peak.coerceAtLeast(1e-8f)) + 8f) / 8f).coerceIn(0f, 1f)
                        val color = spectrumColor(settings.spectrumPalette, index / count.toFloat())
                        val x = (index + .5f) * width
                        val height = level * size.height
                        when {
                            radial -> {
                                val angle = index * 2 * kotlin.math.PI / count - kotlin.math.PI / 2
                                val radius = size.minDimension * .28f
                                val tip = radius + level * size.minDimension * (if (style == "inward") -.24f else .20f)
                                fun point(distance: Float) = center + Offset(
                                    kotlin.math.cos(angle).toFloat() * distance, kotlin.math.sin(angle).toFloat() * distance)
                                if (style == "halo") {
                                    val next = point(tip)
                                    previous?.let { drawLine(color, it, next, 2.dp.toPx()) }
                                    previous = next
                                } else drawLine(color, point(radius), point(tip), 2.dp.toPx())
                            }
                            line -> {
                                val y = if (style == "wave") size.height / 2 - height * (if (index % 2 == 0) .5f else -.5f)
                                    else size.height - height
                                val next = Offset(x, y)
                                previous?.let { drawLine(color, it, next, 2.dp.toPx()) }
                                previous = next
                                if (style == "ridge") drawLine(color.copy(alpha = .35f), next, Offset(x, size.height))
                            }
                            style == "led" -> {
                                for (segment in 0 until (level * 12).toInt()) {
                                    val step = size.height / 12
                                    drawRect(color, Offset(x - width * .36f, size.height - (segment + 1) * step),
                                        Size(width * .72f, step * .65f))
                                }
                            }
                            else -> {
                                val mirrored = style == "mirror"
                                val top = if (mirrored) (size.height - height) / 2 else size.height - height
                                val origin = Offset(x - width * .36f, top)
                                val bar = Size(width * .72f, height)
                                if (style == "outline") drawRect(color, origin, bar, style = Stroke(1.dp.toPx()))
                                else {
                                    if (style == "glow") drawRect(color.copy(alpha = .3f),
                                        Offset(origin.x - width * .10f, origin.y), Size(width * .92f, height))
                                    drawRect(color, origin, bar)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

private fun spectrumColor(palette: String, fraction: Float): Color = when (palette) {
    "classic" -> Color(0xFF4DD96B)
    "steelblue" -> Color(0xFF76B8EA)
    "aurora" -> Color.hsv(147f + 120f * fraction, .66f, .95f)
    "sunset" -> Color.hsv(330f + 29f * fraction, .68f, .98f)
    "ember" -> Color.hsv(40f * fraction, .83f, .98f)
    "glacier" -> Color.hsv(172f + 41f * fraction, .46f, .99f)
    "orchid" -> Color.hsv(266f + 36f * fraction, .53f, .97f)
    "mint" -> Color.hsv(120f + 47f * fraction, .45f, .94f)
    "neon" -> Color.hsv(150f + 185f * fraction, .92f, 1f)
    "sakura" -> Color(0xFFF99FC1)
    "marine" -> Color.hsv(180f + 63f * fraction, .78f, .9f)
    "sand" -> Color(0xFFF8CB80)
    else -> Color.hsv(350f * fraction, .72f, 1f)
}

internal object AudioSessions {
    val id = kotlinx.coroutines.flow.MutableStateFlow(0)
}
