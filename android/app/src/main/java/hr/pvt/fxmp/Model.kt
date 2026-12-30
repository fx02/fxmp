package hr.pvt.fxmp

import android.content.ActivityNotFoundException
import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.util.Log
import android.widget.Toast
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import hr.pvt.fxmp.core.AddPosition
import hr.pvt.fxmp.core.EventSink
import hr.pvt.fxmp.core.FxmpCore
import hr.pvt.fxmp.core.FxmpException
import hr.pvt.fxmp.core.initLogging
import java.io.File
import java.util.concurrent.Executors
import org.json.JSONArray
import org.json.JSONObject

/** A question before something that cannot be taken back. */
class Question(val title: String, val text: String, val button: String, val action: () -> Unit)

/**
 * The app's state, on the main thread; the core's calls run off it and its events
 * come back to it (apple/macos AppModel.swift).
 */
object Model : EventSink {
    private lateinit var app: Context
    private val main = Handler(Looper.getMainLooper())
    private val workers = Executors.newCachedThreadPool()

    @Volatile
    var core: FxmpCore? = null
        private set

    var l10n by mutableStateOf(L10n("en", JSONObject(), JSONObject()))
        private set
    var ready by mutableStateOf(false)
        private set
    var nowPlaying by mutableStateOf<NowPlaying?>(null)
        private set
    var position by mutableStateOf<Position?>(null)
        private set
    var status by mutableStateOf<Status?>(null)
        private set
    var libraries by mutableStateOf<List<Library>>(emptyList())
        private set
    var settings by mutableStateOf<Settings?>(null)
        private set
    var services by mutableStateOf<List<Service>>(emptyList())
        private set
    var volume by mutableFloatStateOf(1f)
        private set
    var scanning by mutableStateOf(false)
        private set
    /** The scan's progress, or how the last one ended. */
    var scanText by mutableStateOf("")
        private set
    var unreadableCount by mutableIntStateOf(0)
        private set

    // Count up when their lists have to be read again.
    var genresRevision by mutableIntStateOf(0)
        private set
    var playlistRevision by mutableIntStateOf(0)
        private set
    var unreadableRevision by mutableIntStateOf(0)
        private set
    var libraryRevision by mutableIntStateOf(0)
        private set

    var errorText by mutableStateOf<String?>(null)
    var question by mutableStateOf<Question?>(null)
    /** The connection problem's dialog. */
    var problemOpen by mutableStateOf(false)
    /** The problem that already opened the dialog on its own. */
    private var problemShown = ""

    fun t(key: String, vararg params: Pair<String, Any?>): String = l10n.t(key, *params)

    // --- start ---

    fun start(context: Context) {
        app = context
        Look.load(context)
        // The core's own language comes with its settings, a moment later.
        loadTexts(java.util.Locale.getDefault().language)
        workers.execute {
            try {
                Native.init(context)
                val data = context.dataDir
                initLogging(File(data, "logs").path)
                val started = FxmpCore.onAndroid(data.path, Keystore, this)
                main.post {
                    core = started
                    loadAll()
                }
            } catch (e: Exception) {
                Log.e("fxmp", "start", e)
                main.post { errorText = message(e) }
            }
        }
    }

    private fun loadTexts(lang: String) {
        fun read(code: String) = JSONObject(app.assets.open("locales/$code.json").use { it.readBytes().decodeToString() })
        val english = read("en")
        l10n = if (lang == "hr") L10n("hr", read("hr"), english) else L10n("en", english, english)
    }

    private fun loadAll() {
        run({ it.settings() }) { json ->
            val o = JSONObject(json)
            if (o.getString("language") != l10n.lang) loadTexts(o.getString("language"))
            settings = Settings(o)
            volume = settings!!.volume
            run({ it.libraries() }) {
                setLibraries(it)
                ready = true
            }
        }
        run({ it.nowPlaying() }) { setNowPlaying(it) }
        run({ it.connectionStatus() }) { setStatus(it) }
        run({ it.scanStatus() }) {
            val o = JSONObject(it)
            if (o.getBoolean("scanning")) {
                scanning = true
                scanText = Texts.scanProgress(o.child("progress"), l10n)
            }
        }
        run({ it.lookupServices() }) { services = JSONArray(it).items(::Service) }
        countUnreadable.run()
    }

