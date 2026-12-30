package hr.pvt.fxmp

import android.annotation.SuppressLint
import android.app.ActivityManager
import android.content.Context
import android.opengl.GLSurfaceView
import android.view.Choreographer
import android.view.SurfaceHolder
import androidx.activity.compose.BackHandler
import androidx.compose.animation.AnimatedVisibility
import androidx.compose.animation.fadeIn
import androidx.compose.animation.fadeOut
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.foundation.selection.toggleable
import androidx.compose.material3.Checkbox
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import kotlin.math.sqrt
import kotlinx.coroutines.delay

/** The most pixels drawn; the screen scales the soft picture up. */
private const val MOST_PIXELS = 800_000f
/** Steps down while the graphics chip does not keep up. */
private val steps = floatArrayOf(1f, 0.8f, 0.62f, 0.48f)
private const val PAUSED_LIGHT = 0.3f

/** Asks for pictures at the chosen rate while there is something to see. */
@SuppressLint("ViewConstructor")
private class VisualView(context: Context, val renderer: VisualRenderer) : GLSurfaceView(context), Choreographer.FrameCallback {
    var playing = false
    private var light = PAUSED_LIGHT
    private var last = 0L
    private var step = 0
    private var slow = 0
    private var fullWidth = 0
    private var fullHeight = 0

    init {
        setEGLContextClientVersion(3)
        setEGLConfigChooser(8, 8, 8, 0, 0, 0)
        setRenderer(renderer)
        renderMode = RENDERMODE_WHEN_DIRTY
    }

    override fun onSizeChanged(w: Int, h: Int, oldw: Int, oldh: Int) {
        super.onSizeChanged(w, h, oldw, oldh)
        fullWidth = w
        fullHeight = h
        resize()
    }

    private fun resize() {
        if (fullWidth == 0 || fullHeight == 0) return
        val scale = minOf(1f, sqrt(MOST_PIXELS / (fullWidth.toFloat() * fullHeight))) * steps[step]
        holder.setFixedSize((fullWidth * scale).toInt().coerceAtLeast(1), (fullHeight * scale).toInt().coerceAtLeast(1))
    }

    override fun surfaceCreated(holder: SurfaceHolder) {
        super.surfaceCreated(holder)
        last = 0
        Choreographer.getInstance().removeFrameCallback(this)
        Choreographer.getInstance().postFrameCallback(this)
    }

    override fun surfaceDestroyed(holder: SurfaceHolder) {
        Choreographer.getInstance().removeFrameCallback(this)
        super.surfaceDestroyed(holder)
    }

    override fun doFrame(now: Long) {
        Choreographer.getInstance().postFrameCallback(this)
        val seconds = if (last == 0L) 0f else (now - last) / 1e9f
        val rate = Look.rate
        // A little early counts: the screen's pictures do not come at exact times.
        if (last != 0L && seconds < 1f / rate - 0.004f) return
        val goal = if (playing) 1f else PAUSED_LIGHT
        if (!playing && light == goal && last != 0L) return
        last = now
        light = if (light < goal) minOf(goal, light + seconds * 1.25f) else maxOf(goal, light - seconds * 0.6f)
        renderer.light = light
        if (renderer.late(rate)) slow++ else slow = maxOf(0, slow - 1)
        if (slow > rate * 3 / 2 && step < steps.size - 1) {
            step++
            slow = 0
            resize()
        }
        requestRender()
    }
}

