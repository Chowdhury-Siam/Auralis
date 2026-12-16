package com.auralis.siam.nativeapp

import androidx.compose.foundation.border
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
    val cover: @Composable (Modifier) -> Unit = { modifier ->
        Surface(modifier.border(1.dp, MaterialTheme.colorScheme.outlineVariant, RoundedCornerShape(32.dp)),
            shape = RoundedCornerShape(32.dp), color = MaterialTheme.colorScheme.surfaceContainerHigh) {
            Artwork(state.artwork ?: now.track.preview, Modifier.padding(5.dp).aspectRatio(1f), 27)
        }
    }
    val details: @Composable (Modifier) -> Unit = { modifier ->
        Column(modifier, verticalArrangement = Arrangement.spacedBy(12.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Column(Modifier.weight(1f)) {
                    Text(state.metadata?.optString("title") ?: now.track.title,
                        style = MaterialTheme.typography.headlineMedium, fontWeight = FontWeight.Bold,
                        maxLines = 2, overflow = TextOverflow.Ellipsis)
                    val artist = (state.metadata?.opt("artist") as? String) ?: now.track.artist
                    if (artist.isNotBlank()) Text(artist, style = MaterialTheme.typography.titleMedium,
                        color = MaterialTheme.colorScheme.onSurfaceVariant, maxLines = 2, overflow = TextOverflow.Ellipsis)
                }
                IconButton(onClick = { actions = true }, enabled = editable) { Icon(painterResource(R.drawable.native_more), "More options") }
            }
            Column {
                Slider(value = position.coerceIn(0f, duration.coerceAtLeast(1f)), enabled = duration > 0,
                    onValueChange = { dragging = true; position = it },
                    valueRange = 0f..duration.coerceAtLeast(1f),
                    onValueChangeFinished = { player.seekTo(position.toLong()); dragging = false })
                Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceBetween) {
                    Text(musicTime(position), style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    if (buffering) Text("Buffering…", style = MaterialTheme.typography.labelMedium)
                    Text(musicTime(duration), style = MaterialTheme.typography.labelMedium, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
            Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly, verticalAlignment = Alignment.CenterVertically) {
                FilledTonalIconButton(onClick = { model.advance(-1) }, enabled = state.task == null, modifier = Modifier.size(60.dp)) {
                    Icon(painterResource(R.drawable.native_previous), "Previous track", Modifier.size(28.dp))
                }
                Button(onClick = {
                    if (player.isPlaying) player.pause() else {
                        if (player.playbackState == Player.STATE_ENDED) player.seekTo(0)
                        player.play()
                    }
                }, modifier = Modifier.size(84.dp), shape = RoundedCornerShape(if (playing) 28.dp else 42.dp), contentPadding = PaddingValues(0.dp)) {
                    Icon(painterResource(if (playing) R.drawable.native_pause else R.drawable.native_play),
                        if (playing) "Pause" else "Play", Modifier.size(38.dp))
                }
                FilledTonalIconButton(onClick = { model.advance(1) }, enabled = state.task == null, modifier = Modifier.size(60.dp)) {
                    Icon(painterResource(R.drawable.native_next), "Next track", Modifier.size(28.dp))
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
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val wide = maxWidth >= 700.dp
        if (wide) {
            Row(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(24.dp),
                horizontalArrangement = Arrangement.spacedBy(28.dp), verticalAlignment = Alignment.Top) {
                cover(Modifier.weight(1f).widthIn(max = 410.dp))
                details(Modifier.weight(1.1f))
            }
        } else {
            Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(20.dp),
                verticalArrangement = Arrangement.spacedBy(22.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                cover(Modifier.widthIn(max = 380.dp).fillMaxWidth())
                details(Modifier.fillMaxWidth())
            }
        }
    }
    if (actions) TrackActions(now.track, state.playlists, null, { actions = false }, model)
    if (speeds) AlertDialog(onDismissRequest = { speeds = false }, title = { Text("Playback speed") },
        text = { Column { for (rate in listOf(.5f, .75f, 1f, 1.25f, 1.5f, 1.75f, 2f)) {
            FilterChip(speed == rate, { player.playbackParameters = PlaybackParameters(rate, 1f); speeds = false }, label = { Text("×$rate") })
        } } }, confirmButton = { TextButton(onClick = { speeds = false }) { Text("Close") } })
    if (playlist) AlertDialog(onDismissRequest = { playlist = false }, title = { Text("Add to playlist") },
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
        AlertDialog(onDismissRequest = { queue = false }, title = { Text("Playback queue") },
            text = { LazyColumn(Modifier.heightIn(max = 400.dp)) {
                items(result.third, key = { it.first }) { (index, track) ->
                    ListItem(headlineContent = { Text(track.title, maxLines = 2) },
                        leadingContent = { Artwork(track.preview) },
                        supportingContent = { Text(track.artist) },
                        trailingContent = { IconButton(onClick = { queue = false; model.openQueueItem(now.id, index) }) {
                            Icon(painterResource(R.drawable.native_play), "Play")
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
