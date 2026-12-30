package hr.pvt.fxmp

import android.content.Context
import android.content.SharedPreferences
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.material3.lightColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.SolidColor
import androidx.compose.ui.graphics.StrokeCap
import androidx.compose.ui.graphics.StrokeJoin
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.graphics.vector.addPathNodes
import androidx.compose.ui.unit.dp

enum class SliderStyle { Classic, Thin, Thick, Split, Pill }

/** The player's colours (ui/style.css "Player skins"); Classic has the app's own. */
enum class Skin(val colors: SkinColors?) {
    Classic(null),
    Light(
        SkinColors(
            back = 0xfff6f6f4, text = 0xff1d1d1f, muted = 0xff6e6e73, seek = 0xff2f7d6d, volume = 0xffd08419,
            track = 0xffe2e2df, chip = 0xffe3f1ed, chipText = 0xff2f7d6d, button = 0, buttonText = 0xff1d1d1f,
            play = 0xff2f7d6d, playText = 0xffffffff, box = 0, boxText = 0xff1d1d1f, radius = 12,
        ),
    ),
    Night(
        SkinColors(
            back = 0xff121214, text = 0xfff2f2f4, muted = 0xff9a9aa0, seek = 0xffff7a59, volume = 0xff5cb8a4,
            track = 0xff2a2a2e, chip = 0xff1c1c1f, chipText = 0xffff7a59, button = 0xff1c1c1f, buttonText = 0xfff2f2f4,
            play = 0xfff2f2f4, playText = 0xff121214, box = 0, boxText = 0xfff2f2f4, radius = 16, dark = true,
        ),
    ),
    Tonal(
        SkinColors(
            back = 0xfff3f6fb, text = 0xff1a1c1e, muted = 0xff6e6e73, seek = 0xff3b5ba9, volume = 0xffc2410c,
            track = 0xffd6dbe5, chip = 0xbfffffff, chipText = 0xff1a1c1e, button = 0xffdde3ee, buttonText = 0xff1a1c1e,
            play = 0xff3b5ba9, playText = 0xffffffff, box = 0xff3b5ba9, boxText = 0xffffffff, radius = 28,
        ),
    ),
}

class SkinColors(
    back: Long, text: Long, muted: Long, seek: Long, volume: Long, track: Long, chip: Long, chipText: Long,
    button: Long, buttonText: Long, play: Long, playText: Long,
    /** Behind the track's text (Tonal). */
    box: Long, boxText: Long, val radius: Int, val dark: Boolean = false,
) {
    val back = Color(back)
    val text = Color(text)
    val muted = Color(muted)
    val seek = Color(seek)
    val volume = Color(volume)
    val track = Color(track)
    val chip = Color(chip)
    val chipText = Color(chipText)
    val button = Color(button)
    val buttonText = Color(buttonText)
    val play = Color(play)
    val playText = Color(playText)
    val box = Color(box)
    val boxText = Color(boxText)
}

private val classicLight = SkinColors(
    back = 0xffffffff, text = 0xff1d1d1f, muted = 0xff6e6e73, seek = 0xff2f7d6d, volume = 0xffd08419,
    track = 0xffe2e2df, chip = 0xffe3f1ed, chipText = 0xff2f7d6d, button = 0xfff6f6f4, buttonText = 0xff1d1d1f,
    play = 0xff2f7d6d, playText = 0xffffffff, box = 0, boxText = 0xff1d1d1f, radius = 12,
)
private val classicDark = SkinColors(
    back = 0xff242426, text = 0xffececee, muted = 0xff9a9aa0, seek = 0xff5cb8a4, volume = 0xffe3a64e,
    track = 0xff38383b, chip = 0xff23362f, chipText = 0xff5cb8a4, button = 0xff1c1c1e, buttonText = 0xffececee,
    play = 0xff5cb8a4, playText = 0xff10231f, box = 0, boxText = 0xffececee, radius = 12, dark = true,
)

/** This phone's look and the visualization's choices. */
object Look {
    val seconds = listOf(10, 20, 30, 60, 120, 300)
    val rates = listOf(60, 30)
    private lateinit var store: SharedPreferences

    var sliders by mutableStateOf(SliderStyle.Classic)
        private set
    var skin by mutableStateOf(Skin.Classic)
        private set
    var effect by mutableStateOf(Effect.Nebula)
        private set
    var auto by mutableStateOf(true)
        private set
    var every by mutableStateOf(30)
        private set
    var rate by mutableStateOf(60)
        private set

    fun load(context: Context) {
        store = context.getSharedPreferences("look", Context.MODE_PRIVATE)
        sliders = named(SliderStyle.entries, "sliders")
        skin = named(Skin.entries, "skin")
        effect = named(Effect.entries, "effect")
        auto = store.getBoolean("auto", true)
        every = store.getInt("every", 30).takeIf { it in seconds } ?: 30
        rate = store.getInt("rate", 60).takeIf { it in rates } ?: 60
    }

    private fun <T : Enum<T>> named(all: List<T>, key: String): T =
        all.firstOrNull { it.name == store.getString(key, null) } ?: all[0]

    private fun save(work: SharedPreferences.Editor.() -> Unit) = store.edit().apply(work).apply()

