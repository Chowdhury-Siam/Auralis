package app.auralis.core

import org.json.JSONObject

class AuralisError(val code: String) : IllegalStateException(code)

private fun ByteArray?.response(): JSONObject {
    val message = JSONObject(this?.decodeToString() ?: throw AuralisError("native_io"))
    if (!message.getBoolean("ok")) throw AuralisError(message.getString("error"))
    return message.getJSONObject("value")
}

class AuralisSession(storage: String?, account: String?) : AutoCloseable {
    private var handle = CoreNative.open(
        JSONObject().put("storage", storage ?: JSONObject.NULL)
            .put("account", account ?: JSONObject.NULL).toString().encodeToByteArray()
    ).response().getLong("handle")

    /** Capture generation when starting asynchronous work. Commands can change it. */
    @Synchronized
    fun command(generation: Long, command: JSONObject): JSONObject =
        CoreNative.command(handle, JSONObject().put("generation", generation)
            .put("command", command).toString().encodeToByteArray()).response()

    @Synchronized
    fun query(query: JSONObject): JSONObject =
        CoreNative.query(handle, query.toString().encodeToByteArray()).response()

    @Synchronized
    fun subscribe(): Long = CoreNative.subscribe(handle).also {
        if (it == 0L) throw AuralisError("subscription_unavailable")
    }

    @Synchronized
    fun poll(subscription: Long, limit: Int = 64): JSONObject {
        require(limit in 1..64)
        return CoreNative.poll(handle, subscription, limit).response()
    }

    @Synchronized
    fun unsubscribe(subscription: Long): Boolean = CoreNative.unsubscribe(handle, subscription) == 1

    @Synchronized
    fun openMedia(request: JSONObject): Long =
        CoreNative.mediaOpen(handle, request.toString().encodeToByteArray())

    @Synchronized
    fun readMedia(reader: Long, offset: Int, limit: Int): ByteArray? =
        CoreNative.mediaRead(handle, reader, offset, limit)

    @Synchronized
    fun closeMedia(reader: Long): Boolean = CoreNative.mediaClose(handle, reader) == 1

    @Synchronized
    override fun close() {
        if (handle != 0L) CoreNative.close(handle)
        handle = 0
    }
}

object MediaRepository {
    fun library(path: String, request: JSONObject): JSONObject? =
        CoreNative.library(path.encodeToByteArray(), request.toString().encodeToByteArray())
            ?.let { JSONObject(it.decodeToString()) }

    fun offline(path: String, request: JSONObject): JSONObject? =
        CoreNative.offline(path.encodeToByteArray(), request.toString().encodeToByteArray())
            ?.let { JSONObject(it.decodeToString()) }

    fun identify(request: JSONObject): JSONObject? =
        CoreNative.identify(request.toString().encodeToByteArray())
            ?.let { JSONObject(it.decodeToString()) }

    /** Each cue is a millisecond timestamp followed by two UTF-16 source offsets. */
    fun lrcCues(text: String): IntArray? = CoreNative.lrcCues(text.toCharArray())

    fun spectrum(waveform: ByteArray, rate: Int): FloatArray? = CoreNative.spectrum(waveform, rate)

    fun listeningSummary(rows: org.json.JSONArray): JSONObject? =
        CoreNative.listeningSummary(rows.toString().encodeToByteArray())
            ?.let { JSONObject(it.decodeToString()) }

    /** Packed little-endian timing from auralis_lyric_timing. */
    fun lyricTiming(text: String, qrc: Boolean = false): ByteArray? =
        CoreNative.lyricTiming(text.toCharArray(), if (qrc) 1 else 0)

    fun cacheRead(path: String, limit: Int): ByteArray? =
        CoreNative.cacheRead(path.encodeToByteArray(), limit)

    fun cacheWrite(path: String, bytes: ByteArray): Boolean =
        CoreNative.cacheWrite(path.encodeToByteArray(), bytes)

    fun byteRange(header: String, size: Long): LongRange? {
        val bounds = LongArray(2)
        return if (CoreNative.byteRange(header.encodeToByteArray(), size, bounds))
            bounds[0]..bounds[1] else null
    }
}

/** Give each Telegram account its own transport and close it when switching. */
class TelegramTransport(trustedLibrary: String = "libtdjson.so") : AutoCloseable {
    private var handle = CoreNative.tdOpen(trustedLibrary.encodeToByteArray()).also {
        if (it == 0L) throw AuralisError("tdlib_unavailable")
    }

    private fun active(): Long = handle.also { if (it == 0L) throw AuralisError("closed") }

    @Synchronized
    fun request(json: JSONObject, timeoutMs: Int): Int =
        CoreNative.tdRequest(active(), json.toString().encodeToByteArray(), timeoutMs)

    @Synchronized
    fun authorize(json: JSONObject, timeoutMs: Int): Int =
        CoreNative.tdAuth(active(), json.toString().encodeToByteArray(), timeoutMs)

    @Synchronized
    fun scan(json: JSONObject, timeoutMs: Int): Int =
        CoreNative.tdScan(active(), json.toString().encodeToByteArray(), timeoutMs)

    @Synchronized
    fun state(): Int = CoreNative.tdState(active())

    @Synchronized
    fun cancel(key: String? = null): Boolean =
        CoreNative.tdCancel(active(), key?.encodeToByteArray()) == 1

    @Synchronized
    fun attachMusic(path: String): Boolean =
        CoreNative.tdAttachMusic(active(), path.encodeToByteArray()) == 1

    @Synchronized
    fun attachVideo(path: String): Boolean =
        CoreNative.tdAttachVideo(active(), path.encodeToByteArray()) == 1

    @Synchronized
    fun poll(): ByteArray? = CoreNative.tdPoll(active())

    @Synchronized
    override fun close() {
        if (handle != 0L) CoreNative.tdClose(handle)
        handle = 0
    }
}
