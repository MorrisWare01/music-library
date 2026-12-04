package com.morrisware.music

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.Service
import android.content.Intent
import android.content.pm.ServiceInfo
import android.media.MediaMetadata
import android.media.session.MediaSession
import android.media.session.PlaybackState
import android.os.Build
import android.os.IBinder
import android.os.PowerManager
import android.os.SystemClock
import io.flutter.plugin.common.MethodChannel

/** Owns system controls, not the audio engine: all commands return to Dart. */
class MusicPlaybackService : Service() {
    companion object {
        const val PREPARE_FOCUS = "com.morrisware.music.PREPARE_FOCUS"
        val focusRequests = mutableListOf<(Boolean) -> Unit>()
        const val PUBLISH = "com.morrisware.music.PUBLISH_PLAYBACK"
        private const val CHANNEL = "music_playback"
        private const val NOTIFICATION_ID = 1001
        var commandChannel: MethodChannel? = null
    }

    private lateinit var session: MediaSession
    private lateinit var wakeLock: PowerManager.WakeLock
    private var foreground = false
    private var playing = false
    private var loading = false
    private var lastPublished: Intent? = null
    private val handler = android.os.Handler(android.os.Looper.getMainLooper())
    // Keep paused controls available while the user switches between players.
    // Do not hold a wake lock or keep an idle foreground service indefinitely.
    private val leavePausedForeground = Runnable {
        if (foreground && !playing && !loading) {
            stopForeground(STOP_FOREGROUND_DETACH)
            foreground = false
        }
    }

