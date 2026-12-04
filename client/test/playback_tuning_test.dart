import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/domain/playback_tuning.dart';

void main() {
  test('defaults retain 128 MiB buffering and 2 GiB next-track cache', () {
    const tuning = PlaybackTuning.defaults;
    expect(tuning.bufferSizeBytes, 128 * 1024 * 1024);
    expect(tuning.diskCacheSizeBytes, 2048 * 1024 * 1024);
    expect(tuning.prefetchNextTrack, isTrue);
    expect(tuning.cacheCurrentWhilePlaying, isFalse);
  });

  test('custom engine options remain available without bundled config', () {
    const tuning = PlaybackTuning(
      bufferSizeBytes: 64 * 1024 * 1024,
      prefetchNextTrack: false,
      cacheCurrentWhilePlaying: true,
      diskCacheSizeBytes: 0,
    );
    expect(tuning.bufferSizeBytes, 64 * 1024 * 1024);
    expect(tuning.prefetchNextTrack, isFalse);
    expect(tuning.cacheCurrentWhilePlaying, isTrue);
    expect(tuning.diskCacheSizeBytes, 0);
  });
}
