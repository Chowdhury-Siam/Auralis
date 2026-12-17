package com.auralis.siam.nativeapp

import android.content.ComponentName
import android.content.Intent
import android.graphics.BitmapFactory
import android.os.Bundle
import android.view.KeyEvent
import android.view.SurfaceHolder
import android.view.SurfaceView
import android.view.Window
import android.util.Base64
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.compose.BackHandler
import androidx.activity.compose.LocalActivity
import androidx.activity.enableEdgeToEdge
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.activity.viewModels
import androidx.compose.animation.Crossfade
import androidx.compose.foundation.Image
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.text.BasicTextField
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.Role
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.clickable
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.layout.widthIn
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.Surface
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.sp
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.horizontalScroll
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.lerp
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.calculatePan
import androidx.compose.foundation.gestures.calculateZoom
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.BoxWithConstraints
import androidx.compose.foundation.layout.Spacer
import androidx.compose.material3.FilledTonalIconButton
import androidx.compose.material3.Shapes
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ExperimentalMaterial3ExpressiveApi
import androidx.compose.material3.FilterChip
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialExpressiveTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Slider
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.layout.onGloballyPositioned
import androidx.compose.ui.layout.boundsInRoot
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalConfiguration
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.core.content.ContextCompat
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.compose.LocalLifecycleOwner
import androidx.lifecycle.compose.collectAsStateWithLifecycle
import androidx.lifecycle.repeatOnLifecycle
import androidx.media3.common.C
import androidx.media3.common.Player
import androidx.media3.session.MediaController
import androidx.media3.session.SessionToken
import com.auralis.siam.AndroidUpdateInstaller
import com.auralis.siam.BuildConfig
import com.auralis.siam.R
import java.util.concurrent.Executors
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext

class NativeActivity : ComponentActivity() {
    private val model by viewModels<AuralisModel>()
    private val installWorker = Executors.newSingleThreadExecutor()
    private val installer by lazy { AndroidUpdateInstaller(this, installWorker, standalone = true) }
    private val updates by lazy { NativeUpdates(installer, BuildConfig.VERSION_NAME) }
    private var controller by mutableStateOf<MediaController?>(null)
    private var connection: com.google.common.util.concurrent.ListenableFuture<MediaController>? = null

    private var inPictureInPicture by mutableStateOf(false)
    private var showingVideo = false

    fun openPictureInPicture() {
        if (android.os.Build.VERSION.SDK_INT >= 26 && showingVideo &&
            packageManager.hasSystemFeature(android.content.pm.PackageManager.FEATURE_PICTURE_IN_PICTURE)) {
            runCatching { enterPictureInPictureMode(android.app.PictureInPictureParams.Builder().build()) }
        }
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (model.screen.value.videoPresentation.optBoolean("autoPip") && controller?.isPlaying == true) {
            openPictureInPicture()
        }
    }

    override fun onPictureInPictureModeChanged(inPictureInPictureMode: Boolean, newConfig: android.content.res.Configuration) {
        super.onPictureInPictureModeChanged(inPictureInPictureMode, newConfig)
        inPictureInPicture = inPictureInPictureMode
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContent {
            val visualState by model.screen.collectAsStateWithLifecycle()
            AuralisTheme(visualState.artwork ?: visualState.now?.track?.preview, visualState.reducedMotion) {
                App(model, controller, updates, inPictureInPicture) { showingVideo = it }
            }
        }
        val callback = checkNotNull(window.callback)
        window.callback = object : Window.Callback by callback {
            override fun dispatchKeyEvent(event: KeyEvent): Boolean {
                if (showingVideo && currentFocus?.onCheckIsTextEditor() != true && model.videoKey(event)) return true
                return callback.dispatchKeyEvent(event)
            }
        }
    }

    override fun onStart() {
        super.onStart()
        val future = MediaController.Builder(this, SessionToken(this,
            ComponentName(this, PlaybackService::class.java))).buildAsync()
        connection = future
        future.addListener({
            if (connection === future) {
                try { controller = future.get() }
                catch (_: Exception) { model.message("The playback service could not connect.") }
            }
        }, ContextCompat.getMainExecutor(this))
    }

    @Deprecated("Used by the shared APK installer permission handoff")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (!installer.onActivityResult(requestCode)) super.onActivityResult(requestCode, resultCode, data)
    }

    override fun onDestroy() {
        installer.close()
        installWorker.shutdown()
        super.onDestroy()
    }

    override fun onStop() {
        if (!inPictureInPicture && model.screen.value.now?.video == true &&
            model.screen.value.videoPresentation.opt("background") == false) controller?.pause()
        controller = null
        connection?.let(MediaController::releaseFuture)
        connection = null
        super.onStop()
    }
}

private enum class Destination(val label: String) {
    Home("Home"), Browse("Browse"), Library("Library"), Telegram("Telegram"), Player("Now Playing"), Settings("Settings")
}

