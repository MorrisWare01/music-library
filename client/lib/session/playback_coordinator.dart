import 'dart:async';

import '../engine/playback_engine.dart';
import 'now_playing.dart';
import 'playback_session.dart';

/// Owns the engine subscription and system session boundary, without depending
/// on widgets, queue reducers, storage, or platform-specific player internals.
class PlaybackCoordinator {
  PlaybackCoordinator({required this.engine, required this.session});

  final PlaybackEngine engine;
  final PlaybackSession session;
  StreamSubscription<PlaybackSnapshot>? _subscription;
  Future<SessionPermission>? _starting;
  Future<void>? _closing;
  Future<void>? _syncing;
  PlaybackSnapshot? _latest;
  bool _closed = false;
  void Function(Object, StackTrace)? _onError;

  Future<SessionPermission> start({
    required void Function(PlaybackSnapshot) onSnapshot,
    required void Function(SessionCommand) onCommand,
    void Function(Object, StackTrace)? onError,
  }) {
    if (_closed) throw StateError('Playback coordinator is closed');
    if (_starting != null) return _starting!;
    _onError = onError;
    _subscription = engine.snapshots.listen((snapshot) {
      if (_closed) return;
      onSnapshot(snapshot);
      _latest = snapshot;
      _syncing ??= _drainSnapshots();
    }, onError: (Object error, StackTrace stack) => _report(error, stack));
    // Future.sync also observes a synchronous exception from a plugin bridge.
    return _starting =
        Future.sync(
          () => session.start((command) {
            if (!_closed) onCommand(command);
          }),
        ).catchError((Object error, StackTrace stack) {
          _report(error, stack);
          return SessionPermission.unavailable;
        });
  }

  void _report(Object error, StackTrace stack) {
    if (!_closed) _onError?.call(error, stack);
  }

  Future<void> _drainSnapshots() async {
    // Yield so _syncing has been assigned before draining, including when sync
    // throws synchronously. Keep only the latest pending progress snapshot.
    await Future<void>.value();
    try {
      while (!_closed && _latest != null) {
        final snapshot = _latest!;
        _latest = null;
        try {
          await session.sync(snapshot);
        } catch (error, stack) {
          _report(error, stack);
        }
      }
    } finally {
      _syncing = null;
    }
  }

  /// Hot restart detaches Dart callbacks but preserves the existing native
  /// release strategy. Normal shutdown always attempts both resource releases.
  Future<void> close({bool preserveNativeResources = false}) {
    if (_closing != null) return _closing!;
    _closed = true;
    _latest = null;
    return _closing = _close(preserveNativeResources);
  }

  Future<void> _close(bool preserveNativeResources) async {
    try {
      await _subscription?.cancel();
    } finally {
      _subscription = null;
      if (!preserveNativeResources) {
        try {
          // Do not race session release against an in-flight start or sync.
          await _starting;
          await _syncing;
        } finally {
          try {
            await session.dispose();
          } finally {
            await engine.dispose();
          }
        }
      }
    }
  }
}
