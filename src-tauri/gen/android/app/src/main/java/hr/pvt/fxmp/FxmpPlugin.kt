package hr.pvt.fxmp

import android.Manifest
import android.app.Activity
import android.content.ActivityNotFoundException
import android.content.Intent
import android.os.Build
import android.os.Handler
import android.os.Environment
import android.os.Looper
import android.provider.DocumentsContract
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import android.view.WindowManager
import androidx.activity.result.ActivityResult
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import app.tauri.PermissionState
import app.tauri.annotation.ActivityCallback
import app.tauri.annotation.Command
import app.tauri.annotation.InvokeArg
import app.tauri.annotation.Permission
import app.tauri.annotation.PermissionCallback
import app.tauri.annotation.TauriPlugin
import app.tauri.plugin.Channel
import app.tauri.plugin.Invoke
import app.tauri.plugin.JSObject
import app.tauri.plugin.Plugin
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

@InvokeArg
class TextArgs {
    lateinit var text: String
}

@InvokeArg
class DataArgs {
    lateinit var data: String
}

@InvokeArg
class ControlsArgs {
    lateinit var channel: Channel
}

@InvokeArg
class ImmersiveArgs {
    var on: Boolean = false
}

@InvokeArg
class PlaybackArgs {
    var title: String? = null
    var artist: String = ""
    var playing: Boolean = false
}

/** The app's Android side, called from Rust (src/mobile). */
@TauriPlugin(
    permissions = [
        Permission(strings = [Manifest.permission.READ_MEDIA_AUDIO], alias = "audio"),
        Permission(strings = [Manifest.permission.READ_EXTERNAL_STORAGE], alias = "storage"),
    ],
)
class FxmpPlugin(private val activity: Activity) : Plugin(activity) {
    companion object {
        private const val KEY_ALIAS = "fxmp-passwords"
        private const val IV_BYTES = 12
        private const val STORAGE_DOCUMENTS = "com.android.externalstorage.documents"
        private const val DOWNLOADS_DOCUMENTS = "com.android.providers.downloads.documents"

        /** Where the notification's buttons go (Rust's playback controls). */
        @Volatile
        var controls: Channel? = null

        fun press(action: String) {
            val message = JSObject()
            message.put("action", action)
            controls?.send(message)
        }
    }

