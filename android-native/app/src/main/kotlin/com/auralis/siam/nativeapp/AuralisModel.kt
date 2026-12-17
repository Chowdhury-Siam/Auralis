package com.auralis.siam.nativeapp

import android.app.Application
import com.auralis.siam.BuildConfig
import android.net.Uri
import androidx.lifecycle.AndroidViewModel
import androidx.lifecycle.viewModelScope
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import app.auralis.core.AuralisSession
import app.auralis.core.MediaRepository
import org.json.JSONObject

internal data class Selection(val source: Source = Source.Music, val channel: Long? = null,
                              val search: String = "", val sort: String = "title",
                              val singleSeries: Boolean = false, val edition: Int? = null,
                              val view: MusicView = MusicView.Songs, val artist: String? = null,
                              val album: String? = null, val playlist: String? = null,
                              val mixed: Boolean = false, val collection: VideoGroup? = null, val showHidden: Boolean = false,
                              val providerProjection: String? = null)
internal data class NowPlaying(
    val id: Long, val uri: Uri, val track: Track, val video: Boolean, val resumeMs: Long = 0,
    val telegramAccount: String? = null, val startPaused: Boolean = false, val mixedFrom: Long? = null,
)
internal data class Screen(
    val selection: Selection = Selection(),
    val musicOrder: String = "title", val videoOrder: String = "title",
    val page: Page = Page(0, null, emptyList()),
    val pageAccount: String? = null,
    val offset: Int = 0, val indexed: List<Channel> = emptyList(), val available: List<Channel> = emptyList(),
    val folder: String? = null, val authorization: String = "disconnected",
    val task: String? = null, val error: String? = null, val notice: String? = null,
    val volume: Float = .70f, val repeat: String = "off",
    val now: NowPlaying? = null, val proxyIssue: Boolean = false, val shuffled: Boolean = false,
    val offlineDownload: OfflineDownload? = null,
    val authError: String? = null, val qrLink: String? = null, val playlists: List<String> = emptyList(),
    val automaticUpdates: Boolean = false, val savedQueue: Boolean = false,
    val reducedMotion: Boolean = false, val preloadVideo: Boolean = true, val autoMix: Boolean = false,
    val navigationStyle: String = "fullWidth", val navigationRadius: Float = 28f,
    val spectrum: String = "line", val spectrumPalette: String = "prism", val visualizerFps: Int = 30,
    val visualizerMotion: Boolean = true, val visualizerSettings: JSONObject = JSONObject(),
    val startInVideo: Boolean = false, val videoAutoplay: Boolean = true, val videoAutoAdvance: Boolean = true,
    val videoAutoSkip: Boolean = false,
    val videoPitchCorrection: Boolean = true, val videoSeekSeconds: Int = 10, val defaultVideoSpeed: Float = 1f,
    val videoTimeline: JSONObject? = null, val videoPresentation: JSONObject = JSONObject(), val videoTools: JSONObject = JSONObject(),
    val automaticLyrics: Boolean = true,
    val lyricsFirst: LyricSource = LyricSource.Lrclib,
    val lyricsFallback: LyricSource? = LyricSource.LyricsOvh,
    val translationFirst: LyricTranslator? = LyricTranslator.Google,
    val translationDirection: String = "japaneseEnglish",
    val syncUser: String? = null,
    val room: JSONObject? = null,
    val hiddenRoomPlayer: Long? = null,
    val audioProfile: JSONObject? = null,
    val artwork: String? = null,
    val customArtwork: Boolean = false,
    val metadata: JSONObject? = null,
    val metadataMatches: List<JSONObject> = emptyList(),
)

internal class AuralisModel(app: Application) : AndroidViewModel(app) {
    private val runtime = (app as NativeApplication).runtime
    private val library = runtime.library

    fun videoSurface(surface: android.view.Surface?, previous: android.view.Surface? = null) {
        if (previous == null) runtime.videoSurface.value = surface
        else runtime.videoSurface.compareAndSet(previous, surface)
    }
    val screen = MutableStateFlow(Screen())
    private val io = Dispatchers.IO.limitedParallelism(1)
    private var shared: AuralisSession? = null
    private var telegram: Telegram? = null
    private var browseJob: Job? = null
    private var actionJob: Job? = null
    private val roomLock = kotlinx.coroutines.sync.Mutex()
    private var roomMedia: String? = null
    private var roomPlayer: Long? = null
    private var roomEnded: String? = null
    private var roomMediaRetry: Pair<String, Long>? = null
    private val syncLock = kotlinx.coroutines.sync.Mutex()

    init {
        runAction("Opening library") {
            val (session, client) = runtime.initialize()
            shared = session
            telegram = client
            viewModelScope.launch {
                runtime.now.collectLatest { value ->
                    screen.update { it.copy(now = value, hiddenRoomPlayer = it.hiddenRoomPlayer?.takeIf { id -> id == value?.id }, notice = if (value != null && it.notice == "Queue dismissed") null else it.notice, artwork = null, customArtwork = false, metadata = null, metadataMatches = emptyList(), videoTimeline = null) }
                    if (value != null) {
                        readArtwork(value)
                        readMetadata(value)
                        if (value.video) {
                            readVideoTimeline(value)
                            reconcileMetadata(value)
                        }
                    }
                }
            }
            viewModelScope.launch { runtime.savedQueue.collect { value -> screen.update { it.copy(savedQueue = value) } } }
            viewModelScope.launch {
                runtime.offlineDownload.collect { value -> screen.update { it.copy(offlineDownload = value) } }
            }
            viewModelScope.launch {
                var seen = runtime.offlineSaved.value
                runtime.offlineSaved.collect { value ->
                    if (value != seen) {
                        seen = value
                        screen.update { it.copy(notice = "Saved to Downloads") }
                        if (screen.value.selection.source in setOf(Source.SavedMusic, Source.SavedVideo)) reload(screen.value.offset)
                    }
                }
            }
            viewModelScope.launch { runtime.shuffled.collect { value -> screen.update { it.copy(shuffled = value) } } }
            viewModelScope.launch { runtime.playbackError.collect { value ->
                if (value != null) {
                    message(value)
                    runtime.playbackError.value = null
                }
            } }
            viewModelScope.launch { client.status.collect { value -> screen.update { it.copy(authorization = value) } } }
            viewModelScope.launch { client.authError.collect { value -> screen.update { it.copy(authError = value) } } }
            viewModelScope.launch { client.qrLink.collect { value -> screen.update { it.copy(qrLink = value) } } }
            viewModelScope.launch { client.proxyIssue.collect { value -> screen.update { it.copy(proxyIssue = value) } } }
            viewModelScope.launch { client.channels.collect { value -> screen.update { it.copy(available = value) } } }
            viewModelScope.launch { client.account.collect { reload() } }
            viewModelScope.launch {
                while (true) {
                    delay(60_000)
                    if (screen.value.selection.mixed && screen.value.task == null) {
                        refreshCollectionMatches(scheduled = true)
                    }
                }
            }
            viewModelScope.launch {
                client.updates.collectLatest {
                    delay(300)
                    if (screen.value.selection.source.telegram) reload(screen.value.offset)
                }
            }
            readPreferences()
            readAudioProfile()
            try {
                val name = withContext(io) {
                    NativeWorker.restore(session, library.root)
                    val room = session.query(json("op" to "online_room", "now_ms" to 0))
                    if (room.optBoolean("recovering")) screen.update { it.copy(room = room) }
                    session.query(json("op" to "worker_state")).opt("username") as? String
                }
                screen.update { it.copy(syncUser = name) }
            } catch (_: Exception) {
                message("Online sync needs to be reconnected.")
            }
            viewModelScope.launch {
                while (true) {
                    delay(60_000)
                    try { client.changeRoomChannel(null) }
                    catch (error: Exception) { if (error is CancellationException) throw error }
                    if (screen.value.syncUser != null) sync()
                }
            }
            if (screen.value.startInVideo) select(Selection(source = Source.Video))
            try { client.connect() }
            finally { reload() }
        }
    }

    private var savedMusicOrder = "title"
    private var savedVideoOrder = "title"

    fun videoOrientation(item: NowPlaying, orientation: String) = runAction("Saving video orientation") {
        withContext(io) {
            command("set_video_orientation", "id" to item.track.id, "expected_account" to item.telegramAccount,
                "orientation" to orientation)
        }
        readVideoTimeline(item)
    }

    fun saveVideoTools(settings: JSONObject) = runAction("Saving advanced video settings") {
        val tools = withContext(io) { command("set_video_tools", "settings" to settings) }
        runtime.videoTools = tools
        screen.update { it.copy(videoTools = tools) }
    }

    fun videoFrameRate(playId: Long): Float = runtime.videoControls?.takeIf { it.first == playId }?.second?.frameRate ?: 0f

