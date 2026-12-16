package com.auralis.siam.nativeapp

import java.nio.ByteBuffer
import java.nio.ByteOrder
import org.json.JSONObject

internal object TelegramFrames {
    sealed interface Frame {
        data class Json(val body: ByteArray) : Frame {
            fun event() = JSONObject(body.decodeToString(throwOnInvalidSequence = true))
        }
        data class Part(val key: String, val body: ByteArray) : Frame
    }

    fun jsonFrames(packet: ByteArray?): List<ByteArray> =
        decode(packet).filterIsInstance<Frame.Json>().map(Frame.Json::body)

    fun decode(packet: ByteArray?): List<Frame> {
        if (packet == null || packet.isEmpty()) return emptyList()
        val data = ByteBuffer.wrap(packet).order(ByteOrder.LITTLE_ENDIAN)
        return buildList {
            while (data.hasRemaining()) {
                require(data.remaining() >= 8) { "Truncated Telegram frame" }
                val header = data.int
                val payload = data.int
                require(header in 1..data.remaining()) { "Invalid Telegram header" }
                if (payload == -1) {
                    add(Frame.Json(ByteArray(header).also { data.get(it) }))
                } else {
                    require(header <= 40) { "Invalid Telegram request key" }
                    val key = ByteArray(header).also { data.get(it) }.decodeToString(throwOnInvalidSequence = true)
                    require(payload in 0..minOf(1024 * 1024, data.remaining())) { "Invalid Telegram payload" }
                    add(Frame.Part(key, ByteArray(payload).also { data.get(it) }))
                }
            }
        }
    }
}
