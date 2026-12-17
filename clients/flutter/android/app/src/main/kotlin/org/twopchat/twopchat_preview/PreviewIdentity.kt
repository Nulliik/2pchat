package org.twopchat.twopchat_preview

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import java.io.DataInputStream
import java.io.File
import java.io.IOException
import java.security.GeneralSecurityException
import java.security.KeyStore
import java.security.MessageDigest
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

internal class PreviewIdentityFailure(
    val diagnosticCode: String,
    cause: Throwable? = null,
) : Exception(diagnosticCode, cause)

internal fun previewFailureCode(error: Throwable): String {
    var cause: Throwable? = error
    while (cause != null) {
        when (cause) {
            is UnsatisfiedLinkError, is NoClassDefFoundError -> return "native-library"
            is PreviewIdentityFailure -> return cause.diagnosticCode
        }
        cause = cause.cause
    }
    return "identity"
}

internal object PreviewIdentity {
    private const val ALIAS = "2pchat_flutter_identity_v1"
    private const val CIPHER = "AES/GCM/NoPadding"
    private const val SEED_SIZE = 32
    private const val IV_SIZE = 12
    private const val TAG_SIZE = 16
    private const val VERSION: Byte = 1

    init {
        System.loadLibrary("2pchat_preview")
    }

    /** Opens the persistent engine with this device's identity. */
    @Synchronized
    fun openEngine(context: Context): String {
        try {
            val stateDir = File(context.noBackupFilesDir, "engine")
            if (!stateDir.isDirectory && !stateDir.mkdirs() && !stateDir.isDirectory) {
                throw PreviewIdentityFailure("state-directory")
            }
            val seed = try {
                loadSeed(context)
            } catch (error: PreviewIdentityFailure) {
                throw error
            } catch (error: IOException) {
                throw PreviewIdentityFailure("identity-file", error)
            } catch (error: GeneralSecurityException) {
                throw PreviewIdentityFailure("identity-key", error)
            } catch (error: Exception) {
                throw PreviewIdentityFailure("identity-store", error)
            }
            try {
                val reply = try {
                    openEngineNative(seed, stateDir.absolutePath)
                } catch (error: UnsatisfiedLinkError) {
                    throw PreviewIdentityFailure("native-library", error)
                } ?: throw PreviewIdentityFailure("native-open")
                if (reply.isBlank()) throw PreviewIdentityFailure("native-open")
                return reply
            } finally {
                seed.fill(0)
            }
        } catch (error: PreviewIdentityFailure) {
            throw error
        } catch (error: LinkageError) {
            throw PreviewIdentityFailure("native-library", error)
        } catch (error: Exception) {
            throw PreviewIdentityFailure("native-open", error)
        } catch (error: Error) {
            throw PreviewIdentityFailure("native-open", error)
        }
    }

    private fun loadSeed(context: Context): ByteArray {
        val file = AtomicFile(File(context.noBackupFilesDir, "preview-profile-key"))
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val key = store.getKey(ALIAS, null) as? SecretKey
        return if (key != null) {
            try {
                readSeed(file, key)
            } catch (error: IOException) {
                throw PreviewIdentityFailure("identity-file", error)
            } catch (error: GeneralSecurityException) {
                throw PreviewIdentityFailure("identity-key", error)
            } catch (error: IllegalStateException) {
                throw PreviewIdentityFailure("identity-file", error)
            }
        } else {
            if (file.baseFile.exists() || store.containsAlias(ALIAS)) {
                throw PreviewIdentityFailure("identity-key")
            }
            createSeed(file)
        }
    }

    private fun readSeed(file: AtomicFile, key: SecretKey): ByteArray {
        val envelope = ByteArray(1 + IV_SIZE + SEED_SIZE + TAG_SIZE)
        DataInputStream(file.openRead()).use { input ->
            input.readFully(envelope)
            check(input.read() == -1 && envelope[0] == VERSION)
        }
        val iv = GCMParameterSpec(TAG_SIZE * 8, envelope, 1, IV_SIZE)
        val cipher = Cipher.getInstance(CIPHER).apply { init(Cipher.DECRYPT_MODE, key, iv) }
        return cipher.doFinal(envelope, 1 + IV_SIZE, SEED_SIZE + TAG_SIZE)
    }

    private fun createSeed(file: AtomicFile): ByteArray {
        // Acquire the output file before generating the key.
        val output = file.startWrite()
        val seed = ByteArray(SEED_SIZE)
        var published = false
        try {
            val key = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
                init(KeyGenParameterSpec.Builder(
                    ALIAS,
                    KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
                ).setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .setKeySize(256)
                    .setRandomizedEncryptionRequired(true)
                    .build())
                generateKey()
            }
            SecureRandom().nextBytes(seed)
            val cipher = Cipher.getInstance(CIPHER).apply { init(Cipher.ENCRYPT_MODE, key) }
            val iv = cipher.iv
            check(iv.size == IV_SIZE)
            output.write(byteArrayOf(VERSION) + iv + cipher.doFinal(seed))
            output.fd.sync()
            file.finishWrite(output)
            published = true
            val persisted = readSeed(file, key)
            try {
                check(MessageDigest.isEqual(seed, persisted))
            } finally {
                persisted.fill(0)
            }
            return seed
        } catch (error: Exception) {
            seed.fill(0)
            if (!published) file.failWrite(output)
            throw error
        }
    }

    private external fun openEngineNative(seed: ByteArray, stateDir: String): String?
}