    suspend fun applyVideoAmbient(playId: Long, width: Int, height: Int, mode: String, aspect: Double) {
        val core = shared ?: return
        val plan = withContext(io) { core.query(json("op" to "video_ambient_plan", "width" to width,
            "height" to height, "mode" to mode, "aspect" to aspect)) }
        val filter = plan.opt("filter") as? String
        runtime.videoControls?.takeIf { it.first == playId }?.second?.videoCommand(
            if (filter == null) arrayOf("auralis-ambient") else arrayOf("auralis-ambient", filter))
    }

    fun runVideoTool(playId: Long, slot: String) {
        val args = screen.value.videoTools.optJSONObject("settings")?.optJSONObject("commands")
            ?.optJSONObject(slot)?.optJSONArray("args") ?: return
        runtime.videoControls?.takeIf { it.first == playId }?.second
            ?.videoCommand(Array(args.length()) { args.getString(it) })
    }

    fun videoKey(event: android.view.KeyEvent): Boolean {
        val video = screen.value.now?.takeIf { it.video } ?: return false
        val options = screen.value.videoPresentation.optJSONObject("gestureOptions")?.optJSONArray("disabled")
        if ((0 until (options?.length() ?: 0)).any { options?.optString(it) == "keyboard" }) return false
        val player = runtime.videoControls?.takeIf { it.first == video.id }?.second ?: return false
        val name = when (event.keyCode) {
            android.view.KeyEvent.KEYCODE_DPAD_LEFT -> "LEFT"
            android.view.KeyEvent.KEYCODE_DPAD_RIGHT -> "RIGHT"
            android.view.KeyEvent.KEYCODE_DPAD_UP -> "UP"
            android.view.KeyEvent.KEYCODE_DPAD_DOWN -> "DOWN"
            android.view.KeyEvent.KEYCODE_SPACE -> "SPACE"
            android.view.KeyEvent.KEYCODE_ENTER -> "ENTER"
            in android.view.KeyEvent.KEYCODE_A..android.view.KeyEvent.KEYCODE_Z ->
                ('a' + (event.keyCode - android.view.KeyEvent.KEYCODE_A)).toString()
            in android.view.KeyEvent.KEYCODE_0..android.view.KeyEvent.KEYCODE_9 ->
                (event.keyCode - android.view.KeyEvent.KEYCODE_0).toString()
            else -> return false
        }
        val key = buildString {
            if (event.isCtrlPressed) append("Ctrl+")
            if (event.isAltPressed) append("Alt+")
            if (event.isShiftPressed) append("Shift+")
            append(name)
        }
        val args = screen.value.videoTools.optJSONObject("bindings")?.optJSONArray(key) ?: return false
        if (event.action == android.view.KeyEvent.ACTION_DOWN && event.repeatCount == 0) {
            player.videoCommand(Array(args.length()) { args.getString(it) })
        }
        return true
    }

    fun videoPresentation(key: String, value: Any, slot: String? = null) = runAction("Saving player controls") {
        withContext(io) { command("set_video_presentation", "key" to key, "slot" to slot, "value" to value) }
        val settings = withContext(io) { checkNotNull(shared).query(json("op" to "video_presentation")) }
        runtime.videoPresentation = settings
        screen.update { it.copy(videoPresentation = settings) }
    }

    fun changeLibraryOrder(order: String, video: Boolean? = null) {
        val selection = screen.value.selection
        if (video == null && !selection.source.saved) {
            select(selection.copy(sort = order))
            return
        }
        runAction("Saving library order") {
            withContext(io) { command("set_library_order", "video" to (video ?: selection.source.video), "sort" to order) }
            readPreferences()
        }
    }

    fun select(request: Selection) {
        val selection = if (request.source.saved) request.copy(
            sort = if (request.source.video) savedVideoOrder else savedMusicOrder) else request
        screen.update { it.copy(selection = selection, offset = 0, page = Page(0, null, emptyList()), pageAccount = null) }
        reload()
    }

    private var seriesProviderKey: Triple<String, Long, Long>? = null
    private var seriesProvider: JSONObject? = null
    private var seriesRefreshAt = 0L

    private fun savedPlayCounts(selection: Selection, account: String?): JSONObject? =
        if (selection.source == Source.SavedMusic && selection.sort == "mostPlayed" && account != null) {
            shared?.query(json("op" to "saved_play_counts", "expected_account" to account))
        } else null

    fun reload(offset: Int = 0, pin: Boolean = false) {
        browseJob?.cancel()
        val current = screen.value
        val account = telegram?.account?.value
        browseJob = viewModelScope.launch {
            if (current.selection.search.isNotEmpty()) delay(180)
            try {
                val (tab, page, indexed, folder, playlists) = withContext(io) {
                    val selection = current.selection
                    if (selection.source.saved && account != null) library.ensureDownloads(account)
                    val channels = if (selection.source.telegram && account != null) {
                        val rows = library.channels(account, selection.source.video)
                        val layout = runCatching { shared?.query(json("op" to "channel_preferences",
                            "expected_account" to account, "video" to selection.source.video)) }.getOrNull()
                        fun ids(key: String): List<Long> {
                            val list = layout?.optJSONArray(key) ?: return emptyList()
                            return List(list.length()) { list.getLong(it) }
                        }
                        val hidden = ids("hidden").toSet()
                        val preferred = ids("preferred").withIndex().associate { it.value to it.index }
                        rows.filter { selection.showHidden || it.id !in hidden }
                            .sortedBy { preferred[it.id] ?: Int.MAX_VALUE }
                    } else emptyList()
                    val channel = selection.channel?.takeIf { wanted -> channels.any { it.id == wanted } }
                        ?: channels.firstOrNull()?.id.takeIf { selection.source != Source.Music }
                    val series = if (selection.singleSeries && account != null) {
                        val chosen = channels.firstOrNull { it.id == channel }
                        if (chosen == null) null else {
                            val key = Triple(account, chosen.id, chosen.revision)
                            val now = android.os.SystemClock.elapsedRealtime()
                            if (seriesProviderKey != key || now >= seriesRefreshAt) {
                                val core = checkNotNull(shared)
                                seriesProvider = try { NativeWorker.seriesProvider(core, chosen.title) }
                                catch (error: Exception) {
                                    if (error is CancellationException) throw error
                                    null
                                }
                                seriesProviderKey = key
                                seriesRefreshAt = now + if (seriesProvider != null) 900_000 else 30_000
                            }
                            val pins = checkNotNull(shared).query(json("op" to "video_season_pins",
                                "chat" to chosen.id, "expected_account" to account))
                            library.series(account, chosen, seriesProvider, pins)
                        }
                    } else null
                    val tab = selection.copy(channel = channel,
                        edition = selection.edition?.takeIf { series != null && it in series.editions.indices })
                    val playlists = if (selection.source == Source.Music && account != null) library.playlists(account) else emptyList()
                    val playlistPicker = selection.view == MusicView.Playlists && selection.playlist == null
                    val page = if (selection.mixed) {
                        val chosen = channels.firstOrNull { it.id == channel }
                        if (account == null || chosen == null) Page(0, null, emptyList())
                        else {
                            val projection = current.page.projection.takeIf { pin } ?: tab.providerProjection
                            val mixed = library.mixed(account, chosen, tab.collection, tab.search, tab.sort, offset, projection)
                            val needsFresh = mixed == null && projection != null && !pin && tab.collection == null
                            if (needsFresh) library.mixed(account, chosen, null, tab.search, tab.sort, offset, null)
                                ?: Page(0, null, emptyList())
                            else mixed ?: Page(0, null, emptyList())
                        }
                    } else if (playlistPicker || selection.singleSeries && series == null) {
                        Page(0, null, emptyList())
                    } else library.browse(tab.source, account, channel, tab.search, tab.sort,
                        offset, current.page.revision.takeIf { pin }, series, tab.edition, tab.view, tab.artist, tab.album, tab.playlist, savedPlayCounts(tab, account),
                        musicChannels = channels.map(Channel::id).take(512))
                    Browse(tab, page, channels, library.currentFolder(), playlists)
                }
                if (tab.source.accountScoped && currentTelegramAccount() != account) return@launch
                screen.update { it.copy(selection = tab, page = page, offset = offset, indexed = indexed, folder = folder,
                    playlists = playlists, pageAccount = account.takeIf { tab.source.accountScoped }) }
            } catch (error: Exception) {
                if (error is CancellationException) throw error
                screen.update { it.copy(error = "The library could not be read. Refresh and try again.") }
            }
        }
    }

    fun folder(uri: Uri) = runAction("Indexing folder") {
        withContext(io) { library.scanFolder(uri) }
        reload()
    }

    fun refresh() = runAction("Refreshing library") {
        val source = screen.value.selection.source
        when (source) {
            Source.Music, Source.Video -> telegram?.discover()
            Source.DeviceMusic, Source.DeviceVideo -> withContext(io) {
                library.currentFolder()?.let { library.scanFolder(Uri.parse(it)) }
            }
            Source.SavedMusic, Source.SavedVideo -> {
                val account = currentTelegramAccount()
                if (account != null) withContext(io) { library.recoverDownloads(account) }
            }
        }
        reload()
    }

