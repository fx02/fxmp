package hr.pvt.fxmp

import androidx.compose.foundation.Canvas
import androidx.compose.foundation.focusable
import androidx.compose.foundation.gestures.awaitEachGesture
import androidx.compose.foundation.gestures.awaitFirstDown
import androidx.compose.foundation.gestures.awaitHorizontalTouchSlopOrCancellation
import androidx.compose.foundation.gestures.horizontalDrag
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.geometry.CornerRadius
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.geometry.RoundRect
import androidx.compose.ui.geometry.Size
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.Path
import androidx.compose.ui.graphics.drawscope.DrawScope
import androidx.compose.ui.graphics.drawscope.Stroke
import androidx.compose.ui.graphics.drawscope.clipPath
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.semantics.ProgressBarRangeInfo
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.disabled
import androidx.compose.ui.semantics.progressBarRangeInfo
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.setProgress
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.unit.dp

/** One style's numbers in dp (ui/style.css "Slider styles", apple/macos SliderLook.swift). */
private class Shape(
    val track: Float,
    val knobWidth: Float = 0f,
    val knobHeight: Float = 0f,
    val ring: Float = 0f,
    val whilePressed: Boolean = false,
    val gap: Float = 0f,
    val inset: Float = knobWidth / 2,
)

private fun shape(style: SliderStyle, volume: Boolean) = when (style) {
    SliderStyle.Classic -> Shape(track = 4f, knobWidth = 18f, knobHeight = 18f)
    SliderStyle.Thin -> Shape(track = 6f, knobWidth = 20f, knobHeight = 20f, ring = 3f)
    SliderStyle.Split -> Shape(track = 14f, knobWidth = 4f, knobHeight = 28f, gap = 6f)
    SliderStyle.Thick, SliderStyle.Pill ->
        if (volume && style == SliderStyle.Pill) Shape(track = 34f)
        else Shape(track = 12f, knobWidth = 22f, knobHeight = 22f, whilePressed = true)
}

/** A slider of 0..1 in the look of Settings → Sliders. `onDone` comes when the finger lets go. */
@Composable
fun StyledSlider(
    value: Float,
    colors: SkinColors,
    label: String,
    modifier: Modifier = Modifier,
    volume: Boolean = false,
    enabled: Boolean = true,
    said: String = "",
    onChange: (Float) -> Unit,
    onDone: (Float) -> Unit = {},
) {
    val shape = shape(Look.sliders, volume)
    val color = if (volume) colors.volume else colors.seek
    var pressed by remember { mutableStateOf(false) }
    var focused by remember { mutableStateOf(false) }
    val now by rememberUpdatedState(value)
    val change by rememberUpdatedState(onChange)
    val done by rememberUpdatedState(onDone)
    fun set(to: Float) {
        val fraction = to.coerceIn(0f, 1f)
        change(fraction)
        done(fraction)
    }
    Canvas(
        modifier.fillMaxWidth().height(48.dp)
            .semantics {
                contentDescription = label
                progressBarRangeInfo = ProgressBarRangeInfo(value, 0f..1f)
                if (said.isNotEmpty()) stateDescription = said
                if (enabled) setProgress { set(it); true } else disabled()
            }
            .onKeyEvent { event ->
                val step = when (event.key) {
                    Key.DirectionLeft -> -0.05f
                    Key.DirectionRight -> 0.05f
                    else -> return@onKeyEvent false
                }
                if (event.type == KeyEventType.KeyDown && enabled) set(now + step)
                enabled
            }
            .onFocusChanged { focused = it.isFocused }
            .focusable(enabled)
            .pointerInput(enabled, shape.inset) {
                if (!enabled) return@pointerInput
                fun at(x: Float): Float {
                    val inset = shape.inset.dp.toPx()
                    return ((x - inset) / (size.width - 2 * inset)).coerceIn(0f, 1f)
                }
                awaitEachGesture {
                    val down = awaitFirstDown()
                    // A finger on its way up or down scrolls the page.
                    val drag = awaitHorizontalTouchSlopOrCancellation(down.id) { input, _ -> input.consume() }
                    if (drag == null) {
                        val up = currentEvent.changes.firstOrNull { it.id == down.id }
                        if (up != null && !up.pressed && !up.isConsumed) {
                            up.consume()
                            change(at(up.position.x))
                            done(at(up.position.x))
                        }
                        return@awaitEachGesture
                    }
                    pressed = true
                    var last = at(drag.position.x)
                    change(last)
                    try {
                        horizontalDrag(drag.id) {
                            it.consume()
                            last = at(it.position.x)
                            change(last)
                        }
                    } finally {
                        pressed = false
                        done(last)
                    }
                }
            },
    ) {
        drawSlider(shape, value.coerceIn(0f, 1f), if (enabled) color else colors.track, colors, pressed || focused)
    }
}

private fun DrawScope.drawSlider(shape: Shape, value: Float, color: Color, colors: SkinColors, pressed: Boolean) {
    val height = shape.track.dp.toPx()
    val top = (size.height - height) / 2
    val inset = shape.inset.dp.toPx()
    val x = inset + value * (size.width - 2 * inset)
    val gap = shape.gap.dp.toPx()
    val whole = Path().apply {
        addRoundRect(RoundRect(0f, top, size.width, top + height, CornerRadius(height / 2)))
    }
    clipPath(whole) {
        val rest = if (gap > 0) x + gap else 0f
        drawRect(colors.track, Offset(rest, top), Size(maxOf(0f, size.width - rest), height))
        if (value > 0) drawRect(color, Offset(0f, top), Size(maxOf(0f, x - gap), height))
    }
    if (shape.knobWidth == 0f || shape.whilePressed && !pressed) return
    val knob = Size(shape.knobWidth.dp.toPx() * if (gap > 0 && pressed) 0.6f else 1f, shape.knobHeight.dp.toPx())
    val middle = Offset(x, size.height / 2)
    if (pressed && gap == 0f) drawCircle(color.copy(alpha = 0.18f), knob.width * 0.95f, middle)
    if (shape.ring > 0) {
        val ring = shape.ring.dp.toPx()
        drawCircle(colors.back, knob.width / 2, middle)
        drawCircle(color, (knob.width - ring) / 2, middle, style = Stroke(ring))
    } else {
        drawRoundRect(
            color, Offset(x - knob.width / 2, middle.y - knob.height / 2), knob, CornerRadius(knob.width / 2),
        )
    }
}
