import 'library_entry.dart';
import 'library_path.dart';
import 'playlists.dart';

String foldQuery(String raw) => raw.trim().toLowerCase();

bool containsQuery(String name, String query) {
  final folded = foldQuery(query);
  if (folded.isEmpty) {
    return true;
  }
  return name.toLowerCase().contains(folded);
}

List<Playlist> filterPlaylists(List<Playlist> items, String query) {
  final folded = foldQuery(query);
  if (folded.isEmpty) {
    return items;
  }
  return [
    for (final item in items)
      if (containsQuery(item.name, folded) ||
          item.tracks.any((track) => containsQuery(track.segments.last, folded)))
        item,
  ];
}

List<LibraryPath> filterTracks(List<LibraryPath> tracks, String query) {
  final folded = foldQuery(query);
  if (folded.isEmpty) {
    return tracks;
  }
  return [for (final track in tracks) if (containsQuery(track.segments.last, folded)) track];
}

final class LibraryHit {
  final String name;
  final LibraryPath path;
  final EntryKind kind;
  final int? sizeBytes;

  const LibraryHit({
    required this.name,
    required this.path,
    required this.kind,
    this.sizeBytes,
  });

  static LibraryHit parse(Object? raw) {
    if (raw is! Map) {
      throw const FormatException('hit');
    }
    final name = raw['name'];
    final pathRaw = raw['path'];
    final kindRaw = raw['kind'];
    if (name is! String || pathRaw is! String || kindRaw is! String) {
      throw const FormatException('hit');
    }
    final path = LibraryPath.tryParse(pathRaw);
    if (path == null || path.segments.isEmpty || path.segments.last != name) {
      throw const FormatException('path');
    }
    switch (kindRaw) {
      case 'dir':
        return LibraryHit(name: name, path: path, kind: EntryKind.dir);
      case 'file':
        if (!isLibraryTrack(path)) {
          throw const FormatException('audio');
        }
        final size = raw['sizeBytes'];
        if (size is! int || size < 0) {
          throw const FormatException('sizeBytes');
        }
        return LibraryHit(name: name, path: path, kind: EntryKind.file, sizeBytes: size);
      default:
        throw const FormatException('kind');
    }
  }
}

final class LibrarySearch {
  final String query;
  final List<LibraryHit> hits;

  const LibrarySearch({required this.query, required this.hits});

  static LibrarySearch parse(Object? raw) {
    if (raw is! Map) {
      throw const FormatException('search');
    }
    final query = raw['query'];
    final entries = raw['entries'];
    if (query is! String || entries is! List) {
      throw const FormatException('search');
    }
    return LibrarySearch(
      query: query,
      hits: [for (final item in entries) LibraryHit.parse(item)],
    );
  }
}
