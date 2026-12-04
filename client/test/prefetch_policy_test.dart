import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/domain/prefetch_policy.dart';
import 'package:music_client/domain/library_path.dart';
import 'package:music_client/domain/queue.dart';
import 'package:music_client/domain/track.dart';
import 'package:music_client/engine/playback_engine.dart';

void main() {
  final remote = Track(
    name: 'song',
    relativePath: const LibraryPath('song.flac'),
    source: RemoteSource(Uri.parse('https://example.com/song.flac')),
  );
  PlaybackSnapshot sample({
    int? ahead,
    int position = 0,
    int duration = 200,
    bool buffering = false,
    PlaybackPhase phase = PlaybackPhase.playing,
    Track? track,
  }) => PlaybackSnapshot(
    phase: phase,
    track: track ?? remote,
    position: Duration(seconds: position),
    duration: Duration(seconds: duration),
    bufferedUntil: ahead == null ? null : Duration(seconds: position + ahead),
    buffering: buffering,
  );

  test('unknown or shallow remote buffer cannot start prefetch', () {
    final policy = PrefetchPolicy();
    expect(policy.shouldYield(sample()), isTrue);
    expect(policy.shouldYield(sample(ahead: 20)), isTrue);
    expect(policy.shouldYield(sample(ahead: 30)), isFalse);
  });

  test('high/low water hysteresis prevents oscillation', () {
    final policy = PrefetchPolicy();
    expect(policy.shouldYield(sample(ahead: 30)), isFalse);
    expect(policy.shouldYield(sample(ahead: 20)), isFalse);
    expect(policy.shouldYield(sample(ahead: 10)), isTrue);
    expect(policy.shouldYield(sample(ahead: 20)), isTrue);
    expect(policy.shouldYield(sample(ahead: 30)), isFalse);
  });

  test('actual buffering and loading override abundant headroom', () {
    final policy = PrefetchPolicy();
    expect(policy.shouldYield(sample(ahead: 100)), isFalse);
    expect(policy.shouldYield(sample(ahead: 100, buffering: true)), isTrue);
    expect(policy.shouldYield(sample(ahead: 20)), isTrue);
    expect(
      policy.shouldYield(sample(ahead: 100, phase: PlaybackPhase.loading)),
      isTrue,
    );
  });

  test('fully buffered short song can prefetch near its end', () {
    final policy = PrefetchPolicy();
    expect(
      policy.shouldYield(sample(ahead: 5, position: 15, duration: 20)),
      isFalse,
    );
    expect(
      policy.shouldYield(sample(ahead: 4, position: 15, duration: 20)),
      isTrue,
    );
  });

  test('local/paused playback does not need remote bandwidth', () {
    final policy = PrefetchPolicy();
    final local = remote.withSource(const LocalSource('/cache/song.flac'));
    expect(policy.shouldYield(sample(track: local)), isFalse);
    expect(policy.shouldYield(sample(phase: PlaybackPhase.paused)), isFalse);
    // Resuming without an observed safe buffer must yield again.
    expect(policy.shouldYield(sample()), isTrue);
  });

  test('new track cannot inherit the previous tracks hysteresis state', () {
    final policy = PrefetchPolicy();
    expect(policy.shouldYield(sample(ahead: 50)), isFalse);
    final next = Track(
      name: 'next',
      relativePath: const LibraryPath('next.flac'),
      source: RemoteSource(Uri.parse('https://example.com/next.flac')),
    );
    expect(policy.shouldYield(sample(ahead: 20, track: next)), isTrue);
    expect(policy.shouldYield(sample(ahead: -5, track: next)), isTrue);
  });
}
