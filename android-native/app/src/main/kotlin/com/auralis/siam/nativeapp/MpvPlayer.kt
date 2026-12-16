package com.auralis.siam.nativeapp

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.view.Surface
import android.view.SurfaceHolder
import android.view.SurfaceView
import androidx.annotation.Keep
import androidx.core.content.ContextCompat
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.Player
import androidx.media3.common.SimpleBasePlayer
import androidx.media3.common.VideoSize
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DataSpec
import com.google.common.util.concurrent.Futures
import com.google.common.util.concurrent.ListenableFuture
import java.io.IOException
import java.util.concurrent.Executors
import kotlin.coroutines.resume
import kotlinx.coroutines.suspendCancellableCoroutine

/** The native demux thread is the sole owner of the open DataSource. */
@Keep
@androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
internal class MpvSource(private val uri: Uri, private val factory: DataSource.Factory) {
    private var input: DataSource? = null
    @Volatile private var cancelled = false
    @Volatile private var telegram: TelegramDataSource? = null

    fun open(offset: Long): Long {
        close()
        if (cancelled) return -2
        val source = if (uri.scheme == TelegramPlayback.SCHEME) {
            TelegramDataSource().also { telegram = it }
        } else factory.createDataSource()
        input = source
        return try {
            if (cancelled) throw IOException("Playback cancelled")
            val remaining = source.open(DataSpec.Builder().setUri(uri).setPosition(offset).build())
            if (remaining == C.LENGTH_UNSET.toLong()) remaining else Math.addExact(offset, remaining)
        } catch (_: Exception) {
            close()
            -2
        }
    }

    fun read(bytes: ByteArray, limit: Int): Int {
        if (cancelled) return -1
        return try {
            val source = input ?: return -1
            val result = source.read(bytes, 0, limit)
            if (result == C.RESULT_END_OF_INPUT) 0 else result
        } catch (_: IOException) { -1 }
    }

    fun close() {
        try { input?.close() } catch (_: IOException) { /* Already interrupted. */ }
        input = null
        telegram = null
    }

    fun cancel() {
        cancelled = true
        telegram?.cancelReads()
    }
}

@Keep
internal object MpvNative {
    init { System.loadLibrary("auralis_mpv_jni") }
    external fun create(source: MpvSource, audioSession: Int, gpuNext: Boolean = false): Long
    external fun audioTrackOutput(handle: Long): Boolean
    external fun load(handle: Long, position: Long): Int
    external fun surface(handle: Long, surface: Surface?)
    external fun audioProfile(handle: Long, filters: String, replaygain: String): Int
    external fun control(handle: Long, op: Int, value: Double)
    external fun subtitleStyle(handle: Long, name: String, value: String)
    external fun addSubtitle(handle: Long, path: String): Int
    external fun videoTracks(handle: Long): LongArray?
    external fun videoCommand(handle: Long, args: Array<String>): Int
    external fun saveFrame(handle: Long, filename: String, subtitles: Boolean): Int
    external fun selectVideoTrack(handle: Long, kind: Int, id: Long)
    external fun poll(handle: Long, output: LongArray)
    external fun release(handle: Long)
}

