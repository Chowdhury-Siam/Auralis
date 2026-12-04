package com.auralis.siam

import android.app.Activity
import android.content.Intent
import android.content.res.Configuration
import android.net.Uri
import android.os.Build
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

class MainActivity : AudioServiceActivity() {
    private val io = Executors.newSingleThreadExecutor()
    private val vault = VaultCipher()
    private val deepLVault = VaultCipher("auralis.deepl.v1")
    private val updates by lazy { AndroidUpdateInstaller(this, io) }
    private val setup by lazy { DeviceSetup(this) }
    private var pending: MethodChannel.Result? = null
    private var videoWindow: VideoWindow? = null
    private var localMedia: LocalMediaLibrary? = null
    private var musicVisualizer: MusicVisualizer? = null
    private var selectedRead: Uri? = null
    private var selectedWrite: Uri? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        musicVisualizer?.close()
        musicVisualizer = MusicVisualizer(this, flutterEngine.dartExecutor.binaryMessenger)
        videoWindow?.close()
        videoWindow = VideoWindow(this, flutterEngine.dartExecutor.binaryMessenger, io)
        intent?.let { videoWindow?.onIntent(it) }
        localMedia?.close()
        localMedia = LocalMediaLibrary(this, flutterEngine.dartExecutor.binaryMessenger)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "app.auralis/platform").setMethodCallHandler { call, result ->
            when (call.method) {
                "setupStatus" -> {
                    try { result.success(setup.status()) }
                    catch (_: Exception) { result.error("setup_status", "Device settings could not be checked.", null) }
                }
                "setupNotifications" -> setup.notifications(result)
                "setupBattery" -> setup.battery(result)
                "openExternalUrl" -> {
                    try {
                        val uri = android.net.Uri.parse(call.arguments as String)
                        require(uri.scheme == "https" && !uri.host.isNullOrEmpty() && uri.userInfo == null)
                        startActivity(Intent(Intent.ACTION_VIEW, uri))
                        result.success(null)
                    } catch (_: Exception) { result.error("browser", "Could not open the HTTPS link.", null) }
                }
                "updateInfo" -> {
                    try { result.success(updates.info()) }
                    catch (_: Exception) { result.error("update_cache", "Android update cache is unavailable.", null) }
                }
                "installUpdate" -> updates.install(call, result)
                "resetCredentialKey" -> work(result) { vault.reset(); null }
                "resetDeepLCredentialKey" -> work(result) { deepLVault.reset(); null }
                "encrypt", "decrypt", "encryptDeepL", "decryptDeepL" -> work(result) {
                    val bytes = call.arguments as ByteArray
                    val cipher = if (call.method.endsWith("DeepL")) deepLVault else vault
                    try {
                        if (call.method.startsWith("encrypt")) cipher.encrypt(bytes) else cipher.decrypt(bytes)
                    } finally {
                        bytes.fill(0)
                    }
                }
                "createDocument", "openDocument" -> {
                    if (pending != null) result.error("busy", "A file picker is already open.", null)
                    else {
                        val save = call.method == "createDocument"
                        val intent = Intent(if (save) Intent.ACTION_CREATE_DOCUMENT else Intent.ACTION_OPEN_DOCUMENT)
                            .addCategory(Intent.CATEGORY_OPENABLE)
                        intent.type = call.argument<String>("mime") ?: if (save) "application/json" else "*/*"
                        if (save) intent.putExtra(Intent.EXTRA_TITLE, call.argument<String>("name"))
                        try {
                            pending = result
                            startActivityForResult(intent, if (save) 4101 else 4102)
                        } catch (_: Exception) { pending = null; result.error("picker", "No document picker is available.", null) }
                    }
                }
                "portableMediaFingerprint" -> work(result, "media_identity") {
                    val uri = Uri.parse(call.arguments as String)
                    require(uri.scheme == "content")
                    val descriptor = contentResolver.openFileDescriptor(uri, "r")
                        ?: throw java.io.IOException("Media provider is unavailable")
                    android.os.ParcelFileDescriptor.AutoCloseInputStream(descriptor).use { input ->
                        val channel = input.channel
                        val length = channel.size()
                        if (length <= 0) null else {
                            val size = minOf(length, 16384L).toInt()
                            val digest = java.security.MessageDigest.getInstance("SHA-256")
                            digest.update("auralis-media-v1:$length:".toByteArray(Charsets.UTF_8))
                            val buffer = java.nio.ByteBuffer.allocate(size)
                            for (position in listOf(0L, (length - size) / 2, length - size)) {
                                channel.position(position)
                                buffer.clear()
                                while (buffer.hasRemaining()) {
                                    if (channel.read(buffer) <= 0)
                                        throw java.io.IOException("Could not read media identity")
                                }
                                digest.update(buffer.array())
                            }
                            digest.digest().joinToString("") { "%02x".format(it.toInt() and 255) }
                        }
                    }
                }
                "readDocument" -> work(result, "document_read") {
                    val uri = Uri.parse(call.argument<String>("uri"))
                    require(uri == selectedRead) { "Choose the file first" }
                    val maxBytes = (call.argument<Number>("maxBytes")?.toInt() ?: (64 * 1024 * 1024))
                    require(maxBytes in 1..(64 * 1024 * 1024)) { "Invalid read limit" }
                    val stream = contentResolver.openInputStream(uri)
                        ?: throw java.io.IOException("Document provider is unavailable")
                    stream.use { input ->
                        val output = java.io.ByteArrayOutputStream()
                        val buffer = ByteArray(64 * 1024)
                        while (true) {
                            val count = input.read(buffer)
                            if (count < 0) break
                            require(output.size().toLong() + count <= maxBytes.toLong()) { "File exceeds size limit" }
                            output.write(buffer, 0, count)
                        }
                        output.toByteArray()
                    }
                }
                "writeAudioDocument" -> work(result) {
                    val uri = Uri.parse(call.argument<String>("uri"))
                    require(uri == selectedWrite) { "Choose the destination first" }
                    val source = java.io.File(call.argument<String>("source")!!).canonicalFile
                    val root = cacheDir.canonicalFile
                    require(source.isFile && source.parentFile?.parentFile == root &&
                        source.parentFile!!.name.startsWith("auralis-song-")) { "Invalid audio export" }
                    source.inputStream().use { input ->
                        val output = contentResolver.openOutputStream(uri, "wt")
                            ?: throw java.io.IOException("Document provider is unavailable")
                        output.use { input.copyTo(it); it.flush() }
                    }
                    selectedWrite = null
                    null
                }
                "writeDocument" -> work(result) {
                    val uri = Uri.parse(call.argument<String>("uri"))
                    require(uri == selectedWrite) { "Choose the destination first" }
                    val bytes = call.argument<ByteArray>("bytes")!!
                    require(bytes.size <= 64 * 1024 * 1024) { "Export exceeds 64 MiB" }
                    contentResolver.openOutputStream(uri, "wt")!!.use { it.write(bytes); it.flush() }
                    selectedWrite = null
                    null
                }
                else -> result.notImplemented()
            }
        }
    }

    private fun work(result: MethodChannel.Result, operation: String = "storage", action: () -> Any?) {
        io.execute {
            try { val value = action(); runOnUiThread { result.success(value) } }
            catch (error: Exception) {
                val (code, message) = if (operation == "document_read") {
                    when (error) {
                        is SecurityException -> "document_permission" to
                            "Android could not read this backup. Select it again using the system file picker, or copy it to Downloads first."
                        is java.io.FileNotFoundException -> "document_missing" to
                            "The backup is missing or its provider cannot open it. Download it to this device and select it again."
                        is IllegalArgumentException -> "document_invalid" to
                            "${error.message}. Select an Auralis backup no larger than 64 MiB."
                        else -> "document_read" to
                            "The document provider could not read this backup. Download or copy it to Downloads, then select it again."
                    }
                } else {
                    "storage" to "Could not access local storage or the device credential key."
                }
                runOnUiThread { result.error(code, message, null) }
            }
        }
    }

    @Deprecated("Android document activity result bridge")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (updates.onActivityResult(requestCode)) return
        if (localMedia?.onActivityResult(requestCode, resultCode, data) == true) return
        if (videoWindow?.onActivityResult(requestCode, resultCode, data) == true) return
        if (requestCode != 4101 && requestCode != 4102) return
        val uri = if (resultCode == Activity.RESULT_OK) data?.data else null
        if (requestCode == 4101) selectedWrite = uri else selectedRead = uri
        pending?.success(uri?.toString())
        pending = null
    }
    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        videoWindow?.onIntent(intent)
    }

    override fun onWindowFocusChanged(hasFocus: Boolean) {
        super.onWindowFocusChanged(hasFocus)
        if (hasFocus) videoWindow?.onWindowFocused()
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        videoWindow?.onUserLeave()
    }

    override fun onPictureInPictureModeChanged(enabled: Boolean, configuration: Configuration) {
        if (Build.VERSION.SDK_INT >= 26) {
            super.onPictureInPictureModeChanged(enabled, configuration)
        }
        videoWindow?.onPipChanged(enabled)
    }

    override fun onDestroy() {
        musicVisualizer?.close()
        musicVisualizer = null
        videoWindow?.close()
        videoWindow = null
        pending?.success(null)
        pending = null
        localMedia?.close()
        localMedia = null
        updates.close()
        setup.close()
        io.shutdown()
        super.onDestroy()
    }

    override fun onRequestPermissionsResult(requestCode: Int, permissions: Array<out String>, grantResults: IntArray) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (musicVisualizer?.onPermissionsResult(requestCode) == true) return
        if (videoWindow?.onPermissionsResult(requestCode) == true) return
        setup.onPermissionsResult(requestCode)
    }

    override fun onPause() {
        musicVisualizer?.pause()
        super.onPause()
    }

    override fun onResume() {
        musicVisualizer?.resume()
        super.onResume()
    }
}