    // --- calls ---

    private fun message(e: Exception): String = when (e) {
        is FxmpException.Failed -> e.text
        is FxmpException.InvalidArgument -> e.text
        is FxmpException.Panic -> e.text
        else -> e.toString()
    }

    /** Runs `work` off the main thread and `done` on it; a failure is shown unless `failed` takes it. */
    fun <T> run(work: (FxmpCore) -> T, failed: (String) -> Unit = { errorText = it }, done: (T) -> Unit = {}) {
        val core = core ?: return
        workers.execute {
            try {
                val value = work(core)
                main.post { done(value) }
            } catch (e: Exception) {
                val text = message(e)
                Log.w("fxmp", text)
                main.post { failed(text) }
            }
        }
    }

    fun toast(text: String) = Toast.makeText(app, text, Toast.LENGTH_LONG).show()

    /** Reads the settings again after a change, also after one that failed. */
    fun change(work: (FxmpCore) -> Unit) =
        run(work, failed = { errorText = it; loadSettings() }) { loadSettings() }

    fun loadSettings() = run({ it.settings() }) { settings = Settings(JSONObject(it)) }

    fun loadLibraries() = run({ it.libraries() }, done = ::setLibraries)

    private fun setLibraries(json: String) {
        libraries = JSONArray(json).items(::Library)
    }

    val hasServer: Boolean
        get() = libraries.any { it.source !is Source.Smb || it.source.primary.host.isNotBlank() }

    /** Nothing plays because the music is still being reached. */
    val connecting: Boolean
        get() = !ready || nowPlaying == null && hasServer && Texts.isConnecting(status)

    fun setLanguage(lang: String) {
        if (lang != l10n.lang) run({ it.setLanguage(lang) }) { loadTexts(lang) }
    }

    fun changeVolume(value: Float) {
        volume = value
        run({ it.setVolume(value) })
    }

    fun ask(title: String, text: String, button: String, action: () -> Unit) {
        question = Question(title, text, button, action)
    }

    // --- playing ---

    fun toggle() = run({ it.togglePause() })
    fun next() = run({ it.next() })
    fun previous() = run({ it.previous() })

    fun seek(ms: Long) = run({ it.seek(ms.toULong()) })

    fun ban() {
        val np = nowPlaying ?: return
        val track = Texts.track(np.artist, np.title, np.year)
        ask(t("menu.ban_title", "track" to track), t("menu.ban_text"), t("menu.ban")) {
            run({ it.banCurrent() }) {
                genresRevision++
                toast(t("player.banned", "track" to track))
            }
        }
    }

    /** `play` replaces the playlist: asks first when tracks added by hand would go. */
    private fun replacing(play: () -> Unit) = run({ it.playlistAsksReplace() }) { asks ->
        if (asks) ask(t("playlist.replace_title"), t("playlist.replace_text"), t("playlist.replace_button"), play)
        else play()
    }

    /** Every genre when `keys` is empty. */
    fun playGenres(keys: Collection<String>) = replacing { run({ it.playGenres(keys.toList()) }) }

    fun addGenres(keys: Collection<String>) = run({ it.playlistAddGenres(keys.toList()) }, done = ::added)

    fun playAlbum(artist: String, album: String) = replacing { run({ it.playAlbum(artist, album) }) }

    fun addAlbum(artist: String, album: String, at: AddPosition) =
        run({ it.playlistAddAlbum(artist, album, at) }, done = ::added)

    fun playTrack(id: Long) = run({ it.playTrack(id) })

    fun addTrack(id: Long, at: AddPosition) = run({ it.playlistAdd(listOf(id), at) }, done = ::added)

