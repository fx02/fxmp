package hr.pvt.fxmp

import android.Manifest
import android.content.ActivityNotFoundException
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Environment
import android.provider.DocumentsContract
import android.view.WindowManager
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts.CreateDocument
import androidx.activity.result.contract.ActivityResultContracts.OpenDocumentTree
import androidx.activity.result.contract.ActivityResultContracts.RequestPermission
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import java.io.File
import org.json.JSONObject

class MainActivity : ComponentActivity() {
    /** Android 13 has a permission of its own for music. */
    private val musicPermission =
        if (Build.VERSION.SDK_INT >= 33) Manifest.permission.READ_MEDIA_AUDIO
        else Manifest.permission.READ_EXTERNAL_STORAGE

    private var permissionAnswer: (Boolean) -> Unit = {}
    private val askPermission = registerForActivityResult(RequestPermission()) { permissionAnswer(it) }

    private var folderChosen: (String) -> Unit = {}
    private val openFolder = registerForActivityResult(OpenDocumentTree()) { uri ->
        if (uri == null) return@registerForActivityResult
        val path = folderPath(uri)
        if (path == null) Model.errorText = Model.t("err.folder_unsupported") else folderChosen(path)
    }

    private var exportFilter: String? = null
    private val createFile = registerForActivityResult(CreateDocument("audio/x-mpegurl")) { uri ->
        if (uri != null) export(uri, exportFilter)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContent { FxmpTheme { Main(this) } }
    }

    override fun onStop() {
        super.onStop()
        // Android may end the process without a word: what is not saved yet is saved now.
        Model.run({ it.shutdown() }, failed = {})
    }

    /** Asks for the permission to read music when it is not there (Android also takes it back). */
    fun withMusicPermission(answer: (Boolean) -> Unit) {
        if (checkSelfPermission(musicPermission) == PackageManager.PERMISSION_GRANTED) return answer(true)
        permissionAnswer = answer
        askPermission.launch(musicPermission)
    }

    fun chooseFolder(chosen: (String) -> Unit) = withMusicPermission { granted ->
        if (!granted) {
            Model.errorText = Model.t("err.music_permission")
            return@withMusicPermission
        }
        folderChosen = chosen
        try {
            openFolder.launch(DocumentsContract.buildDocumentUri(STORAGE, "primary:Music"))
        } catch (_: ActivityNotFoundException) {
            Model.errorText = Model.t("err.folder_unsupported")
        }
    }

    /** The core reads music by path; the picker answers with a document. */
    private fun folderPath(uri: Uri): String? {
        val id = DocumentsContract.getTreeDocumentId(uri)
        fun shared(folder: String) = Environment.getExternalStoragePublicDirectory(folder).path
        return when (uri.authority) {
            STORAGE -> {
                // "primary:Music", or "1A2B-3C4D:Music" on a memory card.
                val root = when (val volume = id.substringBefore(':')) {
                    "primary" -> Environment.getExternalStorageDirectory().path
                    "home" -> shared(Environment.DIRECTORY_DOCUMENTS)
                    else -> "/storage/$volume"
                }
                val folder = id.substringAfter(':', "")
                if (folder.isEmpty()) root else "$root/$folder"
            }
            "com.android.providers.downloads.documents" -> when {
                id == "downloads" -> shared(Environment.DIRECTORY_DOWNLOADS)
                id.startsWith("raw:") -> id.removePrefix("raw:")
                else -> null
            }
            else -> null
        }
    }

    fun exportPlaylist(name: String, filter: String?) {
        exportFilter = filter
        try {
            createFile.launch(name)
        } catch (_: ActivityNotFoundException) {
            Model.errorText = Model.t("err.folder_unsupported")
        }
    }

    /** The core writes a file of its own; its content goes where the user chose. */
    private fun export(uri: Uri, filter: String?) {
        val file = File(cacheDir, "playlist.m3u8")
        Model.run({ core ->
            try {
                val count = JSONObject(core.playlistExport(file.path, filter)).getInt("count")
                contentResolver.openOutputStream(uri, "wt")!!.use { out -> file.inputStream().use { it.copyTo(out) } }
                count
            } finally {
                file.delete()
            }
        }) { count ->
            val name = uri.lastPathSegment?.substringAfterLast('/')?.substringAfterLast(':') ?: ""
            Model.toast(Model.t("playlist.exported", "n" to count, "path" to name))
        }
    }

    /** The visualization over the whole screen: no system bars, and the screen stays on. */
    fun immersive(on: Boolean) {
        if (on) window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        val bars = WindowCompat.getInsetsController(window, window.decorView)
        val all = WindowInsetsCompat.Type.systemBars()
        bars.systemBarsBehavior =
            WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        if (on) bars.hide(all) else bars.show(all)
    }

    private companion object {
        const val STORAGE = "com.android.externalstorage.documents"
    }
}