    override fun onCreate() {
        super.onCreate()
        if (Build.VERSION.SDK_INT >= 26) {
            getSystemService(NotificationManager::class.java).createNotificationChannel(
                NotificationChannel(CHANNEL, "音乐播放", NotificationManager.IMPORTANCE_LOW).apply {
                    description = "通知栏和锁屏播放控制"
                    setSound(null, null)
                    setShowBadge(false)
                }
            )
        }
        wakeLock = (getSystemService(POWER_SERVICE) as PowerManager)
            .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "$packageName:playback")
            .apply { setReferenceCounted(false) }
        session = MediaSession(this, "MusicPlayback").apply {
            setCallback(object : MediaSession.Callback() {
                override fun onPlay() = command("play")
                override fun onPause() = command("pause")
                override fun onSkipToNext() = command("next")
                override fun onSkipToPrevious() = command("previous")
                override fun onSeekTo(pos: Long) = command("seek", pos.coerceAtLeast(0))
                override fun onStop() = command("pause")
            })
            isActive = true
        }
    }

    private fun command(kind: String, position: Long? = null) {
        val arguments = mutableMapOf<String, Any>("kind" to kind)
        if (position != null) arguments["positionMs"] = position
        commandChannel?.invokeMethod("command", arguments)
    }

    override fun onStartCommand(intent: Intent?, flags: Int, startId: Int): Int {
        if (intent?.action == PREPARE_FOCUS) {
            // Establish foreground eligibility before requesting focus on API 35+.
            // A normal engine snapshot replaces this short-lived placeholder.
            val preparing = lastPublished ?: Intent().putExtra("title", "音乐库")
                .putExtra("status", "准备播放")
            promote(notification(preparing))
            val pending = focusRequests.toList()
            focusRequests.clear()
            pending.forEach { it(true) }
            // Denial may produce no new player event. Do not leave a placeholder
            // service foreground indefinitely when no playback was started.
            handler.removeCallbacks(leavePausedForeground)
            handler.postDelayed({
                if (foreground && !playing && !loading) {
                    if (wakeLock.isHeld) wakeLock.release()
                    leavePausedForeground.run()
                }
            }, 3000)
            return START_NOT_STICKY
        }
        if (intent?.action != PUBLISH) {
            when (intent?.action) {
                "play", "pause", "next", "previous" -> command(intent.action!!)
            }
            return START_NOT_STICKY
        }
        lastPublished = intent
        playing = intent.getBooleanExtra("playing", false)
        loading = intent.getBooleanExtra("loading", false)
        val keepAlive = intent.getBooleanExtra("keepAlive", false)
        val duration = intent.getLongExtra("durationMs", 0).coerceAtLeast(0)
        session.setMetadata(MediaMetadata.Builder()
            .putString(MediaMetadata.METADATA_KEY_MEDIA_ID, intent.getStringExtra("id"))
            .putString(MediaMetadata.METADATA_KEY_TITLE, intent.getStringExtra("title"))
            .putLong(MediaMetadata.METADATA_KEY_DURATION, duration)
            .build())
        session.setPlaybackState(PlaybackState.Builder()
            .setActions(PlaybackState.ACTION_PLAY or PlaybackState.ACTION_PAUSE or
                PlaybackState.ACTION_PLAY_PAUSE or PlaybackState.ACTION_SKIP_TO_NEXT or
                PlaybackState.ACTION_SKIP_TO_PREVIOUS or PlaybackState.ACTION_SEEK_TO)
            .setState(
                when {
                    loading -> PlaybackState.STATE_BUFFERING
                    playing -> PlaybackState.STATE_PLAYING
                    else -> PlaybackState.STATE_PAUSED
                },
                intent.getLongExtra("positionMs", 0).coerceAtLeast(0),
                if (playing) 1f else 0f,
                SystemClock.elapsedRealtime()
            ).build())
        val notification = notification(intent)
        // A real snapshot also supersedes the focus-preparation timeout.
        handler.removeCallbacksAndMessages(null)
        if (keepAlive) {
            promote(notification)
        } else {
            if (wakeLock.isHeld) wakeLock.release()
            // Immediate demotion allows the background service to be reclaimed
            // as soon as another player takes focus, losing our paused controls.
            // Retain the existing foreground session for a bounded grace period;
            // never promote a previously idle service just to show paused media.
            if (foreground) {
                handler.postDelayed(leavePausedForeground, 5 * 60 * 1000L)
            }
            getSystemService(NotificationManager::class.java).notify(NOTIFICATION_ID, notification)
        }
        return START_NOT_STICKY
    }

    private fun promote(notification: Notification) {
        // Also satisfies every startForegroundService() request, including focus
        // preparation while the Activity is already in the background.
        if (Build.VERSION.SDK_INT >= 29) {
            startForeground(NOTIFICATION_ID, notification, ServiceInfo.FOREGROUND_SERVICE_TYPE_MEDIA_PLAYBACK)
        } else {
            startForeground(NOTIFICATION_ID, notification)
        }
        foreground = true
        if (!wakeLock.isHeld) wakeLock.acquire()
    }

    private fun action(kind: String, label: String, icon: Int): Notification.Action {
        val pending = PendingIntent.getService(this, 0,
            Intent(this, MusicPlaybackService::class.java).setAction(kind),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        return Notification.Action.Builder(icon, label, pending).build()
    }

    private fun notification(intent: Intent): Notification {
        val open = PendingIntent.getActivity(this, 0,
            Intent(this, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP),
            PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        val builder = if (Build.VERSION.SDK_INT >= 26) Notification.Builder(this, CHANNEL)
            else Notification.Builder(this)
        return builder
            .setSmallIcon(R.drawable.ic_music_notification)
            .setContentTitle(intent.getStringExtra("title"))
            .setContentText(intent.getStringExtra("status"))
            .setContentIntent(open)
            .setVisibility(Notification.VISIBILITY_PUBLIC)
            .setOnlyAlertOnce(true)
            .setShowWhen(false)
            .setOngoing(playing || loading)
            .setCategory(Notification.CATEGORY_TRANSPORT)
            .addAction(action("previous", "上一首", android.R.drawable.ic_media_previous))
            .addAction(if (playing || loading) action("pause", "暂停", android.R.drawable.ic_media_pause)
                else action("play", "播放", android.R.drawable.ic_media_play))
            .addAction(action("next", "下一首", android.R.drawable.ic_media_next))
            .setStyle(Notification.MediaStyle().setMediaSession(session.sessionToken)
                .setShowActionsInCompactView(0, 1, 2))
            .build()
    }

    override fun onTaskRemoved(rootIntent: Intent?) {
        // FlutterActivity destroys its engine with the task. Do not send a
        // pause command here: its final snapshot could recreate this service.
        stopSelf()
    }

    override fun onDestroy() {
        handler.removeCallbacksAndMessages(null)
        session.isActive = false
        session.release()
        if (wakeLock.isHeld) wakeLock.release()
        stopForeground(STOP_FOREGROUND_REMOVE)
        getSystemService(NotificationManager::class.java).cancel(NOTIFICATION_ID)
        super.onDestroy()
    }

    override fun onBind(intent: Intent?): IBinder? = null
}
