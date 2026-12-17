package com.auralis.siam.nativeapp

import android.app.Application
import android.net.Uri
import android.view.Surface
import app.auralis.core.AuralisSession
import java.io.File
import org.json.JSONObject
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.TimeoutCancellationException
import kotlinx.coroutines.channels.Channel as ActivityChannel
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

class NativeApplication : Application() {
    internal val runtime by lazy { NativeRuntime(this) }
}

internal data class OfflineDownload(val title: String, val failed: Boolean = false)

internal class NativeRuntime(app: Application) {
    val library = Library(app)
    private val identityContext = app.applicationContext
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.IO)
    val activity = PlaybackActivityStore(library.root)
    val activityRevision = MutableStateFlow(0L)
    val activityError = MutableStateFlow(false)
    private val activityWrites = ActivityChannel<List<PlaybackActivity>>(ActivityChannel.UNLIMITED)
    private val state = Mutex()
    private val offlineLock = Mutex()
    private val downloadRevision = MutableStateFlow(0L)
    val offlineDownload = MutableStateFlow<OfflineDownload?>(null)
    val offlineSaved = MutableStateFlow(0L)
    private var session: AuralisSession? = null
    private var telegram: Telegram? = null
    private var order: PlayOrder? = null
    private var preload: Job? = null
    private var preloadVideo = true
    private var playId = 0L
    // State used by the foreground media service and the Compose activity.
    val now = MutableStateFlow<NowPlaying?>(null)
    val videoSurface = MutableStateFlow<Surface?>(null)
    var videoControls: Pair<Long, MpvPlayer>? = null
    @Volatile var videoTools = JSONObject()
    @Volatile var videoPresentation = JSONObject()

    suspend fun videoHdrCommands(profile: String): List<Array<String>> = withContext(Dispatchers.IO) {
        if (profile == "off") return@withContext emptyList()
        val plan = session?.query(json("op" to "video_hdr_plan", "profile" to profile)) ?: return@withContext emptyList()
        val options = plan.getJSONObject("options")
        val shaders = plan.getJSONArray("shaders")
        buildList {
            for (key in options.keys()) add(arrayOf("set", key, options.getString(key)))
            for (index in 0 until shaders.length()) {
                val name = shaders.getString(index)
                val file = File(identityContext.cacheDir, "auralis-hdr/$name")
                file.parentFile?.mkdirs()
                if (!file.isFile || file.length() == 0L) {
                    identityContext.assets.open("hdr-toys/$name").use { input ->
                        file.outputStream().use { output -> input.copyTo(output) }
                    }
                }
                add(arrayOf("change-list", "glsl-shaders", "append", file.path))
            }
        }
    }
    val volume = MutableStateFlow(.70f)
    val repeat = MutableStateFlow("off")
    val shuffled = MutableStateFlow(false)
    val playbackError = MutableStateFlow<String?>(null)
    val savedQueue = MutableStateFlow(false)

    init {
        scope.launch {
            val pending = mutableListOf<PlaybackActivity>()
            val portable = ArrayDeque<ScopedActivityBatch>()
            for (batch in activityWrites) {
                pending.addAll(batch)
                batch.groupBy { it.item.telegramAccount }.forEach { (account, samples) ->
                    samples.chunked(100).forEach { entries ->
                        portable.addLast(ScopedActivityBatch(java.util.UUID.randomUUID().toString(), account, entries))
                    }
                }
                var failed = false
                try {
                    activity.record(pending)
                    pending.clear()
                } catch (_: java.io.IOException) {
                    failed = true
                } catch (_: org.json.JSONException) {
                    failed = true
                    // Preserve the unreadable file and retry after it becomes available.
                }
                try {
                    while (portable.isNotEmpty()) {
                        savePortableActivity(portable.first())
                        portable.removeFirst()
                    }
                } catch (_: app.auralis.core.AuralisError) {
                    failed = true
                }
                activityRevision.value++
                activityError.value = failed
            }
        }
    }

    private data class ScopedActivityBatch(val id: String, val account: String?, val entries: List<PlaybackActivity>)

    private suspend fun savePortableActivity(batch: ScopedActivityBatch) = state.withLock {
        val core = session ?: return@withLock
        if (batch.account != null && telegram?.account?.value != batch.account) return@withLock
        val samples = org.json.JSONArray()
        for (entry in batch.entries) {
            val track = entry.item.track
            samples.put(json("media" to json("id" to track.id, "title" to track.title.take(1000),
                "artist" to (if (entry.item.video) track.source else track.artist).take(1000),
                "telegram" to (batch.account != null), "video" to entry.item.video),
                "at_ms" to entry.at, "position_ms" to entry.position.coerceAtLeast(0),
                "duration_ms" to entry.duration.coerceAtLeast(0),
                "milliseconds" to entry.sample.milliseconds, "new_play" to entry.sample.newPlay))
        }
        val generation = core.query(json("op" to "state")).getLong("generation")
        try {
            core.command(generation, json("op" to "record_playback_samples", "batch" to batch.id,
                "expected_account" to batch.account, "samples" to samples))
        } catch (error: app.auralis.core.AuralisError) {
            if (error.code != "stale_generation" || batch.account == null ||
                core.query(json("op" to "telegram_session")).optString("saved_account") == batch.account) throw error
        }
    }

    suspend fun syncedActivity(imported: Boolean = false): JSONObject? = withContext(Dispatchers.IO) {
        session?.query(json("op" to if (imported) "imported_flutter_activity" else "worker_activity"))?.takeIf { it.optBoolean("available") }
    }

    fun recordActivity(batch: List<PlaybackActivity>) {
        if (batch.isNotEmpty()) activityWrites.trySend(batch)
    }

    suspend fun videoTimeline(item: NowPlaying): JSONObject? = withContext(Dispatchers.IO) {
        val account = item.telegramAccount
        try {
            session?.query(json("op" to "video_timeline", "id" to item.track.id,
                "telegram" to (account != null), "expected_account" to account))

        } catch (_: app.auralis.core.AuralisError) { null }
    }

    suspend fun importedVideoHistory(): org.json.JSONObject? = state.withLock {
        val account = telegram?.account?.value ?: return@withLock null
        try {
            session?.query(json("op" to "playback_activity_history", "telegram" to true,
                "video" to true, "limit" to 20, "expected_account" to account))
        } catch (_: app.auralis.core.AuralisError) { null }
    }

    suspend fun initialize(): Pair<AuralisSession, Telegram> = withContext(Dispatchers.IO) {
        state.withLock {
            val core = session ?: AuralisSession(File(library.root, "application-v1.sqlite3").path, null)
                .also { session = it }
            val transport = telegram ?: Telegram(library, core, scope).also {
                telegram = it
                observeDownloads(core, it)
            }
            savedQueue.value = library.hasSavedQueue()
            core to transport
        }
    }

    private fun observeDownloads(core: AuralisSession, client: Telegram) {
        scope.launch {
            combine(client.status, client.account, downloadRevision) { status, account, _ ->
                account.takeIf { status == "authorizationStateReady" }
            }.collectLatest { account ->
                if (account == null) {
                    offlineDownload.value = null
                    return@collectLatest
                }
                offlineLock.withLock {
                    var title = "Telegram download"
                    try {
                        val download = pendingDownload(core, account)
                        if (download == null) {
                            offlineDownload.value = null
                            return@withLock
                        }
                        val track = Track.decode(download.getJSONObject("track"))
                        val video = download.getBoolean("video")
                        title = track.title
                        offlineDownload.value = OfflineDownload(title)
                        val source = if (video) Source.SavedVideo else Source.SavedMusic
                        if (library.available(track, source, account) == null) {
                            client.saveOffline(track, video, account)
                        }
                        setPendingDownload(core, account, null)
                        offlineSaved.update { it + 1 }
                        offlineDownload.value = null
                    } catch (_: TimeoutCancellationException) {
                        offlineDownload.value = OfflineDownload(title, failed = true)
                    } catch (error: CancellationException) {
                        throw error
                    } catch (_: Exception) {
                        offlineDownload.value = OfflineDownload(title, failed = true)
                    }
                }
            }
        }
    }

    private fun pendingDownload(core: AuralisSession, account: String): org.json.JSONObject? =
        core.query(json("op" to "android_download", "expected_account" to account)).optJSONObject("download")

    private fun setPendingDownload(core: AuralisSession, account: String, download: org.json.JSONObject?) {
        val generation = core.query(json("op" to "state")).getLong("generation")
        core.command(generation, json("op" to "set_android_download", "expected_account" to account,
            "download" to download))
    }

    suspend fun queueDownload(track: Track, video: Boolean) = withContext(Dispatchers.IO) {
        val client = checkNotNull(telegram)
        val account = checkNotNull(client.account.value)
        check(offlineLock.tryLock()) { "A download is already running." }
        try {
            val core = checkNotNull(session)
            check(pendingDownload(core, account) == null) { "Finish or cancel the current download first." }
            setPendingDownload(core, account, json("track" to track.downloadRecord(), "video" to video))
            downloadRevision.update { it + 1 }
        } finally {
            offlineLock.unlock()
        }
    }

    fun retryDownload() {
        if (offlineDownload.value?.failed == true) {
            offlineDownload.update { it?.copy(failed = false) }
            downloadRevision.update { it + 1 }
        }
    }

    suspend fun cancelDownload() = withContext(Dispatchers.IO) {
        val account = telegram?.account?.value ?: return@withContext
        setPendingDownload(checkNotNull(session), account, null)
        downloadRevision.update { it + 1 }
    }

    private fun lyricRequest(op: String, item: NowPlaying): org.json.JSONObject? {
        // Older downloaded copies can have Telegram IDs without a verified account.
        if (item.telegramAccount == null && Regex("-?\\d{1,19}:\\d{1,19}").matches(item.track.id)) return null
        return json("op" to op, "id" to item.track.id, "telegram" to (item.telegramAccount != null),
            "expected_account" to item.telegramAccount)
    }

    suspend fun savedLyricSource(item: NowPlaying, direction: String): org.json.JSONObject? =
        withContext(Dispatchers.IO) {
            val request = lyricRequest("saved_lyric_source", item) ?: return@withContext null
            val core = session ?: return@withContext null
            request.put("direction", direction)
            var saved = core.query(request)
            if (item.telegramAccount != null) {
                try {
                    val generation = core.query(json("op" to "state")).getLong("generation")
                    val record = core.query(json("op" to "worker_lyrics", "id" to item.track.id,
                        "expected_account" to item.telegramAccount))
                    val portable = record.opt("compressed") as? String
                    if (portable != null) {
                        val text = decodePortable(portable, 2 * 1024 * 1024).decodeToString(throwOnInvalidSequence = true)
                        core.command(generation, json("op" to "install_synced_lyrics", "id" to item.track.id,
                            "expected_account" to item.telegramAccount, "text" to text,
                            "portable_revision" to record.getString("portable_revision")))
                        saved = core.query(request)
                    }
                } catch (error: Exception) {
                    if (error is kotlinx.coroutines.CancellationException) throw error
                }
            }
            saved.takeIf { it.optBoolean("found") }
        }

    suspend fun translateDeepL(item: NowPlaying, direction: String, credential: String, fromSync: Boolean): List<String> =
        withContext(Dispatchers.IO) {
            val core = checkNotNull(session)
            val secret = if (fromSync) syncedDeepL(core, credential) else credential
            val request = checkNotNull(lyricRequest("prepare_lyric_translation", item))
            val plan = core.query(request.put("deepl", true).put("direction", direction))
            val existing = plan.optJSONArray("translation")
            val lines = MutableList(plan.getInt("line_count")) { index -> existing?.optString(index).orEmpty() }
            var changed = false
            for (batch in plan.optJSONArray("requests").objects()) {
                kotlinx.coroutines.currentCoroutineContext().ensureActive()
                val indices = batch.getJSONArray("indices")
                val response = NativeWorker.deepL(batch, secret)
                val translated = core.query(json("op" to "lyric_translation_response", "provider" to "deep_l",
                    "count" to indices.length(), "response" to response)).getJSONArray("lines")
                for (index in 0 until indices.length()) {
                    val target = indices.getInt(index)
                    if (lines[target].isEmpty()) {
                        lines[target] = translated.getString(index)
                        changed = true
                    }
                }
            }
            if (changed) saveTranslation(item, plan.getString("revision"), plan.getString("direction"), lines)
            lines
        }

    suspend fun saveLyrics(item: NowPlaying, text: String, qrc: Boolean, publish: Boolean = false): Unit = withContext(Dispatchers.IO) {
        val request = lyricRequest("save_lyrics", item) ?: return@withContext
        val core = session ?: return@withContext
        val generation = core.query(json("op" to "state")).getLong("generation")
        core.command(generation, request.put("text", text).put("qrc", qrc).put("publish", publish))
    }

    suspend fun saveTranslation(item: NowPlaying, revision: String, direction: String, lines: List<String>): Unit =
        withContext(Dispatchers.IO) {
            val request = lyricRequest("save_lyric_translation", item) ?: return@withContext
            val core = session ?: return@withContext
            val generation = core.query(json("op" to "state")).getLong("generation")
            core.command(generation, request.put("revision", revision).put("direction", direction)
                .put("lines", org.json.JSONArray(lines)))
        }

    suspend fun play(track: Track, nextOrder: PlayOrder, account: String?) = withContext(Dispatchers.IO) {
        state.withLock {
            check(!nextOrder.source.accountScoped || account == telegram?.account?.value)
            val uri = available(track, nextOrder.source)
            check(!nextOrder.source.accountScoped || account == telegram?.account?.value)
            publish(track, nextOrder, uri)
            library.rememberQueue(nextOrder, telegram?.account?.value)
            rememberPortable(nextOrder)
            savedQueue.value = nextOrder.snapshot != null
        }
    }

    val autoMix = MutableStateFlow(false)
    val videoAutoplay = MutableStateFlow(true)
    val videoAutoAdvance = MutableStateFlow(true)
    val videoAutoSkip = MutableStateFlow(false)
    val videoPitchCorrection = MutableStateFlow(true)
    val defaultVideoSpeed = MutableStateFlow(1f)
    val audioProfile = kotlinx.coroutines.flow.MutableStateFlow<JSONObject?>(null)

    suspend fun playRoomTrack(
        id: String, track: Track, position: Long, playing: Boolean, username: String?, bot: JSONObject?,
    ) = withContext(Dispatchers.IO) {
        state.withLock {
            val account = checkNotNull(telegram?.account?.value)
            val uri = when {
                bot != null -> TelegramPlayback.select(checkNotNull(telegram).streamRoomBot(id, track, bot))
                username != null -> TelegramPlayback.select(checkNotNull(telegram).streamRoom(track, username))
                else -> available(track, Source.Music)
            }
            check(telegram?.account?.value == account)
            preload?.cancel()
            order = null
            shuffled.value = false
            now.value = NowPlaying(++playId, uri, track, false, position, account, startPaused = !playing)
        }
    }

    suspend fun restoreQueue() = withContext(Dispatchers.IO) {
        state.withLock {
            val account = telegram?.account?.value
            val queue = checkNotNull(library.restoreQueue(account)) {
                "The saved queue is unavailable. Reconnect the account or choose media from the library."
            }
            val track = checkNotNull(queue.track(queue.selected))
            val uri = available(track, queue.source)
            check(!queue.source.accountScoped || telegram?.account?.value == account)
            publish(track, queue, uri)
        }
    }

    suspend fun restorePortableQueue() = withContext(Dispatchers.IO) {
        val account = checkNotNull(telegram?.account?.value)
        val core = checkNotNull(session)
        val read = runCatching { core.query(json("op" to "queue_manifests", "expected_account" to account)) }.getOrNull()
        val result = read?.let {
            core.query(json("op" to "project_queue_manifests", "expected_account" to account,
                "expected_worker" to it.getString("owner"), "records" to NativeWorker.portableManifestRecords(it)))
        }
        val wire = result?.optJSONObject("queue") ?: if (result?.optBoolean("explicit_current") == true) null
            else core.query(json("op" to "portable_queue", "expected_account" to account)).optJSONObject("queue")
        checkNotNull(wire) { "There is no shared music queue." }
        val tracks = wire.optJSONArray("tracks").objects().map(Track::decode)
        state.withLock {
            check(telegram?.account?.value == account) { "The Telegram account changed." }
            val selection = wire.getInt("selected")
            val queue = PlayOrder(Source.Music, tracks.size, selection, read = tracks::getOrNull,
                shuffled = wire.optBoolean("shuffled"))
            val track = checkNotNull(queue.track(selection))
            val uri = available(track, Source.Music)
            publish(track, queue, uri)
        }
    }

    private fun rememberPortable(queue: PlayOrder) {
        if (queue.source != Source.Music) return
        val account = telegram?.account?.value ?: return
        val core = session ?: return
        try {
            val data = library.portableQueue(queue, account)
            val generation = core.query(json("op" to "state")).getLong("generation")
            core.command(generation, json("op" to "save_portable_queue", "queue" to data,
                "expected_account" to account))
        } catch (_: app.auralis.core.AuralisError) { }
        catch (_: IllegalStateException) { }
        catch (_: org.json.JSONException) { }
    }

    private fun bindLocalMedia(track: Track, source: Source, uri: Uri) {
        if (source != Source.DeviceMusic && source != Source.DeviceVideo) return
        val core = session ?: return
        try {
            val digest = com.auralis.siam.LocalMediaIdentity.read(identityContext, uri) ?: return
            val generation = core.query(json("op" to "state")).getLong("generation")
            core.command(generation, json("op" to "bind_local_media", "id" to track.id, "digest" to digest))
        } catch (_: java.io.IOException) {
        } catch (_: SecurityException) {
        } catch (_: app.auralis.core.AuralisError) {
        }
    }

    private fun publish(track: Track, queue: PlayOrder, uri: Uri) {
        bindLocalMedia(track, queue.source, uri)
        order = queue
        shuffled.value = queue.shuffled
        now.value = NowPlaying(++playId, uri, track, queue.source.video, resume(track, queue.source),
            telegramAccount = telegram?.account?.value.takeIf { queue.source.accountScoped })
        prime(queue)
    }

    internal data class MixCandidate(
        val previous: Long, val order: PlayOrder, val position: Int, val track: Track,
        val uri: Uri, val account: String?,
    )

    suspend fun prepareMix(expected: Long): MixCandidate? = withContext(Dispatchers.IO) {
        val target = state.withLock {
            val item = now.value?.takeIf { it.id == expected && !it.video } ?: return@withLock null
            val queue = order?.takeIf { !it.source.video && it.count > 1 } ?: return@withLock null
            if (!autoMix.value || repeat.value == "one") return@withLock null
            val position = queueDestination(queue, 1, automatic = true)
                ?.takeIf { it != queue.selected } ?: return@withLock null
            val track = queue.track(position)?.takeIf { it.id != item.track.id } ?: return@withLock null
            MixCandidate(expected, queue, position, track, Uri.EMPTY, item.telegramAccount)
        } ?: return@withContext null
        val source = target.order.source
        val local = library.available(target.track, source, target.account)
        val stream = if (local == null && source.telegram && telegram?.account?.value == target.account) {
            telegram?.stream(target.track, video = false)
        } else null
        state.withLock {
            if (!mixIsCurrent(target)) return@withLock null
            val uri = local ?: stream?.let(TelegramPlayback::prepare) ?: return@withLock null
            target.copy(uri = uri)
        }
    }

    private fun mixIsCurrent(mix: MixCandidate): Boolean {
        val queue = order ?: return false
        return autoMix.value && repeat.value != "one" && queue === mix.order &&
            now.value?.id == mix.previous &&
            (!queue.source.accountScoped || telegram?.account?.value == mix.account) &&
            queueDestination(queue, 1, automatic = true) == mix.position
    }

    suspend fun commitMix(mix: MixCandidate, position: Long): Boolean = withContext(Dispatchers.IO) {
        state.withLock {
            if (!mixIsCurrent(mix)) return@withLock false
            val item = checkNotNull(now.value)
            val queue = mix.order
            if (mix.uri.scheme == TelegramPlayback.SCHEME && TelegramPlayback.lookup(mix.uri) == null) {
                return@withLock false
            }
            saveBookmark(item, 0, 0, queue.source)
            if (!TelegramPlayback.promote(mix.uri)) return@withLock false
            queue.select(mix.position)
            bindLocalMedia(mix.track, queue.source, mix.uri)
            now.value = NowPlaying(++playId, mix.uri, mix.track, false, position, mix.account, mixedFrom = item.id)
            rememberPortable(queue)
            prime(queue)
            true
        }
    }

    suspend fun nextPreview(id: Long): Triple<Int, Int, Track>? = withContext(Dispatchers.IO) {
        state.withLock {
            val item = now.value?.takeIf { it.id == id } ?: return@withLock null
            val queue = order ?: return@withLock null
            if (queue.source.accountScoped && item.telegramAccount != telegram?.account?.value) return@withLock null
            val index = queue.selected + 1
            if (index >= queue.count) return@withLock null
            queue.track(index)?.let { Triple(index, queue.count - index, it) }
        }
    }

    suspend fun queueWindow(id: Long, offset: Int?): Triple<Int, Int, List<Pair<Int, Track>>> = withContext(Dispatchers.IO) {
        state.withLock {
            val item = now.value?.takeIf { it.id == id }
            val queue = order
            if (item == null || queue == null || queue.source.accountScoped && item.telegramAccount != telegram?.account?.value) {
                return@withLock Triple(0, 0, emptyList())
            }
            val start = (offset ?: queue.selected / 20 * 20).coerceIn(0, (queue.count - 1).coerceAtLeast(0))
            Triple(start, queue.count, (start until minOf(start + 20, queue.count)).mapNotNull { position ->
                queue.track(position)?.let { position to it }
            })
        }
    }

    suspend fun advance(step: Int, automatic: Boolean, expected: Long? = null, selected: Int? = null) = withContext(Dispatchers.IO) {
        state.withLock {
            if (expected != null && expected != now.value?.id) return@withLock
            val queue = order ?: return@withLock
            if (queue.source.accountScoped && now.value?.telegramAccount != telegram?.account?.value) return@withLock
            if (queue.count == 0) return@withLock
            if (automatic && (queue.source.video || repeat.value != "one")) {
                now.value?.let { saveBookmark(it, 0, 0, queue.source) }
            }
            val next = selected ?: queueDestination(queue, step, automatic)
            val track = if (next != null) queue.track(next) else null
            if (track == null || next == null) {
                if (automatic) clearSavedQueue()
                return@withLock
            }
            val account = now.value?.telegramAccount
            val uri = available(track, queue.source)
            if (queue.source.accountScoped && account != telegram?.account?.value) return@withLock
            queue.select(next)
            bindLocalMedia(track, queue.source, uri)
            val resumeAt = if (queue.source.video) resume(track, queue.source) else 0L
            now.value = NowPlaying(++playId, uri, track, queue.source.video, resumeAt,
                telegramAccount = telegram?.account?.value.takeIf { queue.source.accountScoped })
            rememberPortable(queue)
            prime(queue)
        }
    }

    fun serviceAdvance(id: Long, step: Int, automatic: Boolean = false) {
        scope.launch {
            try { advance(step, automatic = automatic, expected = id) }
            catch (error: CancellationException) { throw error }
            catch (_: Exception) { playbackError.value = "The next file could not be opened." }
        }
    }

    fun bookmark(id: Long, position: Long, duration: Long) {
        scope.launch {
            state.withLock {
                val item = now.value?.takeIf { it.id == id } ?: return@withLock
                saveBookmark(item, position, duration, order?.source ?: return@withLock)
            }
        }
    }

    private fun saveBookmark(item: NowPlaying, position: Long, duration: Long, source: Source) {
        if (position < 0 || duration < 0) return
        val core = session ?: return
        try {
            val generation = core.query(json("op" to "state")).getLong("generation")
            core.command(generation, json("op" to "save_playback_bookmark", "telegram" to source.accountScoped,
                "video" to source.video, "expected_account" to item.telegramAccount, "bookmark" to json("id" to item.track.id,
                    "position_ms" to position, "duration_ms" to duration)))
        } catch (_: app.auralis.core.AuralisError) {
            // A stale account must not publish a bookmark into the new account.
        }
    }

    private fun resume(track: Track, source: Source): Long {
        return try {
            session?.query(json("op" to "playback_bookmark", "telegram" to source.accountScoped,
                "video" to source.video, "id" to track.id))?.optLong("position_ms") ?: 0L
        } catch (_: app.auralis.core.AuralisError) { 0L }
    }

    suspend fun shuffle() = withContext(Dispatchers.IO) {
        state.withLock {
            val queue = order ?: return@withLock
            val updated = queue.shuffle(!shuffled.value)
            shuffled.value = updated
            rememberPortable(queue)
            prime(queue)
        }
    }

    private data class DismissedMusic(val item: NowPlaying, val order: PlayOrder,
        val account: String?, val position: Long, val paused: Boolean, val shuffle: Boolean, val expires: Long)
    private var dismissedMusic: DismissedMusic? = null

    suspend fun dismissMusic(expected: Long, position: Long, paused: Boolean): Boolean = withContext(Dispatchers.IO) {
        state.withLock {
            val item = now.value?.takeIf { it.id == expected && !it.video } ?: return@withLock false
            val queue = order?.takeIf { !it.source.video } ?: return@withLock false
            val snapshot = DismissedMusic(item, queue, telegram?.account?.value, position.coerceAtLeast(0),
                paused, shuffled.value, android.os.SystemClock.elapsedRealtime() + 6000)
            dismissedMusic = snapshot
            preload?.cancel(); now.value = null; order = null; shuffled.value = false
            TelegramPlayback.clear(); clearSavedQueue()
            scope.launch {
                kotlinx.coroutines.delay(6000)
                state.withLock { if (dismissedMusic === snapshot) dismissedMusic = null }
            }
            true
        }
    }

    suspend fun undoDismissMusic(): Boolean = withContext(Dispatchers.IO) {
        state.withLock {
            val saved = dismissedMusic ?: return@withLock false
            dismissedMusic = null
            if (now.value != null || playId != saved.item.id || saved.account != telegram?.account?.value ||
                android.os.SystemClock.elapsedRealtime() > saved.expires) return@withLock false
            val track = saved.order.track(saved.order.selected)?.takeIf { it.id == saved.item.track.id } ?: return@withLock false
            val uri = available(track, saved.order.source)
            if (saved.account != telegram?.account?.value) return@withLock false
            bindLocalMedia(track, saved.order.source, uri)
            order = saved.order; shuffled.value = saved.shuffle
            now.value = saved.item.copy(id = ++playId, uri = uri, resumeMs = saved.position, startPaused = saved.paused, mixedFrom = null)
            library.rememberQueue(saved.order, saved.account); savedQueue.value = saved.order.snapshot != null
            rememberPortable(saved.order); prime(saved.order)
            true
        }
    }

    suspend fun stop() = withContext(Dispatchers.IO) {
        state.withLock {
            dismissedMusic = null
            preload?.cancel()
            now.value = null
            order = null
            shuffled.value = false
            TelegramPlayback.clear()
            clearSavedQueue()
        }
    }

    private fun clearSavedQueue() {
        library.rememberQueue(null, null)
        savedQueue.value = false
    }

    private suspend fun available(track: Track, source: Source): Uri {
        val local = library.available(track, source, telegram?.account?.value)
        if (local != null) {
            TelegramPlayback.clear()
            return local
        }
        check(source.telegram) { "Grant access to this folder again or download the file again." }
        return TelegramPlayback.select(checkNotNull(telegram).stream(track, source.video))
    }

    suspend fun setPreloadVideo(enabled: Boolean) = withContext(Dispatchers.IO) {
        state.withLock {
            if (preloadVideo != enabled) {
                preloadVideo = enabled
                order?.takeIf { it.source.video }?.let(::prime)
            }
        }
    }

    private fun queueDestination(queue: PlayOrder, step: Int, automatic: Boolean): Int? {
        val result = session?.query(json("op" to "queue_destination", "count" to queue.count,
            "selected" to queue.selected, "step" to step, "repeat" to repeat.value, "automatic" to automatic))
        return result?.takeUnless { it.isNull("index") }?.getInt("index")
    }

    private fun prime(queue: PlayOrder) {
        preload?.cancel()
        if (!queue.source.telegram || repeat.value == "one" || queue.count <= 1 ||
            (queue.source.video && !preloadVideo)) return
        val generation = now.value?.id
        val index = try { queueDestination(queue, 1, automatic = false) }
            catch (_: app.auralis.core.AuralisError) { null } ?: return
        preload = scope.launch {
            try {
                val track = queue.track(index) ?: return@launch
                if (now.value?.id != generation || library.available(track, queue.source, telegram?.account?.value) != null) return@launch
                val file = checkNotNull(telegram).stream(track, queue.source.video)
                if (!TelegramPlayback.isActive(file.id) && now.value?.id == generation) file.prime()
            } catch (error: CancellationException) { throw error }
            catch (_: Exception) { /* A speculative request must not interrupt playback. */ }
        }
    }
}
