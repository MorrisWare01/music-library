import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../domain/library_path.dart';
import 'android_download_store.dart';
import 'harmony_download_store.dart';
import 'system_music_directory.dart';

/// Owns platform publication, playable paths and user-facing save locations.
final class UserDownloadStore {
  UserDownloadStore._({
    required this._appDataDir,
    this._fileMusicRoot,
    this._android,
    this._harmony,
    this._namespace = '',
  });

  /// Exercises the real Harmony channel and legacy filesystem on a host runner.
  @visibleForTesting
  factory UserDownloadStore.harmonyForTesting({
    required String appDataDir,
    required String legacyMusicRoot,
    String namespace = '',
  }) => UserDownloadStore._(
    appDataDir: appDataDir,
    fileMusicRoot: legacyMusicRoot,
    harmony: HarmonyDownloadStore(),
    namespace: namespace,
  );

  final String _appDataDir;
  final String? _fileMusicRoot;
  final AndroidDownloadStore? _android;
  final HarmonyDownloadStore? _harmony;
  final Set<String> _userDownloadKeys = {};
  final Map<String, HarmonyDownloadEntry> _publicEntries = {};
  final String _namespace;
  String? scanWarning;

  String get _directoryName {
    final name = Platform.isMacOS
        ? macOSDownloadDirName
        : downloadLibraryDirName;
    return _namespace.isEmpty ? name : p.join(name, 'servers', _namespace);
  }

  String _storedKey(String key) =>
      _namespace.isEmpty ? key : 'servers/$_namespace/$key';
  String? _relativeKey(String key) {
    if (_namespace.isEmpty) return key.startsWith('servers/') ? null : key;
    final prefix = 'servers/$_namespace/';
    return key.startsWith(prefix) ? key.substring(prefix.length) : null;
  }

  static Future<UserDownloadStore> open(
    String appDataDir, {
    String namespace = '',
  }) async {
    if (Platform.isAndroid) {
      final store = UserDownloadStore._(
        appDataDir: appDataDir,
        android: AndroidDownloadStore(),
        namespace: namespace,
      );
      await store.scanPlayablePaths();
      return store;
    }
    final music = await resolveSystemMusicDirectory();
    final store = UserDownloadStore._(
      appDataDir: appDataDir,
      fileMusicRoot: music,
      harmony: Platform.operatingSystem == 'ohos'
          ? HarmonyDownloadStore()
          : null,
      namespace: namespace,
    );
    await Directory(
      downloadLibraryRoot(music, directoryName: store._directoryName),
    ).create(recursive: true);
    return store;
  }

  bool get usesMediaStore => _android != null;
  String? get downloadFailureMessage =>
      _harmony == null ? null : '下载或公共保存失败：请检查网络、空间和文件权限；同名文件不会被覆盖，可重试。';
  Set<String> get userDownloadKeys => Set.unmodifiable(_userDownloadKeys);

  Future<Map<String, String>> scanPlayablePaths({
    bool preserveKnown = false,
  }) async {
    final paths = <String, String>{};
    scanWarning = null;
    if (!preserveKnown) {
      _publicEntries.clear();
      _userDownloadKeys.clear();
    }
    if (_android != null) {
      for (final entry in await _android.scan()) {
        final key = _relativeKey(entry.relativePath);
        if (key != null) paths[key] = entry.uri;
      }
    } else {
      // Legacy private downloads remain discoverable; never move/delete them
      // just because the current platform now publishes to public Downloads.
      final root = _fileMusicRoot;
      if (root != null) {
        final libraryRoot = Directory(
          downloadLibraryRoot(root, directoryName: _directoryName),
        );
        if (await libraryRoot.exists()) {
          await for (final entity in libraryRoot.list(
            recursive: true,
            followLinks: false,
          )) {
            if (entity is! File) continue;
            final full = p.normalize(entity.path);
            if (!p.isWithin(libraryRoot.path, full)) continue;
            final key = p
                .relative(full, from: libraryRoot.path)
                .split(p.separator)
                .join('/');
            if (key.endsWith('.part') ||
                (_namespace.isEmpty && key.startsWith('servers/'))) {
              continue;
            }
            paths[key] = full;
          }
        }
      }
      if (_harmony != null) {
        try {
          for (final entry in await _harmony.scan()) {
            final key = _relativeKey(entry.relativePath);
            if (key == null || LibraryPath.tryParse(key) == null) continue;
            // FileUri.path is supplied and checked by ArkTS, then independently
            // checked in Dart. Never hand a raw document URI to the engine.
            if (!await File(entry.path).exists()) continue;
            paths[key] = entry.path;
            _publicEntries[key] = entry;
          }
        } catch (_) {
          scanWarning = '无法扫描公共下载；已有应用内下载仍可使用，请检查文件访问权限。';
        }
      }
    }
    _userDownloadKeys.addAll(paths.keys);
    return paths;
  }

