import 'library_path.dart';

enum EntryKind { dir, file }

const audioExtensions = <String>{
  'flac',
  'mp3',
  'wav',
  'ogg',
  'opus',
  'aac',
  'm4a',
  'wma',
};

bool isAudioName(String name) {
  final dot = name.lastIndexOf('.');
  if (dot <= 0 || dot == name.length - 1) {
    return false;
  }
  return audioExtensions.contains(name.substring(dot + 1).toLowerCase());
}

/// A library file that can be liked or placed on a playlist.
bool isLibraryTrack(LibraryPath path) {
  final parsed = LibraryPath.tryParse(path.value);
  if (parsed == null || parsed.value != path.value || parsed.segments.isEmpty) {
    return false;
  }
  for (final segment in parsed.segments) {
    if (segment.startsWith('.')) {
      return false;
    }
  }
  return isAudioName(parsed.segments.last);
}

final class LibraryEntry {
  final String name;
  final LibraryPath path;
  final EntryKind kind;
  final int? sizeBytes;

  const LibraryEntry({
    required this.name,
    required this.path,
    required this.kind,
    this.sizeBytes,
  });

  static LibraryEntry parse(Object? raw, {required LibraryPath parent}) {
    if (raw is! Map) {
      throw const FormatException('entry');
    }
    final name = raw['name'];
    final pathRaw = raw['path'];
    final kindRaw = raw['kind'];
    if (name is! String || pathRaw is! String || kindRaw is! String) {
      throw const FormatException('entry');
    }
    if (name.isEmpty || name.contains('/') || name.contains(r'\') || name.startsWith('.')) {
      throw const FormatException('name');
    }
    final path = LibraryPath.tryParse(pathRaw);
    if (path == null) {
      throw const FormatException('path');
    }
    final expected = parent.value.isEmpty ? name : '${parent.value}/$name';
    if (path.value != expected) {
      throw const FormatException('path');
    }
    switch (kindRaw) {
      case 'dir':
        return LibraryEntry(name: name, path: path, kind: EntryKind.dir);
      case 'file':
        if (!isAudioName(name)) {
          throw const FormatException('audio');
        }
        final size = raw['sizeBytes'];
        if (size is! int || size < 0) {
          throw const FormatException('sizeBytes');
        }
        return LibraryEntry(
          name: name,
          path: path,
          kind: EntryKind.file,
          sizeBytes: size,
        );
      default:
        throw const FormatException('kind');
    }
  }
}

final class LibraryPage {
  final LibraryPath path;
  final List<LibraryEntry> entries;

  const LibraryPage({required this.path, required this.entries});

  static LibraryPage parse(Object? raw) {
    if (raw is! Map) {
      throw const FormatException('page');
    }
    final pathRaw = raw['path'];
    final entriesRaw = raw['entries'];
    if (pathRaw is! String || entriesRaw is! List) {
      throw const FormatException('page');
    }
    final path = LibraryPath.tryParse(pathRaw);
    if (path == null) {
      throw const FormatException('path');
    }
    return LibraryPage(
      path: path,
      entries: [
        for (final item in entriesRaw) LibraryEntry.parse(item, parent: path),
      ],
    );
  }
}
