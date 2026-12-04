import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/api/library_client.dart';
import 'package:music_client/domain/library_path.dart';
import 'package:music_client/domain/stream_quality.dart';
import 'package:music_client/domain/prefetch_policy.dart';
import 'package:music_client/domain/track.dart';

void main() {
  test('compressed playback never prefetches the original file', () {
    const path = LibraryPath('song.flac');
    for (final quality in StreamQuality.values) {
      final track = Track(
        name: 'song',
        relativePath: path,
        source: RemoteSource(
          audioUri(Uri.parse('https://example.com'), path, quality: quality),
        ),
      );
      expect(canPrefetchOriginal(track), quality == StreamQuality.original);
    }
    expect(
      canPrefetchOriginal(
        const Track(
          name: 'song',
          relativePath: path,
          source: LocalSource('/song.flac'),
        ),
      ),
      isFalse,
    );
  });

  test('original playback and downloads retain the original endpoint', () {
    final uri = audioUri(
      Uri.parse('https://example.com'),
      const LibraryPath('专辑/a #1.flac'),
    );
    expect(uri.queryParameters, isEmpty);
    expect(uri.pathSegments, ['v1', 'audio', '专辑', 'a #1.flac']);
  });

  test('AAC variants are explicit, stable, and escape library paths', () {
    for (final quality in [StreamQuality.aac128, StreamQuality.aac256]) {
      final uri = audioUri(
        Uri.parse('https://example.com'),
        const LibraryPath('专辑/a?b.flac'),
        quality: quality,
      );
      expect(uri.queryParameters, {'quality': quality.wireValue});
      expect(uri.pathSegments.last, 'a?b.flac');
      expect(StreamQuality.parse(quality.wireValue), quality);
    }
  });
}
