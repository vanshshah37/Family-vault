package com.example.app

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

internal object VaultKeyChannel {
    private const val alias = "family-vault-wrap-v1"
    private const val channel = "family_vault/device_key"
    private const val nonceSize = 12
    private const val keySize = 32
    private const val tagSize = 16
    private val binding = "family-vault/device-key/v1".toByteArray(Charsets.UTF_8)

    fun register(messenger: BinaryMessenger) {
        MethodChannel(messenger, channel).setMethodCallHandler { call, result ->
            if (call.method != "wrap" && call.method != "unwrap") {
                result.notImplemented()
                return@setMethodCallHandler
            }
            val bytes = call.arguments as? ByteArray
            if (bytes == null) {
                result.error("invalid_key", "Expected a byte array.", null)
                return@setMethodCallHandler
            }
            try {
                val output = if (call.method == "wrap") wrap(bytes) else unwrap(bytes)
                result.success(output)
                output.fill(0)
            } catch (_: Exception) {
                result.error("device_key_failed", "Android could not protect or open the vault key.", null)
            } finally {
                bytes.fill(0)
            }
        }
    }

    private fun key(canCreate: Boolean): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        if (store.containsAlias(alias)) return store.getKey(alias, null) as SecretKey
        check(canCreate)
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
            init(
                KeyGenParameterSpec.Builder(
                    alias,
                    KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
                )
                    .setKeySize(256)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .build()
            )
            generateKey()
        }
    }

    private fun wrap(bytes: ByteArray): ByteArray {
        require(bytes.size == keySize)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key(canCreate = true))
        cipher.updateAAD(binding)
        check(cipher.iv.size == nonceSize)
        return cipher.iv + cipher.doFinal(bytes)
    }

    private fun unwrap(bytes: ByteArray): ByteArray {
        require(bytes.size == nonceSize + keySize + tagSize)
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(
            Cipher.DECRYPT_MODE,
            key(canCreate = false),
            GCMParameterSpec(tagSize * 8, bytes, 0, nonceSize)
        )
        cipher.updateAAD(binding)
        return cipher.doFinal(bytes, nonceSize, bytes.size - nonceSize)
    }
}
