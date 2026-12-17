package com.auralis.siam.nativeapp

import kotlin.math.exp
import kotlin.math.PI
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectVerticalDragGestures
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.MaterialTheme
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Rect
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.input.pointer.util.VelocityTracker
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.unit.IntOffset
import androidx.compose.ui.unit.dp
import kotlin.math.abs
import kotlin.math.roundToInt

/** Expanded music surface follows the dock's measured bounds. The origin is
 * kept composed so collapsing restores its scroll position. */
@Composable
internal fun NativePlayerMorph(expanded:Boolean, reduced:Boolean, dock:Rect?, host:Rect?, opening:Float?, openingVelocity:Float,
    close:()->Unit, preview:@Composable ()->Unit, content:@Composable (Modifier)->Unit) {
    var drag by remember { mutableFloatStateOf(0f) }
    var dragging by remember { mutableStateOf(false) }
    val closeCurrent by rememberUpdatedState(close)
    val target=if(expanded) 1f-drag else opening ?: 0f
    var progress by remember { mutableFloatStateOf(0f) }
    var velocity by remember { mutableFloatStateOf(0f) }
    var releaseVelocity by remember { mutableFloatStateOf(0f) }
    var wasDragging by remember { mutableStateOf(false) }
    var wasOpening by remember { mutableStateOf(false) }
    LaunchedEffect(expanded) { if(!expanded) { dragging=false;drag=0f } }
    BoxWithConstraints(Modifier.fillMaxSize()) {
        val density=LocalDensity.current
        val fullWidth=maxWidth
        val fullHeight=maxHeight
        val w=with(density){fullWidth.toPx()}
        val h=with(density){fullHeight.toPx()}
        val mini=if(dock!=null && host!=null) Rect(dock.left-host.left,dock.top-host.top,dock.right-host.left,dock.bottom-host.top)
            else Rect((w-minOf(w,with(density){820.dp.toPx()}))/2,h-with(density){112.dp.toPx()},
                (w+minOf(w,with(density){820.dp.toPx()}))/2,h-with(density){24.dp.toPx()})
        val travelDp=with(density){mini.top.toDp().value}.coerceAtLeast(1f)
        LaunchedEffect(target, expanded, reduced, dragging, opening, travelDp) {
            if(reduced || dragging || opening!=null) {
                progress=target
                velocity=0f
                wasDragging=dragging
                wasOpening=opening!=null
            } else {
                val v=when { wasDragging -> releaseVelocity; wasOpening -> openingVelocity; else -> velocity }.coerceIn(-6f,6f)
                wasDragging=false;wasOpening=false
                val x0=(progress-target).toDouble()
                val omega=2*PI/.44
                val c=v+omega*x0
                val start=withFrameNanos { it }
                while(true) {
                    val t=(withFrameNanos { it }-start)/1e9
                    val e=exp(-omega*t)
                    val x=(x0+c*t)*e
                    val speed=(c-omega*(x0+c*t))*e
                    if(abs(x)<1/travelDp && abs(speed)<10/travelDp) {
                        progress=target;velocity=0f;break
                    }
                    progress=(target+x).toFloat();velocity=speed.toFloat()
                }
            }
        }
        if(progress<=0f && !expanded && opening==null) return@BoxWithConstraints
        val p=progress.coerceIn(0f,1f)
        val left=mini.left*(1-p)
        val top=mini.top*(1-p)
        val width=mini.width+(w-mini.width)*p
        val height=mini.height+(h-mini.height)*p
        val travel=mini.top.coerceAtLeast(1f)
        val bodyAlpha=((p-.28f)/.62f).coerceIn(0f,1f)
        val dockAlpha=1f-((p-.12f)/.36f).coerceIn(0f,1f)
        val gesture=if(reduced || !expanded) Modifier else Modifier.pointerInput(travel) {
            var tracker=VelocityTracker()
            detectVerticalDragGestures(onDragStart={tracker=VelocityTracker();dragging=true;drag=1f-progress.coerceIn(0f,1f)},
                onDragCancel={releaseVelocity=0f;dragging=false;drag=0f},
                onDragEnd={
                    val velocity=tracker.calculateVelocity().y
                    val closing=if(abs(velocity)>500.dp.toPx()) velocity>0 else drag>.18f
                    releaseVelocity=-velocity/travel
                    dragging=false
                    if(closing)closeCurrent() else drag=0f
                }) { change,delta ->
                    change.consume();tracker.addPosition(change.uptimeMillis,change.position)
                    drag=(drag+delta/travel).coerceIn(0f,1f)
                }
        }
        Box(Modifier.offset { IntOffset(left.roundToInt(),top.roundToInt()) }
            .size(with(density){width.toDp()},with(density){height.toDp()})
            .clip(RoundedCornerShape(28.dp*(1-p)))
            .background(MaterialTheme.colorScheme.primaryContainer)) {
            Box(Modifier.wrapContentSize(Alignment.TopCenter,unbounded=true).requiredSize(fullWidth,fullHeight)
                .graphicsLayer { alpha=bodyAlpha }) { content(gesture) }
            if(dockAlpha>0f) {
                Box(Modifier.wrapContentSize(Alignment.TopCenter,unbounded=true)
                    .requiredWidth(with(density){mini.width.toDp()+24.dp})
                    .offset(y=(-6).dp).graphicsLayer { alpha=dockAlpha }) { preview() }
            }
        }
    }
}
