import 'library_path.dart';
import 'track.dart';

enum PlaybackPhase { idle, loading, playing, paused }

enum PlaybackMode { sequence, repeatAll, repeatOne, shuffle }

final class QueueState {
  final List<Track> items;
  final int index;
  final PlaybackPhase phase;
  final PlaybackMode mode;

  const QueueState({
    required this.items,
    required this.index,
    required this.phase,
    required this.mode,
  });

  static const empty = QueueState(
    items: [],
    index: 0,
    phase: PlaybackPhase.idle,
    mode: PlaybackMode.sequence,
  );

  Track? get current {
    if (index < 0 || index >= items.length) {
      return null;
    }
    return items[index];
  }
}

sealed class QueueCommand {
  const QueueCommand();
}

final class Play extends QueueCommand {
  const Play();
}

final class Pause extends QueueCommand {
  const Pause();
}

final class SkipBy extends QueueCommand {
  final int delta;
  const SkipBy(this.delta);
}

final class ReplaceQueue extends QueueCommand {
  final List<Track> items;
  final int index;
  const ReplaceQueue(this.items, this.index);
}

final class Retarget extends QueueCommand {
  final LibraryPath relativePath;
  final TrackSource source;
  const Retarget(this.relativePath, this.source);
}

final class CyclePlaybackMode extends QueueCommand {
  const CyclePlaybackMode();
}

final class SetPlaybackMode extends QueueCommand {
  final PlaybackMode mode;
  const SetPlaybackMode(this.mode);
}

PlaybackMode cyclePlaybackMode(PlaybackMode mode) {
  return switch (mode) {
    PlaybackMode.sequence => PlaybackMode.repeatAll,
    PlaybackMode.repeatAll => PlaybackMode.repeatOne,
    PlaybackMode.repeatOne => PlaybackMode.shuffle,
    PlaybackMode.shuffle => PlaybackMode.sequence,
  };
}

PlaybackMode playbackModeFromName(String? raw) {
  for (final mode in PlaybackMode.values) {
    if (mode.name == raw) {
      return mode;
    }
  }
  return PlaybackMode.sequence;
}

String playbackModeLabel(PlaybackMode mode) {
  return switch (mode) {
    PlaybackMode.sequence => '顺序播放',
    PlaybackMode.repeatAll => '列表循环',
    PlaybackMode.repeatOne => '单曲循环',
    PlaybackMode.shuffle => '随机播放',
  };
}

/// Index after the current track finishes. Null means playback stops.
int? indexAfterTrackEnded(PlaybackMode mode, int index, int length, int randomIndex) {
  if (length <= 0) {
    return null;
  }
  switch (mode) {
    case PlaybackMode.sequence:
      if (index + 1 >= length) {
        return null;
      }
      return index + 1;
    case PlaybackMode.repeatAll:
      return (index + 1) % length;
    case PlaybackMode.repeatOne:
      return clampIndex(index, length);
    case PlaybackMode.shuffle:
      if (length == 1) {
        return 0;
      }
      final wrapped = randomIndex.abs() % length;
      if (wrapped == clampIndex(index, length)) {
        return (wrapped + 1) % length;
      }
      return wrapped;
  }
}

int clampIndex(int index, int length) {
  if (length <= 0) {
    return 0;
  }
  if (index < 0) {
    return 0;
  }
  if (index >= length) {
    return length - 1;
  }
  return index;
}

/// Plays [index] within the current queue. An empty queue stays idle.
QueueState playQueueIndex(QueueState state, int index) {
  if (state.items.isEmpty) {
    return state;
  }
  final jumped = reduceQueue(state, SkipBy(index - state.index));
  return reduceQueue(jumped, const Play());
}

QueueState reduceQueue(QueueState state, QueueCommand command) {
  switch (command) {
    case Play():
      if (state.items.isEmpty) {
        return _kept(state, items: const [], index: 0, phase: PlaybackPhase.idle);
      }
      return _kept(
        state,
        index: clampIndex(state.index, state.items.length),
        phase: PlaybackPhase.playing,
      );
    case Pause():
      if (state.items.isEmpty || state.phase == PlaybackPhase.idle) {
        return state.items.isEmpty ? _kept(state, items: const [], index: 0, phase: PlaybackPhase.idle) : state;
      }
      if (state.phase == PlaybackPhase.playing || state.phase == PlaybackPhase.loading) {
        return _kept(state, phase: PlaybackPhase.paused);
      }
      return state;
    case SkipBy(:final delta):
      if (state.items.isEmpty) {
        return state;
      }
      return _kept(state, index: clampIndex(state.index + delta, state.items.length));
    case ReplaceQueue(:final items, :final index):
      if (items.isEmpty) {
        return _kept(state, items: const [], index: 0, phase: PlaybackPhase.idle);
      }
      return _kept(
        state,
        items: List.unmodifiable(items),
        index: clampIndex(index, items.length),
        phase: PlaybackPhase.loading,
      );
    case Retarget(:final relativePath, :final source):
      return _kept(
        state,
        items: List.unmodifiable([
          for (final track in state.items)
            if (track.relativePath.value == relativePath.value) track.withSource(source) else track,
        ]),
      );
    case CyclePlaybackMode():
      return _kept(state, mode: cyclePlaybackMode(state.mode));
    case SetPlaybackMode(:final mode):
      return _kept(state, mode: mode);
  }
}

QueueState _kept(
  QueueState state, {
  List<Track>? items,
  int? index,
  PlaybackPhase? phase,
  PlaybackMode? mode,
}) {
  return QueueState(
    items: items ?? state.items,
    index: index ?? state.index,
    phase: phase ?? state.phase,
    mode: mode ?? state.mode,
  );
}

/// Rebuilds [items] while keeping the current track when possible.
QueueState resyncQueueItems(QueueState state, List<Track> items) {
  if (items.isEmpty) {
    return QueueState(
      items: const [],
      index: 0,
      phase: PlaybackPhase.idle,
      mode: state.mode,
    );
  }
  final current = state.current?.relativePath.value;
  var index = clampIndex(state.index, items.length);
  if (current != null) {
    final found = items.indexWhere(
      (track) => track.relativePath.value == current,
    );
    if (found >= 0) {
      index = found;
    }
  }
  return QueueState(
    items: List.unmodifiable(items),
    index: index,
    phase: state.phase,
    mode: state.mode,
  );
}
