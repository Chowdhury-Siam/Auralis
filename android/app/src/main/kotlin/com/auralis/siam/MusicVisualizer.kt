package com.auralis.siam

import android.Manifest
import android.app.Activity
import android.content.pm.PackageManager
import android.media.AudioManager
import android.media.audiofx.Visualizer
import android.os.Build
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel

/** Output waveform only. Never creates AudioRecord or opens a microphone. */
class MusicVisualizer(private val activity: Activity, messenger: BinaryMessenger) {
    private val channel = MethodChannel(messenger, "app.auralis/visualizer")
    private var visualizer: Visualizer? = null
    private var waveform = ByteArray(0)
    private var pending: MethodChannel.Result? = null
    private var foreground = true
    private var requested = false
    private var requestedSession = 0

    init {
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                "prepareMusicSession" -> {
                    try {
                        result.success(musicSession(activity))
                    } catch (_: Exception) {
                        result.success(null)
                    }
                }
                "start" -> {
                    requestedSession = call.argument<Int>("sessionId")
                        ?.takeIf { it > 0 && it == musicSessionId } ?: 0
                    requested = true
                    if (pending != null) {
                        result.error("busy", "Audio permission is already being requested.", null)
                    } else if (Build.VERSION.SDK_INT >= 23 &&
                        activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
                        pending = result
                        activity.requestPermissions(arrayOf(Manifest.permission.RECORD_AUDIO), REQUEST)
                    } else start(result)
                }
                "read" -> {
                    val effect = visualizer
                    if (effect == null) result.success(null)
                    else try {
                        // MethodChannel encodes the reply before the next call on this thread.
                        if (effect.getWaveForm(waveform) != Visualizer.SUCCESS) {
                            result.error("capture", "The device could not provide output audio.", null)
                        } else result.success(mapOf("samples" to waveform, "rate" to effect.samplingRate / 1000))
                    } catch (_: Exception) {
                        stop()
                        result.error("capture", "Output audio analysis stopped.", null)
                    }
                }
                "stop" -> { stop(); result.success(null) }
                else -> result.notImplemented()
            }
        }
    }

    private fun start(result: MethodChannel.Result) {
        stop()
        // Permission results can arrive after the user has backgrounded the
        // activity. Dart will explicitly start again when its view resumes.
        if (!foreground) { result.success(null); return }
        try {
            // Keep the output-mix path available when the device cannot
            // attach or enable an effect on the isolated music session.
            visualizer = if (requestedSession == 0) {
                openEffect(0)
            } else try {
                openEffect(requestedSession)
            } catch (_: Exception) {
                openEffect(0)
            }
            result.success(null)
        } catch (_: Exception) {
            stop()
            result.error("unavailable", "This device does not allow output-audio visualization.", null)
        }
    }

    private fun openEffect(session: Int): Visualizer {
        val effect = Visualizer(session)
        try {
            val size = minOf(1024, Visualizer.getCaptureSizeRange()[1])
            check(effect.setCaptureSize(size) == Visualizer.SUCCESS)
            if (waveform.size != size) waveform = ByteArray(size)
            check(effect.setScalingMode(Visualizer.SCALING_MODE_AS_PLAYED) == Visualizer.SUCCESS)
            check(effect.setEnabled(true) == Visualizer.SUCCESS)
            return effect
        } catch (error: Exception) {
            try { effect.release() } catch (_: Exception) {}
            throw error
        }
    }

    fun onPermissionsResult(requestCode: Int): Boolean {
        if (requestCode != REQUEST) return false
        val result = pending
        pending = null
        if (result != null) {
            if (Build.VERSION.SDK_INT < 23 ||
                activity.checkSelfPermission(Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) {
                if (requested && foreground) start(result)
                else result.success(null)
            }
            else result.error("permission", "Audio-analysis permission was not granted. Lyrics and playback are unchanged.", null)
        }
        return true
    }

    fun stop() {
        requested = false
        try { visualizer?.release() } catch (_: Exception) {}
        visualizer = null
    }

    fun pause() {
        foreground = false
        stop()
    }

    fun resume() { foreground = true }

    fun close() {
        pending?.error("closed", "The visualizer was closed.", null)
        pending = null
        stop()
        channel.setMethodCallHandler(null)
    }

    companion object {
        private const val REQUEST = 4190
        private var musicSessionId = 0

        private fun musicSession(activity: Activity): Int? {
            if (musicSessionId <= 0) {
                val manager = activity.getSystemService(AudioManager::class.java) ?: return null
                musicSessionId = manager.generateAudioSessionId()
            }
            return musicSessionId.takeIf { it > 0 }
        }
    }
}
