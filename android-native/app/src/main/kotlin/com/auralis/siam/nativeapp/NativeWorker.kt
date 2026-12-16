package com.auralis.siam.nativeapp

import app.auralis.core.AuralisSession
import android.util.AtomicFile
import com.auralis.siam.VaultCipher
import java.io.File
import java.net.URL
import java.security.SecureRandom
import android.util.Base64
import javax.net.ssl.HttpsURLConnection
import org.json.JSONObject

internal object NativeWorker {
    private val random = SecureRandom()
    fun nonce() = Base64.encodeToString(ByteArray(24).also(random::nextBytes),
        Base64.NO_WRAP or Base64.NO_PADDING or Base64.URL_SAFE)

    private val vault = VaultCipher("auralis.native-online-sync.v1")
    private val roomVault = VaultCipher("auralis.native-room.v1")
    private fun file(root: File, name: String) = AtomicFile(File(root, name))
    private const val syncFile = "native-online-sync.aesgcm"
    private const val roomFile = "native-room.aesgcm"

    fun restore(session: AuralisSession, root: File) {
        restore(session, file(root, syncFile), vault, "worker_restore")
        restore(session, file(root, roomFile), roomVault, "online_room_restore")
    }

    private fun restore(session: AuralisSession, file: AtomicFile, cipher: VaultCipher, op: String) {
        val protected = try { file.openRead().use {
            val buffer = ByteArray(32 * 1024)
            var count = 0
            while (count < buffer.size) {
                val read = it.read(buffer, count, buffer.size - count)
                if (read < 0) break
                count += read
            }
            require(it.read() == -1)
            buffer.copyOf(count)
        } } catch (_: java.io.FileNotFoundException) { return }
        val plain = cipher.decrypt(protected)
        try {
            val generation = session.query(json("op" to "state")).getLong("generation")
            session.command(generation, json("op" to op,
                "saved" to JSONObject(plain.toString(Charsets.UTF_8))))
        } finally {
            plain.fill(0)
        }
    }

    private fun save(file: AtomicFile, cipher: VaultCipher, saved: JSONObject?) {
        if (saved == null) {
            file.delete()
            return
        }
        val bytes = saved.toString().toByteArray(Charsets.UTF_8)
        val protected = try { cipher.encrypt(bytes) } finally { bytes.fill(0) }
        val output = file.startWrite()
        try {
            output.write(protected)
            file.finishWrite(output)
        } catch (error: Exception) {
            file.failWrite(output)
            throw error
        }
    }

    fun exchange(session: AuralisSession, root: File, login: JSONObject? = null, logout: Boolean = false) {
        val generation = session.query(json("op" to "state")).getLong("generation")
        fun saved() = session.query(json("op" to "worker_session")).optJSONObject("saved")
        var previous = saved()?.toString()
        var request = session.command(generation, if (logout) json("op" to "worker_logout")
            else json("op" to "worker_start", "login" to login, "nonce" to nonce(),
                "now_ms" to System.currentTimeMillis(), "library_root" to File(root, "telegram").path))
        while (true) {
            val lease = request.optLong("lease")
            val active = saved()
            val current = active?.toString()
            if (current != previous) {
                try { save(file(root, syncFile), vault, active) }
                catch (error: Exception) {
                    runCatching { session.command(generation, json("op" to "worker_abort", "lease" to lease)) }
                    throw error
                }
                previous = current
            }
            if (request.optBoolean("done")) break
            try {
                val (status, body) = send(request)
                request = session.command(generation, json("op" to "worker_reply", "reply" to json(
                    "lease" to lease, "status" to status, "body" to body,
                    "now_ms" to System.currentTimeMillis(), "nonce" to nonce())))
            } catch (error: Exception) {
                runCatching { session.command(generation, json("op" to "worker_abort", "lease" to lease)) }
                throw error
            }
        }
        check(!request.has("http_error"))
        if (!logout) runCatching {
            val account = session.query(json("op" to "telegram_session")).opt("saved_account") as? String
                ?: return@runCatching
            val data = session.query(json("op" to "queue_manifests", "expected_account" to account, "changes_only" to true))
            if (!data.optBoolean("unchanged")) session.command(generation, json("op" to "apply_portable_settings",
                "expected_account" to account, "expected_worker" to data.getString("owner"),
                "cursor" to data.getLong("cursor"), "records" to portableManifestRecords(data)))
        }
    }

