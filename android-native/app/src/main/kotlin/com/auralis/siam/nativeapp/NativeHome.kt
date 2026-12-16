package com.auralis.siam.nativeapp

import androidx.compose.foundation.background
import androidx.compose.foundation.Image
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.res.painterResource
import com.auralis.siam.R
import androidx.media3.session.MediaController
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.delay

@Composable
internal fun NativeHome(state: Screen, model: AuralisModel, video: Boolean,
                        openBrowse: () -> Unit, openAccount: () -> Unit,
                        openLibrary: (Source) -> Unit, openPlayer: () -> Unit) {
    val account = model.currentTelegramAccount()
    var expanded by remember(video) { mutableStateOf(false) }
    var error by remember(account, video) { mutableStateOf(false) }
    var retry by remember { mutableStateOf(0) }
    val home by produceState<HomeContent?>(null, account, video, state.authorization,
        state.indexed, state.now?.id, state.notice, retry) {
        value = null
        error = false
        try { value = model.home(video) }
        catch (e: CancellationException) { throw e }
        catch (_: Exception) { error = true }
    }
    val data = home?.takeIf { it.account == account && it.video == video }
    val featured = data?.featured.orEmpty()
    val recent = data?.recent.orEmpty()
    fun play(tracks: List<Track>, index: Int) {
        if (data == null || index !in tracks.indices) return
        model.playHome(data, tracks, index)
        openPlayer()
    }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(horizontal = 16.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp)) {
        item {
            Card(shape = RoundedCornerShape(30.dp),
                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerHigh)) {
                Column(Modifier.fillMaxWidth().padding(20.dp), verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    Text(if (video) "Watch something" else "Your Mix",
                        fontSize = 48.sp, lineHeight = 49.sp, letterSpacing = (-2).sp, fontWeight = FontWeight.ExtraBold)
                    Text(if (video) featured.firstOrNull()?.title ?: "Bring your video library into Auralis."
                        else if (featured.isNotEmpty()) "A daily mix from your music library."
                        else if (account == null) "Connect Telegram to bring your music into Auralis."
                        else "Choose the Telegram channels you want in your music library.",
                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                    Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(7.dp),
                        verticalAlignment = Alignment.CenterVertically) {
                        val collage = if (video) (recent + featured).distinctBy(Track::id) else featured
                        if (collage.isNotEmpty()) {
                            collage.take(4).forEach { track ->
                                Artwork(track.preview, Modifier.weight(1f).aspectRatio(1f), 14)
                            }
                        } else if (video) {
                            Image(painterResource(R.drawable.native_video_home), contentDescription = null,
                                modifier = Modifier.fillMaxWidth().height(148.dp).clip(RoundedCornerShape(18.dp)),
                                contentScale = ContentScale.Crop)
                        }
                    }
                    if (featured.isNotEmpty()) Button(onClick = {
                        val tracks = if (video) featured else featured.shuffled()
                        play(tracks, 0)
                    }) { Text(if (video) "▶  Watch now" else "Shuffle Daily Mix") }
                    else FilledTonalButton(onClick = if (account == null) openAccount else openBrowse) {
                        Text(if (account == null) "Connect Telegram" else "Browse channels")
                    }
                    if (error) TextButton(onClick = { retry++ }) { Text("Retry loading Home") }
                }
            }
        }
        if (state.savedQueue) item {
            HomeShortcut("Resume playback", "Continue your saved queue", "▶") { model.restoreQueue(); openPlayer() }
        }
        item { HomeShortcut("Downloads", "Saved for offline playback", "↓") {
            openLibrary(if (video) Source.SavedVideo else Source.SavedMusic)
        } }
        item { HomeShortcut("On Device", "Media from your device", if (video) "▣" else "♫") {
            openLibrary(if (video) Source.DeviceVideo else Source.DeviceMusic)
        } }
        if (!video) item {
            Card(shape = RoundedCornerShape(24.dp),
                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow)) {
                Column {
                    Row(Modifier.fillMaxWidth().background(MaterialTheme.colorScheme.secondaryContainer).padding(16.dp),
                        verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text("Daily Mix", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.ExtraBold)
                            Text(if (data?.familiar == true) "Familiar artists and fresh picks" else "From your library",
                                style = MaterialTheme.typography.bodySmall)
                        }
                        if (featured.isNotEmpty()) FilledTonalButton(onClick = { play(featured, 0) }) { Text("▶ Play") }
                    }
                    if (featured.isEmpty()) Text("Tracks from your library will appear here.", Modifier.padding(16.dp))
                    else {
                        featured.take(if (expanded) featured.size else 4).forEachIndexed { index, track ->
                            HomeTrack(track) { play(featured, index) }
                        }
                        if (featured.size > 4) TextButton(onClick = { expanded = !expanded },
                            modifier = Modifier.align(Alignment.CenterHorizontally)) {
                            Text(if (expanded) "Show fewer tracks" else "Show full mix (${featured.size})")
                        }
                    }
                }
            }
        }
        if (recent.isNotEmpty()) {
            item { Text(if (video) "Recently opened" else "Recently played", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold) }
            items(recent, key = { it.id }) { track -> HomeTrack(track) { play(recent, recent.indexOf(track)) } }
        }
        if (video && data != null && data.channels.isNotEmpty()) item {
            HomeShortcut("Your channels", "${data.channels.size} channels", "◈", openBrowse)
        }
        item {
            Card(shape = RoundedCornerShape(24.dp)) {
                Column(Modifier.padding(16.dp)) { ActivitySummary(account != null) }
            }
        }
    }
}

