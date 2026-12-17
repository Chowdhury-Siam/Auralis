package com.auralis.siam.nativeapp

import android.content.Context
import android.net.Uri
import app.auralis.core.MediaRepository
import com.auralis.siam.DeviceDocumentTree
import java.io.File
import kotlinx.coroutines.ensureActive
import kotlin.coroutines.coroutineContext
import org.json.JSONArray
import org.json.JSONObject

internal fun json(vararg pairs: Pair<String, Any?>): JSONObject = JSONObject().apply {
    pairs.forEach { (name, value) -> put(name, value ?: JSONObject.NULL) }
}

internal fun JSONArray?.objects(): List<JSONObject> = if (this == null) emptyList() else
    (0 until length()).mapNotNull(::optJSONObject)

internal enum class Source(val label: String, val telegram: Boolean = false, val video: Boolean = false) {
    Music("Music", telegram = true),
    Video("Video", telegram = true, video = true),
    DeviceMusic("On Device"),
    DeviceVideo("Device video", video = true),
    SavedMusic("Downloads"),
    SavedVideo("Saved video", video = true);
    val saved: Boolean get() = this == SavedMusic || this == SavedVideo
    val accountScoped: Boolean get() = telegram || saved
}

internal data class Channel(val id: Long, val title: String, val revision: Long = 0)
internal data class Track(
    val id: String, val title: String, val artist: String, val source: String, val mime: String,
    val size: Long, val duration: Long, val date: Long, val preview: String?, val path: String?,
    val album: String = "",
) {
    fun downloadRecord() = json("id" to id, "title" to title, "artist" to artist, "source" to source,
        "mime" to mime, "size" to size, "duration" to duration, "date" to date, "preview" to preview)

    companion object {
        fun decode(row: JSONObject) = Track(
            row.getString("id"), row.optString("title"), row.optString("artist"), row.optString("source"),
            row.optString("mime", "application/octet-stream"), row.optLong("size"),
            row.optLong("duration", row.optLong("duration_seconds") * 1000),
            row.optLong("date"), row.optString("preview").takeUnless { it == "null" || it.isEmpty() },
            row.optString("uri", row.optString("path")).takeUnless { it == "null" || it.isEmpty() },
            row.optString("album").takeUnless { it == "null" }.orEmpty(),
        )
    }
}

internal enum class MusicView(val wire: String, val label: String) {
    Songs("songs", "Songs"), Artists("artists", "Artists"), Albums("albums", "Albums"),
    Favorites("favorites", "Favorites"), Playlists("ordered", "Playlists"),
}
internal data class MusicGroup(val name: String, val count: Int)
internal data class VideoGroup(val id: String, val title: String, val count: Int)

internal data class SeriesTicket(val id: Long, val revision: Long, val editions: List<String>)
internal data class Page(val count: Int, val revision: Any?, val tracks: List<Track>,
                         val series: SeriesTicket? = null, val groups: List<MusicGroup> = emptyList(),
                         val mixed: Boolean = false, val collections: List<VideoGroup> = emptyList(), val projection: String? = null)

internal data class HomeContent(
    val account: String, val video: Boolean, val channels: List<Channel>,
    val revision: Any?, val featured: List<Track>, val recent: List<Track>,
    val familiar: Boolean,
)

internal class PlayOrder(
    val source: Source, val count: Int, selected: Int,
    private val read: (Int) -> Track?,
    private val commit: (Int) -> Boolean = { true },
    private val reorder: ((Boolean) -> JSONObject)? = null,
    val snapshot: Long? = null,
    val shuffled: Boolean = false,
) {
    var selected = selected
        private set

    fun track(position: Int): Track? = if (position in 0 until count) read(position) else null

    fun select(position: Int) {
        check(position in 0 until count && commit(position)) { "The playback order changed." }
        selected = position
    }

    fun shuffle(enabled: Boolean): Boolean {
        val updated = reorder?.invoke(enabled) ?: return false
        selected = updated.getInt("selected")
        return updated.getBoolean("shuffled")
    }
}

internal class Library(private val context: Context) {
    // Android's Flutter path_provider support directory is Context.filesDir.
    val root: File get() = context.filesDir
    val telegram = File(root, "telegram")
    private fun offline(account: String): File {
        require(account.matches(Regex("[a-f0-9]{64}")))
        return File(telegram, "accounts/$account/offline")
    }
    private val resolver = context.contentResolver
    private val playback = context.getSharedPreferences("standalone-playback", Context.MODE_PRIVATE)