    fun choose(style: SliderStyle) { sliders = style; save { putString("sliders", style.name) } }
    fun choose(look: Skin) { skin = look; save { putString("skin", look.name) } }
    fun choose(next: Effect) { effect = next; save { putString("effect", next.name) } }
    fun changeAuto(on: Boolean) { auto = on; save { putBoolean("auto", on) } }
    fun changeEvery(value: Int) { every = value; save { putInt("every", value) } }
    fun changeRate(value: Int) { rate = value; save { putInt("rate", value) } }
}

@Composable
fun playerColors(): SkinColors = Look.skin.colors ?: if (isSystemInDarkTheme()) classicDark else classicLight

private val light = lightColorScheme(
    primary = Color(0xff2f7d6d), onPrimary = Color.White,
    primaryContainer = Color(0xffe3f1ed), onPrimaryContainer = Color(0xff1d4f45),
    secondaryContainer = Color(0xffe3f1ed), onSecondaryContainer = Color(0xff1d4f45),
    background = Color.White, onBackground = Color(0xff1d1d1f),
    surface = Color.White, onSurface = Color(0xff1d1d1f), onSurfaceVariant = Color(0xff6e6e73),
    surfaceVariant = Color(0xffecece9), surfaceContainerLowest = Color.White, surfaceContainerLow = Color(0xfff6f6f4),
    surfaceContainer = Color(0xfff6f6f4), surfaceContainerHigh = Color(0xfff1f1ee),
    surfaceContainerHighest = Color(0xffecece9),
    outline = Color(0xff8a8a8f), outlineVariant = Color(0xffe2e2df), error = Color(0xffc0392b),
)
private val dark = darkColorScheme(
    primary = Color(0xff5cb8a4), onPrimary = Color(0xff10231f),
    primaryContainer = Color(0xff23362f), onPrimaryContainer = Color(0xffbfe6dc),
    secondaryContainer = Color(0xff23362f), onSecondaryContainer = Color(0xffbfe6dc),
    background = Color(0xff1c1c1e), onBackground = Color(0xffececee),
    surface = Color(0xff1c1c1e), onSurface = Color(0xffececee), onSurfaceVariant = Color(0xff9a9aa0),
    surfaceVariant = Color(0xff38383b), surfaceContainerLowest = Color(0xff161618), surfaceContainerLow = Color(0xff242426),
    surfaceContainer = Color(0xff242426), surfaceContainerHigh = Color(0xff2b2b2e),
    surfaceContainerHighest = Color(0xff343437),
    outline = Color(0xff77777d), outlineVariant = Color(0xff38383b), error = Color(0xffe0645a),
)

@Composable
fun FxmpTheme(content: @Composable () -> Unit) =
    MaterialTheme(colorScheme = if (isSystemInDarkTheme()) dark else light, content = content)

/** Line icons (paths from Lucide, ISC licence), as in ui/app.js. */
object Icons {
    private fun icon(path: String, filled: Boolean = false) =
        ImageVector.Builder(defaultWidth = 24.dp, defaultHeight = 24.dp, viewportWidth = 24f, viewportHeight = 24f)
            .addPath(
                addPathNodes(path), fill = if (filled) SolidColor(Color.Black) else null, stroke = SolidColor(Color.Black),
                strokeLineWidth = 2f, strokeLineCap = StrokeCap.Round, strokeLineJoin = StrokeJoin.Round,
            ).build()

    private fun circle(x: Int, y: Int, r: Int) = "M${x - r} ${y}a$r $r 0 1 0 ${2 * r} 0a$r $r 0 1 0 ${-2 * r} 0"

    val previous = icon("M19 20 9 12l10-8zM5 19V5", filled = true)
    val next = icon("m5 4 10 8-10 8zM19 5v14", filled = true)
    val play = icon("M6 3l14 9-14 9z", filled = true)
    val pause = icon("M15 5h2v14h-2zM7 5h2v14H7z", filled = true)
    val ban = icon(circle(12, 12, 10) + "M4.9 4.9l14.2 14.2")
    val menu = icon("M4 6h16M4 12h16M4 18h16")
    val back = icon("m12 19-7-7 7-7M19 12H5")
    val more = icon(circle(12, 5, 1) + circle(12, 12, 1) + circle(12, 19, 1), filled = true)
    val left = icon("m15 18-6-6 6-6")
    val right = icon("m9 18 6-6-6-6")
    val down = icon("m6 9 6 6 6-6")
    val up = icon("m18 15-6-6-6 6")
    val maximize = icon("M8 3H5a2 2 0 0 0-2 2v3M21 8V5a2 2 0 0 0-2-2h-3M3 16v3a2 2 0 0 0 2 2h3M16 21h3a2 2 0 0 0 2-2v-3")
    val locate = icon("M2 12h3M19 12h3M12 2v3M12 19v3" + circle(12, 12, 7) + circle(12, 12, 3))
    val search = icon(circle(11, 11, 8) + "M21 21l-4.3-4.3")
    val close = icon("M18 6 6 18M6 6l12 12")
    val volume = icon("M11 5 6 9H2v6h4l5 4zM15.5 8.5a5 5 0 0 1 0 7M19 5a10 10 0 0 1 0 14")
}
