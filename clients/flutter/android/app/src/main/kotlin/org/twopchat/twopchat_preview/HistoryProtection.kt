package org.twopchat.twopchat_preview

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

internal object HistoryProtection {
    private const val ALIAS = "2pchat_flutter_history_v1"
    private const val VERSION: Byte = 1
    private const val IV_BYTES = 12
    private const val TAG_BYTES = 16
    private const val MAX_TEXT = 16000
    private const val TRANSFORMATION = "AES/GCM/NoPadding"

    fun channel(messenger: BinaryMessenger): MethodChannel = MethodChannel(
        messenger,
        "2pchat/preview_history",
        StandardMethodCodec.INSTANCE,
        messenger.makeBackgroundTaskQueue(),
    ).apply {
        setMethodCallHandler { call, result ->
            if (call.method != "seal" && call.method != "open") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val data = call.argument<ByteArray>("data")
            val scope = call.argument<String>("scope")
            try {
                requireNotNull(data)
                require(!scope.isNullOrEmpty() && scope.length <= 256)
                val sealed = call.method == "seal"
                val transformed = crypt(sealed, data, scope, call.argument<Boolean>("create") == true)
                try {
                    result.success(transformed)
                } finally {
                    if (!sealed) transformed.fill(0)
                }
            } catch (_: Exception) {
                result.error("history", "Could not open or protect message history", null)
            } finally {
                data?.fill(0)
            }
        }
    }

    private fun crypt(seal: Boolean, data: ByteArray, scope: String, create: Boolean): ByteArray {
        val cipher = Cipher.getInstance(TRANSFORMATION)
        val binding = ("2pchat/flutter/history/v1\u0000" + scope).toByteArray(Charsets.UTF_8)
        if (seal) {
            require(data.size in 1..MAX_TEXT)
            cipher.init(Cipher.ENCRYPT_MODE, key(create))
            check(cipher.iv.size == IV_BYTES)
            cipher.updateAAD(binding)
            return byteArrayOf(VERSION) + cipher.iv + cipher.doFinal(data)
        }
        val overhead = 1 + IV_BYTES + TAG_BYTES
        require(data.size in (overhead + 1)..(overhead + MAX_TEXT) && data[0] == VERSION)
        val iv = GCMParameterSpec(TAG_BYTES * 8, data, 1, IV_BYTES)
        cipher.init(Cipher.DECRYPT_MODE, key(create = false), iv)
        cipher.updateAAD(binding)
        return cipher.doFinal(data, 1 + IV_BYTES, data.size - 1 - IV_BYTES)
    }

    @Synchronized
    private fun key(create: Boolean): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        val existing = store.getKey(ALIAS, null) as? SecretKey
        if (existing != null) return existing
        check(create && !store.containsAlias(ALIAS))
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
            init(
                KeyGenParameterSpec.Builder(
                    ALIAS,
                    KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT,
                ).setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .setKeySize(256)
                    .setRandomizedEncryptionRequired(true)
                    .build(),
            )
            generateKey()
        }
    }
}