@OptIn(ExperimentalMaterial3ExpressiveApi::class)
@Composable
private fun AuralisTheme(artwork: String?, reducedMotion: Boolean, content: @Composable () -> Unit) {
    val colors by produceState(NativePalette.fallback, artwork) {
        value = withContext(Dispatchers.Default) { NativePalette.artwork(artwork) }
    }
    MaterialExpressiveTheme(colorScheme = animatedNativePalette(colors, reducedMotion), typography = nativeFlutterTypography(), shapes = Shapes(
        extraSmall = RoundedCornerShape(12.dp), small = NativeDesign.field,
        medium = NativeDesign.control, large = NativeDesign.card, extraLarge = NativeDesign.dialog),
        content = { androidx.compose.runtime.CompositionLocalProvider(LocalNativeReducedMotion provides reducedMotion, content = content) })
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
private fun App(model: AuralisModel, player: MediaController?, updates: NativeUpdates, pictureInPicture: Boolean,
                showingVideo: (Boolean) -> Unit) {
    val state by model.screen.collectAsStateWithLifecycle()
    val inRoom = state.room != null
    LaunchedEffect(inRoom, player) {
        while (inRoom) {
            model.pollRoom(player)
            delay(1500)
        }
    }
    val context = LocalContext.current
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    LaunchedEffect(lifecycle, state.automaticUpdates) {
        if (!BuildConfig.DEBUG && state.automaticUpdates) {
            lifecycle.repeatOnLifecycle(Lifecycle.State.STARTED) { updates.check(manual = false) }
        }
    }
    var tab by rememberSaveable { mutableStateOf(Destination.Home) }
    var returnTab by rememberSaveable { mutableStateOf(Destination.Home) }
    var telegramOrigin by rememberSaveable { mutableStateOf(Destination.Home) }
    var settingsOrigin by rememberSaveable { mutableStateOf(Destination.Home) }
    var roomDialog by rememberSaveable { mutableStateOf(false) }
    fun openSettings() { if (tab != Destination.Settings) settingsOrigin = tab; tab = Destination.Settings }
    fun openTelegram() { if (tab != Destination.Telegram) telegramOrigin = tab; tab = Destination.Telegram }
    val videoMode = state.selection.source.video
    fun openPlayer() {
        model.showRoomPlayer()
        if (tab != Destination.Player) returnTab = tab
        tab = Destination.Player
    }
    fun switchMode() {
        model.select(Selection(if (videoMode) Source.Music else Source.Video,
            sort = if (videoMode) "title" else "newest"))
        tab = Destination.Home
    }
    var fullscreen by rememberSaveable(state.now?.id) { mutableStateOf(false) }
    val videoVisible = tab == Destination.Player && state.now?.video == true
    androidx.compose.runtime.SideEffect { showingVideo(videoVisible) }
    val immersive = (fullscreen || pictureInPicture) && videoVisible
    BackHandler(enabled = immersive || tab !in listOf(Destination.Home, Destination.Browse, Destination.Library)) {
        if (immersive) fullscreen = false
        else tab = if (tab == Destination.Player) returnTab else if (tab == Destination.Settings) settingsOrigin else if (tab == Destination.Telegram) telegramOrigin else Destination.Home
    }
    val activity = LocalActivity.current
    DisposableEffect(immersive, activity) {
        val window = activity?.window
        val insets = window?.let { androidx.core.view.WindowCompat.getInsetsController(it, it.decorView) }
        if (immersive && !pictureInPicture) {
            insets?.systemBarsBehavior = androidx.core.view.WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
            insets?.hide(androidx.core.view.WindowInsetsCompat.Type.systemBars())
        }
        onDispose {
            if (immersive) insets?.show(androidx.core.view.WindowInsetsCompat.Type.systemBars())
        }
    }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocumentTree()) { uri ->
        if (uri != null) {
            try {
                context.contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
                model.folder(uri)
            } catch (_: SecurityException) {
                model.message("This provider did not grant lasting access to the folder.")
            }
        }
    }
    val notifications = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) {}
    fun playbackPermission() {
        if (android.os.Build.VERSION.SDK_INT >= 33 &&
            ContextCompat.checkSelfPermission(context, android.Manifest.permission.POST_NOTIFICATIONS) !=
            android.content.pm.PackageManager.PERMISSION_GRANTED) {
            notifications.launch(android.Manifest.permission.POST_NOTIFICATIONS)
        }
    }
    val destinations = listOf(Destination.Home, Destination.Browse, Destination.Library)
    val primary = when (tab) {
        Destination.Player -> returnTab
        Destination.Settings -> settingsOrigin
        Destination.Telegram -> if (telegramOrigin == Destination.Settings) settingsOrigin else telegramOrigin
        else -> tab
    }
    val expandedMusic = tab == Destination.Player && state.now?.video == false
    val pageTab = if (expandedMusic) returnTab else tab
    var dockBounds by remember { mutableStateOf<Rect?>(null) }
    var hostBounds by remember { mutableStateOf<Rect?>(null) }
    var dockOpening by remember { mutableStateOf<Float?>(null) }
    var dockOpeningVelocity by remember { mutableStateOf(0f) }
    LaunchedEffect(state.now?.id) {dockOpening=null}
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val desktop = maxWidth >= 900.dp && !immersive
        val narrow = maxWidth < 1180.dp
        val short = maxHeight < 560.dp
        val playerTravel = maxHeight
        Row(Modifier.fillMaxSize()) {
            if (desktop) NativeSidebar(destinations.indexOf(primary), videoMode, narrow, short,
                select = { tab = destinations[it] }, hold = ::switchMode,
                settings = ::openSettings, settingsSelected = tab == Destination.Settings)
            Box(Modifier.weight(1f).fillMaxHeight().onGloballyPositioned { hostBounds = it.boundsInRoot() }) {
    Scaffold(bottomBar = {
        if (!desktop && !immersive && pageTab != Destination.Player) {
            NativeNavigation(state.navigationStyle, state.navigationRadius, state.reducedMotion,
                destinations.indexOf(primary).coerceAtLeast(0), videoMode,
                select = { tab = destinations[it] }, hold = ::switchMode)
        }
    }) { padding ->
        Column(Modifier.fillMaxSize().padding(padding)) {
            if (!immersive) {
            if (pageTab == Destination.Telegram) {
                Row(Modifier.fillMaxWidth().padding(start = 16.dp, end = 16.dp, top = if (short) 8.dp else 28.dp, bottom = if (short) 8.dp else 28.dp),
                    verticalAlignment = Alignment.CenterVertically) {
                    IconButton(onClick = { tab = telegramOrigin }) { Icon(nativeMaterialPainter(R.drawable.native_back), "Back") }
                    Spacer(Modifier.width(12.dp))
                    Column(Modifier.weight(1f)) {
                        if (!short) { Text("YOUR TELEGRAM ACCOUNT", fontSize = 9.sp, letterSpacing = 1.7.sp, color = MaterialTheme.colorScheme.primary); Spacer(Modifier.height(7.dp)) }
                        Text("Connect Telegram", fontSize = if (short) 24.sp else if (narrow) 28.sp else 36.sp, fontWeight = FontWeight.SemiBold,
                            letterSpacing = (-1.4).sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    }
                }
            } else if (pageTab != Destination.Settings && pageTab != Destination.Browse &&
                !(pageTab == Destination.Home && !videoMode) && !(pageTab == Destination.Library && state.selection.source == Source.Music)) Row(Modifier.fillMaxWidth().then(
                if (pageTab == Destination.Player && !videoMode && !state.reducedMotion) Modifier.pointerInput(returnTab, playerTravel) {
                    var distance = 0f
                    var tracker = VelocityTracker()
                    detectVerticalDragGestures(onDragStart = { distance = 0f; tracker = VelocityTracker() }, onDragEnd = {
                        val speed = tracker.calculateVelocity().y
                        if (if (kotlin.math.abs(speed) > 500.dp.toPx()) speed > 0 else distance > playerTravel.toPx() * .18f) tab = returnTab
                    }) { change, delta ->
                        change.consume()
                        tracker.addPosition(change.uptimeMillis, change.position)
                        distance = (distance + delta).coerceAtLeast(0f)
                    }
                } else Modifier
            ).padding(horizontal = if (narrow) 16.dp else 30.dp,
                vertical = if (short) 6.dp else 10.dp), verticalAlignment = Alignment.CenterVertically) {
                val special = pageTab == Destination.Player || pageTab == Destination.Settings || pageTab == Destination.Telegram
                if (special) {
                    FilledTonalIconButton(onClick = { tab = if (pageTab == Destination.Player) returnTab else Destination.Home }) {
                        Icon(nativeMaterialPainter(if (pageTab == Destination.Player) R.drawable.native_down else R.drawable.native_back), "Back")
                    }
                    Spacer(Modifier.width(10.dp))
                }
                Column(Modifier.weight(1f)) {
                    if (pageTab == Destination.Settings && !short) Text("Music", style = MaterialTheme.typography.labelMedium,
                        color = MaterialTheme.colorScheme.primary)
                    if (pageTab == Destination.Home) {
                        Text("AURALIS", style = MaterialTheme.typography.labelLarge, letterSpacing = 2.sp,
                            fontWeight = FontWeight.ExtraBold, color = MaterialTheme.colorScheme.primary)
                    } else Text(if (pageTab == Destination.Player) "Now playing" else if (pageTab == Destination.Telegram) "Connect Telegram" else pageTab.label,
                        fontSize = if (pageTab == Destination.Player || short) 22.sp else 24.sp,
                        letterSpacing = (-.35).sp, fontWeight = FontWeight.Bold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
                if (!desktop && !special) {
                    IconButton(onClick = ::openSettings) {
                        Icon(nativeMaterialPainter(R.drawable.native_settings), "Settings")
                    }
                }
            }
            state.task?.let {
                LinearProgressIndicator(Modifier.fillMaxWidth())
                Row(Modifier.fillMaxWidth().padding(horizontal = 20.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(it, Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                    TextButton(onClick = model::cancel) { Text("Cancel") }
                }
            }
            state.offlineDownload?.let { download ->
                if (!download.failed) LinearProgressIndicator(Modifier.fillMaxWidth())
                Row(Modifier.fillMaxWidth().padding(horizontal = 20.dp), verticalAlignment = Alignment.CenterVertically) {
                    Text(if (download.failed) "Download interrupted · ${download.title}" else "Saving ${download.title}",
                        Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                    if (download.failed) TextButton(onClick = model::retryDownload) { Text("Retry") }
                    TextButton(onClick = model::cancelDownload) { Text("Cancel") }
                }
            }
            state.error?.let {
                ListItem(headlineContent = { Text(it, color = MaterialTheme.colorScheme.error) },
                    trailingContent = { TextButton(onClick = { model.message(null) }) { Text("Dismiss") } })
            }
            state.notice?.let {
                ListItem(headlineContent = { Text(it) },
                    trailingContent = {
                        if (it == "Queue dismissed") TextButton(onClick = model::undoDismissMusicQueue) { Text("Undo") }
                        else TextButton(onClick = model::clearNotice) { Text("Dismiss") }
                    })
            }
            }
            Box(Modifier.weight(1f)) {
                when (pageTab) {
                    Destination.Home -> NativeHome(state, model, videoMode,
                        openBrowse = { tab = Destination.Browse },
                        openAccount = ::openTelegram,
                        openLibrary = { source -> model.select(Selection(source)); tab = Destination.Library },
                        openPlayer = { playbackPermission(); openPlayer() }, openRoom = { roomDialog = true })
                    Destination.Browse -> NativeChannelBrowse(state, model, videoMode,
                        onAccount = ::openTelegram,
                        onChannel = { channel ->
                            model.select(Selection(if (videoMode) Source.Video else Source.Music, channel = channel.id,
                                sort = if (videoMode) "newest" else "title"))
                            tab = Destination.Library
                        })
                    Destination.Library -> Browse(state, model, { picker.launch(null) }, ::openTelegram, ::openSettings, { playbackPermission(); openPlayer() }) { track, index ->
                        playbackPermission()
                        model.play(track, index)
                        openPlayer()
                    }
                    Destination.Telegram -> Account(state, model) { player?.stop(); player?.clearMediaItems() }
                    Destination.Player -> Playback(state, player, model, immersive, pictureInPicture) { fullscreen = !immersive }
                    Destination.Settings -> Settings(state, model, updates, ::switchMode, { tab = settingsOrigin }, ::openTelegram)
                }
            }
            if (roomDialog) NativeDialog(onDismissRequest = { roomDialog = false }, title = { Text("Listen Together") },
                text = { ListenTogetherSettings(state, model, showHeading = false) },
                confirmButton = { TextButton(onClick = { roomDialog = false }) { Text("Close") } })
            val now = state.now
            if (state.room != null && state.hiddenRoomPlayer == now?.id && now != null && pageTab != Destination.Player && state.notice != "Queue dismissed") {
                TextButton(onClick = ::openPlayer) { Text("Show player") }
            }
            if (now != null && pageTab != Destination.Player && !(state.room != null && state.hiddenRoomPlayer == now.id)) {
                NativeMiniPlayer(state, player, onOpen = ::openPlayer, previous = { model.advance(-1) },
                    next = { model.advance(1) }, onBounds = { dockBounds = it },
                    dismiss = if (!now.video && player != null) {
                        { model.dismissMusicQueue(now.id, player.currentPosition, !player.playWhenReady) }
                    } else null,
                    expandVelocity = { dockOpeningVelocity = it },
                    expandDrag = if (!now.video) { { dockOpening = it } } else null,
                    travelPx = dockBounds?.let { dock -> hostBounds?.let { host -> (dock.top-host.top).coerceAtLeast(1f) } })
            }
        }
    }
    if (state.now?.video == false) {
        NativePlayerMorph(expandedMusic, state.reducedMotion, dockBounds, hostBounds, dockOpening, dockOpeningVelocity,
            close = { tab = returnTab },
            preview = { NativeMiniPlayer(state, player, {}, {}, {}, transitionCopy = true) }) { drag ->
            Column(Modifier.fillMaxSize().background(MaterialTheme.colorScheme.surfaceContainerLow)) {
                Row(Modifier.fillMaxWidth().then(drag).padding(horizontal = if (narrow) 16.dp else 30.dp,
                    vertical = if (short) 6.dp else 10.dp), verticalAlignment = Alignment.CenterVertically) {
                    FilledTonalIconButton(onClick = { tab = returnTab }) {
                        Icon(nativeMaterialPainter(R.drawable.native_down), "Close now playing")
                    }
                    Spacer(Modifier.width(10.dp))
                    Text("Now playing", fontSize = 22.sp, letterSpacing = (-.35).sp, fontWeight = FontWeight.Bold)
                }
                Box(Modifier.weight(1f)) { Playback(state, player, model, false, false) {} }
            }
        }
    }
            }
        }
    }
}

@Composable
private fun Browse(state: Screen, model: AuralisModel, chooseFolder: () -> Unit, openAccount: () -> Unit, openSettings: () -> Unit, openPlayer: () -> Unit, play: (Track, Int) -> Unit) {
    val selection = state.selection
    var historyTab by rememberSaveable { mutableStateOf(false) }
    var searchOpen by rememberSaveable { mutableStateOf(false) }
    var musicMenu by rememberSaveable { mutableStateOf(false) }
    val ready = state.authorization == "authorizationStateReady"
    val colors = MaterialTheme.colorScheme
    val music = selection.source == Source.Music
    val historyData by produceState<HomeContent?>(null, historyTab, ready, state.now?.id, state.indexed) {
        value = if (historyTab && ready) try { model.home(false) }
        catch (e: kotlinx.coroutines.CancellationException) { throw e } catch (_: Exception) { null } else null
    }
    var channelPicker by rememberSaveable { mutableStateOf(false) }
    var sortPicker by rememberSaveable { mutableStateOf(false) }
    var editionPicker by rememberSaveable { mutableStateOf(false) }
    var editTrack by androidx.compose.runtime.remember { mutableStateOf<Track?>(null) }
    var removeDownload by androidx.compose.runtime.remember { mutableStateOf<Track?>(null) }
    val coverAccount = model.currentTelegramAccount()
    val coverPlaylist = selection.playlist
    var pickedCover by remember { mutableStateOf<Pair<String, String>?>(null) }
    val pickCover = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
        val target = pickedCover
        pickedCover = null
        if (target != null && uri != null) model.changePlaylistArtwork(target.first, target.second, uri)
    }
    var cover by remember(coverPlaylist, coverAccount) { mutableStateOf<String?>(null) }
    LaunchedEffect(coverPlaylist, coverAccount, state.notice) {
        cover = if (coverPlaylist != null && coverAccount != null) {
            model.playlistArtwork(coverPlaylist, coverAccount)
        } else null
    }
    var newPlaylist by androidx.compose.runtime.remember { mutableStateOf(false) }
    var renamePlaylist by androidx.compose.runtime.remember { mutableStateOf<String?>(null) }
    var removePlaylist by androidx.compose.runtime.remember { mutableStateOf<String?>(null) }
    val list = rememberLazyListState()
    LaunchedEffect(selection, state.offset) { if (list.layoutInfo.totalItemsCount > 0) list.scrollToItem(0) }
    Column(Modifier.fillMaxSize()) {
        if (music) {
            Spacer(Modifier.height(28.dp))
            NativeMusicLibraryHeader(selection, historyTab, state.reducedMotion,
                selectView = { view ->
                    historyTab = view == null
                    if (view != null) model.select(selection.copy(view = view, artist = null, album = null, playlist = null))
                }, openMenu = { musicMenu = true }, openSearch = { historyTab = false; searchOpen = !searchOpen; if (!searchOpen) model.select(selection.copy(search = "")) },
                openSettings = openSettings)
            if (searchOpen || selection.search.isNotEmpty()) {
                OutlinedTextField(selection.search, { model.select(selection.copy(search = it.take(256))) },
                    placeholder = { Text("Search music") }, singleLine = true, shape = NativeDesign.field,
                    modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp))
            }
            val filter = selection.artist ?: selection.album
            if (filter != null) FilterChip(selected = true, onClick = { model.select(selection.copy(artist = null, album = null)) },
                label = { Text(filter) }, modifier = Modifier.padding(start = 16.dp))
        } else Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 4.dp)
            .clip(NativeDesign.card).background(Brush.linearGradient(listOf(
                lerp(MaterialTheme.colorScheme.surfaceContainer, MaterialTheme.colorScheme.primaryContainer, .55f),
                MaterialTheme.colorScheme.surfaceContainerLow)))
            .border(1.dp, MaterialTheme.colorScheme.outlineVariant, NativeDesign.card).padding(start = 8.dp, top = 6.dp, end = 8.dp, bottom = 5.dp)) {
        val sources = Source.entries.filter { it.video == selection.source.video }
        Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(18.dp))
            .background(MaterialTheme.colorScheme.surfaceContainerLowest.copy(alpha = .36f))) {
            sources.forEach { source ->
                val selected = selection.source == source
                Box(Modifier.weight(1f).height(44.dp).padding(3.dp).clip(RoundedCornerShape(16.dp))
                    .background(if (selected) MaterialTheme.colorScheme.primaryContainer else Color.Transparent)
                    .clickable { model.select(Selection(source, sort = if (source.video && source.telegram) "newest" else "title")) },
                    contentAlignment = Alignment.Center) {
                    Text(if (source.telegram) "Telegram" else if (source.saved) "Downloads" else "On Device",
                        style = MaterialTheme.typography.labelLarge, fontWeight = if (selected) FontWeight.Bold else FontWeight.Medium,
                        color = if (selected) MaterialTheme.colorScheme.onPrimaryContainer else MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
        }
        if (!selection.singleSeries && selection.collection == null) {
            OutlinedTextField(value = selection.search, onValueChange = { model.select(selection.copy(search = it.take(256))) },
                label = { Text("Search ${selection.source.label.lowercase()}") }, singleLine = true, shape = NativeDesign.field,
                modifier = Modifier.fillMaxWidth().padding(horizontal = 4.dp))
        }
        if (selection.source.telegram) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp),
                horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
                FilterChip(selected = channelPicker, onClick = { channelPicker = true },
                    label = { Text(state.indexed.firstOrNull { it.id == selection.channel }?.title ?: "Channels",
                        maxLines = 1, overflow = TextOverflow.Ellipsis) }, modifier = Modifier.weight(1f))
                FilterChip(selected = sortPicker, onClick = { sortPicker = true }, label = { Text("Sort") })
            }
        }
        if (selection.source.saved) {
            FilterChip(selected = sortPicker, onClick = { sortPicker = true },
                label = { Text("Saved order · ${selection.sort.replaceFirstChar(Char::uppercase)}") })
        }
        }
        Spacer(Modifier.height(if (music) 8.dp else 4.dp))
        Column(Modifier.weight(1f).fillMaxWidth().then(if (music)
            Modifier.padding(horizontal = 16.dp).clip(RoundedCornerShape(topStart = 26.dp, topEnd = 26.dp))
                .background(colors.surfaceContainerLowest).padding(horizontal = 8.dp, vertical = 4.dp) else Modifier)) {
        if (music && historyTab) {
            Column(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(8.dp)) {
                historyData?.let { data ->
                    data.recent.forEachIndexed { index, track -> HomeTrack(track) { model.playHome(data, data.recent, index); openPlayer() } }
                }
                ActivitySummary(ready, "Listening", historyOnly = true)
            }
        } else if (music && !ready) {
            Surface(Modifier.fillMaxWidth().padding(top = 12.dp), shape = NativeDesign.card, color = colors.surfaceContainerLow,
                border = BorderStroke(1.dp, colors.outlineVariant.copy(alpha = .55f))) {
                Column(Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
                    Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                        Box(Modifier.size(36.dp).clip(RoundedCornerShape(12.dp)).background(colors.primaryContainer.copy(alpha = .55f)), contentAlignment = Alignment.Center) {
                            Icon(nativeMaterialPainter("send_rounded", R.drawable.native_chevron), null, Modifier.size(20.dp), tint = colors.primary)
                        }
                        Text("Connect Telegram for your music", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.Bold)
                    }
                    androidx.compose.material3.FilledTonalButton(onClick = openAccount, shape = NativeDesign.control) {
                        Icon(nativeMaterialPainter("send_rounded", R.drawable.native_chevron), null, Modifier.size(18.dp))
                        Spacer(Modifier.width(8.dp)); Text("Connect Telegram")
                    }
                    Text("Sign in and choose channels to fill your Library.", color = colors.onSurfaceVariant, style = MaterialTheme.typography.bodyLarge)
                }
            }
        } else {
        if (selection.view == MusicView.Playlists) {
            if (selection.playlist != null) {
                TextButton(onClick = { model.select(selection.copy(playlist = null)) }) {
                    Text("‹  ${selection.playlist}")
                }
                if (coverAccount != null && coverPlaylist != null) {
                    if (cover != null) Artwork(cover)
                    Row {
                        TextButton(onClick = {
                            pickedCover = coverPlaylist to coverAccount
                            pickCover.launch(arrayOf("image/png", "image/jpeg"))
                        }, enabled = state.task == null) { Text("Set cover") }
                        if (cover != null) TextButton(onClick = {
                            model.changePlaylistArtwork(coverPlaylist, coverAccount, null)
                        }, enabled = state.task == null) { Text("Remove cover") }
                    }
                }

            } else {
                Button(onClick = { newPlaylist = true }, enabled = state.task == null,
                    modifier = Modifier.padding(start = 16.dp)) { Text("Create playlist") }
            }
        }
        if (selection.source == Source.Video) {
            Row(Modifier.padding(horizontal = 16.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                FilterChip(selected = selection.singleSeries, onClick = {
                    model.select(selection.copy(singleSeries = !selection.singleSeries, edition = null,
                        mixed = false, collection = null, search = "", providerProjection = null))
                }, label = { Text("Single Series") })
                FilterChip(selected = selection.mixed, onClick = {
                    model.select(selection.copy(mixed = !selection.mixed, collection = null,
                        singleSeries = false, edition = null, search = "", providerProjection = null))
                }, label = { Text("Mixed Media") })
                val series = state.page.series
                if (series != null && series.editions.isNotEmpty()) {
                    FilterChip(selected = selection.edition != null, onClick = { editionPicker = true },
                        label = { Text(selection.edition?.let { series.editions.getOrNull(it) } ?: "All editions",
                            maxLines = 1, overflow = TextOverflow.Ellipsis) })
                }
            }
        }
        if (selection.mixed && selection.channel != null) {
            TextButton(onClick = model::refreshCollectionMatches, enabled = state.task == null,
                modifier = Modifier.padding(horizontal = 12.dp)) { Text("Refresh collection matches") }
        }
        selection.collection?.let { group ->
            TextButton(onClick = { model.select(selection.copy(collection = null)) }) { Text("‹  ${group.title}") }
        }
        if (selection.source in setOf(Source.DeviceMusic, Source.DeviceVideo)) {
            TextButton(onClick = chooseFolder, enabled = state.task == null,
                modifier = Modifier.padding(horizontal = 12.dp)) {
                Text(if (state.folder == null) "Choose folder" else "Change folder")
            }
        }
        if (selection.view == MusicView.Playlists && selection.playlist == null) {
            LazyColumn(state = list, modifier = Modifier.weight(1f)) {
                items(state.playlists, key = { it }) { name ->
                    ListItem(headlineContent = { Text(name) }, trailingContent = {
                        Row {
                            TextButton(onClick = { renamePlaylist = name }, enabled = state.task == null) { Text("Rename") }
                            TextButton(onClick = { removePlaylist = name }, enabled = state.task == null) { Text("Delete") }
                            TextButton(onClick = { model.select(selection.copy(playlist = name)) }) { Text("Open") }
                        }
                    })
                }
            }
        } else if (state.page.collections.isNotEmpty()) {
            LazyVerticalGrid(columns = GridCells.Adaptive(144.dp), modifier = Modifier.weight(1f),
                contentPadding = PaddingValues(12.dp), horizontalArrangement = Arrangement.spacedBy(10.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp)) {
                items(state.page.collections, key = VideoGroup::id) { collection ->
                    LibraryCollectionCard(collection.title, "${collection.count} items", R.drawable.native_library_video) {
                        model.select(selection.copy(collection = collection, search = ""))
                    }
                }
            }
        } else if (state.page.groups.isNotEmpty()) {
            LazyVerticalGrid(columns = GridCells.Adaptive(144.dp), modifier = Modifier.weight(1f),
                contentPadding = PaddingValues(12.dp), horizontalArrangement = Arrangement.spacedBy(10.dp),
                verticalArrangement = Arrangement.spacedBy(10.dp)) {
                items(state.page.groups, key = MusicGroup::name) { group ->
                    LibraryCollectionCard(group.name, "${group.count} songs", R.drawable.native_library_music) {
                        model.select(selection.copy(view = MusicView.Songs, search = "",
                            artist = group.name.takeIf { selection.view == MusicView.Artists },
                            album = group.name.takeIf { selection.view == MusicView.Albums }))
                    }
                }
            }
        } else if (state.page.tracks.isEmpty()) {
            Box(Modifier.weight(1f).fillMaxWidth().padding(24.dp), contentAlignment = Alignment.Center) {
                Text(when {
                    selection.search.isNotBlank() -> "No matching items"
                    selection.singleSeries -> "A Single Series projection is unavailable for this channel."
                    selection.mixed && !state.page.mixed -> "Mixed Media could not group this channel. Open the flat Video view."
                    selection.view == MusicView.Favorites -> "No indexed favorites in this channel."
                    selection.source.telegram -> "Select a Telegram channel to browse."
                    selection.source in setOf(Source.DeviceMusic, Source.DeviceVideo) -> "Choose a folder with media files."
                    else -> "Saved media appears here."
                })
            }
        } else LazyColumn(state = list, modifier = Modifier.weight(1f), contentPadding = PaddingValues(bottom = 12.dp)) {
            itemsIndexed(state.page.tracks, key = { _, item -> item.id }) { index, media ->
                Card(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 4.dp),
                    shape = RoundedCornerShape(16.dp),
                    colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow)) {
                ListItem(
                    modifier = Modifier.clickable(enabled = state.task == null) { play(media, index) },
                    colors = androidx.compose.material3.ListItemDefaults.colors(containerColor = Color.Transparent),
                    headlineContent = { Text(media.title, maxLines = 2, overflow = TextOverflow.Ellipsis) },
                    supportingContent = { Text(listOf(media.artist, media.source).filter { it.isNotBlank() }.joinToString(" · "), maxLines = 1, overflow = TextOverflow.Ellipsis) },
                    leadingContent = { Artwork(media.preview, Modifier.size(42.dp), 12) },
                    trailingContent = {
                        Row {
                            if (selection.source == Source.Music) IconButton(onClick = { editTrack = media },
                                enabled = state.task == null) { Icon(nativeMaterialPainter(R.drawable.native_more), "More options") }
                            else if (selection.source == Source.Video) TextButton(onClick = { model.save(media) },
                                enabled = state.task == null) { Text("Save") }
                            else if (selection.source == Source.SavedMusic || selection.source == Source.SavedVideo) {
                                TextButton(onClick = { removeDownload = media }, enabled = state.task == null) { Text("Remove") }
                            }
                        }
                    },
                )
                }
            }
        }
        if (state.page.count > 64) {
            Row(Modifier.fillMaxWidth().padding(horizontal = 16.dp),
                horizontalArrangement = Arrangement.SpaceBetween, verticalAlignment = Alignment.CenterVertically) {
                TextButton(onClick = { model.reload((state.offset - 64).coerceAtLeast(0), pin = true) },
                    enabled = state.offset > 0) { Text("Previous") }
                Text("${state.offset + 1}–${state.offset + state.page.tracks.size + state.page.groups.size + state.page.collections.size} of ${state.page.count}")
                TextButton(onClick = { model.reload(state.offset + 64, pin = true) },
                    enabled = state.offset + 64 < state.page.count) { Text("Next") }
            }
        }
    }
    }
    }
    if (musicMenu) NativeDialog(onDismissRequest = { musicMenu = false }, title = { Text("Library") },
        text = {
            NativePreferenceTile("Sort library", selection.sort.replaceFirstChar(Char::uppercase)) { musicMenu = false; sortPicker = true }
            NativePreferenceTile("Channels", state.indexed.firstOrNull { it.id == selection.channel }?.title ?: "All channels") {
                musicMenu = false; if (ready) channelPicker = true else openAccount()
            }
            NativePreferenceTile("Albums", "Browse albums") {
                historyTab = false; musicMenu = false
                model.select(selection.copy(view = MusicView.Albums, artist = null, album = null, playlist = null))
            }
            NativePreferenceTile("On Device", "Browse music in a folder") {
                historyTab = false; musicMenu = false; model.select(Selection(Source.DeviceMusic))
            }
            NativePreferenceTile("Downloads", "Available offline") {
                historyTab = false; musicMenu = false; model.select(Selection(Source.SavedMusic))
            }
        }, confirmButton = { TextButton(onClick = { musicMenu = false }) { Text("Close") } })
    removeDownload?.let { track ->
        NativeDialog(onDismissRequest = { removeDownload = null }, title = { Text("Remove download?") },
            text = { Text(track.title) },
            confirmButton = { TextButton(onClick = { removeDownload = null; model.removeDownload(track) }) { Text("Remove") } },
            dismissButton = { TextButton(onClick = { removeDownload = null }) { Text("Cancel") } })
    }
    if (newPlaylist) PlaylistName("Create playlist", "", { newPlaylist = false }) {
        newPlaylist = false
        model.createPlaylist(it)
    }
    renamePlaylist?.let { current ->
        PlaylistName("Rename playlist", current, { renamePlaylist = null }) {
            renamePlaylist = null
            model.renamePlaylist(current, it)
        }
    }
    removePlaylist?.let { current ->
        NativeDialog(onDismissRequest = { removePlaylist = null }, title = { Text("Delete playlist?") },
            text = { Text("Tracks in ${current} will stay in your library.") },
            confirmButton = { TextButton(onClick = { removePlaylist = null; model.deletePlaylist(current) }) { Text("Delete") } },
            dismissButton = { TextButton(onClick = { removePlaylist = null }) { Text("Cancel") } })
    }
    editTrack?.let {
        TrackActions(it, state.playlists, selection.playlist, { editTrack = null }, model)
    }
    if (channelPicker) NativeDialog(onDismissRequest = { channelPicker = false }, title = { Text("Telegram channels") },
        text = {
            LazyColumn(Modifier.heightIn(max = 380.dp)) {
                if (selection.source == Source.Music) item {
                    TextButton(onClick = { channelPicker = false; model.select(selection.copy(channel = null)) }) { Text("All channels") }
                }
                items((state.indexed + state.available).distinctBy(Channel::id), key = Channel::id) { channel ->
                    val indexed = state.indexed.any { it.id == channel.id }
                    TextButton(onClick = {
                        channelPicker = false
                        if (indexed) model.select(selection.copy(channel = channel.id, providerProjection = null, edition = null, collection = null)) else model.index(channel)
                    }) { Text(if (indexed) channel.title else "Index ${channel.title}") }
                }
            }
        }, confirmButton = { TextButton(onClick = { channelPicker = false }) { Text("Close") } },
        dismissButton = {
            TextButton(onClick = { model.select(selection.copy(showHidden = !selection.showHidden)) }) {
                Text(if (selection.showHidden) "Hide restored hidden channels" else "Show hidden channels")
            }
        })
    if (editionPicker) NativeDialog(onDismissRequest = { editionPicker = false }, title = { Text("Editions") },
        text = {
            LazyColumn(Modifier.heightIn(max = 360.dp)) {
                item { TextButton(onClick = {
                    editionPicker = false; model.select(selection.copy(edition = null))
                }) { Text("All editions") } }
                itemsIndexed(state.page.series?.editions.orEmpty()) { index, label ->
                    TextButton(onClick = { editionPicker = false; model.select(selection.copy(edition = index)) }) {
                        Text(label)
                    }
                }
            }
        }, confirmButton = { TextButton(onClick = { editionPicker = false }) { Text("Close") } })
    if (sortPicker) NativeDialog(onDismissRequest = { sortPicker = false }, title = { Text("Sort library") },
        text = {
            Column {
                val orders = listOf("title", "artist", "newest", "oldest", "duration")
                (if (selection.source == Source.SavedMusic) orders + "mostPlayed" else orders).forEach { order ->
                    TextButton(onClick = { sortPicker = false; model.changeLibraryOrder(order) }) {
                        Text(if (order == "mostPlayed") "Most played" else order.replaceFirstChar(Char::uppercase))
                    }
                }
            }
        }, confirmButton = { TextButton(onClick = { sortPicker = false }) { Text("Cancel") } })
}

