import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/domain/library_path.dart';
import 'package:music_client/domain/local_playlist.dart';
import 'package:music_client/domain/playlist_search.dart';
import 'package:music_client/domain/playlists.dart';

void main() {
  const first = LibraryPath('album/intro.mp3');
  const song = LibraryPath('album/Night Song.mp3');
  const playlists = [
    Playlist(id: 'mix', name: '通勤', tracks: [first, song]),
    Playlist(id: likedPlaylistId, name: likedPlaylistName, tracks: [song]),
    Playlist(id: 'downloaded', name: '已下载', tracks: [song]),
    Playlist(id: 'night', name: 'Night Mix', tracks: []),
  ];
  const local = LocalCatalog(
    tracks: [
      ImportedTrack(id: 'one', name: 'NIGHT 本地.mp3', fileName: 'one.mp3'),
      ImportedTrack(
        id: 'orphan',
        name: 'Night orphan.mp3',
        fileName: 'orphan.mp3',
      ),
    ],
    playlists: [
      LocalPlaylist(id: 'mix', name: '本地收藏', trackIds: ['missing', 'one']),
      LocalPlaylist(id: 'night', name: 'Night Local', trackIds: []),
    ],
  );

  test('groups playlist-name matches separately from song-name matches', () {
    final result = searchPlaylistContents(playlists, local, '  nIgHt  ');
    expect(result.playlists.map((p) => p.id), ['night']);
    expect(result.localPlaylists.map((p) => p.id), ['night']);
    expect(result.songs.map((s) => s.playlistName), [
      '通勤',
      '我喜欢的',
      '已下载',
      '本地收藏',
    ]);
    expect(result.isEmpty, isFalse);
  });

  test('retains full source playlist and original index for playback', () {
    final result = searchPlaylistContents(playlists, local, 'Night Song');
    final hit = result.songs.first as LibraryPlaylistSongHit;
    expect(hit.playlist, same(playlists.first));
    expect(hit.index, 1);
    expect(hit.path, song);
    expect(hit.playlist.tracks, [first, song]);
  });

  test(
    'local hits keep imported identity and exclude missing/orphan tracks',
    () {
      final result = searchPlaylistContents(playlists, local, 'night');
      final hit = result.songs.whereType<LocalPlaylistSongHit>().single;
      expect(hit.track.id, 'one');
      expect(hit.playlist.id, 'mix');
      expect(hit.name, 'NIGHT 本地.mp3');
    },
  );

  test('playlist-name match does not match every song in that playlist', () {
    final result = searchPlaylistContents(playlists, local, '通勤');
    expect(result.playlists.single.id, 'mix');
    expect(result.songs, isEmpty);
    final localResult = searchPlaylistContents(playlists, local, '本地收藏');
    expect(localResult.localPlaylists.single.id, 'mix');
    expect(localResult.songs, isEmpty);
  });

  test(
    'matches filename, not directory; non-matches and blank queries are empty',
    () {
      for (final query in ['album', 'not found', ' ', '']) {
        expect(searchPlaylistContents(playlists, local, query).isEmpty, isTrue);
      }
    },
  );
}
