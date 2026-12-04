import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/domain/library_path.dart';
import 'package:music_client/domain/queue.dart';
import 'package:music_client/domain/track.dart';
import 'package:music_client/engine/playback_engine.dart';
import 'package:music_client/session/playback_state.dart';

void main() {
  const first = Track(
    name: 'one',
    relativePath: LibraryPath('one.mp3'),
    source: LocalSource('/one'),
  );
  const second = Track(
    name: 'two',
    relativePath: LibraryPath('two.mp3'),
    source: LocalSource('/two'),
  );
  late ProviderContainer container;
  late PlaybackStateController controller;
  PlaybackState state() => container.read(playbackStateProvider);
  PlaybackSnapshot snap({
    Track? track = first,
    int position = 0,
    PlaybackPhase phase = PlaybackPhase.playing,
  }) => PlaybackSnapshot(
    track: track,
    position: Duration(seconds: position),
    phase: phase,
    duration: const Duration(minutes: 3),
  );

  setUp(() {
    container = ProviderContainer();
    controller = container.read(playbackStateProvider.notifier);
    controller.setQueue(
      const QueueState(
        items: [first, second],
        index: 0,
        phase: PlaybackPhase.playing,
        mode: PlaybackMode.repeatAll,
      ),
    );
  });
  tearDown(() => container.dispose());

  test(
    'snapshot updates progress with track identity without changing the mode',
    () {
      final effects = controller.applySnapshot(snap(position: 1));
      expect(state().position, const Duration(seconds: 1));
      expect(state().positionPath, 'one.mp3');
      expect(state().duration, const Duration(minutes: 3));
      expect(state().queue.mode, PlaybackMode.repeatAll);
      expect(effects.persist, isFalse);
      expect(effects.refreshCache, isTrue);
    },
  );

  test(
    'engine track switch updates index and requests persistence and reveal',
    () {
      final effects = controller.applySnapshot(snap(track: second));
      expect(state().queue.index, 1);
      expect(effects.persist, isTrue);
      expect(effects.revealQueue, isTrue);
      expect(effects.syncTray, isTrue);
    },
  );

  test(
    'phase change requests persistence even when position does not move',
    () {
      final effects = controller.applySnapshot(
        snap(phase: PlaybackPhase.paused),
      );
      expect(state().queue.phase, PlaybackPhase.paused);
      expect(effects.persist, isTrue);
      expect(effects.syncTray, isTrue);
      expect(effects.revealQueue, isFalse);
    },
  );

  test('transient engine loading does not overwrite the queue phase', () {
    controller.applySnapshot(snap(phase: PlaybackPhase.loading));
    expect(state().queue.phase, PlaybackPhase.playing);
  });

  test('large seeks persist while ordinary progress ticks do not', () {
    expect(controller.applySnapshot(snap(position: 1)).persist, isFalse);
    expect(controller.applySnapshot(snap(position: 2)).persist, isFalse);
    expect(controller.applySnapshot(snap(position: 20)).persist, isTrue);
    expect(controller.applySnapshot(snap(position: 3)).persist, isTrue);
  });

  test('trackless snapshot clears progress but preserves the queue', () {
    controller.applySnapshot(snap(position: 30));
    final effects = controller.applySnapshot(snap(track: null));
    expect(state().position, Duration.zero);
    expect(state().duration, isNull);
    expect(state().positionPath, isNull);
    expect(state().queue.current, same(first));
    expect(effects.refreshCache, isFalse);
    expect(effects.syncTray, isTrue);
  });

  test('unknown engine track cannot select a different queue entry', () {
    const unknown = Track(
      name: 'unknown',
      relativePath: LibraryPath('unknown.mp3'),
      source: LocalSource('/unknown'),
    );
    controller.applySnapshot(snap(track: unknown, position: 7));
    expect(state().queue.index, 0);
    expect(state().positionPath, 'unknown.mp3');
  });

  test(
    'replacing queue does not assign old progress to the new current track',
    () {
      controller.applySnapshot(snap(position: 20));
      controller.setQueue(
        const QueueState(
          items: [second],
          index: 0,
          phase: PlaybackPhase.paused,
          mode: PlaybackMode.sequence,
        ),
      );
      expect(state().queue.current, same(second));
      expect(state().positionPath, 'one.mp3');
      expect(state().position, const Duration(seconds: 20));
    },
  );

  test('identical progress snapshots do not notify the UI twice', () {
    var changes = 0;
    container.listen(playbackStateProvider, (_, __) => changes++);
    controller.applySnapshot(snap(position: 1));
    controller.applySnapshot(snap(position: 1));
    expect(changes, 1);
  });

  test('queue commands reuse existing reducers', () {
    controller.dispatch(const Pause());
    expect(state().queue.phase, PlaybackPhase.paused);
    controller.dispatch(const Play());
    expect(state().queue.phase, PlaybackPhase.playing);
    controller.dispatch(const SkipBy(1));
    expect(state().queue.current, same(second));
  });

  test('queue snapshots do not expose caller-owned mutable lists', () {
    final tracks = [first];
    controller.setQueue(
      QueueState(
        items: tracks,
        index: 0,
        phase: PlaybackPhase.paused,
        mode: PlaybackMode.sequence,
      ),
    );
    tracks.clear();
    expect(state().queue.items, hasLength(1));
    expect(() => state().queue.items.clear(), throwsUnsupportedError);
  });
}
