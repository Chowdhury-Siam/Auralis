package com.auralis.siam.nativeapp

import android.net.Uri
import android.util.Base64
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.input.PasswordVisualTransformation
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import com.auralis.siam.R
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import org.json.JSONObject

internal data class LoginCountry(val iso: String, val name: String, val english: String, val code: String) {
    val label get() = "$name (+$code)"
    fun matches(query: String) = "$name $english $iso +$code".contains(query.trim(), ignoreCase = true)
}

internal fun parseLoginCountries(response: JSONObject): List<LoginCountry> {
    val result = response.optJSONArray("countries").objects().flatMap { country ->
        val iso = country.optString("country_code")
        val english = country.optString("english_name")
        val name = country.optString("name").ifBlank { english }
        val codes = country.optJSONArray("calling_codes")
        if (country.optBoolean("is_hidden") || !iso.matches(Regex("[A-Z]{2}")) || name.isBlank() || codes == null) emptyList()
        else (0 until codes.length()).mapNotNull { index ->
            codes.optString(index).takeIf { it.matches(Regex("[1-9][0-9]{0,5}")) }?.let {
                LoginCountry(iso, name, english, it)
            }
        }
    }.distinctBy { it.iso to it.code }.sortedBy { it.english }
    check(result.isNotEmpty())
    return result
}

internal fun internationalLoginNumber(input: String, country: LoginCountry?): String? {
    var number = input.trim().replace(Regex("[\\s().-]"), "")
    if (number.startsWith("00")) number = "+" + number.substring(2)
    if (!number.startsWith("+")) number = "+${country?.code ?: return null}$number"
    return number.takeIf { it.matches(Regex("\\+[1-9][0-9]{4,14}")) }
}

internal class LoginProxy private constructor(val server: String, val port: Int, private val secret: String) {
    val endpoint get() = if (server.contains(':')) "[$server]:$port" else "$server:$port"
    fun storage() = json("server" to server, "port" to port, "secret" to secret)
    fun tdlib() = json("@type" to "proxy", "server" to server, "port" to port,
        "type" to json("@type" to "proxyTypeMtproto", "secret" to secret))
    companion object {
        fun fromFields(host: String, rawPort: String, rawSecret: String): LoginProxy? {
            val server = host.trim().lowercase().removeSurrounding("[", "]")
            val port = rawPort.trim().toIntOrNull()?.takeIf { it in 1..65535 } ?: return null
            if (server.isEmpty() || server.length > 253) return null
            val validServer = if (server.contains(':')) {
                server.matches(Regex("[0-9a-f:.]+")) &&
                    runCatching { java.net.InetAddress.getByName(server) is java.net.Inet6Address }.getOrDefault(false)
            } else server.split('.').all { it.matches(Regex("[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?")) }
            if (!validServer) return null
            val value = rawSecret.trim()
            val hex = if (value.length % 2 == 0 && value.matches(Regex("[0-9a-fA-F]{32,510}"))) value.lowercase()
                else if (value.matches(Regex("[A-Za-z0-9_-]{22,340}={0,2}"))) {
                    try { Base64.decode(value, Base64.URL_SAFE or Base64.NO_WRAP).joinToString("") { "%02x".format(it.toInt() and 255) } }
                    catch (_: IllegalArgumentException) { return null }
                } else return null
            if (!(hex.length == 32 || hex.length == 34 && hex.startsWith("dd") ||
                    hex.length in 36..510 && hex.startsWith("ee"))) return null
            return LoginProxy(server, port, hex)
        }
        fun fromLink(text: String): LoginProxy? {
            if (text.length > 2048) return null
            return try {
                val uri = Uri.parse(text.trim())
                val valid = (uri.scheme == "tg" && uri.host == "proxy" && uri.path.orEmpty().isEmpty()) ||
                    (uri.scheme == "https" && uri.host in setOf("t.me", "telegram.me") && uri.path == "/proxy")
                if (!valid || uri.userInfo != null || uri.port != -1 || uri.fragment != null) return null
                fromFields(uri.getQueryParameters("server").singleOrNull() ?: return null,
                    uri.getQueryParameters("port").singleOrNull() ?: return null,
                    uri.getQueryParameters("secret").singleOrNull() ?: return null)
            } catch (_: IllegalArgumentException) { null }
        }
    }
}

