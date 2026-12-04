import 'package:path/path.dart' as p;

import 'library_entry.dart';
import 'library_path.dart';
import 'playlists.dart';

/// A song copied in from this device. It is not a library track.
final class ImportedTrack {
  final String id;
  final String name;
  final String fileName;

  const ImportedTrack({
    required this.id,
    required this.name,
    required this.fileName,
  });
}

/// A playlist that holds only imported songs. The encoded mark is `local: true`.
final class LocalPlaylist {
  final String id;
  final String name;
  final List<String> trackIds;

  const LocalPlaylist({
    required this.id,
    required this.name,
    required this.trackIds,
  });
}

/// Imported songs live only as members of local playlists.
final class LocalCatalog {
  final List<ImportedTrack> tracks;
  final List<LocalPlaylist> playlists;

  const LocalCatalog({required this.tracks, required this.playlists});

  static const empty = LocalCatalog(tracks: [], playlists: []);

  LocalPlaylist? findPlaylist(String id) {
    for (final playlist in playlists) {
      if (playlist.id == id) {
        return playlist;
      }
    }
    return null;
  }

  ImportedTrack? track(String id) {
    for (final item in tracks) {
      if (item.id == id) {
        return item;
      }
    }
    return null;
  }
}

sealed class LocalCommand {
  const LocalCommand();
}

final class CreateLocalPlaylist extends LocalCommand {
  final String id;
  final String name;
  final Iterable<String> reservedNames;

  const CreateLocalPlaylist(
    this.id,
    this.name, {
    this.reservedNames = const [],
  });
}

final class DeleteLocalPlaylist extends LocalCommand {
  final String id;
  const DeleteLocalPlaylist(this.id);
}

final class ImportTracks extends LocalCommand {
  final String playlistId;
  final List<ImportedTrack> tracks;
  const ImportTracks(this.playlistId, this.tracks);
}

final class AddImportedTrack extends LocalCommand {
  final String playlistId;
  final String trackId;
  const AddImportedTrack(this.playlistId, this.trackId);
}

final class RemoveImportedTrack extends LocalCommand {
  final String playlistId;
  final String trackId;
  const RemoveImportedTrack(this.playlistId, this.trackId);
}

final _idPattern = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