    fun refreshCollectionMatches() = refreshCollectionMatches(scheduled = false)

    private fun refreshCollectionMatches(scheduled: Boolean) = runAction("Refreshing collection matches") {
        val selection = screen.value.selection
        val owner = currentTelegramAccount() ?: return@runAction
        val channel = screen.value.indexed.firstOrNull { it.id == selection.channel } ?: return@runAction
        var result: JSONObject? = null
        var updated = 0
        while (currentTelegramAccount() == owner && screen.value.selection == selection) {
            val batch = withContext(io) { refreshProviderBatch(owner, channel, scheduled) }
            if (batch?.optBoolean("due", true) == false) return@runAction
            if (batch == null) {
                if (!scheduled) message("Collection refresh paused. Refresh again to continue.")
                break
            }
            result = batch
            updated += batch.getInt("updated")
            val next = batch.getInt("next")
            val total = batch.getInt("total")
            screen.update { it.copy(task = "Refreshing collection matches · $next of $total") }
            if (next >= total) break
            delay(2_000)
        }
        val refreshed = result ?: return@runAction
        if (currentTelegramAccount() == owner && screen.value.selection == selection &&
            refreshed.getInt("next") >= refreshed.getInt("total")) {
            if (!scheduled || selection.collection == null) {
                select(selection.copy(collection = null, providerProjection = refreshed.opt("projection") as? String))
            }
            screen.update { it.copy(notice = "Matched $updated collections. " +
                "Checked ${refreshed.getInt("next")} of ${refreshed.getInt("total")}.") }
        }
    }

    private suspend fun refreshProviderBatch(owner: String, channel: Channel, scheduled: Boolean): JSONObject? {
        val core = checkNotNull(shared)
        val path = library.repository(owner, video = true).path
        val plan = MediaRepository.library(path, json("operation" to "video_mixed_refresh_plan",
            "chat" to channel.id, "revision" to channel.revision, "scheduled" to scheduled)) ?: return null
        if (!plan.optBoolean("due", true)) return plan
        val token = providerLookup { NativeWorker.tmdbToken(core, library.root) }
        val matches = JSONObject()
        for (candidate in plan.optJSONArray("candidates").objects()) {
            kotlinx.coroutines.currentCoroutineContext().ensureActive()
            if (currentTelegramAccount() != owner || screen.value.selection.channel != channel.id ||
                !screen.value.selection.mixed) return null
            val title = candidate.getString("title")
            val year = candidate.optInt("year").takeIf { it > 0 }
            val query = year?.let { "$title ($it)" } ?: title
            val anime = providerLookup { NativeWorker.seriesProvider(core, query) }
            val response = if (token != null && anime?.opt("base") !is Number) providerLookup {
                NativeWorker.metadata(core, title, year, token)
            } else null
            if (anime == null && response == null) return null
            val tmdb = response?.optJSONObject("automatic")?.optJSONObject("record")
            core.query(json("op" to "mixed_provider_evidence", "tmdb" to tmdb, "anime" to anime))
                .optJSONObject("recipe")?.let { matches.put(candidate.getString("id"), it) }
        }
        if (currentTelegramAccount() != owner) return null
        val inherited = if (plan.optInt("next") >= plan.optInt("total")) {
            core.query(json("op" to "catalogue_inherited_edits", "chat" to channel.id, "expected_account" to owner))
        } else null
        return MediaRepository.library(path, json("operation" to "video_mixed_refresh_commit",
            "chat" to channel.id, "revision" to channel.revision, "offset" to plan.getInt("offset"),
            "results" to matches, "edits" to inherited?.optJSONObject("edits"), "pins" to inherited?.optJSONObject("pins")))
    }

    private inline fun <T> providerLookup(action: () -> T): T? = try {
        action()
    } catch (error: Exception) {
        if (error is CancellationException) throw error
        null
    }

    fun index(channel: Channel) = runAction("Indexing ${channel.title}") {
        val source = screen.value.selection.source
        val client = checkNotNull(telegram)
        client.publish(channel, source.video)
        if (screen.value.selection.source == source) select(screen.value.selection.copy(channel = channel.id, providerProjection = null))
    }

    fun connect(id: String, hash: String) = runAction("Connecting to Telegram") {
        checkNotNull(telegram).connect(id.trim().toLong(), hash.trim())
    }

    fun startTelegram(useApplicationIdentity: Boolean = false) = runAction("Connecting to Telegram") {
        val client = checkNotNull(telegram)
        if (useApplicationIdentity && Telegram.hasApplicationCredentials) {
            client.connect(BuildConfig.TELEGRAM_API_ID.toLong(), BuildConfig.TELEGRAM_API_HASH, restoreOnly = false)
        } else client.connect(restoreOnly = false)
    }

    suspend fun loginCountries() = checkNotNull(telegram).countries()
    suspend fun savedTelegramProxy() = checkNotNull(telegram).savedProxy()
    suspend fun changeTelegramProxy(proxy: LoginProxy?) = checkNotNull(telegram).setProxy(proxy)
    suspend fun checkTelegramProxy(proxy: LoginProxy) = checkNotNull(telegram).checkProxy(proxy)
    fun changeLoginPhone(value: String) = runAction("Sending to Telegram") { checkNotNull(telegram).changePhone(value) }

    fun restore() = runAction("Restoring Telegram") { checkNotNull(telegram).connect() }

    fun submit(value: String) = runAction("Sending to Telegram") { checkNotNull(telegram).submit(value) }

    fun requestQr() = runAction("Requesting Telegram QR code") { checkNotNull(telegram).requestQr() }

    fun cancelQr() = runAction("Cancelling QR login") { checkNotNull(telegram).cancelQr() }

    fun signOut() = runAction("Signing out") {
        runtime.stop()
        runtime.cancelDownload()
        checkNotNull(telegram).signOut()
        reload()
    }

    fun favorite(track: Track) = musicEdit("Updating favorite", "collections_favorite",
        "id" to track.id, "legacy" to track.id)

    fun createPlaylist(name: String) = musicEdit("Creating playlist", "collections_create", "name" to name.trim())

    fun renamePlaylist(name: String, next: String) = musicEdit("Renaming playlist", "collections_rename",
        "name" to name, "next" to next.trim()) {
        if (screen.value.selection.playlist == name) select(screen.value.selection.copy(playlist = next.trim()))
    }

    fun deletePlaylist(name: String) = musicEdit("Deleting playlist", "collections_delete", "name" to name) {
        if (screen.value.selection.playlist == name) select(screen.value.selection.copy(playlist = null))
    }

    fun playlistItem(track: Track, name: String, add: Boolean) =
        musicEdit(if (add) "Adding to playlist" else "Removing from playlist",
            if (add) "collections_add" else "collections_remove", "name" to name, "id" to track.id)

    fun metadata(track: Track, title: String?, artist: String?, album: String?) =
        musicEdit("Updating track information", "metadata_override", "id" to track.id,
            "title" to title?.trim(), "artist" to artist?.trim(), "album" to album?.trim())

    private fun musicEdit(label: String, operation: String, vararg fields: Pair<String, Any?>,
                          finished: (() -> Unit)? = null) = runAction(label) {
        val account = checkNotNull(telegram?.account?.value)
        val position = screen.value.offset
        val result = withContext(io) {
            library.playlists(account)
            library.editMusic(account, operation, *fields)
        }
        finished?.invoke()
        if (result.has("favorite")) screen.update {
            it.copy(notice = if (result.getBoolean("favorite")) "Added to Favorites" else "Removed from Favorites")
        }
        if (finished == null) reload(position)
    }

    fun save(track: Track) = runAction("Queuing ${track.title}") {
        runtime.queueDownload(track, screen.value.selection.source.video)
    }

    fun retryDownload() = runtime.retryDownload()

    fun cancelDownload() = runAction("Cancelling download") { runtime.cancelDownload() }

    fun removeDownload(track: Track) = runAction("Removing download") {
        val current = screen.value
        val source = current.selection.source
        val account = checkNotNull(current.pageAccount)
        check(source.saved && currentTelegramAccount() == account)
        if (current.now?.track?.id == track.id) runtime.stop()
        withContext(io) {
            check(currentTelegramAccount() == account)
            library.removeDownload(track, source.video, account)
        }
        reload()
    }

    suspend fun home(video: Boolean): HomeContent? {
        val account = currentTelegramAccount() ?: return null
        return withContext(io) {
            val activity = runCatching { shared?.query(json("op" to "playback_activity_history", "telegram" to true,
                "video" to video, "limit" to 12, "expected_account" to account)) }.getOrNull()
            val recent = activity?.optJSONArray("recent").objects().mapNotNull { row ->
                row.optString("id").takeIf(String::isNotBlank)
            }
            val date = java.util.Calendar.getInstance()
            val day = date.get(java.util.Calendar.YEAR) * 10000 +
                (date.get(java.util.Calendar.MONTH) + 1) * 100 + date.get(java.util.Calendar.DAY_OF_MONTH)
            library.home(account, video, recent, day, hiddenHomeChannels(account, video))
        }.takeIf { currentTelegramAccount() == account }
    }

