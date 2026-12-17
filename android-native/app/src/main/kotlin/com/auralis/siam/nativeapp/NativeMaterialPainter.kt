package com.auralis.siam.nativeapp

import android.graphics.Paint
import android.graphics.Typeface
import androidx.compose.runtime.Composable
import androidx.compose.runtime.remember
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.ColorFilter
import androidx.compose.ui.graphics.asAndroidColorFilter
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.nativeCanvas
import androidx.compose.ui.graphics.painter.Painter
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.res.painterResource
import org.json.JSONObject

private data class FlutterMaterialFont(val typeface: Typeface, val mapping: JSONObject)
private object FlutterMaterialAssets {
    private var attempted=false
    private var font:FlutterMaterialFont?=null
    @Synchronized fun load(asset:android.content.res.AssetManager):FlutterMaterialFont? {
        if (!attempted) {
            attempted=true
            font=runCatching {
                FlutterMaterialFont(Typeface.createFromAsset(asset,"material-icons/MaterialIcons-Regular.otf"),
                    JSONObject(asset.open("material-icons/glyphs.json").bufferedReader().use { it.readText() }))
            }.getOrNull()
        }
        return font
    }
}

@Composable
internal fun nativeMaterialPainter(resource: Int): Painter {
    val context=LocalContext.current
    val font=remember(context) { FlutterMaterialAssets.load(context.assets) }
    val key=remember(resource,context) { context.resources.getResourceEntryName(resource) }
    val code=font?.mapping?.optInt(key,-1) ?: -1
    if(font == null || code < 0) return painterResource(resource)
    return remember(font,code) { MaterialFontPainter(font.typeface,String(Character.toChars(code))) }
}

@Composable
internal fun nativeMaterialPainter(name: String, fallback: Int): Painter {
    val context = LocalContext.current
    val font = remember(context) { FlutterMaterialAssets.load(context.assets) }
    val code = font?.mapping?.optInt(name, -1) ?: -1
    if (font == null || code < 0) return nativeMaterialPainter(fallback)
    return remember(font, code) { MaterialFontPainter(font.typeface, String(Character.toChars(code))) }
}

private class MaterialFontPainter(typeface: Typeface, private val glyph: String): Painter() {
    private val paint=Paint(Paint.ANTI_ALIAS_FLAG).apply { this.typeface=typeface; color=android.graphics.Color.BLACK }
    override val intrinsicSize=Size.Unspecified
    override fun applyAlpha(alpha: Float): Boolean {
        paint.alpha=(alpha*255).toInt().coerceIn(0,255); return true
    }
    override fun applyColorFilter(colorFilter: ColorFilter?): Boolean {
        paint.colorFilter=colorFilter?.asAndroidColorFilter();return true
    }
    override fun DrawScope.onDraw() {
        paint.textSize=minOf(size.width,size.height)
        val metrics=paint.fontMetrics
        val x=(size.width-paint.measureText(glyph))/2
        val y=(size.height-metrics.ascent-metrics.descent)/2
        drawContext.canvas.nativeCanvas.drawText(glyph,x,y,paint)
    }
}