bool isImportDisplayName(String name) {
  final length = name.runes.length;
  if (length == 0 || length > 240) {
    return false;
  }
  if (name.startsWith('.') ||
      name.contains('/') ||
      name.contains(r'\') ||
      name.contains('\n') ||
      name.contains('\r') ||
      name.contains('\u0000')) {
    return false;
  }
  return isAudioName(name);
}

bool isStoredImportFile(String id, String fileName) {
  final dot = fileName.lastIndexOf('.');
  if (dot <= 0 || fileName.substring(0, dot) != id) {
    return false;
  }
  return isAudioName(fileName) &&
      !fileName.contains('/') &&
      !fileName.contains(r'\');
}

bool isImportable(ImportedTrack track) {
  return _idPattern.hasMatch(track.id) &&
      track.id != likedPlaylistId &&
      isImportDisplayName(track.name) &&
      isStoredImportFile(track.id, track.fileName);
}

LibraryPath? importedTrackPath(String id) {
  if (!_idPattern.hasMatch(id)) {
    return null;
  }
  return LibraryPath.tryParse('imported/$id');
}

String? importedTrackId(LibraryPath path) {
  final parts = path.segments;
  if (parts.length != 2 ||
      parts[0] != 'imported' ||
      !_idPattern.hasMatch(parts[1])) {
    return null;
  }
  return parts[1];
}

/// File copied under the app documents directory, or null when [fileName] is not a single audio name.
String? importFilePath(String documentsDir, String fileName) {
  if (!isAudioName(fileName) ||
      fileName.startsWith('.') ||
      fileName.contains('/') ||
      fileName.contains(r'\') ||
      fileName.contains('\u0000')) {
    return null;
  }
  final root = p.normalize(p.join(documentsDir, 'imports'));
  final dest = p.normalize(p.join(root, fileName));
  if (!p.isWithin(root, dest)) {
    return null;
  }
  return dest;
}

List<ImportedTrack> droppedTracks(LocalCatalog before, LocalCatalog after) {
  final ids = {for (final track in after.tracks) track.id};
  return [
    for (final track in before.tracks)
      if (!ids.contains(track.id)) track,
  ];
}

LocalCatalog reduceLocal(LocalCatalog state, LocalCommand command) {
  switch (command) {
    case CreateLocalPlaylist(:final id, :final name, :final reservedNames):
      final normalized = normalizePlaylistName(name);
      if (normalized == null ||
          id == likedPlaylistId ||
          !_idPattern.hasMatch(id) ||
          _nameTaken(state, normalized, reservedNames)) {
        return state;
      }
      for (final playlist in state.playlists) {
        if (playlist.id == id) {
          return state;
        }
      }
      return LocalCatalog(
        tracks: state.tracks,
        playlists: List.unmodifiable([
          ...state.playlists,
          LocalPlaylist(id: id, name: normalized, trackIds: const []),
        ]),
      );
    case DeleteLocalPlaylist(:final id):
      if (state.findPlaylist(id) == null) {
        return state;
      }
      return _withoutOrphans(state.tracks, [
        for (final playlist in state.playlists)
          if (playlist.id != id) playlist,
      ]);
    case ImportTracks(:final playlistId, :final tracks):
      final index = state.playlists.indexWhere(
        (playlist) => playlist.id == playlistId,
      );
      if (index < 0 || tracks.isEmpty) {
        return state;
      }
      final playlist = state.playlists[index];
      final known = {for (final track in state.tracks) track.id: track};
      final addedTracks = <ImportedTrack>[];
      final addedIds = <String>[];
      final seen = {...playlist.trackIds};
      for (final track in tracks) {
        if (!isImportable(track) || !seen.add(track.id)) {
          continue;
        }
        final existing = known[track.id];
        if (existing == null) {
          addedTracks.add(track);
          addedIds.add(track.id);
          continue;
        }
        if (existing.name == track.name &&
            existing.fileName == track.fileName) {
          addedIds.add(track.id);
        }
      }
      if (addedIds.isEmpty) {
        return state;
      }
      return LocalCatalog(
        tracks: List.unmodifiable([...state.tracks, ...addedTracks]),
        playlists: List.unmodifiable([
          for (var i = 0; i < state.playlists.length; i++)
            if (i == index)
              LocalPlaylist(
                id: playlist.id,
                name: playlist.name,
                trackIds: List.unmodifiable([
                  ...playlist.trackIds,
                  ...addedIds,
                ]),
              )
            else
              state.playlists[i],
        ]),
      );
    case AddImportedTrack(:final playlistId, :final trackId):
      final index = state.playlists.indexWhere(
        (playlist) => playlist.id == playlistId,
      );
      if (index < 0 || state.track(trackId) == null) {
        return state;
      }
      final playlist = state.playlists[index];
      if (playlist.trackIds.contains(trackId)) {
        return state;
      }
      return LocalCatalog(
        tracks: state.tracks,
        playlists: List.unmodifiable([
          for (var i = 0; i < state.playlists.length; i++)
            if (i == index)
              LocalPlaylist(
                id: playlist.id,
                name: playlist.name,
                trackIds: List.unmodifiable([...playlist.trackIds, trackId]),
              )
            else
              state.playlists[i],
        ]),
      );
    case RemoveImportedTrack(:final playlistId, :final trackId):
      final index = state.playlists.indexWhere(
        (playlist) => playlist.id == playlistId,
      );
      if (index < 0) {
        return state;
      }
      final playlist = state.playlists[index];
      if (!playlist.trackIds.contains(trackId)) {
        return state;
      }
      return _withoutOrphans(state.tracks, [
        for (var i = 0; i < state.playlists.length; i++)
          if (i == index)
            LocalPlaylist(
              id: playlist.id,
              name: playlist.name,
              trackIds: List.unmodifiable([
                for (final id in playlist.trackIds)
                  if (id != trackId) id,
              ]),
            )
          else
            state.playlists[i],
      ]);
  }
}

bool _nameTaken(
  LocalCatalog state,
  String name,
  Iterable<String> reservedNames,
) {
  if (name == likedPlaylistName) {
    return true;
  }
  for (final playlist in state.playlists) {
    if (playlist.name == name) {
      return true;
    }
  }
  for (final reserved in reservedNames) {
    if (reserved == name) {
      return true;
    }
  }
  return false;
}

LocalCatalog _withoutOrphans(
  List<ImportedTrack> tracks,
  List<LocalPlaylist> playlists,
) {
  final used = <String>{for (final playlist in playlists) ...playlist.trackIds};
  return LocalCatalog(
    tracks: List.unmodifiable([
      for (final track in tracks)
        if (used.contains(track.id)) track,
    ]),
    playlists: List.unmodifiable(playlists),
  );
}

Map<String, Object> encodeLocalCatalog(LocalCatalog state) {
  return {
    'tracks': [
      for (final track in state.tracks)
        {'id': track.id, 'name': track.name, 'file': track.fileName},
    ],
    'playlists': [
      for (final playlist in state.playlists)
        {
          'id': playlist.id,
          'name': playlist.name,
          'local': true,
          'tracks': playlist.trackIds,
        },
    ],
  };
}

LocalCatalog decodeLocalCatalog(Object? raw) {
  if (raw is! Map) {
    return LocalCatalog.empty;
  }
  final tracksRaw = raw['tracks'];
  final playlistsRaw = raw['playlists'];
  if (tracksRaw is! List || playlistsRaw is! List) {
    return LocalCatalog.empty;
  }
  final tracks = <ImportedTrack>[];
  final trackIds = <String>{};
  for (final item in tracksRaw) {
    if (item is! Map) {
      continue;
    }
    final id = item['id'];
    final name = item['name'];
    final file = item['file'];
    if (id is! String || name is! String || file is! String) {
      continue;
    }
    final track = ImportedTrack(id: id, name: name, fileName: file);
    if (!isImportable(track) || !trackIds.add(id)) {
      continue;
    }
    tracks.add(track);
  }
  final playlists = <LocalPlaylist>[];
  final ids = <String>{};
  final names = <String>{};
  for (final item in playlistsRaw) {
    if (item is! Map || item['local'] != true) {
      continue;
    }
    final id = item['id'];
    final name = item['name'];
    final listed = item['tracks'];
    if (id is! String || name is! String || listed is! List) {
      continue;
    }
    final normalized = normalizePlaylistName(name);
    if (normalized == null ||
        normalized == likedPlaylistName ||
        id == likedPlaylistId ||
        !_idPattern.hasMatch(id) ||
        !ids.add(id) ||
        !names.add(normalized)) {
      continue;
    }
    final members = <String>[];
    final seen = <String>{};
    for (final trackId in listed) {
      if (trackId is! String ||
          !trackIds.contains(trackId) ||
          !seen.add(trackId)) {
        continue;
      }
      members.add(trackId);
    }
    playlists.add(
      LocalPlaylist(
        id: id,
        name: normalized,
        trackIds: List.unmodifiable(members),
      ),
    );
  }
  return _withoutOrphans(tracks, playlists);
}

List<LocalPlaylist> filterLocalPlaylists(LocalCatalog catalog, String query) {
  final folded = query.trim().toLowerCase();
  if (folded.isEmpty) {
    return catalog.playlists;
  }
  return [
    for (final playlist in catalog.playlists)
      if (playlist.name.toLowerCase().contains(folded) ||
          playlist.trackIds.any((id) {
            final track = catalog.track(id);
            return track != null && track.name.toLowerCase().contains(folded);
          }))
        playlist,
  ];
}