/** Native counterpart of _LibraryHeader, _LibraryToolbar and _LibraryCollectionTabs. */
@Composable
private fun NativeMusicLibraryHeader(selection: Selection, history: Boolean, reduced: Boolean,
                                     selectView: (MusicView?) -> Unit, openMenu: () -> Unit,
                                     openSearch: () -> Unit, openSettings: () -> Unit) {
    val colors = MaterialTheme.colorScheme
    val views = listOf(
        Triple(MusicView.Songs, "All songs", "library_music_rounded"),
        Triple(MusicView.Artists, "Artists", "person_rounded"),
        Triple(MusicView.Favorites, "Favorites", "favorite_rounded"),
        Triple(MusicView.Playlists, "Playlists", "playlist_play_rounded"),
        Triple(null, "Recently played", "history_rounded"),
    )
    val selected = if (history) views.last() else views.firstOrNull { it.first == selection.view }
        ?: Triple(MusicView.Albums, "Albums", "album_rounded")
    val shape = RoundedCornerShape(24.dp)
    Box(Modifier.fillMaxWidth().padding(horizontal = 16.dp).clip(shape)
        .background(Brush.linearGradient(listOf(lerp(colors.surfaceContainer, colors.primaryContainer, .55f), colors.surfaceContainerLow)))
        .border(1.dp, colors.outlineVariant, shape)) {
        Canvas(Modifier.matchParentSize()) {
            val center = androidx.compose.ui.geometry.Offset(size.width - 72.dp.toPx(), 44.dp.toPx())
            for (radius in 26..114 step 11) drawCircle(colors.primary.copy(alpha = .13f), radius.dp.toPx(), center,
                style = androidx.compose.ui.graphics.drawscope.Stroke(1.dp.toPx()))
            drawCircle(colors.primary.copy(alpha = .13f), 5.dp.toPx(), center,
                style = androidx.compose.ui.graphics.drawscope.Stroke(1.dp.toPx()))
        }
        Column(Modifier.fillMaxWidth().padding(start = 8.dp, top = 6.dp, end = 8.dp, bottom = 5.dp)) {
            Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Row(Modifier.weight(1f).padding(start = 5.dp, top = 5.dp, bottom = 5.dp),
                    verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.size(36.dp).clip(RoundedCornerShape(12.dp)).background(colors.primaryContainer),
                        contentAlignment = Alignment.Center) {
                        Icon(nativeMaterialPainter(selected.third, R.drawable.native_library_music), null, Modifier.size(20.dp), tint = colors.onPrimaryContainer)
                    }
                    Spacer(Modifier.width(8.dp))
                    Text(selected.second, fontSize = 21.sp, lineHeight = 24.sp, fontWeight = FontWeight.Bold,
                        letterSpacing = (-.6).sp, maxLines = 2, overflow = TextOverflow.Ellipsis)
                }
                Row(Modifier.clip(RoundedCornerShape(24.dp)).background(colors.surfaceContainerLowest.copy(alpha = .65f)),
                    verticalAlignment = Alignment.CenterVertically) {
                    IconButton(onClick = openMenu) {
                        Icon(nativeMaterialPainter("sort_rounded", R.drawable.native_pref_sort), "Sort and library options", Modifier.size(20.dp))
                    }
                    IconButton(onClick = openSearch) {
                        Icon(nativeMaterialPainter("search_rounded", R.drawable.native_pref_search), "Search music", Modifier.size(20.dp))
                    }
                    IconButton(onClick = openSettings) {
                        Icon(nativeMaterialPainter("settings_outlined", R.drawable.native_settings), "Settings", Modifier.size(20.dp))
                    }
                }
            }
            Spacer(Modifier.height(4.dp))
            Row(Modifier.widthIn(max = 420.dp).fillMaxWidth().clip(RoundedCornerShape(18.dp))
                .background(colors.surfaceContainerLowest.copy(alpha = .36f))) {
                views.forEach { (view, label, glyph) ->
                    val active = selected.first == view
                    val width by androidx.compose.animation.core.animateDpAsState(if (active) 50.dp else 34.dp,
                        animationSpec = tween(if (reduced) 0 else 180), label = "Library collection")
                    Box(Modifier.weight(1f).height(44.dp).clip(RoundedCornerShape(18.dp))
                        .semantics { this.selected = active }
                        .clickable(role = Role.Tab) { selectView(view) }, contentAlignment = Alignment.Center) {
                        Box(Modifier.width(width).height(32.dp).clip(RoundedCornerShape(16.dp))
                            .background(if (active) colors.primaryContainer else Color.Transparent), contentAlignment = Alignment.Center) {
                            Icon(nativeMaterialPainter(glyph, R.drawable.native_library_music), label, Modifier.size(19.dp),
                                tint = if (active) colors.onPrimaryContainer else colors.onSurfaceVariant)
                        }
                    }
                }
            }
        }
    }
}

@Composable
private fun PlaylistName(heading: String, initial: String, close: () -> Unit, apply: (String) -> Unit) {
    var name by androidx.compose.runtime.remember(initial) { mutableStateOf(initial) }
    NativeDialog(onDismissRequest = close, title = { Text(heading) },
        text = { OutlinedTextField(name, { name = it.take(60) }, label = { Text("Name") }, singleLine = true) },
        confirmButton = { TextButton(onClick = { apply(name) }, enabled = name.isNotBlank()) { Text("Save") } },
        dismissButton = { TextButton(onClick = close) { Text("Cancel") } })
}

@Composable
private fun LibraryCollectionCard(title: String, subtitle: String, icon: Int, open: () -> Unit) {
    Card(onClick = open, shape = RoundedCornerShape(20.dp),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow)) {
        Column(Modifier.padding(10.dp), verticalArrangement = Arrangement.spacedBy(8.dp)) {
            Box(Modifier.fillMaxWidth().aspectRatio(1f).clip(RoundedCornerShape(14.dp))
                .background(MaterialTheme.colorScheme.secondaryContainer), contentAlignment = Alignment.Center) {
                Icon(nativeMaterialPainter(icon), null, Modifier.size(42.dp), tint = MaterialTheme.colorScheme.onSecondaryContainer)
            }
            Text(title, style = MaterialTheme.typography.titleSmall, maxLines = 2, overflow = TextOverflow.Ellipsis)
            Text(subtitle, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
    }
}

@Composable
internal fun TrackActions(track: Track, lists: List<String>, activeList: String?, close: () -> Unit,
                         model: AuralisModel) {
    var edit by androidx.compose.runtime.remember { mutableStateOf(false) }
    var title by androidx.compose.runtime.remember(track.id) { mutableStateOf(track.title) }
    var artist by androidx.compose.runtime.remember(track.id) { mutableStateOf(track.artist) }
    var album by androidx.compose.runtime.remember(track.id) { mutableStateOf(track.album) }
    NativeDialog(onDismissRequest = close, title = { Text(if (edit) "Track information" else track.title) },
        text = {
            Column(Modifier.heightIn(max = 380.dp).verticalScroll(rememberScrollState())) {
                if (edit) {
                    OutlinedTextField(title, { title = it.take(512) }, label = { Text("Title") }, singleLine = true)
                    OutlinedTextField(artist, { artist = it.take(512) }, label = { Text("Artist") }, singleLine = true)
                    OutlinedTextField(album, { album = it.take(512) }, label = { Text("Album") }, singleLine = true)
                    TextButton(onClick = { close(); model.metadata(track, null, null, null) }) { Text("Restore embedded information") }
                } else {
                    TextButton(onClick = { close(); model.favorite(track) }) { Text("Toggle favorite") }
                    TextButton(onClick = { close(); model.save(track) }) { Text("Save offline") }
                    TextButton(onClick = { edit = true }) { Text("Edit track information") }
                    if (activeList != null) TextButton(onClick = { close(); model.playlistItem(track, activeList, false) }) {
                        Text("Remove from playlist")
                    }
                    lists.filterNot { it == activeList }.forEach { name ->
                        TextButton(onClick = { close(); model.playlistItem(track, name, true) }) { Text("Add to ${name}") }
                    }
                }
            }
        }, confirmButton = {
            if (edit) TextButton(onClick = { close(); model.metadata(track, title, artist, album) },
                enabled = title.isNotBlank()) { Text("Save") }
            else TextButton(onClick = close) { Text("Close") }
        }, dismissButton = { if (edit) TextButton(onClick = close) { Text("Cancel") } })
}

@Composable
internal fun Artwork(preview: String?, modifier: Modifier = Modifier.size(48.dp), corner: Int = 12) {
    val image by produceState<ImageBitmap?>(null, preview) {
        value = withContext(Dispatchers.Default) {
            preview?.takeIf { it.length <= 700000 }?.let { value ->
                try {
                    val bytes = Base64.decode(value, Base64.DEFAULT)
                    val options = BitmapFactory.Options().apply { inJustDecodeBounds = true }
                    BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)
                    if (options.outWidth !in 1..4096 || options.outHeight !in 1..4096) null
                    else {
                        options.inJustDecodeBounds = false
                        while (maxOf(options.outWidth, options.outHeight) / options.inSampleSize.coerceAtLeast(1) > 512) {
                            options.inSampleSize = options.inSampleSize.coerceAtLeast(1) * 2
                        }
                        BitmapFactory.decodeByteArray(bytes, 0, bytes.size, options)?.asImageBitmap()
                    }
                } catch (_: IllegalArgumentException) { null }
            }
        }
    }
    Box(modifier.clip(RoundedCornerShape(corner.dp)).background(MaterialTheme.colorScheme.surfaceContainerHighest),
        contentAlignment = Alignment.Center) {
        if (image != null) Image(checkNotNull(image), contentDescription = null, modifier = Modifier.fillMaxSize(),
            contentScale = ContentScale.Crop)
        else Text("♫", fontSize = 24.sp, color = MaterialTheme.colorScheme.primary)
    }
}

