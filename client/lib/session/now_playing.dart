import '../domain/queue.dart';
import '../engine/playback_engine.dart';

final class NowPlaying {
  final String id;
  final String title;
  final bool playing;
  final bool loading;
  final Duration position;
  final Duration? duration;

  const NowPlaying({
    required this.id,
    required this.title,
    required this.playing,
    required this.loading,
    required this.position,
    required this.duration,
  });

  bool get keepAlive => playing || loading;
}

String playbackStatusLabel(NowPlaying item) {
  if (item.loading) {
    return '正在缓冲';
  }
  if (item.playing) {
    return '正在播放';
  }
  return '已暂停';
}

NowPlaying? nowPlayingFrom(PlaybackSnapshot snapshot) {
  final track = snapshot.track;
  if (track == null || snapshot.phase == PlaybackPhase.idle) {
    return null;
  }
  final position = snapshot.position < Duration.zero ? Duration.zero : snapshot.position;
  final duration = snapshot.duration;
  return NowPlaying(
    id: track.relativePath.value,
    title: track.name,
    playing: snapshot.phase == PlaybackPhase.playing,
    loading: snapshot.phase == PlaybackPhase.loading,
    position: position,
    duration: duration == null || duration <= Duration.zero ? null : duration,
  );
}

/// Position ticks while playback rate is unchanged stay with the system.
/// A seek, pause, or new track has to be published.
bool shouldPublish(NowPlaying? previous, DateTime? publishedAt, NowPlaying? next, DateTime now) {
  if (previous == null && next == null) {
    return false;
  }
  if (previous == null || next == null) {
    return true;
  }
  if (previous.id != next.id ||
      previous.title != next.title ||
      previous.playing != next.playing ||
      previous.loading != next.loading ||
      previous.duration != next.duration) {
    return true;
  }
  final elapsed = publishedAt == null ? Duration.zero : now.difference(publishedAt);
  final expected = previous.playing ? previous.position + elapsed : previous.position;
  final delta = next.position - expected;
  final drift = delta < Duration.zero ? -delta : delta;
  return drift >= const Duration(milliseconds: 1500);
}

sealed class SessionCommand {
  const SessionCommand();
}

final class SessionPlay extends SessionCommand {
  const SessionPlay();
}

final class SessionPause extends SessionCommand {
  const SessionPause();
}

final class SessionToggle extends SessionCommand {
  const SessionToggle();
}

final class SessionNext extends SessionCommand {
  const SessionNext();
}

final class SessionPrevious extends SessionCommand {
  const SessionPrevious();
}

final class SessionSeek extends SessionCommand {
  final Duration position;
  const SessionSeek(this.position);
}

SessionCommand? sessionCommandFrom(Object? args) {
  if (args is! Map) {
    return null;
  }
  switch (args['kind']) {
    case 'play':
      return const SessionPlay();
    case 'pause':
      return const SessionPause();
    case 'toggle':
      return const SessionToggle();
    case 'next':
      return const SessionNext();
    case 'previous':
      return const SessionPrevious();
    case 'seek':
      final ms = args['positionMs'];
      if (ms is! num || ms.isNaN || ms < 0) {
        return null;
      }
      return SessionSeek(Duration(milliseconds: ms.round()));
    default:
      return null;
  }
}
