package com.auralis.siam.nativeapp

import org.json.JSONObject

import android.app.PendingIntent
import android.content.Intent
import android.os.SystemClock
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.ForwardingPlayer
import androidx.media3.common.MediaItem
import androidx.media3.common.MediaMetadata
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.source.DefaultMediaSourceFactory
import androidx.media3.session.MediaSession
import androidx.media3.session.MediaSessionService
import app.auralis.core.AuralisSession
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.cancel
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.launch
import kotlinx.coroutines.yield

@androidx.annotation.OptIn(androidx.media3.common.util.UnstableApi::class)
class PlaybackService : MediaSessionService() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private var session: MediaSession? = null
    private var audioPlayer: ExoPlayer? = null
    private var videoPlayer: MpvPlayer? = null
    private var mixPlayer: ExoPlayer? = null
    private var pendingActivity = mutableListOf<PlaybackActivity>()
    private var activityPolicy: AuralisSession? = null
    private var sampleBeforeShutdown: (() -> Unit)? = null

    override fun onCreate() {
        super.onCreate()
        val runtime = (application as NativeApplication).runtime
        val dataSource = DefaultDataSource.Factory(this) { TelegramDataSource() }
        val musicAudio = AudioAttributes.Builder().setUsage(C.USAGE_MEDIA)
            .setContentType(C.AUDIO_CONTENT_TYPE_MUSIC).build()
        fun openExo(lead: Boolean) = ExoPlayer.Builder(this)
            .setMediaSourceFactory(DefaultMediaSourceFactory(dataSource))
            .setAudioAttributes(musicAudio, lead)
            .setHandleAudioBecomingNoisy(true)
            .setWakeMode(C.WAKE_MODE_LOCAL)
            .build()
        var exo = openExo(lead = true)
        audioPlayer = exo
        var player: Player = exo
        var selected: Long? = null
        var fallbackFor: Long? = null
        var activeItem: NowPlaying? = null
        var sampler: PlaybackActivitySampler? = null
        var discontinuity = 0L
        var skipSegments = emptyList<org.json.JSONObject>()
        var lastSkip = -1L
        var mixUri: android.net.Uri? = null

        fun discardMix() {
            TelegramPlayback.discard(mixUri)
            mixUri = null
            mixPlayer?.release()
            mixPlayer = null
            player.volume = runtime.volume.value
        }

        fun sample() {
            val item = activeItem ?: return
            val watch = sampler ?: return
            val position = player.currentPosition
            val duration = player.duration.takeIf { it > 0 } ?: item.track.duration
            watch.sample(SystemClock.elapsedRealtime(), position, duration, player.playbackParameters.speed)?.let {
                pendingActivity.add(PlaybackActivity(item, it, System.currentTimeMillis(), position, duration))
            }
        }

        fun flushActivity() {
            runtime.recordActivity(pendingActivity)
            pendingActivity = mutableListOf()
        }

        sampleBeforeShutdown = {
            if (player.isPlaying) sample()
            flushActivity()
        }
        val launch = PendingIntent.getActivity(this, 0, Intent(this, NativeActivity::class.java),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        fun mediaControls(delegate: Player) = object : ForwardingPlayer(delegate) {
            override fun getAvailableCommands(): Player.Commands =
                super.getAvailableCommands().buildUpon()
                    .add(Player.COMMAND_SEEK_TO_NEXT)
                    .add(Player.COMMAND_SEEK_TO_PREVIOUS)
                    .add(Player.COMMAND_SEEK_TO_NEXT_MEDIA_ITEM)
                    .add(Player.COMMAND_SEEK_TO_PREVIOUS_MEDIA_ITEM)
                    .build()

            override fun isCommandAvailable(command: Int): Boolean = availableCommands.contains(command)

            override fun seekToNext() = seekToNextMediaItem()
            override fun seekToPrevious() {
                if (delegate.currentPosition >= 3000) delegate.seekTo(0)
                else seekToPreviousMediaItem()
            }

            override fun seekToNextMediaItem() { selected?.let { runtime.serviceAdvance(it, 1) } }
            override fun seekToPreviousMediaItem() { selected?.let { runtime.serviceAdvance(it, -1) } }
        }
        session = MediaSession.Builder(this, mediaControls(exo)).setSessionActivity(launch).build()

        var channelSettings: JSONObject? = null

        fun applyChannelSettings(target: Player) {
            val settings = channelSettings ?: return
            settings.optDouble("volume").takeIf { it.isFinite() }?.let { target.volume = (it / 100).toFloat() }
            if (target is MpvPlayer) {
                settings.optDouble("pictureBrightness").takeIf { it.isFinite() }
                    ?.let(target::pictureBrightness)
                for ((kind, key) in listOf(1 to "subtitles", 2 to "audio")) {
                    val saved = settings.optJSONObject(key)?.optString("id") ?: continue
                    val id = if (saved == "no") 0L else saved.toLongOrNull() ?: continue
                    target.selectVideoTrack(kind, id)
                }
            }
        }

        fun show(next: NowPlaying, target: Player, start: Long = next.resumeMs, initial: Boolean = false) {
            sampler?.resetPosition()
            if (player !== target) {
                val parameters = player.playbackParameters
                player.clearVideoSurface()
                player.stop()
                player.clearMediaItems()
                player = target
                player.playbackParameters = parameters
                session?.setPlayer(mediaControls(player))
                AudioSessions.id.value = if (player === exo) exo.audioSessionId else 0
            }
            val correction = !next.video || runtime.videoPitchCorrection.value
            (target as? MpvPlayer)?.let {
                it.gpuNext = runtime.videoPresentation.optBoolean("gpuNext") ||
                    runtime.videoPresentation.optString("hdrProfile", "off") != "off"
                it.preservePitch(correction)
            }
            val speed = if (initial) {
                if (next.video) runtime.defaultVideoSpeed.value else 1f
            } else player.playbackParameters.speed
            player.playbackParameters = androidx.media3.common.PlaybackParameters(speed, if (correction) 1f else speed)
            player.setVideoSurface(runtime.videoSurface.value.takeIf { next.video && it?.isValid == true })
            player.volume = runtime.volume.value
            player.setMediaItem(MediaItem.Builder().setUri(next.uri).setMediaId(next.track.id)
                .setMediaMetadata(MediaMetadata.Builder().setTitle(next.track.title)
                    .setArtist(next.track.artist).build()).build(), start)
            player.playWhenReady = !next.startPaused && (!initial || !next.video || runtime.videoAutoplay.value)
            player.prepare()
            runtime.videoControls = if (next.video && target is MpvPlayer) next.id to target else null
            if (next.video && target is MpvPlayer) {
                val options = runtime.videoTools.optJSONObject("options")
                if (options != null) for (name in options.keys()) {
                    target.videoCommand(arrayOf("set", name, options.getString(name)))
                }
            }
            channelSettings = null
            skipSegments = emptyList()
            lastSkip = -1L
            if (next.video) scope.launch {
                val timeline = runtime.videoTimeline(next)
                val hdr = runCatching { runtime.videoHdrCommands(runtime.videoPresentation.optString("hdrProfile", "off")) }.getOrDefault(emptyList())
                if (selected == next.id && target === player && target is MpvPlayer) hdr.forEach(target::videoCommand)
                if (selected == next.id && target === player) {
                    skipSegments = timeline?.optJSONArray("segments").objects()
                    channelSettings = timeline?.optJSONObject("channel_settings")
                    if (target.playbackState == Player.STATE_READY) applyChannelSettings(target)
                    val style = timeline?.optJSONObject("subtitle_style")
                    if (target is MpvPlayer && style != null) target.applySubtitleStyle(style)
                }
            }
        }

        fun events(origin: Player) = object : Player.Listener {
            override fun onAudioSessionIdChanged(audioSessionId: Int) {
                if (player === origin) AudioSessions.id.value = audioSessionId
            }

            override fun onPlaybackStateChanged(playbackState: Int) {
                if (player === origin && playbackState == Player.STATE_READY) applyChannelSettings(origin)
                if (player === origin && playbackState == Player.STATE_ENDED) {
                    sample()
                    sampler?.resetPosition()
                    flushActivity()
                    selected?.let { id ->
                        if (activeItem?.video == true && !runtime.videoAutoAdvance.value) {
                            runtime.bookmark(id, origin.duration.coerceAtLeast(0), origin.duration.coerceAtLeast(0))
                        } else runtime.serviceAdvance(id, 1, automatic = true)
                    }
                }
            }

            override fun onIsPlayingChanged(isPlaying: Boolean) {
                if (player !== origin) return
                if (!isPlaying) {
                    if (origin.playbackState == Player.STATE_READY) {
                        sample()
                        selected?.let { runtime.bookmark(it, origin.currentPosition, origin.duration.coerceAtLeast(0)) }
                    }
                    flushActivity()
                }
                sampler?.resetPosition()
                if (isPlaying) sample()
            }

            override fun onPositionDiscontinuity(
                oldPosition: Player.PositionInfo, newPosition: Player.PositionInfo, reason: Int,
            ) {
                if (player === origin) {
                    discontinuity++
                    sampler?.resetPosition()
                }
            }

            override fun onPlaybackParametersChanged(playbackParameters: androidx.media3.common.PlaybackParameters) {
                if (player === origin) sampler?.resetPosition()
            }

            override fun onPlayerError(error: PlaybackException) {
                val current = runtime.now.value ?: return
                if (origin !== player || current.id != selected) return
                if (origin !== exo && fallbackFor != current.id) {
                    fallbackFor = current.id
                    val position = maxOf(current.resumeMs, origin.currentPosition)
                    scope.launch {
                        yield()
                        if (selected == current.id && player === origin) show(current, exo, position)
                    }
                } else runtime.playbackError.value = "Playback stopped. Check the connection or file access."
            }
        }
        exo.addListener(events(exo))
        AudioSessions.id.value = exo.audioSessionId
        scope.launch {
            runtime.now.collect { next ->
                if (selected == next?.id) return@collect
                if (player.isPlaying) sample()
                flushActivity()
                val adopt = next?.mixedFrom?.let { it == selected } == true &&
                    mixPlayer?.currentMediaItem?.mediaId == next?.track?.id
                selected = next?.id
                val wasVideo = activeItem?.video == true
                activeItem = null
                sampler = null
                if (!adopt) discardMix()
                runtime.videoControls = null
                if (next == null) {
                    player.stop()
                    player.clearMediaItems()
                } else {
                    if (adopt) {
                        val incoming = checkNotNull(mixPlayer)
                        mixPlayer = null
                        mixUri = null
                        val outgoing = exo
                        incoming.addListener(events(incoming))
                        exo = incoming
                        player = incoming
                        audioPlayer = incoming
                        outgoing.stop()
                        incoming.setAudioAttributes(musicAudio, true)
                        incoming.volume = runtime.volume.value
                        session?.setPlayer(mediaControls(incoming))
                        AudioSessions.id.value = incoming.audioSessionId
                        outgoing.release()
                    } else {
                        val target = if (next.video || runtime.audioProfile.value?.optBoolean("enabled") == true) {
                            videoPlayer ?: MpvPlayer(this@PlaybackService, dataSource).also {
                                it.addListener(events(it))
                                videoPlayer = it
                            }
                        } else exo
                        (target as? MpvPlayer)?.setAudioProfile(runtime.audioProfile.value)
                        show(next, target, initial = next.video || wasVideo)
                    }
                    activeItem = next
                    val policy = activityPolicy ?: runCatching { AuralisSession(null, null) }
                        .getOrNull()?.also { activityPolicy = it }
                    sampler = policy?.let { PlaybackActivitySampler(next.video, it) }
                    if (player.isPlaying) sample()
                }
            }
        }
        scope.launch {
            var candidate: NativeRuntime.MixCandidate? = null
            var attempted: Long? = null
            var startedAfterSeek = 0L
            while (isActive) {
                delay(200)
                val item = activeItem
                val policy = activityPolicy
                val outgoing = exo
                if (!runtime.autoMix.value || runtime.repeat.value == "one" || item == null || item.video
                    || player !== outgoing || !outgoing.isPlaying || outgoing.playbackParameters.speed != 1f
                    || policy == null || (candidate != null && startedAfterSeek != discontinuity)) {
                    if (mixPlayer != null) discardMix()
                    candidate = null
                    continue
                }
                try {
                    val window = policy.query(json("op" to "auto_mix_window",
                        "duration_ms" to outgoing.duration.coerceAtLeast(0), "position_ms" to outgoing.currentPosition))
                    if (!window.optBoolean("prepare")) {
                        if (mixPlayer != null) discardMix()
                        candidate = null
                        continue
                    }
                    if (candidate?.previous != item.id && attempted != item.id) {
                        val prepared = runtime.prepareMix(item.id)
                        attempted = item.id
                        if (prepared == null) continue
                        if (selected != item.id || player !== outgoing || !runtime.autoMix.value) {
                            TelegramPlayback.discard(prepared.uri)
                            continue
                        }
                        discardMix()
                        candidate = prepared
                        mixUri = prepared.uri
                        startedAfterSeek = discontinuity
                        mixPlayer = openExo(lead = false).apply {
                            volume = 0f
                            setMediaItem(MediaItem.Builder().setUri(prepared.uri).setMediaId(prepared.track.id)
                                .setMediaMetadata(MediaMetadata.Builder().setTitle(prepared.track.title)
                                    .setArtist(prepared.track.artist).build()).build())
                            prepare()
                        }
                    }
                    val span = window.optLong("fade_ms")
                    val prepared = candidate ?: continue
                    val incoming = mixPlayer ?: continue
                    if (span <= 0 || incoming.playbackState != Player.STATE_READY || incoming.duration < 10_000) continue
                    fun valid() = selected == item.id && player === outgoing && mixPlayer === incoming
                        && outgoing.isPlaying && runtime.autoMix.value && runtime.repeat.value != "one"
                        && startedAfterSeek == discontinuity && incoming.playbackState == Player.STATE_READY
                    incoming.play()
                    val start = SystemClock.elapsedRealtime()
                    while (valid()) {
                        val elapsed = SystemClock.elapsedRealtime() - start
                        val gains = policy.query(json("op" to "auto_mix_gains", "elapsed_ms" to elapsed, "span_ms" to span))
                        val volume = runtime.volume.value
                        outgoing.volume = volume * gains.getDouble("outgoing").toFloat()
                        incoming.volume = volume * gains.getDouble("incoming").toFloat()
                        if (elapsed >= span) break
                        delay(30)
                    }
                    val transferred = valid() && runtime.commitMix(prepared, incoming.currentPosition)
                    if (!transferred && mixPlayer === incoming) discardMix()
                    candidate = null
                } catch (error: Exception) {
                    if (error is kotlinx.coroutines.CancellationException) throw error
                    if (mixPlayer != null) discardMix()
                    candidate = null
                }
            }
        }
        scope.launch {
            var ticks = 0
            while (isActive) {
                delay(1000)
                if (player.isPlaying && activeItem?.video == true && runtime.videoAutoSkip.value) {
                    val position = player.currentPosition
                    val segment = skipSegments.firstOrNull {
                        position >= it.optLong("from") && position < it.optLong("at")
                    }
                    val target = segment?.optLong("at") ?: -1L
                    if (target != lastSkip && target <= player.duration && target > position) player.seekTo(target)
                    lastSkip = target
                }
                if (player.isPlaying) sample()
                ticks++
                if (ticks % 5 == 0) flushActivity()
                if (ticks % 10 != 0) continue
                if (player.isPlaying) selected?.let {
                    runtime.bookmark(it, player.currentPosition, player.duration.coerceAtLeast(0))
                }
            }
        }
        scope.launch {
            runtime.audioProfile.collect { profile ->
                videoPlayer?.setAudioProfile(profile)
                val item = activeItem
                if (profile?.optBoolean("enabled") == true && item != null && !item.video &&
                    player === exo && fallbackFor != item.id) {
                    val target = videoPlayer ?: MpvPlayer(this@PlaybackService, dataSource).also {
                        it.addListener(events(it))
                        videoPlayer = it
                    }
                    target.setAudioProfile(profile)
                    show(item.copy(startPaused = !player.playWhenReady), target, player.currentPosition)
                }
            }
        }
        scope.launch { runtime.volume.collect { player.volume = it } }
        scope.launch {
            runtime.videoSurface.collect { surface ->
                player.setVideoSurface(surface?.takeIf { it.isValid && runtime.now.value?.video == true })
            }
        }
    }

    override fun onGetSession(controllerInfo: MediaSession.ControllerInfo): MediaSession? =
        if (controllerInfo.packageName == packageName || controllerInfo.isTrusted) session else null

    override fun onDestroy() {
        sampleBeforeShutdown?.invoke()
        activityPolicy?.close()
        activityPolicy = null
        sampleBeforeShutdown = null
        scope.cancel()
        session?.release()
        session = null
        (application as NativeApplication).runtime.videoControls = null
        videoPlayer?.release()
        videoPlayer = null
        mixPlayer?.release()
        mixPlayer = null
        audioPlayer?.release()
        audioPlayer = null
        AudioSessions.id.value = 0
        super.onDestroy()
    }
}