@Composable
private fun Account(state: Screen, model: AuralisModel, stop: () -> Unit) {
    NativeTelegramAccount(state, model, stop) { TelegramCode(it) }
}

@Composable
private fun TelegramCode(link: String) {
    val code by produceState<ImageBitmap?>(null, link) {
        value = withContext(Dispatchers.Default) {
            val pixels = com.google.zxing.qrcode.QRCodeWriter()
                .encode(link, com.google.zxing.BarcodeFormat.QR_CODE, 512, 512)
            val colors = IntArray(pixels.width * pixels.height) { index ->
                if (pixels.get(index % pixels.width, index / pixels.width)) {
                    android.graphics.Color.BLACK
                } else android.graphics.Color.WHITE
            }
            android.graphics.Bitmap.createBitmap(colors, pixels.width, pixels.height,
                android.graphics.Bitmap.Config.ARGB_8888).asImageBitmap()
        }
    }
    code?.let { Image(it, contentDescription = "Telegram sign-in QR code", modifier = Modifier.size(208.dp)) }
}

@androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
@Composable
private fun Playback(state: Screen, player: MediaController?, model: AuralisModel,
                     fullscreen: Boolean, pictureInPicture: Boolean, toggleFullscreen: () -> Unit) {
    val now = state.now
    if (now == null || player == null) {
        Column(Modifier.fillMaxSize(), horizontalAlignment = Alignment.CenterHorizontally,
            verticalArrangement = Arrangement.Center) {
            if (player == null) Text("Connecting to playback service")
            else {
                if (state.savedQueue) Button(onClick = model::restoreQueue, enabled = state.task == null) { Text("Resume saved queue") }
                if (model.currentTelegramAccount() != null) {
                    TextButton(onClick = model::resumeSyncedQueue, enabled = state.task == null) { Text("Resume shared music queue") }
                }
                if (!state.savedQueue && model.currentTelegramAccount() == null) Text("Choose an item from the library")
            }
        }
        return
    }
    if (!now.video) {
        MusicNowPlaying(state, player, model, now)
        return
    }
    val activity = LocalActivity.current
    val window = activity?.window
    val savedBrightness = state.videoTimeline?.optJSONObject("channel_settings")?.optDouble("brightness")
    var brightness by remember(now.id, savedBrightness) {
        mutableFloatStateOf(savedBrightness?.takeIf { it.isFinite() }?.toFloat() ?: -1f)
    }
    DisposableEffect(now.id, window) {
        val previous = window?.attributes?.screenBrightness
        onDispose {
            if (window != null && previous != null && now.video) {
                window.attributes = window.attributes.apply { screenBrightness = previous }
            }
        }
    }
    LaunchedEffect(now.id, brightness, window) {
        if (window != null && brightness >= 0 && now.video) {
            window.attributes = window.attributes.apply { screenBrightness = brightness }
        }
    }
    val gestureOptions = state.videoPresentation.optJSONObject("gestureOptions")
    val disabled = gestureOptions?.optJSONArray("disabled")
    fun enables(name: String): Boolean = (0 until (disabled?.length() ?: 0))
        .none { disabled?.optString(it) == name }
    val gestures = state.videoPresentation.optBoolean("gestures", true)
    val sensitivity = gestureOptions?.optDouble("swipeSensitivity", 1.0)
        ?.takeIf { it in 0.5..2.0 }?.toFloat() ?: 1f
    val seekZoneFraction = (gestureOptions?.optInt("seekZonePercent", 36) ?: 36).coerceIn(25, 40) / 100f
    val swipeRange = (gestureOptions?.optInt("swipeSeekSeconds", 240) ?: 240).coerceIn(30, 600) * 1000
    val volume by androidx.compose.runtime.rememberUpdatedState(state.volume)
    var duration by rememberSaveable(now.id) { mutableFloatStateOf(0f) }
    var position by rememberSaveable(now.id) { mutableFloatStateOf(0f) }
    var dragging by rememberSaveable(now.id) { mutableStateOf(false) }
    var playing by rememberSaveable(now.id) { mutableStateOf(false) }
    var buffering by androidx.compose.runtime.remember(now.id) { mutableStateOf(false) }
    var speed by androidx.compose.runtime.remember(player) { mutableFloatStateOf(player.playbackParameters.speed) }
    var chooseSpeed by rememberSaveable { mutableStateOf(false) }
    var aspect by rememberSaveable(now.id) { mutableFloatStateOf(16f / 9f) }
    LaunchedEffect(player, now.id) {
        while (true) {
            duration = player.duration.takeUnless { it == C.TIME_UNSET }?.coerceAtLeast(0)?.toFloat() ?: 0f
            if (!dragging) position = player.currentPosition.coerceAtLeast(0).toFloat()
            playing = player.isPlaying
            speed = player.playbackParameters.speed
            buffering = player.playbackState == Player.STATE_BUFFERING
            val size = player.videoSize
            if (size.width > 0 && size.height > 0) {
                aspect = (size.width * size.pixelWidthHeightRatio / size.height).coerceIn(0.55f, 3.2f)
            }
            delay(250)
        }
    }
    val playerSettings = state.videoPresentation
    var zoom by remember(now.id) { mutableFloatStateOf(0f) }
    var panX by remember(now.id) { mutableFloatStateOf(0f) }
    var panY by remember(now.id) { mutableFloatStateOf(0f) }
    var showOverlay by remember(now.id, fullscreen) { mutableStateOf(true) }
    var locked by remember(now.id) { mutableStateOf(false) }
    var showInfo by remember(now.id) { mutableStateOf(false) }
    var showQueue by remember(now.id) { mutableStateOf(false) }
    var chooseFit by remember(now.id) { mutableStateOf(false) }
    var screenshotTarget by rememberSaveable { mutableStateOf<Long?>(null) }
    val screenshotPicker = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("image/png")) { uri ->
        val target = screenshotTarget
        screenshotTarget = null
        if (uri != null && target != null) model.saveVideoFrame(target, uri)
    }
    var orientationPicker by remember(now.id) { mutableStateOf(false) }
    var trackPicker by remember(now.id) { mutableStateOf(0) }
    var remaining by remember(now.id) { mutableStateOf(false) }
    var displayOrientation by remember(now.id, state.videoTimeline?.optString("orientation")) {
        mutableStateOf(state.videoTimeline?.optString("orientation").orEmpty())
    }
    val outputOrientation = when (displayOrientation) {
        "portrait" -> android.content.pm.ActivityInfo.SCREEN_ORIENTATION_PORTRAIT
        "reversePortrait" -> android.content.pm.ActivityInfo.SCREEN_ORIENTATION_REVERSE_PORTRAIT
        "sensorPortrait" -> android.content.pm.ActivityInfo.SCREEN_ORIENTATION_SENSOR_PORTRAIT
        "landscape" -> android.content.pm.ActivityInfo.SCREEN_ORIENTATION_LANDSCAPE
        "reverseLandscape" -> android.content.pm.ActivityInfo.SCREEN_ORIENTATION_REVERSE_LANDSCAPE
        "sensorLandscape" -> android.content.pm.ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
        "video" -> if (aspect > 1) android.content.pm.ActivityInfo.SCREEN_ORIENTATION_SENSOR_LANDSCAPE
            else android.content.pm.ActivityInfo.SCREEN_ORIENTATION_SENSOR_PORTRAIT
        else -> null
    }
    DisposableEffect(activity, now.video, outputOrientation) {
        val prior = activity?.requestedOrientation
        if (now.video && activity != null && outputOrientation != null) activity.requestedOrientation = outputOrientation
        onDispose { if (now.video && activity != null && prior != null && outputOrientation != null) activity.requestedOrientation = prior }
    }
    val hideSeconds = (gestureOptions?.optInt("hideSeconds", 4) ?: 4).coerceIn(0, 10)
    LaunchedEffect(fullscreen, showOverlay, playing, hideSeconds, locked) {
        if (fullscreen && showOverlay && playing && hideSeconds > 0 && !locked) {
            delay(hideSeconds * 1000L)
            showOverlay = false
        }
    }
    fun seekStep(direction: Int) {
        if (player.isCurrentMediaItemSeekable) {
            player.seekTo((player.currentPosition + direction * state.videoSeekSeconds * 1000L)
                .coerceIn(0L, player.duration.coerceAtLeast(0L)))
        }
    }
    fun transform(scale: Float, x: Float, y: Float) {
        zoom = scale.coerceIn(-1f, 2f)
        panX = x.coerceIn(-1f, 1f)
        panY = y.coerceIn(-1f, 1f)
        model.videoTransform(now.id, zoom.toDouble(), panX.toDouble(), panY.toDouble())
    }
    val column = if (fullscreen) Modifier.fillMaxSize()
        else Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(20.dp)
    Column(column, horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.spacedBy(10.dp)) {
        if (now.video) {
            val touch = if (!pictureInPicture && (gestures || fullscreen)) Modifier.pointerInput(now.id, player, gestureOptions,
                state.videoSeekSeconds, gestures, locked, fullscreen, playerSettings.optBoolean("strictDoubleTap")) {
                var originalSpeed: Float? = null
                var lastSeek = 0
                var chainUntil = 0L
                fun seekZone(x: Float): Int {
                    val fraction = x / size.width.coerceAtLeast(1)
                    return when {
                        fraction < seekZoneFraction -> -1
                        fraction > 1 - seekZoneFraction -> 1
                        else -> 0
                    }
                }
                val boost = gestureOptions?.optDouble("boostRate", 2.0)?.takeIf { it in 1.25..3.0 } ?: 2.0
                detectTapGestures(
                    onPress = {
                        try { tryAwaitRelease() }
                        finally {
                            originalSpeed?.let { model.temporaryVideoSpeed(now.id, it) }
                            originalSpeed = null
                        }
                    },
                    onLongPress = if (gestures && !locked && enables("holdSpeed")) ({
                        if (player.isPlaying) originalSpeed = model.temporaryVideoSpeed(now.id, boost.toFloat())
                    }) else null,
                    onTap = { point ->
                        val direction = seekZone(point.x)
                        if (gestures && !locked && !playerSettings.optBoolean("strictDoubleTap") &&
                            direction != 0 && direction == lastSeek && android.os.SystemClock.uptimeMillis() <= chainUntil) {
                            seekStep(direction)
                            chainUntil = android.os.SystemClock.uptimeMillis() + 650
                        } else if ((gestures && enables("tapControls")) || fullscreen && !showOverlay) showOverlay = !showOverlay
                    },
                    onDoubleTap = if (gestures && !locked && (enables("seekDoubleTap") || enables("pauseDoubleTap"))) ({ point ->
                        val direction = seekZone(point.x)
                        if (direction != 0 && enables("seekDoubleTap")) {
                            seekStep(direction)
                            lastSeek = direction
                            chainUntil = android.os.SystemClock.uptimeMillis() + 650
                        } else if (direction == 0 && enables("pauseDoubleTap")) {
                            if (player.isPlaying) player.pause() else player.play()
                        }
                    }) else null,
                )
            }.pointerInput(now.id, player, gestureOptions, window, gestures, locked) {
                if (!gestures || locked) return@pointerInput
                val zoomSensitivity = gestureOptions?.optDouble("zoomSensitivity", 1.0)
                    ?.takeIf { it in .5..2.0 } ?: 1.0
                awaitEachGesture {
                    val initial = awaitFirstDown(requireUnconsumed = false)
                    val left = initial.position.x < size.width / 2f
                    val start = player.currentPosition
                    val initialVolume = volume
                    val initialBrightness = brightness.takeIf { it >= 0 } ?: window?.let {
                        android.provider.Settings.System.getInt(it.context.contentResolver,
                            android.provider.Settings.System.SCREEN_BRIGHTNESS, 128).coerceIn(1, 255) / 255f
                    } ?: .5f
                    var displacement = androidx.compose.ui.geometry.Offset.Zero
                    var action = ""
                    try {
                        do {
                            val event = awaitPointerEvent()
                            if (event.changes.any { it.isConsumed && it.pressed && it.previousPressed }) break
                            val delta = event.calculatePan()
                            displacement += delta
                            val multi = event.changes.count { it.pressed } > 1
                            if (multi && enables("pinchZoom")) {
                                action = "transform"
                                dragging = false
                                val factor = event.calculateZoom().toDouble()
                                if (factor.isFinite() && factor > 0) {
                                    transform(zoom + (kotlin.math.log2(factor) * zoomSensitivity).toFloat(), panX, panY)
                                }
                            } else if (action.isEmpty() && displacement.getDistance() > viewConfiguration.touchSlop) {
                                action = when {
                                    zoom > 0 && enables("panZoom") -> "transform"
                                    kotlin.math.abs(displacement.x) >= kotlin.math.abs(displacement.y) &&
                                        enables("swipeSeek") && player.isCurrentMediaItemSeekable && player.duration > 0 -> "seek"
                                    kotlin.math.abs(displacement.y) > kotlin.math.abs(displacement.x) && left &&
                                        window != null && enables("swipeBrightness") -> "brightness"
                                    kotlin.math.abs(displacement.y) > kotlin.math.abs(displacement.x) && !left &&
                                        enables("swipeVolume") -> "volume"
                                    else -> "ignored"
                                }
                            }
                            if (action.isNotEmpty() && action != "ignored") {
                                if (action == "transform" && zoom > 0 && enables("panZoom")) {
                                    transform(zoom, panX + delta.x / size.width.coerceAtLeast(1) * 2,
                                        panY + delta.y / size.height.coerceAtLeast(1) * 2)
                                } else if (action == "seek") {
                                    dragging = true
                                    position = (start + displacement.x / size.width.coerceAtLeast(1) * swipeRange * sensitivity)
                                        .coerceIn(0f, player.duration.toFloat().coerceAtLeast(0f))
                                } else if (action == "brightness" || action == "volume") {
                                    val adjustment = -displacement.y / size.height.coerceAtLeast(1) * sensitivity
                                    if (action == "brightness") brightness = (initialBrightness + adjustment).coerceIn(.01f, 1f)
                                    else model.volume(initialVolume + adjustment)
                                }
                                event.changes.filter { it.pressed && it.previousPressed }.forEach { it.consume() }
                            }
                            if (event.changes.none { it.pressed }) {
                                if (action == "seek" && dragging) player.seekTo(position.toLong())
                                if (action == "volume") model.persistVolume()
                                break
                            }
                        } while (true)
                    } finally {
                        if (action == "seek") dragging = false
                    }
                }
            } else Modifier
            val configuration = LocalConfiguration.current
            val dimensions = player.videoSize
            val mode = if (fullscreen && !pictureInPicture && !state.reducedMotion) playerSettings.optString("ambientMode", "off") else "off"
            LaunchedEffect(now.id, mode, fullscreen, configuration.orientation, dimensions.width > 0) {
                val aspectRatio = configuration.screenWidthDp.toDouble() / configuration.screenHeightDp.coerceAtLeast(1)
                if (dimensions.width > 0 && dimensions.height > 0) {
                    model.applyVideoAmbient(now.id, dimensions.width, dimensions.height, mode, aspectRatio)
                }
            }
            val matchRate = playerSettings.optBoolean("matchRefreshRate")
            val rate = if (matchRate) model.videoFrameRate(now.id) else 0f
            val wide = configuration.orientation == android.content.res.Configuration.ORIENTATION_LANDSCAPE
            val orientation = if (wide) "landscape" else "portrait"
            val presentation = playerSettings?.optJSONObject("controlLayouts")
            val frame = if (fullscreen) Modifier.fillMaxSize() else Modifier.fillMaxWidth().aspectRatio(aspect)
            Box(frame.background(androidx.compose.ui.graphics.Color.Black)) {
            AndroidView(factory = { context ->
                SurfaceView(context).apply {
                    holder.addCallback(object : SurfaceHolder.Callback {
                        override fun surfaceCreated(holder: SurfaceHolder) { model.videoSurface(holder.surface) }
                        override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) = Unit
                        override fun surfaceDestroyed(holder: SurfaceHolder) { model.videoSurface(null, holder.surface) }
                    })
                }
            }, onReset = null, onRelease = { model.videoSurface(null, it.holder.surface) }, update = { output ->
                if (android.os.Build.VERSION.SDK_INT >= 30 && output.holder.surface.isValid) {
                    runCatching { output.holder.surface.setFrameRate(rate.coerceIn(0f, 240f), android.view.Surface.FRAME_RATE_COMPATIBILITY_FIXED_SOURCE) }
                }
            },
                modifier = Modifier.fillMaxSize().then(touch))
                val enter = if (state.reducedMotion) androidx.compose.animation.EnterTransition.None else
                    when (playerSettings?.optString("animation")) {
                        "scale", "elastic" -> androidx.compose.animation.scaleIn()
                        "slide" -> androidx.compose.animation.slideInVertically { it / 4 }
                        else -> androidx.compose.animation.fadeIn()
                    }
                androidx.compose.animation.AnimatedVisibility(!pictureInPicture && (showOverlay || locked), enter = enter,
                    exit = if (state.reducedMotion) androidx.compose.animation.ExitTransition.None else androidx.compose.animation.fadeOut(),
                    modifier = Modifier.fillMaxSize()) {
                    Box(Modifier.fillMaxSize()) {
                        val color = androidx.compose.ui.graphics.Color.White
                        val background = androidx.compose.ui.graphics.Color.Black.copy(alpha =
                            if (playerSettings?.optBoolean("transparentControls") == true) .15f else .65f)
                        val zones = listOf(
                            Triple("topStart", Alignment.TopStart, emptyList()),
                            Triple("topEnd", Alignment.TopEnd, listOf("audio", "subtitles")),
                            Triple("bottomStart", Alignment.BottomStart, listOf("lock", "orientation", "speed")),
                            Triple("bottomEnd", Alignment.BottomEnd, listOf("zoom", "fullscreen")),
                        )
                        for ((zone, alignment, defaults) in zones) {
                            val saved = presentation?.optJSONArray("$orientation:$zone")
                            val choices = if (saved == null) defaults else
                                (0 until saved.length()).map { saved.optString(it) }.distinct()
                                    .take(if (zone.startsWith("top")) 3 else 5)
                            Row(Modifier.align(alignment).background(background)) {
                                for (choice in if (locked) emptyList() else choices) {
                                    val label = when (choice) {
                                        "audio" -> "Audio"
                                        "subtitles" -> "Subtitles"
                                        "lock" -> "Lock"
                                        "orientation" -> "Rotate"
                                        "speed" -> "Speed"
                                        "queue" -> "Queue"
                                        "zoom" -> "Size"
                                        "screenshot" -> "Save frame"
                                        "pip" -> "Picture in picture"
                                        "fullscreen" -> if (fullscreen) "Exit full screen" else "Full screen"
                                        "skipBack" -> "Back"
                                        "skipForward" -> "Forward"
                                        "stats", "decoder" -> "Info"
                                        "skipSegments" -> "Skip"
                                        "customOne", "customTwo", "customThree" -> state.videoTools.optJSONObject("settings")
                                            ?.optJSONObject("commands")?.optJSONObject(choice)?.optString("label") ?: continue
                                        else -> continue
                                    }
                                    TextButton(onClick = {
                                        when (choice) {
                                            "audio" -> trackPicker = 2
                                            "subtitles" -> trackPicker = 1
                                            "lock" -> locked = true
                                            "orientation" -> orientationPicker = true
                                            "speed" -> chooseSpeed = true
                                            "queue" -> showQueue = true
                                            "zoom" -> chooseFit = true
                                            "screenshot" -> {
                                                screenshotTarget = now.id
                                                screenshotPicker.launch("auralis-frame.png")
                                            }
                                            "pip" -> (activity as? NativeActivity)?.openPictureInPicture()
                                            "fullscreen" -> toggleFullscreen()
                                            "skipBack" -> seekStep(-1)
                                            "skipForward" -> seekStep(1)
                                            "stats", "decoder" -> showInfo = true
                                            "customOne", "customTwo", "customThree" -> model.runVideoTool(now.id, choice)
                                            "skipSegments" -> state.videoTimeline?.optJSONArray("segments").objects()
                                                .firstOrNull { position >= it.optLong("from") && position < it.optLong("at") }
                                                ?.let { player.seekTo(it.optLong("at")) }
                                        }
                                    }) { Text(label, color = color) }
                                }
                            }
                        }
                        if (locked) TextButton(onClick = { locked = false }, modifier = Modifier.align(Alignment.Center)) {
                            Text("Unlock", color = color)
                        }
                        if (fullscreen && !locked) {
                            TextButton(onClick = { if (playing) player.pause() else player.play() },
                                modifier = Modifier.align(Alignment.Center).background(background)) {
                                Text(if (playing) "Pause" else "Play", color = color)
                            }
                            Column(Modifier.align(Alignment.BottomCenter).fillMaxWidth().padding(bottom = 52.dp)
                                .background(background)) {
                                Slider(value = position.coerceIn(0f, duration.coerceAtLeast(1f)), enabled = duration > 0,
                                    onValueChange = { dragging = true; position = it }, valueRange = 0f..duration.coerceAtLeast(1f),
                                    onValueChangeFinished = { player.seekTo(position.toLong()); dragging = false })
                                val seconds = (if (remaining) duration - position else position).coerceAtLeast(0f).toLong() / 1000
                                TextButton(onClick = { if (enables("tapTime")) remaining = !remaining }) {
                                    Text((if (remaining) "−" else "") + "%d:%02d".format(seconds / 60, seconds % 60), color = color)
                                }
                            }
                        }
                    }
                }
            }
        } else Box(Modifier.fillMaxWidth().padding(vertical = 12.dp), contentAlignment = Alignment.Center) {
            Artwork(state.artwork ?: now.track.preview, Modifier.widthIn(max = 380.dp).fillMaxWidth().aspectRatio(1f), 24)
        }
        if (!fullscreen) {
        Text(state.metadata?.optString("title") ?: now.track.title, style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold)
        val artist = (state.metadata?.opt("artist") as? String) ?: now.track.artist
        if (artist.isNotBlank()) Text(artist)
        if (buffering) Text("Buffering…", style = MaterialTheme.typography.bodySmall)
        Slider(value = position.coerceIn(0f, duration.coerceAtLeast(1f)), enabled = duration > 0,
            onValueChange = { dragging = true; position = it }, valueRange = 0f..duration.coerceAtLeast(1f),
            onValueChangeFinished = { player.seekTo(position.toLong()); dragging = false })
        Row(Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.SpaceEvenly) {
            IconButton(onClick = { model.advance(-1) }, enabled = state.task == null, modifier = Modifier.size(58.dp)) {
                Icon(nativeMaterialPainter(R.drawable.native_previous), "Previous track", Modifier.size(30.dp))
            }
            Button(onClick = { if (player.isPlaying) player.pause() else {
                if (player.playbackState == Player.STATE_ENDED) player.seekTo(0)
                player.play()
            } }, modifier = Modifier.size(80.dp), shape = RoundedCornerShape(28.dp), contentPadding = PaddingValues(0.dp)) {
                Icon(nativeMaterialPainter(if (playing) R.drawable.native_pause else R.drawable.native_play),
                    if (playing) "Pause" else "Play", Modifier.size(36.dp))
            }
            IconButton(onClick = { model.advance(1) }, enabled = state.task == null, modifier = Modifier.size(58.dp)) {
                Icon(nativeMaterialPainter(R.drawable.native_next), "Next track", Modifier.size(30.dp))
            }
        }
        if (now.video) {
            val watched = state.videoTimeline?.optBoolean("watched") == true
            TextButton(onClick = { model.changeWatched(now, !watched) }, enabled = state.task == null) {
                Text(if (watched) "Mark unwatched" else "Mark watched")
            }
        }
        if (now.video && now.telegramAccount != null && brightness >= .01f) {
            TextButton(onClick = { model.rememberChannelBrightness(now, brightness) }, enabled = state.task == null) {
                Text("Remember channel brightness")
            }
        }
        if (now.video && duration > 0) {
            val bookmarks = state.videoTimeline?.optJSONArray("bookmarks").objects()
            val segment = state.videoTimeline?.optJSONArray("segments").objects().firstOrNull {
                position >= it.optLong("from") && position < it.optLong("at")
            }
            if (bookmarks.isNotEmpty()) {
                var expanded by remember(now.id) { mutableStateOf(false) }
                Box {
                    TextButton(onClick = { expanded = true }) { Text("Video bookmarks") }
                    DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
                        bookmarks.forEach { point ->
                            DropdownMenuItem(text = { Text(point.optString("label").ifBlank { "Bookmark" }) },
                                onClick = {
                                    expanded = false
                                    player.seekTo(point.optLong("at").coerceIn(0, duration.toLong()))
                                })
                        }
                    }
                }
            }
            if (segment != null) {
                val label = segment.optString("label")
                TextButton(onClick = { player.seekTo(segment.optLong("at").coerceIn(0, duration.toLong())) }) {
                    Text(if (label.isBlank()) "Skip segment" else "Skip $label")
                }
            }
        }
        if (now.video && duration > 0) {
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                for (step in listOf(-1, 1)) {
                    TextButton(onClick = {
                        val target = player.currentPosition + step * state.videoSeekSeconds * 1000L
                        player.seekTo(target.coerceIn(0L, player.duration.coerceAtLeast(0L)))
                    }) { Text(if (step < 0) "Back ${state.videoSeekSeconds} s" else "Forward ${state.videoSeekSeconds} s") }
                }
            }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            FilterChip(selected = state.shuffled, onClick = model::shuffle, label = { Text("Shuffle") })
            TextButton(onClick = { chooseSpeed = true }) { Text("Speed ×$speed") }
            TextButton(onClick = {
                player.pause()
                model.stopPlayback()
            }, enabled = state.task == null) { Text("Stop") }
        }
        if (now.video && now.telegramAccount != null) {
            TextButton(onClick = { model.rememberChannelVolume(now) }, enabled = state.task == null) {
                Text("Remember volume for channel")
            }
            var showPin by remember(now.id) { mutableStateOf(false) }
            var season by remember(now.id) { mutableStateOf("") }
            TextButton(onClick = { showPin = true }) { Text("Season override") }
            if (showPin) {
                val number = season.toIntOrNull()?.takeIf { it in 1..999 }
                NativeDialog(onDismissRequest = { showPin = false },
                    title = { Text("Pin episode to season") },
                    text = { OutlinedTextField(value = season,
                        onValueChange = { value -> if (value.length <= 3 && value.all(Char::isDigit)) season = value },
                        label = { Text("Season number") }, singleLine = true) },
                    confirmButton = { TextButton(enabled = number != null, onClick = {
                        model.videoSeasonPin(now, number)
                        showPin = false
                    }) { Text("Pin") } },
                    dismissButton = { TextButton(onClick = {
                        model.videoSeasonPin(now, null)
                        season = ""
                        showPin = false
                    }) { Text("Clear override") } })
            }
        }
        if (now.video) {
            var subtitleItem by remember { mutableStateOf<NowPlaying?>(null) }
            val subtitlePicker = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { uri ->
                val target = subtitleItem
                subtitleItem = null
                if (uri != null && target != null) model.importSubtitle(target, uri)
            }
            TextButton(onClick = {
                subtitleItem = now
                subtitlePicker.launch(arrayOf("*/*"))
            }, enabled = duration > 0 && state.task == null) { Text("Open subtitle file") }
            var menu by remember(now.id) { mutableStateOf(0) }
            var tracks by remember(now.id) { mutableStateOf(emptyList<MpvPlayer.TrackChoice>()) }
            val options = listOf(1 to "Subtitles", 3 to "Second subtitles", 2 to "Audio track")
            LaunchedEffect(menu) {
                if (menu != 0) tracks = model.videoTracks(now.id)
            }
            Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                for ((kind, title) in options) {
                    Box {
                        TextButton(onClick = { tracks = emptyList(); menu = kind }, enabled = duration > 0) { Text(title) }
                        DropdownMenu(expanded = menu == kind, onDismissRequest = { menu = 0 }) {
                            if (kind != 2) DropdownMenuItem(text = { Text("Off") }, onClick = {
                                model.selectVideoTrack(now.id, kind, 0)
                                menu = 0
                            })
                            val choices = tracks.filter { it.subtitle == (kind != 2) }
                            if (choices.isEmpty()) DropdownMenuItem(text = { Text("No tracks available") },
                                onClick = {}, enabled = false)
                            choices.forEach { choice ->
                                val name = if (kind != 3 && choice.selected) "Track ${choice.id} · selected" else "Track ${choice.id}"
                                DropdownMenuItem(text = { Text(name) }, onClick = {
                                    model.selectVideoTrack(now.id, kind, choice.id)
                                    menu = 0
                                })
                            }
                            if (kind != 2) {
                                HorizontalDivider()
                                for ((property, label) in listOf("delay" to "Subtitle delay", "scale" to "Subtitle size")) {
                                    val step = if (property == "delay") 0.25 else 0.1
                                    val reset = if (property == "delay") 0.0 else 1.0
                                    DropdownMenuItem(text = { Text("Decrease $label") }, onClick = {
                                        model.adjustSubtitle(now.id, kind, property, -step, true)
                                        menu = 0
                                    })
                                    DropdownMenuItem(text = { Text("Increase $label") }, onClick = {
                                        model.adjustSubtitle(now.id, kind, property, step, true)
                                        menu = 0
                                    })
                                    DropdownMenuItem(text = { Text("Reset $label") }, onClick = {
                                        model.adjustSubtitle(now.id, kind, property, reset, false)
                                        menu = 0
                                    })
                                }
                            }
                        }
                    }
                }
            }
        }
        }
        if (chooseFit) NativeDialog(onDismissRequest = { chooseFit = false }, title = { Text("Video size") },
            text = {
                Column {
                    listOf("Fit", "Crop", "Stretch").forEachIndexed { index, title ->
                        TextButton(onClick = { model.videoFit(now.id, index); chooseFit = false }) { Text(title) }
                    }
                    TextButton(onClick = { transform(0f, 0f, 0f); chooseFit = false }) { Text("Reset zoom") }
                }
            }, confirmButton = { TextButton(onClick = { chooseFit = false }) { Text("Close") } })
        if (showQueue) {
            var offset by remember(now.id) { mutableStateOf<Int?>(null) }
            val result by produceState(Triple(0, 0, emptyList<Pair<Int, Track>>()), now.id, offset) {
                value = model.videoQueue(now.id, offset)
            }
            NativeDialog(onDismissRequest = { showQueue = false }, title = { Text("Playback queue") }, text = {
                Column(Modifier.heightIn(max = 280.dp).verticalScroll(rememberScrollState())) {
                    for ((index, track) in result.third) {
                        TextButton(onClick = { showQueue = false; model.openQueueItem(now.id, index) }) {
                            Text(track.title, maxLines = 2, overflow = TextOverflow.Ellipsis)
                        }
                    }
                    if (result.second == 0) Text("No captured queue")
                }
            }, confirmButton = {
                Row {
                    TextButton(enabled = result.first > 0, onClick = { offset = (result.first - 20).coerceAtLeast(0) }) { Text("Previous") }
                    TextButton(enabled = result.first + 20 < result.second, onClick = { offset = result.first + 20 }) { Text("Next") }
                    TextButton(onClick = { showQueue = false }) { Text("Close") }
                }
            })
        }
        if (showInfo) NativeDialog(onDismissRequest = { showInfo = false }, title = { Text("Playback information") },
            text = { Text("${now.track.title} · ${player.videoSize.width} × ${player.videoSize.height} · ×$speed") },
            confirmButton = { TextButton(onClick = { showInfo = false }) { Text("Close") } })
        if (orientationPicker) NativeDialog(onDismissRequest = { orientationPicker = false }, title = { Text("Video orientation") },
            text = {
                Column {
                    for ((value, label) in listOf("free" to "Free", "video" to "Match video",
                            "portrait" to "Portrait", "reversePortrait" to "Reverse portrait",
                            "sensorPortrait" to "Sensor portrait", "landscape" to "Landscape",
                            "reverseLandscape" to "Reverse landscape", "sensorLandscape" to "Sensor landscape")) {
                        TextButton(onClick = {
                            displayOrientation = value
                            orientationPicker = false
                            model.videoOrientation(now, value)
                        }) { Text(label) }
                    }
                }
            }, confirmButton = { TextButton(onClick = { orientationPicker = false }) { Text("Close") } })
        if (trackPicker != 0) {
            val kind = trackPicker
            val tracks by produceState(emptyList<MpvPlayer.TrackChoice>(), now.id, kind) {
                value = model.videoTracks(now.id).filter { it.subtitle == (kind != 2) }
            }
            NativeDialog(onDismissRequest = { trackPicker = 0 }, title = { Text(if (kind == 2) "Audio tracks" else "Subtitles") },
                text = {
                    Column(Modifier.heightIn(max = 280.dp).verticalScroll(rememberScrollState())) {
                        if (kind != 2) TextButton(onClick = { model.selectVideoTrack(now.id, kind, 0); trackPicker = 0 }) { Text("Off") }
                        for (track in tracks) TextButton(onClick = { model.selectVideoTrack(now.id, kind, track.id); trackPicker = 0 }) {
                            Text("Track ${track.id}" + if (track.selected) " · selected" else "")
                        }
                    }
                }, confirmButton = { TextButton(onClick = { trackPicker = 0 }) { Text("Close") } })
        }
        if (chooseSpeed) {
            NativeDialog(onDismissRequest = { chooseSpeed = false },
                title = { Text("Playback speed") }, text = {
                    Column {
                        listOf(0.5f, 0.75f, 1f, 1.25f, 1.5f, 1.75f, 2f).forEach { rate ->
                            FilterChip(selected = speed == rate, onClick = {
                                player.playbackParameters = androidx.media3.common.PlaybackParameters(
                                    rate, if (!now.video || state.videoPitchCorrection) 1f else rate)
                                chooseSpeed = false
                            }, label = { Text("×$rate") })
                        }
                    }
                }, confirmButton = { TextButton(onClick = { chooseSpeed = false }) { Text("Close") } })
        }
        if (!now.video) {
            val audioSession by AudioSessions.id.collectAsStateWithLifecycle()
            PlaybackPanels(now, position.toLong(), audioSession, playing, state, model)
        }
    }
}