    private fun added(count: ULong) = toast(t("playlist.added", "n" to count.toInt()))

    // --- copying and looking up ---

    fun copy(text: String, told: String) {
        try {
            app.getSystemService(ClipboardManager::class.java).setPrimaryClip(ClipData.newPlainText("fxmp", text))
            toast(told)
        } catch (e: RuntimeException) {
            // More than Android takes at once.
            Log.w("fxmp", "clipboard", e)
            toast(t("unreadable.copy_failed"))
        }
    }

    fun copyTrack(artist: String, title: String, year: Int?) {
        val text = Texts.track(artist, title, year)
        copy(text, t("menu.copied", "text" to text))
    }

    val lookupOff: Boolean get() = settings?.lookup == "none"

    val lookupName: String
        get() = (services.firstOrNull { it.id == settings?.lookup } ?: services.firstOrNull())?.name ?: ""

    /** On the default site without `service`; the artist alone without `title`. */
    fun lookUp(service: String?, artist: String, title: String?) =
        run({ it.lookupUrl(service, artist, title) }) { url -> if (url != null) open(url) }

    fun open(url: String) {
        try {
            app.startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(url)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        } catch (_: ActivityNotFoundException) {
            toast(t("err.open_browser", "error" to url))
        }
    }

    // --- library ---

    fun toggleScan() = if (scanning) run({ it.cancelScan() }) else run({ it.startScan() })

    fun libraryCleared() {
        loadLibraries()
        loadSettings()
        genresRevision++
        playlistRevision++
        libraryRevision++
        countUnreadable.run()
    }

    private val countUnreadable = Runnable {
        run({ it.unreadableCount() }, failed = {}) {
            unreadableCount = it.toInt()
            unreadableRevision++
        }
    }

    // --- events (from the core's threads) ---

    override fun event(name: String, json: String) {
        main.post { handle(name, json) }
    }

    override fun alert(text: String) {
        main.post { errorText = text }
    }

    // A phone shows the track in the playback notification and has no login.
    override fun notify(title: String, body: String) = Unit
    override fun setAutostart(enabled: Boolean): String? = null

    private fun handle(name: String, json: String) {
        when (name) {
            "now-playing" -> setNowPlaying(json)
            "position" -> position = optionalObject(json)?.let(::Position)
            "connection-status" -> setStatus(json)
            "scan-progress" -> {
                scanning = true
                scanText = Texts.scanProgress(optionalObject(json), l10n)
            }
            "scan-done" -> {
                scanning = false
                scanText = optionalObject(json)?.let { Texts.scanDone(it, l10n) } ?: ""
                libraryRevision++
                loadLibraries()
            }
            "genres-changed" -> genresRevision++
            "playlist-changed" -> playlistRevision++
            "unreadable-changed" -> {
                // Comes in bursts while a scan or the player fails files.
                main.removeCallbacks(countUnreadable)
                main.postDelayed(countUnreadable, 300)
            }
            "libraries-changed" -> loadLibraries()
            "audio-changed" -> volume = JSONObject(json).getDouble("volume").toFloat()
        }
    }

    private fun setNowPlaying(json: String) {
        val np = optionalObject(json)?.let(::NowPlaying)
        if (np?.id != nowPlaying?.id) {
            playlistRevision++
            if (position?.id != np?.id) position = null
        }
        nowPlaying = np
        PlaybackService.show(app, np)
    }

    private fun setStatus(json: String) {
        status = optionalObject(json)?.let(::Status)
        val key = problems.joinToString("|") { "${it.id}:${it.status}:${it.failed?.host}" }
        if (key == problemShown) return
        problemShown = key
        problemOpen = key.isNotEmpty()
    }

    val problems: List<LibraryStatus>
        get() = status?.libraries.orEmpty().filter { Texts.isProblem(it.status) }

    fun retry() {
        problemShown = ""
        run({ it.retryConnection() })
    }
}
