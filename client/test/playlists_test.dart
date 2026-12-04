import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/domain/library_path.dart';
import 'package:music_client/domain/likes.dart';
import 'package:music_client/domain/playlists.dart';

void main() {
  test('creates, appends, and removes without reordering other playlists', () {
    final a = LibraryPath.tryParse('a.mp3')!;
    final b = LibraryPath.tryParse('dir/b.flac')!;

    expect(identical(reducePlaylists(PlaylistsState.empty, const CreatePlaylist('1', '  ')), PlaylistsState.empty), isTrue);
    expect(identical(reducePlaylists(PlaylistsState.empty, const CreatePlaylist('bad id', '夜')), PlaylistsState.empty), isTrue);

    final created = reducePlaylists(PlaylistsState.empty, const CreatePlaylist('night', '  夜  '));
    final again = reducePlaylists(created, const CreatePlaylist('other', '夜'));
    expect(identical(again, created), isTrue);
    expect(created.items.single.name, '夜');
    expect(created.items.single.tracks, isEmpty);

    final added = reducePlaylists(created, AddTrack('night', a));
    final both = reducePlaylists(added, AddTrack('night', b));
    expect(identical(reducePlaylists(both, AddTrack('night', a)), both), isTrue);
    expect(identical(reducePlaylists(both, AddTrack('missing', a)), both), isTrue);
    expect(both.find('night')!.tracks.map((path) => path.value).toList(), ['a.mp3', 'dir/b.flac']);

    final removed = reducePlaylists(both, RemoveTrack('night', a));
    expect(removed.find('night')!.tracks.map((path) => path.value).toList(), ['dir/b.flac']);

    final deleted = reducePlaylists(removed, const DeletePlaylist('night'));
    expect(deleted.items, isEmpty);
    expect(identical(reducePlaylists(deleted, const DeletePlaylist('night')), deleted), isTrue);
  });

  test('decode playlists drops invalid rows and tracks', () {
    final state = decodePlaylists([
      {
        'id': 'night',
        'name': ' 夜 ',
        'tracks': ['a.mp3', '../b.mp3', 'a.mp3', 'notes.txt', '.hidden.mp3'],
      },
      {'id': 'night', 'name': '重复', 'tracks': []},
      {'id': 'bad id', 'name': '坏', 'tracks': []},
      {'id': 'empty-name', 'name': '   ', 'tracks': []},
      'nope',
    ]);
    expect(state.items, hasLength(1));
    expect(state.items.single.name, '夜');
    expect(encodePlaylists(state), [
      {
        'id': 'night',
        'name': '夜',
        'tracks': ['a.mp3'],
      },
    ]);
    expect(decodePlaylists(null).items, isEmpty);
    expect(decodePlaylists({'id': 'night'}).items, isEmpty);
  });

  test('liked playlist is reserved and always listed first', () {
    final track = LibraryPath.tryParse('a.mp3')!;
    final likes = LikesState([track]);
    final created = reducePlaylists(PlaylistsState.empty, const CreatePlaylist('night', '夜'));
    final shown = playlistsWithLiked(created, likes);
    expect(shown.map((item) => item.name).toList(), ['我喜欢的', '夜']);
    expect(shown.first.tracks.single.value, 'a.mp3');
    expect(identical(reducePlaylists(created, const CreatePlaylist('other', '我喜欢的')), created), isTrue);
    expect(identical(reducePlaylists(created, const CreatePlaylist('liked', '其它')), created), isTrue);
    expect(identical(reducePlaylists(created, const DeletePlaylist('liked')), created), isTrue);
    final decoded = decodePlaylists([
      {'id': 'liked', 'name': '我喜欢的', 'tracks': ['a.mp3']},
      {'id': 'night', 'name': '夜', 'tracks': []},
    ]);
    expect(decoded.items.map((item) => item.id).toList(), ['night']);
  });
}
