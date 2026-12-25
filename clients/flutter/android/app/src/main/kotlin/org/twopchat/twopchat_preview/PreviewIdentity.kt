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

internal fun nativeLoadFailureCode(message: String?): String {
    val text = message.orEmpty().lowercase()
    return when {
        "no implementation found" in text -> "native-jni-missing"
        "cannot locate symbol" in text || "undefined symbol" in text ->
            "native-load-symbol"
        "page(" in text || "not page" in text || "not aligned" in text ||
            "alignment" in text -> "native-load-alignment"
        "32-bit" in text || "64-bit" in text || "elf class" in text ||
            "e_machine" in text || "wrong architecture" in text ->
            "native-load-abi"
        "not found" in text || "no such file" in text -> "native-load-not-found"
        "bad elf" in text || "invalid elf" in text || "elf magic" in text ||
            "file too short" in text || "unexpected e_type" in text ||
            "truncated" in text || "dt_hash" in text ||
            "dt_gnu_hash" in text -> "native-load-format"
        "namespace" in text || "permission" in text ||
            "not accessible" in text || "denied" in text ->
            "native-load-denied"
        else -> "native-load-other"
    }
}

internal fun nativeCallFailureCode(message: String?): String {
    val text = message.orEmpty()
    return when {
        text.contains("No implementation found", ignoreCase = true) ->
            "native-jni-missing"
        text.contains("dlopen failed", ignoreCase = true) ->
            nativeLoadFailureCode(message)
        else -> "native-jni-other"
    }
}

private fun Throwable.causeChain(): List<Throwable> {
    val chain = mutableListOf<Throwable>()
    var current: Throwable? = this
    while (current != null && chain.none { it === current }) {
        chain.add(current)
        current = current.cause
    }
    return chain
}

internal fun previewFailureCode(error: Throwable): String {
    val causes = error.causeChain()
    causes.firstOrNull { it is PreviewIdentityFailure }?.let {
        return (it as PreviewIdentityFailure).diagnosticCode
    }
    causes.firstOrNull { it is UnsatisfiedLinkError }?.let {
        return nativeLoadFailureCode((it as UnsatisfiedLinkError).message)
    }
    if (causes.any { it is NoClassDefFoundError }) return "native-class"
    if (causes.any { it is LinkageError }) return "native-linkage"
    return "identity"
}

internal object PreviewIdentity {
    private const val ALIAS = "2pchat_flutter_identity_v1"
    private const val CIPHER = "AES/GCM/NoPadding"
    private const val SEED_SIZE = 32
    private const val IV_SIZE = 12
    private const val TAG_SIZE = 16
    private const val VERSION: Byte = 1

    // Do not let a missing library abort object initialization: retries would
    // then only see NoClassDefFoundError instead of the load error reason.
    private val libraryLoadFailure: Throwable? = try {
        System.loadLibrary("2pchat_preview")
        null
    } catch (error: UnsatisfiedLinkError) {
        error
    } catch (error: LinkageError) {
        error
    } catch (error: SecurityException) {
        error
    }

    /** Opens the persistent engine with this device's identity. */
    @Synchronized
    fun openEngine(context: Context): String {
        libraryLoadFailure?.let { error ->
            val code = when (error) {
                is UnsatisfiedLinkError -> nativeLoadFailureCode(error.message)
                is SecurityException -> "native-load-denied"
                else -> "native-load-other"
            }
            throw PreviewIdentityFailure(code, error)
        }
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
                    throw PreviewIdentityFailure(nativeCallFailureCode(error.message), error)
                } ?: throw PreviewIdentityFailure("native-open")
                if (reply.isBlank()) throw PreviewIdentityFailure("native-open")
                return reply
            } finally {
                seed.fill(0)
            }
        } catch (error: PreviewIdentityFailure) {
            throw error
        } catch (error: UnsatisfiedLinkError) {
            throw PreviewIdentityFailure(nativeLoadFailureCode(error.message), error)
        } catch (error: LinkageError) {
            throw PreviewIdentityFailure("native-linkage", error)
        } catch (error: Exception) {
            throw PreviewIdentityFailure("native-open", error)
        } catch (error: Error) {
            throw PreviewIdentityFailure("native-open", error)
        }
    }

    /**
     * Forgets the identity and the state of the engine, which must be closed, to make
     * room for a restored profile. Returns the folder for its state.
     */
    @Synchronized
    fun forget(context: Context): String {
        AtomicFile(seedFile(context)).delete()
        KeyStore.getInstance("AndroidKeyStore").apply { load(null) }.deleteEntry(ALIAS)
        val stateDir = File(context.noBackupFilesDir, "engine")
        check(!stateDir.exists() || stateDir.deleteRecursively())
        check(stateDir.mkdirs())
        return stateDir.absolutePath
    }

    /** Takes the identity of the backup that the engine has open. */
    @Synchronized
    fun restore(context: Context) {
        val file = AtomicFile(seedFile(context))
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        check(!file.baseFile.exists() && !store.containsAlias(ALIAS))
        val seed = ByteArray(SEED_SIZE)
        try {
            check(restoredSeedNative(seed))
            saveSeed(file, seed)
        } finally {
            seed.fill(0)
        }
    }

    private fun seedFile(context: Context) = File(context.noBackupFilesDir, "preview-profile-key")

    private fun loadSeed(context: Context): ByteArray {
        val file = AtomicFile(seedFile(context))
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
        val seed = ByteArray(SEED_SIZE)
        SecureRandom().nextBytes(seed)
        saveSeed(file, seed)
        return seed
    }

    /** Seals [seed] with a new key; clears it if that fails. */
    private fun saveSeed(file: AtomicFile, seed: ByteArray) {
        // Acquire the output file before generating the key.
        val output = file.startWrite()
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
        } catch (error: Exception) {
            seed.fill(0)
            if (!published) file.failWrite(output)
            throw error
        }
    }

    private external fun restoredSeedNative(seed: ByteArray): Boolean

    private external fun openEngineNative(seed: ByteArray, stateDir: String): String?
}
