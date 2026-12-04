import 'library_entry.dart';
import 'library_path.dart';
import 'likes.dart';

const likedPlaylistId = 'liked';
const likedPlaylistName = '我喜欢的';

final class Playlist {
  final String id;
  final String name;
  final List<LibraryPath> tracks;

  const Playlist({required this.id, required this.name, required this.tracks});
}

final class PlaylistsState {
  final List<Playlist> items;

  const PlaylistsState(this.items);

  static const empty = PlaylistsState([]);

  Playlist? find(String id) {
    for (final item in items) {
      if (item.id == id) {
        return item;
      }
    }
    return null;
  }
}

sealed class PlaylistsCommand {
  const PlaylistsCommand();
}

final class CreatePlaylist extends PlaylistsCommand {
  final String id;
  final String name;
  const CreatePlaylist(this.id, this.name);
}

final class DeletePlaylist extends PlaylistsCommand {
  final String id;
  const DeletePlaylist(this.id);
}

final class AddTrack extends PlaylistsCommand {
  final String playlistId;
  final LibraryPath path;
  const AddTrack(this.playlistId, this.path);
}

final class RemoveTrack extends PlaylistsCommand {
  final String playlistId;
  final LibraryPath path;
  const RemoveTrack(this.playlistId, this.path);
}

final _playlistId = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

String? normalizePlaylistName(String raw) {
  final name = raw.trim();
  final length = name.runes.length;
  if (length == 0 || length > 40) {
    return null;
  }
  if (name.contains('\n') || name.contains('\r') || name.contains('\u0000')) {
    return null;
  }
  return name;
}

PlaylistsState reducePlaylists(PlaylistsState state, PlaylistsCommand command) {
  switch (command) {
    case CreatePlaylist(:final id, :final name):
      final normalized = normalizePlaylistName(name);
      if (normalized == null || normalized == likedPlaylistName || id == likedPlaylistId || !_playlistId.hasMatch(id)) {
        return state;
      }
      for (final item in state.items) {
        if (item.id == id || item.name == normalized) {
          return state;
        }
      }
      return PlaylistsState(List.unmodifiable([
        ...state.items,
        Playlist(id: id, name: normalized, tracks: const []),
      ]));
    case DeletePlaylist(:final id):
      if (id == likedPlaylistId || state.find(id) == null) {
        return state;
      }
      return PlaylistsState(List.unmodifiable([
        for (final item in state.items)
          if (item.id != id) item,
      ]));
    case AddTrack(:final playlistId, :final path):
      final index = state.items.indexWhere((item) => item.id == playlistId);
      if (index < 0 || !isLibraryTrack(path)) {
        return state;
      }
      final playlist = state.items[index];
      if (playlist.tracks.any((track) => track.value == path.value)) {
        return state;
      }
      return PlaylistsState(List.unmodifiable([
        for (var i = 0; i < state.items.length; i++)
          if (i == index)
            Playlist(
              id: playlist.id,
              name: playlist.name,
              tracks: List.unmodifiable([...playlist.tracks, path]),
            )
          else
            state.items[i],
      ]));
    case RemoveTrack(:final playlistId, :final path):
      final index = state.items.indexWhere((item) => item.id == playlistId);
      if (index < 0) {
        return state;
      }
      final playlist = state.items[index];
      if (!playlist.tracks.any((track) => track.value == path.value)) {
        return state;
      }
      return PlaylistsState(List.unmodifiable([
        for (var i = 0; i < state.items.length; i++)
          if (i == index)
            Playlist(
              id: playlist.id,
              name: playlist.name,
              tracks: List.unmodifiable([
                for (final track in playlist.tracks)
                  if (track.value != path.value) track,
              ]),
            )
          else
            state.items[i],
      ]));
  }
}

List<Map<String, Object>> encodePlaylists(PlaylistsState state) {
  return [
    for (final playlist in state.items)
      {
        'id': playlist.id,
        'name': playlist.name,
        'tracks': [for (final track in playlist.tracks) track.value],
      },
  ];
}

PlaylistsState decodePlaylists(Object? raw) {
  if (raw is! List) {
    return PlaylistsState.empty;
  }
  final items = <Playlist>[];
  final ids = <String>{};
  final names = <String>{};
  for (final item in raw) {
    if (item is! Map) {
      continue;
    }
    final id = item['id'];
    final name = item['name'];
    final tracksRaw = item['tracks'];
    if (id is! String || name is! String || tracksRaw is! List) {
      continue;
    }
    final normalized = normalizePlaylistName(name);
    if (normalized == null ||
        normalized == likedPlaylistName ||
        id == likedPlaylistId ||
        !_playlistId.hasMatch(id) ||
        !ids.add(id) ||
        !names.add(normalized)) {
      continue;
    }
    final tracks = <LibraryPath>[];
    final seen = <String>{};
    for (final track in tracksRaw) {
      if (track is! String) {
        continue;
      }
      final path = LibraryPath.tryParse(track);
      if (path == null || !isLibraryTrack(path) || !seen.add(path.value)) {
        continue;
      }
      tracks.add(path);
    }
    items.add(Playlist(id: id, name: normalized, tracks: List.unmodifiable(tracks)));
  }
  return PlaylistsState(List.unmodifiable(items));
}

Playlist likedPlaylistFrom(LikesState likes) {
  return Playlist(
    id: likedPlaylistId,
    name: likedPlaylistName,
    tracks: List.unmodifiable(likes.paths),
  );
}

List<Playlist> playlistsWithLiked(PlaylistsState state, LikesState likes) {
  return List.unmodifiable([likedPlaylistFrom(likes), ...state.items]);
}