    fun rememberQueue(order: PlayOrder?, account: String?) {
        val snapshot = order?.snapshot
        val editor = playback.edit().clear()
        if (order != null && snapshot != null && (!order.source.accountScoped || account != null)) {
            editor.putLong("snapshot", snapshot).putString("source", order.source.name)
            if (order.source.accountScoped) editor.putString("account", account)
        }
        editor.apply()
    }

    fun portableQueue(order: PlayOrder, account: String): JSONObject {
        val start = (order.selected / 500) * 500
        val end = minOf(order.count, start + 500)
        val tracks = JSONArray()
        fun put(track: JSONObject) {
            tracks.put(json("id" to track.getString("id"), "title" to track.optString("title"),
                "artist" to track.optString("artist")))
        }
        val ticket = order.snapshot
        if (ticket == null) {
            for (index in start until end) {
                val item = checkNotNull(order.track(index))
                put(json("id" to item.id, "title" to item.title, "artist" to item.artist))
            }
        } else {
            val read = queueCommands(order.source, account)
            for (offset in start until end step 128) {
                val page = checkNotNull(read(json("operation" to "queue_window", "queue" to ticket,
                    "offset" to offset, "limit" to minOf(128, end - offset))))
                page.optJSONArray("rows").objects().forEach(::put)
            }
        }
        return json("tracks" to tracks, "selected" to (order.selected - start), "shuffled" to order.shuffled)
    }

    fun hasSavedQueue(): Boolean = playback.contains("snapshot")

    fun restoreQueue(account: String?): PlayOrder? {
        val name = playback.getString("source", null) ?: return null
        val source = Source.entries.firstOrNull { it.name == name } ?: return null
        if (source.accountScoped && (account == null || account != playback.getString("account", null))) return null
        val id = playback.getLong("snapshot", 0)
        if (id <= 0) return null
        val request = queueCommands(source, account)
        val queue = request(json("operation" to "queue_info", "queue" to id)) ?: return null
        if (queue.has("error")) return null
        return playOrder(source, queue, request)
    }

    private fun queueCommands(source: Source, account: String?): (JSONObject) -> JSONObject? {
        if (source.telegram) {
            val path = repository(checkNotNull(account), source.video).path
            return { MediaRepository.library(path, it) }
        }
        return { command ->
            val envelope = json("op" to "queue", "command" to command)
            if (source == Source.DeviceMusic || source == Source.DeviceVideo) device(envelope)
            else MediaRepository.offline(offline(checkNotNull(account)).path, envelope)
        }
    }

    fun repository(scope: String, video: Boolean): File {
        require(scope.matches(Regex("[a-f0-9]{64}")))
        val folder = File(telegram, "library-index/$scope")
        return File(folder, if (video) "video-history.sqlite3" else "music-history.sqlite3")
    }

    fun channels(scope: String?, video: Boolean): List<Channel> {
        if (scope == null) return emptyList()
        val path = repository(scope, video)
        if (!path.isFile) return emptyList()
        val channels = mutableListOf<Channel>()
        for (offset in 0 until 2048 step 128) {
            val page = MediaRepository.library(path.path, json(
                "operation" to "published_channels", "offset" to offset, "limit" to 128,
            ))?.optJSONArray("channels").objects()
            channels += page.map { Channel(it.getLong("id"), it.getString("title"), it.getLong("revision")) }
            if (page.size < 128) break
        }
        return channels
    }

    fun browse(source: Source, account: String?, channel: Long?, search: String, sort: String,
               offset: Int, revision: Any?, series: SeriesTicket? = null, edition: Int? = null,
               view: MusicView = MusicView.Songs, artist: String? = null, album: String? = null,
               playlist: String? = null, plays: JSONObject? = null, musicChannels: List<Long> = emptyList()): Page {
        val command = json("op" to "page", "video" to source.video,
            "offset" to offset, "limit" to 64, "revision" to revision, "search" to search.take(256))
        val response = when {
            source.telegram -> {
                val chats = if (channel != null) listOf(channel) else if (source == Source.Music) musicChannels else emptyList()
                if (account == null || chats.isEmpty()) return Page(0, null, emptyList())
                val path = repository(account, source.video)
                if (!path.isFile) return Page(0, null, emptyList())
                if (series != null) {
                    val response = checkNotNull(MediaRepository.library(path.path, json(
                        "operation" to "video_series_page", "chat" to channel, "revision" to series.revision,
                        "ticket" to series.id, "edition" to edition, "sort" to sort, "offset" to offset, "limit" to 64,
                    ))) { "The series changed." }
                    val display = response.optJSONArray("presentation")
                    val tracks = response.optJSONArray("rows").objects().mapIndexed { index, row ->
                        val track = Track.decode(row)
                        val title = display?.optJSONArray(index)?.opt(2) as? String
                        if (title == null) track else track.copy(title = title)
                    }
                    return Page(response.optInt("count"), null, tracks, series)
                }
                MediaRepository.library(path.path, json(
                    "channels" to JSONArray(chats), "revision" to revision,
                    "offset" to offset, "limit" to 64, "view" to view.wire,
                    "sort" to sort, "search" to search.take(256), "artist" to artist, "album" to album,
                    "membership" to membership(view, playlist),
                    "video_title" to (source.video && sort == "title"),
                ))
            }
            source == Source.DeviceMusic || source == Source.DeviceVideo -> device(command)
            account != null -> MediaRepository.offline(offline(account).path, command.put("sort", sort).put("plays", plays))
            else -> null
        } ?: return Page(0, null, emptyList())
        check(!response.optBoolean("stale")) { "The library changed. Refresh to continue." }
        val rows = response.optJSONArray("rows").objects()
        if (source == Source.Music && view in setOf(MusicView.Artists, MusicView.Albums)) {
            return Page(response.optInt("count"), response.opt("revision"), emptyList(), groups =
                rows.map { MusicGroup(it.getString("name"), it.getInt("count")) })
        }
        return Page(response.optInt("count"), response.opt("revision"), rows.map(Track::decode))
    }

