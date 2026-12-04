import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Separate from the notification session: focus must be granted before sound.
class AudioFocus {
  AudioFocus({MethodChannel? channel})
    : _channel =
          channel ??
          (!kIsWeb && defaultTargetPlatform == TargetPlatform.android
              ? const MethodChannel('app.music/audio-focus')
              : null);

  final MethodChannel? _channel;
  void Function(String event)? onEvent;

  void start() {
    _channel?.setMethodCallHandler((call) async {
      if (call.method == 'event' && call.arguments is String) {
        onEvent?.call(call.arguments as String);
      }
    });
  }

  Future<bool> request() async {
    if (_channel == null) return true;
    try {
      return await _channel.invokeMethod<bool>('request') == true;
    } on PlatformException {
      return false;
    } on MissingPluginException {
      return false;
    }
  }

  Future<void> abandon() async {
    try {
      await _channel?.invokeMethod<void>('abandon');
    } on PlatformException {
      // The engine can still pause when the platform is shutting down.
    } on MissingPluginException {
      // No native engine attached.
    }
  }

  Future<void> dispose() async {
    onEvent = null;
    await abandon();
    _channel?.setMethodCallHandler(null);
  }
}
