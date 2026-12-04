const _defaultBufferMb = 128;
const defaultPlaybackCacheBytes = 2048 * 1024 * 1024;

/// Playback options. Production builds use [defaults], without bundled config.
final class PlaybackTuning {
  final int bufferSizeBytes;
  final bool prefetchNextTrack;
  final bool cacheCurrentWhilePlaying;
  final int diskCacheSizeBytes;

  const PlaybackTuning({
    required this.bufferSizeBytes,
    required this.prefetchNextTrack,
    required this.cacheCurrentWhilePlaying,
    this.diskCacheSizeBytes = defaultPlaybackCacheBytes,
  });

  static const defaults = PlaybackTuning(
    bufferSizeBytes: _defaultBufferMb * 1024 * 1024,
    prefetchNextTrack: true,
    cacheCurrentWhilePlaying: false,
  );
}
