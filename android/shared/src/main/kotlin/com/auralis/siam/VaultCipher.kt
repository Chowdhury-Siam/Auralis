package com.auralis.siam

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import android.util.Base64
import org.json.JSONObject
import java.io.File
import java.security.MessageDigest
import java.security.KeyStore
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/** Version byte + fresh 12-byte IV + AES-GCM ciphertext/tag. Never reset a lost key silently. */
class VaultCipher(private val alias: String = "auralis.credentials.v1") {
    companion object {
        /** Read the packaged vault without a Flutter engine, under the same app UID. */
        fun readTelegramVault(directory: File, proxy: Boolean = false): ByteArray {
            val name = if (proxy) "telegram-proxy" else "credentials"
            val alias = if (proxy) "auralis.telegram-proxy.v1" else "auralis.credentials.v1"
            val limit = 64 * 1024
            val encrypted = AtomicFile(File(directory, "$name.aesgcm")).openRead().use { input ->
                val bytes = ByteArray(limit)
                var count = 0
                while (count < bytes.size) {
                    val read = input.read(bytes, count, bytes.size - count)
                    if (read < 0) break
                    count += read
                }
                require(input.read() < 0) { "Invalid vault" }
                bytes.copyOf(count)
            }
            return VaultCipher(alias).decrypt(encrypted)
        }

        @Synchronized
        fun retireTelegramVault(directory: File, account: String, scope: String) {
            require(directory.isAbsolute && account.matches(Regex("[a-f0-9]{64}")))
            require(scope.length == 44 && Base64.decode(scope, Base64.DEFAULT).size == 32)
            val original = readTelegramVault(directory)
            val updated = try {
                val saved = JSONObject(original.toString(Charsets.UTF_8))
                val key = saved.getString("databaseKey")
                val existingScope = saved.optString("libraryIndexScope", key)
                val digest = MessageDigest.getInstance("SHA-256")
                    .digest(existingScope.toByteArray(Charsets.UTF_8))
                    .joinToString("") { "%02x".format(it) }
                require(digest == account && key.isNotEmpty())
                saved.remove("apiId")
                saved.remove("apiHash")
                saved.put("libraryIndexScope", scope)
                saved.toString().toByteArray(Charsets.UTF_8)
            } finally {
                original.fill(0)
            }
            try { writeProtectedTelegramVault(directory, updated) } finally { updated.fill(0) }
        }

        /** Save a credential document prepared by the core under the current app UID. */
        @Synchronized
        fun storeTelegramVault(directory: File, plaintext: ByteArray) {
            require(directory.isAbsolute && plaintext.size in 1..(64 * 1024 - 29))
            val settings = JSONObject(plaintext.toString(Charsets.UTF_8))
            val key = settings.getString("databaseKey")
            require(key.isNotEmpty())
            val existing = AtomicFile(File(directory, "credentials.aesgcm"))
            if (existing.baseFile.exists() || File(directory, "credentials.aesgcm.bak").exists()) {
                val previous = readTelegramVault(directory)
                try {
                    require(JSONObject(previous.toString(Charsets.UTF_8)).getString("databaseKey") == key)
                } finally {
                    previous.fill(0)
                }
            }
            writeProtectedTelegramVault(directory, plaintext)
        }

        private fun writeProtectedTelegramVault(directory: File, bytes: ByteArray) {
            val protected = VaultCipher().encrypt(bytes)
            val file = AtomicFile(File(directory, "credentials.aesgcm"))
            val output = file.startWrite()
            try {
                output.write(protected)
                file.finishWrite(output)
            } catch (error: Exception) {
                file.failWrite(output)
                throw error
            }
        }

    }

    @Synchronized private fun key(create: Boolean): SecretKey {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        (store.getKey(alias, null) as? SecretKey)?.let { return it }
        check(create) { "Credential key is unavailable" }
        return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
            init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM).setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setKeySize(256).build())
            generateKey()
        }
    }
    @Synchronized fun reset() {
        val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
        store.deleteEntry(alias)
    }
    fun encrypt(bytes: ByteArray): ByteArray {
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.ENCRYPT_MODE, key(true))
        return byteArrayOf(1) + cipher.iv + cipher.doFinal(bytes)
    }
    fun decrypt(bytes: ByteArray): ByteArray {
        require(bytes.size >= 29 && bytes[0] == 1.toByte()) { "Invalid vault" }
        val cipher = Cipher.getInstance("AES/GCM/NoPadding")
        cipher.init(Cipher.DECRYPT_MODE, key(false), GCMParameterSpec(128, bytes.copyOfRange(1, 13)))
        return cipher.doFinal(bytes, 13, bytes.size - 13)
    }
}
