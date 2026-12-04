import 'dart:io';

import 'package:path/path.dart' as p;

import '../domain/library_path.dart';
import 'android_download_store.dart';
import 'system_music_directory.dart';

/// Resolves paths and MediaStore URIs for user-initiated library downloads.
final class UserDownloadStore {
  UserDownloadStore._({
    required this._appDataDir,
    this._fileMusicRoot,
    this._android,
    this._namespace = '',
    Set<String>? userDownloadKeys,
  }) : _userDownloadKeys = userDownloadKeys ?? {};

  final String _appDataDir;
  final String? _fileMusicRoot;
  final AndroidDownloadStore? _android;
  final Set<String> _userDownloadKeys;

  final String _namespace;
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
      final android = AndroidDownloadStore();
      final store = UserDownloadStore._(
        appDataDir: appDataDir,
        android: android,
        namespace: namespace,
      );
      await store.scanPlayablePaths();
      return store;
    }
    final music = await resolveSystemMusicDirectory();
    final store = UserDownloadStore._(
      appDataDir: appDataDir,
      fileMusicRoot: music,
      namespace: namespace,
    );
    await Directory(
      downloadLibraryRoot(music, directoryName: store._directoryName),
    ).create(recursive: true);
    return store;
  }

  bool get usesMediaStore => _android != null;

  Set<String> get userDownloadKeys => Set.unmodifiable(_userDownloadKeys);

  Future<Map<String, String>> scanPlayablePaths() async {
    if (_android != null) {
      final entries = await _android.scan();
      final paths = <String, String>{};
      for (final entry in entries) {
        final key = _relativeKey(entry.relativePath);
        if (key != null) paths[key] = entry.uri;
      }
      _userDownloadKeys
        ..clear()
        ..addAll(paths.keys);
      return paths;
    }
    final root = _fileMusicRoot;
    if (root == null) {
      return const {};
    }
    final libraryRoot = Directory(
      downloadLibraryRoot(root, directoryName: _directoryName),
    );
    if (!await libraryRoot.exists()) {
      return const {};
    }
    final out = <String, String>{};
    await for (final entity in libraryRoot.list(
      recursive: true,
      followLinks: false,
    )) {
      if (entity is! File) {
        continue;
      }
      final full = p.normalize(entity.path);
      if (!p.isWithin(libraryRoot.path, full)) {
        continue;
      }
      final rel = p.relative(full, from: libraryRoot.path);
      final key = rel.split(p.separator).join('/');
      if (_namespace.isEmpty && key.startsWith('servers/')) continue;
      out[key] = full;
      _userDownloadKeys.add(key);
    }
    return out;
  }

  String? partialFilePath(String relativePath) {
    if (_android != null) {
      final parsed = LibraryPath.tryParse(relativePath);
      if (parsed == null) {
        return null;
      }
      final root = p.normalize(p.join(_appDataDir, '.download-partial'));
      final dest = p.normalize(p.joinAll([root, ...parsed.segments]));
      if (dest != root && !p.isWithin(root, dest)) {
        return null;
      }
      return dest;
    }
    final dest = finishedFilePath(relativePath);
    if (dest == null) {
      return null;
    }
    return '$dest.part';
  }

  String? finishedFilePath(String relativePath) {
    final root = _fileMusicRoot;
    if (root == null) {
      return null;
    }
    return downloadDestination(
      root,
      relativePath,
      directoryName: _directoryName,
    );
  }

  bool isUserDownload(String relativePath, String localPath) {
    if (_android != null) {
      return _userDownloadKeys.contains(relativePath) &&
          localPath.startsWith('content://');
    }
    final dest = finishedFilePath(relativePath);
    return dest != null && localPath == dest;
  }

  Future<String?> finalizeDownload(
    String relativePath,
    String partialPath,
  ) async {
    if (_android != null) {
      final uri = await _android.publish(
        relativePath: _storedKey(relativePath),
        tempPath: partialPath,
      );
      final partialFile = File(partialPath);
      if (await partialFile.exists()) {
        await partialFile.delete();
      }
      _userDownloadKeys.add(relativePath);
      return uri;
    }
    final dest = finishedFilePath(relativePath);
    if (dest == null) {
      return null;
    }
    await Directory(p.dirname(dest)).create(recursive: true);
    await File(partialPath).rename(dest);
    _userDownloadKeys.add(relativePath);
    return dest;
  }

  Future<void> removeDownload(String relativePath, {String? localPath}) async {
    final partial = partialFilePath(relativePath);
    if (partial != null) {
      final partFile = File(partial);
      if (await partFile.exists()) {
        await partFile.delete();
      }
    }
    if (_android != null) {
      await _android.delete(_storedKey(relativePath));
      _userDownloadKeys.remove(relativePath);
      return;
    }
    final dest = finishedFilePath(relativePath);
    if (dest != null) {
      for (final file in [File(dest), File('$dest.part')]) {
        if (await file.exists()) {
          await file.delete();
        }
      }
    }
    _userDownloadKeys.remove(relativePath);
  }
}