    fun portableManifestRecords(data: JSONObject): org.json.JSONArray {
        val records = org.json.JSONArray()
        for (row in data.optJSONArray("manifests").objects()) {
            val record = runCatching {
                org.json.JSONArray(decodePortable(row.getString("compressed"), 6000).toString(Charsets.UTF_8))
            }.getOrNull() ?: continue
            records.put(org.json.JSONArray(listOf(row.getString("key"), record)))
        }
        return records
    }

    fun room(core: AuralisSession, root: File, action: JSONObject): JSONObject {
        val generation = core.query(json("op" to "state")).getLong("generation")
        fun clock() = android.os.SystemClock.elapsedRealtime()
        fun view() = core.query(json("op" to "online_room", "now_ms" to clock()))
        fun saved() = core.query(json("op" to "online_room_recovery")).optJSONObject("saved")
        val previous = saved()?.toString()
        fun persist() {
            val current = saved()
            if (current?.toString() != previous) save(file(root, roomFile), roomVault, current)
        }
        val poll = action.optString("action") == "poll"
        val command = if (poll) json("action" to "poll", "clock_ms" to clock()) else action
        val request = core.command(generation, json("op" to "online_room_start",
            "request" to command, "now_ms" to System.currentTimeMillis()))
        if (request.optBoolean("deferred")) {
            persist()
            return view()
        }
        val lease = request.getLong("lease")
        try {
            val sent = clock()
            val (status, body) = send(request)
            val reply = core.command(generation, json("op" to "online_room_reply", "lease" to lease,
                "status" to status, "body" to body, "sent_ms" to sent,
                "received_ms" to clock()))
            persist()
            check(!reply.has("http_error"))
            return view()
        } catch (error: Exception) {
            runCatching { core.command(generation, json("op" to "online_room_abort", "lease" to lease, "clock_ms" to clock())) }
            if (poll && error !is kotlinx.coroutines.CancellationException) return view()
            throw error
        }
    }

    private val tmdbVault = VaultCipher("auralis.native-tmdb.v1")
    private const val tmdbFile = "native-tmdb.aesgcm"

    private fun tmdbProfile(root: File): JSONObject? {
        val protected = try { file(root, tmdbFile).openRead().use {
            val buffer = ByteArray(8193)
            var count = 0
            while (count < buffer.size) {
                val read = it.read(buffer, count, buffer.size - count)
                if (read < 0) break
                count += read
            }
            require(count < buffer.size)
            buffer.copyOf(count)
        } } catch (_: java.io.FileNotFoundException) { return null }
        val plain = tmdbVault.decrypt(protected)
        return try { JSONObject(plain.toString(Charsets.UTF_8)) }
        finally { plain.fill(0) }
    }

    fun tmdbToken(core: AuralisSession, root: File): String? {
        val profile = tmdbProfile(root) ?: return null
        val owner = profile.opt("owner") as? String
        if (owner != null && core.query(json("op" to "worker_state")).opt("owner") != owner) return null
        return profile.opt("token") as? String
    }

    fun rememberTmdb(root: File, token: String?, owner: String? = null) {
        if (token == null && owner != null && tmdbProfile(root)?.opt("owner") != owner) return
        save(file(root, tmdbFile), tmdbVault, token?.let { json("token" to it, "owner" to owner) })
    }

    fun metadata(core: AuralisSession, title: String, year: Int?, token: String): JSONObject {
        require(token.isNotBlank() && token.length <= 4096 && token.all { it.isLetterOrDigit() || it in "-_." })
        val plan = core.query(json("op" to "metadata_lookup", "title" to title))
        val url = plan.getString("url")
        val (status, response) = send(json("url" to url, "method" to "GET", "token" to token))
        check(status == 200)
        val query = json("op" to "metadata_matches", "title" to title, "year" to year, "response" to response)
        var matches = core.query(query)
        if (matches.optJSONObject("automatic") == null) {
            val anime = try { send(plan.getJSONObject("anime")).takeIf { it.first == 200 }?.second }
                catch (_: java.io.IOException) { null }
                catch (_: org.json.JSONException) { null }
            if (anime != null) matches = core.query(query.put("anime", anime))
            val alias = matches.opt("alternate_url") as? String
            if (alias != null) {
                val extra = try { send(json("url" to alias, "method" to "GET", "token" to token))
                    .takeIf { it.first == 200 }?.second }
                    catch (_: java.io.IOException) { null }
                    catch (_: org.json.JSONException) { null }
                if (extra != null) matches = core.query(query.put("alternate", extra))
            }
        }
        val automatic = matches.optJSONObject("automatic") ?: return matches
        val record = automatic.getJSONObject("record")
        val seasonUrl = core.query(json("op" to "metadata_season", "record" to record)).opt("url") as? String ?: return matches
        val (seasonStatus, season) = send(json("url" to seasonUrl, "method" to "GET", "token" to token))
        if (seasonStatus == 200) {
            val resolved = core.query(json("op" to "metadata_season", "record" to record, "response" to season))
            matches.put("automatic", resolved)
            matches.optJSONArray("matches")?.let { list ->
                for (index in 0 until list.length()) {
                    if (list.optJSONObject(index)?.optJSONObject("record")?.optLong("tmdb_id") == record.getLong("tmdb_id"))
                        list.put(index, resolved)
                }
            }
        }
        return matches
    }

