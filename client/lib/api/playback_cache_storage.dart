import 'dart:io';

import 'package:path/path.dart' as p;

import '../domain/library_entry.dart';
import '../domain/library_path.dart';

/// Capacity policy for automatic playback cache only, never user downloads.
/// Audio/partial bytes count toward the budget; small validator sidecars do not.
/// The coordinator supplies the single writer, so admission reserves the final
/// file size, including bytes already present in its partial.
final class PlaybackCacheStorage {
  PlaybackCacheStorage({
    required this.documentsDir,
    required this.maxSizeBytes,
    this.onEvicted,
  });

  final String documentsDir;
  final int maxSizeBytes;
  final void Function(String key, String filePath)? onEvicted;
  final Set<String> _retained = {};
  final Set<String> _evicting = {};
  Future<void> _pending = Future<void>.value();
  bool _closed = false;

  /// Synchronous lease: a path returned to a queue must not disappear later.
  /// Keep leases for the coordinator's lifetime, including old engine queues
  /// which can still have serialized transport commands in flight.
  bool retain(String key) {
    if (_closed || _evicting.contains(key)) return false;
    _retained.add(key);
    return true;
  }

  void close() => _closed = true;

  Future<T> _serialize<T>(Future<T> Function() operation) {
    final result = _pending.then((_) => operation());
    _pending = result.then<void>((_) {}, onError: (Object _, StackTrace __) {});
    return result;
  }

  Future<void> touch(String key) => _serialize(() async {
    if (_closed) return;
    final path = playbackCacheDestination(documentsDir, key);
    if (path == null) return;
    try {
      // Only touch an entry discovered under the dedicated cache directory;
      // do not follow symbolic links to imported music or user downloads.
      final root = playbackCacheRoot(documentsDir);
      if (await FileSystemEntity.type(root, followLinks: false) !=
          FileSystemEntityType.directory) {
        return;
      }
      if (await FileSystemEntity.type(path, followLinks: false) !=
          FileSystemEntityType.file) {
        return;
      }
      final resolvedRoot = await Directory(root).resolveSymbolicLinks();
      final resolvedPath = await File(path).resolveSymbolicLinks();
      if (!_closed && p.isWithin(resolvedRoot, resolvedPath)) {
        await File(path).setLastModified(DateTime.now());
      }
    } on FileSystemException {
      // Recency is best-effort and must never interrupt playback.
    }
  });

  /// Reject unknown or oversized files before evicting anything. When pinned
  /// files prevent admission, stream normally rather than breaking a queue.
  Future<bool> makeRoom(String key, int? totalBytes) => _serialize(() async {
    if (_closed ||
        totalBytes == null ||
        totalBytes < 0 ||
        totalBytes > maxSizeBytes ||
        !isAudioName(key) ||
        playbackCacheDestination(documentsDir, key) == null) {
      return false;
    }
    try {
      final entries = await _entries();
      if (_closed || entries == null) return false;
      var required = totalBytes;
      final candidates = <_CacheEntry>[];
      for (final entry in entries) {
        if (entry.key == key) continue;
        required += entry.bytes;
        if (!_retained.contains(entry.key)) candidates.add(entry);
      }
      if (required <= maxSizeBytes) return true;
      if (required - candidates.fold<int>(0, (n, entry) => n + entry.bytes) >
          maxSizeBytes) {
        return false;
      }
      candidates.sort((a, b) => a.modified.compareTo(b.modified));
      for (final entry in candidates) {
        if (_closed) return false;
        // Retain may have been called while an earlier deletion was awaited.
        if (_retained.contains(entry.key)) continue;
        _evicting.add(entry.key);
        try {
          // Withdraw the app's path synchronously before awaiting deletion.
          // New source resolution can no longer acquire this local path.
          onEvicted?.call(entry.key, entry.complete.path);
          for (final file in entry.files) {
            if (await file.exists()) await file.delete();
          }
          final metadata = File('${entry.complete.path}.part.json');
          if (await metadata.exists()) await metadata.delete();
        } finally {
          _evicting.remove(entry.key);
        }
        required -= entry.bytes;
        if (required <= maxSizeBytes) return true;
      }
      return false;
    } on FileSystemException {
      // Locked files, full disks and missing directories disable this prefetch,
      // not playback. A later admission re-scans actual disk contents.
      return false;
    }
  });

  Future<List<_CacheEntry>?> _entries() async {
    final root = playbackCacheRoot(documentsDir);
    final type = await FileSystemEntity.type(root, followLinks: false);
    if (type == FileSystemEntityType.notFound) return [];
    if (type != FileSystemEntityType.directory) return null;
    final entries = <String, _CacheEntry>{};
    await for (final entity in Directory(
      root,
    ).list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      var key = p
          .relative(entity.path, from: root)
          .replaceAll(p.separator, '/');
      if (key.endsWith('.part')) key = key.substring(0, key.length - 5);
      if (!isAudioName(key) || LibraryPath.tryParse(key) == null) continue;
      final stat = await entity.stat();
      if (stat.type != FileSystemEntityType.file) continue;
      final entry = entries.putIfAbsent(
        key,
        () => _CacheEntry(
          key,
          File(playbackCacheDestination(documentsDir, key)!),
          stat.modified,
        ),
      );
      entry.files.add(entity);
      entry.bytes += stat.size;
      if (stat.modified.isAfter(entry.modified)) entry.modified = stat.modified;
    }
    return entries.values.toList();
  }
}

final class _CacheEntry {
  _CacheEntry(this.key, this.complete, this.modified);
  final String key;
  final File complete;
  DateTime modified;
  int bytes = 0;
  final List<File> files = [];
}