  String? partialFilePath(String relativePath) {
    if (_android != null || _harmony != null) {
      final parsed = LibraryPath.tryParse(
        _harmony != null ? _storedKey(relativePath) : relativePath,
      );
      if (parsed == null) return null;
      final root = p.normalize(p.join(_appDataDir, '.download-partial'));
      final dest = p.normalize(p.joinAll([root, ...parsed.segments]));
      return p.isWithin(root, dest) ? dest : null;
    }
    final dest = finishedFilePath(relativePath);
    return dest == null ? null : '$dest.part';
  }

  /// A legacy/private destination. Public paths are only returned by publish.
  String? finishedFilePath(String relativePath) {
    final root = _fileMusicRoot;
    if (root == null) return null;
    return downloadDestination(
      root,
      relativePath,
      directoryName: _directoryName,
    );
  }

  String? saveLocation(String relativePath, String? localPath) {
    if (localPath == null) return null;
    final entry = _publicEntries[relativePath];
    if (entry != null && entry.path == localPath) return entry.location;
    if (_harmony != null && localPath == finishedFilePath(relativePath)) {
      return '应用内保存（旧下载）：卸载应用会删除；不在公共下载目录';
    }
    return _android != null
        ? '公共音乐目录：Music/$_directoryName/$relativePath'
        : localPath;
  }

  bool isUserDownload(String relativePath, String localPath) {
    if (_android != null) {
      return _userDownloadKeys.contains(relativePath) &&
          localPath.startsWith('content://');
    }
    final entry = _publicEntries[relativePath];
    if (entry != null && entry.path == localPath) return true;
    final dest = finishedFilePath(relativePath);
    return dest != null && localPath == dest;
  }

  Future<String?> finalizeDownload(
    String relativePath,
    String partialPath,
  ) async {
    if (_harmony != null) {
      final entry = await _harmony.publish(
        relativePath: _storedKey(relativePath),
        tempPath: partialPath,
      );
      _publicEntries[relativePath] = entry;
      _userDownloadKeys.add(relativePath);
      // Publication has committed. A cleanup failure must not turn a real
      // public file into a failed task; leave its private staging for later.
      try {
        await File(partialPath).delete();
      } catch (_) {}
      return entry.path;
    }
    if (_android != null) {
      final uri = await _android.publish(
        relativePath: _storedKey(relativePath),
        tempPath: partialPath,
      );
      final partialFile = File(partialPath);
      if (await partialFile.exists()) await partialFile.delete();
      _userDownloadKeys.add(relativePath);
      return uri;
    }
    final dest = finishedFilePath(relativePath);
    if (dest == null) return null;
    await Directory(p.dirname(dest)).create(recursive: true);
    await File(partialPath).rename(dest);
    _userDownloadKeys.add(relativePath);
    return dest;
  }

  Future<void> removeDownload(String relativePath, {String? localPath}) async {
    if (_harmony != null && _publicEntries.containsKey(relativePath)) {
      await _harmony.delete(_storedKey(relativePath));
      _publicEntries.remove(relativePath);
    }
    final partial = partialFilePath(relativePath);
    if (partial != null && await File(partial).exists()) {
      await File(partial).delete();
    }
    if (_android != null) {
      await _android.delete(_storedKey(relativePath));
    } else {
      final dest = finishedFilePath(relativePath);
      if (dest != null) {
        for (final file in [File(dest), File('$dest.part')]) {
          if (await file.exists()) await file.delete();
        }
      }
    }
    _userDownloadKeys.remove(relativePath);
  }
}
