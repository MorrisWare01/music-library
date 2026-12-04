import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/domain/library_path.dart';
import 'package:music_client/domain/queue.dart';
import 'package:music_client/domain/track.dart';

void main() {
  test('reducer plays, pauses, skips, and replaces without reordering', () {
    final a = track('a.mp3');
    final b = track('b.mp3');
    final c = track('dir/c.wav');
    final input = [a, b, c];

    expectQueue(reduceQueue(QueueState.empty, const Play()), const [], 0, PlaybackPhase.idle);
    expectQueue(reduceQueue(QueueState.empty, const Pause()), const [], 0, PlaybackPhase.idle);
    expectQueue(reduceQueue(QueueState.empty, const SkipBy(1)), const [], 0, PlaybackPhase.idle);

    final replaced = reduceQueue(QueueState.empty, ReplaceQueue(input, 1));
    input.clear();
    expectQueue(replaced, const ['a.mp3', 'b.mp3', 'c.wav'], 1, PlaybackPhase.loading);

    final playing = reduceQueue(replaced, const Play());
    expectQueue(playing, const ['a.mp3', 'b.mp3', 'c.wav'], 1, PlaybackPhase.playing);
    expectQueue(reduceQueue(playing, const Play()), const ['a.mp3', 'b.mp3', 'c.wav'], 1, PlaybackPhase.playing);

    final paused = reduceQueue(playing, const Pause());
    expectQueue(paused, const ['a.mp3', 'b.mp3', 'c.wav'], 1, PlaybackPhase.paused);
    expectQueue(reduceQueue(paused, const Pause()), const ['a.mp3', 'b.mp3', 'c.wav'], 1, PlaybackPhase.paused);

    expectQueue(reduceQueue(playing, const SkipBy(1)), const ['a.mp3', 'b.mp3', 'c.wav'], 2, PlaybackPhase.playing);
    expectQueue(reduceQueue(playing, const SkipBy(10)), const ['a.mp3', 'b.mp3', 'c.wav'], 2, PlaybackPhase.playing);
    expectQueue(reduceQueue(playing, const SkipBy(-10)), const ['a.mp3', 'b.mp3', 'c.wav'], 0, PlaybackPhase.playing);

    expectQueue(reduceQueue(playing, ReplaceQueue(const [], 0)), const [], 0, PlaybackPhase.idle);
    expectQueue(
      reduceQueue(QueueState.empty, ReplaceQueue([a, b], 9)),
      const ['a.mp3', 'b.mp3'],
      1,
      PlaybackPhase.loading,
    );
    expectQueue(
      reduceQueue(QueueState.empty, ReplaceQueue([a, b], -3)),
      const ['a.mp3', 'b.mp3'],
      0,
      PlaybackPhase.loading,
    );
  });

  test('playback mode cycles and chooses the next index when a track ends', () {
    final a = track('a.mp3');
    final b = track('b.mp3');
    final playing = reduceQueue(
      reduceQueue(QueueState.empty, ReplaceQueue([a, b], 0)),
      const Play(),
    );
    expect(playing.mode, PlaybackMode.sequence);
    expect(indexAfterTrackEnded(playing.mode, 0, 2, 0), 1);
    expect(indexAfterTrackEnded(playing.mode, 1, 2, 0), isNull);

    final loop = reduceQueue(playing, const CyclePlaybackMode());
    expect(loop.mode, PlaybackMode.repeatAll);
    expect(indexAfterTrackEnded(loop.mode, 1, 2, 0), 0);

    final single = reduceQueue(loop, const CyclePlaybackMode());
    expect(single.mode, PlaybackMode.repeatOne);
    expect(indexAfterTrackEnded(single.mode, 1, 2, 0), 1);

    final shuffle = reduceQueue(single, const CyclePlaybackMode());
    expect(shuffle.mode, PlaybackMode.shuffle);
    expect(indexAfterTrackEnded(shuffle.mode, 0, 2, 0), 1);
    expect(indexAfterTrackEnded(shuffle.mode, 0, 2, 1), 1);
    expect(indexAfterTrackEnded(shuffle.mode, 0, 1, 0), 0);

    final back = reduceQueue(shuffle, const CyclePlaybackMode());
    expect(back.mode, PlaybackMode.sequence);
    expect(reduceQueue(back, const Pause()).mode, PlaybackMode.sequence);
    expect(playbackModeFromName('repeatOne'), PlaybackMode.repeatOne);
    expect(playbackModeFromName('nope'), PlaybackMode.sequence);
  });

  test('choosing a track in the queue plays that index', () {
    final a = track('a.mp3');
    final b = track('b.mp3');
    final c = track('dir/c.wav');
    final playing = reduceQueue(
      reduceQueue(QueueState.empty, ReplaceQueue([a, b, c], 0)),
      const Play(),
    );

    expectQueue(playQueueIndex(playing, 2), const ['a.mp3', 'b.mp3', 'c.wav'], 2, PlaybackPhase.playing);
    expectQueue(playQueueIndex(playing, 99), const ['a.mp3', 'b.mp3', 'c.wav'], 2, PlaybackPhase.playing);
    expectQueue(playQueueIndex(playing, -4), const ['a.mp3', 'b.mp3', 'c.wav'], 0, PlaybackPhase.playing);

    final paused = reduceQueue(playing, const Pause());
    expectQueue(playQueueIndex(paused, 0), const ['a.mp3', 'b.mp3', 'c.wav'], 0, PlaybackPhase.playing);
    expectQueue(playQueueIndex(QueueState.empty, 1), const [], 0, PlaybackPhase.idle);
  });

  test('resync replaces items and follows the current track', () {
    final a = track('a.mp3');
    final b = track('b.mp3');
    final c = track('dir/c.wav');
    final playing = reduceQueue(
      reduceQueue(QueueState.empty, ReplaceQueue([a, b], 1)),
      const Play(),
    );
    final next = resyncQueueItems(playing, [a, c, b]);
    expectQueue(next, const ['a.mp3', 'c.wav', 'b.mp3'], 2, PlaybackPhase.playing);
    expect(next.current?.relativePath.value, 'b.mp3');

    final dropped = resyncQueueItems(playing, [b]);
    expectQueue(dropped, const ['b.mp3'], 0, PlaybackPhase.playing);
    expect(resyncQueueItems(playing, const []).phase, PlaybackPhase.idle);
  });

  test('retarget changes the source and keeps order, index, and phase', () {
    final a = track('a.mp3');
    final b = track('b.mp3');
    final playing = reduceQueue(
      reduceQueue(QueueState.empty, ReplaceQueue([a, b], 0)),
      const Play(),
    );
    final next = reduceQueue(playing, Retarget(a.relativePath, const LocalSource('/docs/music/a.mp3')));
    expectQueue(next, const ['a.mp3', 'b.mp3'], 0, PlaybackPhase.playing);
    expect((next.items[0].source as LocalSource).filePath, '/docs/music/a.mp3');
    expect(next.items[1].source, isA<RemoteSource>());
  });
}

Track track(String rel) {
  final path = LibraryPath.tryParse(rel)!;
  return Track(
    name: path.segments.last,
    relativePath: path,
    source: RemoteSource(Uri.parse('http://127.0.0.1:18473/v1/audio/$rel')),
  );
}

void expectQueue(QueueState state, List<String> names, int index, PlaybackPhase phase) {
  expect(state.items.map((item) => item.name).toList(), names);
  expect(state.index, index);
  expect(state.phase, phase);
}
