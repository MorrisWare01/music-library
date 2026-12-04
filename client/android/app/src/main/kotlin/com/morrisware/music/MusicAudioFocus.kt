package com.morrisware.music

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.content.IntentFilter
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.os.Build
import android.os.Handler
import android.os.Looper
import io.flutter.plugin.common.MethodChannel

/** The only native focus owner. All audio mutations are serialized in Dart. */
class MusicAudioFocus(private val context: Context, private val channel: MethodChannel) {
    private val manager = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private var held = false
    private var registered = false
    private val listener = AudioManager.OnAudioFocusChangeListener { change ->
        val event = when (change) {
            AudioManager.AUDIOFOCUS_GAIN -> "gain"
            AudioManager.AUDIOFOCUS_LOSS -> { held = false; "loss" }
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT -> "transientLoss"
            AudioManager.AUDIOFOCUS_LOSS_TRANSIENT_CAN_DUCK -> "duck"
            else -> null
        }
        if (event != null) channel.invokeMethod("event", event)
    }
    private val request = if (Build.VERSION.SDK_INT >= 26) {
        AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
            .setAudioAttributes(AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_MUSIC).build())
            // Handle ducking ourselves without changing the user's stored volume.
            .setWillPauseWhenDucked(true)
            .setOnAudioFocusChangeListener(listener, Handler(Looper.getMainLooper()))
            .build()
    } else null
    private val noisy = object : BroadcastReceiver() {
        override fun onReceive(context: Context?, intent: Intent?) {
            if (intent?.action == AudioManager.ACTION_AUDIO_BECOMING_NOISY) {
                channel.invokeMethod("event", "noisy")
            }
        }
    }

    @Suppress("DEPRECATION")
    fun request(): Boolean {
        if (held) return true
        val result = if (Build.VERSION.SDK_INT >= 26) manager.requestAudioFocus(request!!)
            else manager.requestAudioFocus(listener, AudioManager.STREAM_MUSIC, AudioManager.AUDIOFOCUS_GAIN)
        held = result == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        if (held && !registered) {
            val filter = IntentFilter(AudioManager.ACTION_AUDIO_BECOMING_NOISY)
            if (Build.VERSION.SDK_INT >= 33) context.registerReceiver(noisy, filter, Context.RECEIVER_NOT_EXPORTED)
            else context.registerReceiver(noisy, filter)
            registered = true
        }
        return held
    }

    @Suppress("DEPRECATION")
    fun abandon() {
        // Abandon even during transient loss to cancel a pending gain callback.
        if (Build.VERSION.SDK_INT >= 26) manager.abandonAudioFocusRequest(request!!)
        else manager.abandonAudioFocus(listener)
        held = false
        if (registered) {
            context.unregisterReceiver(noisy)
            registered = false
        }
    }
}
