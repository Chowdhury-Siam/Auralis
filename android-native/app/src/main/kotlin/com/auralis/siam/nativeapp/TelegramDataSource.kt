package com.auralis.siam.nativeapp

import android.net.Uri
import androidx.media3.common.C
import androidx.media3.datasource.BaseDataSource
import androidx.media3.datasource.DataSpec
import java.io.IOException
import java.io.InterruptedIOException
import java.util.UUID
import java.util.concurrent.atomic.AtomicLong
import kotlinx.coroutines.runBlocking

/** Playback and its one queued transition use separate in-process capabilities. */
internal object TelegramPlayback {
    const val SCHEME = "auralis-telegram"
    class Entry(val uri: Uri, val file: Telegram.StreamFile) {
        private val serial = AtomicLong()
        fun acquire(): Long = serial.incrementAndGet()
        fun owns(reader: Long): Boolean = serial.get() == reader
    }

    private var current: Entry? = null
    private var prepared: Entry? = null

    private fun capability(file: Telegram.StreamFile): Entry =
        Entry(Uri.Builder().scheme(SCHEME).authority(UUID.randomUUID().toString()).build(), file)

    @Synchronized fun select(file: Telegram.StreamFile): Uri {
        prepared = null
        return capability(file).also { current = it }.uri
    }

    @Synchronized fun prepare(file: Telegram.StreamFile): Uri =
        capability(file).also { prepared = it }.uri

    @Synchronized fun promote(uri: Uri): Boolean {
        if (uri.scheme != SCHEME) {
            clear()
            return true
        }
        val entry = prepared?.takeIf { it.uri == uri } ?: return false
        current = entry
        prepared = null
        return true
    }

    @Synchronized fun discard(uri: Uri?) {
        if (prepared?.uri == uri) prepared = null
    }

    @Synchronized fun clear() {
        current = null
        prepared = null
    }

    @Synchronized fun lookup(uri: Uri): Entry? =
        current?.takeIf { it.uri == uri } ?: prepared?.takeIf { it.uri == uri }

    @Synchronized fun isActive(id: Long): Boolean =
        current?.file?.id == id || prepared?.file?.id == id
}

@androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
internal class TelegramDataSource : BaseDataSource(true) {
    @Volatile private var entry: TelegramPlayback.Entry? = null
    @Volatile private var cancelled = false
    private var reader = 0L
    private var position = 0L
    private var remaining = 0L
    private var buffer = ByteArray(0)
    private var bufferOffset = 0

    override fun open(dataSpec: DataSpec): Long {
        transferInitializing(dataSpec)
        val media = TelegramPlayback.lookup(dataSpec.uri) ?: throw IOException("Telegram playback link expired.")
        if (dataSpec.position !in 0..media.file.size) throw IOException("Invalid media position.")
        position = dataSpec.position
        remaining = (media.file.size - position).let {
            if (dataSpec.length == C.LENGTH_UNSET.toLong()) it else minOf(it, dataSpec.length)
        }
        buffer = ByteArray(0)
        bufferOffset = 0
        reader = media.acquire()
        entry = media
        transferStarted(dataSpec)
        return remaining
    }

    override fun getUri(): Uri? = entry?.uri

    override fun read(target: ByteArray, offset: Int, length: Int): Int {
        if (length == 0) return 0
        val media = entry ?: throw IOException("Telegram media source closed.")
        if (remaining == 0L) return C.RESULT_END_OF_INPUT
        val ticket = reader
        fun current() = !cancelled && entry === media && media.owns(ticket) && TelegramPlayback.lookup(media.uri) === media
        if (!current()) throw IOException("Telegram playback changed.")
        if (bufferOffset >= buffer.size) {
            buffer = try {
                // Media3 calls DataSource.read on its loader thread, never on the UI dispatcher.
                runBlocking { media.file.read(position, preload = false, active = ::current) }
            } catch (error: InterruptedException) {
                throw InterruptedIOException("Telegram seek interrupted.").also { it.initCause(error) }
            } catch (error: Exception) {
                throw IOException("Telegram media could not buffer.", error)
            }
            bufferOffset = 0
        }
        if (!current() || buffer.isEmpty()) throw IOException("Telegram media range changed.")
        val count = minOf(length.toLong(), remaining, (buffer.size - bufferOffset).toLong()).toInt()
        buffer.copyInto(target, offset, bufferOffset, bufferOffset + count)
        bufferOffset += count
        position += count
        remaining -= count
        bytesTransferred(count)
        return count
    }

    fun cancelReads() { cancelled = true }

    override fun close() {
        if (entry == null) return
        entry = null
        buffer = ByteArray(0)
        transferEnded()
    }
}
