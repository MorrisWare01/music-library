import '../domain/queue.dart';
import '../domain/track.dart';

final class PlaybackSnapshot {
  final PlaybackPhase phase;
  final Track? track;
  final Duration position;
  final Duration? duration;
  final bool buffering;

  /// Absolute media position up to which data is buffered, when known.
  final Duration? bufferedUntil;

  const PlaybackSnapshot({
    required this.phase,
    required this.track,
    required this.position,
    this.duration,
    this.buffering = false,
    this.bufferedUntil,
  });
}

/// Optional capability for accepting completed background downloads without
/// replacing the active media or moving the engine's queue index.
abstract interface class PlaybackSourceCache {
  Future<void> cacheTrack(String libraryKey, String filePath);
}

abstract class PlaybackEngine {
  Future<void> setQueue(List<Track> tracks, int index);
  Future<void> setPlaybackMode(PlaybackMode mode);
  Future<void> play();
  Future<void> pause();
  Future<void> seek(Duration position);
  Future<void> skipBy(int delta);
  double get volume;
  Future<void> setVolume(double percent);
  Stream<PlaybackSnapshot> get snapshots;
  Future<void> dispose();
}
