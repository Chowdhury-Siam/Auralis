package com.auralis.siam.nativeapp

import android.util.Base64
import app.auralis.core.AuralisSession
import java.security.SecureRandom
import java.io.ByteArrayInputStream
import java.util.zip.GZIPInputStream
import org.json.JSONArray
import javax.crypto.Cipher
import javax.crypto.Mac
import java.security.MessageDigest
import org.json.JSONObject
import javax.crypto.SecretKeyFactory
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.PBEKeySpec
import javax.crypto.spec.SecretKeySpec

internal class NativeAccountBackup(private val core: AuralisSession) {
    private val parameters = core.query(json("op" to "account_backup_parameters"))
    val limit = parameters.getInt("max_bytes")
    private val iterations = parameters.getInt("iterations")
    private val aad = parameters.getString("aad").encodeToByteArray()

    private fun transform(mode: Int, password: String, salt: ByteArray, nonce: ByteArray,
                          input: ByteArray, offset: Int): ByteArray {
        val key = derive(password, salt, iterations)
        try {
            return Cipher.getInstance("AES/GCM/NoPadding").run {
                init(mode, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
                updateAAD(aad)
                doFinal(input, offset, input.size - offset)
            }
        } finally { key.fill(0) }
    }

    fun seal(payload: String, password: String): String {
        require(password.length in 10..1024)
        val random = SecureRandom()
        val salt = ByteArray(16).also(random::nextBytes)
        val nonce = ByteArray(12).also(random::nextBytes)
        val bytes = payload.encodeToByteArray()
        val sealed = try { transform(Cipher.ENCRYPT_MODE, password, salt, nonce, bytes, 0) }
                     finally { bytes.fill(0) }
        return core.query(json("op" to "wrap_account_backup",
            "salt" to Base64.encodeToString(salt, Base64.NO_WRAP),
            "sealed" to Base64.encodeToString(nonce + sealed, Base64.NO_WRAP))).getString("text")
    }

    fun open(text: String, password: String): String {
        require(password.length <= 1024)
        val envelope = core.query(json("op" to "unwrap_account_backup", "text" to text))
        val salt = Base64.decode(envelope.getString("salt"), Base64.DEFAULT)
        val box = Base64.decode(envelope.getString("box"), Base64.DEFAULT)
        val plain = transform(Cipher.DECRYPT_MODE, password, salt, box.copyOf(12), box, 12)
        return try { plain.decodeToString(throwOnInvalidSequence = true) } finally { plain.fill(0) }
    }
}

private fun derive(password: String, salt: ByteArray, iterations: Int): ByteArray {
    val characters = password.toCharArray()
    val spec = PBEKeySpec(characters, salt, iterations, 256)
    characters.fill('\u0000')
    return try { SecretKeyFactory.getInstance("PBKDF2WithHmacSHA256").generateSecret(spec).encoded }
           finally { spec.clearPassword() }
}

internal fun syncedDeepL(core: AuralisSession, passphrase: String): String {
    require(passphrase.length in 1..1024)
    val record = core.query(json("op" to "worker_deep_l"))
    val key = derive(passphrase, record.getString("salt").encodeToByteArray(), record.getInt("iterations"))
    try {
        val hmac = Mac.getInstance("HmacSHA256").apply { init(SecretKeySpec(key, "HmacSHA256")) }
        fun matches(value: String, expected: String): Boolean {
            val id = hmac.doFinal("auralis/deepl/id/$value".encodeToByteArray())
            return MessageDigest.isEqual(id, Base64.decode(expected, Base64.URL_SAFE))
        }
        check(matches("verification", record.getString("proof")))
        val box = Base64.decode(record.getString("sealed"), Base64.URL_SAFE)
        val plain = Cipher.getInstance("AES/GCM/NoPadding").run {
            init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, box, 0, 12))
            updateAAD(record.getString("aad").encodeToByteArray())
            doFinal(box, 12, box.size - 12)
        }
        try {
            val payload = JSONObject(plain.decodeToString(throwOnInvalidSequence = true))
            val secret = payload.getString("secret")
            check(payload.length() == 2 && payload.opt("label") is String && matches(secret, record.getString("id")))
            return secret
        } finally { plain.fill(0) }
    } finally { key.fill(0) }
}

