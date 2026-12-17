import 'dart:io';

import 'package:flutter/services.dart';

/// Public documents remain URIs in the bridge. The native FileUri conversion
/// also supplies a readable filesystem path for the existing offline source.
final class HarmonyDownloadEntry {
  const HarmonyDownloadEntry({
    required this.relativePath,
    required this.uri,
    required this.path,
    required this.location,
  });

  final String relativePath;
  final String uri;
  final String path;
  final String location;

  factory HarmonyDownloadEntry.fromMap(Map<dynamic, dynamic> map) {
    final entry = HarmonyDownloadEntry(
      relativePath: map['relativePath'] as String? ?? '',
      uri: map['uri'] as String? ?? '',
      path: map['path'] as String? ?? '',
      location: map['location'] as String? ?? '',
    );
    if (entry.relativePath.isEmpty ||
        !entry.uri.startsWith('file://') ||
        !entry.path.startsWith('/') ||
        entry.location.isEmpty) {
      throw StateError('Invalid public download result');
    }
    return entry;
  }
}

final class HarmonyDownloadStore {
  static const channel = MethodChannel('app.music/harmony_downloads');

  Future<List<HarmonyDownloadEntry>> scan() async {
    final raw = await channel.invokeMethod<List<dynamic>>('scan');
    if (raw == null) throw StateError('Public download scan failed');
    return [
      for (final item in raw)
        HarmonyDownloadEntry.fromMap(item as Map<dynamic, dynamic>),
    ];
  }

  Future<HarmonyDownloadEntry> publish({
    required String relativePath,
    required String tempPath,
  }) async {
    final raw = await channel.invokeMapMethod<dynamic, dynamic>('publish', {
      'relativePath': relativePath,
      'tempPath': tempPath,
    });
    if (raw == null) throw StateError('Public download publication failed');
    final entry = HarmonyDownloadEntry.fromMap(raw);
    if (entry.relativePath != relativePath ||
        await File(entry.path).length() != await File(tempPath).length()) {
      throw StateError('Public download is not readable');
    }
    return entry;
  }

  Future<void> delete(String relativePath) async {
    final deleted = await channel.invokeMethod<bool>('delete', {
      'relativePath': relativePath,
    });
    if (deleted != true) throw StateError('Public download deletion failed');
  }
}