    private fun hiddenHomeChannels(account: String, video: Boolean): Set<Long> {
        val prefs = runCatching { shared?.query(json("op" to "channel_preferences",
            "expected_account" to account, "video" to video)) }.getOrNull()
        val hidden = prefs?.optJSONArray("hidden") ?: return emptySet()
        return (0 until hidden.length()).map(hidden::getLong).toSet()
    }

    suspend fun homeDownloadCount(account: String, video: Boolean): Int = withContext(io) {
        if (currentTelegramAccount() != account) return@withContext 0
        try {
            library.ensureDownloads(account)
            library.browse(if (video) Source.SavedVideo else Source.SavedMusic, account, null, "", "title", 0, null).count
        } catch (e: CancellationException) { throw e }
        catch (_: Exception) { 0 }
    }

    suspend fun homeChannels(video: Boolean): List<Channel> {
        val account = currentTelegramAccount() ?: return emptyList()
        return withContext(io) {
            val hidden = hiddenHomeChannels(account, video)
            library.channels(account, video).filterNot { it.id in hidden }
        }.takeIf { currentTelegramAccount() == account }.orEmpty()
    }

    fun playHome(home: HomeContent, tracks: List<Track>, selected: Int) = runAction("Opening media") {
        check(currentTelegramAccount() == home.account)
        val order = withContext(io) { library.captureHome(home, tracks, selected) }
        runtime.play(tracks[selected], order, home.account)
    }

    fun play(track: Track, position: Int) = runAction("Opening ${track.title}") {
        val current = screen.value
        val selection = current.selection
        val account = if (selection.source.accountScoped) checkNotNull(current.pageAccount) else null
        if (selection.source.accountScoped) check(currentTelegramAccount() == account)
        val nextOrder = withContext(io) {
            library.capture(selection.source, account, selection.channel,
                selection.sort, selection.search, current.page.revision, current.offset + position, track,
                current.page.series, selection.edition, selection.view, selection.artist, selection.album, selection.playlist, current.page.mixed, current.page.projection, savedPlayCounts(selection, account),
                musicChannels = current.indexed.map(Channel::id).take(512))
        }
        runtime.play(track, nextOrder, account)
    }

    suspend fun videoQueue(id: Long, offset: Int?) = runtime.queueWindow(id, offset)

    suspend fun nextPreview(id: Long) = runtime.nextPreview(id)

    fun openQueueItem(id: Long, position: Int) = runAction("Opening queue item") {
        runtime.advance(0, automatic = false, expected = id, selected = position)
    }

    fun advance(step: Int) = runAction("Opening next track") { runtime.advance(step, automatic = false) }

    fun shuffle() = runAction("Updating shuffle") { runtime.shuffle() }

    fun restoreQueue() = runAction("Restoring playback queue") { runtime.restoreQueue() }

    private var dismissNoticeJob: Job? = null
    fun dismissMusicQueue(id: Long, position: Long, paused: Boolean) = runAction("Dismissing queue") {
        if (screen.value.room != null) {
            if (screen.value.now?.id != id || screen.value.now?.video != false) return@runAction
            screen.update { it.copy(hiddenRoomPlayer = id, notice = "Queue dismissed") }
        } else if (!runtime.dismissMusic(id, position, paused)) return@runAction
        screen.update { it.copy(notice = "Queue dismissed") }
        dismissNoticeJob?.cancel()
        dismissNoticeJob = viewModelScope.launch {
            delay(6000)
            screen.update { if (it.notice == "Queue dismissed") it.copy(notice = null) else it }
        }
    }
    fun undoDismissMusicQueue() = runAction("Restoring queue") {
        dismissNoticeJob?.cancel()
        val restored = if (screen.value.hiddenRoomPlayer != null) {
            val valid = screen.value.room != null && screen.value.now?.id == screen.value.hiddenRoomPlayer
            screen.update { it.copy(hiddenRoomPlayer = null) }
            valid
        } else runtime.undoDismissMusic()
        screen.update { it.copy(notice = if (restored) null else "The dismissed queue is no longer available.") }
    }

    fun showRoomPlayer() { screen.update { it.copy(hiddenRoomPlayer = null, notice = if (it.notice == "Queue dismissed") null else it.notice) } }

    fun stopPlayback() = runAction("Stopping playback") { runtime.stop() }

    fun volume(fraction: Float) {
        runtime.volume.value = fraction.coerceIn(0f, 1f)
        screen.update { it.copy(volume = runtime.volume.value) }
    }

    fun persistVolume() = runAction("Saving volume") {
        withContext(io) { command("set_volume", "volume" to (screen.value.volume * 100)) }
    }

    fun autoMix(enabled: Boolean) = setPreference("auto_mix", enabled)

    fun automaticUpdates(enabled: Boolean) = setPreference("automatic_updates", enabled)

    fun repeat(mode: String) = setPreference("repeat", mode)

    fun reducedMotion(enabled: Boolean) = setPreference("reduced_motion", enabled)

    fun saveVideoFrame(playId: Long, destination: Uri) = runAction("Saving video frame") {
        val player = runtime.videoControls?.takeIf { it.first == playId }?.second
            ?: error("Video is unavailable")
        val context = getApplication<Application>()
        val file = withContext(io) { java.io.File.createTempFile("video-frame-", ".png", context.cacheDir) }
        try {
            withContext(kotlinx.coroutines.NonCancellable) {
                check(player.saveFrame(file.path, screen.value.videoPresentation.optBoolean("snapshotSubtitles")))
            }
            withContext(io) {
                val output = context.contentResolver.openOutputStream(destination, "wt") ?: error("File is unavailable")
                output.use { stream -> file.inputStream().use { it.copyTo(stream) } }
            }
        } finally { file.delete() }
    }

    fun videoFit(playId: Long, mode: Int) {
        runtime.videoControls?.takeIf { it.first == playId }?.second?.videoFit(mode)
    }

    fun videoTransform(playId: Long, zoom: Double, x: Double, y: Double) {
        runtime.videoControls?.takeIf { it.first == playId }?.second?.videoTransform(zoom, x, y)
    }

    @androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
    fun temporaryVideoSpeed(playId: Long, speed: Float): Float? {
        val player = runtime.videoControls?.takeIf { it.first == playId }?.second ?: return null
        val previous = player.playbackParameters.speed
        player.setPlaybackSpeed(speed)
        return previous
    }

    suspend fun videoTracks(playId: Long): List<MpvPlayer.TrackChoice> {
        val controls = runtime.videoControls?.takeIf { it.first == playId } ?: return emptyList()
        return controls.second.videoTracks().takeIf { runtime.videoControls === controls }.orEmpty()
    }

    fun selectVideoTrack(playId: Long, kind: Int, id: Long) {
        runtime.videoControls?.takeIf { it.first == playId }?.second?.selectVideoTrack(kind, id)
        val item = screen.value.now?.takeIf { it.id == playId && it.video } ?: return
        val owner = item.telegramAccount ?: return
        val key = when (kind) { 1 -> "subtitles"; 2 -> "audio"; else -> return }
        viewModelScope.launch {
            try {
                withContext(io) {
                    command("set_video_channel_preference", "id" to item.track.id,
                        "expected_account" to owner, "key" to key,
                        "value" to json("id" to if (id == 0L) "no" else id.toString()))
                }
            } catch (_: app.auralis.core.AuralisError) { }
        }
    }

    fun recoverOfflineDownloads() = runAction("Recovering saved downloads") {
        val account = checkNotNull(currentTelegramAccount())
        withContext(io) { library.recoverDownloads(account) }
        if (screen.value.selection.source.saved) reload()
    }

    fun importSubtitle(item: NowPlaying, uri: Uri) = runAction("Opening subtitle file") {
        val application = getApplication<Application>()
        val file = withContext(io) {
            val cached = java.io.File.createTempFile("auralis-subtitle-", ".sub", application.cacheDir)
            try {
                checkNotNull(application.contentResolver.openInputStream(uri)).use { input ->
                    cached.outputStream().use { output ->
                        val buffer = ByteArray(8192)
                        var total = 0
                        while (true) {
                            val count = input.read(buffer)
                            if (count < 0) break
                            total += count
                            check(total <= 16 * 1024 * 1024) { "The subtitle file is too large." }
                            output.write(buffer, 0, count)
                        }
                        check(total > 0) { "The subtitle file is empty." }
                    }
                }
                cached
            } catch (error: Exception) {
                cached.delete()
                throw error
            }
        }
        val controls = runtime.videoControls?.takeIf { it.first == item.id }
        if (controls == null) file.delete()
        check(controls?.second?.addSubtitle(file) == true) { "The subtitle file could not be opened." }
    }

