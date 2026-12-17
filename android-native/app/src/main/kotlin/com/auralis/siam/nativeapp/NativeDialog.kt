package com.auralis.siam.nativeapp

import androidx.compose.animation.core.Animatable
import androidx.compose.animation.core.CubicBezierEasing
import androidx.compose.animation.core.tween
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Brush
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.compositeOver
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.platform.LocalView
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.compose.ui.window.DialogWindowProvider

internal val LocalNativeReducedMotion = compositionLocalOf { false }

/** Native port of AuralisDialog: bounded center surface, pinned header and footer. */
@OptIn(ExperimentalLayoutApi::class)
@Composable
internal fun NativeDialog(
    onDismissRequest: () -> Unit,
    confirmButton: @Composable () -> Unit,
    title: @Composable () -> Unit,
    text: @Composable () -> Unit,
    dismissButton: (@Composable () -> Unit)? = null,
    width: Dp = 440.dp,
    heightLimit: Dp = 680.dp,
    scrollable: Boolean = true,
    destructive: Boolean = false,
) {
    val colors = MaterialTheme.colorScheme
    val reduced = LocalNativeReducedMotion.current
    val accent = if (destructive) colors.error else colors.primary
    Dialog(onDismissRequest, properties = DialogProperties(usePlatformDefaultWidth = false)) {
        val view = LocalView.current
        SideEffect { (view.parent as? DialogWindowProvider)?.window?.setDimAmount(.68f) }
        BoxWithConstraints(Modifier.fillMaxWidth().wrapContentHeight(), contentAlignment = Alignment.Center) {
            val compact = maxHeight < 420.dp
            val horizontalInset = if (compact) 12.dp else 20.dp
            val verticalInset = if (compact) 8.dp else 20.dp
            val gutter = if (minOf(width, (maxWidth - horizontalInset * 2).coerceAtLeast(0.dp)) < 360.dp) 14.dp else 22.dp
            val allowedHeight = (maxHeight - verticalInset * 2).coerceAtLeast(0.dp).coerceAtMost(heightLimit)
            val progress = remember { Animatable(if (reduced) 1f else 0f) }
            LaunchedEffect(reduced) {
                progress.animateTo(1f, tween(if (reduced) 0 else 200, easing = CubicBezierEasing(.165f,.84f,.44f,1f)))
            }
            Surface(
                modifier = Modifier.padding(horizontal = horizontalInset, vertical = verticalInset)
                    .widthIn(max = width).fillMaxWidth().heightIn(max = allowedHeight)
                    .graphicsLayer {
                        alpha = progress.value
                        scaleX = .97f + .03f * progress.value
                        scaleY = scaleX
                        translationY = -size.height * .055f * (1f - progress.value)
                    },
                shape = RoundedCornerShape(28.dp),
                color = colors.surfaceContainerHigh,
                shadowElevation = 16.dp,
                border = BorderStroke(1.dp, accent.copy(alpha = .15f).compositeOver(colors.outlineVariant)),
            ) {
                Column {
                    Box(Modifier.fillMaxWidth().background(Brush.verticalGradient(listOf(accent.copy(alpha = .115f), Color.Transparent)))
                        .padding(start = gutter, end = gutter, top = if (compact) 11.dp else 18.dp, bottom = if (compact) 9.dp else 14.dp)) {
                        ProvideTextStyle((if (compact) MaterialTheme.typography.titleMedium else MaterialTheme.typography.titleLarge)
                            .copy(fontWeight = FontWeight.Bold, letterSpacing = (-.35).sp)) { title() }
                    }
                    Column(Modifier.weight(1f, fill = false).fillMaxWidth()
                        .then(if (scrollable) Modifier.verticalScroll(rememberScrollState()) else Modifier)
                        .padding(start = gutter, end = gutter, bottom = if (compact) 8.dp else 14.dp)) {
                        ProvideTextStyle(MaterialTheme.typography.bodyMedium.copy(lineHeight = 19.6.sp)) { text() }
                    }
                    HorizontalDivider(color = colors.outlineVariant.copy(alpha = .8f))
                    FlowRow(Modifier.fillMaxWidth().background(accent.copy(alpha = .035f).compositeOver(colors.surfaceContainerLow))
                        .padding(start = gutter, end = gutter, top = if (compact) 4.dp else 8.dp, bottom = if (compact) 4.dp else 9.dp),
                        horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.End), verticalArrangement = Arrangement.spacedBy(4.dp)) {
                        dismissButton?.invoke()
                        confirmButton()
                    }
                }
            }
        }
    }
}