    fun mixed(account: String, channel: Channel, group: VideoGroup?, search: String, sort: String,
              offset: Int, projection: String?): Page? {
        val path = repository(account, video = true)
        val response = MediaRepository.library(path.path, json("operation" to "video_mixed_window",
            "chat" to channel.id, "revision" to channel.revision, "offset" to offset, "limit" to 64,
            "group" to group?.id, "text" to search.take(256), "projection" to projection,
            "sort" to if (sort == "artist" || sort == "duration") "title" else sort)) ?: return null
        if (group != null) {
            val tracks = response.optJSONArray("tracks").objects().map(Track::decode)
            return Page(response.getInt("count"), JSONArray(listOf(channel.revision)), tracks, mixed = true,
                projection = response.getString("projection"))
        }
        val groups = response.getJSONArray("groups")
        val collections = List(groups.length()) { n ->
            val row = groups.getJSONArray(n)
            VideoGroup(row.getString(0), row.getJSONArray(4).getString(0), row.getInt(1))
        }
        return Page(response.getInt("count"), JSONArray(listOf(channel.revision)),
            emptyList(), mixed = true, collections = collections, projection = response.getString("projection"))
    }

    private fun membership(view: MusicView, playlist: String?): String? = when (view) {
        MusicView.Favorites -> ""
        MusicView.Playlists -> checkNotNull(playlist)
        else -> null
    }

    fun playlists(account: String): List<String> {
        val path = repository(account, video = false)
        if (!path.isFile) return emptyList()
        val ready = MediaRepository.library(path.path, json("operation" to "collections_names"))
        if (ready?.optBoolean("initialized") != true) {
            val file = File(root, "settings.json")
            val legacy = if (file.isFile) {
                check(file.length() <= 16L * 1024 * 1024) { "Settings exceed the migration limit." }
                JSONObject(file.readText())
            } else JSONObject()
            val oldScope = legacy.opt("_nativeMusicCollectionScope") as? String
            val compatible = oldScope == null || oldScope == account
            val existing = if (compatible) legacy.optJSONObject("playlists") else null
            val lists = JSONArray()
            if (existing != null) {
                for (name in existing.keys()) {
                    val items = existing.optJSONArray(name) ?: continue
                    if (name.isNotBlank() && name.length <= 60 && lists.length() < 100) {
                        lists.put(JSONArray(listOf(name, items)))
                    }
                }
            }
            editMusic(account, "collections_import", "only_missing" to true,
                "favorites" to ((if (compatible) legacy.optJSONArray("favoriteIds") else null) ?: JSONArray()),
                "playlists" to lists)
        }
        val names = MediaRepository.library(path.path, json("operation" to "collections_names"))
            ?.optJSONArray("names") ?: return emptyList()
        return List(names.length(), names::getString)
    }

    fun editMusic(account: String, operation: String, vararg fields: Pair<String, Any?>): JSONObject {
        val path = repository(account, video = false)
        check(path.isFile)
        val result = checkNotNull(MediaRepository.library(path.path, json("operation" to operation, *fields)))
        check(!result.has("error"))
        return result
    }