    fun rememberChannelVolume(item: NowPlaying) = runAction("Saving channel volume") {
        val owner = checkNotNull(item.telegramAccount)
        val amount = (screen.value.volume * 100).toDouble()
        withContext(io) {
            command("set_video_channel_preference", "id" to item.track.id,
                "expected_account" to owner, "key" to "volume", "value" to amount)
        }
    }

    fun rememberChannelBrightness(item: NowPlaying, brightness: Float) = runAction("Saving channel brightness") {
        val owner = checkNotNull(item.telegramAccount)
        withContext(io) {
            command("set_video_channel_preference", "id" to item.track.id,
                "expected_account" to owner, "key" to "brightness", "value" to brightness.toDouble())
        }
    }

    fun videoSeasonPin(item: NowPlaying, season: Int?) = runAction("Saving season override") {
        val account = checkNotNull(item.telegramAccount)
        withContext(io) {
            command("set_video_season_pin", "id" to item.track.id,
                "expected_account" to account, "season" to season)
        }
        if (screen.value.selection.singleSeries) reload()
        screen.update { it.copy(notice = if (season == null) "Season override cleared." else "Episode pinned to season $season.") }
    }

    fun adjustSubtitle(playId: Long, kind: Int, property: String, value: Double, relative: Boolean) =
        runAction("Saving subtitle settings") {
            val key = (if (kind == 3) "secondary-sub-" else "sub-") + property
            val style = withContext(io) {
                command("adjust_subtitle_style", "key" to key, "value" to value, "relative" to relative)
            }
            runtime.videoControls?.takeIf { it.first == playId }?.second?.applySubtitleStyle(style)
        }

    fun defaultVideoSpeed(speed: Float) = setPreference("video_speed", speed.toDouble())

    fun videoSeekSeconds(seconds: Int) = setPreference("video_seek_seconds", seconds)

    fun videoAutoplay(enabled: Boolean) = setPreference("video_autoplay", enabled)
    fun videoPitchCorrection(enabled: Boolean) = setPreference("video_pitch_correction", enabled)
    fun videoAutoSkip(enabled: Boolean) = setPreference("video_auto_skip", enabled)
    fun videoAutoAdvance(enabled: Boolean) = setPreference("video_auto_advance", enabled)

    fun preloadVideo(enabled: Boolean) = setPreference("preload_video", enabled)

    fun rememberVisualizerRotation(rotation: JSONObject) {
        viewModelScope.launch {
            try {
                withContext(io) { command("set_visualizer_preference", "key" to "rotation", "value" to rotation) }
            } catch (_: app.auralis.core.AuralisError) {
            }
        }
    }

    fun navigationStyle(style: String) = setPreference("navigation_style", style)
    fun navigationRadius(radius: Float) = setPreference("navigation_radius", radius.toDouble())

    fun visualizerPreference(key: String, value: Any) = runAction("Saving visualizer settings") {
        withContext(io) { command("set_visualizer_preference", "key" to key, "value" to value) }
        readPreferences()
    }

    fun startInVideo(enabled: Boolean) = setPreference("default_interface", if (enabled) "video" else "music")

    fun automaticLyrics(enabled: Boolean) = setPreference("automatic_lyrics", enabled)

    fun lyricsFirst(source: LyricSource) = setPreference("lyrics_first", source.preference)

    fun lyricsFallback(source: LyricSource?) = setPreference("lyrics_fallback", source?.preference ?: JSONObject.NULL)

    fun translationDirection(value: String) = setPreference("translation_direction", value)

    fun translationFirst(source: LyricTranslator) = setPreference("translation_first", source.preference)

    fun exportBackup(destination: Uri, video: Boolean, expectedAccount: String? = null) = runAction("Exporting backup") {
        val account = if (video) checkNotNull(expectedAccount) else null
        withContext(io) {
            val format = java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", java.util.Locale.ROOT)
            format.timeZone = java.util.TimeZone.getTimeZone("UTC")
            val request = json("op" to if (video) "export_video_history" else "export_preference_backup",
                "created_at" to format.format(java.util.Date()))
            if (account != null) request.put("expected_account", account)
            val backup = checkNotNull(shared).query(request).getString("text")
            checkNotNull(getApplication<Application>().contentResolver.openOutputStream(destination, "wt"))
                .use { it.write(backup.toByteArray(Charsets.UTF_8)) }
        }
        screen.update { it.copy(notice = if (video) "Video history exported." else "Preference backup exported.") }
    }

    fun exportEncryptedAccount(destination: Uri, password: String) = runAction("Exporting encrypted account") {
        val client = checkNotNull(telegram)
        val core = checkNotNull(shared)
        runtime.stop()
        runtime.cancelDownload()
        val payload = client.snapshotDatabase {
            withContext(io) {
                val credentials = com.auralis.siam.VaultCipher.readTelegramVault(library.root)
                val account = checkNotNull(client.account.value)
                val backup = core.query(json("op" to "export_account_data", "root" to library.telegram.path, "device_seed" to NativeWorker.nonce(),
                    "expected_account" to account, "created_at" to backupStamp())).getString("text")
                try {
                    core.query(json("op" to "capture_account_backup", "backup" to backup,
                        "database" to java.io.File(library.telegram, "database").path,
                        "credentials" to JSONObject(credentials.decodeToString()))).getString("payload")
                } finally { credentials.fill(0) }
            }
        }
        withContext(io) {
            val sealed = NativeAccountBackup(core).seal(payload, password)
            checkNotNull(getApplication<Application>().contentResolver.openOutputStream(destination, "wt"))
                .use { it.write(sealed.encodeToByteArray()) }
        }
        screen.update { it.copy(notice = "Encrypted account backup exported.") }
    }

    fun restoreEncryptedAccount(source: Uri, password: String) = runAction("Restoring encrypted account") {
        val core = checkNotNull(shared)
        val client = checkNotNull(telegram)
        val restored = withContext(io) {
            val cipher = NativeAccountBackup(core)
            val payload = cipher.open(readBackup(source, cipher.limit), password)
            val decoded = core.query(json("op" to "inspect_account_backup", "payload" to payload))
            val account = decoded.opt("account") as? String
            if (account != null && client.account.value != account) {
                val vault = java.io.File(library.root, "credentials.aesgcm")
                check(!vault.exists() && !java.io.File(library.root, "credentials.aesgcm.bak").exists())
                val database = java.io.File(library.telegram, "database")
                val result = command("install_account_backup", "payload" to payload,
                    "database" to database.path, "account" to account)
                val credentials = result.getString("credentials").encodeToByteArray()
                try { com.auralis.siam.VaultCipher.storeTelegramVault(library.root, credentials) }
                catch (error: Exception) {
                    if (!vault.exists()) database.deleteRecursively()
                    throw error
                } finally { credentials.fill(0) }
            }
            decoded
        }
        client.connect()
        withContext(io) {
            command("restore_account_data", "text" to restored.getString("backup"),
                "root" to library.telegram.path, "expected_account" to client.account.value,
                "artifacts" to restored.optJSONObject("native"))
        }
        readPreferences()
        readAudioProfile()
        screen.value.now?.let { readArtwork(it); readMetadata(it) }
        reload()
        screen.update { it.copy(notice = "Encrypted backup restored.") }
    }

