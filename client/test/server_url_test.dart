import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/api/library_client.dart';

void main() {
  test('parses catalog state', () {
    final state = parseCatalog({
      'likes': ['a.mp3'],
      'playlists': [
        {
          'id': 'night',
          'name': '晚间',
          'tracks': ['dir/b.flac'],
        },
      ],
    });
    expect(state.likes.paths.single.value, 'a.mp3');
    expect(state.playlists.items.single.name, '晚间');
    expect(state.playlists.items.single.tracks.single.value, 'dir/b.flac');
    expect(() => parseCatalog({'likes': []}), throwsFormatException);
  });

  test('accepts HTTP and HTTPS addresses and preserves the port', () {
    expect(
      parseBaseUrl('http://127.0.0.1:18473').toString(),
      'http://127.0.0.1:18473',
    );
    expect(
      parseBaseUrl(' https://music.example.com:9443 ').toString(),
      'https://music.example.com:9443',
    );
  });

  test('rejects invalid server URLs', () {
    for (final raw in [
      '',
      'not-a-url',
      'ftp://music.example.com',
      'https://',
    ]) {
      expect(() => parseBaseUrl(raw), throwsFormatException, reason: raw);
    }
  });
}
