package hr.pvt.fxmp

import android.app.Application
import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import android.util.Log
import hr.pvt.fxmp.core.PasswordSeal
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** The core lives as long as the process: music plays on without the window. */
class App : Application() {
    override fun onCreate() {
        super.onCreate()
        Model.start(this)
    }
}

/** crates/apple/src/android.rs: gives the audio library the app's context. */
object Native {
    init {
        System.loadLibrary("fxmp_apple")
    }

    @JvmStatic
    external fun init(context: Context)
}

/** Passwords under an AES key in the Android Keystore; the key is never exported. */
object Keystore : PasswordSeal {
    private const val ALIAS = "fxmp-passwords"
    private const val IV_BYTES = 12

    private fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(ALIAS, null) as? SecretKey)?.let { return it }
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        generator.init(
            KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .build(),
        )
        return generator.generateKey()
    }

    @Synchronized
    override fun seal(text: String): String? = attempt {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key())
        Base64.encodeToString(cipher.iv + cipher.doFinal(text.toByteArray()), Base64.NO_WRAP)
    }

    @Synchronized
    override fun open(sealed: String): String? = attempt {
        val bytes = Base64.decode(sealed, Base64.NO_WRAP)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, bytes, 0, IV_BYTES))
        String(cipher.doFinal(bytes, IV_BYTES, bytes.size - IV_BYTES))
    }

    private fun attempt(work: () -> String): String? = try {
        work()
    } catch (e: Exception) {
        Log.w("fxmp", "keystore", e)
        null
    }
}