private suspend fun publicLoginProxies(): List<LoginProxy> = withContext(Dispatchers.IO) {
    val connection = java.net.URL("https://raw.githubusercontent.com/SoliSpirit/mtproto/master/verified.txt")
        .openConnection() as java.net.HttpURLConnection
    connection.instanceFollowRedirects = false
    connection.connectTimeout = 8000
    connection.readTimeout = 8000
    try {
        check(connection.responseCode == 200 && connection.contentLength <= 128 * 1024)
        val bytes = connection.inputStream.use { input ->
            val output = java.io.ByteArrayOutputStream()
            val chunk = ByteArray(4096)
            while (true) {
                val count = input.read(chunk)
                if (count < 0) break
                check(output.size() + count <= 128 * 1024)
                output.write(chunk, 0, count)
            }
            output.toByteArray()
        }
        bytes.decodeToString().lineSequence().mapNotNull { LoginProxy.fromLink(it) }
            .distinctBy { it.storage().toString() }.take(100).toList()
    } finally { connection.disconnect() }
}

@Composable
internal fun LoginIcon(name: String, fallback: Int, modifier: Modifier = Modifier.size(20.dp)) {
    Icon(nativeMaterialPainter(name, fallback), null, modifier)
}

@Composable
internal fun LoginCard(content: @Composable ColumnScope.() -> Unit) {
    Surface(shape = NativeDesign.control, color = MaterialTheme.colorScheme.surfaceContainerLow,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant.copy(alpha = .55f))) {
        Column(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 10.dp), content = content)
    }
}

@Composable
private fun LoginField(value: String, change: (String) -> Unit, label: String, enabled: Boolean,
                       type: KeyboardType = KeyboardType.Text, password: Boolean = false,
                       submit: (() -> Unit)? = null) {
    val colors = MaterialTheme.colorScheme
    TextField(value, change, Modifier.fillMaxWidth(), enabled = enabled, singleLine = true,
        label = { Text(label) }, shape = NativeDesign.field,
        colors = TextFieldDefaults.colors(focusedContainerColor = colors.surfaceContainerHigh,
            unfocusedContainerColor = colors.surfaceContainerHigh, disabledContainerColor = colors.surfaceContainerHigh,
            focusedIndicatorColor = androidx.compose.ui.graphics.Color.Transparent,
            unfocusedIndicatorColor = androidx.compose.ui.graphics.Color.Transparent,
            disabledIndicatorColor = androidx.compose.ui.graphics.Color.Transparent),
        keyboardOptions = KeyboardOptions(keyboardType = type, imeAction = ImeAction.Done, autoCorrectEnabled = false),
        keyboardActions = KeyboardActions(onDone = { submit?.invoke() }),
        visualTransformation = if (password) PasswordVisualTransformation() else VisualTransformation.None)
}

@Composable
private fun LoginOutline(label: String, icon: String, fallback: Int, enabled: Boolean, action: () -> Unit) {
    OutlinedButton(onClick = action, enabled = enabled, modifier = Modifier.fillMaxWidth().heightIn(min = 40.dp),
        shape = NativeDesign.control) {
        LoginIcon(icon, fallback, Modifier.size(18.dp)); Spacer(Modifier.width(10.dp))
        Text(label, style = MaterialTheme.typography.labelLarge)
    }
}

