package com.morrisware.music

import android.content.Context
import android.content.Intent
import android.os.Build
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.MethodChannel

/** Bridges the existing Dart playback session to Android's media session. */
class MusicPlaybackPlugin : FlutterPlugin {
    private lateinit var context: Context
    private lateinit var channel: MethodChannel
    private lateinit var focusChannel: MethodChannel
    private lateinit var focus: MusicAudioFocus

    override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        context = binding.applicationContext
        channel = MethodChannel(binding.binaryMessenger, "app.music/session")
        MusicPlaybackService.commandChannel = channel
        focusChannel = MethodChannel(binding.binaryMessenger, "app.music/audio-focus")
        focus = MusicAudioFocus(context, focusChannel)
        focusChannel.setMethodCallHandler { call, result ->
            when (call.method) {
                "request" -> {
                    // Android 15+ requires a foreground app or service BEFORE
                    // requesting focus, including playback from the lock screen.
                    MusicPlaybackService.focusRequests.add { active ->
                        try { result.success(active && focus.request()) }
                        catch (error: RuntimeException) {
                            result.error("audio_focus", error.message, null)
                        }
                    }
                    try {
                        val intent = Intent(context, MusicPlaybackService::class.java)
                            .setAction(MusicPlaybackService.PREPARE_FOCUS)
                        if (Build.VERSION.SDK_INT >= 26) context.startForegroundService(intent)
                        else context.startService(intent)
                    } catch (error: RuntimeException) {
                        MusicPlaybackService.focusRequests.removeLastOrNull()
                        result.error("audio_focus", error.message, null)
                    }
                }
                "abandon" -> { focus.abandon(); result.success(null) }
                else -> result.notImplemented()
            }
        }
        channel.setMethodCallHandler { call, result ->
            when (call.method) {
                // MediaSession notifications are exempt from Android 13's
                // POST_NOTIFICATIONS permission. No general notification prompt is needed.
                "requestPermission" -> result.success(true)
                "publish" -> {
                    val intent = Intent(context, MusicPlaybackService::class.java).apply {
                        action = MusicPlaybackService.PUBLISH
                        putExtra("id", call.argument<String>("id") ?: "")
                        putExtra("title", call.argument<String>("title") ?: "音乐库")
                        putExtra("status", call.argument<String>("status") ?: "")
                        putExtra("playing", call.argument<Boolean>("playing") ?: false)
                        putExtra("loading", call.argument<Boolean>("loading") ?: false)
                        putExtra("keepAlive", call.argument<Boolean>("keepAlive") ?: false)
                        putExtra("positionMs", call.argument<Number>("positionMs")?.toLong() ?: 0L)
                        putExtra("durationMs", call.argument<Number>("durationMs")?.toLong() ?: 0L)
                    }
                    try {
                        if (Build.VERSION.SDK_INT >= 26 && intent.getBooleanExtra("keepAlive", false)) {
                            context.startForegroundService(intent)
                        } else {
                            context.startService(intent)
                        }
                        result.success(null)
                    } catch (error: RuntimeException) {
                        result.error("playback_service", error.message, null)
                    }
                }
                "clear" -> {
                    context.stopService(Intent(context, MusicPlaybackService::class.java))
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
        focusChannel.setMethodCallHandler(null)
        focus.abandon()
        // Resolve requests whose service has not started yet.
        MusicPlaybackService.focusRequests.toList().also {
            MusicPlaybackService.focusRequests.clear()
        }.forEach { it(false) }
        focus.abandon()
        channel.setMethodCallHandler(null)
        if (MusicPlaybackService.commandChannel === channel) {
            MusicPlaybackService.commandChannel = null
            context.stopService(Intent(context, MusicPlaybackService::class.java))
        }
    }
}
