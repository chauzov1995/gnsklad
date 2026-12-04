package com.nchauzov.gn.gnsklad

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

internal fun registerSessionVault(context: Context, messenger: BinaryMessenger) {
    val alias = "gn-mobile-session-v1"
    fun key(): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(alias, null) as? SecretKey)?.let { return it }
        return KeyGenerator.getInstance("AES", "AndroidKeyStore").apply {
            init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE).build())
        }.generateKey()
    }
    MethodChannel(messenger, "gnsklad/session").setMethodCallHandler { call, result ->
        try {
            val slot = if (call.method == "write") call.argument<String>("slot") else call.arguments as? String
            require(slot == "active" || slot == "retired")
            val file = AtomicFile(File(context.noBackupFilesDir, "session-" + slot))
            when (call.method) {
                "read" -> {
                    val bytes = try { file.readFully() } catch (_: java.io.FileNotFoundException) { null }
                    val text = bytes?.let {
                        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                        cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, it, 0, 12))
                        cipher.updateAAD(slot!!.toByteArray())
                        cipher.doFinal(it, 12, it.size - 12).toString(Charsets.UTF_8)
                    }
                    result.success(text)
                }
                "write" -> {
                    val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                    cipher.init(Cipher.ENCRYPT_MODE, key())
                    cipher.updateAAD(slot!!.toByteArray())
                    val data = cipher.iv + cipher.doFinal(requireNotNull(call.argument<String>("value")).toByteArray())
                    val stream = file.startWrite()
                    try { stream.write(data); file.finishWrite(stream) } catch (e: Exception) { file.failWrite(stream); throw e }
                    result.success(null)
                }
                "delete" -> { file.delete(); result.success(null) }
                else -> result.notImplemented()
            }
        } catch (_: Exception) { result.error("session_store", "Не удалось открыть хранилище сессии", null) }
    }
}