@Composable
internal fun NativeTelegramAccount(state: Screen, model: AuralisModel, stop: () -> Unit,
                                   qr: @Composable (String) -> Unit) {
    var apiId by remember { mutableStateOf("") }
    var hash by remember { mutableStateOf("") }
    var phone by remember { mutableStateOf("") }
    var value by remember(state.authorization) { mutableStateOf("") }
    var country by remember { mutableStateOf<LoginCountry?>(null) }
    var sentPhone by remember { mutableStateOf<String?>(null) }
    var editing by remember { mutableStateOf(false) }
    var error by remember(state.authorization) { mutableStateOf<String?>(null) }
    var advanced by remember { mutableStateOf(false) }
    var countries by remember { mutableStateOf(false) }
    var proxy by remember { mutableStateOf(false) }
    var confirm by remember { mutableStateOf(false) }
    val ready = state.authorization == "authorizationStateReady"
    val initial = state.authorization in setOf("disconnected", "connectionError", "authorizationStateClosed")
    val enteringPhone = state.authorization == "authorizationStateWaitPhoneNumber" || editing
    val enabled = state.task == null
    val configured = Telegram.hasApplicationCredentials && !advanced
    LaunchedEffect(state.authorization) {
        if (state.authorization != "authorizationStateWaitCode") editing = false
        if (ready || state.authorization == "disconnected") { phone = ""; sentPhone = null; hash = "" }
    }
    fun submit() {
        if (enteringPhone) {
            val number = internationalLoginNumber(phone, country)
            if (number == null) {
                error = if (country == null && !phone.startsWith("+") && !phone.startsWith("00"))
                    "Choose a country code or enter a full number beginning with +."
                else "Enter a valid international phone number."
                return
            }
            error = null
            sentPhone = number
            if (editing) { model.changeLoginPhone(number); editing = false } else model.submit(number)
        } else if (initial) {
            if (configured) model.startTelegram(useApplicationIdentity = state.authorization == "connectionError")
            else if (apiId.toLongOrNull()?.let { it in 1..2147483647L } == true && hash.matches(Regex("[0-9a-fA-F]{32}"))) {
                model.connect(apiId, hash); hash = ""
            } else error = "Enter a valid Telegram API ID and hash."
        } else if (value.isNotBlank()) { model.submit(value); value = "" }
    }
    Box(Modifier.fillMaxSize().verticalScroll(rememberScrollState()).padding(horizontal = 16.dp),
        contentAlignment = Alignment.TopCenter) {
        Column(Modifier.widthIn(max = 500.dp).fillMaxWidth().padding(bottom = 16.dp)) {
            Column(Modifier.padding(start = 4.dp, top = 10.dp, end = 4.dp, bottom = 7.dp)) {
                Text("Telegram sign-in", color = MaterialTheme.colorScheme.primary,
                    style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.Bold)
                Spacer(Modifier.height(3.dp))
                Text(if (state.selection.source.video) "Connect Telegram to browse videos from your channels."
                    else "Connect Telegram to browse music from your channels.",
                    style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            LoginCard {
                LoginOutline("Telegram proxy", "alt_route_rounded", R.drawable.native_pref_accounts, enabled) { proxy = true }
                Spacer(Modifier.height(18.dp))
                if (ready) {
                    Text("Telegram connected", style = MaterialTheme.typography.titleMedium)
                    TextButton(onClick = model::refresh, enabled = enabled) { Text("Refresh channels") }
                    TextButton(onClick = { confirm = true }, enabled = enabled) { Text("Sign out") }
                } else if (initial) {
                    if (configured) Text("Sign in with your Telegram account to access your music channels.")
                    else {
                        Text("Create an API application at my.telegram.org, then enter its details here.",
                            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                        Spacer(Modifier.height(16.dp))
                        LoginField(apiId, { apiId = it.filter(Char::isDigit).take(10) }, "Telegram API ID", enabled, KeyboardType.Number)
                        Spacer(Modifier.height(12.dp))
                        LoginField(hash, { hash = it.take(32) }, "Telegram API hash", enabled, password = true)
                    }
                    if (state.authorization == "connectionError") {
                        TextButton(onClick = model::restore, enabled = enabled) { Text("Retry saved account") }
                        if (Telegram.hasApplicationCredentials) TextButton(onClick = { advanced = !advanced }, enabled = enabled) {
                            Text(if (advanced) "Use application credentials" else "Use different API credentials")
                        }
                    }
                    Spacer(Modifier.height(18.dp))
                    Button(onClick = ::submit, modifier = Modifier.fillMaxWidth().heightIn(min = 44.dp),
                        enabled = enabled && (configured || (apiId.toLongOrNull()?.let { it in 1..2147483647L } == true &&
                            hash.matches(Regex("[0-9a-fA-F]{32}")))), shape = NativeDesign.control) { Text("Connect Telegram") }
                } else if (enteringPhone) {
                    OutlinedButton(onClick = { countries = true }, enabled = enabled,
                        shape = NativeDesign.control, modifier = Modifier.fillMaxWidth().heightIn(min = 44.dp)) {
                        LoginIcon("public_rounded", R.drawable.native_browse)
                        Spacer(Modifier.width(10.dp))
                        Text(country?.label ?: "Choose country code", Modifier.weight(1f), maxLines = 2, overflow = TextOverflow.Ellipsis)
                        LoginIcon("expand_more_rounded", R.drawable.native_down)
                    }
                    Spacer(Modifier.height(14.dp))
                    LoginField(phone, { phone = it.take(64); error = null }, "Phone number", enabled, KeyboardType.Phone, submit = ::submit)
                    Text(country?.let { "Enter the number after +${it.code}, or paste a full +number." }
                        ?: "Choose a country, or paste a full +number.",
                        Modifier.padding(start = 16.dp, top = 4.dp), style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant)
                    if (editing) TextButton(onClick = { editing = false }, enabled = enabled) { Text("Cancel number change") }
                    Spacer(Modifier.height(18.dp))
                    Button(onClick = ::submit, modifier = Modifier.fillMaxWidth().heightIn(min = 44.dp),
                        enabled = enabled, shape = NativeDesign.control) { Text(if (editing) "Send new code" else "Continue") }
                    if (!editing) {
                        Spacer(Modifier.height(14.dp))
                        LoginOutline("Sign in with QR code", "qr_code_2_rounded", R.drawable.native_pref_accounts, enabled, model::requestQr)
                    }
                } else if (state.authorization == "authorizationStateWaitOtherDeviceConfirmation") {
                    Text("Scan with Telegram", style = MaterialTheme.typography.titleMedium)
                    Spacer(Modifier.height(8.dp))
                    Text("On a phone already signed in to Telegram, open Settings → Devices → Link Desktop Device and scan this code.")
                    Spacer(Modifier.height(16.dp))
                    Box(Modifier.fillMaxWidth(), contentAlignment = Alignment.Center) {
                        state.qrLink?.let { qr(it) } ?: Text("Waiting for Telegram to provide a QR code…")
                    }
                    Spacer(Modifier.height(12.dp))
                    LoginOutline("Use phone number instead", "phone_android_rounded", R.drawable.native_back, enabled, model::cancelQr)
                } else {
                    val label = when (state.authorization) {
                        "authorizationStateWaitCode" -> "Login code from Telegram"
                        "authorizationStateWaitPassword" -> "Two-step verification password"
                        "authorizationStateWaitEmailAddress" -> "Email address requested by Telegram"
                        "authorizationStateWaitEmailCode" -> "Email verification code"
                        else -> null
                    }
                    if (label != null) {
                        if (state.authorization == "authorizationStateWaitCode") {
                            Text(sentPhone?.let { "Code sent to $it" } ?: "Enter the code sent by Telegram.")
                            TextButton(onClick = { editing = true; value = "" }, enabled = enabled) { Text("Change number") }
                        }
                        val kind = when (state.authorization) {
                            "authorizationStateWaitCode", "authorizationStateWaitEmailCode" -> KeyboardType.Number
                            "authorizationStateWaitEmailAddress" -> KeyboardType.Email
                            else -> KeyboardType.Password
                        }
                        LoginField(value, { value = it.take(512) }, label, enabled, kind,
                            state.authorization == "authorizationStateWaitPassword", ::submit)
                        Spacer(Modifier.height(18.dp))
                        Button(onClick = ::submit, enabled = enabled, shape = NativeDesign.control,
                            modifier = Modifier.fillMaxWidth().heightIn(min = 44.dp)) { Text("Continue") }
                        if (state.authorization == "authorizationStateWaitCode") {
                            Spacer(Modifier.height(14.dp))
                            LoginOutline("Sign in with QR code", "qr_code_2_rounded", R.drawable.native_pref_accounts, enabled, model::requestQr)
                        }
                    } else Text(when (state.authorization) {
                        "authorizationStateWaitRegistration" -> "Create your Telegram account in the official app first, then restart Auralis."
                        "authorizationStateLoggingOut" -> "Signing out of Telegram…"
                        else -> "Connecting securely to Telegram…"
                    }, color = MaterialTheme.colorScheme.onSurfaceVariant)
                }
                (error ?: state.authError)?.let {
                    Text(it, Modifier.padding(top = 14.dp), style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.error)
                }
            }
            Spacer(Modifier.height(5.dp))
            LoginCard {
                Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Box(Modifier.size(34.dp).clip(androidx.compose.foundation.shape.RoundedCornerShape(12.dp))
                        .background(MaterialTheme.colorScheme.primaryContainer.copy(alpha = .55f)), contentAlignment = Alignment.Center) {
                        Icon(nativeMaterialPainter("shield_outlined", R.drawable.native_pref_accounts), null,
                            Modifier.size(20.dp), tint = MaterialTheme.colorScheme.primary)
                    }
                    Spacer(Modifier.width(10.dp))
                    Column(Modifier.weight(1f)) {
                        Text("Protected on this device", style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                        Text("Credentials are encrypted. Login codes and passwords are never saved.",
                            style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                }
            }
        }
    }
    if (countries) CountryPicker(model, country, { countries = false }) { country = it; error = null; countries = false }
    if (proxy) TelegramProxyDialog(state, model) { proxy = false }
    if (confirm) NativeDialog(onDismissRequest = { confirm = false }, title = { Text("Sign out of Telegram?") },
        text = { Text("You’ll need to authorize Telegram again to access your channels.") },
        confirmButton = { TextButton(onClick = { confirm = false; stop(); model.signOut() }) { Text("Sign out") } },
        dismissButton = { TextButton(onClick = { confirm = false }) { Text("Cancel") } })
}

@Composable
private fun CountryPicker(model: AuralisModel, selected: LoginCountry?, close: () -> Unit, choose: (LoginCountry) -> Unit) {
    var query by remember { mutableStateOf("") }
    var retry by remember { mutableIntStateOf(0) }
    var failed by remember { mutableStateOf(false) }
    val countries by produceState<List<LoginCountry>?>(null, retry) {
        value = null; failed = false
        try { value = model.loginCountries() }
        catch (error: Exception) { if (error is CancellationException) throw error; failed = true }
    }
    NativeDialog(onDismissRequest = close, title = { Text("Choose country code") }, width = 420.dp, scrollable = false,
        confirmButton = { TextButton(onClick = close) { Text("Close") } }, text = {
            LoginField(query, { query = it.take(100) }, "Search country or code", true)
            Spacer(Modifier.height(8.dp))
            when {
                failed -> {
                    Text("Could not load countries. Retry, or enter a full +number on the sign-in page.")
                    TextButton(onClick = { retry++ }) { Text("Retry") }
                }
                countries == null -> Box(Modifier.fillMaxWidth().padding(24.dp), contentAlignment = Alignment.Center) { CircularProgressIndicator() }
                else -> {
                    val visible = countries.orEmpty().filter { it.matches(query) }
                    if (visible.isEmpty()) Text("No matching country.", Modifier.padding(12.dp))
                    else LazyColumn(Modifier.heightIn(max = 360.dp), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        items(visible, key = { "${it.iso}:${it.code}" }) { country ->
                            Surface(onClick = { choose(country) }, shape = NativeDesign.control,
                                color = if (country == selected) MaterialTheme.colorScheme.primaryContainer else MaterialTheme.colorScheme.surfaceContainerLow) {
                                Row(Modifier.fillMaxWidth().padding(12.dp), verticalAlignment = Alignment.CenterVertically) {
                                    Column(Modifier.weight(1f)) {
                                        Text(country.name, fontWeight = FontWeight.SemiBold)
                                        Text("${country.iso} · +${country.code}", style = MaterialTheme.typography.bodySmall)
                                    }
                                    if (country == selected) LoginIcon("check_rounded", R.drawable.native_chevron)
                                }
                            }
                        }
                    }
                }
            }
        })
}

@Composable
private fun TelegramProxyDialog(state: Screen, model: AuralisModel, close: () -> Unit) {
    val scope = rememberCoroutineScope()
    var selected by remember { mutableStateOf<LoginProxy?>(null) }
    var known by remember { mutableStateOf(false) }
    var busy by remember { mutableStateOf(false) }
    var manual by remember { mutableStateOf(true) }
    var server by remember { mutableStateOf("") }
    var port by remember { mutableStateOf("") }
    var secret by remember { mutableStateOf("") }
    var link by remember { mutableStateOf("") }
    var message by remember { mutableStateOf<String?>(null) }
    var failed by remember { mutableStateOf(false) }
    var directory by remember { mutableStateOf<List<LoginProxy>?>(null) }
    val active = state.authorization in setOf("authorizationStateReady", "authorizationStateWaitPhoneNumber",
        "authorizationStateWaitCode", "authorizationStateWaitPassword", "authorizationStateWaitOtherDeviceConfirmation")
    val enabled = !busy && state.task == null
    fun run(errorMessage: String, block: suspend () -> Unit) {
        if (busy) return
        busy = true; message = null; failed = false
        scope.launch {
            try { block() }
            catch (error: Exception) {
                if (error is CancellationException) throw error
                failed = true; message = errorMessage
            } finally { busy = false }
        }
    }
    fun select(proxy: LoginProxy?) = run("The Telegram proxy setting could not be saved or applied.") {
        model.changeTelegramProxy(proxy); selected = proxy; known = true
        server = ""; port = ""; secret = ""; link = ""
        message = if (proxy == null) "Direct connection selected."
            else if (active) "Proxy applied. Check it to verify access from this network." else "Proxy saved for the next Telegram connection."
    }
    LaunchedEffect(Unit) {
        busy = true
        try { selected = model.savedTelegramProxy(); known = true }
        catch (error: Exception) { if (error is CancellationException) throw error; failed = true; message = "The saved Telegram proxy could not be read." }
        finally { busy = false }
    }
    NativeDialog(onDismissRequest = { if (!busy) close() }, width = 520.dp, title = { Text("Telegram proxy") },
        confirmButton = { TextButton(onClick = close, enabled = !busy) { Text("Close") } }, text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text(selected?.let { "Selected proxy · ${it.endpoint}" } ?: if (known) "Direct connection" else "Proxy setting unavailable")
                if (state.proxyIssue) Text("The saved Telegram proxy could not be applied.", color = MaterialTheme.colorScheme.error)
                OutlinedButton(onClick = { select(null) }, enabled = enabled) { Text("Use direct connection") }
                selected?.takeIf { active }?.let { current ->
                    OutlinedButton(enabled = enabled, onClick = {
                        run("This proxy did not reach Telegram from your network.") {
                            message = "Telegram reached in ${model.checkTelegramProxy(current)} ms."
                        }
                    }) { Text("Check proxy") }
                }
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    FilterChip(manual, { manual = true }, { Text("Manual entry") }, enabled = enabled)
                    FilterChip(!manual, { manual = false }, { Text("Paste link") }, enabled = enabled)
                }
                if (manual) {
                    LoginField(server, { server = it.take(253) }, "Server", enabled, KeyboardType.Uri)
                    LoginField(port, { port = it.filter(Char::isDigit).take(5) }, "Port", enabled, KeyboardType.Number)
                    LoginField(secret, { secret = it.take(510) }, "Secret", enabled, password = true)
                } else LoginField(link, { link = it.take(2048) }, "MTProto proxy link", enabled, KeyboardType.Uri)
                Button(enabled = enabled, onClick = {
                    val entered = if (manual) LoginProxy.fromFields(server, port, secret) else LoginProxy.fromLink(link)
                    if (entered != null) select(entered)
                    else { failed = true; message = if (manual) "Enter a valid server, port and MTProto secret." else "Paste a valid tg://proxy or https://t.me/proxy link." }
                }) { Text(if (manual) "Use proxy" else "Use proxy link") }
                if (busy) LinearProgressIndicator(Modifier.fillMaxWidth())
                message?.let { Text(it, color = if (failed) MaterialTheme.colorScheme.error else MaterialTheme.colorScheme.onSurfaceVariant) }
                HorizontalDivider()
                Text("SoliSpirit public proxies", style = MaterialTheme.typography.titleSmall)
                Text("These servers are operated by third parties. Choose one to use it.")
                OutlinedButton(onClick = { run("The SoliSpirit proxy list could not be loaded.") { directory = publicLoginProxies() } },
                    enabled = enabled) { Text(if (directory == null) "Fetch public proxies" else "Refresh public proxies") }
                directory?.forEach { entry ->
                    Row(Modifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                        Text(entry.endpoint, Modifier.weight(1f), maxLines = 1, overflow = TextOverflow.Ellipsis)
                        TextButton(onClick = { select(entry) }, enabled = enabled) { Text("Use") }
                    }
                }
            }
        })
}
