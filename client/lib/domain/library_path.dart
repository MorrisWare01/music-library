import 'package:path/path.dart' as p;

/// A relative POSIX path inside the music library. The root is empty.
final class LibraryPath {
  final String value;

  const LibraryPath(this.value);

  static LibraryPath? tryParse(String raw) {
    if (raw.contains(r'\') || raw.contains('\u0000')) {
      return null;
    }
    if (raw.isEmpty) {
      return const LibraryPath('');
    }
    if (raw.startsWith('/')) {
      return null;
    }
    final segments = raw.split('/');
    for (final segment in segments) {
      if (segment.isEmpty || segment == '.' || segment == '..') {
        return null;
      }
    }
    return LibraryPath(segments.join('/'));
  }

  List<String> get segments => value.isEmpty ? const [] : value.split('/');

  LibraryPath? get parent {
    final parts = segments;
    if (parts.isEmpty) {
      return null;
    }
    if (parts.length == 1) {
      return const LibraryPath('');
    }
    return LibraryPath(parts.sublist(0, parts.length - 1).join('/'));
  }
}

/// User downloads live under this folder inside the system Music directory.
const downloadLibraryDirName = '音乐库';

/// Matches macOS Runner/Configs/AppInfo.xcconfig PRODUCT_NAME.
const macOSDownloadDirName = '音乐库';

String downloadLibraryRoot(
  String systemMusicDir, {
  String directoryName = downloadLibraryDirName,
}) {
  return p.normalize(p.join(systemMusicDir, directoryName));
}

/// Local file for a library path, or null when the path is not safe to join.
String? downloadDestination(
  String systemMusicDir,
  String relativePath, {
  String directoryName = downloadLibraryDirName,
}) {
  final parsed = LibraryPath.tryParse(relativePath);
  if (parsed == null) {
    return null;
  }
  final root = downloadLibraryRoot(systemMusicDir, directoryName: directoryName);
  final dest = p.normalize(p.joinAll([root, ...parsed.segments]));
  if (dest != root && !p.isWithin(root, dest)) {
    return null;
  }
  return dest;
}

String playbackCacheRoot(String appDataDir) {
  return p.normalize(p.join(appDataDir, 'music', '.playback-cache'));
}

/// Background playback cache path for a library file, or null when unsafe to join.
String? playbackCacheDestination(String appDataDir, String relativePath) {
  final parsed = LibraryPath.tryParse(relativePath);
  if (parsed == null) {
    return null;
  }
  final root = playbackCacheRoot(appDataDir);
  final dest = p.normalize(p.joinAll([root, ...parsed.segments]));
  if (dest != root && !p.isWithin(root, dest)) {
    return null;
  }
  return dest;
}
