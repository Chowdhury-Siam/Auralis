package com.auralis.siam.nativeapp

import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.ui.input.pointer.pointerInput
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
import androidx.compose.ui.draw.rotate
import androidx.compose.ui.draw.shadow
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.draw.blur
import androidx.compose.ui.unit.IntOffset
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
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(start = 16.dp, end = 16.dp, bottom = 16.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp)) {
        item {
            if (video) {
                val track = featured.firstOrNull()
                Box(Modifier.fillMaxWidth().heightIn(min = 280.dp).clip(RoundedCornerShape(26.dp))
                    .background(Color(0xFF17111E))) {
                    if (track != null) Artwork(track.preview, Modifier.matchParentSize().blur(22.dp), 0)
                    else Image(painterResource(R.drawable.native_video_home), null, Modifier.matchParentSize(),
                        contentScale = ContentScale.Crop)
                    Box(Modifier.matchParentSize().background(Brush.verticalGradient(listOf(Color(0x6617111E), Color(0xEB17111E)))))
                    Column(Modifier.align(Alignment.BottomStart).padding(17.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                        if (track != null) Text("Latest from your channel", color = Color(0xFFEADDFF), style = MaterialTheme.typography.labelLarge)
                        Text(track?.title ?: "Watch something", fontSize = 34.sp, lineHeight = 36.sp,
                            fontWeight = FontWeight.ExtraBold, color = Color.White)
                        Text(track?.source ?: if (account == null) "Connect Telegram to start watching." else "Discover videos in your Telegram channels.",
                            color = Color.White.copy(alpha = .70f))
                        Button(onClick = { if (track != null) play(featured, 0) else if (account == null) openAccount() else openBrowse() },
                            shape = NativeDesign.control, colors = ButtonDefaults.buttonColors(containerColor = Color(0xFFEADDFF), contentColor = Color(0xFF211047))) {
                            Icon(painterResource(if (track != null) R.drawable.native_play else R.drawable.native_browse), null, Modifier.size(20.dp))
                            Spacer(Modifier.width(8.dp))
                            Text(if (track != null) "Play video" else if (account == null) "Connect Telegram" else "Browse videos")
                        }
                    }
                }
            } else {
                Surface(shape = NativeDesign.hero, color = MaterialTheme.colorScheme.surfaceContainerHigh) {
                    BoxWithConstraints(Modifier.fillMaxWidth()) {
                        val availableWidth = maxWidth
                        val wide = availableWidth >= 620.dp
                        val desktop = availableWidth >= 900.dp
                        val intro: @Composable (Modifier) -> Unit = { modifier ->
                            Column(modifier.padding(start = 20.dp, top = 20.dp, end = 20.dp, bottom = 12.dp),
                                verticalArrangement = Arrangement.spacedBy(6.dp)) {
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Column(Modifier.weight(1f)) {
                                        Text("Your Mix", fontSize = if (desktop) 60.sp else if (wide) 64.sp else 49.sp,
                                            lineHeight = if (wide) 65.sp else 50.sp, letterSpacing = (-2).sp, fontWeight = FontWeight.ExtraBold)
                                        Spacer(Modifier.height(6.dp))
                                        Text(if (featured.isNotEmpty()) "A daily mix from your music library."
                                            else if (account == null) "Connect Telegram to bring your music into Auralis."
                                            else "Choose the Telegram channels you want in your music library.",
                                            color = MaterialTheme.colorScheme.onSurfaceVariant)
                                    }
                                    if (!wide && featured.isNotEmpty()) FilledIconButton(onClick = { play(featured.shuffled(), 0) },
                                        modifier = Modifier.size(60.dp)) { Icon(painterResource(R.drawable.native_shuffle), "Shuffle Daily Mix", Modifier.size(26.dp)) }
                                }
                                if (wide && featured.isNotEmpty()) Button(onClick = { play(featured.shuffled(), 0) }, shape = NativeDesign.control) {
                                    Icon(painterResource(R.drawable.native_shuffle), null); Spacer(Modifier.width(8.dp)); Text("Shuffle Daily Mix")
                                }
                                if (featured.isEmpty()) FilledTonalButton(onClick = if (account == null) openAccount else openBrowse,
                                    shape = NativeDesign.control) { Text(if (account == null) "Connect Telegram" else "Choose channels") }
                            }
                        }
                        val collage: @Composable (Modifier) -> Unit = { modifier ->
                            BoxWithConstraints(modifier.height(if (desktop) 210.dp else if (wide) 205.dp else 128.dp)) {
                                val main = if (desktop) 156.dp else if (wide) 142.dp else 102.dp
                                val small = if (desktop) 88.dp else if (wide) 78.dp else 52.dp
                                if (featured.isEmpty()) Icon(painterResource(R.drawable.native_wave), null, Modifier.size(90.dp).align(Alignment.Center),
                                    tint = MaterialTheme.colorScheme.primary.copy(alpha = .32f))
                                val x = listOf(.04f, -.84f, .88f, .72f)
                                val y = listOf(-.12f, .5f, .47f, -.8f)
                                val angles = listOf(-6.875f, -11.46f, 10.89f, 14.90f)
                                for (index in featured.take(4).indices.reversed()) {
                                    val size = if (index == 0) main else small
                                    Artwork(featured[index].preview,
                                        Modifier.align(Alignment.Center).offset(x = (maxWidth - size) * (x[index] / 2), y = (maxHeight - size) * (y[index] / 2))
                                            .size(size).rotate(angles[index]), if (index == 0) 30 else 20)
                                }
                            }
                        }
                        if (wide) Row(verticalAlignment = Alignment.CenterVertically) {
                            intro(Modifier.weight(1f)); collage(Modifier.width(minOf(availableWidth * .48f, if (desktop) 530.dp else 420.dp)))
                        } else Column { intro(Modifier.fillMaxWidth()); collage(Modifier.fillMaxWidth()) }
                    }
                }
            }
            if (error) TextButton(onClick = { retry++ }) { Text("Retry loading Home") }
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
                        if (featured.isNotEmpty()) FilledTonalIconButton(onClick = { play(featured, 0) }) { Icon(painterResource(R.drawable.native_play), "Play Daily Mix") }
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
internal fun NativeMiniPlayer(state: Screen, player: MediaController?, onOpen: () -> Unit, previous: () -> Unit, next: () -> Unit) {
    val now = state.now ?: return
    val open by rememberUpdatedState(onOpen)
    var playing by remember(player) { mutableStateOf(false) }
    var position by remember(now.id, player) { mutableStateOf(0L) }
    var duration by remember(now.id, player) { mutableStateOf(0L) }
    LaunchedEffect(player, now.id) {
        while (player != null) {
            playing = player.isPlaying
            position = player.currentPosition.coerceAtLeast(0)
            duration = player.duration.coerceAtLeast(0)
            delay(250)
        }
    }
    val colors = MaterialTheme.colorScheme
    val titleColor = colors.onPrimaryContainer
    val detail = titleColor.copy(alpha = .80f)
    val skipColor = colors.scrim.copy(alpha = .25f).compositeOver(colors.primaryContainer)
    Box(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 6.dp), contentAlignment = Alignment.Center) {
        Surface(Modifier.widthIn(max = 820.dp).fillMaxWidth(), shape = NativeDesign.dock,
            color = colors.primaryContainer, shadowElevation = 8.dp,
            border = BorderStroke(1.dp, colors.outlineVariant.copy(alpha = .45f))) {
            BoxWithConstraints(Modifier.fillMaxWidth().padding(start = 12.dp, top = 7.dp, end = 12.dp, bottom = 3.dp)) {
                val availableWidth = maxWidth
                val inline = availableWidth >= 552.dp
                val timeline: @Composable (Modifier) -> Unit = { modifier ->
                    Row(modifier, verticalAlignment = Alignment.CenterVertically) {
                        if (inline) Text(dockTime(position), fontSize = 11.sp, color = detail)
                        NativeWaveSeek(if (duration > 0) (position.toFloat() / duration).coerceIn(0f, 1f) else 0f,
                            player != null && duration > 0, playing, state.reducedMotion,
                            onSeek = { player?.seekTo((it * duration).toLong()) },
                            modifier = Modifier.weight(1f).height(if (inline) 44.dp else 22.dp),
                            active = titleColor, inactive = titleColor.copy(alpha = .24f))
                        if (inline) Text(dockTime(duration), fontSize = 11.sp, color = detail)
                    }
                }
                Column {
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Row((if (inline) Modifier.width(minOf(252.dp, availableWidth * .30f)) else Modifier.weight(1f))
                            .clip(RoundedCornerShape(22.dp)).pointerInput(now.id) {
                                var distance = 0f
                                detectVerticalDragGestures(onDragStart = { distance = 0f }, onDragEnd = {
                                    if (distance < -48.dp.toPx()) open()
                                }) { change, delta -> change.consume(); distance += delta }
                            }.clickable(onClick = onOpen),
                            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            Box(Modifier.size(44.dp).clip(CircleShape)) { Artwork(state.artwork ?: now.track.preview, Modifier.fillMaxSize(), 0) }
                            Column(Modifier.weight(1f)) {
                                Text(state.metadata?.optString("title") ?: now.track.title, maxLines = 1, overflow = TextOverflow.Ellipsis,
                                    fontSize = 14.sp, fontWeight = FontWeight.Bold, color = titleColor)
                                Text((state.metadata?.opt("artist") as? String) ?: now.track.artist, maxLines = 1,
                                    overflow = TextOverflow.Ellipsis, fontSize = 12.sp, color = detail)
                            }
                        }
                        if (inline) { Spacer(Modifier.width(16.dp)); timeline(Modifier.weight(1f)) }
                        Spacer(Modifier.width(8.dp))
                        FilledTonalIconButton(onClick = previous, enabled = state.task == null, modifier = Modifier.size(40.dp),
                            colors = IconButtonDefaults.filledTonalIconButtonColors(containerColor = skipColor, contentColor = titleColor)) {
                            Icon(painterResource(R.drawable.native_previous), "Previous track")
                        }
                        Spacer(Modifier.width(3.dp))
                        FilledIconButton(enabled = player != null, modifier = Modifier.size(40.dp),
                            onClick = { if (player?.isPlaying == true) player.pause() else player?.play() }) {
                            Icon(painterResource(if (playing) R.drawable.native_pause else R.drawable.native_play), if (playing) "Pause" else "Play")
                        }
                        Spacer(Modifier.width(3.dp))
                        FilledTonalIconButton(onClick = next, enabled = state.task == null, modifier = Modifier.size(40.dp),
                            colors = IconButtonDefaults.filledTonalIconButtonColors(containerColor = skipColor, contentColor = titleColor)) {
                            Icon(painterResource(R.drawable.native_next), "Next track")
                        }
                    }
                    if (!inline) timeline(Modifier.fillMaxWidth())
                }
            }
        }
    }
}
private fun dockTime(ms: Long): String = "%d:%02d".format(ms / 60000, ms / 1000 % 60)
