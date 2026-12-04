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
    Set<String>? userDownloadKeys,
  }) : _userDownloadKeys = userDownloadKeys ?? {};

  final String _appDataDir;
  final String? _fileMusicRoot;
  final AndroidDownloadStore? _android;
  final Set<String> _userDownloadKeys;

  static String get _directoryName =>
      Platform.isMacOS ? macOSDownloadDirName : downloadLibraryDirName;

  static Future<UserDownloadStore> open(String appDataDir) async {
    if (Platform.isAndroid) {
      final android = AndroidDownloadStore();
      final entries = await android.scan();
      final keys = {for (final e in entries) e.relativePath};
      return UserDownloadStore._(
        appDataDir: appDataDir,
        android: android,
        userDownloadKeys: keys,
      );
    }
    final music = await resolveSystemMusicDirectory();
    await Directory(
      downloadLibraryRoot(music, directoryName: _directoryName),
    ).create(recursive: true);
    return UserDownloadStore._(appDataDir: appDataDir, fileMusicRoot: music);
  }

  bool get usesMediaStore => _android != null;

  Set<String> get userDownloadKeys => Set.unmodifiable(_userDownloadKeys);

  Future<Map<String, String>> scanPlayablePaths() async {
    if (_android != null) {
      final entries = await _android.scan();
      _userDownloadKeys
        ..clear()
        ..addAll(entries.map((e) => e.relativePath));
      return {for (final e in entries) e.relativePath: e.uri};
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
    await for (final entity in libraryRoot.list(recursive: true, followLinks: false)) {
      if (entity is! File) {
        continue;
      }
      final full = p.normalize(entity.path);
      if (!p.isWithin(libraryRoot.path, full)) {
        continue;
      }
      final rel = p.relative(full, from: libraryRoot.path);
      final key = rel.split(p.separator).join('/');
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

  Future<String?> finalizeDownload(String relativePath, String partialPath) async {
    if (_android != null) {
      final uri = await _android.publish(
        relativePath: relativePath,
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
      await _android.delete(relativePath);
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