@Composable
private fun Settings(state: Screen, model: AuralisModel, updates: NativeUpdates, switchMode: () -> Unit, close: () -> Unit, openAccount: () -> Unit) {
    var syncDialog by androidx.compose.runtime.remember { mutableStateOf(false) }
    if (syncDialog) {
        var origin by androidx.compose.runtime.remember { mutableStateOf("") }
        var username by androidx.compose.runtime.remember { mutableStateOf("") }
        var password by androidx.compose.runtime.remember { mutableStateOf("") }
        NativeDialog(onDismissRequest = { syncDialog = false }, title = { Text("Connect Online Sync") },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    OutlinedTextField(origin, { origin = it }, label = { Text("Worker HTTPS URL") }, singleLine = true)
                    OutlinedTextField(username, { username = it }, label = { Text("Username") }, singleLine = true)
                    OutlinedTextField(password, { password = it }, label = { Text("Password") },
                        singleLine = true, visualTransformation = PasswordVisualTransformation())
                }
            }, confirmButton = {
                TextButton(onClick = { model.sync(origin, username, password); syncDialog = false },
                    enabled = origin.isNotBlank() && username.isNotBlank() && password.isNotEmpty()) { Text("Connect") }
            }, dismissButton = { TextButton(onClick = { syncDialog = false }) { Text("Cancel") } })
    }
    var encryptedAction by androidx.compose.runtime.remember { mutableStateOf<String?>(null) }
    var encryptedPassword by androidx.compose.runtime.remember { mutableStateOf("") }
    val exportEncrypted = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/json")) { file ->
        val password = encryptedPassword
        encryptedPassword = ""
        if (file != null && password.isNotEmpty()) model.exportEncryptedAccount(file, password)
    }
    val importEncrypted = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { file ->
        val password = encryptedPassword
        encryptedPassword = ""
        if (file != null && password.isNotEmpty()) model.restoreEncryptedAccount(file, password)
    }
    encryptedAction?.let { action ->
        var password by androidx.compose.runtime.remember { mutableStateOf("") }
        NativeDialog(onDismissRequest = { encryptedAction = null }, title = { Text("$action encrypted account") },
            text = {
                OutlinedTextField(password, { password = it }, label = { Text("Backup password") },
                    singleLine = true, visualTransformation = PasswordVisualTransformation())
            }, confirmButton = {
                TextButton(onClick = {
                    encryptedPassword = password
                    encryptedAction = null
                    if (action == "Export") exportEncrypted.launch("Auralis-encrypted-account.json")
                    else importEncrypted.launch(arrayOf("application/json", "text/plain", "application/octet-stream"))
                }, enabled = password.length in (if (action == "Export") 10 else 1)..1024) { Text(action) }
            }, dismissButton = { TextButton(onClick = { encryptedAction = null }) { Text("Cancel") } })
    }
    val status by updates.status.collectAsStateWithLifecycle()
    val scope = androidx.compose.runtime.rememberCoroutineScope()
    var download by androidx.compose.runtime.remember { mutableStateOf<kotlinx.coroutines.Job?>(null) }
    val exportBackup = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/json")) {
        it?.let { destination -> model.exportBackup(destination, video = false) }
    }
    var exportingAccount by androidx.compose.runtime.saveable.rememberSaveable { mutableStateOf<String?>(null) }
    val exportVideoHistory = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/json")) {
        val account = exportingAccount
        exportingAccount = null
        if (it != null && account != null) model.exportBackup(it, video = true, expectedAccount = account)
    }
    var collectionAccount by androidx.compose.runtime.saveable.rememberSaveable { mutableStateOf<String?>(null) }
    val exportCollections = rememberLauncherForActivityResult(ActivityResultContracts.CreateDocument("application/json")) { file ->
        val account = collectionAccount
        collectionAccount = null
        if (file != null && account != null) model.exportMusicCollections(file, account)
    }
    val importCollections = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { file ->
        val account = collectionAccount
        collectionAccount = null
        if (file != null && account != null) model.changeMusicCollections(file, account)
    }
    val migrateFlutter = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) {
        it?.let(model::migrateFlutterData)
    }
    val restoreBackup = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) {
        it?.let(model::restorePreferences)
    }
    val importVideoHistory = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) {
        it?.let(model::importVideoHistory)
    }
    var category by rememberSaveable { mutableStateOf<String?>(null) }
    BackHandler { if (category != null) category = null else close() }
    var settingsSearch by rememberSaveable { mutableStateOf("") }
    val categories = listOf(
        Triple("Music playback", "Crossfade and repeat", "automix audio queue song"),
        Triple("Video player", "Autoplay, gestures and controls", "picture in picture pip preload next episode seek speed subtitles volume brightness snapshot gpu renderer refresh rate double tap touch shortcuts sensitivity zones swipe zoom space hold hide boost keyboard bindings command mpv decoder diagnostics"),
        Triple("Library", "Scrolling, sort orders and title metadata", "horizontal vertical scroll alphabetical newest episodes most played sorting tmdb movie tv api token"),
        Triple("Lyrics & translation", "Sources, languages and DeepL", "lyrics management fallback translator usage google mymemory lrclib api key"),
        Triple("Appearance & startup", "Navigation, animations and startup view", "theme interface corners radius reduced motion access accessibility switch music video"),
        Triple("Accounts & sync", "Telegram, cloud sync and sign-in", "privacy security logout worker cloudflare turso password device protection deploy proxy mtproto"),
        Triple("Listen Together", "Telegram bot and track delivery", "rooms music invite bot token"),
        Triple("Storage & backup", "Caches, backups and activity", "data space cache management clear delete export restore stats watch history listening watching"),
        Triple("About & updates", "App version, releases and licenses", "download install version changelog what’s new setup wizard automatic"),
    )
    val matches = categories.filter { item ->
        settingsSearch.trim().split(Regex("\\s+")).all { term -> "${item.first} ${item.second} ${item.third}".contains(term,true) }
    }
    val scroll = rememberScrollState()
    val entryOffset = remember(category, state.reducedMotion) { Animatable(if (state.reducedMotion) 0f else 8f) }
    LaunchedEffect(category, state.reducedMotion) {
        scroll.scrollTo(0)
        entryOffset.animateTo(0f, tween(if (state.reducedMotion) 0 else 150, easing = CubicBezierEasing(.33f, 1f, .68f, 1f)))
    }
    Column(Modifier.fillMaxHeight().widthIn(max = if (category == null) 1000.dp else 760.dp).fillMaxWidth().graphicsLayer { translationY = entryOffset.value.dp.toPx() }.verticalScroll(scroll).padding(start = 16.dp, end = 16.dp, top = 28.dp, bottom = 16.dp),
        verticalArrangement = Arrangement.spacedBy(5.dp)) {
        Row(Modifier.padding(start = 4.dp, bottom = 18.dp), verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            FilledTonalIconButton(onClick = { if (category == null) close() else category = null },
                colors = androidx.compose.material3.IconButtonDefaults.filledTonalIconButtonColors(
                    containerColor = MaterialTheme.colorScheme.primaryContainer, contentColor = MaterialTheme.colorScheme.onPrimaryContainer)) {
                Icon(nativeMaterialPainter(R.drawable.native_back), if (category == null) "Back" else "Back to Settings", Modifier.size(20.dp))
            }
            Column {
                Text(if (category != null) "Settings" else if (state.selection.source.video) "Video" else "Music",
                    color = MaterialTheme.colorScheme.primary, style = MaterialTheme.typography.labelMedium)
                Text(category ?: "Settings", style = MaterialTheme.typography.headlineSmall, fontWeight = FontWeight.Bold, letterSpacing = (-.35).sp)
            }
        }
        if (category == null) {
            val searchColors = MaterialTheme.colorScheme
            BasicTextField(settingsSearch, { settingsSearch = it.take(100) }, singleLine = true,
                modifier = Modifier.fillMaxWidth().clip(RoundedCornerShape(17.dp)).background(searchColors.surfaceContainerHigh),
                textStyle = MaterialTheme.typography.bodyLarge.copy(color = searchColors.onSurface),
                cursorBrush = SolidColor(searchColors.primary),
                keyboardOptions = KeyboardOptions(imeAction = androidx.compose.ui.text.input.ImeAction.Search),
                keyboardActions = androidx.compose.foundation.text.KeyboardActions(onSearch = { if (matches.size == 1) category = matches.first().first }),
                decorationBox = { field ->
                    Row(Modifier.fillMaxWidth().heightIn(min = 48.dp).padding(horizontal = 10.dp), verticalAlignment = Alignment.CenterVertically) {
                        Icon(nativeMaterialPainter(R.drawable.native_pref_search), null, Modifier.size(21.dp), tint = searchColors.primary)
                        Spacer(Modifier.width(12.dp))
                        Box(Modifier.weight(1f)) {
                            if (settingsSearch.isEmpty()) Text("Search settings", color = searchColors.onSurfaceVariant, style = MaterialTheme.typography.bodyLarge)
                            field()
                        }
                        if (settingsSearch.isNotEmpty()) IconButton(onClick = { settingsSearch = "" }, modifier = Modifier.size(36.dp)) {
                            Icon(nativeMaterialPainter("close_rounded", R.drawable.native_back), "Clear settings search")
                        }
                    }
                })
            val groups = listOf("Playback & library" to listOf("Music playback","Video player","Library","Lyrics & translation"),
                "App & accounts" to listOf("Appearance & startup","Accounts & sync","Listen Together"),
                "Storage & support" to listOf("Storage & backup","About & updates"))
            BoxWithConstraints(Modifier.fillMaxWidth()) {
                val columns = if (maxWidth >= 720.dp) 2 else 1
                Column(verticalArrangement = Arrangement.spacedBy(5.dp)) {
                    groups.forEach { (heading, keys) ->
                        val groupMatches = keys.mapNotNull { key -> matches.firstOrNull { it.first == key } }
                        if (groupMatches.isNotEmpty()) {
                            Text(heading, Modifier.padding(start = 4.dp, top = 13.dp, bottom = 7.dp),
                                style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.primary, fontWeight = FontWeight.Bold)
                            groupMatches.chunked(columns).forEach { row ->
                                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                                    row.forEach { (title, desc, _) ->
                                        Box(Modifier.weight(1f)) { NativePreferenceTile(title, desc) { category = title } }
                                    }
                                    if (row.size < columns) Spacer(Modifier.weight(1f))
                                }
                            }
                        }
                    }
                }
            }
            if (matches.isEmpty()) {
                NativePreferenceSection("No matching settings")
                Text("Try a term like autoplay, lyrics or backups.", style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
        }
        if (category == "Music playback") {
        NativePreferenceSection("Queue behavior")
        NativePreferenceSwitch("AutoMix crossfade", state.autoMix, model::autoMix, "Crossfade compatible downloaded tracks.")
        NativePreferenceChoice("Music repeat", state.repeat, listOf("off","all","one"),
            { when (it) { "all" -> "Repeat queue"; "one" -> "Repeat one track"; else -> "Off" } }, model::repeat)
        NativePreferenceSection("Audio processing")
        Text("Playback volume", style = MaterialTheme.typography.titleMedium)
        Slider(value = state.volume, onValueChange = model::volume, onValueChangeFinished = model::persistVolume)
        AudioProcessingSettings(state, model)
        }
        if (category == "Video player") {
        NativePreferenceSection("Playback")
        NativePreferenceSwitch("Play opened videos automatically", state.videoAutoplay, model::videoAutoplay)
        NativePreferenceSwitch("Advance after a video ends", state.videoAutoAdvance, model::videoAutoAdvance)
        NativePreferenceSwitch("Preload next video", state.preloadVideo, model::preloadVideo)
        NativePreferenceSwitch("Preserve pitch when changing speed", state.videoPitchCorrection, model::videoPitchCorrection)
        NativePreferenceSwitch("Automatically skip saved video segments", state.videoAutoSkip, model::videoAutoSkip)
        Text("Video seek step")
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
            listOf(5, 10, 15, 30).forEach { seconds ->
                FilterChip(state.videoSeekSeconds == seconds, onClick = { model.videoSeekSeconds(seconds) },
                    label = { Text("$seconds s") })
            }
        }
        Text("Default video speed · ×${state.defaultVideoSpeed}")
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
            TextButton(onClick = { model.defaultVideoSpeed((state.defaultVideoSpeed - .25f).coerceAtLeast(.25f)) },
                enabled = state.defaultVideoSpeed > .25f) { Text("Slower") }
            TextButton(onClick = { model.defaultVideoSpeed((state.defaultVideoSpeed + .25f).coerceAtMost(4f)) },
                enabled = state.defaultVideoSpeed < 4f) { Text("Faster") }
            TextButton(onClick = { model.defaultVideoSpeed(1f) }) { Text("Reset") }
        }
        VideoPresentationSettings(state, model)
        }
        if (category == "Library") {
        NativePreferenceSection("Sorting")
        val sorts = listOf("title","artist","newest","oldest","duration","mostPlayed")
        val sortLabel: (String) -> String = { if (it == "mostPlayed") "Most played" else it.replaceFirstChar(Char::uppercase) }
        NativePreferenceChoice("Music library order", state.musicOrder, sorts, sortLabel) { model.changeLibraryOrder(it, false) }
        NativePreferenceChoice("Video library order", state.videoOrder, sorts.dropLast(1), sortLabel) { model.changeLibraryOrder(it, true) }
        NativePreferenceSection("Movie and TV metadata")
        if (state.now == null) Text("Play media to edit its information or artwork.")
        state.now?.let { item ->
            MediaMetadataSettings(state, model, item)
            var artworkItem by androidx.compose.runtime.remember { mutableStateOf<NowPlaying?>(null) }
            val chooseArtwork = rememberLauncherForActivityResult(ActivityResultContracts.OpenDocument()) { file ->
                val selected = artworkItem
                artworkItem = null
                if (file != null && selected != null) model.changeArtwork(file, selected)
            }
            TextButton(onClick = {
                artworkItem = item
                chooseArtwork.launch(arrayOf("image/jpeg", "image/png"))
            }) { Text("Set artwork for current media") }
            if (state.customArtwork) TextButton(onClick = { model.changeArtwork(null, item) }) {
                Text("Remove custom artwork")
            }
        }
        }
        if (category == "Appearance & startup") {
        NativePreferenceSection("Startup & interface")
        NativePreferenceChoice("Default interface", state.startInVideo, listOf(false,true), { if (it) "Video" else "Music" }, model::startInVideo)
        NativePreferenceTile(if (state.selection.source.video) "Switch to Music now" else "Switch to Video now", "") { switchMode() }
        NativePreferenceSection("Navigation")
        NativePreferenceChoice("Navigation style", state.navigationStyle, listOf("classic","expressive","fullWidth"),
            { when (it) { "classic" -> "Classic"; "expressive" -> "Expressive"; else -> "Full width" } }, model::navigationStyle)
        if (state.navigationStyle != "fullWidth") {
            Text("Navigation corner radius · ${state.navigationRadius.toInt()} dp")
            var radius by remember(state.navigationRadius) { mutableFloatStateOf(state.navigationRadius) }
            Slider(radius, { radius = it }, onValueChangeFinished = { model.navigationRadius(radius) }, valueRange = 0f..40f, steps = 7)
        }
        NativePreferenceSection("Accessibility")
        NativePreferenceSwitch("Reduce animations", state.reducedMotion, model::reducedMotion, "Use simpler transitions and less motion on this device.")
        VisualizerSettings(state, model)
        }
        if (category == "Lyrics & translation") {
        NativePreferenceSection("Lyrics management")
        NativePreferenceSwitch("Look up lyrics when the panel opens", state.automaticLyrics, model::automaticLyrics)
        NativePreferenceChoice("Primary lyrics source", state.lyricsFirst, LyricSource.entries, { it.label }, model::lyricsFirst)
        NativePreferenceChoice("Fallback lyrics source", state.lyricsFallback, listOf(null) + LyricSource.entries, { it?.label ?: "None" }, model::lyricsFallback)
        var directionPicker by remember { mutableStateOf(false) }
        NativePreferenceTile("Direction",nativeDirectionLabel(state.translationDirection)) { directionPicker = true }
        if (directionPicker) NativeTranslationDirection(state.translationDirection,{ directionPicker = false }) { value -> directionPicker = false; model.translationDirection(value) }
        NativePreferenceChoice("Preferred translation provider", state.translationFirst, LyricTranslator.entries, { it?.label ?: "None" }) { it?.let(model::translationFirst) }
        }
        if (category == "Accounts & sync") {
        NativePreferenceSection("Telegram account")
        NativePreferenceTile(if (state.authorization == "authorizationStateReady") "Telegram connected" else "Connect Telegram",
            if (state.authorization == "authorizationStateReady") "Manage account" else "Browse and play media from your channels", openAccount)
        NativePreferenceSection("Online Sync")
        Text("Online Sync", style = MaterialTheme.typography.titleMedium)
        if (state.syncUser == null) {
            TextButton(onClick = { syncDialog = true }, enabled = state.task == null) { Text("Connect Online Sync") }
        } else {
            Text(state.syncUser)
            ProviderCredentialSync(model, state.task == null)
            TextButton(onClick = { model.sync() }, enabled = state.task == null) { Text("Merge settings now") }
            TextButton(onClick = { model.sync(logout = true) }, enabled = state.task == null) { Text("Sign out of sync") }
        }
        }
        if (category == "Listen Together") {
        ListenTogetherSettings(state, model)
        }
        if (category == "Storage & backup") {
        if (model.currentTelegramAccount() != null) NativePreferenceTile("Recover legacy downloads", "") { model.recoverOfflineDownloads() }
        NativePreferenceSection("Activity")
        ActivitySummary(state.authorization == "authorizationStateReady")
        NativePreferenceSection("Backups")
        Text("Backup", style = MaterialTheme.typography.titleMedium)
        TextButton(onClick = { encryptedAction = "Export" },
            enabled = state.task == null && state.authorization == "authorizationStateReady") {
            Text("Export encrypted account")
        }
        TextButton(onClick = { encryptedAction = "Restore" }, enabled = state.task == null) {
            Text("Restore encrypted account")
        }
        if (model.hasInstalledFlutterData()) {
            TextButton(onClick = model::migrateInstalledFlutterData, enabled = state.task == null) {
                Text("Import installed Flutter settings")
            }
        }
        TextButton(onClick = { migrateFlutter.launch(arrayOf("application/json", "text/plain", "application/octet-stream")) },
            enabled = state.task == null) { Text("Import Flutter backup or settings.json") }
        TextButton(onClick = model::undoAccountArtifacts, enabled = state.task == null) {
            Text("Undo account media import")
        }
        TextButton(onClick = { exportBackup.launch("Auralis-preferences.json") }, enabled = state.task == null) {
            Text("Export preferences")
        }
        TextButton(onClick = { restoreBackup.launch(arrayOf("application/json", "text/plain", "application/octet-stream")) },
            enabled = state.task == null) { Text("Restore preferences") }

        TextButton(onClick = model::undoPreferenceRestore, enabled = state.task == null) {
            Text("Undo last preference restore")
        }

        TextButton(onClick = {
            exportingAccount = model.currentTelegramAccount()
            if (exportingAccount != null) exportVideoHistory.launch("Auralis-video-history.json")
        }, enabled = state.task == null && state.authorization == "authorizationStateReady") {
            Text("Export Telegram video history")
        }

        TextButton(onClick = { importVideoHistory.launch(arrayOf("application/json", "text/plain", "application/octet-stream")) },
            enabled = state.task == null && state.authorization == "authorizationStateReady") {
            Text("Import Telegram video history into this account")
        }
        TextButton(onClick = model::undoVideoHistoryImport,
            enabled = state.task == null && state.authorization == "authorizationStateReady") {
            Text("Undo last video history import")
        }

        val canBackUpCollections = state.task == null && state.authorization == "authorizationStateReady"
        TextButton(onClick = {
            collectionAccount = model.currentTelegramAccount()
            if (collectionAccount != null) exportCollections.launch("Auralis-music-collections.json")
        }, enabled = canBackUpCollections) { Text("Export playlists and favorites") }
        TextButton(onClick = {
            collectionAccount = model.currentTelegramAccount()
            if (collectionAccount != null) importCollections.launch(arrayOf("application/json", "text/plain", "application/octet-stream"))
        }, enabled = canBackUpCollections) { Text("Merge playlists and favorites") }
        TextButton(onClick = { model.currentTelegramAccount()?.let { model.changeMusicCollections(null, it) } },
            enabled = canBackUpCollections) { Text("Undo last playlists and favorites import") }

        }
        if (category == "About & updates") {
            Text("Auralis ${BuildConfig.VERSION_NAME}", style = MaterialTheme.typography.titleLarge)
            Text("AGPL-3.0-or-later", color = MaterialTheme.colorScheme.onSurfaceVariant)
        }
        if (category == "About & updates" && !BuildConfig.DEBUG) {
            HorizontalDivider()
            Text("Updates", style = MaterialTheme.typography.titleMedium)
            FilterChip(selected = state.automaticUpdates, onClick = { model.automaticUpdates(!state.automaticUpdates) },
                label = { Text("Check automatically") })
            TextButton(enabled = !status.busy, onClick = { scope.launch { updates.check(manual = true) } }) {
                Text("Check for updates")
            }
            if (status.text.isNotEmpty()) Text(status.text)
            val percent = status.downloadPercent
            if (percent != null) {
                LinearProgressIndicator(progress = { percent / 100f }, modifier = Modifier.fillMaxWidth())
                Text("$percent%")
                TextButton(onClick = { download?.cancel() }) { Text("Cancel download") }
            } else {
                status.release?.let {
                    Button(enabled = !status.busy, onClick = { download = scope.launch { updates.install() } }) {
                        Text("Download and install ${it.version}")
                    }
                }
            }
        }
    }
}