internal fun decodePortable(encoded: String, limit: Int): ByteArray {
    val compressed = Base64.decode(encoded, Base64.DEFAULT)
    return GZIPInputStream(ByteArrayInputStream(compressed)).use { gzip ->
        val buffer = ByteArray(limit + 1)
        var count = 0
        while (count < buffer.size) {
            val read = gzip.read(buffer, count, buffer.size - count)
            if (read < 0) break
            count += read
        }
        require(count <= limit)
        buffer.copyOf(count)
    }
}

internal fun syncedTmdb(core: AuralisSession, passphrase: String): String? {
    require(passphrase.length in 1..1024)
    val record = core.query(json("op" to "worker_tmdb"))
    val box = decodePortable(record.getString("compressed"), 6000)
    require(box.size > 28)
    val key = derive(passphrase, record.getString("salt").encodeToByteArray(), record.getInt("iterations"))
    try {
        val plain = Cipher.getInstance("AES/GCM/NoPadding").run {
            init(Cipher.DECRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, box, 0, 12))
            updateAAD(record.getString("aad").encodeToByteArray())
            doFinal(box, 12, box.size - 12)
        }
        try {
            val payload = JSONArray(plain.decodeToString(throwOnInvalidSequence = true))
            check(payload.length() == 2 && payload.opt(0) is Number)
            if (payload.isNull(1)) return null
            return payload.getString(1).also { token ->
                require(token.length in 1..4096 && token.all { it in 'A'..'Z' || it in 'a'..'z' || it in '0'..'9' || it in "-_." })
            }
        } finally { plain.fill(0) }
    } finally { key.fill(0) }
}

internal fun publishProviderCredential(core: AuralisSession, provider: String, secret: String, passphrase: String) {
    require(passphrase.length in 1..1024)
    val deepL = provider == "deep_l"
    require(provider == "tmdb" || deepL)
    require(if (deepL) Regex("[A-Za-z0-9_:-]{8,256}").matches(secret)
        else Regex("[A-Za-z0-9_.-]{1,4096}").matches(secret))
    val generation = core.query(json("op" to "state")).getLong("generation")
    val record = core.query(json("op" to "worker_credential_parameters"))
    val key = derive(passphrase, record.getString("salt").encodeToByteArray(), record.getInt("iterations"))
    try {
        val hmac = Mac.getInstance("HmacSHA256").apply { init(SecretKeySpec(key, "HmacSHA256")) }
        fun identify(value: String) = hmac.doFinal("auralis/deepl/id/$value".encodeToByteArray())
        val proof = identify("verification")
        (record.opt("proof") as? String)?.let { known ->
            check(MessageDigest.isEqual(proof, Base64.decode(known, Base64.URL_SAFE)))
        }
        val verification = Base64.encodeToString(proof, Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING)
        val id = Base64.encodeToString(identify(secret), Base64.URL_SAFE or Base64.NO_WRAP or Base64.NO_PADDING)
        val aad = if (deepL) "auralis/deepl/record/$id" else record.getString("tmdb_aad")
        val payload = if (deepL) json("secret" to secret, "label" to "Auralis Native").toString()
            else JSONArray().put(System.currentTimeMillis()).put(secret).toString()
        val plaintext = payload.encodeToByteArray()
        val nonce = ByteArray(12).also(SecureRandom()::nextBytes)
        val ciphertext = try {
            Cipher.getInstance("AES/GCM/NoPadding").run {
                init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(128, nonce))
                updateAAD(aad.encodeToByteArray())
                doFinal(plaintext)
            }
        } finally { plaintext.fill(0) }
        val sealed = Base64.encodeToString(nonce + ciphertext, Base64.NO_WRAP or (if (deepL) Base64.URL_SAFE else 0))
        val request = json("provider" to provider, "sealed" to sealed)
        if (deepL) request.put("id", id)
        core.command(generation, json("op" to "worker_stage_credential", "expected_worker" to record.getString("owner"),
            "verification" to verification, "request" to request))
    } finally { key.fill(0) }
}
