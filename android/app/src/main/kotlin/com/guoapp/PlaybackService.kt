package com.guoapp

import android.app.Notification
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.os.Build
import android.os.Handler
import android.os.IBinder
import android.os.Looper
import android.util.Log

class PlaybackService : Service() {
    companion object {
        const val ACTION_DETACH = "com.guoapp.PLAYBACK_DETACH"
        const val ACTION_SYNC = "com.guoapp.PLAYBACK_SYNC"

        @Volatile
        var running = false
            private set

        @Volatile
        var keepAliveAudioActive = false
            private set
    }

    private var foreground = false
    private val silentPlayer = SilentKeepAlivePlayer { active ->
        keepAliveAudioActive = active
    }

    override fun onBind(intent: Intent?): IBinder? = null

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == ACTION_DETACH) {
            silentPlayer.stop()
            if (foreground) stopForeground(STOP_FOREGROUND_DETACH)
            foreground = false
            running = false
            stopSelf(startId)
            return START_NOT_STICKY
        }
        val notification = MediaControls.notification ?: placeholder()
        foreground = runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
                startForeground(
                    MediaControls.NOTIFICATION_ID,
                    notification,
                    ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK
                )
            } else {
                startForeground(MediaControls.NOTIFICATION_ID, notification)
            }
        }.isSuccess
        val attached = foreground && MediaControls.notification != null
        running = attached
        silentPlayer.sync(attached && MediaControls.keepAliveAudio)
        if (!attached) {
            stopSelf(startId)
        }
        return START_NOT_STICKY
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        super.onTaskRemoved(rootIntent)
        if (MediaControls.remoteActive) return
        silentPlayer.stop()
        stopForeground(STOP_FOREGROUND_REMOVE)
        foreground = false
        running = false
        stopSelf()
    }

    override fun onDestroy() {
        silentPlayer.stop()
        foreground = false
        running = false
        super.onDestroy()
    }

    private fun placeholder(): Notification {
        val builder = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            Notification.Builder(this, MediaControls.CHANNEL_ID)
        } else {
            @Suppress("DEPRECATION")
            Notification.Builder(this)
        }
        return builder.setSmallIcon(R.drawable.ic_pip_play).setContentTitle(applicationInfo.loadLabel(packageManager)).build()
    }
}

private class SilentKeepAlivePlayer(private val onActiveChanged: (Boolean) -> Unit) {
    private val mainHandler = Handler(Looper.getMainLooper())
    private val retryDelaysMs = longArrayOf(2000L, 5000L, 10000L)
    private var track: AudioTrack? = null
    private var enabled = false
    private var attempts = 0
    private val retryTask = Runnable {
        if (enabled) startIfNeeded()
    }

    fun sync(requested: Boolean) {
        enabled = requested
        if (!requested) {
            stop()
            return
        }
        val current = track
        if (current != null &&
            current.state == AudioTrack.STATE_INITIALIZED &&
            current.playState == AudioTrack.PLAYSTATE_PLAYING
        ) {
            onActiveChanged(true)
            return
        }
        if (current != null) releaseTrack()
        attempts = 0
        startIfNeeded()
    }

    private fun startIfNeeded() {
        mainHandler.removeCallbacks(retryTask)
        if (!enabled) return
        var created: AudioTrack? = null
        val result = runCatching {
            val frames = 8000
            val silence = ByteArray(frames * 2)
            val next = AudioTrack.Builder()
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                        .build()
                )
                .setAudioFormat(
                    AudioFormat.Builder()
                        .setSampleRate(8000)
                        .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                        .build()
                )
                .setBufferSizeInBytes(silence.size)
                .setTransferMode(AudioTrack.MODE_STATIC)
                .build()
            created = next
            check(next.write(silence, 0, silence.size) == silence.size)
            check(next.state == AudioTrack.STATE_INITIALIZED)
            check(next.setLoopPoints(0, frames, -1) == AudioTrack.SUCCESS)
            check(next.setVolume(0f) == AudioTrack.SUCCESS)
            next.play()
            track = next
        }
        if (result.isSuccess) {
            attempts = 0
            onActiveChanged(true)
            return
        }
        created?.let {
            runCatching { it.stop() }
            runCatching { it.release() }
        }
        onActiveChanged(false)
        Log.w("PlaybackService", "Silent keepalive track start failed", result.exceptionOrNull())
        if (enabled && attempts < retryDelaysMs.size) {
            val delay = retryDelaysMs[attempts++]
            mainHandler.postDelayed(retryTask, delay)
        }
    }

    fun stop() {
        enabled = false
        attempts = 0
        mainHandler.removeCallbacks(retryTask)
        releaseTrack()
        onActiveChanged(false)
    }

    private fun releaseTrack() {
        val previous = track ?: return
        track = null
        runCatching { previous.stop() }
        runCatching { previous.release() }
    }
}
