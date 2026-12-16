package com.auralis.siam.nativeapp

import android.annotation.SuppressLint
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.Base64
import androidx.compose.animation.animateColorAsState
import androidx.compose.animation.core.snap
import androidx.compose.animation.core.tween
import androidx.compose.runtime.Composable
import androidx.compose.material3.ColorScheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.ui.graphics.Color
import com.google.android.material.color.utilities.DynamicColor
import com.google.android.material.color.utilities.Hct
import com.google.android.material.color.utilities.MaterialDynamicColors
import com.google.android.material.color.utilities.QuantizerCelebi
import com.google.android.material.color.utilities.SchemeTonalSpot
import com.google.android.material.color.utilities.Score
import kotlin.math.roundToInt

/** Same quantizer, scoring and tonal-spot scheme as Flutter ColorScheme.fromImageProvider. */
@SuppressLint("RestrictedApi") // Material's public color-utility classes, not platform-hidden Android APIs.
internal object NativePalette {
    private val cache = object : LinkedHashMap<String, ColorScheme>(8, .75f, true) {
        override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, ColorScheme>?) = size > 8
    }

    fun artwork(raw: String?): ColorScheme {
        if (raw.isNullOrBlank() || raw.length > 700000) return fallback
        synchronized(cache) { cache[raw]?.let { return it } }
        val result = runCatching {
            val bytes = Base64.decode(raw, Base64.DEFAULT)
            val opts = BitmapFactory.Options().apply { inJustDecodeBounds = true }
            BitmapFactory.decodeByteArray(bytes,0,bytes.size,opts)
            require(opts.outWidth in 1..4096 && opts.outHeight in 1..4096)
            opts.inJustDecodeBounds = false
            opts.inSampleSize = 1
            while (maxOf(opts.outWidth,opts.outHeight) / opts.inSampleSize > 192) opts.inSampleSize *= 2
            val bitmap = requireNotNull(BitmapFactory.decodeByteArray(bytes,0,bytes.size,opts))
            val factor = 96f / maxOf(bitmap.width,bitmap.height)
            val scaled = Bitmap.createScaledBitmap(bitmap,(bitmap.width*factor).roundToInt().coerceAtLeast(1),
                (bitmap.height*factor).roundToInt().coerceAtLeast(1),true)
            try {
                val pixels = IntArray(scaled.width*scaled.height)
                scaled.getPixels(pixels,0,scaled.width,0,0,scaled.width,scaled.height)
                val opaque = pixels.filter { (it ushr 24) == 255 }.toIntArray()
                if (opaque.isEmpty()) fallback else {
                    val counts = QuantizerCelebi.quantize(opaque,128)
                    val seed = Score.score(counts,1,0xff4285f4.toInt(),true).first()
                    scheme(seed,false)
                }
            } finally {
                if (scaled !== bitmap) scaled.recycle()
                bitmap.recycle()
            }
        }.getOrDefault(fallback)
        synchronized(cache) { cache[raw] = result }
        return result
    }

    val fallback by lazy { scheme(0xffc7b5ff.toInt(),true) }

    private fun scheme(seed: Int, fallback: Boolean): ColorScheme {
        val scheme = SchemeTonalSpot(Hct.fromInt(seed),true,0.0)
        val roles = MaterialDynamicColors()
        fun color(role: DynamicColor) = Color(role.getArgb(scheme))
        val surface = if (fallback) Color(0xFF19171E) else color(roles.surface())
        return darkColorScheme(
            primary = if (fallback) Color(0xFFC7B5FF) else color(roles.primary()),
            onPrimary = color(roles.onPrimary()), primaryContainer = color(roles.primaryContainer()),
            onPrimaryContainer = color(roles.onPrimaryContainer()), inversePrimary = color(roles.inversePrimary()),
            secondary = color(roles.secondary()), onSecondary = color(roles.onSecondary()),
            secondaryContainer = color(roles.secondaryContainer()), onSecondaryContainer = color(roles.onSecondaryContainer()),
            tertiary = color(roles.tertiary()), onTertiary = color(roles.onTertiary()),
            tertiaryContainer = color(roles.tertiaryContainer()), onTertiaryContainer = color(roles.onTertiaryContainer()),
            background = surface, onBackground = color(roles.onSurface()),
            surface = surface, onSurface = color(roles.onSurface()),
            surfaceVariant = color(roles.surfaceVariant()), onSurfaceVariant = color(roles.onSurfaceVariant()),
            surfaceTint = color(roles.primary()), inverseSurface = color(roles.inverseSurface()),
            inverseOnSurface = color(roles.inverseOnSurface()), error = color(roles.error()),
            onError = color(roles.onError()), errorContainer = color(roles.errorContainer()),
            onErrorContainer = color(roles.onErrorContainer()), outline = color(roles.outline()),
            outlineVariant = color(roles.outlineVariant()), scrim = color(roles.scrim()),
            surfaceBright = color(roles.surfaceBright()), surfaceDim = color(roles.surfaceDim()),
            surfaceContainer = color(roles.surfaceContainer()), surfaceContainerLow = color(roles.surfaceContainerLow()),
            surfaceContainerHigh = color(roles.surfaceContainerHigh()), surfaceContainerHighest = color(roles.surfaceContainerHighest()),
            surfaceContainerLowest = color(roles.surfaceContainerLowest())
        )
    }
}

