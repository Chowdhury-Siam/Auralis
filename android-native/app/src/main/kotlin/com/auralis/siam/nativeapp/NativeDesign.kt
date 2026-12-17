package com.auralis.siam.nativeapp

import androidx.compose.animation.core.*
import androidx.compose.foundation.Canvas
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.gestures.detectDragGestures
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.res.painterResource
import androidx.compose.ui.semantics.*
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.font.Font
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.auralis.siam.R
import kotlin.math.PI
import kotlin.math.sin

// Flutter requests Segoe UI, which is not distributable with Android. Flutter's
// Android Latin fallback is Roboto, independent of vendor system-font overrides.
private val flutterAndroidFont = FontFamily(
    Font(R.font.native_roboto_regular, FontWeight.Normal),
    Font(R.font.native_roboto_bold, FontWeight.Bold),
    Font(R.font.native_roboto_italic, FontWeight.Normal, FontStyle.Italic),
    Font(R.font.native_roboto_bold_italic, FontWeight.Bold, FontStyle.Italic),
)

internal fun nativeFlutterTypography(): Typography {
    val base = Typography()
    return Typography(
        displayLarge = base.displayLarge.copy(fontFamily = flutterAndroidFont),
        displayMedium = base.displayMedium.copy(fontFamily = flutterAndroidFont),
        displaySmall = base.displaySmall.copy(fontFamily = flutterAndroidFont),
        headlineLarge = base.headlineLarge.copy(fontFamily = flutterAndroidFont),
        headlineMedium = base.headlineMedium.copy(fontFamily = flutterAndroidFont),
        headlineSmall = base.headlineSmall.copy(fontFamily = flutterAndroidFont),
        titleLarge = base.titleLarge.copy(fontFamily = flutterAndroidFont),
        titleMedium = base.titleMedium.copy(fontFamily = flutterAndroidFont),
        titleSmall = base.titleSmall.copy(fontFamily = flutterAndroidFont),
        bodyLarge = base.bodyLarge.copy(fontFamily = flutterAndroidFont),
        bodyMedium = base.bodyMedium.copy(fontFamily = flutterAndroidFont),
        bodySmall = base.bodySmall.copy(fontFamily = flutterAndroidFont),
        labelLarge = base.labelLarge.copy(fontFamily = flutterAndroidFont),
        labelMedium = base.labelMedium.copy(fontFamily = flutterAndroidFont),
        labelSmall = base.labelSmall.copy(fontFamily = flutterAndroidFont),
    )
}

