import 'dart:io';

import 'package:flutter/services.dart';

const _channel = MethodChannel('app.music/downloads');

class AndroidDownloadStore {
  Future<List<AndroidDownloadEntry>> scan() async {
    if (!Platform.isAndroid) {
      return const [];
    }
    final raw = await _channel.invokeMethod<List<dynamic>>('scan');
    if (raw == null) {
      return const [];
    }
    return [
      for (final item in raw)
        if (item is Map)
          AndroidDownloadEntry(
            relativePath: item['relativePath'] as String? ?? '',
            uri: item['uri'] as String? ?? '',
          ),
    ].where((e) => e.relativePath.isNotEmpty && e.uri.isNotEmpty).toList();
  }

  Future<String> publish({required String relativePath, required String tempPath}) async {
    final uri = await _channel.invokeMethod<String>('publish', {
      'relativePath': relativePath,
      'tempPath': tempPath,
    });
    if (uri == null || uri.isEmpty) {
      throw StateError('MediaStore publish failed');
    }
    return uri;
  }

  Future<bool> delete(String relativePath) async {
    final ok = await _channel.invokeMethod<bool>('delete', {
      'relativePath': relativePath,
    });
    return ok ?? false;
  }
}

final class AndroidDownloadEntry {
  final String relativePath;
  final String uri;

  const AndroidDownloadEntry({required this.relativePath, required this.uri});
}

bool isAndroidContentUri(String path) =>
    path.startsWith('content://');