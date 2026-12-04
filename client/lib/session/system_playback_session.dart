import 'package:flutter/services.dart';

import '../engine/playback_engine.dart';
import 'now_playing.dart';
import 'playback_session.dart';

const playbackSessionChannel = MethodChannel('app.music/session');

final class SystemPlaybackSession implements PlaybackSession {
  SystemPlaybackSession({MethodChannel? channel}) : _channel = channel ?? playbackSessionChannel;

  final MethodChannel _channel;
  void Function(SessionCommand command)? _onCommand;
  Future<SessionPermission>? _starting;
  SessionPermission _permission = SessionPermission.unavailable;
  bool _ready = false;
  bool _closed = false;
  NowPlaying? _published;
  DateTime? _publishedAt;
  Future<void> _chain = Future<void>.value();

  @override
  Future<SessionPermission> start(void Function(SessionCommand command) onCommand) {
    _onCommand = onCommand;
    return _starting ??= _start();
  }

  Future<SessionPermission> _start() async {
    _channel.setMethodCallHandler((call) async {
      if (_closed || call.method != 'command') {
        return;
      }
      final command = sessionCommandFrom(call.arguments);
      if (command != null) {
        _onCommand?.call(command);
      }
    });
    try {
      final granted = await _channel.invokeMethod<bool>('requestPermission');
      if (granted == null) {
        _permission = SessionPermission.unavailable;
      } else {
        _permission = granted ? SessionPermission.granted : SessionPermission.denied;
      }
    } on MissingPluginException {
      _permission = SessionPermission.unavailable;
    } on PlatformException {
      _permission = SessionPermission.unavailable;
    }
    _ready = _permission != SessionPermission.unavailable;
    return _permission;
  }

  @override
  Future<void> sync(PlaybackSnapshot snapshot) {
    if (_closed) {
      return Future<void>.value();
    }
    final now = DateTime.now();
    final next = nowPlayingFrom(snapshot);
    if (!shouldPublish(_published, _publishedAt, next, now)) {
      return Future<void>.value();
    }
    _published = next;
    _publishedAt = now;
    _chain = _chain.then((_) => _send(next));
    return _chain;
  }

  Future<void> _send(NowPlaying? next) async {
    final starting = _starting;
    if (starting != null) {
      await starting;
    }
    if (_closed || !_ready) {
      return;
    }
    try {
      if (next == null) {
        await _channel.invokeMethod<void>('clear');
        return;
      }
      await _channel.invokeMethod<void>('publish', {
        'id': next.id,
        'title': next.title,
        'status': playbackStatusLabel(next),
        'playing': next.playing,
        'loading': next.loading,
        'keepAlive': next.keepAlive,
        'positionMs': next.position.inMilliseconds,
        if (next.duration != null) 'durationMs': next.duration!.inMilliseconds,
      });
    } on MissingPluginException {
      _ready = false;
    } on PlatformException {
      // A failed service start/update is not a published state. Allow the next
      // engine snapshot to retry instead of suppressing it as an ordinary tick.
      // Do not invalidate a newer snapshot already queued behind this one.
      if (identical(_published, next)) {
        _published = null;
        _publishedAt = null;
      }
    }
  }

  @override
  Future<void> dispose() async {
    _closed = true;
    _onCommand = null;
    try {
      await _chain;
    } catch (_) {}
    if (_ready) {
      try {
        await _channel.invokeMethod<void>('clear');
      } on PlatformException {
        // Already gone.
      } on MissingPluginException {
        // Already gone.
      }
    }
    _channel.setMethodCallHandler(null);
  }
}
