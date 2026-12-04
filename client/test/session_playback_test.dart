import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/domain/queue.dart';
import 'package:music_client/domain/session_playback.dart';

void main() {
  test('StoredSessionPlayback round-trips through json', () {
    const stored = StoredSessionPlayback(
      kind: 'playlist',
      playlistId: 'night',
      trackPaths: ['a.flac', 'b.mp3'],
      currentPath: 'b.mp3',
      openLibraryPlaylistId: 'night',
      phase: PlaybackPhase.paused,
      position: Duration(minutes: 2, seconds: 13),
    );
    final raw = jsonEncode(stored.toJson());
    final decoded = StoredSessionPlayback.decode(raw);
    expect(decoded, isNotNull);
    expect(decoded!.kind, 'playlist');
    expect(decoded.playlistId, 'night');
    expect(decoded.currentPath, 'b.mp3');
    expect(decoded.trackPaths, ['a.flac', 'b.mp3']);
    expect(decoded.openLibraryPlaylistId, 'night');
    expect(decoded.phase, PlaybackPhase.paused);
    expect(decoded.position, const Duration(minutes: 2, seconds: 13));
  });

  test('old and invalid positions restore at zero', () {
    for (final value in [null, -1, '1000', 1.5, true]) {
      final stored = StoredSessionPlayback.fromJson({
        'kind': 'fixed',
        'currentPath': 'a.flac',
        if (value != null) 'positionMs': value,
      });
      expect(stored!.position, Duration.zero);
    }
  });

  test('negative positions are not persisted', () {
    const stored = StoredSessionPlayback(
      kind: 'fixed',
      currentPath: 'a.flac',
      position: Duration(seconds: -1),
    );
    expect(stored.toJson()['positionMs'], 0);
  });
}