@Composable
internal fun animatedNativePalette(target: ColorScheme, reducedMotion: Boolean): ColorScheme {
    val spec = if (reducedMotion) snap<Color>() else tween<Color>(350)
    return target.copy(
        primary = animateColorAsState(target.primary, spec, label = "primary").value,
        onPrimary = animateColorAsState(target.onPrimary, spec, label = "onPrimary").value,
        primaryContainer = animateColorAsState(target.primaryContainer, spec, label = "primaryContainer").value,
        onPrimaryContainer = animateColorAsState(target.onPrimaryContainer, spec, label = "onPrimaryContainer").value,
        inversePrimary = animateColorAsState(target.inversePrimary, spec, label = "inversePrimary").value,
        secondary = animateColorAsState(target.secondary, spec, label = "secondary").value,
        onSecondary = animateColorAsState(target.onSecondary, spec, label = "onSecondary").value,
        secondaryContainer = animateColorAsState(target.secondaryContainer, spec, label = "secondaryContainer").value,
        onSecondaryContainer = animateColorAsState(target.onSecondaryContainer, spec, label = "onSecondaryContainer").value,
        tertiary = animateColorAsState(target.tertiary, spec, label = "tertiary").value,
        onTertiary = animateColorAsState(target.onTertiary, spec, label = "onTertiary").value,
        tertiaryContainer = animateColorAsState(target.tertiaryContainer, spec, label = "tertiaryContainer").value,
        onTertiaryContainer = animateColorAsState(target.onTertiaryContainer, spec, label = "onTertiaryContainer").value,
        background = animateColorAsState(target.background, spec, label = "background").value,
        onBackground = animateColorAsState(target.onBackground, spec, label = "onBackground").value,
        surface = animateColorAsState(target.surface, spec, label = "surface").value,
        onSurface = animateColorAsState(target.onSurface, spec, label = "onSurface").value,
        surfaceVariant = animateColorAsState(target.surfaceVariant, spec, label = "surfaceVariant").value,
        onSurfaceVariant = animateColorAsState(target.onSurfaceVariant, spec, label = "onSurfaceVariant").value,
        surfaceTint = animateColorAsState(target.surfaceTint, spec, label = "surfaceTint").value,
        inverseSurface = animateColorAsState(target.inverseSurface, spec, label = "inverseSurface").value,
        inverseOnSurface = animateColorAsState(target.inverseOnSurface, spec, label = "inverseOnSurface").value,
        error = animateColorAsState(target.error, spec, label = "error").value,
        onError = animateColorAsState(target.onError, spec, label = "onError").value,
        errorContainer = animateColorAsState(target.errorContainer, spec, label = "errorContainer").value,
        onErrorContainer = animateColorAsState(target.onErrorContainer, spec, label = "onErrorContainer").value,
        outline = animateColorAsState(target.outline, spec, label = "outline").value,
        outlineVariant = animateColorAsState(target.outlineVariant, spec, label = "outlineVariant").value,
        scrim = animateColorAsState(target.scrim, spec, label = "scrim").value,
        surfaceBright = animateColorAsState(target.surfaceBright, spec, label = "surfaceBright").value,
        surfaceDim = animateColorAsState(target.surfaceDim, spec, label = "surfaceDim").value,
        surfaceContainer = animateColorAsState(target.surfaceContainer, spec, label = "surfaceContainer").value,
        surfaceContainerLow = animateColorAsState(target.surfaceContainerLow, spec, label = "surfaceContainerLow").value,
        surfaceContainerHigh = animateColorAsState(target.surfaceContainerHigh, spec, label = "surfaceContainerHigh").value,
        surfaceContainerHighest = animateColorAsState(target.surfaceContainerHighest, spec, label = "surfaceContainerHighest").value,
        surfaceContainerLowest = animateColorAsState(target.surfaceContainerLowest, spec, label = "surfaceContainerLowest").value
    )
}
