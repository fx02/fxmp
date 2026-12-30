package hr.pvt.fxmp

import android.opengl.GLES30 as GL
import android.opengl.GLSurfaceView
import android.util.Log
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer
import javax.microedition.khronos.egl.EGLConfig
import javax.microedition.khronos.opengles.GL10
import kotlin.math.abs
import kotlin.math.exp
import kotlin.math.max
import kotlin.math.min

/** In the order "next" goes through them; assets/visual.glsl has a `paint_…` for each. */
enum class Effect {
    Nebula, Tunnel, Kaleidoscope, Aurora, Orbits, Landscape, Liquid, Galaxy;

    val key get() = "viz.effect_${name.lowercase()}"
    fun moved(by: Int) = entries[(ordinal + by).mod(entries.size)]
}

private const val BANDS = 64
private const val WAVE = 512
private const val HISTORY = 256
/** Rows of the history written a second. */
private const val ROWS = 40f
private const val CHANGE_SECONDS = 2.6f

/**
 * Draws the effects with OpenGL ES 3 (apple/macos VisualRenderer.swift): each paints
 * light into a picture of its own, reading its last one for the trails; the picture
 * gets a glow and goes to the screen. Lives on the view's GL thread.
 */
class VisualRenderer(private val source: String, private val failed: (String) -> Unit) : GLSurfaceView.Renderer {
    /** The effect to show; it grows out of the one before. */
    @Volatile
    var effect = Effect.Nebula

    /** The core's `VisualFrame`: bass, mid, treble, beat, level, the bands, the wave. */
    @Volatile
    var sound: () -> ByteArray? = { null }

    /** 0..1: how bright the picture is. */
    @Volatile
    var light = 1f

    private class Picture(val texture: Int, val frame: Int, val width: Int, val height: Int)
    private class Layer(val effect: Effect, var last: Picture, var next: Picture)

    private val programs = HashMap<String, Int>()
    private var bandsTexture = 0
    private var waveTexture = 0
    private var historyTexture = 0
    private var halfFloat = false
    private var width = 0
    private var height = 0
    private var current: Layer? = null
    private var leaving: Layer? = null
    private var change = 1f
    private var mixed: Picture? = null
    private var glow: List<Picture> = emptyList()

    private val floats: FloatBuffer = direct(5 + BANDS + 2 * WAVE)
    private val row: FloatBuffer = direct(BANDS)
    private var before = 0L
    /** Seconds from the last picture to this one. */
    @Volatile
    private var took = 0f

    /** The pictures come later than `rate` asks for. */
    fun late(rate: Int) = took * rate > 1.5f
    private var rowsWritten = 0
    private var beatCount = 0f
    private var broken = false

    // `Uniforms` in visual.glsl.
    private val names = listOf(
        "time", "k", "aspect", "hue", "bass", "mid", "treble", "beat", "level", "flow", "gain", "scroll", "height", "width",
        "beats", "energy",
    )
    private val values = FloatArray(names.size).also { it[names.indexOf("gain")] = 1f }
    private operator fun get(name: String) = values[names.indexOf(name)]
    private operator fun set(name: String, value: Float) { values[names.indexOf(name)] = value }

    private fun direct(count: Int) =
        ByteBuffer.allocateDirect(count * 4).order(ByteOrder.nativeOrder()).asFloatBuffer()

    override fun onSurfaceCreated(gl: GL10?, config: EGLConfig?) {
        // A new context: nothing of the last one is left.
        programs.clear()
        dropPictures()
        width = 0
        before = 0
        rowsWritten = this["scroll"].toInt() - HISTORY
        val extensions = GL.glGetString(GL.GL_EXTENSIONS) ?: ""
        halfFloat = "EXT_color_buffer_half_float" in extensions || "EXT_color_buffer_float" in extensions
        GL.glDisable(GL.GL_DITHER)
        // Without a vertex array of its own nothing may be drawn on some drivers.
        val array = IntArray(1)
        GL.glGenVertexArrays(1, array, 0)
        GL.glBindVertexArray(array[0])
        bandsTexture = data(GL.GL_R16F, GL.GL_RED, BANDS, 1)
        waveTexture = data(GL.GL_RG16F, GL.GL_RG, WAVE, 1)
        historyTexture = data(GL.GL_R16F, GL.GL_RED, BANDS, HISTORY)
        GL.glTexParameteri(GL.GL_TEXTURE_2D, GL.GL_TEXTURE_WRAP_T, GL.GL_REPEAT)
    }