@Composable
private fun VideoPresentationSettings(state: Screen, model: AuralisModel) {
    val settings = state.videoPresentation
    var edit by rememberSaveable { mutableStateOf(false) }
    var advanced by rememberSaveable { mutableStateOf(false) }
    TextButton(onClick = { advanced = true }) { Text("Advanced video settings") }
    if (advanced) {
        val settings = state.videoTools.optJSONObject("settings") ?: org.json.JSONObject()
        var mpv by rememberSaveable { mutableStateOf(settings.optString("mpvConfig")) }
        var input by rememberSaveable { mutableStateOf(settings.optString("inputConfig")) }
        var commands by rememberSaveable { mutableStateOf(settings.optJSONObject("commands")?.toString(2) ?: "{}") }
        var invalid by rememberSaveable { mutableStateOf(false) }
        NativeDialog(onDismissRequest = { advanced = false }, title = { Text("Advanced video settings") }, text = {
            Column(Modifier.heightIn(max = 440.dp).verticalScroll(rememberScrollState())) {
                OutlinedTextField(mpv, { mpv = it }, label = { Text("mpv.conf") }, supportingText = { Text("Playback options in key=value form") })
                OutlinedTextField(input, { input = it }, label = { Text("input.conf") }, supportingText = { Text("Key and playback command on each line") })
                OutlinedTextField(commands, { commands = it; invalid = false }, label = { Text("Custom buttons JSON") },
                    supportingText = { Text(if (invalid) "Enter a JSON object." else "Example: {\"customOne\":{\"label\":\"Next frame\",\"args\":[\"frame-step\"]}}") })
            }
        }, confirmButton = {
            TextButton(enabled = state.task == null, onClick = {
                val buttons = runCatching { org.json.JSONObject(commands) }.getOrNull()
                if (buttons == null) invalid = true
                else {
                    model.saveVideoTools(org.json.JSONObject().put("mpvConfig", mpv).put("inputConfig", input).put("commands", buttons))
                    advanced = false
                }
            }) { Text("Save") }
        }, dismissButton = { TextButton(onClick = { advanced = false }) { Text("Cancel") } })
    }
    TextButton(onClick = { edit = true }) { Text("Player layout and presentation") }
    if (!edit) return
    var wide by rememberSaveable { mutableStateOf(false) }
    var zone by rememberSaveable { mutableStateOf("topEnd") }
    val slot = "${if (wide) "landscape" else "portrait"}:$zone"
    val defaults = when (zone) {
        "topEnd" -> listOf("decoder", "audio", "subtitles")
        "bottomStart" -> listOf("lock", "orientation", "speed")
        "bottomEnd" -> listOf("queue", "zoom", "fullscreen")
        else -> emptyList()
    }
    val raw = settings.optJSONObject("controlLayouts")?.optJSONArray(slot)
    var controls by remember(slot, raw?.toString()) {
        mutableStateOf(raw?.let { List(it.length()) { index -> it.optString(index) } } ?: defaults)
    }
    var showGestures by rememberSaveable { mutableStateOf(false) }
    val options = listOf("audio", "subtitles", "speed", "lock", "orientation", "queue", "zoom", "fullscreen", "screenshot",
        "pip", "skipBack", "skipForward", "skipSegments", "stats", "decoder", "customOne", "customTwo", "customThree")
    NativeDialog(onDismissRequest = { edit = false }, title = { Text("Player layout and presentation") },
        text = {
            Column(Modifier.heightIn(max = 440.dp).verticalScroll(rememberScrollState())) {
                for ((name, label) in listOf("gestures" to "Video gestures", "strictDoubleTap" to "Require double-tap for each seek",
                    "transparentControls" to "Transparent controls", "snapshotSubtitles" to "Include subtitles in saved frames",
                    "background" to "Continue video playback in the background",
                    "gpuNext" to "GPU-next renderer on next open",
                    "matchRefreshRate" to "Match display refresh rate",
                    "autoPip" to "Picture in picture when leaving Auralis")) {
                    val selected = settings.optBoolean(name, name == "gestures")
                    FilterChip(selected, onClick = { model.videoPresentation(name, !selected) }, label = { Text(label) },
                        enabled = state.task == null)
                }
                TextButton(onClick = { showGestures = !showGestures }) { Text("Gesture shortcuts and sensitivity") }
                if (showGestures) {
                    val config = settings.optJSONObject("gestureOptions") ?: org.json.JSONObject()
                    val disabled = config.optJSONArray("disabled")
                    val ignored = (0 until (disabled?.length() ?: 0)).mapNotNull { disabled?.optString(it) }.toSet()
                    NativePreferenceSection("Individual gestures")
                    for ((name, title) in listOf("tapControls" to "Tap to show or hide controls", "seekDoubleTap" to "Double-tap sides to seek",
                        "pauseDoubleTap" to "Double-tap center to play or pause", "swipeSeek" to "Swipe horizontally to seek",
                        "swipeVolume" to "Swipe vertically on the right for volume", "swipeBrightness" to "Swipe vertically on the left for brightness",
                        "pinchZoom" to "Pinch to zoom", "panZoom" to "Drag to pan a zoomed video", "holdSpeed" to "Long-press for temporary speed",
                        "tapTime" to "Tap time to switch elapsed or remaining")) {
                        NativePreferenceSwitch(title,name !in ignored,{ enabled ->
                            if(state.task==null) {
                                val next=if(enabled) ignored-name else ignored+name
                                model.videoPresentation("gestureOptions",org.json.JSONObject(config.toString()).put("disabled",org.json.JSONArray(next.toList())))
                            }
                        })
                    }
                    NativePreferenceSection("Sensitivity & timing")
                    for ((key,title,values) in listOf(
                        Triple("seekZonePercent","Side seek zones",listOf(25,30,36,40)),
                        Triple("swipeSeekSeconds","Swipe seek range",listOf(30,60,120,240,600)),
                        Triple("hideSeconds","Hide controls after",listOf(0,2,4,6,10)))) {
                        val default=when(key){"seekZonePercent"->36;"swipeSeekSeconds"->240;else->4}
                        NativePreferenceChoice(title,config.optInt(key,default),values,{ value -> when(key){
                            "seekZonePercent"->"$value% each side";"swipeSeekSeconds"->"$value seconds per width";else->if(value==0)"Never" else "$value seconds"
                        }}) { value -> if(state.task==null)model.videoPresentation("gestureOptions",org.json.JSONObject(config.toString()).put(key,value)) }
                    }
                    for ((key, title, values) in listOf(
                        Triple("boostRate","Temporary speed",listOf(1.25,1.5,1.75,2.0,2.5,3.0)),
                        Triple("zoomSensitivity","Pinch zoom sensitivity",listOf(.5,1.0,1.5,2.0)),
                        Triple("swipeSensitivity","Volume / brightness sensitivity",listOf(.5,1.0,1.5,2.0)))) {
                        val current=config.optDouble(key,if(key=="boostRate")2.0 else 1.0)
                        NativePreferenceChoice(title,current,values,{"${it}×"}) { value ->
                            if(state.task==null)model.videoPresentation("gestureOptions",org.json.JSONObject(config.toString()).put(key,value))
                        }
                    }
                }
                Text("Ambient frame effect")
                for (mode in listOf("off", "glow", "frame")) {
                    FilterChip(settings.optString("ambientMode", "off") == mode,
                        onClick = { model.videoPresentation("ambientMode", mode) },
                        label = { Text(mode.replaceFirstChar(Char::uppercase)) }, enabled = state.task == null)
                }
                Text("HDR processing on next open")
                for ((profile, label) in listOf("off" to "Automatic", "pq" to "BT.2100 PQ", "hlg" to "BT.2100 HLG",
                    "gamut" to "BT.2020 gamut mapping", "linear" to "Linear HDR")) {
                    FilterChip(settings.optString("hdrProfile", "off") == profile,
                        onClick = { model.videoPresentation("hdrProfile", profile) },
                        label = { Text(label) }, enabled = state.task == null)
                }
                Text("Control animation")
                for (mode in listOf("standard", "scale", "slide", "fade", "elastic")) {
                    FilterChip(settings.optString("animation", "standard") == mode,
                        onClick = { model.videoPresentation("animation", mode) },
                        label = { Text(mode.replaceFirstChar(Char::uppercase)) }, enabled = state.task == null)
                }
                Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
                    FilterChip(!wide, onClick = { wide = false }, label = { Text("Portrait") })
                    FilterChip(wide, onClick = { wide = true }, label = { Text("Landscape") })
                }
                for ((value, label) in listOf("topStart" to "Top left", "topEnd" to "Top right",
                    "bottomStart" to "Bottom left", "bottomEnd" to "Bottom right")) {
                    FilterChip(zone == value, onClick = { zone = value }, label = { Text(label) })
                }
                for ((index, item) in controls.withIndex()) {
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(item, Modifier.weight(1f))
                        TextButton(enabled = index > 0, onClick = {
                            controls = controls.toMutableList().apply {
                                val previous = this[index - 1]
                                this[index - 1] = item
                                this[index] = previous
                            }
                        }) { Text("Move up") }
                        TextButton(onClick = { controls = controls.filter { it != item } }) { Text("Remove") }
                    }
                }
                if (controls.size < (if (zone.startsWith("top")) 3 else 5)) {
                    for (item in options.filterNot(controls::contains)) {
                        TextButton(onClick = { controls = controls + item }) { Text("Add $item") }
                    }
                }
                TextButton(onClick = { controls = defaults }) { Text("Use default layout") }
            }
        }, confirmButton = { TextButton(enabled = state.task == null, onClick = {
            model.videoPresentation("controlLayouts", org.json.JSONArray(controls), slot)
            edit = false
        }) { Text("Save layout") } },
        dismissButton = { TextButton(onClick = { edit = false }) { Text("Close") } })
}

