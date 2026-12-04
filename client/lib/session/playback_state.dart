import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../domain/queue.dart';
import '../engine/playback_engine.dart';

class PlaybackState {
  const PlaybackState({
    this.queue = QueueState.empty,
    this.position = Duration.zero,
    this.duration,
    this.positionPath,
  });

  final QueueState queue;
  final Duration position;
  final Duration? duration;

  /// Identifies which track owns the progress, including while changing queues.
  final String? positionPath;
}

class PlaybackSnapshotEffects {
  const PlaybackSnapshotEffects({
    this.persist = false,
    this.revealQueue = false,
    this.syncTray = false,
    this.refreshCache = false,
  });
  final bool persist;
  final bool revealQueue;
  final bool syncTray;
  final bool refreshCache;
}

final playbackStateProvider =
    NotifierProvider<PlaybackStateController, PlaybackState>(
      PlaybackStateController.new,
    );

/// Pure playback state; engine/session IO remains in the coordinator and app
/// orchestration layer. The application scope owns this state, not a page.
class PlaybackStateController extends Notifier<PlaybackState> {
  @override
  PlaybackState build() => const PlaybackState();

  void setQueue(QueueState queue) {
    state = PlaybackState(
      queue: QueueState(
        items: List.unmodifiable(queue.items),
        index: queue.index,
        phase: queue.phase,
        mode: queue.mode,
      ),
      position: state.position,
      duration: state.duration,
      positionPath: state.positionPath,
    );
  }

  void dispatch(QueueCommand command) =>
      setQueue(reduceQueue(state.queue, command));

  PlaybackSnapshotEffects applySnapshot(PlaybackSnapshot snapshot) {
    final previous = state;
    final track = snapshot.track;
    if (track == null) {
      if (previous.position != Duration.zero ||
          previous.duration != null ||
          previous.positionPath != null) {
        state = PlaybackState(queue: previous.queue);
      }
      return const PlaybackSnapshotEffects(syncTray: true);
    }
    final queue = previous.queue;
    final index = queue.items.indexWhere(
      (item) => item.relativePath.value == track.relativePath.value,
    );
    final indexChanged = index >= 0 && index != queue.index;
    var next = indexChanged
        ? reduceQueue(queue, SkipBy(index - queue.index))
        : queue;
    if (snapshot.phase != next.phase &&
        next.items.isNotEmpty &&
        snapshot.phase != PlaybackPhase.loading) {
      next = QueueState(
        items: next.items,
        index: next.index,
        phase: snapshot.phase,
        mode: next.mode,
      );
    }
    final phaseChanged = next.phase != queue.phase;
    final seeked =
        (snapshot.position - previous.position).abs() >
        const Duration(seconds: 2);
    if (!identical(next, queue) ||
        previous.position != snapshot.position ||
        previous.duration != snapshot.duration ||
        previous.positionPath != track.relativePath.value) {
      state = PlaybackState(
        queue: next,
        position: snapshot.position,
        duration: snapshot.duration,
        positionPath: track.relativePath.value,
      );
    }
    return PlaybackSnapshotEffects(
      persist: indexChanged || phaseChanged || seeked,
      revealQueue: indexChanged,
      syncTray:
          indexChanged || phaseChanged || queue.current?.name != track.name,
      refreshCache: true,
    );
  }
}