    override fun onSurfaceChanged(gl: GL10?, w: Int, h: Int) {
        width = w
        height = h
        dropPictures()
    }

    override fun onDrawFrame(gl: GL10?) {
        if (broken || width == 0) return
        val now = System.nanoTime()
        val seconds = if (before == 0L) 1 / 60f else min((now - before) / 1e9f, 0.1f)
        before = now
        took = seconds
        try {
            hear(seconds)
            draw(seconds)
        } catch (e: IllegalStateException) {
            broken = true
            Log.w("fxmp", "visualization", e)
            failed(e.message ?: "OpenGL")
        }
    }

    // --- sound ---

    private fun hear(seconds: Float) {
        val bytes = sound()
        if (bytes != null && bytes.size == floats.capacity() * 4) {
            floats.position(0)
            floats.put(ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN).asFloatBuffer())
        }
        val beat = floats.get(3)
        val level = floats.get(4)
        this["time"] += seconds
        this["k"] = min(seconds * 60, 6f)
        this["aspect"] = width.toFloat() / height
        this["width"] = width.toFloat()
        this["height"] = height.toFloat()
        this["hue"] = (this["time"] / 97 + 0.62f) % 1f
        this["bass"] = floats.get(0)
        this["mid"] = floats.get(1)
        this["treble"] = floats.get(2)
        // A new beat rises over a few pictures: a jolt, not a flash.
        this["beat"] += (beat - this["beat"]) * if (beat > this["beat"]) 1 - exp(-seconds / 0.035f) else 1f
        if (beat == 1f) beatCount++
        this["beats"] += (beatCount - this["beats"]) * (1 - exp(-seconds / 0.3f))
        this["level"] = level
        this["energy"] += ((if (level > 0.0003f) 1f else 0f) - this["energy"]) * (1 - exp(-seconds / 0.4f))
        this["flow"] += seconds * (0.35f + 0.95f * floats.get(0))
        var peak = 0.05f
        for (i in 5 + BANDS until floats.capacity()) peak = max(peak, abs(floats.get(i)))
        val gain = min(5f, 0.8f / peak)
        this["gain"] += (gain - this["gain"]) * (1 - exp(-seconds / if (gain < this["gain"]) 0.08f else 1.2f))
        this["scroll"] += seconds * ROWS