@Composable
private fun LyricChoices(title: String, options: List<LyricSource?>, selected: LyricSource?, choose: (LyricSource?) -> Unit) {
    Text(title)
    LazyRow(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
        items(options) { source ->
            FilterChip(selected = source == selected, onClick = { choose(source) },
                label = { Text(source?.label ?: "Off") })
        }
    }
}

@Composable
private fun ListenTogetherSettings(state: Screen, model: AuralisModel, showHeading: Boolean = true) {
    val navigator = androidx.compose.ui.platform.LocalUriHandler.current
    val clipboard = LocalContext.current.getSystemService(android.content.ClipboardManager::class.java)
    if (showHeading) Text("Listen Together", style = MaterialTheme.typography.titleMedium)
    val room = state.room
    var channelHandle by androidx.compose.runtime.remember { mutableStateOf("") }
    var shareChannel by androidx.compose.runtime.remember { mutableStateOf(false) }
    var configureBot by androidx.compose.runtime.remember { mutableStateOf(false) }
    if (configureBot) {
        var token by androidx.compose.runtime.remember { mutableStateOf("") }
        NativeDialog(onDismissRequest = { configureBot = false }, title = { Text("Room delivery bot") },
            text = {
                Column {
                    Text("Add the bot to the source channel before queuing a song.")
                    OutlinedTextField(token, { token = it }, label = { Text("Bot token") },
                        singleLine = true, visualTransformation = PasswordVisualTransformation())
                }
            }, confirmButton = {
                TextButton(onClick = {
                    model.configureRoomBot(token.trim())
                    token = ""
                    configureBot = false
                }, enabled = token.isNotBlank() && token.length <= 150) { Text("Connect bot") }
            }, dismissButton = { TextButton(onClick = { configureBot = false }) { Text("Cancel") } })
    }
    if (shareChannel) {
        NativeDialog(onDismissRequest = { shareChannel = false }, title = { Text("Queue current song") },
            text = { OutlinedTextField(channelHandle, { channelHandle = it },
                label = { Text("Telegram username or private invite (optional)") }, singleLine = true) },
            confirmButton = {
                TextButton(onClick = {
                    model.room("queue", username = channelHandle.trim().ifBlank { null })
                    shareChannel = false
                    channelHandle = ""
                }) { Text("Queue") }
            }, dismissButton = { TextButton(onClick = { shareChannel = false }) { Text("Cancel") } })
    }
    var participant by androidx.compose.runtime.remember { mutableStateOf<org.json.JSONObject?>(null) }
    var removing by androidx.compose.runtime.remember { mutableStateOf(false) }
    val abilities = listOf("play", "pause", "seek", "skip", "queue")
    participant?.let { target ->
        var selected by androidx.compose.runtime.remember(target) {
            val values = target.getJSONArray("permissions")
            mutableStateOf((0 until values.length()).map(values::getString).toSet())
        }
        NativeDialog(onDismissRequest = { participant = null; removing = false },
            title = { Text(if (removing) "Remove ${target.getString("name")}?" else target.getString("name")) },
            text = {
                if (removing) Text("The participant will leave the room and the invitation link will change.")
                else Column {
                    abilities.forEach { ability ->
                        FilterChip(ability in selected, {
                            selected = if (ability in selected) selected - ability else selected + ability
                        }, label = { Text(ability.replaceFirstChar { it.uppercase() }) })
                    }
                    TextButton(onClick = { removing = true }) { Text("Remove participant") }
                }
            },
            confirmButton = {
                TextButton(onClick = {
                    model.moderateRoom(target.getString("id"), if (removing) null else selected.toList())
                    participant = null
                    removing = false
                }) { Text(if (removing) "Remove" else "Apply") }
            },
            dismissButton = {
                TextButton(onClick = { participant = null; removing = false }) { Text("Cancel") }
            })
    }
    if (room == null) {
        var name by androidx.compose.runtime.remember { mutableStateOf("") }
        var invite by androidx.compose.runtime.remember { mutableStateOf("") }
        if (state.syncUser != null && state.authorization == "authorizationStateReady") {
            OutlinedTextField(name, { name = it }, label = { Text("Display name") }, singleLine = true)
            OutlinedTextField(invite, { invite = it }, label = { Text("Room invitation") }, singleLine = true)
            Row {
                TextButton(onClick = { model.room("create", name) }, enabled = name.isNotBlank()) { Text("Create room") }
                TextButton(onClick = { model.room("join", name, invite) },
                    enabled = name.isNotBlank() && invite.isNotBlank()) { Text("Join room") }
            }
        } else Text("Connect Online Sync and Telegram to join a room.")
    } else if (room.optBoolean("recovering")) {
        Text("Reconnecting to Listen Together…")
    } else {
        if (room.optJSONObject("playback")?.optBoolean("connected") == false) Text("Reconnecting…")
        if (room.optBoolean("private_channel")) {
            TextButton(onClick = { model.joinRoomChannel() }, enabled = state.task == null) {
                Text("Join Telegram channel temporarily")
            }
        }
        (room.opt("channel_link") as? String)?.let { link ->
            TextButton(onClick = { navigator.openUri(link) }) { Text("Open Telegram channel") }
        }
        room.optJSONObject("track")?.let { Text(it.getString("title")) }
        if (room.optBoolean("bot_requested")) Text("Telegram bot delivery requested")
        else if (room.optBoolean("bot_available")) {
            TextButton(onClick = { model.room("request_bot") }) { Text("Request delivery from Telegram bot") }
        }
        TextButton(onClick = {
            clipboard?.setPrimaryClip(android.content.ClipData.newPlainText("Room invitation", room.getString("invite")))
        }) { Text("Copy invitation") }
        val permissions = room.optJSONObject("member")?.optJSONArray("permissions")
        val commands = (0 until (permissions?.length() ?: 0)).map { permissions?.optString(it) }
        Row {
            for ((command, label) in listOf("play" to "Play", "pause" to "Pause", "skip" to "Skip")) {
                if (command in commands) TextButton(onClick = { model.room(command) }) { Text(label) }
            }
        }
        if ("seek" in commands && room.optJSONObject("track") != null) Row {
            TextButton(onClick = { model.room("seek", position = -10_000L) }) { Text("Back 10 s") }
            TextButton(onClick = { model.room("seek", position = 10_000L) }) { Text("Forward 10 s") }
        }
        if (room.optJSONObject("member")?.optBoolean("host") == true) {
            val members = room.optJSONArray("members")
            for (index in 0 until (members?.length() ?: 0)) {
                val member = members?.optJSONObject(index) ?: continue
                if (!member.optBoolean("host")) TextButton(onClick = { participant = member }) {
                    Text("Manage ${member.getString("name")}")
                }
            }
        }
        if ("queue" in commands) {
            val deliveryBot = room.opt("delivery_bot") as? String
            if (deliveryBot == null) {
                TextButton(onClick = { configureBot = true }) { Text("Connect room delivery bot") }
            } else {
                TextButton(onClick = { model.configureRoomBot(null) }) { Text("Disconnect @$deliveryBot") }
            }
            if (state.now?.telegramAccount != null && state.now?.video == false) {
                TextButton(onClick = { shareChannel = true }) { Text("Queue current song") }
            }
        }
        TextButton(onClick = { model.room("leave") }) { Text("Leave room") }
    }
}

