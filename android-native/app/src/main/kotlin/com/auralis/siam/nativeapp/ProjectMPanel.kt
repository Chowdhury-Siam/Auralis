package com.auralis.siam.nativeapp

import android.content.Context
import android.util.Base64
import android.webkit.JavascriptInterface
import android.webkit.WebResourceRequest
import android.webkit.WebView
import android.webkit.WebViewClient
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONArray
import org.json.JSONObject

private const val visualizerDirectory = "visualizer"

private fun Context.visualizerText(name: String): String =
    this.assets.open("$visualizerDirectory/$name").bufferedReader().use { it.readText() }

private data class ProjectMPack(val document: String, val version: String, val size: Int, val names: List<String>)

@Composable
internal fun ProjectMPanel(song: String, playing: Boolean, waveform: ByteArray, rate: Int,
                           settings: JSONObject, reducedMotion: Boolean, model: AuralisModel) {
    val context = LocalContext.current
    val callbackScope = rememberCoroutineScope()
    val currentSettings by rememberUpdatedState(settings)
    var pack by remember { mutableStateOf<ProjectMPack?>(null) }
    var view by remember { mutableStateOf<WebView?>(null) }
    var ready by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf(false) }
    var preset by remember { mutableStateOf("") }
    var rotation by remember { mutableStateOf<JSONObject?>(null) }
    var chooser by remember { mutableStateOf(false) }
    var search by remember { mutableStateOf("") }

    LaunchedEffect(Unit) {
        pack = try {
            withContext(Dispatchers.IO) {
                var document = context.visualizerText("index.html")
                for ((slot, file) in listOf("BUTTERCHURN" to "butterchurn.js", "PRESETS" to "presets.js",
                    "AUDIOMOTION" to "audiomotion.js", "BRIDGE" to "bridge.js")) {
                    document = document.replaceFirst("/*__${slot}__*/",
                        context.visualizerText(file).replace("</script", "<\\/script"))
                }
                val metadata = JSONObject(context.visualizerText("projectm/catalog.json"))
                val names = metadata.getJSONArray("names")
                ProjectMPack(document, metadata.getString("version"), metadata.getInt("pageSize"),
                    List(names.length()) { names.getString(it) })
            }
        } catch (_: java.io.IOException) { error = true; null }
        catch (_: org.json.JSONException) { error = true; null }
    }

    val catalogue = pack
    if (catalogue == null || error) {
        Text(if (error) "The preset renderer could not start." else "Preparing visualizer…")
        return
    }
    AndroidView(
        modifier = Modifier.fillMaxWidth().height(220.dp),
        factory = { host ->
            WebView(host).apply {
                this.settings.javaScriptEnabled = true
                this.settings.allowFileAccess = false
                this.settings.allowContentAccess = false
                this.settings.blockNetworkLoads = true
                webViewClient = object : WebViewClient() {
                    override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest) = true
                }
                val target = this
                addJavascriptInterface(object {
                    @JavascriptInterface
                    fun postMessage(text: String) {
                        if (text.length > 32768) return
                        val message = try { JSONObject(text) } catch (_: org.json.JSONException) { return }
                        callbackScope.launch {
                            if (view !== target) return@launch
                            when (message.optString("type")) {
                                "ready" -> {
                                    val saved = rotationFor(currentSettings, catalogue)
                                    rotation = saved
                                    for (part in catalogue.names.chunked(500)) {
                                        target.evaluateJavascript("window.auralisVisuals.addPresetNames(${JSONArray(part)})", null)
                                    }
                                    target.evaluateJavascript("window.auralisVisuals.usePresetRotation(${saved.getLong("seed")},${saved.getLong("position")})", null)
                                    ready = true
                                }
                                "requestPreset" -> {
                                    val ticket = message.optInt("ticket", -1)
                                    val index = message.optInt("index", -1)
                                    if (ticket < 0 || index !in catalogue.names.indices) return@launch
                                    val body = withContext(Dispatchers.IO) {
                                        try {
                                            JSONArray(context.visualizerText("projectm/page-${index / catalogue.size}.json"))
                                                .getJSONObject(index % catalogue.size).toString()
                                        } catch (_: java.io.IOException) { "null" }
                                        catch (_: org.json.JSONException) { "null" }
                                    }
                                    if (view === target) target.evaluateJavascript(
                                        "window.auralisVisuals.deliverPreset($ticket,$body)", null)
                                }
                                "preset" -> {
                                    preset = message.optString("name")
                                    val position = message.optLong("rotationPosition", -1)
                                    val saved = rotation
                                    if (saved != null && position > saved.getLong("position") && position < (1L shl 48)) {
                                        saved.put("position", position)
                                        model.rememberVisualizerRotation(JSONObject(saved.toString()))
                                    }
                                }
                                "error" -> error = true
                            }
                        }
                    }
                }, "AuralisVisuals")
                view = this
                loadDataWithBaseURL(null, catalogue.document, "text/html", "UTF-8", null)
            }
        },
        onReset = null,
        onRelease = { browser ->
            if (view === browser) { view = null; ready = false }
            browser.removeJavascriptInterface("AuralisVisuals")
            browser.destroy()
        },
    )
    LaunchedEffect(ready, playing, song, settings, reducedMotion) {
        if (ready) {
            val options = JSONObject(settings.toString()).apply {
                put("mode", "visualizer"); put("song", song); put("active", playing)
                put("mobile", true)
                if (reducedMotion) { put("fps", 20); put("songMotion", false); put("cycle", false) }
            }
            view?.evaluateJavascript("window.auralisVisuals.configure($options)", null)
        }
    }
    LaunchedEffect(waveform, ready, playing) {
        if (ready && playing && rate in 8000..192000 && waveform.size in 128..4096) {
            val data = Base64.encodeToString(waveform, Base64.NO_WRAP)
            view?.evaluateJavascript("window.auralisVisuals.feed('$data',$rate)", null)
        }
    }
    if (preset.isNotBlank()) Text(preset)
    Row(horizontalArrangement = Arrangement.spacedBy(6.dp)) {
        TextButton(onClick = { view?.evaluateJavascript("window.auralisVisuals.step(-1)", null) }, enabled = ready) { Text("Previous") }
        TextButton(onClick = { chooser = true }, enabled = ready) { Text("Choose preset") }
        TextButton(onClick = { view?.evaluateJavascript("window.auralisVisuals.step(1)", null) }, enabled = ready) { Text("Next") }
    }
    TextButton(onClick = { model.visualizerPreference("cycle", !settings.optBoolean("cycle", true)) }) {
        Text(if (settings.optBoolean("cycle", true)) "Pause preset rotation" else "Enable preset rotation")
    }
    if (chooser) {
        val matches = remember(search, catalogue) { catalogue.names.filter { it.contains(search, ignoreCase = true) } }
        AlertDialog(onDismissRequest = { chooser = false }, title = { Text("ProjectM presets") }, text = {
            Column {
                OutlinedTextField(search, { search = it }, label = { Text("Search presets") }, singleLine = true)
                LazyColumn(Modifier.height(220.dp)) {
                    items(matches) { name ->
                        TextButton(onClick = {
                            model.visualizerPreference("preset", name)
                            chooser = false
                        }) { Text(name) }
                    }
                }
            }
        }, confirmButton = { TextButton(onClick = { chooser = false }) { Text("Close") } })
    }
}

private fun rotationFor(settings: JSONObject, catalogue: ProjectMPack): JSONObject {
    val saved = settings.optJSONObject("rotation")
    if (saved?.optString("catalogue") == catalogue.version && saved.optLong("seed") > 0) {
        return JSONObject(saved.toString())
    }
    val seed = (java.security.SecureRandom().nextInt().toLong() and 0xffffffffL).coerceAtLeast(1L)
    return JSONObject().put("catalogue", catalogue.version).put("seed", seed).put("position", 0)
}