        GL.glBindTexture(GL.GL_TEXTURE_2D, bandsTexture)
        floats.position(5)
        GL.glTexSubImage2D(GL.GL_TEXTURE_2D, 0, 0, 0, BANDS, 1, GL.GL_RED, GL.GL_FLOAT, floats)
        GL.glBindTexture(GL.GL_TEXTURE_2D, waveTexture)
        floats.position(5 + BANDS)
        GL.glTexSubImage2D(GL.GL_TEXTURE_2D, 0, 0, 0, WAVE, 1, GL.GL_RG, GL.GL_FLOAT, floats)
        row.position(0)
        for (i in 0 until BANDS) row.put(i, floats.get(5 + i).coerceIn(0f, 1f))
        GL.glBindTexture(GL.GL_TEXTURE_2D, historyTexture)
        val until = this["scroll"].toInt() + 1
        rowsWritten = max(rowsWritten, until - HISTORY)
        while (rowsWritten <= until) {
            GL.glTexSubImage2D(GL.GL_TEXTURE_2D, 0, 0, rowsWritten.mod(HISTORY), BANDS, 1, GL.GL_RED, GL.GL_FLOAT, row)
            rowsWritten++
        }
    }

    // --- pictures ---

    private fun draw(seconds: Float) {
        if (glow.isEmpty()) glow = List(2) { picture(max(1, width / 4), max(1, height / 4)) }
        changeLayers(seconds)
        val current = current ?: return
        val leaving = leaving
        paint(current)
        var shown = current.next
        if (leaving != null) {
            paint(leaving)
            val mixed = mixed ?: picture(width, height).also { mixed = it }
            pass("blend", mixed, "before" to leaving.next, "after" to current.next) { GL.glUniform1f(at(it, "value"), change) }
            shown = mixed
        }
        pass("bright", glow[0], "picture" to shown)
        // Twice, the second time wider: a soft glow from two small blurs.
        for (wide in floatArrayOf(1f, 2.6f)) {
            pass("blur", glow[1], "picture" to glow[0]) { GL.glUniform2f(at(it, "way"), wide, 0f) }
            pass("blur", glow[0], "picture" to glow[1]) { GL.glUniform2f(at(it, "way"), 0f, wide) }
        }
        pass("finish", null, "picture" to shown, "glow" to glow[0]) { GL.glUniform1f(at(it, "value"), light) }
        for (layer in listOfNotNull(current, leaving)) layer.last = layer.next.also { layer.next = layer.last }
    }

    private fun changeLayers(seconds: Float) {
        if (leaving != null) {
            change += seconds / CHANGE_SECONDS
            if (change >= 1) {
                leaving?.let { drop(it.last, it.next) }
                leaving = null
                mixed?.let { drop(it) }
                mixed = null
            }
        }
        val wanted = effect
        // While one change runs the next one waits for its end.
        if (current == null || current?.effect != wanted && leaving == null) {
            leaving = current
            change = if (leaving == null) 1f else 0f
            current = Layer(wanted, picture(width, height), picture(width, height))
        }
    }

    private fun paint(layer: Layer) {
        pass("paint_${layer.effect.name.lowercase()}", layer.next, "last" to layer.last)
        when (layer.effect) {
            Effect.Galaxy -> shapes("star", "dot_light", 4, 14_000, adds = true)
            Effect.Orbits -> shapes("orbit", "line_light", 2 * (WAVE - 40), 3, adds = true)
            Effect.Landscape -> shapes("ground", "paint_ground", 2 * 97, 72, adds = false)
            else -> Unit
        }
    }

    /** One pass over the whole of `into` (the screen without one). */
    private fun pass(name: String, into: Picture?, vararg reading: Pair<String, Picture>, more: (Int) -> Unit = {}) {
        GL.glBindFramebuffer(GL.GL_FRAMEBUFFER, into?.frame ?: 0)
        GL.glViewport(0, 0, into?.width ?: width, into?.height ?: height)
        val program = use("screen", name)
        reading.forEachIndexed { i, (uniform, picture) ->
            GL.glActiveTexture(GL.GL_TEXTURE3 + i)
            GL.glBindTexture(GL.GL_TEXTURE_2D, picture.texture)
            GL.glUniform1i(at(program, uniform), 3 + i)
        }
        GL.glActiveTexture(GL.GL_TEXTURE0)
        more(program)
        GL.glDrawArrays(GL.GL_TRIANGLES, 0, 3)
    }

    /** On top of the picture that was just painted. */
    private fun shapes(vertex: String, fragment: String, corners: Int, count: Int, adds: Boolean) {
        use(vertex, fragment)
        if (adds) {
            GL.glEnable(GL.GL_BLEND)
            GL.glBlendFunc(GL.GL_ONE, GL.GL_ONE)
        }
        GL.glDrawArraysInstanced(GL.GL_TRIANGLE_STRIP, 0, corners, count)
        GL.glDisable(GL.GL_BLEND)
    }

    private fun use(vertex: String, fragment: String): Int {
        val program = programs.getOrPut("$vertex $fragment") { link(vertex, fragment) }
        GL.glUseProgram(program)
        names.forEachIndexed { i, name -> GL.glUniform1f(at(program, "u.$name"), values[i]) }
        listOf("bands" to bandsTexture, "wave" to waveTexture, "history" to historyTexture).forEachIndexed { i, (name, texture) ->
            GL.glActiveTexture(GL.GL_TEXTURE0 + i)
            GL.glBindTexture(GL.GL_TEXTURE_2D, texture)
            GL.glUniform1i(at(program, name), i)
        }
        GL.glActiveTexture(GL.GL_TEXTURE0)
        return program
    }

    private fun at(program: Int, name: String) = GL.glGetUniformLocation(program, name)

    private fun link(vertex: String, fragment: String): Int {
        val sections = source.split("\n//# ")
        fun shader(type: Int, name: String): Int {
            val body = sections.first { it.startsWith("$name\n") }.removePrefix(name)
            val shader = GL.glCreateShader(type)
            GL.glShaderSource(shader, "#version 300 es\n${sections[0]}\n$body")
            GL.glCompileShader(shader)
            val state = IntArray(1)
            GL.glGetShaderiv(shader, GL.GL_COMPILE_STATUS, state, 0)
            check(state[0] != 0) { "$name: ${GL.glGetShaderInfoLog(shader)}" }
            return shader
        }
        val program = GL.glCreateProgram()
        val both = listOf(shader(GL.GL_VERTEX_SHADER, vertex), shader(GL.GL_FRAGMENT_SHADER, fragment))
        both.forEach { GL.glAttachShader(program, it) }
        GL.glLinkProgram(program)
        both.forEach(GL::glDeleteShader)
        val state = IntArray(1)
        GL.glGetProgramiv(program, GL.GL_LINK_STATUS, state, 0)
        check(state[0] != 0) { "$vertex, $fragment: ${GL.glGetProgramInfoLog(program)}" }
        return program
    }

    // --- textures ---

    private fun texture(): Int {
        val id = IntArray(1)
        GL.glGenTextures(1, id, 0)
        GL.glBindTexture(GL.GL_TEXTURE_2D, id[0])
        GL.glTexParameteri(GL.GL_TEXTURE_2D, GL.GL_TEXTURE_MIN_FILTER, GL.GL_LINEAR)
        GL.glTexParameteri(GL.GL_TEXTURE_2D, GL.GL_TEXTURE_MAG_FILTER, GL.GL_LINEAR)
        GL.glTexParameteri(GL.GL_TEXTURE_2D, GL.GL_TEXTURE_WRAP_S, GL.GL_CLAMP_TO_EDGE)
        GL.glTexParameteri(GL.GL_TEXTURE_2D, GL.GL_TEXTURE_WRAP_T, GL.GL_CLAMP_TO_EDGE)
        return id[0]
    }

    private fun data(inside: Int, format: Int, w: Int, h: Int): Int {
        val id = texture()
        GL.glTexImage2D(GL.GL_TEXTURE_2D, 0, inside, w, h, 0, format, GL.GL_FLOAT, direct(w * h * 2))
        return id
    }

    private fun picture(w: Int, h: Int): Picture {
        val id = texture()
        // Without half floats the trails show steps in the dark parts, nothing worse.
        if (halfFloat) GL.glTexImage2D(GL.GL_TEXTURE_2D, 0, GL.GL_RGBA16F, w, h, 0, GL.GL_RGBA, GL.GL_HALF_FLOAT, null)
        else GL.glTexImage2D(GL.GL_TEXTURE_2D, 0, GL.GL_RGBA8, w, h, 0, GL.GL_RGBA, GL.GL_UNSIGNED_BYTE, null)
        val frame = IntArray(1)
        GL.glGenFramebuffers(1, frame, 0)
        GL.glBindFramebuffer(GL.GL_FRAMEBUFFER, frame[0])
        GL.glFramebufferTexture2D(GL.GL_FRAMEBUFFER, GL.GL_COLOR_ATTACHMENT0, GL.GL_TEXTURE_2D, id, 0)
        val state = GL.glCheckFramebufferStatus(GL.GL_FRAMEBUFFER)
        check(state == GL.GL_FRAMEBUFFER_COMPLETE) { "framebuffer 0x${state.toString(16)}" }
        // New memory holds anything.
        GL.glClearColor(0f, 0f, 0f, 1f)
        GL.glClear(GL.GL_COLOR_BUFFER_BIT)
        return Picture(id, frame[0], w, h)
    }

    private fun drop(vararg pictures: Picture) = pictures.forEach {
        GL.glDeleteFramebuffers(1, intArrayOf(it.frame), 0)
        GL.glDeleteTextures(1, intArrayOf(it.texture), 0)
    }

    private fun dropPictures() {
        listOfNotNull(current, leaving).forEach { drop(it.last, it.next) }
        mixed?.let { drop(it) }
        drop(*glow.toTypedArray())
        current = null
        leaving = null
        mixed = null
        glow = emptyList()
        change = 1f
    }
}
