package com.auralis.siam.nativeapp

import androidx.compose.foundation.border
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.animation.Crossfade
import androidx.compose.animation.core.animateFloatAsState
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.unit.sp
import androidx.compose.animation.core.animateDpAsState
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.tween
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.media3.common.C
import androidx.media3.common.Player
import androidx.media3.common.PlaybackParameters
import androidx.media3.session.MediaController
import com.auralis.siam.R
import kotlinx.coroutines.delay

@Composable
internal fun MusicNowPlaying(state: Screen, player: MediaController, model: AuralisModel, now: NowPlaying) {
    var position by remember(now.id) { mutableFloatStateOf(0f) }
    var duration by remember(now.id) { mutableFloatStateOf(0f) }
    var dragging by remember(now.id) { mutableStateOf(false) }
    var playing by remember(now.id) { mutableStateOf(player.isPlaying) }
    var buffering by remember(now.id) { mutableStateOf(false) }
    var speed by remember(player) { mutableFloatStateOf(player.playbackParameters.speed) }
    var actions by remember(now.id) { mutableStateOf(false) }
    var speeds by remember(now.id) { mutableStateOf(false) }
    var queue by remember(now.id) { mutableStateOf(false) }
    var playlist by remember(now.id) { mutableStateOf(false) }
    var nextActions by remember(now.id) { mutableStateOf<Track?>(null) }
    val session by AudioSessions.id.collectAsStateWithLifecycle()
    val editable = now.telegramAccount != null && now.telegramAccount == model.currentTelegramAccount()
    LaunchedEffect(player, now.id) {
        while (true) {
            duration = player.duration.takeUnless { it == C.TIME_UNSET }?.coerceAtLeast(0)?.toFloat() ?: 0f
            if (!dragging) position = player.currentPosition.coerceAtLeast(0).toFloat()
            playing = player.isPlaying
            buffering = player.playbackState == Player.STATE_BUFFERING
            speed = player.playbackParameters.speed
            delay(200)
        }
    }
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val wide = maxWidth >= 700.dp
        val previewAllowed = maxWidth >= 680.dp && maxHeight >= 440.dp
        val next by produceState<Triple<Int, Int, Track>?>(null, now.id, state.shuffled, previewAllowed) {
            value = if (previewAllowed) try { model.nextPreview(now.id) } catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (_: Exception) { null } else null
        }
        val compact = maxHeight < (if (wide) 550 else 520).dp
        val veryShort = wide && maxHeight < 360.dp
        val spacious = maxHeight >= 580.dp
        val transportSize = (if (veryShort) 48 else if (compact) 52 else if (spacious) 64 else 56).dp
        val titleSize = (if (veryShort) 20 else if (compact) 24 else if (spacious) 34 else 28).sp
        val titleLineHeight = titleSize * 1.18f
        val radius by animateDpAsState(if (playing) transportSize * .35f else transportSize / 2,
            if (state.reducedMotion) snap() else tween(200), label = "Play shape")
        val cover: @Composable (Modifier) -> Unit = { modifier ->
            var drag by remember(now.id) { mutableFloatStateOf(0f) }
            var isDragging by remember(now.id) { mutableStateOf(false) }
            val offset by animateFloatAsState(if (state.reducedMotion) 0f else drag,
                animationSpec = if (state.reducedMotion || isDragging) snap() else tween(220, easing = CubicBezierEasing(.33f,1f,.68f,1f)),
                label = "Artwork slide")
            Surface(modifier.pointerInput(now.id, state.task) {
                var tracker = VelocityTracker()
                detectHorizontalDragGestures(
                    onDragStart = { drag = 0f; isDragging = true; tracker = VelocityTracker() },
                    onDragCancel = { isDragging = false; drag = 0f },
                    onDragEnd = {
                        val velocity = tracker.calculateVelocity().x
                        val committed = kotlin.math.abs(drag) >= minOf(80.dp.toPx(), size.width * .18f) ||
                            (kotlin.math.abs(drag) >= 12.dp.toPx() && kotlin.math.abs(velocity) >= 600.dp.toPx())
                        val direction = if (kotlin.math.abs(velocity) >= 600.dp.toPx()) velocity else drag
                        isDragging = false; drag = 0f
                        if (state.task == null && committed) model.advance(if (direction < 0f) 1 else -1)
                    }
                ) { change, delta ->
                    tracker.addPosition(change.uptimeMillis,change.position)
                    change.consume()
                    drag=(drag+delta).coerceIn(-size.width*.35f,size.width*.35f)
                }
            }.graphicsLayer { translationX = offset }.border(1.dp, MaterialTheme.colorScheme.outlineVariant, RoundedCornerShape(32.dp)),
                shape = RoundedCornerShape(32.dp), color = MaterialTheme.colorScheme.surfaceContainerHigh) {
                Crossfade(targetState=state.artwork ?: now.track.preview,
                    animationSpec=if(state.reducedMotion) snap() else tween(240),label="Artwork transition") { preview ->
                    Artwork(preview, Modifier.padding(5.dp).aspectRatio(1f), 27)
                }
            }
        }
        val details: @Composable (Modifier) -> Unit = { modifier ->
            Column(modifier, verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Column(Modifier.weight(1f)) {
                        Text(state.metadata?.optString("title") ?: now.track.title,
                            fontSize = titleSize, lineHeight = titleLineHeight, letterSpacing = (-.7).sp, fontWeight = FontWeight.ExtraBold,
                            maxLines = 2, overflow = TextOverflow.Ellipsis)
                        val artist = (state.metadata?.opt("artist") as? String) ?: now.track.artist
                        if (artist.isNotBlank()) Text(artist, fontSize = (if (compact) 12 else if (spacious) 16 else 14).sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                    IconButton(onClick = { actions = true }, enabled = editable) { Icon(nativeMaterialPainter(R.drawable.native_more), "More options") }
                }
                Column {
                    NativeWaveSeek(if (duration > 0f) position / duration else 0f, duration > 0f,
                        playing, state.reducedMotion, onSeek = { player.seekTo((it * duration).toLong()) },
                        modifier = Modifier.height(44.dp))
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                        Text(musicTime(position), style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        if (buffering) Text("Buffering…", style = MaterialTheme.typography.labelMedium)
                        Text(musicTime(duration), style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(if (compact) 18.dp else 26.dp, Alignment.CenterHorizontally), verticalAlignment = Alignment.CenterVertically) {
                    IconButton(onClick = { model.advance(-1) }, enabled = state.task == null, modifier = Modifier.size(48.dp)) {
                        Icon(nativeMaterialPainter(R.drawable.native_previous), "Previous track", Modifier.size(30.dp), tint = MaterialTheme.colorScheme.primary)
                    }
                    Button(onClick = {
                        if (player.isPlaying) player.pause() else {
                            if (player.playbackState == Player.STATE_ENDED) player.seekTo(0)
                            player.play()
                        }
                    }, modifier = Modifier.size(transportSize), shape = RoundedCornerShape(radius), contentPadding = PaddingValues(0.dp)) {
                        Icon(nativeMaterialPainter(if (playing) R.drawable.native_pause else R.drawable.native_play),
                            if (playing) "Pause" else "Play", Modifier.size(32.dp))
                    }
                    IconButton(onClick = { model.advance(1) }, enabled = state.task == null, modifier = Modifier.size(48.dp)) {
                        Icon(nativeMaterialPainter(R.drawable.native_next), "Next track", Modifier.size(30.dp), tint = MaterialTheme.colorScheme.primary)
                    }
                }
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly) {
                    FilterChip(state.shuffled, model::shuffle, label = { Text("Shuffle") }, enabled = state.task == null)
                    FilterChip(state.repeat != "off", { model.repeat(when (state.repeat) { "off" -> "all"; "all" -> "one"; else -> "off" }) },
                        label = { Text(if (state.repeat == "one") "Repeat 1" else "Repeat") }, enabled = state.task == null)
                    TextButton(onClick = { model.favorite(now.track) }, enabled = editable && state.task == null) { Text("Favorite") }
                }
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    FilledTonalButton(onClick = { queue = true }, modifier = Modifier.weight(1f)) { Text("Queue") }
                    FilledTonalButton(onClick = { playlist = true }, enabled = editable && state.playlists.isNotEmpty(), modifier = Modifier.weight(1f)) { Text("Add to playlist", maxLines = 1) }
                }
                Row {
                    TextButton(onClick = { speeds = true }) { Text("Speed ×$speed") }
                    TextButton(onClick = { player.pause(); model.stopPlayback() }, enabled = state.task == null) { Text("Stop") }
                }
                PlaybackPanels(now, position.toLong(), session, playing, state, model)
            }
        }
        val nextCard: @Composable () -> Unit = {
            next?.let { (index, remaining, track) ->
                Surface(onClick = { model.openQueueItem(now.id, index) }, enabled = state.task == null,
                    modifier = Modifier.fillMaxWidth().height(92.dp), shape = RoundedCornerShape(22.dp),
                    color = MaterialTheme.colorScheme.surfaceContainerLow.copy(alpha = .72f)) {
                    Row(Modifier.padding(horizontal = 16.dp, vertical = 10.dp),
                        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                        Artwork(track.preview, Modifier.size(48.dp), 12)
                        Column(Modifier.weight(1f)) {
                            Text("UP NEXT · $remaining tracks", fontSize = 10.sp, letterSpacing = 1.sp,
                                color = MaterialTheme.colorScheme.primary, fontWeight = FontWeight.SemiBold)
                            Spacer(Modifier.height(4.dp))
                            Text(track.title, fontSize = 14.sp, fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            Text(track.artist, fontSize = 11.sp, color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                        if (editable) IconButton(onClick = { nextActions = track }) { Icon(nativeMaterialPainter(R.drawable.native_more), "Track options") }
                    }
                }
            }
        }
        Column(Modifier.fillMaxSize().padding(if (compact) 16.dp else if(wide) 24.dp else 20.dp),
            verticalArrangement = Arrangement.spacedBy(12.dp)) {
            if (wide) {
                Row(Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()),
                    horizontalArrangement = Arrangement.spacedBy(if (compact) 18.dp else 28.dp), verticalAlignment = Alignment.Top) {
                    cover(Modifier.weight(1f).widthIn(max = 410.dp))
                    details(Modifier.weight(1.1f))
                }
            } else {
                Column(Modifier.weight(1f).fillMaxWidth().verticalScroll(rememberScrollState()),
                    verticalArrangement = Arrangement.spacedBy(if (compact) 12.dp else 22.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                    cover(Modifier.widthIn(max = 380.dp).fillMaxWidth())
                    details(Modifier.fillMaxWidth())
                }
            }
            nextCard()
        }
    }
    nextActions?.let { TrackActions(it, state.playlists, null, { nextActions = null }, model) }
    if (actions) TrackActions(now.track, state.playlists, null, { actions = false }, model)
    if (speeds) NativeDialog(onDismissRequest = { speeds = false }, title = { Text("Playback speed") },
        text = { Column { for (rate in listOf(.5f, .75f, 1f, 1.25f, 1.5f, 1.75f, 2f)) {
            FilterChip(speed == rate, { player.playbackParameters = PlaybackParameters(rate, 1f); speeds = false }, label = { Text("×$rate") })
        } } }, confirmButton = { TextButton(onClick = { speeds = false }) { Text("Close") } })
    if (playlist) NativeDialog(onDismissRequest = { playlist = false }, title = { Text("Add to playlist") },
        text = { LazyColumn(Modifier.heightIn(max = 320.dp)) { items(state.playlists) { name ->
            ListItem(headlineContent = { Text(name) }, trailingContent = {
                TextButton(onClick = { model.playlistItem(now.track, name, true); playlist = false }) { Text("Add") }
            })
        } } }, confirmButton = { TextButton(onClick = { playlist = false }) { Text("Close") } })
    if (queue) {
        var offset by remember(now.id) { mutableStateOf<Int?>(null) }
        val result by produceState(Triple(0, 0, emptyList<Pair<Int, Track>>()), now.id, offset) {
            value = model.videoQueue(now.id, offset)
        }
        NativeDialog(onDismissRequest = { queue = false }, title = { Text("Playback queue") },
            text = { LazyColumn(Modifier.heightIn(max = 400.dp)) {
                items(result.third, key = { it.first }) { (index, track) ->
                    ListItem(headlineContent = { Text(track.title, maxLines = 2) },
                        leadingContent = { Artwork(track.preview) },
                        supportingContent = { Text(track.artist) },
                        trailingContent = { IconButton(onClick = { queue = false; model.openQueueItem(now.id, index) }) {
                            Icon(nativeMaterialPainter(R.drawable.native_play), "Play")
                        } })
                }
                if (result.second == 0) item { Text("No captured queue") }
            } }, confirmButton = {
                Row {
                    TextButton(enabled = result.first > 0, onClick = { offset = (result.first - 20).coerceAtLeast(0) }) { Text("Previous") }
                    TextButton(enabled = result.first + 20 < result.second, onClick = { offset = result.first + 20 }) { Text("Next") }
                    TextButton(onClick = { queue = false }) { Text("Close") }
                }
            })
    }
}

private fun musicTime(ms: Float): String {
    val seconds = ms.coerceAtLeast(0f).toLong() / 1000L
    return if (seconds >= 3600) "%d:%02d:%02d".format(seconds / 3600, seconds / 60 % 60, seconds % 60)
    else "%d:%02d".format(seconds / 60, seconds % 60)
}
