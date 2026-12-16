package com.auralis.siam

import android.content.Context
import android.net.Uri
import java.io.File
import java.io.IOException
import java.io.InputStream
import java.io.RandomAccessFile
import java.nio.ByteBuffer
import java.security.MessageDigest

internal object LocalMediaIdentity {
    fun read(context: Context, uri: Uri): String? {
        if (uri.scheme != "content") return null
        val resolver = context.contentResolver
        var declaredLength: Long? = null
        try {
            resolver.openAssetFileDescriptor(uri, "r")?.use { asset ->
                declaredLength = asset.declaredLength.takeIf { it > 0 }
                asset.createInputStream().use { input ->
                    val seekable = try {
                        input.channel.position()
                        true
                    } catch (_: IOException) {
                        false
                    }
                    if (!seekable) {
                        val length = declaredLength
                        return if (length != null) sequentialDigest(length, input)
                        else unknownLengthDigest(input, context.cacheDir) { resolver.openInputStream(uri) }
                    }
                    val length = asset.declaredLength.takeIf { it >= 0 }
                        ?: (input.channel.size() - asset.startOffset)
                    if (length > 0) {
                        return digest(length) { offset, buffer ->
                            input.channel.position(asset.startOffset + offset)
                            val bytes = ByteBuffer.wrap(buffer)
                            while (bytes.hasRemaining()) {
                                if (input.channel.read(bytes) <= 0) throw IOException("Incomplete media sample")
                            }
                        }
                    }
                }
            }
        } catch (_: IOException) {
            // Non-seekable document providers need a fresh descriptor for a sequential read.
        } catch (_: SecurityException) { return null }
        return try {
            val length = declaredLength
            if (length != null) {
                resolver.openInputStream(uri)?.use { input -> sequentialDigest(length, input) }
            } else {
                resolver.openInputStream(uri)?.use { input ->
                    unknownLengthDigest(input, context.cacheDir) { resolver.openInputStream(uri) }
                }
            }
        } catch (_: IOException) {
            null
        } catch (_: SecurityException) {
            null
        }
    }

    private fun unknownLengthDigest(input: InputStream, cache: File, reopen: () -> InputStream?): String? {
        val reserve = 64L * 1024 * 1024
        val budget = (cache.usableSpace - reserve).coerceAtLeast(0)
        val temp = if (budget > 0) try { File.createTempFile("auralis-media-id-", ".tmp", cache) }
            catch (_: IOException) { null } else null
        var copy: RandomAccessFile? = null
        try {
            copy = try { temp?.let { RandomAccessFile(it, "rw") } } catch (_: IOException) { null }
            val length = readBlocks(input) { offset, bytes, count ->
                copy?.let { file ->
                    try {
                        if (offset + count > budget) throw IOException("Media identity cache budget reached")
                        file.write(bytes, 0, count)
                    } catch (_: IOException) {
                        runCatching { file.close() }
                        temp?.delete()
                        copy = null
                    }
                }
            }
            if (length <= 0) return null
            val file = copy
            return if (file != null) digest(length) { offset, bytes ->
                file.seek(offset)
                file.readFully(bytes)
            } else {
                input.close()
                reopen()?.use { sequentialDigest(length, it) }
            }
        } finally {
            try { copy?.close() }
            finally { temp?.delete() }
        }
    }

    private fun sequentialDigest(length: Long, input: InputStream): String? {
        val count = minOf(length, 128L * 1024).toInt()
        val last = length - count
        val offsets = longArrayOf(0, last / 2, last)
        val samples = Array(offsets.size) { ByteArray(count) }
        val actual = readBlocks(input) { position, bytes, size ->
            for (index in offsets.indices) {
                val sample = offsets[index]
                val from = maxOf(position, sample)
                val until = minOf(position + size, sample + count)
                if (until > from) bytes.copyInto(samples[index], (from - sample).toInt(),
                    (from - position).toInt(), (until - position).toInt())
            }
        }
        if (actual != length) return null
        var index = 0
        return digest(length) { _, buffer -> samples[index++].copyInto(buffer) }
    }

    private inline fun readBlocks(input: InputStream, accept: (Long, ByteArray, Int) -> Unit): Long {
        val buffer = ByteArray(64 * 1024)
        var offset = 0L
        while (true) {
            if (Thread.currentThread().isInterrupted) throw IOException("Media read cancelled")
            val count = input.read(buffer)
            if (count < 0) return offset
            if (count == 0) throw IOException("Media provider returned an empty read")
            accept(offset, buffer, count)
            offset += count
        }
    }

    private inline fun digest(length: Long, read: (Long, ByteArray) -> Unit): String {
        val hash = MessageDigest.getInstance("SHA-256")
        hash.update("auralis-local-media-v1".toByteArray(Charsets.UTF_8))
        hash.update(ByteBuffer.allocate(8).putLong(length).array())
        val buffer = ByteArray(minOf(length, 128L * 1024).toInt())
        val last = length - buffer.size
        for (offset in longArrayOf(0, last / 2, last)) {
            read(offset, buffer)
            hash.update(buffer)
        }
        return hash.digest().joinToString("") { "%02x".format(it.toInt() and 0xff) }
    }
}