@Composable
internal fun NativeChannelBrowse(state: Screen, model: AuralisModel, video: Boolean,
                                onAccount: () -> Unit, onChannel: (Channel) -> Unit) {
    var query by remember(video) { mutableStateOf("") }
    val account = model.currentTelegramAccount()
    val channels by produceState<List<Channel>>(emptyList(), account, video, state.indexed, state.authorization) {
        value = emptyList()
        try { value = model.homeChannels(video) } catch (e: CancellationException) { throw e } catch (_: Exception) { }
    }
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
        item {
            OutlinedTextField(query, { query = it.take(256) }, Modifier.fillMaxWidth(),
                singleLine = true, placeholder = { Text("Search channels") }, shape = RoundedCornerShape(16.dp))
        }
        item { HomeShortcut(if (account == null) "Connect Telegram" else "Manage channels",
            if (account == null) "Sign in to access your library" else "${channels.size} indexed channels", "↗", onAccount) }
        items(channels.filter { it.title.contains(query, ignoreCase = true) }, key = { it.id }) { channel ->
            HomeShortcut(channel.title, if (video) "Video channel" else "Music channel", if (video) "▣" else "♫") { onChannel(channel) }
        }
    }
}

@Composable
internal fun HomeShortcut(title: String, detail: String, symbol: String, action: () -> Unit) {
    Card(onClick = action, shape = RoundedCornerShape(24.dp),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow)) {
        Row(Modifier.fillMaxWidth().padding(16.dp), verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(14.dp)) {
            Box(Modifier.size(46.dp).clip(RoundedCornerShape(16.dp)).background(MaterialTheme.colorScheme.primaryContainer),
                contentAlignment = Alignment.Center) { Text(symbol, fontSize = 24.sp, color = MaterialTheme.colorScheme.onPrimaryContainer) }
            Column(Modifier.weight(1f)) {
                Text(title, fontWeight = FontWeight.Bold, style = MaterialTheme.typography.titleMedium)
                Text(detail, color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodySmall)
            }
            Text("›", fontSize = 26.sp)
        }
    }
}

@Composable
private fun HomeTrack(track: Track, action: () -> Unit) {
    Row(Modifier.fillMaxWidth().clickable(onClick = action).padding(horizontal = 12.dp, vertical = 8.dp),
        verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
        Artwork(track.preview)
        Column(Modifier.weight(1f)) {
            Text(track.title, maxLines = 1, overflow = TextOverflow.Ellipsis, fontWeight = FontWeight.SemiBold)
            Text(track.artist.ifBlank { track.source }, maxLines = 1, overflow = TextOverflow.Ellipsis,
                style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        Text("▶", color = MaterialTheme.colorScheme.primary)
    }
}

@Composable
internal fun NativeMiniPlayer(state: Screen, player: MediaController?, onOpen: () -> Unit, next: () -> Unit) {
    val now = state.now ?: return
    var playing by remember(player) { mutableStateOf(false) }
    var progress by remember(now.id, player) { mutableFloatStateOf(0f) }
    LaunchedEffect(player, now.id) {
        while (player != null) {
            playing = player.isPlaying
            progress = if (player.duration > 0) (player.currentPosition.toFloat() / player.duration).coerceIn(0f, 1f) else 0f
            delay(350)
        }
    }
    Surface(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 4.dp),
        shape = RoundedCornerShape(21.dp), color = MaterialTheme.colorScheme.surfaceContainerHigh) {
        Column {
            Row(Modifier.fillMaxWidth().padding(8.dp), verticalAlignment = Alignment.CenterVertically) {
                Row(Modifier.weight(1f).clickable(onClick = onOpen), verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                    Artwork(state.artwork ?: now.track.preview, Modifier.size(48.dp))
                    Column(Modifier.weight(1f)) {
                        Text(state.metadata?.optString("title") ?: now.track.title, maxLines = 1, overflow = TextOverflow.Ellipsis,
                            fontWeight = FontWeight.SemiBold)
                        Text(now.track.artist, maxLines = 1, overflow = TextOverflow.Ellipsis,
                            color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodySmall)
                    }
                }
                IconButton(enabled = player != null, onClick = { if (player?.isPlaying == true) player.pause() else player?.play() }) {
                    Icon(painterResource(if (playing) R.drawable.native_pause else R.drawable.native_play), if (playing) "Pause" else "Play")
                }
                IconButton(onClick = next, enabled = state.task == null) { Icon(painterResource(R.drawable.native_next), "Next track") }
            }
            LinearProgressIndicator(progress = { progress }, modifier = Modifier.fillMaxWidth().height(2.dp))
        }
    }
}
