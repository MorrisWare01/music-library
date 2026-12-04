import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/domain/library_entry.dart';
import 'package:music_client/domain/library_path.dart';
import 'package:music_client/domain/playlists.dart';
import 'package:music_client/domain/search.dart';

void main() {
  test('filters playlists by name or track and tracks by file name', () {
    final tone = LibraryPath.tryParse('demo/tone.wav')!;
    final night = Playlist(id: 'night', name: '夜', tracks: [tone]);
    final empty = Playlist(id: 'empty', name: '空', tracks: const []);
    final liked = Playlist(id: likedPlaylistId, name: likedPlaylistName, tracks: const []);

    expect(filterPlaylists([liked, night, empty], '  ').length, 3);
    expect(filterPlaylists([liked, night, empty], '喜欢').map((item) => item.id).toList(), [likedPlaylistId]);
    expect(filterPlaylists([liked, night, empty], 'TONE').map((item) => item.id).toList(), ['night']);
    expect(filterTracks([tone], 'wav').single.value, 'demo/tone.wav');
    expect(filterTracks([tone], 'mp3'), isEmpty);
  });

  test('parses a library search page', () {
    final page = LibrarySearch.parse(jsonDecode('''
{"query":"tone","entries":[
  {"name":"demo","path":"demo","kind":"dir"},
  {"name":"tone.wav","path":"demo/tone.wav","kind":"file","sizeBytes":12}
]}
'''));
    expect(page.query, 'tone');
    expect(page.hits[0].kind, EntryKind.dir);
    expect(page.hits[1].path.value, 'demo/tone.wav');
    expect(page.hits[1].sizeBytes, 12);
    expect(
      () => LibraryHit.parse({'name': 'a.mp3', 'path': 'secret/a.mp3', 'kind': 'file', 'sizeBytes': 1}),
      returnsNormally,
    );
    expect(
      () => LibraryHit.parse({'name': 'a.mp3', 'path': '../a.mp3', 'kind': 'file', 'sizeBytes': 1}),
      throwsFormatException,
    );
  });
}