    fun series(account: String, channel: Channel, policy: JSONObject?, pins: JSONObject): SeriesTicket? {
        val path = repository(account, video = true)
        val response = MediaRepository.library(path.path, json(
            "operation" to "video_series_prepare", "chat" to channel.id, "revision" to channel.revision,
            "names" to (policy?.optJSONArray("names") ?: JSONArray(listOf(channel.title))),
            "providers" to (policy?.optJSONArray("providers") ?: JSONArray()), "base" to policy?.opt("base"),
            "pins" to pins,
        )) ?: return null
        return SeriesTicket(response.getLong("ticket"), channel.revision,
            response.optJSONArray("editions").objects().map { it.getString("label") })
    }

    fun home(account: String, video: Boolean, recentIds: List<String>, day: Int, hidden: Set<Long>): HomeContent {
        val channels = channels(account, video).filterNot { it.id in hidden }.take(512)
        val path = repository(account, video)
        if (channels.isEmpty() || !path.isFile) return HomeContent(account, video, channels, null, emptyList(), emptyList(), false)
        val ids = JSONArray(channels.map(Channel::id))
        fun query(view: String, sort: String, limit: Int, wanted: List<String> = emptyList(), membership: String? = null,
                  revision: Any? = null): JSONObject? = MediaRepository.library(path.path, json(
            "channels" to ids, "revision" to revision, "offset" to 0, "limit" to limit,
            "view" to view, "sort" to sort, "search" to "", "ids" to JSONArray(wanted),
            "membership" to membership, "mix_seed" to day))
        val recentPage = if (recentIds.isEmpty()) null else query("ordered", "title", 12, recentIds)
        val recent = recentPage?.optJSONArray("rows").objects().map(Track::decode)
        val favorites = if (video) emptyList() else query("favorites", "title", 128, membership = "")
            ?.optJSONArray("rows").objects().map { it.getString("id") }
        val page = if (video) query("songs", "newest", 4)
            else query("mix", "title", 24, (recentIds + favorites).distinct())
        return HomeContent(account, video, channels, page?.opt("revision"),
            page?.optJSONArray("rows").objects().map(Track::decode).distinctBy(Track::id),
            recent.distinctBy(Track::id), page?.optBoolean("familiar") == true)
    }

    fun captureHome(home: HomeContent, tracks: List<Track>, selected: Int): PlayOrder {
        require(tracks.isNotEmpty() && selected in tracks.indices)
        val source = if (home.video) Source.Video else Source.Music
        val read = queueCommands(source, home.account)
        val query = json("channels" to JSONArray(home.channels.map(Channel::id)),
            "revision" to home.revision, "offset" to 0, "limit" to 64,
            "view" to "ordered", "sort" to "title", "search" to "",
            "ids" to JSONArray(tracks.map(Track::id)))
        val ticket = checkNotNull(read(json("operation" to "queue_create", "selected" to selected,
            "id" to tracks[selected].id, "query" to query))) { "The library changed. Refresh Home." }
        return playOrder(source, ticket, read)
    }

    fun capture(source: Source, account: String?, channel: Long?, sort: String, search: String,
                revision: Any?, position: Int, track: Track, series: SeriesTicket?, edition: Int?,
                view: MusicView, artist: String?, album: String?, playlist: String?, mixed: Boolean,
                projection: String?, plays: JSONObject? = null, musicChannels: List<Long> = emptyList()): PlayOrder {
        val onDevice = source == Source.DeviceMusic || source == Source.DeviceVideo
        val ticket: JSONObject?
        val read = queueCommands(source, account)
        if (source.telegram) {
            val chat = channel
            val chats = if (chat != null) listOf(chat) else if (source == Source.Music) musicChannels else emptyList()
            check(chats.isNotEmpty())
            val command = if (mixed) {
                json("operation" to "video_mixed_capture", "chat" to chat,
                    "revision" to (revision as JSONArray).getLong(0), "media" to track.id, "projection" to projection)
            } else if (series != null) {
                json("operation" to "video_series_capture", "chat" to chat, "revision" to series.revision,
                    "ticket" to series.id, "edition" to edition, "sort" to sort, "media" to track.id)
            } else if (source.video && search.isBlank()) {
                json("operation" to "video_capture_browse", "chat" to chat,
                    "revision" to (revision as JSONArray).getLong(0), "media" to track.id,
                    "position" to position, "sort" to sort)
            } else {
                json("operation" to "queue_create", "selected" to position, "id" to track.id,
                    "query" to json("channels" to JSONArray(chats), "revision" to revision,
                        "offset" to 0, "limit" to 64, "view" to view.wire, "sort" to sort, "search" to search.take(256),
                        "artist" to artist, "album" to album, "membership" to membership(view, playlist),
                        "video_title" to (source.video && sort == "title")))
            }
            ticket = read(command)
        } else {
            val request = json("op" to "capture", "video" to source.video,
                "id" to track.id, "revision" to revision, "search" to search.take(256))
            ticket = if (onDevice) device(request) else MediaRepository.offline(offline(checkNotNull(account)).path, request.put("sort", sort).put("plays", plays))
        }
        return playOrder(source, checkNotNull(ticket) { "The library changed. Refresh before playing." }, read)
    }

