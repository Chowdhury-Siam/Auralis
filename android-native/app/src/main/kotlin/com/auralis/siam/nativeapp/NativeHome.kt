package com.auralis.siam.nativeapp

import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.gestures.detectHorizontalDragGestures
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.spring
import androidx.compose.animation.core.tween
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.ui.semantics.CustomAccessibilityAction
import androidx.compose.ui.semantics.customActions
import androidx.compose.ui.semantics.semantics
import kotlinx.coroutines.launch
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.platform.LocalConfiguration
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
                        openLibrary: (Source) -> Unit, openPlayer: () -> Unit, openRoom: () -> Unit) {
    val account = model.currentTelegramAccount().takeIf { state.authorization == "authorizationStateReady" }
    var history by remember { mutableStateOf(false) }
    val count by produceState(0, account, video, state.offlineDownload, state.notice) {
        value = if (account == null) 0 else model.homeDownloadCount(account, video)
    }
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
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(start = 16.dp, end = 16.dp, top = if (video) 8.dp else 28.dp, bottom = 16.dp),
        verticalArrangement = Arrangement.spacedBy(16.dp)) {
        item {
            if (!video) {
                Text("AURALIS", style = MaterialTheme.typography.labelLarge, fontWeight = FontWeight.ExtraBold,
                    color = MaterialTheme.colorScheme.primary, letterSpacing = 2.sp)
                Spacer(Modifier.height(10.dp))
            }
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
                            Icon(nativeMaterialPainter(if (track != null) R.drawable.native_play else R.drawable.native_browse), null, Modifier.size(20.dp))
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
                                verticalArrangement = Arrangement.spacedBy(12.dp)) {
                                Row(verticalAlignment = Alignment.CenterVertically) {
                                    Column(Modifier.weight(1f)) {
                                        Text("Your Mix", fontSize = if (desktop) 60.sp else if (wide) 64.sp else 49.sp,
                                            lineHeight = if (wide) 65.sp else 50.sp, letterSpacing = (-2).sp, fontWeight = FontWeight.ExtraBold)
                                        Spacer(Modifier.height(6.dp))
                                        Text(if (featured.isNotEmpty()) "A daily mix from your music library."
                                            else if (account == null) "Connect Telegram to bring your music into Auralis."
                                            else "Choose the Telegram channels you want in your music library.",
                                            color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyLarge)
                                    }
                                    if (!wide && featured.isNotEmpty()) FilledIconButton(onClick = { play(featured.shuffled(), 0) },
                                        modifier = Modifier.size(60.dp)) { Icon(nativeMaterialPainter(R.drawable.native_shuffle), "Shuffle Daily Mix", Modifier.size(26.dp)) }
                                }
                                if (wide && featured.isNotEmpty()) Button(onClick = { play(featured.shuffled(), 0) }, shape = NativeDesign.control) {
                                    Icon(nativeMaterialPainter(R.drawable.native_shuffle), null); Spacer(Modifier.width(8.dp)); Text("Shuffle Daily Mix")
                                }
                                if (featured.isEmpty()) FilledTonalButton(onClick = if (account == null) openAccount else openBrowse,
                                    shape = NativeDesign.control) {
                                    Icon(nativeMaterialPainter(if (account == null) "send_rounded" else "library_music_rounded", R.drawable.native_library_music), null, Modifier.size(18.dp))
                                    Spacer(Modifier.width(8.dp))
                                    Text(if (account == null) "Connect Telegram" else "Choose channels", fontWeight = FontWeight.Medium)
                                }
                            }
                        }
                        val collage: @Composable (Modifier) -> Unit = { modifier ->
                            BoxWithConstraints(modifier.height(if (desktop) 210.dp else if (wide) 205.dp else 128.dp)) {
                                val main = if (desktop) 156.dp else if (wide) 142.dp else 102.dp
                                val small = if (desktop) 88.dp else if (wide) 78.dp else 52.dp
                                if (featured.isEmpty()) Icon(nativeMaterialPainter(R.drawable.native_wave), null, Modifier.size(90.dp).align(Alignment.Center),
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
        item {
            Column {
                if (state.savedQueue) {
                    HomeActionCard("Resume", "Continue your saved queue", "play_circle_outline_rounded", R.drawable.native_play, true) {
                        model.restoreQueue(); openPlayer()
                    }
                    Spacer(Modifier.height(5.dp))
                }
                if (!video) HomeActionCard("Listen Together", if (state.room != null) "Room active" else "Host or join a room",
                    if (state.room != null) "spatial_audio_rounded" else "groups_rounded", R.drawable.native_pref_room, true, openRoom)
                if (count > 0) HomeActionCard(if (video) "Downloaded videos" else "Downloaded music",
                    "Telegram · Available offline", "download_done_rounded", R.drawable.native_down, false) {
                    openLibrary(if (video) Source.SavedVideo else Source.SavedMusic)
                }
                HomeActionCard("On Device", if (video) "Browse videos in a folder" else "Browse music in a folder",
                    "folder_outlined", R.drawable.native_library_music, false) {
                    openLibrary(if (video) Source.DeviceVideo else Source.DeviceMusic)
                }
            }
        }
        if (!video) item {
            Surface(shape = RoundedCornerShape(24.dp), color = MaterialTheme.colorScheme.surfaceContainerLow,
                border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant.copy(alpha = .55f))) {
                Column {
                    Row(Modifier.fillMaxWidth().background(MaterialTheme.colorScheme.secondaryContainer).padding(16.dp),
                        verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text("Daily Mix", style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.ExtraBold)
                            Text(if (data?.familiar == true) "Familiar artists and fresh picks" else "From your library",
                                style = MaterialTheme.typography.bodyLarge)
                        }
                        if (featured.isNotEmpty()) FilledTonalIconButton(onClick = { play(featured, 0) }) { Icon(nativeMaterialPainter(R.drawable.native_play), "Play Daily Mix") }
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
        item {
            Column {
                HomeSectionHeading(if (video) "Recently opened" else "Recently played") { history = true }
                Spacer(Modifier.height(10.dp))
                if (recent.isEmpty()) Text(if (video) "Your recent videos will appear here." else "Your recent tracks will appear here.",
                    color = MaterialTheme.colorScheme.onSurfaceVariant, style = MaterialTheme.typography.bodyLarge)
            }
        }
        if (recent.isNotEmpty()) item {
            BoxWithConstraints(Modifier.fillMaxWidth()) {
                val columns = if (maxWidth >= 300.dp && LocalConfiguration.current.fontScale <= 1.5f) 2 else 1
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    recent.take(6).withIndex().chunked(columns).forEach { row ->
                        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                            row.forEach { (index, track) ->
                                Box(Modifier.weight(1f)) { HomeRecentPill(track, index) { play(recent, index) } }
                            }
                            if (row.size < columns) Spacer(Modifier.weight(1f))
                        }
                    }
                }
            }
        }
        if (video && data != null && data.channels.isNotEmpty()) item {
            HomeShortcut("Your channels", "${data.channels.size} channels", "◈", openBrowse)
        }
        item {
            HomeActivityCard(video, account != null)

        }
    }
    if (history) NativeDialog(onDismissRequest = { history = false },
        title = { Text(if (video) "Watching history" else "Listening history") },
        text = {
            recent.forEachIndexed { index, track -> HomeTrack(track) { history = false; play(recent, index) } }
            ActivitySummary(account != null, if (video) "Watching" else "Listening", historyOnly = true)
        }, confirmButton = { TextButton(onClick = { history = false }) { Text("Close") } })
}

@Composable
private fun HomeRecentPill(track: Track, index: Int, play: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    val (background, foreground) = when (index % 5) {
        0 -> colors.primaryContainer to colors.onPrimaryContainer
        1 -> colors.tertiaryContainer to colors.onTertiaryContainer
        2 -> colors.tertiary to colors.onTertiary
        3 -> colors.secondaryContainer to colors.onSecondaryContainer
        else -> colors.secondary to colors.onSecondary
    }
    Surface(onClick = play, modifier = Modifier.fillMaxWidth(), shape = RoundedCornerShape(24.dp),
        color = background, contentColor = foreground) {
        Row(Modifier.fillMaxWidth().padding(start = 5.dp, end = 10.dp, top = 5.dp, bottom = 5.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(7.dp)) {
            Artwork(track.preview, Modifier.size(35.dp), 18)
            Column(Modifier.weight(1f)) {
                Text(track.title, fontSize = 12.sp, fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                Text(track.artist, fontSize = 11.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
            }
            Icon(nativeMaterialPainter(R.drawable.native_play), null, Modifier.size(18.dp))
        }
    }
}

@Composable
internal fun HomeSectionHeading(title: String, open: () -> Unit) {
    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Text(title, Modifier.weight(1f), style = MaterialTheme.typography.titleLarge, fontWeight = FontWeight.Bold)
        FilledTonalIconButton(onClick = open) {
            Icon(nativeMaterialPainter("arrow_forward_rounded", R.drawable.native_chevron), "Open $title", Modifier.size(20.dp))
        }
    }
}

@Composable
private fun HomeActionCard(title: String, detail: String, icon: String, fallback: Int, compact: Boolean, action: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    Surface(onClick = action, modifier = Modifier.fillMaxWidth(), shape = RoundedCornerShape(if (compact) 24.dp else 16.dp),
        color = colors.surfaceContainerLow, border = BorderStroke(1.dp, colors.outlineVariant.copy(alpha = .55f))) {
        Row(Modifier.fillMaxWidth().heightIn(min = if (compact) 60.dp else 86.dp)
            .padding(horizontal = if (compact) 12.dp else 28.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(if (compact) 8.dp else 18.dp)) {
            Icon(nativeMaterialPainter(icon, fallback), null, Modifier.size(24.dp), tint = if (compact) colors.primary else colors.onSurfaceVariant)
            Column(Modifier.weight(1f)) {
                Text(title, style = if (compact) MaterialTheme.typography.titleSmall else MaterialTheme.typography.bodyLarge,
                    fontWeight = if (compact) FontWeight.Bold else FontWeight.Normal)
                Text(detail, style = if (compact) MaterialTheme.typography.bodySmall else MaterialTheme.typography.bodyMedium,
                    color = colors.onSurfaceVariant)
            }
        }
    }
}

@Composable
internal fun NativeChannelBrowse(state: Screen, model: AuralisModel, video: Boolean,
                                onAccount: () -> Unit, onChannel: (Channel) -> Unit) {
    var query by remember(video) { mutableStateOf("") }
    var searching by remember(video) { mutableStateOf(false) }
    val ready = state.authorization == "authorizationStateReady"
    val account = model.currentTelegramAccount().takeIf { ready }
    val channels by produceState<List<Channel>>(emptyList(), account, video, state.indexed, state.authorization) {
        value = emptyList()
        if (account != null) try { value = model.homeChannels(video) }
        catch (e: CancellationException) { throw e } catch (_: Exception) { }
    }
    val colors = MaterialTheme.colorScheme
    val accent = if (video) colors.tertiary else colors.primary
    LazyColumn(Modifier.fillMaxSize(), contentPadding = PaddingValues(16.dp),
        verticalArrangement = Arrangement.spacedBy(12.dp)) {
        item {
            Surface(shape = NativeDesign.card, border = BorderStroke(1.dp, colors.outlineVariant.copy(alpha = .8f))) {
                Box(Modifier.fillMaxWidth().heightIn(min = 94.dp).background(Brush.linearGradient(listOf(
                    accent.copy(alpha = .08f).compositeOver(colors.surface),
                    accent.copy(alpha = .21f).compositeOver(colors.surfaceContainerHigh))))) {
                    androidx.compose.foundation.Canvas(Modifier.matchParentSize()) {
                        val center = androidx.compose.ui.geometry.Offset(size.width - 21.dp.toPx(), size.height * .73f)
                        if (!video) {
                            drawCircle(accent.copy(alpha = .11f), 63.dp.toPx(), center)
                            listOf(63,54,48,42,36,22,5).forEach { radius ->
                                drawCircle(accent.copy(alpha = .26f), radius.dp.toPx(), center,
                                    style = androidx.compose.ui.graphics.drawscope.Stroke(1.2.dp.toPx()))
                            }
                        } else {
                            val width = 94.dp.toPx()
                            val height = 178.dp.toPx()
                            val origin = androidx.compose.ui.geometry.Offset(center.x - width / 2, center.y - 66.dp.toPx())
                            val line = accent.copy(alpha = .26f)
                            drawRoundRect(accent.copy(alpha = .11f), origin, androidx.compose.ui.geometry.Size(width, height),
                                androidx.compose.ui.geometry.CornerRadius(9.dp.toPx()))
                            drawRoundRect(line, origin, androidx.compose.ui.geometry.Size(width, height),
                                androidx.compose.ui.geometry.CornerRadius(9.dp.toPx()), style = androidx.compose.ui.graphics.drawscope.Stroke(1.2.dp.toPx()))
                        }
                    }
                    Row(Modifier.fillMaxWidth().align(Alignment.Center).padding(start = 18.dp, end = 14.dp, top = 14.dp, bottom = 14.dp),
                        verticalAlignment = Alignment.CenterVertically) {
                        Column(Modifier.weight(1f)) {
                            Text("Browse channels", style = MaterialTheme.typography.headlineSmall.copy(
                                fontWeight = FontWeight.ExtraBold, letterSpacing = (-.65).sp))
                            Spacer(Modifier.height(5.dp))
                            Text(if (account == null) "${if (video) "Video" else "Music"} on Telegram"
                                else "${channels.size} ${if (video) "video" else "music"} ${if (channels.size == 1) "channel" else "channels"}",
                                style = MaterialTheme.typography.labelLarge, color = colors.onSurfaceVariant)
                        }
                        Spacer(Modifier.width(8.dp))
                        FilledTonalIconButton(onClick = { searching = !searching; if (!searching) query = "" },
                            modifier = Modifier.size(48.dp), colors = IconButtonDefaults.filledTonalIconButtonColors(
                                containerColor = colors.surfaceContainerHighest, contentColor = colors.onSurface)) {
                            Icon(nativeMaterialPainter(if (searching) "close_rounded" else "search_rounded", R.drawable.native_pref_search),
                                if (searching) "Close search" else "Search channels", Modifier.size(23.dp))
                        }
                    }
                }
            }
        }
        if (searching) item {
            OutlinedTextField(query, { query = it.take(256) }, Modifier.fillMaxWidth(),
                singleLine = true, placeholder = { Text("Search channels") }, shape = NativeDesign.control)
        }
        if (!ready) item {
            Surface(Modifier.widthIn(max = 520.dp).fillMaxWidth(), shape = NativeDesign.card,
                color = colors.surfaceContainerLow, border = BorderStroke(1.dp, colors.outlineVariant.copy(alpha = .55f))) {
                Column(Modifier.fillMaxWidth().padding(12.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Box(Modifier.size(36.dp).clip(RoundedCornerShape(12.dp)).background(colors.primaryContainer.copy(alpha = .6f)),
                            contentAlignment = Alignment.Center) {
                            Icon(nativeMaterialPainter("send_rounded", R.drawable.native_chevron), null, Modifier.size(20.dp), tint = colors.primary)
                        }
                        Spacer(Modifier.width(10.dp))
                        Text(if (video) "Connect Telegram for your videos" else "Connect Telegram for your music",
                            style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.Bold)
                    }
                    Spacer(Modifier.height(6.dp))
                    FilledTonalButton(onClick = onAccount, shape = NativeDesign.control) { Text("Connect Telegram") }
                }
            }
        } else {
            item { HomeShortcut("Manage channels", "${channels.size} indexed channels", "↗", onAccount) }
            items(channels.filter { it.title.contains(query, ignoreCase = true) }, key = { it.id }) { channel ->
                HomeShortcut(channel.title, if (video) "Video channel" else "Music channel", if (video) "▣" else "♫") { onChannel(channel) }
            }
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
internal fun HomeTrack(track: Track, action: () -> Unit) {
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
internal fun NativeMiniPlayer(state: Screen, player: MediaController?, onOpen: () -> Unit, previous: () -> Unit, next: () -> Unit, onBounds: ((Rect) -> Unit)? = null, transitionCopy: Boolean = false, dismiss: (() -> Unit)? = null, expandDrag: ((Float?) -> Unit)? = null, travelPx: Float? = null, expandVelocity: ((Float) -> Unit)? = null) {
    val now = state.now ?: return
    val open by rememberUpdatedState(onOpen)
    val dismissCurrent by rememberUpdatedState(dismiss)
    val expandCurrent by rememberUpdatedState(expandDrag)
    val velocityCurrent by rememberUpdatedState(expandVelocity)
    val animation = remember(now.id) { Animatable(0f) }
    val scope = rememberCoroutineScope()
    var dismissing by remember(now.id) { mutableStateOf(false) }
    val enabled = dismiss != null && !transitionCopy && state.task == null
    val screenWidth = LocalConfiguration.current.screenWidthDp.dp
    val density = androidx.compose.ui.platform.LocalDensity.current
    val dismissAction: (Float, Float) -> Unit = { direction, width ->
        if (!dismissing && enabled) {
            dismissing = true
            scope.launch {
                val target = direction * ((with(density) { screenWidth.toPx() } + width) / 2 + with(density) { 12.dp.toPx() })
                try {
                    if (state.reducedMotion) animation.snapTo(target)
                    else animation.animateTo(target, tween(220, easing = CubicBezierEasing(.215f,.61f,.355f,1f)))
                    dismissCurrent?.invoke()
                } finally {
                    animation.snapTo(0f)
                    dismissing = false
                }
            }
        }
    }
    val playerTravel = LocalConfiguration.current.screenHeightDp.dp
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
        Surface(Modifier.widthIn(max = 820.dp).fillMaxWidth()
            .onGloballyPositioned { onBounds?.invoke(it.boundsInRoot()) }
            .then(if(enabled) Modifier.semantics {
                customActions = listOf(CustomAccessibilityAction("Dismiss playback queue") {
                    dismissAction(1f, with(density) { minOf(screenWidth,820.dp).toPx() }); true
                })
            }.pointerInput(now.id, enabled, dismissing) {
                if(dismissing) return@pointerInput
                var distance=0f
                var offset=0f
                var tracker=VelocityTracker()
                detectHorizontalDragGestures(onDragStart={
                    tracker=VelocityTracker();distance=0f;offset=animation.value
                    scope.launch {animation.stop()}
                },onDragCancel={
                    scope.launch {animation.animateTo(0f,spring(dampingRatio=.84f,stiffness=280f))}
                },onDragEnd={
                    val velocity=tracker.calculateVelocity().x
                    val width=size.width.toFloat()
                    val fling=kotlin.math.abs(distance)>=minOf(48.dp.toPx(),width*.14f) && kotlin.math.abs(velocity)>=900.dp.toPx() &&
                        kotlin.math.sign(velocity)==kotlin.math.sign(distance)
                    if(kotlin.math.abs(distance)>=width*.52f || fling) dismissAction(kotlin.math.sign(distance),width)
                    else scope.launch {animation.animateTo(0f,spring(dampingRatio=.84f,stiffness=280f),initialVelocity=velocity.coerceIn(-1800.dp.toPx(),1800.dp.toPx()))}
                }) {change,delta->
                    change.consume();tracker.addPosition(change.uptimeMillis,change.position)
                    distance+=delta;offset=(offset+delta).coerceIn(-size.width*.92f,size.width*.92f)
                    scope.launch {animation.snapTo(offset)}
                }
            } else Modifier)
            .graphicsLayer {translationX=animation.value}, shape = NativeDesign.dock,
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
                            onSeek = { if(!transitionCopy) player?.seekTo((it * duration).toLong()) },
                            modifier = Modifier.weight(1f).height(if (inline) 44.dp else 22.dp),
                            active = titleColor, inactive = titleColor.copy(alpha = .24f))
                        if (inline) Text(dockTime(duration), fontSize = 11.sp, color = detail)
                    }
                }
                Column {
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Row((if (inline) Modifier.width(minOf(252.dp, availableWidth * .30f)) else Modifier.weight(1f))
                            .clip(RoundedCornerShape(22.dp)).pointerInput(now.id, playerTravel, state.reducedMotion, transitionCopy, travelPx) {
                                if (state.reducedMotion || transitionCopy) return@pointerInput
                                var distance = 0f
                                var tracker = VelocityTracker()
                                val travel=(travelPx ?: playerTravel.toPx()).coerceAtLeast(1f)
                                detectVerticalDragGestures(onDragStart = { distance = 0f; tracker = VelocityTracker();expandCurrent?.invoke(0f) },
                                    onDragCancel={velocityCurrent?.invoke(0f);expandCurrent?.invoke(null)},onDragEnd = {
                                    val speed = tracker.calculateVelocity().y
                                    velocityCurrent?.invoke(-speed/travel)
                                    if (if (kotlin.math.abs(speed) > 500.dp.toPx()) speed < 0 else distance < -travel * .18f) open()
                                    expandCurrent?.invoke(null)
                                }) { change, delta ->
                                    change.consume()
                                    tracker.addPosition(change.uptimeMillis, change.position)
                                    distance = (distance + delta).coerceIn(-travel,0f)
                                    expandCurrent?.invoke(-distance/travel)
                                }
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
                            Icon(nativeMaterialPainter(R.drawable.native_previous), "Previous track")
                        }
                        Spacer(Modifier.width(3.dp))
                        FilledIconButton(enabled = player != null, modifier = Modifier.size(40.dp),
                            onClick = { if(!transitionCopy) {if (player?.isPlaying == true) player.pause() else player?.play()} }) {
                            Icon(nativeMaterialPainter(if (playing) R.drawable.native_pause else R.drawable.native_play), if (playing) "Pause" else "Play")
                        }
                        Spacer(Modifier.width(3.dp))
                        FilledTonalIconButton(onClick = next, enabled = state.task == null, modifier = Modifier.size(40.dp),
                            colors = IconButtonDefaults.filledTonalIconButtonColors(containerColor = skipColor, contentColor = titleColor)) {
                            Icon(nativeMaterialPainter(R.drawable.native_next), "Next track")
                        }
                    }
                    if (!inline) timeline(Modifier.fillMaxWidth())
                }
            }
        }
    }
}
private fun dockTime(ms: Long): String = "%d:%02d".format(ms / 60000, ms / 1000 % 60)
