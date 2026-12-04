import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:music_client/domain/library_entry.dart';
import 'package:music_client/domain/library_path.dart';
import 'package:music_client/domain/likes.dart';
import 'package:music_client/domain/local_playlist.dart';
import 'package:music_client/domain/playlists.dart';

void main() {
  const song = ImportedTrack(id: 'i1', name: 'a.mp3', fileName: 'i1.mp3');

  test('imported songs only enter a local playlist', () {
    expect(
      identical(
        reduceLocal(LocalCatalog.empty, const ImportTracks('missing', [song])),
        LocalCatalog.empty,
      ),
      isTrue,
    );

    final created = reduceLocal(
      LocalCatalog.empty,
      const CreateLocalPlaylist('night', '  车载  '),
    );
    expect(created.playlists.single.name, '车载');
    expect(created.playlists.single.trackIds, isEmpty);
    final encoded = encodeLocalCatalog(created)['playlists']! as List;
    expect(encoded.single, {
      'id': 'night',
      'name': '车载',
      'local': true,
      'tracks': <String>[],
    });

    expect(
      identical(
        reduceLocal(
          LocalCatalog.empty,
          const CreateLocalPlaylist('x', '车载', reservedNames: ['车载']),
        ),
        LocalCatalog.empty,
      ),
      isTrue,
    );
    expect(
      identical(
        reduceLocal(created, const CreateLocalPlaylist('liked', '其它')),
        created,
      ),
      isTrue,
    );
    expect(
      identical(
        reduceLocal(created, const CreateLocalPlaylist('other', '我喜欢的')),
        created,
      ),
      isTrue,
    );
    expect(
      identical(
        reduceLocal(
          created,
          const ImportTracks('night', [
            ImportedTrack(id: 'i1', name: 'notes.txt', fileName: 'i1.txt'),
          ]),
        ),
        created,
      ),
      isTrue,
    );

    final imported = reduceLocal(created, const ImportTracks('night', [song]));
    expect(imported.playlists.single.trackIds, ['i1']);
    expect(imported.tracks.single.name, 'a.mp3');
    expect(
      identical(
        reduceLocal(imported, const ImportTracks('night', [song])),
        imported,
      ),
      isTrue,
    );

    final other = reduceLocal(imported, const CreateLocalPlaylist('day', '白天'));
    final shared = reduceLocal(other, const AddImportedTrack('day', 'i1'));
    expect(shared.findPlaylist('day')!.trackIds, ['i1']);
    expect(shared.tracks, hasLength(1));
    expect(
      identical(
        reduceLocal(shared, const AddImportedTrack('day', 'i1')),
        shared,
      ),
      isTrue,
    );

    final removed = reduceLocal(
      shared,
      const RemoveImportedTrack('night', 'i1'),
    );
    expect(removed.findPlaylist('night')!.trackIds, isEmpty);
    expect(removed.tracks, hasLength(1));
    expect(droppedTracks(shared, removed), isEmpty);

    final gone = reduceLocal(removed, const DeleteLocalPlaylist('day'));
    expect(gone.findPlaylist('day'), isNull);
    expect(gone.tracks, isEmpty);
    expect(droppedTracks(removed, gone).single.fileName, 'i1.mp3');
    expect(
      identical(reduceLocal(gone, const DeleteLocalPlaylist('day')), gone),
      isTrue,
    );

    final path = importedTrackPath('i1')!;
    expect(importedTrackId(path), 'i1');
    expect(importedTrackId(const LibraryPath('a.mp3')), isNull);
    expect(isLibraryTrack(path), isFalse);
    final library = PlaylistsState([
      const Playlist(id: 'night', name: '夜', tracks: []),
    ]);
    expect(
      identical(reducePlaylists(library, AddTrack('night', path)), library),
      isTrue,
    );
    expect(reduceLikes(LikesState.empty, ToggleLike(path)).paths, isEmpty);
  });

  test(
    'decode keeps the local mark and drops songs that are not on a playlist',
    () {
      final state = decodeLocalCatalog({
        'tracks': [
          {'id': 'i1', 'name': 'a.mp3', 'file': 'i1.mp3'},
          {'id': 'orphan', 'name': 'b.mp3', 'file': 'orphan.mp3'},
          {'id': 'bad', 'name': '../c.mp3', 'file': 'bad.mp3'},
        ],
        'playlists': [
          {
            'id': 'night',
            'name': '车载',
            'local': true,
            'tracks': ['i1', 'missing', 'i1'],
          },
          {
            'id': 'lib',
            'name': '媒体库',
            'tracks': ['i1'],
          },
          {'id': 'liked', 'name': '别的', 'local': true, 'tracks': []},
        ],
      });
      expect(state.playlists.map((item) => item.id).toList(), ['night']);
      expect(state.playlists.single.trackIds, ['i1']);
      expect(state.tracks.map((item) => item.id).toList(), ['i1']);
      final encoded = encodeLocalCatalog(state)['playlists']! as List;
      expect(encoded.single['local'], isTrue);
      expect(decodeLocalCatalog(null).playlists, isEmpty);
      expect(filterLocalPlaylists(state, 'A.MP3').single.id, 'night');
      expect(filterLocalPlaylists(state, '没有'), isEmpty);
    },
  );

  test('import path stays inside the imports directory', () {
    expect(
      importFilePath('/docs', 'i1.mp3'),
      p.normalize(p.join('/docs', 'imports', 'i1.mp3')),
    );
    expect(importFilePath('/docs', '../i1.mp3'), isNull);
    expect(importFilePath('/docs', 'notes.txt'), isNull);
    expect(importFilePath('/docs', '.hidden.mp3'), isNull);
  });
}
