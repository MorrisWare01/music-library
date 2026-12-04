import '../engine/playback_engine.dart';
import 'queue.dart';
import 'track.dart';

/// Hysteresis avoids repeatedly starting/stopping a competing network request.
/// Unknown remote headroom is unsafe; paused/local playback needs no bandwidth.
final class PrefetchPolicy {
  PrefetchPolicy({
    this.lowWater = const Duration(seconds: 10),
    this.highWater = const Duration(seconds: 30),
  });

  final Duration lowWater;
  final Duration highWater;
  TrackSource? _source;
  String? _path;
  bool _yielding = true;

  bool shouldYield(PlaybackSnapshot snapshot) {
    final track = snapshot.track;
    if (_path != track?.relativePath.value || _source != track?.source) {
      _path = track?.relativePath.value;
      _source = track?.source;
      _yielding = true;
    }
    if (snapshot.buffering || snapshot.phase == PlaybackPhase.loading) {
      return _yielding = true;
    }
    if (track == null ||
        track.source is LocalSource ||
        snapshot.phase != PlaybackPhase.playing) {
      return _yielding = false;
    }
    final end = snapshot.bufferedUntil;
    if (end == null) return _yielding = true;
    final ahead = end - snapshot.position;
    final duration = snapshot.duration;
    // Near the end, a fully buffered song cannot reach the 30-second threshold.
    final complete =
        duration != null &&
        duration > Duration.zero &&
        end >= duration - const Duration(milliseconds: 250);
    if (complete || ahead >= highWater) return _yielding = false;
    if (ahead <= lowWater) return _yielding = true;
    return _yielding;
  }
}
