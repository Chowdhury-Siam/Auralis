package com.auralis.siam.nativeapp

import android.os.SystemClock
import app.auralis.core.AuralisSession
import com.auralis.siam.AndroidUpdateInstaller
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.InputStream
import java.net.URL
import java.security.MessageDigest
import javax.net.ssl.HttpsURLConnection
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.withContext
import org.json.JSONObject

internal class NativeUpdates(
    private val installer: AndroidUpdateInstaller,
    private val installed: String,
) {
    internal data class Release(val version: String, val download: String, val size: Long, val digest: String)
    internal data class Status(
        val text: String = "",
        val release: Release? = null,
        val busy: Boolean = false,
        val downloadPercent: Int? = null,
    )
    val status = MutableStateFlow(Status())
    private var lastCheck = -1L

    suspend fun check(manual: Boolean) {
        if (status.value.busy) return
        if (!manual && lastCheck >= 0 && SystemClock.elapsedRealtime() - lastCheck < 6 * 60 * 60 * 1000) return
        val previous = status.value
        status.value = previous.copy(busy = true, text = "Checking for updates…")
        try {
            val result = withContext(Dispatchers.IO) {
                // Release discovery is independent of the Telegram database and credentials.
                val release = JSONObject(response(URL(RELEASE_API)) { input ->
                    val buffer = ByteArrayOutputStream()
                    copy(input, expected = null, limit = 2 * 1024 * 1024L) { bytes, count ->
                        buffer.write(bytes, 0, count)
                    }
                    buffer.toString(Charsets.UTF_8.name())
                })
                AuralisSession(null, null).use { core ->
                    core.query(json("op" to "standalone_android_update", "installed" to installed,
                        "release" to release)).optJSONObject("update")?.let {
                        Release(it.getString("version"), it.getString("url"), it.getLong("size"), it.getString("sha256"))
                    }
                }
            }
            lastCheck = SystemClock.elapsedRealtime()
            status.value = Status(if (result == null) "No native Android update is available." else
                "Auralis ${result.version} is available.", result)
        } catch (error: CancellationException) {
            status.value = previous
            throw error
        } catch (_: Exception) {
            status.value = previous.copy(text = "Could not check for updates. Try again later.")
        }
    }

    suspend fun install() {
        val previous = status.value
        val release = previous.release ?: return
        if (previous.busy) return
        status.value = previous.copy(busy = true, text = "Downloading Auralis ${release.version}…", downloadPercent = 0)
        try {
            val file = withContext(Dispatchers.IO) {
                val root = File(checkNotNull(installer.info()["directory"]))
                val temporary = File.createTempFile("native-update-", ".part", root)
                try {
                    val sha = MessageDigest.getInstance("SHA-256")
                    response(URL(release.download)) { input ->
                        temporary.outputStream().use { output ->
                            var written = 0L
                            copy(input, release.size, release.size) { bytes, count ->
                                sha.update(bytes, 0, count)
                                output.write(bytes, 0, count)
                                written += count
                                val percent = (100 * written / release.size).toInt()
                                val current = status.value
                                if (percent != current.downloadPercent) status.value = current.copy(downloadPercent = percent)
                            }
                        }
                    }
                    val digest = sha.digest().joinToString("") { "%02x".format(it.toInt() and 0xff) }
                    check(digest == release.digest)
                    val verified = File(root, "auralis-${release.version}-native.apk")
                    check(temporary.renameTo(verified))
                    verified
                } finally { temporary.delete() }
            }
            status.value = previous.copy(busy = true, text = "Opening Android’s installer…")
            installer.install(file.path, release.version, release.digest, object : AndroidUpdateInstaller.Result {
                override fun success() { status.value = previous.copy(text = "Update sent to Android.") }
                override fun error(code: String, message: String) { status.value = previous.copy(text = message) }
            })
        } catch (error: CancellationException) {
            status.value = previous.copy(text = "Update download cancelled.")
            throw error
        } catch (_: Exception) {
            status.value = previous.copy(text = "The verified update could not be downloaded. Try again.")
        }
    }

    private suspend fun <T> response(initial: URL, consume: suspend (InputStream) -> T): T {
        var url = initial
        repeat(6) {
            currentCoroutineContext().ensureActive()
            require(url.protocol == "https" && url.userInfo == null && url.port in listOf(-1, 443) &&
                url.host in allowedHosts)
            val connection = url.openConnection() as HttpsURLConnection
            try {
                connection.instanceFollowRedirects = false
                connection.connectTimeout = 15_000
                connection.readTimeout = 25_000
                connection.setRequestProperty("User-Agent", "Auralis-Android/$installed")
                if (url.host == "api.github.com") connection.setRequestProperty("Accept", "application/vnd.github+json")
                val code = connection.responseCode
                if (code in redirects) {
                    url = URL(url, checkNotNull(connection.getHeaderField("Location")))
                } else {
                    check(code == 200)
                    return connection.inputStream.use { consume(it) }
                }
            } finally { connection.disconnect() }
        }
        error("Too many GitHub redirects")
    }

    private suspend fun copy(input: InputStream, expected: Long?, limit: Long, write: (ByteArray, Int) -> Unit) {
        val bytes = ByteArray(64 * 1024)
        var total = 0L
        while (true) {
            currentCoroutineContext().ensureActive()
            val count = input.read(bytes)
            if (count < 0) break
            total += count
            check(total <= limit)
            write(bytes, count)
        }
        check(expected == null || total == expected)
    }

    companion object {
        private const val RELEASE_API = "https://api.github.com/repos/Chowdhury-Siam/Auralis/releases/latest"
        private val allowedHosts = setOf("api.github.com", "github.com", "release-assets.githubusercontent.com", "objects.githubusercontent.com")
        private val redirects = setOf(301, 302, 303, 307, 308)
    }
}