    fun deepL(batch: JSONObject, secret: String): JSONObject {
        require(secret.length in 8..256 && secret.all { it.isLetterOrDigit() || it in "-_:" })
        require(batch.getString("url") == "https://api-free.deepl.com/v2/translate")
        val (status, body) = send(json("url" to batch.getString("url"), "method" to "POST",
            "authorization" to "DeepL-Auth-Key $secret", "body" to batch.getJSONObject("body")))
        check(status == 200)
        return body
    }

    fun poster(address: String): String {
        val url = URL(address)
        require(url.protocol == "https" && url.host == "image.tmdb.org" && url.path.startsWith("/t/p/w342/"))
        val connection = url.openConnection() as HttpsURLConnection
        try {
            connection.instanceFollowRedirects = false
            connection.connectTimeout = 15_000
            connection.readTimeout = 15_000
            check(connection.responseCode == 200)
            return connection.inputStream.use { input ->
                val output = java.io.ByteArrayOutputStream()
                val bytes = ByteArray(8192)
                while (true) {
                    val count = input.read(bytes)
                    if (count < 0) break
                    check(output.size() + count <= 512 * 1024)
                    output.write(bytes, 0, count)
                }
                Base64.encodeToString(output.toByteArray(), Base64.NO_WRAP)
            }
        } finally { connection.disconnect() }
    }

    fun seriesProvider(core: AuralisSession, title: String): JSONObject? {
        val plan = core.query(json("op" to "channel_series_provider", "title" to title))
        val (code, response) = send(plan)
        if (code != 200) return null
        val related = org.json.JSONArray()
        response.put("auralisRelated", related)
        fun project() = core.query(json("op" to "channel_series_provider", "title" to title, "response" to response))
        repeat(5) {
            val policy = project()
            val next = policy.optJSONObject("next") ?: return policy
            val result = try { send(next) } catch (_: java.io.IOException) { return policy }
            val rows = result.second.optJSONObject("data")?.optJSONObject("Page")?.optJSONArray("media")
            if (result.first != 200 || rows == null || rows.length() == 0) return policy
            rows.objects().forEach { related.put(it) }
        }
        return project()
    }

    private fun send(request: JSONObject): Pair<Int, JSONObject> {
        val connection = URL(request.getString("url")).openConnection() as HttpsURLConnection
        try {
            connection.instanceFollowRedirects = false
            connection.connectTimeout = 15_000
            connection.readTimeout = 15_000
            connection.requestMethod = request.getString("method")
            connection.setRequestProperty("Accept", "application/json")
            if (!request.isNull("authorization")) {
                connection.setRequestProperty("Authorization", request.getString("authorization"))
            }
            if (!request.isNull("token")) {
                connection.setRequestProperty("Authorization", "Bearer ${request.getString("token")}")
            }
            request.optJSONObject("body")?.let { body ->
                val bytes = body.toString().toByteArray(Charsets.UTF_8)
                connection.setRequestProperty("Content-Type", "application/json")
                connection.setFixedLengthStreamingMode(bytes.size)
                connection.doOutput = true
                connection.outputStream.use { it.write(bytes) }
            }
            val status = connection.responseCode
            if (status !in 200..299) return status to JSONObject()
            val body = connection.inputStream.use { input ->
                val output = java.io.ByteArrayOutputStream()
                val buffer = ByteArray(8192)
                while (true) {
                    val read = input.read(buffer)
                    if (read < 0) break
                    check(output.size() + read <= 4 * 1024 * 1024)
                    output.write(buffer, 0, read)
                }
                JSONObject(output.toString("UTF-8"))
            }
            return status to body
        } finally {
            connection.disconnect()
        }
    }
}