    private fun playOrder(source: Source, queue: JSONObject, read: (JSONObject) -> JSONObject?): PlayOrder {
        val id = queue.getLong("queue")
        val selected = queue.getInt("selected")
        return PlayOrder(source, queue.getInt("count"), selected,
            read = { offset ->
                read(json("operation" to "queue_window", "queue" to id, "offset" to offset, "limit" to 1))
                    ?.optJSONArray("rows")?.optJSONObject(0)?.let(Track::decode)
            }, commit = { offset ->
                read(json("operation" to "queue_select", "queue" to id, "position" to offset)) != null
            }, reorder = { enabled ->
                checkNotNull(read(json("operation" to "queue_shuffle", "queue" to id, "enabled" to enabled)))
            }, snapshot = id, shuffled = queue.optBoolean("shuffled"))

    }

    fun removeDownload(track: Track, video: Boolean, account: String) {
        val command = json("op" to "remove_saved", "id" to track.id, "video" to video)
        checkNotNull(MediaRepository.offline(offline(account).path, command))
        // Removing the selected file also removes its compatibility entry.
        MediaRepository.offline(File(telegram, "offline").path, command)
    }

    fun ensureDownloads(account: String) {
        val scope = offline(account)
        if (!File(scope, ".offline-index.sqlite3").isFile) recoverDownloads(account)
    }

    fun recoverDownloads(account: String) {
        val root = offline(account).path
        checkNotNull(MediaRepository.offline(root, json("op" to "recover_installed_downloads")))
        checkNotNull(MediaRepository.offline(root, json("op" to "refresh")))
    }

    fun currentFolder(): String? = device(json("op" to "folder"))?.opt("folder") as? String

    suspend fun scanFolder(uri: Uri) {
        val tree = DeviceDocumentTree(resolver)
        val path = uri.toString()
        val scan = tree.open(path)
        try {
            val generation = checkNotNull(device(json("op" to "begin_documents", "folder" to path)))
                .getLong("generation")
            do {
                coroutineContext.ensureActive()
                val batch = tree.read(scan)
                val rows = batch["rows"] as List<*>
                if (rows.isNotEmpty()) {
                    val reply = checkNotNull(device(json(
                        "op" to "add_documents", "generation" to generation,
                        "rows" to JSONArray(rows),
                    )))
                    val pending = reply.optJSONArray("metadata")
                    if (pending != null && pending.length() > 0) {
                        val uris = List(pending.length(), pending::getString)
                        val files = tree.openFiles(scan, uris, ranges = true)
                        if (files.isNotEmpty()) checkNotNull(device(json(
                            "op" to "add_document_metadata", "generation" to generation,
                            "files" to JSONObject(files),
                        )))
                    }
                }
            } while (batch["done"] != true)
            checkNotNull(device(json("op" to "finish_documents", "generation" to generation)))
        } finally {
            tree.close(scan)
        }
    }

    fun available(track: Track, source: Source, account: String?): Uri? {
        if (source == Source.DeviceMusic || source == Source.DeviceVideo) {
            val uri = track.path?.let(Uri::parse) ?: return null
            if (uri.scheme != "content") return null
            resolver.openAssetFileDescriptor(uri, "r")?.use { return uri }
            return null
        }
        if (account == null) return null
        val location = MediaRepository.offline(offline(account).path, json(
            "op" to "locate", "id" to track.id, "video" to source.video,
        ))?.opt("path") as? String ?: return null
        return Uri.fromFile(File(location))
    }

    fun save(track: Track, video: Boolean, file: File, account: String): Uri {
        val body = json("id" to track.id, "title" to track.title, "artist" to track.artist,
            "source" to track.source, "mime" to track.mime, "date" to track.date,
            "duration" to track.duration, "preview" to track.preview,
            "video" to video, "size" to (track.size.takeIf { it > 0 } ?: file.length()))
        val saved = checkNotNull(MediaRepository.offline(offline(account).path, json(
            "op" to "store_telegram_file", "source_path" to file.path, "track" to body, "installed_cache" to true,
        ))) { "The downloaded file could not be saved." }
        return Uri.fromFile(File(saved.getString("path")))
    }

    private fun device(command: JSONObject): JSONObject? =
        MediaRepository.offline(telegram.path, json("op" to "device", "request" to command))
}