@Composable
private fun AudioProcessingSettings(state: Screen, model: AuralisModel) {
    val profile = state.audioProfile ?: return
    val source = profile.toString()
    var editing by androidx.compose.runtime.remember(source) { mutableStateOf(false) }
    TextButton(onClick = { editing = true }) { Text("Audio processing") }
    if (!editing) return
    val original = profile.optJSONArray("gains_db")
    val gains = androidx.compose.runtime.remember(source) {
        androidx.compose.runtime.mutableStateListOf<Float>().apply {
            repeat(5) { add((original?.optInt(it) ?: 0).toFloat()) }
        }
    }
    var preamp by androidx.compose.runtime.remember(source) { mutableFloatStateOf(profile.optInt("preamp_db").toFloat()) }
    var normalization by androidx.compose.runtime.remember(source) { mutableStateOf(profile.optString("normalize")) }
    var limiter by androidx.compose.runtime.remember(source) { mutableStateOf(profile.optBoolean("limit_peaks")) }
    NativeDialog(onDismissRequest = { editing = false }, title = { Text("Audio processing") }, text = {
        Column(Modifier.heightIn(max = 420.dp).verticalScroll(rememberScrollState())) {
            listOf("60 Hz", "250 Hz", "1 kHz", "4 kHz", "12 kHz").forEachIndexed { index, label ->
                Text("$label · ${gains[index].toInt()} dB")
                Slider(gains[index], { gains[index] = it }, valueRange = -12f..12f, steps = 23)
            }
            Text("Preamp · ${preamp.toInt()} dB")
            Slider(preamp, { preamp = it }, valueRange = -18f..6f, steps = 23)
            Row { listOf("off", "track", "album").forEach { mode ->
                FilterChip(normalization == mode, onClick = { normalization = mode }, label = { Text(mode) })
            } }
            FilterChip(limiter, onClick = { limiter = !limiter }, label = { Text("Peak limiter") })
        }
    }, confirmButton = {
        TextButton(onClick = {
            model.setAudioProfile(json("gains_db" to org.json.JSONArray(gains.map { it.toInt() }),
                "preamp_db" to preamp.toInt(), "normalize" to normalization, "limit_peaks" to limiter))
            editing = false
        }) { Text("Apply") }
    }, dismissButton = { TextButton(onClick = { editing = false }) { Text("Cancel") } })
}

@Composable
private fun MediaMetadataSettings(state: Screen, model: AuralisModel, item: NowPlaying) {
    var editing by androidx.compose.runtime.remember(item.id) { mutableStateOf(false) }
    TextButton(onClick = { editing = true }) { Text("Edit current media details") }
    if (!editing) return
    var title by androidx.compose.runtime.remember(item.id) { mutableStateOf(state.metadata?.optString("title") ?: item.track.title) }
    var year by androidx.compose.runtime.remember(item.id) { mutableStateOf((state.metadata?.opt("year") as? Number)?.toString().orEmpty()) }
    var token by androidx.compose.runtime.remember(item.id) { mutableStateOf("") }
    var rememberToken by androidx.compose.runtime.remember(item.id) { mutableStateOf(false) }
    var unlockToken by androidx.compose.runtime.remember(item.id) { mutableStateOf(false) }
    NativeDialog(onDismissRequest = { editing = false }, title = { Text("Media details") }, text = {
        Column(Modifier.heightIn(max = 420.dp).verticalScroll(rememberScrollState())) {
            OutlinedTextField(title, { title = it }, label = { Text("Title") }, singleLine = true)
            OutlinedTextField(year, { year = it }, label = { Text("Release year") }, singleLine = true)
            if (item.video) {
                OutlinedTextField(token, { token = it }, label = { Text("TMDB read token") },
                    visualTransformation = PasswordVisualTransformation(), singleLine = true)
                FilterChip(rememberToken, onClick = { rememberToken = !rememberToken },
                    label = { Text("Remember token for automatic artwork") })
                if (state.syncUser != null) {
                    TextButton(onClick = { unlockToken = true }, enabled = state.task == null) {
                        Text("Use synced TMDB token")
                    }
                }
                TextButton(onClick = { model.forgetTmdbToken() }, enabled = state.task == null) {
                    Text("Forget saved TMDB token")
                }
                TextButton(onClick = {
                    model.findMetadata(item, title, year.toIntOrNull(), token, rememberToken)
                    token = ""
                }, enabled = state.task == null && title.isNotBlank()) { Text("Search TMDB") }
                state.metadataMatches.forEach { candidate ->
                    val record = candidate.getJSONObject("record")
                    TextButton(onClick = { model.setMetadata(item, record); editing = false }, enabled = state.task == null) {
                        Text(listOfNotNull(record.getString("title"), (record.opt("year") as? Number)?.toString()).joinToString(" · "))
                    }
                }
            }
            if (state.metadata != null) TextButton(onClick = { model.setMetadata(item, null); editing = false }) {
                Text("Clear override")
            }
        }
    }, confirmButton = {
        TextButton(onClick = {
            model.setMetadata(item, json("title" to title.trim(), "year" to year.toIntOrNull()))
            editing = false
        }, enabled = state.task == null && title.isNotBlank()) { Text("Save title") }
    }, dismissButton = { TextButton(onClick = { editing = false }) { Text("Cancel") } })
    if (unlockToken) {
        var passphrase by androidx.compose.runtime.remember { mutableStateOf("") }
        NativeDialog(onDismissRequest = { unlockToken = false }, title = { Text("Unlock synced TMDB token") },
            text = { OutlinedTextField(passphrase, { passphrase = it }, label = { Text("Sync passphrase") },
                visualTransformation = PasswordVisualTransformation(), singleLine = true) },
            confirmButton = {
                TextButton(onClick = {
                    model.loadSyncedTmdb(passphrase)
                    passphrase = ""
                    unlockToken = false
                }, enabled = passphrase.length in 1..1024) { Text("Unlock") }
            }, dismissButton = { TextButton(onClick = { unlockToken = false }) { Text("Cancel") } })
    }
}

@Composable
private fun ProviderCredentialSync(model: AuralisModel, enabled: Boolean) {
    var open by androidx.compose.runtime.remember { mutableStateOf(false) }
    TextButton(onClick = { open = true }, enabled = enabled) { Text("Sync provider credential") }
    if (!open) return
    var deepL by androidx.compose.runtime.remember { mutableStateOf(true) }
    var credential by androidx.compose.runtime.remember { mutableStateOf("") }
    var passphrase by androidx.compose.runtime.remember { mutableStateOf("") }
    NativeDialog(onDismissRequest = { open = false }, title = { Text("Sync provider credential") },
        text = {
            Column {
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    FilterChip(deepL, onClick = { deepL = true; credential = "" }, label = { Text("DeepL") })
                    FilterChip(!deepL, onClick = { deepL = false; credential = "" }, label = { Text("TMDB") })
                }
                OutlinedTextField(credential, { credential = it }, singleLine = true,
                    label = { Text(if (deepL) "DeepL API key" else "TMDB read token") },
                    visualTransformation = PasswordVisualTransformation())
                OutlinedTextField(passphrase, { passphrase = it }, singleLine = true,
                    label = { Text("Existing sync passphrase") }, visualTransformation = PasswordVisualTransformation())
            }
        },
        confirmButton = {
            TextButton(onClick = {
                model.publishProvider(if (deepL) "deep_l" else "tmdb", credential.trim(), passphrase)
                credential = ""
                passphrase = ""
                open = false
            }, enabled = credential.isNotBlank() && passphrase.length in 1..1024) { Text("Encrypt and queue") }
        },
        dismissButton = { TextButton(onClick = { open = false }) { Text("Cancel") } })
}


@Composable
private fun VisualizerSettings(state: Screen, model: AuralisModel) {
    Text("Visualizer", style = MaterialTheme.typography.titleMedium)
    val settings = listOf(
        Triple("spectrum", "Spectrum style", listOf("line", "bars", "radial", "fine", "wide", "led",
            "outline", "glow", "mirror", "wave", "ridge", "halo", "inward")),
        Triple("palette", "Palette", listOf("prism", "classic", "steelblue", "aurora", "sunset", "ember",
            "glacier", "orchid", "mint", "neon", "sakura", "marine", "sand")),
        Triple("fps", "Frame rate", listOf(20, 23, 29, 30, 60, 90, 100, 120, 144)),
    )
    for ((key, label, options) in settings) {
        var expanded by remember { mutableStateOf(false) }
        val current = when (key) {
            "spectrum" -> state.spectrum
            "palette" -> state.spectrumPalette
            else -> "${state.visualizerFps} FPS"
        }
        Box {
            TextButton(onClick = { expanded = true }) { Text("$label · $current") }
            DropdownMenu(expanded = expanded, onDismissRequest = { expanded = false }) {
                for (option in options) {
                    DropdownMenuItem(text = { Text(option.toString()) }, onClick = {
                        model.visualizerPreference(key, option)
                        expanded = false
                    })
                }
            }
        }
    }
    FilterChip(state.visualizerMotion, onClick = { model.visualizerPreference("songMotion", !state.visualizerMotion) },
        label = { Text("Animate waveform while playing") })
}