internal object NativeDesign {
    val card = RoundedCornerShape(24.dp)
    val hero = RoundedCornerShape(30.dp)
    val control = RoundedCornerShape(16.dp)
    val field = RoundedCornerShape(14.dp)
    val dock = RoundedCornerShape(28.dp)
    val dialog = RoundedCornerShape(28.dp)
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
internal fun NativeNavigation(style: String, radius: Float, reducedMotion: Boolean, selected: Int,
    video: Boolean, select: (Int) -> Unit, hold: () -> Unit) {
    val full = style == "fullWidth"
    val expressive = style == "expressive"
    val labels = listOf("Home", "Browse", "Library")
    val icons = listOf(R.drawable.native_home, R.drawable.native_browse,
        if (video) R.drawable.native_library_video else R.drawable.native_library_music)
    Surface(Modifier.fillMaxWidth().navigationBarsPadding().height(80.dp)
        .padding(horizontal = if (full) 0.dp else 12.dp, vertical = if (full) 0.dp else 8.dp),
        shape = RoundedCornerShape(if (full) 0.dp else radius.dp),
        color = if (full) MaterialTheme.colorScheme.surfaceContainerLowest else MaterialTheme.colorScheme.surfaceContainerHigh) {
        Row(Modifier.fillMaxSize(), verticalAlignment = Alignment.CenterVertically) {
            labels.forEachIndexed { index, label ->
                val active = selected == index
                val width by animateDpAsState(if (active || full) 56.dp else 42.dp,
                    animationSpec = if (reducedMotion) snap() else tween(200), label = "Navigation indicator")
                Column(Modifier.weight(1f).fillMaxHeight().combinedClickable(
                    onClick = { select(index) }, onLongClick = if (index == 0) hold else null,
                    onLongClickLabel = if (index == 0) "Switch Music and Video" else null,
                    role = Role.Tab).semantics { this.selected = active; contentDescription = label },
                    horizontalAlignment = Alignment.CenterHorizontally, verticalArrangement = Arrangement.Center) {
                    Box(Modifier.size(width, if (full) 32.dp else if (expressive) 28.dp else 40.dp)
                        .clip(RoundedCornerShape(20.dp)).background(if (active) MaterialTheme.colorScheme.primaryContainer else Color.Transparent),
                        contentAlignment = Alignment.Center) {
                        Icon(nativeMaterialPainter(icons[index]), null, Modifier.size(if (full) 24.dp else 21.dp),
                            tint = if (active) MaterialTheme.colorScheme.onPrimaryContainer else MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    if (full || expressive) Text(label,
                        style = MaterialTheme.typography.labelMedium,
                        fontWeight = if (active) FontWeight.Bold else FontWeight.Medium,
                        color = if (active) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant)
                }
            }
        }
    }
}

@OptIn(ExperimentalFoundationApi::class)
@Composable
internal fun NativeSidebar(selected: Int, video: Boolean, narrow: Boolean, short: Boolean, select: (Int) -> Unit,
    hold: () -> Unit, settings: () -> Unit, settingsSelected: Boolean) {
    Column(Modifier.width(if (narrow) 72.dp else 202.dp).fillMaxHeight()
        .background(MaterialTheme.colorScheme.surfaceContainerLowest)
        .padding(horizontal = if (narrow) 8.dp else 14.dp, vertical = if (short) 8.dp else 16.dp),
        horizontalAlignment = Alignment.CenterHorizontally) {
        if (!short) {
            Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                Icon(nativeMaterialPainter(R.drawable.native_wave), null, Modifier.size(30.dp), tint = MaterialTheme.colorScheme.primary)
                if (!narrow) Text("Auralis", fontSize = 27.sp, letterSpacing = (-1.3).sp, fontWeight = FontWeight.Bold)
            }
            Spacer(Modifier.height(if (narrow) 28.dp else 40.dp))
        }
        val icons = listOf(R.drawable.native_home, R.drawable.native_browse,
            if (video) R.drawable.native_library_video else R.drawable.native_library_music)
        listOf("Home", "Browse", "Library").forEachIndexed { index, label ->
            val active = selected == index
            Row(Modifier.fillMaxWidth().clip(RoundedCornerShape(18.dp))
                .background(if (active) MaterialTheme.colorScheme.primaryContainer else Color.Transparent)
                .combinedClickable(onClick = { select(index) }, onLongClick = if (index == 0) hold else null)
                .padding(horizontal = 14.dp, vertical = if (short) 10.dp else 16.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = if (narrow) Arrangement.Center else Arrangement.spacedBy(12.dp)) {
                val color = if (active) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant
                Icon(nativeMaterialPainter(icons[index]), if (narrow) label else null, Modifier.size(23.dp), tint = color)
                if (!narrow) Text(label, color = color, fontWeight = FontWeight.SemiBold)
            }
            Spacer(Modifier.height(8.dp))
        }
        Spacer(Modifier.weight(1f))
        IconButton(onClick = settings, colors = IconButtonDefaults.iconButtonColors(
            containerColor = if (settingsSelected) MaterialTheme.colorScheme.primaryContainer else Color.Transparent)) {
            Icon(nativeMaterialPainter(R.drawable.native_settings), "Settings")
        }
    }
}

/** Flutter WaveSeekBar: 3dp stroke, 24dp wavelength, 3dp amplitude and 5dp thumb. */
@Composable
internal fun NativeWaveSeek(value: Float, enabled: Boolean, playing: Boolean, reducedMotion: Boolean,
    onSeek: (Float) -> Unit, modifier: Modifier = Modifier, active: Color = MaterialTheme.colorScheme.primary,
    inactive: Color = MaterialTheme.colorScheme.onSurfaceVariant.copy(alpha = .24f)) {
    var dragged by remember { mutableStateOf<Float?>(null) }
    val fraction = (dragged ?: value).coerceIn(0f, 1f)
    val seek by rememberUpdatedState(onSeek)
    val current by rememberUpdatedState(fraction)
    val phase = if (playing && enabled && !reducedMotion) {
        val transition = rememberInfiniteTransition(label = "Playback wave")
        val motion by transition.animateFloat(0f, 1f, infiniteRepeatable(tween(2000, easing = LinearEasing)),
            label = "Phase")
        motion
    } else 0f
    Canvas(modifier.fillMaxWidth().semantics {
        contentDescription = "Playback position"
        progressBarRangeInfo = ProgressBarRangeInfo(fraction, 0f..1f)
        if (enabled) setProgress { seek(it.coerceIn(0f, 1f)); true }
        else disabled()
    }.pointerInput(enabled) {
        if (enabled) detectTapGestures { point -> seek(((point.x - 10.dp.toPx()) / (size.width - 20.dp.toPx()).coerceAtLeast(1f)).coerceIn(0f, 1f)) }
    }.pointerInput(enabled) {
        if (enabled) detectDragGestures(onDragStart = { point ->
            dragged = ((point.x - 10.dp.toPx()) / (size.width - 20.dp.toPx()).coerceAtLeast(1f)).coerceIn(0f, 1f)
        }, onDragEnd = { dragged?.let(seek); dragged = null }, onDragCancel = { dragged = null }) { change, _ ->
            change.consume()
            dragged = ((change.position.x - 10.dp.toPx()) / (size.width - 20.dp.toPx()).coerceAtLeast(1f)).coerceIn(0f, 1f)
        }
    }) {
        val start = 10.dp.toPx()
        val end = (size.width - start).coerceAtLeast(start)
        val y = center.y
        val length = (end - start) * current
        val stroke = 3.dp.toPx()
        drawLine(inactive, Offset(start, y), Offset(end, y), stroke, StrokeCap.Round)
        if (length > 0f) {
            val path = Path().apply { moveTo(start, y) }
            val step = 2.dp.toPx()
            var distance = step
            while (distance < length) {
                val taper = minOf(1f, distance / 12.dp.toPx(), (length - distance) / 12.dp.toPx())
                val amplitude = if (reducedMotion) 0f else 3.dp.toPx()
                path.lineTo(start + distance, y + sin((distance / 24.dp.toPx() - phase) * 2 * PI).toFloat() * amplitude * taper)
                distance += step
            }
            path.lineTo(start + length, y)
            drawPath(path, active, style = Stroke(stroke, cap = StrokeCap.Round))
        }
        drawCircle(active, 5.dp.toPx(), Offset(start + length, y))
    }
}

@Composable
internal fun NativePreferenceTile(title: String, detail: String, open: () -> Unit) {
    Surface(onClick = open, shape = NativeDesign.control, color = MaterialTheme.colorScheme.surfaceContainerLow,
        border = androidx.compose.foundation.BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant.copy(alpha = .55f))) {
        Row(Modifier.fillMaxWidth().heightIn(min = 56.dp).padding(horizontal = 12.dp, vertical = 4.dp),
            horizontalArrangement = Arrangement.spacedBy(10.dp), verticalAlignment = Alignment.CenterVertically) {
            Box(Modifier.size(34.dp).clip(RoundedCornerShape(12.dp)).background(MaterialTheme.colorScheme.primaryContainer.copy(alpha = .55f)),
                contentAlignment = Alignment.Center) {
                val icon = when (title) {
                    "Music playback" -> R.drawable.native_pref_music
                    "Video player" -> R.drawable.native_pref_video
                    "Library" -> R.drawable.native_pref_sort
                    "Lyrics & translation" -> R.drawable.native_pref_lyrics
                    "Appearance & startup" -> R.drawable.native_pref_appearance
                    "Accounts & sync" -> R.drawable.native_pref_accounts
                    "Listen Together" -> R.drawable.native_pref_room
                    "Storage & backup" -> R.drawable.native_pref_storage
                    "About & updates" -> R.drawable.native_pref_about
                    else -> R.drawable.native_settings
                }
                Icon(nativeMaterialPainter(icon), null, Modifier.size(20.dp), tint = MaterialTheme.colorScheme.primary)
            }
            Column(Modifier.weight(1f)) {
                Text(title, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                if (detail.isNotEmpty()) Text(detail, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
            }
            Icon(nativeMaterialPainter(R.drawable.native_chevron), null, Modifier.size(18.dp), tint = MaterialTheme.colorScheme.primary)
        }
    }
}

@Composable
internal fun NativePreferenceSection(title: String) {
    Text(title, Modifier.padding(start = 4.dp, top = 10.dp, bottom = 7.dp),
        style = MaterialTheme.typography.titleSmall, color = MaterialTheme.colorScheme.primary, fontWeight = FontWeight.Bold)
}

@Composable
internal fun NativePreferenceSwitch(title: String, value: Boolean, onChange: (Boolean) -> Unit, description: String? = null) {
    val colors = MaterialTheme.colorScheme
    Surface(onClick = { onChange(!value) }, shape = NativeDesign.control, color = colors.surfaceContainerLow,
        border = androidx.compose.foundation.BorderStroke(1.dp, if (value) colors.primary.copy(alpha = .48f) else colors.outlineVariant.copy(alpha = .55f))) {
        Row(Modifier.fillMaxWidth().heightIn(min = 52.dp).padding(horizontal = 12.dp, vertical = 1.dp),
            verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(10.dp)) {
            Column(Modifier.weight(1f)) {
                Text(title, style = MaterialTheme.typography.titleSmall)
                if (description != null) Text(description, style = MaterialTheme.typography.bodySmall, color = colors.onSurfaceVariant)
            }
            Switch(value, onCheckedChange = null, thumbContent = if (value) { { Text("✓", fontSize = 14.sp) } } else null)
        }
    }
}

@Composable
internal fun <T> NativePreferenceChoice(title: String, value: T, values: List<T>, label: (T) -> String, onChange: (T) -> Unit) {
    var expanded by remember { mutableStateOf(false) }
    Surface(shape = NativeDesign.control, color = MaterialTheme.colorScheme.surfaceContainerLow,
        border = androidx.compose.foundation.BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant.copy(alpha = .55f))) {
        BoxWithConstraints(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 8.dp)) {
            val stacked = maxWidth < 310.dp
            val menu: @Composable (Modifier) -> Unit = { modifier ->
            Box(modifier) {
                Surface(onClick = { expanded = true }, modifier = Modifier.fillMaxWidth().heightIn(min = 48.dp),
                    shape = NativeDesign.field, color = MaterialTheme.colorScheme.surfaceContainerHigh) {
                    Row(Modifier.padding(horizontal = 12.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
                        Text(label(value), Modifier.weight(1f), fontSize = 13.sp)
                        Icon(nativeMaterialPainter(R.drawable.native_down), null, Modifier.size(20.dp))
                    }
                }
                DropdownMenu(expanded, { expanded = false }, modifier = Modifier.widthIn(min = 160.dp, max = 280.dp),
                    shape = RoundedCornerShape(20.dp), containerColor = MaterialTheme.colorScheme.surfaceContainerHigh) {
                    values.forEach { option ->
                        DropdownMenuItem(text = { Text(label(option), fontWeight = if (option == value) FontWeight.Bold else FontWeight.Normal) },
                            onClick = { expanded = false; onChange(option) },
                            trailingIcon = if (option == value) { { Text("✓", color = MaterialTheme.colorScheme.primary) } } else null)
                    }
                }
            }
            }
            if (stacked) Column(verticalArrangement = Arrangement.spacedBy(6.dp)) {
                Text(title, style = MaterialTheme.typography.titleSmall)
                menu(Modifier.fillMaxWidth())
            } else Row(verticalAlignment = Alignment.CenterVertically, horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                Text(title, Modifier.weight(5f), style = MaterialTheme.typography.titleSmall)
                menu(Modifier.weight(6f))
            }
        }
    }
}