/** Video uses libmpv through the same Media3 session and private byte source as audio. */
@androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
internal class MpvPlayer(context: Context, private val sourceFactory: DataSource.Factory) :
    SimpleBasePlayer(Looper.getMainLooper()) {
    private val context = context.applicationContext
    private val audio = context.getSystemService(AudioManager::class.java)
    private val main = Handler(Looper.getMainLooper())
    private val effectSession = audio.generateAudioSessionId()
    private var effectChecked = false
    private val nativeWork = Executors.newSingleThreadExecutor()
    private var output: Surface? = null
    private var holder: SurfaceHolder? = null
    private var handle = 0L
    private val subtitleFiles = mutableListOf<java.io.File>()
    private var source: MpvSource? = null
    private var media: MediaItem? = null
    private var play = false
    private var resumeOnFocus = false
    private var hasFocus = false
    private var state = Player.STATE_IDLE
    private var failure: PlaybackException? = null
    private var position = 0L
    private var duration = C.TIME_UNSET
    private var buffered = 0L
    private var gain = 1f
    private var parameters = PlaybackParameters.DEFAULT
    private var pitchCorrection = true

    fun preservePitch(active: Boolean) {
        pitchCorrection = active
        control(4, if (active) 1.0 else 0.0)
    }
    private var videoSize = VideoSize.UNKNOWN
    private var firstFrame = false
    private val snapshot = LongArray(8)
    var gpuNext = false
    val frameRate: Float get() = snapshot[7] / 1000f

    private var filters = ""
    private var replaygain = "no"

    fun setAudioProfile(profile: org.json.JSONObject?) {
        filters = profile?.optString("filters").orEmpty()
        replaygain = profile?.optString("replaygain", "no") ?: "no"
        val native = handle
        if (native != 0L) {
            val chain = filters
            val mode = replaygain
            nativeWork.execute { MpvNative.audioProfile(native, chain, mode) }
        }
    }

    fun applySubtitleStyle(style: org.json.JSONObject) {
        val native = handle.takeIf { it != 0L } ?: return
        nativeWork.execute {
            for (name in style.keys()) {
                val value = style.opt(name) as? String ?: continue
                MpvNative.subtitleStyle(native, name, value)
            }
        }
    }

    // Ownership transfers to the decoder queue, including on cancellation.
    suspend fun addSubtitle(file: java.io.File): Boolean {
        val native = handle
        if (native == 0L) {
            file.delete()
            return false
        }
        return suspendCancellableCoroutine { continuation ->
            nativeWork.execute {
                val added = continuation.isActive && subtitleFiles.size < 32 &&
                    MpvNative.addSubtitle(native, file.path) >= 0
                if (added) subtitleFiles.add(file) else file.delete()
                if (continuation.isActive) continuation.resume(added)
            }
        }
    }

    data class TrackChoice(val id: Long, val subtitle: Boolean, val selected: Boolean)

    suspend fun videoTracks(): List<TrackChoice> {
        val native = handle.takeIf { it != 0L } ?: return emptyList()
        return suspendCancellableCoroutine { continuation ->
            nativeWork.execute {
                if (continuation.isActive) {
                    val rows = MpvNative.videoTracks(native) ?: LongArray(0)
                    val tracks = rows.asList().chunked(3).map { row ->
                        TrackChoice(row[0], row[1] == 1L, row[2] == 1L)
                    }
                    continuation.resume(tracks)
                }
            }
        }
    }

    fun videoCommand(args: Array<String>) {
        val native = handle.takeIf { it != 0L } ?: return
        nativeWork.execute { MpvNative.videoCommand(native, args) }
    }

    suspend fun saveFrame(path: String, subtitles: Boolean): Boolean {
        val native = handle.takeIf { it != 0L } ?: return false
        return suspendCancellableCoroutine { continuation ->
            nativeWork.execute {
                if (continuation.isActive) continuation.resume(MpvNative.saveFrame(native, path, subtitles) >= 0)
            }
        }
    }

    fun pictureBrightness(value: Double) = control(5, value)

    fun videoFit(mode: Int) = control(9, mode.toDouble())

    fun videoTransform(zoom: Double, x: Double, y: Double) {
        control(6, zoom)
        control(7, x)
        control(8, y)
    }

    fun selectVideoTrack(kind: Int, id: Long) {
        val native = handle.takeIf { it != 0L } ?: return
        nativeWork.execute { MpvNative.selectVideoTrack(native, kind, id) }
    }

    private val commands = Player.Commands.Builder().addAll(
        Player.COMMAND_PLAY_PAUSE, Player.COMMAND_PREPARE, Player.COMMAND_STOP,
        Player.COMMAND_SET_MEDIA_ITEM, Player.COMMAND_CHANGE_MEDIA_ITEMS, Player.COMMAND_GET_TIMELINE,
        Player.COMMAND_GET_CURRENT_MEDIA_ITEM, Player.COMMAND_GET_METADATA,
        Player.COMMAND_SEEK_IN_CURRENT_MEDIA_ITEM, Player.COMMAND_SEEK_TO_DEFAULT_POSITION,
        Player.COMMAND_SEEK_BACK, Player.COMMAND_SEEK_FORWARD,
        Player.COMMAND_SET_SPEED_AND_PITCH, Player.COMMAND_SET_VIDEO_SURFACE, Player.COMMAND_GET_VOLUME, Player.COMMAND_SET_VOLUME,
    ).build()
    private val noisy = object : BroadcastReceiver() {
        override fun onReceive(context: Context, intent: Intent) { pause() }
    }
    private val focus = AudioManager.OnAudioFocusChangeListener { change ->
        main.post { focusChanged(change) }
    }
    private val focusRequest = if (Build.VERSION.SDK_INT >= 26) {
        AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
            .setAudioAttributes(android.media.AudioAttributes.Builder()
                .setUsage(android.media.AudioAttributes.USAGE_MEDIA)
                .setContentType(android.media.AudioAttributes.CONTENT_TYPE_MOVIE).build())
            .setOnAudioFocusChangeListener(focus, main)
            .setWillPauseWhenDucked(true).build()
    } else null
    private val surfaceEvents = object : SurfaceHolder.Callback {
        override fun surfaceCreated(holder: SurfaceHolder) { surface(holder.surface) }
        override fun surfaceChanged(holder: SurfaceHolder, format: Int, width: Int, height: Int) = Unit
        override fun surfaceDestroyed(holder: SurfaceHolder) { surface(null) }
    }
    private val poll = object : Runnable {
        override fun run() {
            if (handle == 0L) return
            MpvNative.poll(handle, snapshot)
            position = snapshot[1]
            duration = snapshot[2].takeIf { it > 0 } ?: C.TIME_UNSET
            buffered = maxOf(position, snapshot[6])
            val nextSize = if (snapshot[4] > 0 && snapshot[5] > 0) {
                VideoSize(snapshot[4].toInt(), snapshot[5].toInt())
            } else VideoSize.UNKNOWN
            firstFrame = nextSize != VideoSize.UNKNOWN && videoSize == VideoSize.UNKNOWN && output != null
            videoSize = nextSize
            when (snapshot[0]) {
                2L -> {
                    state = if (snapshot[3] == 0L) Player.STATE_READY else Player.STATE_BUFFERING
                    if (!effectChecked && effectSession > 0 && MpvNative.audioTrackOutput(handle)) {
                        effectChecked = true
                        AudioSessions.id.value = effectSession
                    }
                }
                3L -> { state = Player.STATE_ENDED; abandonFocus() }
                4L -> { fail(); return }
            }
            invalidateState()
            firstFrame = false
            if (handle != 0L && state != Player.STATE_ENDED) main.postDelayed(this, 125)
        }
    }

    init {
        ContextCompat.registerReceiver(this.context, noisy, IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY),
            ContextCompat.RECEIVER_NOT_EXPORTED)
    }

    override fun getState(): State = State.Builder()
        .setAvailableCommands(commands)
        .setPlaylist(media?.let {
            listOf(MediaItemData.Builder(it.mediaId).setMediaItem(it)
                .setIsSeekable(duration != C.TIME_UNSET).setDurationUs(if (duration == C.TIME_UNSET) duration else duration * 1000).build())
        } ?: emptyList())
        .setPlaybackState(state).setPlayerError(failure)
        .setPlayWhenReady(play, Player.PLAY_WHEN_READY_CHANGE_REASON_USER_REQUEST)
        .setContentPositionMs(position).setContentBufferedPositionMs(PositionSupplier.getConstant(buffered))
        .setPlaybackParameters(parameters).setVolume(gain).setVideoSize(videoSize).setNewlyRenderedFirstFrame(firstFrame)
        .setAudioAttributes(AudioAttributes.DEFAULT)
        .build()

    override fun handleSetMediaItems(items: List<MediaItem>, index: Int, startMs: Long): ListenableFuture<*> {
        closeMedia()
        media = items.firstOrNull()
        position = startMs.coerceAtLeast(0)
        return done()
    }

    override fun handleRemoveMediaItems(fromIndex: Int, toIndex: Int): ListenableFuture<*> {
        if (fromIndex == 0 && toIndex > 0) {
            closeMedia()
            media = null
        }
        return done()
    }

    override fun handlePrepare(): ListenableFuture<*> {
        if (handle == 0L && media != null) begin()
        return done()
    }

    override fun handleSetPlayWhenReady(playWhenReady: Boolean): ListenableFuture<*> {
        resumeOnFocus = false
        play = playWhenReady && (state == Player.STATE_ENDED || requestFocus())
        if (!play) abandonFocus()
        control(0, if (play) 0.0 else 1.0)
        return done()
    }

    override fun handleSeek(index: Int, positionMs: Long, seekCommand: Int): ListenableFuture<*> {
        position = positionMs.coerceAtLeast(0)
        if (state == Player.STATE_ENDED) {
            val wasPlaying = play
            closeMedia()
            play = wasPlaying && requestFocus()
            begin()
        } else control(1, position.toDouble())
        return done()
    }

    override fun handleSetPlaybackParameters(playbackParameters: PlaybackParameters): ListenableFuture<*> {
        parameters = playbackParameters
        control(3, parameters.speed.toDouble())
        return done()
    }

    override fun handleSetVolume(volume: Float): ListenableFuture<*> {
        gain = volume
        control(2, gain.toDouble())
        return done()
    }

    override fun handleSetVideoOutput(videoOutput: Any): ListenableFuture<*> {
        clearSurface()
        when (videoOutput) {
            is Surface -> surface(videoOutput)
            is SurfaceHolder -> attach(videoOutput)
            is SurfaceView -> attach(videoOutput.holder)
        }
        return done()
    }

    override fun handleClearVideoOutput(videoOutput: Any?): ListenableFuture<*> {
        if (videoOutput == null || videoOutput === output || videoOutput === holder ||
            (videoOutput is SurfaceView && videoOutput.holder === holder)) clearSurface()
        return done()
    }

    override fun handleStop(): ListenableFuture<*> { closeMedia(); return done() }

    override fun handleRelease(): ListenableFuture<*> {
        clearSurface()
        closeMedia()
        context.unregisterReceiver(noisy)
        nativeWork.shutdown()
        return done()
    }

    private fun begin() {
        val uri = media?.localConfiguration?.uri ?: return
        val input = MpvSource(uri, sourceFactory)
        val native = try { MpvNative.create(input, effectSession, gpuNext) } catch (_: LinkageError) { 0L }
        if (native == 0L) {
            main.post { fail() }
            return
        }
        source = input
        handle = native
        failure = null
        state = Player.STATE_BUFFERING
        val initial = output
        val start = position
        val chain = filters
        val gainMode = replaygain
        val correction = pitchCorrection
        nativeWork.execute {
            MpvNative.control(native, 4, if (correction) 1.0 else 0.0)
            if (chain.isNotEmpty() || gainMode != "no") MpvNative.audioProfile(native, chain, gainMode)
            if (initial != null) MpvNative.surface(native, initial)
            MpvNative.load(native, start)
        }
        control(0, if (play) 0.0 else 1.0)
        control(2, gain.toDouble())
        control(3, parameters.speed.toDouble())
        main.post(poll)
    }

    private fun closeMedia() {
        main.removeCallbacks(poll)
        if (effectChecked) AudioSessions.id.compareAndSet(effectSession, 0)
        effectChecked = false
        source?.cancel()
        source = null
        val native = handle
        handle = 0
        if (native != 0L) nativeWork.execute {
            MpvNative.release(native)
            subtitleFiles.forEach { it.delete() }
            subtitleFiles.clear()
        }
        abandonFocus()
        resumeOnFocus = false
        play = false
        state = Player.STATE_IDLE
        failure = null
        duration = C.TIME_UNSET
        buffered = 0
        videoSize = VideoSize.UNKNOWN
    }

    private fun fail() {
        closeMedia()
        failure = PlaybackException("libmpv could not open this video.", null, PlaybackException.ERROR_CODE_DECODING_FAILED)
        invalidateState()
    }

    private fun attach(value: SurfaceHolder) {
        holder = value
        value.addCallback(surfaceEvents)
        if (value.surface.isValid) surface(value.surface)
    }

    private fun clearSurface() {
        holder?.removeCallback(surfaceEvents)
        holder = null
        surface(null)
    }

    private fun surface(value: Surface?) {
        if (output === value) return
        output = value
        if (value != null) videoSize = VideoSize.UNKNOWN
        val native = handle
        if (native != 0L) nativeWork.execute { MpvNative.surface(native, value) }
    }

    private fun control(op: Int, value: Double) {
        val native = handle
        if (native != 0L) nativeWork.execute { MpvNative.control(native, op, value) }
    }

    @Suppress("DEPRECATION")
    private fun requestFocus(): Boolean {
        if (hasFocus) return true
        val result = if (Build.VERSION.SDK_INT >= 26 && focusRequest != null) audio.requestAudioFocus(focusRequest)
            else audio.requestAudioFocus(focus, AudioManager.STREAM_MUSIC, AudioManager.AUDIOFOCUS_GAIN)
        hasFocus = result == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        return hasFocus
    }

    @Suppress("DEPRECATION")
    private fun abandonFocus() {
        if (!hasFocus) return
        hasFocus = false
        if (Build.VERSION.SDK_INT >= 26 && focusRequest != null) audio.abandonAudioFocusRequest(focusRequest)
        else audio.abandonAudioFocus(focus)
    }

    private fun focusChanged(change: Int) {
        if (handle == 0L) return
        if (change == AudioManager.AUDIOFOCUS_GAIN && resumeOnFocus) {
            resumeOnFocus = false
            play = true
            control(0, 0.0)
        } else if (change < 0 && play) {
            resumeOnFocus = change != AudioManager.AUDIOFOCUS_LOSS
            play = false
            if (!resumeOnFocus) abandonFocus()
            control(0, 1.0)
        }
        invalidateState()
    }

    private fun done(): ListenableFuture<*> = Futures.immediateVoidFuture()
}
