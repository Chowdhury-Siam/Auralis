package com.auralis.siam.nativeapp

import app.auralis.core.AuralisSession
import app.auralis.core.AuralisError
import app.auralis.core.TelegramTransport
import com.auralis.siam.BuildConfig
import com.auralis.siam.VaultCipher
import java.io.File
import java.io.IOException
import android.os.SystemClock
import java.security.SecureRandom
import android.util.Base64
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeout
import org.json.JSONArray
import org.json.JSONObject

internal class Telegram(
    private val library: Library,
    private val application: AuralisSession,
    private val scope: CoroutineScope,
) {
    val status = MutableStateFlow("disconnected")
    val account = MutableStateFlow<String?>(null)
    val channels = MutableStateFlow<List<Channel>>(emptyList())
    val updates = MutableStateFlow(0L)
    val proxyIssue = MutableStateFlow(false)
    val qrLink = MutableStateFlow<String?>(null)
    val authError = MutableStateFlow<String?>(null)
    companion object {
        val hasApplicationCredentials: Boolean
            get() = (BuildConfig.TELEGRAM_API_ID.toLongOrNull() ?: 0L) > 0 &&
                BuildConfig.TELEGRAM_API_HASH.matches(Regex("[a-fA-F0-9]{32}"))
    }

    private val dispatcher = Dispatchers.IO.limitedParallelism(1)
    private val lifecycle = Mutex()
    private val pending = mutableMapOf<String, CompletableDeferred<JSONObject>>()
    private val parts = mutableMapOf<String, CompletableDeferred<ByteArray>>()
    private val savingFiles = mutableSetOf<Long>()
    private var transportEpoch = 0L
    private var next = 0L
    private var broker: TelegramTransport? = null
    private var poll: Job? = null
    private var generation = application.query(json("op" to "state")).getLong("generation")
    private var prepared: String? = null

    private fun command(op: String, vararg fields: Pair<String, Any?>): JSONObject {
        val response = application.command(generation, json("op" to op, *fields))
        generation = response.optLong("generation", generation)
        return response
    }

    suspend fun connect(apiId: Long? = null, apiHash: String? = null,
                        restoreOnly: Boolean = apiId == null && apiHash == null) = withContext(dispatcher) {
        lifecycle.withLock {
            if (broker != null) {
                if (status.value !in setOf("authorizationStateClosed", "connectionError")) return@withLock
                close()
            }
            status.value = "connecting"
            authError.value = null
            var stage = "The saved Telegram credentials could not be read. Restore an encrypted account backup or retry."
            try {
                generation = application.query(json("op" to "state")).getLong("generation")
                val credentials = if (File(library.root, "credentials.aesgcm").isFile || File(library.root, "credentials.aesgcm.bak").isFile) {
                    val bytes = VaultCipher.readTelegramVault(library.root)
                    try { JSONObject(bytes.decodeToString()) } finally { bytes.fill(0) }
                } else JSONObject()
                stage = "Telegram application credentials are invalid or unavailable."
                val plan = command("prepare_telegram_sign_in", "request" to json(
                    "existing" to credentials, "api_id" to apiId, "api_hash" to apiHash,
                    "restore_only" to restoreOnly, "database_key" to randomKey(),
                    "default_api_id" to BuildConfig.TELEGRAM_API_ID.toLongOrNull()?.takeIf { hasApplicationCredentials },
                    "default_api_hash" to BuildConfig.TELEGRAM_API_HASH.takeIf { hasApplicationCredentials },
                ))
                if (!plan.optBoolean("configure")) {
                    status.value = "disconnected"
                    return@withLock
                }
                val document = plan.getJSONObject("credentials").toString()
                stage = "Telegram credentials could not be saved securely on this device."
                if (!restoreOnly || apiId != null || apiHash != null) {
                    val bytes = document.encodeToByteArray()
                    try { VaultCipher.storeTelegramVault(library.root, bytes) } finally { bytes.fill(0) }
                }
                stage = "The Telegram account could not be opened. Retry the saved account."
                account.value = command("bootstrap_telegram_account", "credentials" to document)
                    .getString("account")
                if (!plan.optBoolean("resume")) command("telegram_resume", "enabled" to false)
                prepared = document
                stage = "The Telegram native library could not start."
                val client = TelegramTransport()
                broker = client
                transportEpoch++
                poll = scope.launch(dispatcher) {
                    try {
                        while (isActive) {
                            for (frame in TelegramFrames.decode(client.poll())) {
                                when (frame) {
                                    is TelegramFrames.Frame.Json -> process(frame.event())
                                    is TelegramFrames.Frame.Part -> parts.remove(frame.key)?.complete(frame.body)
                                }
                            }
                            delay(if (pending.isEmpty() && parts.isEmpty()) 120 else 12)
                        }
                    } catch (error: Exception) {
                        if (isActive) {
                            authError.value = "Telegram disconnected. Check your connection or proxy and retry."
                            status.value = "connectionError"
                            pending.values.forEach { it.completeExceptionally(IllegalStateException("Telegram disconnected.")) }
                            clearParts()
                            pending.clear()
                            broker = null
                            prepared = null
                            channels.value = emptyList()
                        }
                        throwIfCancelled(error)
                    } finally {
                        client.close()
                    }
                }
                // A fresh TDLib client may wait for its first request. The core can
                // restore from Unknown as well as WaitTdlibParameters, and consumes
                // the prepared document only once if an auth update arrives first.
                stage = "Telegram could not authorize this session. Check the saved credentials, network or proxy and retry."
                restoreParameters()
            } catch (error: Exception) {
                prepared = null
                if (broker != null) close()
                if (authError.value == null) {
                    // Report the core's stable diagnostic code, never the vault or server payload.
                    val code = (error as? AuralisError)?.code?.takeIf { it.matches(Regex("[a-z_]{1,48}")) }
                    authError.value = if (code == null) stage else "$stage ($code)"
                }
                status.value = "connectionError"
                throwIfCancelled(error)
            }
        }
    }

    private fun process(event: JSONObject) {
        val key = event.optString("@extra")
        if (event.optString("@type") == "auralisMusicScanPage") {
            val discovered = event.optJSONArray("tracks").objects().mapNotNull { entry ->
                val title = entry.opt("title") as? String
                val id = entry.optLong("id")
                if (id == 0L || title == null) null else Channel(id, title)
            }
            if (discovered.isNotEmpty()) setChannels(discovered)
        }
        updateChannel(event)
        if (key.startsWith("auralis-media:")) {
            parts.remove(key)?.completeExceptionally(IOException("Telegram returned no media bytes."))
        } else {
            pending.remove(key)?.complete(event)
        }
        when (event.optString("@type")) {
            "updateAuthorizationState" -> {
                val state = event.getJSONObject("authorization_state").getString("@type")
                command("telegram_authorization", "state" to state)
                status.value = state
                qrLink.value = event.getJSONObject("authorization_state").optString("link").takeIf {
                    state == "authorizationStateWaitOtherDeviceConfirmation" &&
                        it.length <= 2048 && it.matches(Regex("tg://login\\?token=[A-Za-z0-9_-]+={0,2}"))
                }
                if (state == "authorizationStateWaitTdlibParameters") {
                    scope.launch(dispatcher) {
                        try { restoreParameters() }
                        catch (error: Exception) {
                            throwIfCancelled(error)
                            close()
                            authError.value = "Telegram could not authorize this session. Check the saved credentials, network or proxy and retry."
                            status.value = "connectionError"
                        }
                    }
                }
                if (state == "authorizationStateReady") {
                    authError.value = null
                    prepared = null
                    scope.launch(dispatcher) {
                        try { discover(); watchPublished() }
                        catch (error: Exception) { throwIfCancelled(error) }
                    }
                }
            }
            "auralisMusicChanges", "auralisVideoChanges", "auralisReconnectRepair" -> updates.value++
            "auralisTelegramStartupProxyError" -> proxyIssue.value = true
        }
    }

    private fun updateChannel(event: JSONObject) {
        val channel = event.optJSONObject("auralis_chat_state") ?: return
        val id = channel.optLong("id")
        if (id == 0L) return
        if (!channel.optBoolean("listed")) {
            channels.value = channels.value.filterNot { it.id == id }
        } else {
            setChannels(listOf(Channel(id, channel.getString("title"))))
        }
    }

    private fun setChannels(items: List<Channel>) {
        channels.value = (channels.value + items).associateBy(Channel::id).values.sortedBy(Channel::title)
    }

    private suspend fun restoreParameters() {
        val document = prepared ?: return
        prepared = null
        val id = account.value ?: return
        val proxyFile = File(library.root, "telegram-proxy.aesgcm")
        val proxy = if (proxyFile.isFile) {
            val bytes = VaultCipher.readTelegramVault(library.root, proxy = true)
            try { bytes.decodeToString() } finally { bytes.fill(0) }
        } else "{}"
        invoke(Wire.Auth, json(
            "op" to "restore_platform_vault", "credentials" to document, "proxy_credentials" to proxy,
            "vault" to json("account" to id, "database_directory" to File(library.telegram, "database").path,
                "files_directory" to File(library.telegram, "cache").path, "device_model" to "Auralis Android",
                "system_version" to android.os.Build.VERSION.RELEASE, "application_version" to BuildConfig.VERSION_NAME),
        ))
    }

    private suspend fun loginAction(op: String, value: String? = null) {
        authError.value = null
        try { invoke(Wire.Auth, if (value == null) json("op" to op) else json("op" to op, "value" to value)) }
        catch (error: Exception) {
            throwIfCancelled(error)
            if (authError.value == null) authError.value = "Telegram did not complete the request. Check your connection and try again."
        }
    }

    suspend fun submit(value: String) = loginAction("submit", value)

    suspend fun changePhone(value: String) = loginAction("change_phone", value)

    suspend fun countries(): List<LoginCountry> = parseLoginCountries(
        invoke(Wire.Request, json("@type" to "getCountries")))

    suspend fun savedProxy(): LoginProxy? = withContext(dispatcher) {
        if (!File(library.root, "telegram-proxy.aesgcm").isFile) return@withContext null
        val bytes = VaultCipher.readTelegramVault(library.root, proxy = true)
        try {
            val saved = JSONObject(bytes.decodeToString())
            if (saved.length() == 0) null else checkNotNull(LoginProxy.fromFields(
                saved.getString("server"), saved.getString("port"), saved.getString("secret")))
        } finally { bytes.fill(0) }
    }

    private suspend fun applyProxy(proxy: LoginProxy?) {
        val request = if (proxy == null) json("@type" to "disableProxy")
            else json("@type" to "addProxy", "proxy" to proxy.tdlib(), "enable" to true, "comment" to "Auralis")
        check(invoke(Wire.Request, request, 8000).optString("@type") ==
            if (proxy == null) "ok" else "addedProxy")
    }

    suspend fun setProxy(proxy: LoginProxy?) = withContext(dispatcher) {
        lifecycle.withLock {
            val previous = try { savedProxy() } catch (error: Exception) { throwIfCancelled(error); null }
            val active = broker != null && status.value !in setOf("connecting", "authorizationStateWaitTdlibParameters",
                "authorizationStateClosed", "authorizationStateClosing")
            if (active) applyProxy(proxy)
            try {
                val bytes = (proxy?.storage() ?: JSONObject()).toString().encodeToByteArray()
                val protected = try { VaultCipher("auralis.telegram-proxy.v1").encrypt(bytes) } finally { bytes.fill(0) }
                val file = android.util.AtomicFile(File(library.root, "telegram-proxy.aesgcm"))
                val output = file.startWrite()
                try { output.write(protected); file.finishWrite(output) }
                catch (error: Exception) { file.failWrite(output); throw error }
            } catch (error: Exception) {
                if (active) try { applyProxy(previous) } catch (_: Exception) { proxyIssue.value = true }
                throw error
            }
            proxyIssue.value = false
        }
    }

    suspend fun checkProxy(proxy: LoginProxy): Long {
        val response = invoke(Wire.Request, json("@type" to "pingProxy", "proxy" to proxy.tdlib()), 10_000)
        val seconds = response.optDouble("seconds")
        check(response.optString("@type") == "seconds" && seconds in 0.0..60.0)
        return (seconds * 1000).toLong()
    }

    suspend fun requestQr() = loginAction("request_qr")

    suspend fun cancelQr() {
        invoke(Wire.Auth, json("op" to "cancel_qr"))
        withTimeout(20_000) { status.first { it == "authorizationStateClosed" } }
        close()
        connect()
    }

    suspend fun signOut() = withContext(dispatcher) {
        lifecycle.withLock {
            val current = account.value ?: return@withLock
            invoke(Wire.Auth, json("op" to "sign_out"))
            withTimeout(20_000) { status.first { it == "authorizationStateClosed" } }
            val client = poll
            poll = null
            client?.cancelAndJoin()
            broker = null
            clearParts()
            VaultCipher.retireTelegramVault(library.root, current, randomKey())
            command("forget_telegram_account")
            channels.value = emptyList()
            account.value = null
            status.value = "disconnected"
        }
    }

    suspend fun discover() = withContext(dispatcher) {
        for (list in listOf("chatListMain", "chatListArchive")) {
            var page = invoke(Wire.Scan, json("op" to "discover", "list" to json("@type" to list),
                "collect" to true, "known" to JSONArray(channels.value.take(2048).map(Channel::id))), 45_000)
            val scan = page.getString("scan")
            try {
                while (!page.getBoolean("done")) {
                    page = invoke(Wire.Scan, json("op" to "next", "scan" to scan), 45_000)
                }
            } finally {
                withContext(dispatcher) {
                    broker?.scan(json("op" to "cancel", "scan" to scan), 0)
                }
            }

        }
    }

    private suspend fun watchPublished() {
        val id = account.value ?: return
        for (video in listOf(false, true)) {
            val indexed = library.channels(id, video)
            if (indexed.isNotEmpty()) watch(id, video, indexed)
        }
    }

    private suspend fun watch(id: String, video: Boolean, channels: List<Channel>) = withContext(dispatcher) {
        val client = checkNotNull(broker)
        val path = library.repository(id, video).path
        check(if (video) client.attachVideo(path) else client.attachMusic(path))
        invoke(Wire.Scan, json("op" to "watch", "channels" to JSONArray(
            channels.take(2048).map { JSONArray(listOf(it.id, it.title)) }),
            "catch_up" to true, "video" to video))
    }

    suspend fun publish(channel: Channel, video: Boolean) = withContext(dispatcher) {
        val id = checkNotNull(account.value)
        val path = library.repository(id, video)
        check(path.parentFile!!.isDirectory || path.parentFile!!.mkdirs())
        var page = invoke(Wire.Scan, json("op" to "start", "chat_id" to channel.id,
            "title" to channel.title, "repository" to path.path, "publish_only" to true,
            "video" to video), 45_000)
        val scan = page.getString("scan")
        try {
            while (!page.getBoolean("done")) {
                page = invoke(Wire.Scan, json("op" to "next", "scan" to scan), 45_000)
            }
            watch(id, video, library.channels(id, video))
        } finally {
            broker?.scan(json("op" to "cancel", "scan" to scan), 0)
        }
        updates.value++
    }

    private suspend fun media(track: Track, video: Boolean): JSONObject {
        val parts = track.id.split(':')
        val chat = parts.getOrNull(0)?.toLongOrNull()
        val message = parts.getOrNull(1)?.toLongOrNull()
        check(chat != null && message != null)
        val reply = invoke(Wire.Request, json("@type" to "getMessage", "chat_id" to chat, "message_id" to message))
        val content = reply.getJSONObject("content")
        val kind = when (content.getString("@type")) {
            "messageAudio" -> "audio"
            "messageDocument" -> "document"
            "messageVideo" -> "video"
            else -> error("This Telegram post is no longer media.")
        }
        check(video || kind != "video")
        return content.getJSONObject(kind).getJSONObject(kind)
    }

    internal inner class StreamFile(val id: Long, val size: Long, private val epoch: Long) {
        private val transfer = Mutex()
        private var windowStart = 0L
        private var windowEnd = 0L
        private var availableEnd = 0L
        private var retryAt = 0L
        private var lastReadEnd: Long? = null

        private fun requireCurrent() {
            if (transportEpoch != epoch || broker == null || status.value != "authorizationStateReady") {
                throw IOException("The Telegram playback session expired.")
            }
        }

        suspend fun prime() = withContext(dispatcher) {
            requireCurrent()
            if (TelegramPlayback.isActive(id) || id in savingFiles) return@withContext
            val available = invoke(Wire.Request, json("@type" to "getFileDownloadedPrefixSize",
                "file_id" to id, "offset" to 0), 3000).optLong("size")
            if (available > 0 || TelegramPlayback.isActive(id) || id in savingFiles) return@withContext
            val plan = application.query(json("op" to "stream_window", "size" to size,
                "offset" to 0, "available" to 0, "preload" to true))
            val length = plan.getLong("download")
            if (length > 0) invoke(Wire.Request, json("@type" to "downloadFile", "file_id" to id,
                "priority" to 2, "offset" to 0, "limit" to length, "synchronous" to false), 3000)
        }

        suspend fun read(offset: Long, preload: Boolean, active: () -> Boolean): ByteArray =
            withContext(dispatcher) {
                transfer.withLock {
                    requireCurrent()
                    if (offset !in 0 until size) throw IOException("Invalid Telegram playback range.")
                    if (lastReadEnd != offset) {
                        availableEnd = 0
                        windowEnd = 0
                    }
                    val deadline = SystemClock.elapsedRealtime() + if (preload) 5_000L else 30_000L
                    while (active() && SystemClock.elapsedRealtime() < deadline) {
                        requireCurrent()
                        val contiguous = if (offset in windowStart until availableEnd) {
                            availableEnd - offset
                        } else {
                            invoke(Wire.Request, json("@type" to "getFileDownloadedPrefixSize",
                                "file_id" to id, "offset" to offset), 4_000)
                                .optLong("size").coerceIn(0, size - offset)
                        }
                        if (contiguous > 0) {
                            if (offset !in windowStart until windowEnd) availableEnd = offset
                            else availableEnd = offset + contiguous
                        }
                        val now = SystemClock.elapsedRealtime()
                        val pendingEnd = windowEnd.takeIf { offset in windowStart until it && now < retryAt }
                        val plan = application.query(json("op" to "stream_window", "size" to size,
                            "offset" to offset, "available" to contiguous,
                            "window_end" to pendingEnd, "preload" to preload))
                        val fetch = plan.getLong("download")
                        val count = plan.getInt("read")
                        if (fetch > 0) {
                            if (!active()) break
                            invoke(Wire.Request, json("@type" to "downloadFile", "file_id" to id,
                                "priority" to if (preload) 2 else 32, "offset" to offset,
                                "limit" to fetch, "synchronous" to false), 4_000)
                            windowStart = offset
                            windowEnd = offset + fetch
                            availableEnd = offset
                            retryAt = now + 5_000L
                        } else if (count > 0) {
                            try {
                                val bytes = readPart(id, offset, count)
                                if (!active()) break
                                if (bytes.isNotEmpty() && bytes.size <= count) {
                                    lastReadEnd = offset + bytes.size
                                    return@withLock bytes
                                }
                            } catch (_: IOException) {
                                // A seek or a cache eviction can invalidate TDLib's reported prefix.
                            }
                            availableEnd = offset
                        }
                        delay(85)
                    }
                    throw IOException("Telegram playback could not buffer this range.")
                }
            }
    }

    suspend fun changeRoomChannel(id: String?) = withContext(dispatcher) {
        if (status.value != "authorizationStateReady") return@withContext
        val generation = application.query(json("op" to "state")).getLong("generation")
        var plan = application.command(generation, json("op" to "room_channel_start", "id" to id))
        val lease = plan.optLong("lease")
        try {
            while (true) {
                val command = plan.optJSONObject("request") ?: break
                val response = invoke(Wire.Request, command, 8000)
                plan = application.command(generation, json("op" to "room_channel_reply",
                    "lease" to lease, "response" to response))
            }
        } finally {
            if (lease > 0) runCatching { application.command(generation,
                json("op" to "room_channel_abort", "lease" to lease)) }
        }
    }

    private var startedRoomBot: Pair<Long, String>? = null

    suspend fun streamRoomBot(id: String, original: Track, bot: JSONObject): StreamFile = withContext(dispatcher) {
        val epoch = transportEpoch
        val user = bot.getLong("id")
        val proof = bot.getString("proof")
        if (startedRoomBot != (epoch to proof)) {
            val chat = invoke(Wire.Request, json("@type" to "searchPublicChat", "username" to bot.getString("username")))
            val type = chat.getJSONObject("type")
            check(chat.getLong("id") == user && type.getString("@type") == "chatTypePrivate" && type.getLong("user_id") == user)
            val confirmed = invoke(Wire.Request, json("@type" to "getUser", "user_id" to user))
            check(confirmed.getLong("id") == user && confirmed.getJSONObject("type").getString("@type") == "userTypeBot")
            check(epoch == transportEpoch)
            val result = invoke(Wire.Request, json("@type" to "sendBotStartMessage",
                "bot_user_id" to user, "chat_id" to user, "parameter" to proof))
            check(result.optJSONObject("sending_state")?.optString("@type") != "messageSendingStateFailed")
            startedRoomBot = epoch to proof
        }
        val history = invoke(Wire.Request, json("@type" to "getChatHistory", "chat_id" to user,
            "from_message_id" to 0, "offset" to 0, "limit" to 30, "only_local" to false))
        check(epoch == transportEpoch)
        val message = application.query(json("op" to "online_room_bot_message", "id" to id, "history" to history))
            .optLong("message")
        if (message <= 0) throw IOException("Waiting for the room bot to deliver this song.")
        stream(original.copy(id = "$user:$message"), video = false)
    }

    suspend fun streamRoom(track: Track, username: String): StreamFile = withContext(dispatcher) {
        check(username.matches(Regex("[A-Za-z0-9_]{5,32}")))
        val chat = track.id.substringBefore(':').toLong()
        val found = invoke(Wire.Request, json("@type" to "searchPublicChat", "username" to username))
        check(found.optLong("id") == chat) { "The public channel no longer matches the room track." }
        stream(track, video = false)
    }

    suspend fun stream(track: Track, video: Boolean): StreamFile = withContext(dispatcher) {
        val epoch = transportEpoch
        val file = media(track, video)
        check(epoch == transportEpoch && status.value == "authorizationStateReady")
        val size = file.optLong("size").takeIf { it > 0 }
            ?: track.size.takeIf { it > 0 }
            ?: throw IOException("Telegram has not published the media size.")
        val id = file.getLong("id")
        check(id !in savingFiles) { "Wait for this media to finish saving before playing it." }
        StreamFile(id, size, epoch)
    }

    suspend fun saveOffline(track: Track, video: Boolean, expectedAccount: String) = withContext(dispatcher) {
        val epoch = transportEpoch
        check(account.value == expectedAccount && status.value == "authorizationStateReady")
        val id = media(track, video).getLong("id")
        check(epoch == transportEpoch && account.value == expectedAccount)
        check(!TelegramPlayback.isActive(id)) { "Stop playing this file before saving it." }
        check(savingFiles.add(id))
        try {
            val download = invoke(Wire.Request, json("@type" to "downloadFile", "file_id" to id,
                "priority" to 8, "offset" to 0, "limit" to 0, "synchronous" to true), 120_000)
            val local = download.getJSONObject("local")
            check(local.optBoolean("is_downloading_completed")) { "Telegram has not completed the file." }
            val path = File(local.getString("path")).canonicalFile
            val cache = File(library.telegram, "cache").canonicalFile
            val expected = track.size.takeIf { it > 0 } ?: download.optLong("size")
            check(path.path.startsWith(cache.path + File.separator) && path.isFile && expected > 0 && path.length() == expected) {
                "The Telegram media file is incomplete."
            }
            lifecycle.withLock {
                check(epoch == transportEpoch && account.value == expectedAccount && status.value == "authorizationStateReady")
                withContext(Dispatchers.IO) { library.save(track, video, path, expectedAccount) }
            }
        } catch (error: CancellationException) {
            if (epoch == transportEpoch && account.value == expectedAccount) {
                broker?.request(json("@type" to "cancelDownloadFile", "file_id" to id,
                    "only_if_pending" to false), 3500)
            }
            throw error
        } finally {
            savingFiles.remove(id)
        }
    }

    suspend fun <T> snapshotDatabase(snapshot: suspend () -> T): T {
        try {
            return withContext(dispatcher) {
                lifecycle.withLock {
                    check(status.value == "authorizationStateReady" && broker != null)
                    invoke(Wire.Request, json("@type" to "close"), 5000)
                    withTimeout(15_000) { status.first { it == "authorizationStateClosed" } }
                    close()
                    snapshot()
                }
            }
        } finally {
            withContext(kotlinx.coroutines.NonCancellable) { connect() }
        }
    }

    suspend fun close() = withContext(dispatcher) {
        if (status.value == "authorizationStateReady" && broker != null) {
            try {
                invoke(Wire.Request, json("@type" to "close"), 1500)
                withTimeout(1500) { status.first { it == "authorizationStateClosed" } }
            } catch (_: Exception) {
                // Destroy the client even if the final acknowledgment could not be delivered.
            }
        }
        poll?.cancelAndJoin()
        poll = null
        broker = null
        pending.values.forEach { it.cancel() }
        pending.clear()
        clearParts()
    }

    private fun clearParts() {
        parts.values.forEach { it.completeExceptionally(IOException("Telegram disconnected.")) }
        parts.clear()
    }

    private suspend fun readPart(id: Long, offset: Long, count: Int): ByteArray {
        val client = broker ?: throw IOException("Telegram disconnected.")
        val key = "auralis-media:${++next}"
        val result = CompletableDeferred<ByteArray>()
        parts[key] = result
        try {
            if (client.request(json("@type" to "readFilePart", "@extra" to key, "file_id" to id,
                    "offset" to offset, "count" to count), 3500) != 1) {
                throw IOException("Telegram refused the media request.")
            }
            return withTimeout(4000) { result.await() }
        } finally {
            if (parts.remove(key) != null && broker === client) client.cancel(key)
        }
    }

    private enum class Wire { Request, Auth, Scan }
    private suspend fun invoke(wire: Wire, message: JSONObject, timeout: Int = 15_000): JSONObject =
        withContext(dispatcher) {
            val client = checkNotNull(broker) { "Connect to Telegram first." }
            val key = (++next).toString()
            val result = CompletableDeferred<JSONObject>()
            pending[key] = result
            try {
                message.put("@extra", key)
                val accepted = when (wire) {
                    Wire.Request -> client.request(message, timeout)
                    Wire.Auth -> client.authorize(message, timeout)
                    Wire.Scan -> client.scan(message, timeout)
                }
                check(accepted == 1) { "Telegram could not start this request." }
                withTimeout(timeout.toLong() + 1000) { result.await() }.also {
                    if (wire == Wire.Auth && it.optString("@type") == "error") {
                        authError.value = when (it.optString("message")) {
                            "API_ID_INVALID" -> "The Telegram application credentials are invalid."
                            "PHONE_NUMBER_INVALID" -> "Enter a valid international phone number."
                            "PHONE_CODE_INVALID" -> "The login code is incorrect."
                            "PHONE_CODE_EXPIRED" -> "The login code expired. Use Change number to request another code."
                            "PASSWORD_HASH_INVALID" -> "The two-step verification password is incorrect."
                            "PHONE_NUMBER_BANNED" -> "Telegram does not allow sign-in with this number."
                            else -> "Telegram rejected the request. Retry or check the proxy."
                        }
                    }
                    check(it.optString("@type") !in setOf("error", "auralisRequestTimeout")) {
                        "Telegram did not complete the request."
                    }
                }
            } finally {
                if (pending.remove(key) != null && broker === client) client.cancel(key)
            }
        }

    private fun randomKey(): String {
        val bytes = ByteArray(32).also(SecureRandom()::nextBytes)
        return try { Base64.encodeToString(bytes, Base64.NO_WRAP) } finally { bytes.fill(0) }
    }
}

private fun throwIfCancelled(error: Exception) {
    if (error is kotlinx.coroutines.CancellationException) throw error
}
