import 'library_path.dart';
import 'local_playlist.dart';
import 'playlists.dart';
import 'search.dart';

sealed class PlaylistSongHit {
  const PlaylistSongHit();
  String get name;
  String get playlistName;
}

final class LibraryPlaylistSongHit extends PlaylistSongHit {
  const LibraryPlaylistSongHit(this.playlist, this.path, this.index);

  final Playlist playlist;
  final LibraryPath path;
  // Keep the source index, not the position within the filtered results.
  final int index;

  @override
  String get name => path.segments.last;
  @override
  String get playlistName => playlist.name;
}

final class LocalPlaylistSongHit extends PlaylistSongHit {
  const LocalPlaylistSongHit(this.playlist, this.track);

  final LocalPlaylist playlist;
  final ImportedTrack track;

  @override
  String get name => track.name;
  @override
  String get playlistName => playlist.name;
}

final class PlaylistSearchResults {
  const PlaylistSearchResults(this.playlists, this.localPlaylists, this.songs);

  final List<Playlist> playlists;
  final List<LocalPlaylist> localPlaylists;
  final List<PlaylistSongHit> songs;

  bool get isEmpty =>
      playlists.isEmpty && localPlaylists.isEmpty && songs.isEmpty;
}

/// Search only playlists already available to the user, never the full library.
/// A song in multiple playlists has one hit per source so playback context is
/// explicit. Playlist names and song names are matched independently.
PlaylistSearchResults searchPlaylistContents(
  List<Playlist> playlists,
  LocalCatalog local,
  String query,
) {
  final folded = foldQuery(query);
  if (folded.isEmpty) return const PlaylistSearchResults([], [], []);
  final imported = {for (final track in local.tracks) track.id: track};
  return PlaylistSearchResults(
    [
      for (final playlist in playlists)
        if (containsQuery(playlist.name, folded)) playlist,
    ],
    [
      for (final playlist in local.playlists)
        if (containsQuery(playlist.name, folded)) playlist,
    ],
    [
      for (final playlist in playlists)
        for (var index = 0; index < playlist.tracks.length; index++)
          if (containsQuery(playlist.tracks[index].segments.last, folded))
            LibraryPlaylistSongHit(playlist, playlist.tracks[index], index),
      for (final playlist in local.playlists)
        for (final id in playlist.trackIds)
          if (imported[id] case final track?)
            if (containsQuery(track.name, folded))
              LocalPlaylistSongHit(playlist, track),
    ],
  );
}
