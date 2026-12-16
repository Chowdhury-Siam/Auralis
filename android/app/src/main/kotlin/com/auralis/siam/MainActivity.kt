package com.auralis.siam

import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.net.Uri
import android.os.Build
import com.google.zxing.client.android.Intents
import com.journeyapps.barcodescanner.ScanOptions
import com.ryanheise.audioservice.AudioServiceActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.util.concurrent.Executors

class MainActivity : AudioServiceActivity() {
    private companion object {
        const val ROOM_QR_REQUEST = 4103
        const val DEVICE_TREE_REQUEST = 4104
    }

    private val io = Executors.newSingleThreadExecutor()
    private val mediaIdentityIo = Executors.newSingleThreadExecutor()
    private val vault = VaultCipher()
    private val deepLVault = VaultCipher("auralis.deepl.v1")
    private val roomBotVault = VaultCipher("auralis.room.bot.v1")
    private val tmdbVault = VaultCipher("auralis.tmdb.v1")
    private val telegramProxyVault = VaultCipher("auralis.telegram-proxy.v1")
    private val updates by lazy { AndroidUpdateInstaller(this, io) }
    private val setup by lazy { DeviceSetup(this) }
    private val deviceTree by lazy { DeviceDocumentTree(contentResolver) }
    private var pending: MethodChannel.Result? = null
    private var pendingRoomQr: MethodChannel.Result? = null
    private var videoWindow: VideoWindow? = null
    private var musicVisualizer: MusicVisualizer? = null
    private var selectedRead: Uri? = null
    private var selectedWrite: Uri? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        musicVisualizer?.close()
        musicVisualizer = MusicVisualizer(this, flutterEngine.dartExecutor.binaryMessenger)
        videoWindow?.close()
        videoWindow = VideoWindow(this, flutterEngine.dartExecutor.binaryMessenger, io)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "app.auralis/platform").setMethodCallHandler { call, result ->
            when (call.method) {
                "setupStatus" -> {
                    try { result.success(setup.status()) }
                    catch (_: Exception) { result.error("setup_status", "Device settings could not be checked.", null) }
                }
                "setupNotifications" -> setup.notifications(result)
                "setupBattery" -> setup.battery(result)
                "scanRoomQr" -> scanRoomQr(result)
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
                "installUpdate" -> updates.install(call.argument("path"), call.argument("version"),
                    call.argument("sha256"), object : AndroidUpdateInstaller.Result {
                        override fun success() { result.success(true) }
                        override fun error(code: String, message: String) { result.error(code, message, null) }
                    })
                "localMediaIdentity" -> work(result, executor = mediaIdentityIo) {
                    LocalMediaIdentity.read(this, android.net.Uri.parse(call.arguments as String))
                }
                "readTelegramVault" -> work(result) {
                    val directory = java.io.File(requireNotNull(call.argument<String>("directory")))
                    require(directory.isAbsolute)
                    VaultCipher.readTelegramVault(directory, call.argument<Boolean>("proxy") == true)
                }
                "retireTelegramVault" -> work(result) {
                    VaultCipher.retireTelegramVault(
                        java.io.File(requireNotNull(call.argument<String>("directory"))),
                        requireNotNull(call.argument<String>("account")),
                        requireNotNull(call.argument<String>("scope")),
                    )
                    true
                }
                "resetCredentialKey" -> work(result) { vault.reset(); null }
                "resetDeepLCredentialKey" -> work(result) { deepLVault.reset(); null }
                "resetRoomBotCredentialKey" -> work(result) { roomBotVault.reset(); null }
                "resetTmdbCredentialKey" -> work(result) { tmdbVault.reset(); null }
                "resetTelegramProxyCredentialKey" -> work(result) { telegramProxyVault.reset(); null }
                "encrypt", "decrypt", "encryptDeepL", "decryptDeepL",
                "encryptRoomBot", "decryptRoomBot", "encryptTmdb", "decryptTmdb",
                "encryptTelegramProxy", "decryptTelegramProxy" -> work(result) {
                    val bytes = call.arguments as ByteArray
                    val cipher = when {
                        call.method.endsWith("DeepL") -> deepLVault
                        call.method.endsWith("RoomBot") -> roomBotVault
                        call.method.endsWith("Tmdb") -> tmdbVault
                        call.method.endsWith("TelegramProxy") -> telegramProxyVault
                        else -> vault
                    }
                    try {
                        if (call.method.startsWith("encrypt")) cipher.encrypt(bytes) else cipher.decrypt(bytes)
                    } finally {
                        bytes.fill(0)
                    }
                }
                "chooseDeviceTree" -> {
                    if (pending != null) result.error("busy", "A file picker is already open.", null)
                    else {
                        val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
                            .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION or
                                Intent.FLAG_GRANT_PREFIX_URI_PERMISSION)
                        try {
                            pending = result
                            startActivityForResult(intent, DEVICE_TREE_REQUEST)
                        } catch (_: Exception) {
                            pending = null
                            result.error("picker", "No folder picker is available.", null)
                        }
                    }
                }
                "openDeviceTree" -> work(result) {
                    deviceTree.open(requireNotNull(call.argument<String>("folder")))
                }
                "readDeviceTree" -> work(result) {
                    deviceTree.read(requireNotNull(call.argument<Number>("scan")).toLong())
                }
                "openDeviceTreeFiles", "openDeviceTreeAssets" -> work(result) {
                    deviceTree.openFiles(
                        requireNotNull(call.argument<Number>("scan")).toLong(),
                        requireNotNull(call.argument<List<String>>("uris")),
                        ranges = call.method == "openDeviceTreeAssets",
                    )
                }
                "closeDeviceTree" -> work(result) {
                    deviceTree.close(requireNotNull(call.argument<Number>("scan")).toLong())
                    null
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

    private fun scanRoomQr(result: MethodChannel.Result) {
        if (pendingRoomQr != null) {
            result.error("qr_busy", "The QR scanner is already open.", null)
            return
        }
        if (!packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY)) {
            result.error("qr_camera", "No camera is available. Open a QR image instead.", null)
            return
        }
        val options = ScanOptions()
            .setDesiredBarcodeFormats(ScanOptions.QR_CODE)
            .setPrompt("Point the camera at the Listen Together invitation.")
            .setBeepEnabled(false)
            .addExtra(Intents.Scan.SHOW_MISSING_CAMERA_PERMISSION_DIALOG, false)
        try {
            pendingRoomQr = result
            startActivityForResult(options.createScanIntent(this), ROOM_QR_REQUEST)
        } catch (_: Exception) {
            pendingRoomQr = null
            result.error("qr_camera", "Could not open the camera. Open a QR image instead.", null)
        }
    }

    private fun work(result: MethodChannel.Result, operation: String = "storage",
                     executor: java.util.concurrent.Executor = io, action: () -> Any?) {
        executor.execute {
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
        if (requestCode == ROOM_QR_REQUEST) {
            val result = pendingRoomQr
            pendingRoomQr = null
            if (data?.getBooleanExtra(Intents.Scan.MISSING_CAMERA_PERMISSION, false) == true) {
                result?.error("qr_permission", "Allow camera access for Auralis to scan a QR code.", null)
            } else {
                result?.success(if (resultCode == Activity.RESULT_OK) data?.getStringExtra(Intents.Scan.RESULT) else null)
            }
            return
        }
        if (requestCode == DEVICE_TREE_REQUEST) {
            val result = pending
            pending = null
            val uri = if (resultCode == Activity.RESULT_OK) data?.data else null
            if (uri == null || result == null) {
                result?.success(null)
                return
            }
            try {
                contentResolver.takePersistableUriPermission(uri, Intent.FLAG_GRANT_READ_URI_PERMISSION)
                result.success(uri.toString())
            } catch (_: SecurityException) {
                result.error("folder_permission", "The folder did not grant lasting read access.", null)
            }
            return
        }
        if (requestCode != 4101 && requestCode != 4102) return
        val uri = if (resultCode == Activity.RESULT_OK) data?.data else null
        if (requestCode == 4101) selectedWrite = uri else selectedRead = uri
        pending?.success(uri?.toString())
        pending = null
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
        pendingRoomQr?.success(null)
        pendingRoomQr = null
        updates.close()
        setup.close()
        io.execute { deviceTree.close() }
        io.shutdown()
        mediaIdentityIo.shutdownNow()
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