@Composable
fun VisualScreen(activity: MainActivity, full: Boolean, setFull: (Boolean) -> Unit) {
    val context = LocalContext.current
    var error by remember { mutableStateOf<String?>(null) }
    var bar by remember { mutableStateOf(true) }
    var song by remember { mutableStateOf(false) }
    val np = Model.nowPlaying
    val able = remember {
        context.getSystemService(ActivityManager::class.java).deviceConfigurationInfo.reqGlEsVersion >= 0x30000
    }
    BackHandler(full) { setFull(false) }
    DisposableEffect(full) {
        activity.immersive(full)
        onDispose { if (full) activity.immersive(false) }
    }
    // Everything over the picture goes away by itself.
    LaunchedEffect(full, bar) {
        if (full && bar) {
            delay(4000)
            bar = false
        }
    }
    LaunchedEffect(np?.id) {
        song = np != null
        delay(5000)
        song = false
    }
    LaunchedEffect(Look.auto, Look.every, Look.effect, np?.paused) {
        if (Look.auto && np?.paused == false) {
            delay(Look.every * 1000L)
            Look.choose(Look.effect.moved(1))
        }
    }
    Column(Modifier.fillMaxSize().background(Color.Black)) {
        Box(
            Modifier.weight(1f).fillMaxWidth()
                .semantics {
                    contentDescription = Model.t("tabs.visual")
                    onClick(Model.t(if (full) "viz.leave_fullscreen" else "viz.fullscreen")) { setFull(!full); true }
                }
                .pointerInput(full) { detectTapGestures(onDoubleTap = { setFull(!full) }, onTap = { bar = !bar }) },
        ) {
            if (able && error == null) Picture { error = it }
            val message = when {
                !able -> Model.t("viz.no_webgl").replace("WebGL 2", "OpenGL ES 3")
                error != null -> Model.t("viz.failed", "error" to error)
                np == null -> Model.t("viz.nothing")
                else -> null
            }
            if (message != null) Text(
                message, Modifier.align(Alignment.Center).padding(24.dp), Color.White, textAlign = TextAlign.Center,
            )
            androidx.compose.animation.AnimatedVisibility(song && np != null, Modifier.align(Alignment.TopCenter), fadeIn(), fadeOut()) {
                if (np != null) Text(
                    Texts.track(np.artist, np.title, np.year), Modifier.padding(24.dp).then(if (full) Modifier.safeDrawingPadding() else Modifier),
                    Color.White, style = MaterialTheme.typography.titleLarge, textAlign = TextAlign.Center,
                )
            }
            if (full) androidx.compose.animation.AnimatedVisibility(bar, Modifier.align(Alignment.BottomCenter), fadeIn(), fadeOut()) {
                Controls(true, setFull)
            }
        }
        if (!full) Controls(false, setFull)
    }
}

@Composable
private fun Picture(failed: (String) -> Unit) {
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val context = LocalContext.current
    val view = remember {
        val source = context.assets.open("visual.glsl").use { it.readBytes().decodeToString() }
        lateinit var view: VisualView
        val renderer = VisualRenderer(source) { text -> view.post { failed(text) } }
        renderer.sound = { Model.core?.visualFrame() }
        view = VisualView(context, renderer)
        view
    }
    DisposableEffect(lifecycle) {
        val observer = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_RESUME) view.onResume()
            if (event == Lifecycle.Event.ON_PAUSE) {
                view.onPause()
                Model.run({ it.visualStop() }, failed = {})
            }
        }
        lifecycle.addObserver(observer)
        onDispose {
            lifecycle.removeObserver(observer)
            view.onPause()
            Model.run({ it.visualStop() }, failed = {})
        }
    }
    view.playing = Model.nowPlaying?.paused == false
    view.renderer.effect = Look.effect
    AndroidView({ view }, Modifier.fillMaxSize())
}

@Composable
private fun Controls(full: Boolean, setFull: (Boolean) -> Unit) = Column(
    Modifier.fillMaxWidth().background(MaterialTheme.colorScheme.surfaceContainer.copy(alpha = if (full) 0.9f else 1f)).padding(4.dp),
) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        IconAction(Icons.left, Model.t("viz.previous_effect"), MaterialTheme.colorScheme.onSurface) { Look.choose(Look.effect.moved(-1)) }
        // Before the name: its width changes, and the arrows must stay under the finger.
        IconAction(Icons.right, Model.t("viz.next_effect"), MaterialTheme.colorScheme.onSurface) { Look.choose(Look.effect.moved(1)) }
        Choices(Model.t(Look.effect.key)) { close ->
            for (effect in Effect.entries) Item(Model.t(effect.key)) { close(); Look.choose(effect) }
        }
        Box(Modifier.weight(1f))
        IconAction(
            Icons.maximize, Model.t(if (full) "viz.leave_fullscreen" else "viz.fullscreen").substringBefore(" ("),
            MaterialTheme.colorScheme.onSurface,
        ) { setFull(!full) }
    }
    Buttons {
        Row(
            Modifier.toggleable(Look.auto, onValueChange = { Look.changeAuto(it) }), verticalAlignment = Alignment.CenterVertically,
        ) {
            Checkbox(Look.auto, null, Modifier.padding(end = 8.dp))
            Text(Model.t("viz.auto"), color = MaterialTheme.colorScheme.onSurface)
        }
        Choices(Model.t("viz.seconds", "n" to Look.every)) { close ->
            for (each in Look.seconds) Item(Model.t("viz.seconds", "n" to each)) { close(); Look.changeEvery(each) }
        }
        Choices(Model.t("viz.rate", "n" to Look.rate)) { close ->
            for (each in Look.rates) Item(Model.t("viz.rate", "n" to each)) { close(); Look.changeRate(each) }
        }
    }
}
