package app.getgrepp.data

import android.content.Context
import android.content.SharedPreferences
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import app.getgrepp.core.KeyValueStore
import app.getgrepp.core.LogBackend
import app.getgrepp.core.LogFile
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File
import java.security.KeyStore
import java.security.MessageDigest
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** SharedPreferences as the sync engine's store. `commit`, not `apply`: a queued lift is on disk before we go on. */
class PrefsStore(private val prefs: SharedPreferences) : KeyValueStore {
    override fun getString(key: String): String? = prefs.getString(key, null)
    override fun putString(key: String, value: String?) {
        prefs.edit().apply { if (value == null) remove(key) else putString(key, value) }.commit()
    }
}

/**
 * Secrets (the GitHub token, Google's refresh token, a sign-in attempt's
 * PKCE verifier) encrypted with an AES-GCM key that lives in the Android
 * Keystore and never leaves it. The ciphertext sits in SharedPreferences,
 * which is excluded from backup (see res/xml).
 */
class SecretStore(context: Context) {
    private val prefs = context.getSharedPreferences("secrets", Context.MODE_PRIVATE)
    private val alias = "grepp-secrets-v1"

    private fun key(): SecretKey {
        val ks = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (ks.getEntry(alias, null) as? KeyStore.SecretKeyEntry)?.let { return it.secretKey }
        val gen = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore")
        gen.init(
            KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256)
                .build(),
        )
        return gen.generateKey()
    }

    fun put(name: String, value: String?) {
        if (value == null) {
            prefs.edit().remove(name).commit()
            return
        }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key())
        val ct = cipher.doFinal(value.toByteArray(Charsets.UTF_8))
        val blob = cipher.iv + ct
        prefs.edit().putString(name, Base64.encodeToString(byteArrayOf(cipher.iv.size.toByte()) + blob, Base64.NO_WRAP)).commit()
    }

    fun get(name: String): String? {
        val stored = prefs.getString(name, null) ?: return null
        return try {
            val all = Base64.decode(stored, Base64.NO_WRAP)
            val ivLen = all[0].toInt()
            val iv = all.copyOfRange(1, 1 + ivLen)
            val ct = all.copyOfRange(1 + ivLen, all.size)
            val cipher = Cipher.getInstance("AES/GCM/NoPadding")
            cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, iv))
            String(cipher.doFinal(ct), Charsets.UTF_8)
        } catch (_: Exception) {
            null
        }
    }
}

/**
 * The log in the app's own storage: for trying Grepp without an account.
 * Not synced anywhere; the version is the content's hash.
 */
class LocalBackend(private val root: File, private val path: String) : LogBackend {
    private val file get() = File(root, path)

    private fun hash(s: String) = MessageDigest.getInstance("SHA-256").digest(s.toByteArray()).joinToString("") { "%02x".format(it) }

    override suspend fun fetch(): LogFile? = withContext(Dispatchers.IO) {
        if (!file.exists()) return@withContext null
        val text = Utf8.decode(file.readBytes()) ?: throw NotTextException(path, "this phone")
        LogFile(text, hash(text))
    }

    override suspend fun put(content: String, version: String?, message: String): String? = withContext(Dispatchers.IO) {
        val current = if (file.exists()) hash(file.readText()) else null
        if (current != version) throw app.getgrepp.core.ConflictException("The file changed since it was read.")
        file.parentFile?.mkdirs()
        val tmp = File(file.path + ".tmp")
        tmp.writeBytes(content.toByteArray(Charsets.UTF_8))
        tmp.renameTo(file)
        hash(content)
    }
}