    /** The AES key in the Android Keystore; created on first use, never exported. */
    private fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(KEY_ALIAS, null) as? SecretKey)?.let { return it }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        generator.init(
            KeyGenParameterSpec.Builder(
                KEY_ALIAS,
                KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
            )
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .build(),
        )
        return generator.generateKey()
    }

    @Command
    fun encrypt(invoke: Invoke) {
        try {
            val args = invoke.parseArgs(TextArgs::class.java)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.ENCRYPT_MODE, key())
            val sealed = cipher.iv + cipher.doFinal(args.text.toByteArray(Charsets.UTF_8))
            val result = JSObject()
            result.put("data", Base64.encodeToString(sealed, Base64.NO_WRAP))
            invoke.resolve(result)
        } catch (e: Exception) {
            invoke.reject(e.toString())
        }
    }

    @Command
    fun decrypt(invoke: Invoke) {
        try {
            val args = invoke.parseArgs(DataArgs::class.java)
            val sealed = Base64.decode(args.data, Base64.NO_WRAP)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(
                Cipher.DECRYPT_MODE,
                key(),
                GCMParameterSpec(128, sealed, 0, IV_BYTES),
            )
            val plain = cipher.doFinal(sealed, IV_BYTES, sealed.size - IV_BYTES)
            val result = JSObject()
            result.put("text", String(plain, Charsets.UTF_8))
            invoke.resolve(result)
        } catch (e: Exception) {
            invoke.reject(e.toString())
        }
    }

    /** The permission to read music files; Android 13 has one of its own for them. */
    private val musicPermission =
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) "audio" else "storage"

    /**
     * Asks for the permission to read music, then for a folder; answers its path
     * (none when cancelled). Rejects with "denied" or "unsupported".
     */
    @Command
    fun pickFolder(invoke: Invoke) {
        if (getPermissionState(musicPermission) == PermissionState.GRANTED) openFolderPicker(invoke)
        else requestPermissionForAlias(musicPermission, invoke, "musicPermissionAnswered")
    }

    @PermissionCallback
    private fun musicPermissionAnswered(invoke: Invoke) {
        if (getPermissionState(musicPermission) == PermissionState.GRANTED) openFolderPicker(invoke)
        else invoke.reject("denied")
    }

    /**
     * Asks again for the permission to read music when it is gone (Android takes it
     * from an app that was not used for months); answers whether it is there.
     */
    @Command
    fun musicPermission(invoke: Invoke) {
        if (getPermissionState(musicPermission) == PermissionState.GRANTED) musicPermissionResult(invoke)
        else requestPermissionForAlias(musicPermission, invoke, "musicPermissionResult")
    }

    @PermissionCallback
    private fun musicPermissionResult(invoke: Invoke) {
        val answer = JSObject()
        answer.put("granted", getPermissionState(musicPermission) == PermissionState.GRANTED)
        invoke.resolve(answer)
    }

    private fun openFolderPicker(invoke: Invoke) {
        try {
            // It opens at the Music folder.
            val music = DocumentsContract.buildDocumentUri(STORAGE_DOCUMENTS, "primary:Music")
            val intent = Intent(Intent.ACTION_OPEN_DOCUMENT_TREE)
                .putExtra(DocumentsContract.EXTRA_INITIAL_URI, music)
            startActivityForResult(invoke, intent, "folderPicked")
        } catch (e: ActivityNotFoundException) {
            invoke.reject("unsupported")
        }
    }

    @ActivityCallback
    private fun folderPicked(invoke: Invoke, result: ActivityResult) {
        val uri = result.data?.data
        if (result.resultCode != Activity.RESULT_OK || uri == null) {
            invoke.resolve(JSObject())
            return
        }
        val id = DocumentsContract.getTreeDocumentId(uri)
        val path = when (uri.authority) {
            STORAGE_DOCUMENTS -> storagePath(id)
            DOWNLOADS_DOCUMENTS -> downloadsPath(id)
            else -> null
        }
        if (path == null) {
            invoke.reject("unsupported")
            return
        }
        val answer = JSObject()
        answer.put("path", path)
        invoke.resolve(answer)
    }

    /** "primary:Music" or "1A2B-3C4D:Music" (a memory card) as a path. */
    private fun storagePath(documentId: String): String {
        val volume = documentId.substringBefore(':')
        val folder = documentId.substringAfter(':', "")
        val root = when (volume) {
            "primary" -> Environment.getExternalStorageDirectory().path
            "home" -> Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOCUMENTS).path
            else -> "/storage/$volume"
        }
        return if (folder.isEmpty()) root else "$root/$folder"
    }

    /** The picker's own "Downloads" entry, or a folder in it ("raw:" and its path). */
    private fun downloadsPath(documentId: String): String? = when {
        documentId == "downloads" ->
            Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS).path
        documentId.startsWith("raw:") -> documentId.removePrefix("raw:")
        else -> null
    }

    @Command
    fun setControls(invoke: Invoke) {
        controls = invoke.parseArgs(ControlsArgs::class.java).channel
        invoke.resolve()
    }

    /** The visualization over the whole screen: no system bars, and the screen stays on. */
    @Command
    fun immersive(invoke: Invoke) {
        val on = invoke.parseArgs(ImmersiveArgs::class.java).on
        activity.runOnUiThread {
            val window = activity.window
            val bars = WindowCompat.getInsetsController(window, window.decorView)
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                val attributes = window.attributes
                attributes.layoutInDisplayCutoutMode =
                    if (on) WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_SHORT_EDGES
                    else WindowManager.LayoutParams.LAYOUT_IN_DISPLAY_CUTOUT_MODE_DEFAULT
                window.attributes = attributes
            }
            if (on) {
                bars.systemBarsBehavior =
                    WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
                bars.hide(WindowInsetsCompat.Type.systemBars())
                window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            } else {
                bars.show(WindowInsetsCompat.Type.systemBars())
                window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
            }
            invoke.resolve()
        }
    }

    /** Starts, updates or (no title) stops the playback service. */
    @Command
    fun playback(invoke: Invoke) {
        val args = invoke.parseArgs(PlaybackArgs::class.java)
        val context = activity.applicationContext
        Handler(Looper.getMainLooper()).post {
            val running = PlaybackService.instance
            val title = args.title
            when {
                title == null -> running?.finish()
                running != null -> running.show(title, args.artist, args.playing)
                else -> {
                    val intent = Intent(context, PlaybackService::class.java)
                        .putExtra("title", title)
                        .putExtra("artist", args.artist)
                        .putExtra("playing", args.playing)
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                        context.startForegroundService(intent)
                    } else {
                        context.startService(intent)
                    }
                }
            }
        }
        invoke.resolve()
    }
}