    private fun backupStamp(): String =
        java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", java.util.Locale.ROOT).run {
            timeZone = java.util.TimeZone.getTimeZone("UTC")
            format(java.util.Date())
        }

    fun resumeSyncedQueue() = runAction("Opening shared music queue") { runtime.restorePortableQueue() }

    fun changeWatched(item: NowPlaying, watched: Boolean) = runAction("Updating watch history") {
        withContext(io) {
            val account = item.telegramAccount
            command("set_watched", "id" to item.track.id, "telegram" to (account != null),
                "expected_account" to account, "watched" to watched)
        }
        readVideoTimeline(item)
        runtime.activityRevision.update { it + 1 }
    }

    fun currentTelegramAccount(): String? = telegram?.account?.value

    fun migrateFlutterData(source: Uri) = migrateFlutter {
        val app = getApplication<Application>()
        val input = java.io.File.createTempFile("flutter-import-", ".json", app.cacheDir)
        try {
            checkNotNull(app.contentResolver.openInputStream(source)).use { from ->
                input.outputStream().use { to ->
                    val buffer = ByteArray(8192)
                    var total = 0L
                    while (true) {
                        val count = from.read(buffer)
                        if (count < 0) break
                        total += count
                        check(total <= 64L * 1024 * 1024) { "Flutter backup exceeds the import limit." }
                        to.write(buffer, 0, count)
                    }
                }
            }
            importFlutterFile(input)
        } finally { input.delete() }
    }

    fun migrateInstalledFlutterData() = migrateFlutter { importFlutterFile(java.io.File(library.root, "settings.json")) }

    fun hasInstalledFlutterData(): Boolean = java.io.File(library.root, "settings.json").isFile

    private fun importFlutterFile(source: java.io.File): JSONObject =
        command("migrate_flutter_data_file", "source" to source.path, "root" to library.telegram.path,
            "expected_account" to telegram?.account?.value)

    private fun migrateFlutter(readAndImport: () -> JSONObject) = runAction("Importing Flutter data") {
        val result = withContext(io) { readAndImport() }
        readPreferences()
        runtime.activityRevision.update { it + 1 }
        screen.value.now?.takeIf { it.video }?.let { readVideoTimeline(it) }
        reload()
        screen.update { it.copy(notice = "Flutter data imported. ${result.getLong("library_entries")} library entries added.") }
    }

    fun restorePreferences(source: Uri) = runAction("Restoring preferences") {
        val result = withContext(io) { command("restore_preference_backup", "text" to readBackup(source)) }
        readPreferences()
        screen.update { it.copy(notice = "${result.getInt("imported")} preferences restored.") }
    }

    private fun readBackup(source: Uri, limit: Int = 8 * 1024 * 1024): String {
        return checkNotNull(getApplication<Application>().contentResolver.openInputStream(source)).use { input ->
            val bytes = java.io.ByteArrayOutputStream()
            val buffer = ByteArray(8192)
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                check(bytes.size() + count <= limit)
                bytes.write(buffer, 0, count)
            }
            bytes.toByteArray().decodeToString(throwOnInvalidSequence = true)
        }
    }

    fun importVideoHistory(source: Uri) = runAction("Importing Telegram video history") {
        val account = checkNotNull(telegram?.account?.value)
        val result = withContext(io) {
            command("import_video_history", "text" to readBackup(source), "expected_account" to account)
        }
        runtime.activityRevision.update { it + 1 }
        screen.update { it.copy(notice = "${result.getInt("recent")} history entries and ${result.getInt("watched")} watched markers imported.") }
    }

    fun undoVideoHistoryImport() = runAction("Undoing video history import") {
        val account = checkNotNull(telegram?.account?.value)
        val result = withContext(io) { command("undo_video_history_import", "expected_account" to account) }
        runtime.activityRevision.update { it + 1 }
        screen.update { it.copy(notice = "${result.getInt("recent")} imported history entries and ${result.getInt("watched")} watched markers removed.") }
    }

    fun exportMusicCollections(destination: Uri, account: String) = runAction("Exporting music collections") {
        if (!withContext(io) { library.repository(account, video = false).isFile }) {
            message("Index a Telegram music channel before exporting your collections.")
            return@runAction
        }
        withContext(io) {
            check(account == currentTelegramAccount())
            library.playlists(account)
            val format = java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss.SSS'Z'", java.util.Locale.ROOT)
            format.timeZone = java.util.TimeZone.getTimeZone("UTC")
            val result = checkNotNull(shared).query(json("op" to "export_music_collections",
                "root" to library.telegram.path, "expected_account" to account,
                "created_at" to format.format(java.util.Date())))
            checkNotNull(getApplication<Application>().contentResolver.openOutputStream(destination, "wt"))
                .use { it.write(result.getString("text").toByteArray(Charsets.UTF_8)) }
        }
        screen.update { it.copy(notice = "Playlists and favorites exported.") }
    }

    fun changeMusicCollections(source: Uri?, account: String) = runAction("Updating music collections") {
        if (source != null && !withContext(io) { library.repository(account, video = false).isFile }) {
            message("Index a Telegram music channel before merging a collection backup.")
            return@runAction
        }
        val result = withContext(io) {
            check(account == currentTelegramAccount())
            if (source != null) library.playlists(account)
            val op = if (source == null) "undo_music_collections_import" else "import_music_collections"
            val fields = mutableListOf<Pair<String, Any?>>("root" to library.telegram.path, "expected_account" to account)
            if (source != null) fields.add("text" to readBackup(source))
            command(op, *fields.toTypedArray())
        }
        val verb = if (source == null) "removed" else "added"
        val notice = if (result.optBoolean("changed_since_import")) {
            "The music collections were edited after the import. Undo would remove those edits."
        } else {
            "${result.getInt("playlists")} playlists, ${result.getInt("favorites")} favorites, and ${result.getInt("items")} playlist entries $verb."
                .replace("$", "$")
        }
        screen.update { it.copy(notice = notice) }
        reload(screen.value.offset)
    }

    fun undoPreferenceRestore() = runAction("Undoing preference restore") {
        val result = withContext(io) { command("undo_preference_restore") }
        readPreferences()
        screen.update {
            val count = result.getInt("undone")
            it.copy(notice = if (count > 0) "$count restored preferences reverted." else "No restored preferences to undo.")
        }
    }

    private fun setPreference(key: String, value: Any) = runAction("Saving settings") {
        withContext(io) {
            val prefs = checkNotNull(shared).query(json("op" to "preferences")).put(key, value)
            command("set_preferences", "preferences" to prefs)
        }
        readPreferences()
    }

    fun undoAccountArtifacts() = runAction("Undoing account media import") {
        val result = withContext(io) {
            command("undo_account_artifacts", "expected_account" to currentTelegramAccount())
        }
        readAudioProfile()
        screen.value.now?.let { readArtwork(it); readMetadata(it) }
        screen.update { it.copy(notice = "${result.getInt("removed")} unchanged imported items removed.") }
    }

    private suspend fun readAudioProfile() {
        val profile = withContext(io) { checkNotNull(shared).query(json("op" to "audio_profile")) }
        runtime.audioProfile.value = profile
        screen.update { it.copy(audioProfile = profile.optJSONObject("profile")) }
    }

    fun setAudioProfile(profile: JSONObject) = runAction("Applying audio settings") {
        val plan = withContext(io) { command("set_audio_profile", "profile" to profile) }
        runtime.audioProfile.value = plan
        screen.update { it.copy(audioProfile = plan.optJSONObject("profile")) }
    }

    private fun metadataRequest(item: NowPlaying, op: String) = json("op" to op, "id" to item.track.id,
        "video" to item.video, "telegram" to (item.telegramAccount != null), "expected_account" to item.telegramAccount)

    private suspend fun readVideoTimeline(item: NowPlaying) {
        val account = item.telegramAccount
        val timeline = withContext(io) {
            try {
                shared?.query(json("op" to "video_timeline", "id" to item.track.id,
                    "telegram" to (account != null), "expected_account" to account))
            } catch (_: app.auralis.core.AuralisError) { null }
        }
        screen.update { if (it.now?.id == item.id) it.copy(videoTimeline = timeline) else it }
    }

    private suspend fun readMetadata(item: NowPlaying) {
        val record = withContext(io) {
            runCatching { checkNotNull(shared).query(metadataRequest(item, "media_metadata"))
                .optJSONObject("record") }.getOrNull()
        }
        screen.update { if (it.now?.id == item.id) it.copy(metadata = record) else it }
    }

    private suspend fun reconcileMetadata(item: NowPlaying) {
        try {
            withContext(Dispatchers.IO) {
                val core = checkNotNull(shared)
                val generation = core.query(json("op" to "state")).getLong("generation")
                var state = core.query(metadataRequest(item, "media_metadata"))
                if (state.optJSONObject("record") == null) {
                    val token = NativeWorker.tmdbToken(core, library.root) ?: return@withContext
                    val claim = metadataRequest(item, "claim_automatic_metadata").apply {
                        remove("video")
                        put("now_ms", System.currentTimeMillis())
                    }
                    if (!core.command(generation, claim).optBoolean("claimed")) return@withContext
                    val match = NativeWorker.metadata(core, item.track.title, null, token)
                        .optJSONObject("automatic")?.optJSONObject("record") ?: return@withContext
                    kotlinx.coroutines.currentCoroutineContext().ensureActive()
                    core.command(generation, metadataRequest(item, "set_media_metadata")
                        .put("record", match).put("only_missing", true))
                    state = core.query(metadataRequest(item, "media_metadata"))
                }
                val address = state.opt("poster_url") as? String ?: return@withContext
                if (core.query(artworkRequest(item)).optJSONObject("artwork") != null) return@withContext
                val provider = state.getJSONObject("record").getLong("tmdb_id")
                val data = NativeWorker.poster(address)
                kotlinx.coroutines.currentCoroutineContext().ensureActive()
                core.command(generation, metadataRequest(item, "set_provider_artwork")
                    .put("tmdb_id", provider).put("poster_url", address).put("data", data))
            }
            readMetadata(item)
            readArtwork(item)
        } catch (error: Exception) {
            if (error is CancellationException) throw error
        }
    }

    fun loadSyncedTmdb(passphrase: String) = runAction("Unlocking TMDB token") {
        val installed = withContext(io) {
            val core = checkNotNull(shared)
            val owner = core.query(json("op" to "worker_state")).opt("owner") as? String
            checkNotNull(owner)
            val token = syncedTmdb(core, passphrase)
            check(core.query(json("op" to "worker_state")).opt("owner") == owner)
            NativeWorker.rememberTmdb(library.root, token, owner)
            token != null
        }
        message(if (installed) "Synced TMDB token saved." else "The synced TMDB token was removed.")
    }

    fun forgetTmdbToken() = runAction("Removing TMDB token") {
        withContext(io) { NativeWorker.rememberTmdb(library.root, null) }
    }

    fun findMetadata(item: NowPlaying, title: String, year: Int?, token: String, remember: Boolean) = runAction("Finding metadata") {
        val results = withContext(Dispatchers.IO) {
            val core = checkNotNull(shared)
            val credential = token.ifBlank { requireNotNull(NativeWorker.tmdbToken(core, library.root)) }
            val results = NativeWorker.metadata(core, title, year, credential)
            if (remember && token.isNotBlank()) NativeWorker.rememberTmdb(library.root, credential)
            results.optJSONArray("matches").objects()
        }
        screen.update { if (it.now?.id == item.id) it.copy(metadataMatches = results,
            notice = if (results.isEmpty()) "No matching catalogue entries." else null) else it }
    }

    fun setMetadata(item: NowPlaying, record: JSONObject?) = runAction("Saving metadata") {
        withContext(io) {
            check(screen.value.now?.id == item.id)
            val core = checkNotNull(shared)
            val generation = core.query(json("op" to "state")).getLong("generation")
            core.command(generation, metadataRequest(item, "set_media_metadata").put("record", record))
        }
        readMetadata(item)
        if (record?.opt("tmdb_id") is Number) {
            try {
                withContext(Dispatchers.IO) {
                    val core = checkNotNull(shared)
                    val generation = core.query(json("op" to "state")).getLong("generation")
                    val stored = core.query(metadataRequest(item, "media_metadata"))
                    val address = stored.opt("poster_url") as? String ?: return@withContext
                    val data = NativeWorker.poster(address)
                    core.command(generation, artworkRequest(item).put("op", "set_provider_artwork")
                        .put("tmdb_id", record.getLong("tmdb_id")).put("data", data))
                }
            } catch (error: Exception) {
                if (error is CancellationException) throw error
            }
        }
        readArtwork(item)
    }

    private fun artworkRequest(item: NowPlaying) = json("op" to "artwork", "id" to item.track.id,
        "video" to item.video, "telegram" to (item.telegramAccount != null),
        "expected_account" to item.telegramAccount)

    private suspend fun readArtwork(item: NowPlaying) {
        val artwork = withContext(io) {
            runCatching {
                val core = checkNotNull(shared)
                val result = core.query(artworkRequest(item))
                val encoded = result.opt("compressed") as? String
                if (encoded != null) {
                    runCatching {
                        val bytes = decodePortable(encoded, 512 * 1024)
                        val data = android.util.Base64.encodeToString(bytes, android.util.Base64.NO_WRAP)
                        result.put("artwork", core.query(json("op" to "validate_artwork", "data" to data)))
                    }
                }
                result
            }.getOrNull()
        }
        var data = artwork?.optJSONObject("artwork")?.optString("data")
        if (data == null && !item.video && item.uri.scheme in setOf("file", "content")) {
            data = withContext(Dispatchers.IO) {
                runCatching {
                    val retriever = android.media.MediaMetadataRetriever()
                    try {
                        retriever.setDataSource(getApplication<Application>(), item.uri)
                        val image = retriever.embeddedPicture?.takeIf { it.size <= 512 * 1024 }
                            ?: return@withContext null
                        val encoded = android.util.Base64.encodeToString(image, android.util.Base64.NO_WRAP)
                        checkNotNull(shared).query(json("op" to "validate_artwork", "data" to encoded)).getString("data")
                    } finally { retriever.release() }
                }.getOrNull()
            }
        }
        screen.update { if (it.now?.id == item.id) it.copy(artwork = data,
            customArtwork = artwork?.optBoolean("custom") == true) else it }
    }

    private fun imageData(uri: Uri): String =
        checkNotNull(getApplication<Application>().contentResolver.openInputStream(uri)).use { input ->
            val output = java.io.ByteArrayOutputStream()
            val buffer = ByteArray(8192)
            while (true) {
                val count = input.read(buffer)
                if (count < 0) break
                check(output.size() + count <= 512 * 1024)
                output.write(buffer, 0, count)
            }
            android.util.Base64.encodeToString(output.toByteArray(), android.util.Base64.NO_WRAP)
        }

    suspend fun playlistArtwork(name: String, account: String): String? = withContext(io) {
        runCatching {
            val core = checkNotNull(shared)
            val result = core.query(json("op" to "playlist_artwork", "name" to name, "expected_account" to account))
            val encoded = result.opt("compressed") as? String
            if (encoded != null) {
                val synced = runCatching {
                    val bytes = decodePortable(encoded, 1536 * 1024)
                    val data = android.util.Base64.encodeToString(bytes, android.util.Base64.NO_WRAP)
                    core.query(json("op" to "validate_playlist_artwork", "data" to data)).getString("data")
                }.getOrNull()
                if (synced != null) return@runCatching synced
            }
            result.optJSONObject("artwork")?.optString("data")
        }.getOrNull()
    }

    fun changePlaylistArtwork(name: String, account: String, uri: Uri?) = runAction("Updating playlist cover") {
        withContext(io) {
            command("set_playlist_artwork", "name" to name, "expected_account" to account,
                "data" to uri?.let(::imageData))
        }
        screen.update { it.copy(notice = "Playlist cover updated.") }
    }

    fun changeArtwork(uri: Uri?, item: NowPlaying) = runAction("Updating artwork") {
        withContext(io) {
            val data = uri?.let(::imageData)
            val core = checkNotNull(shared)
            val generation = core.query(json("op" to "state")).getLong("generation")
            core.command(generation, artworkRequest(item).put("op", "set_artwork").put("data", data))
        }
        readArtwork(item)
    }

    fun joinRoomChannel() = runAction("Joining Telegram channel temporarily") {
        val id = checkNotNull(screen.value.room?.optJSONObject("track")).getString("id")
        checkNotNull(telegram).changeRoomChannel(id)
        screen.update { it.copy(notice = "Telegram channel access is ready.") }
    }

    fun configureRoomBot(token: String?) = runAction("Updating room bot") {
        roomExchange(json("action" to "configure_bot", "token" to token))
    }

    fun room(action: String, name: String = "", invite: String = "", position: Long? = null, username: String? = null) {
        if (actionJob?.isActive == true) return
        runAction("Updating Listen Together") {
            val request = when (action) {
                "create" -> json("action" to action, "name" to name)
                "join" -> json("action" to action, "name" to name, "invite" to invite)
                "queue" -> {
                    val item = checkNotNull(screen.value.now)
                    check(item.telegramAccount != null && !item.video)
                    json("action" to action, "id" to item.track.id, "title" to item.track.title,
                        "artist" to item.track.artist, "duration_ms" to item.track.duration, "play" to false,
                        "username" to username?.takeUnless { it.startsWith("https://") },
                        "invite" to username?.takeIf { it.startsWith("https://") })
                }
                "leave" -> json("action" to action)
                "request_bot" -> json("action" to action, "proof" to NativeWorker.nonce())
                "seek" -> {
                    val playback = checkNotNull(screen.value.room?.optJSONObject("playback"))
                    val duration = playback.optJSONObject("snapshot")?.optLong("duration_ms") ?: 0L
                    val target = (playback.getLong("position_ms") + checkNotNull(position))
                        .coerceIn(0L, duration.takeIf { it > 0 } ?: 86_400_000L)
                    json("action" to "control", "control" to "seek", "position_ms" to target)
                }
                else -> json("action" to "control", "control" to action, "position_ms" to position)
            }
            roomExchange(request)
        }
    }

    fun moderateRoom(member: String, permissions: List<String>?) {
        runAction("Updating room participant") {
            roomExchange(if (permissions == null) json("action" to "remove", "member_id" to member)
                else json("action" to "permissions", "member_id" to member,
                    "permissions" to org.json.JSONArray(permissions)))
        }
    }

    private suspend fun roomExchange(request: JSONObject) {
        if (request.optString("action") == "poll" && !roomLock.tryLock()) return
        if (request.optString("action") != "poll") roomLock.lock()
        try {
            val result = withContext(Dispatchers.IO) { NativeWorker.room(checkNotNull(shared), library.root, request) }
            screen.update { current -> current.copy(
                room = result.takeIf { it.optBoolean("active") || it.optBoolean("recovering") },
                hiddenRoomPlayer = current.hiddenRoomPlayer.takeIf { result.optBoolean("active") },
                notice = if (!result.optBoolean("active") && current.hiddenRoomPlayer != null && current.notice == "Queue dismissed") null else current.notice) }
            if (!result.optBoolean("active") && roomPlayer == screen.value.now?.id && roomPlayer != null) {
                runtime.stop()
                roomMedia = null
                roomPlayer = null
            }
            if (!result.optBoolean("active") && !result.optBoolean("recovering")) {
                try { telegram?.changeRoomChannel(null) }
                catch (error: Exception) { if (error is CancellationException) throw error }
            }
        } finally { roomLock.unlock() }
    }

    suspend fun pollRoom(controller: androidx.media3.session.MediaController?) {
        if (screen.value.room == null) return
        try {
            roomExchange(json("action" to "poll"))
            val room = screen.value.room ?: return
            val track = room.optJSONObject("track") ?: return
            val id = track.getString("id")
            val playback = room.getJSONObject("playback")
            val position = playback.getLong("position_ms")
            val playing = playback.getJSONObject("snapshot").getBoolean("playing")
            if (!playback.optBoolean("connected")) {
                if (controller != null && roomPlayer != null && roomPlayer == screen.value.now?.id &&
                    screen.value.now?.track?.id == controller.currentMediaItem?.mediaId) controller.pause()
                return
            }
            if (roomMedia != id || roomPlayer != screen.value.now?.id) {
                val source = withContext(io) {
                    checkNotNull(shared).query(json("op" to "online_room_source", "id" to id))
                }
                val item = Track("${source.getLong("chat")}:${source.getLong("message")}",
                    track.getString("title"), track.optString("artist"), "", "audio/mpeg", 0,
                    track.optLong("duration"), 0, null, null)
                val bot = source.optJSONObject("bot")
                if (bot != null) {
                    val now = android.os.SystemClock.elapsedRealtime()
                    if (roomMediaRetry?.let { (track, retry) -> track == id && now < retry } == true) return
                    roomMediaRetry = id to (now + 5000)
                }
                runtime.playRoomTrack(id, item, position, playing, source.opt("username") as? String, bot)
                roomMedia = id
                roomPlayer = runtime.now.value?.id
            }
            if (controller != null && roomPlayer == screen.value.now?.id && screen.value.now?.track?.id == controller.currentMediaItem?.mediaId) {
                val sampledPosition = controller.currentPosition
                val playbackState = controller.playbackState
                val directive = withContext(io) {
                    checkNotNull(shared).query(json("op" to "online_room_playback", "id" to id,
                        "position_ms" to sampledPosition, "now_ms" to android.os.SystemClock.elapsedRealtime(),
                        "ready" to (playbackState == androidx.media3.common.Player.STATE_READY),
                        "ended" to (playbackState == androidx.media3.common.Player.STATE_ENDED)))
                }
                if (!directive.optBoolean("active") || roomPlayer != screen.value.now?.id) return
                if (directive.optBoolean("seek")) controller.seekTo(directive.getLong("position_ms"))
                if (controller.playWhenReady != directive.getBoolean("playing"))
                    controller.playWhenReady = directive.getBoolean("playing")
                if (directive.optBoolean("notify_ended") && roomEnded != id) {
                    roomExchange(json("action" to "control", "control" to "ended"))
                    roomEnded = id
                }
            }
        } catch (error: CancellationException) {
            throw error
        } catch (_: Exception) {
            val active = withContext(io) {
                runCatching { checkNotNull(shared).query(json("op" to "online_room", "now_ms" to 0))
                    .let { it.optBoolean("active") || it.optBoolean("recovering") } }.getOrDefault(false)
            }
            if (!active) screen.update { it.copy(hiddenRoomPlayer = null, room = null) }
        }
    }

    fun publishProvider(provider: String, secret: String, passphrase: String) = runAction("Encrypting provider credential") {
        withContext(io) {
            val core = checkNotNull(shared)
            publishProviderCredential(core, provider, secret, passphrase)
        }
        screen.update { it.copy(notice = "Provider credential queued for Online Sync.") }
    }

    fun sync(origin: String? = null, username: String = "", password: String = "", logout: Boolean = false) {
        if (actionJob?.isActive == true || !syncLock.tryLock()) return
        runAction(if (logout) "Signing out of sync" else "Merging settings") {
            try {
                withContext(Dispatchers.IO) {
                    val login = origin?.let { json("origin" to it, "username" to username,
                        "password" to password, "platform" to "android") }
                    NativeWorker.exchange(checkNotNull(shared), library.root, login, logout)
                }
                runtime.activityRevision.value++
                readPreferences()
                if (screen.value.selection.source.telegram) reload(screen.value.offset)
            } finally {
                try {
                    val name = withContext(io) {
                        checkNotNull(shared).query(json("op" to "worker_state")).opt("username") as? String
                    }
                    screen.update { it.copy(syncUser = name) }
                } finally {
                    syncLock.unlock()
                }
            }
        }
    }

    private suspend fun readPreferences() {
        val (prefs, visualizer, presentation) = withContext(io) {
            val core = checkNotNull(shared)
            Triple(core.query(json("op" to "preferences")), core.query(json("op" to "visualizer_settings")),
                core.query(json("op" to "video_presentation")))
        }
        val tools = withContext(io) { checkNotNull(shared).query(json("op" to "video_tools")) }
        runtime.videoTools = tools
        runtime.videoPresentation = presentation
        val previous = screen.value.selection
        savedMusicOrder = prefs.optString("library_sort", "title")
        savedVideoOrder = prefs.optString("video_library_sort", "title")
        val savedOrder = if (previous.source.video) savedVideoOrder else savedMusicOrder
        if (previous.source.saved && previous.sort != savedOrder) select(previous)
        runtime.autoMix.value = prefs.optBoolean("auto_mix")
        runtime.videoAutoplay.value = prefs.optBoolean("video_autoplay", true)
        runtime.videoAutoAdvance.value = prefs.optBoolean("video_auto_advance", true)
        runtime.videoAutoSkip.value = prefs.optBoolean("video_auto_skip", false)
        runtime.videoPitchCorrection.value = prefs.optBoolean("video_pitch_correction", true)
        runtime.defaultVideoSpeed.value = prefs.optDouble("video_speed", 1.0).toFloat()
        runtime.volume.value = (prefs.optDouble("volume", 70.0) / 100).toFloat()
        runtime.repeat.value = prefs.optString("repeat", "off")
        val preloadVideo = prefs.optBoolean("preload_video", true)
        runtime.setPreloadVideo(preloadVideo)
        screen.update { it.copy(volume = runtime.volume.value, repeat = runtime.repeat.value,
            musicOrder = savedMusicOrder, videoOrder = savedVideoOrder,
            automaticUpdates = prefs.optBoolean("automatic_updates", true),
            reducedMotion = prefs.optBoolean("reduced_motion"), preloadVideo = preloadVideo,
            autoMix = runtime.autoMix.value, videoAutoplay = runtime.videoAutoplay.value,
            videoAutoAdvance = runtime.videoAutoAdvance.value, videoPitchCorrection = runtime.videoPitchCorrection.value,
            videoAutoSkip = runtime.videoAutoSkip.value, videoPresentation = presentation, videoTools = tools,
            videoSeekSeconds = prefs.optInt("video_seek_seconds", 10),
            defaultVideoSpeed = runtime.defaultVideoSpeed.value,
            navigationStyle = prefs.optString("navigation_style", "fullWidth"),
            navigationRadius = prefs.optDouble("navigation_radius", 28.0).toFloat(),
            spectrum = visualizer.optString("spectrum", "line"),
            spectrumPalette = visualizer.optString("palette", "prism"),
            visualizerFps = visualizer.optInt("fps", 30),
            visualizerMotion = visualizer.optBoolean("songMotion", true),
            visualizerSettings = visualizer,
            startInVideo = prefs.optString("default_interface") == "video",
            automaticLyrics = prefs.optBoolean("automatic_lyrics", true),
            lyricsFirst = LyricSource.fromPreference(prefs.optString("lyrics_first")) ?: LyricSource.Lrclib,
            lyricsFallback = LyricSource.fromPreference(prefs.optString("lyrics_fallback")),
            translationFirst = LyricTranslator.entries.firstOrNull { it.preference == prefs.optString("translation_first") },
            translationDirection = prefs.optString("translation_direction", "japaneseEnglish")) }
    }

    private fun command(op: String, vararg fields: Pair<String, Any?>): JSONObject {
        val session = checkNotNull(shared)
        val generation = session.query(json("op" to "state")).getLong("generation")
        return session.command(generation, json("op" to op, *fields))
    }

    fun message(message: String?) { screen.update { it.copy(error = message) } }
    fun clearNotice() { screen.update { it.copy(notice = null) } }
    fun cancel() { actionJob?.cancel() }

    private fun runAction(label: String, action: suspend () -> Unit) {
        if (actionJob?.isActive == true) return
        actionJob = viewModelScope.launch {
            screen.update { it.copy(task = label, error = null) }
            try { action() }
            catch (error: Exception) {
                if (error is CancellationException) throw error
                // Provider and vault exceptions can contain secrets or private paths.
                screen.update { it.copy(error = "$label failed. Check the connection or file access and try again.") }
            } catch (_: LinkageError) {
                screen.update { it.copy(error = "The bundled native library could not be loaded.") }
            } finally {
                screen.update { it.copy(task = null) }
            }
        }
    }

    private data class Browse(val selection: Selection, val page: Page,
                              val channels: List<Channel>, val folder: String?, val playlists: List<String>)
}
