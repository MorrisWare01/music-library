import 'dart:convert';

import 'queue.dart';

const sessionPlaybackPrefKey = 'session_playback';

/// Persisted playback context for restoring queue, playlist selection, and UI.
/// [phase] reflects the last session; the app always restores in [PlaybackPhase.paused]
/// without starting playback until the user presses play.
final class StoredSessionPlayback {
  final String kind;
  final String? playlistId;
  final String? localPlaylistId;
  final String? libraryDir;
  final List<String> trackPaths;
  final String currentPath;
  final String? openLibraryPlaylistId;
  final String? openLocalPlaylistId;
  final PlaybackPhase phase;
  final Duration position;

  const StoredSessionPlayback({
    required this.kind,
    this.playlistId,
    this.localPlaylistId,
    this.libraryDir,
    this.trackPaths = const [],
    required this.currentPath,
    this.openLibraryPlaylistId,
    this.openLocalPlaylistId,
    this.phase = PlaybackPhase.paused,
    this.position = Duration.zero,
  });

  Map<String, dynamic> toJson() => {
    'kind': kind,
    if (playlistId != null) 'playlistId': playlistId,
    if (localPlaylistId != null) 'localPlaylistId': localPlaylistId,
    if (libraryDir != null) 'libraryDir': libraryDir,
    if (trackPaths.isNotEmpty) 'trackPaths': trackPaths,
    'currentPath': currentPath,
    if (openLibraryPlaylistId != null)
      'openLibraryPlaylistId': openLibraryPlaylistId,
    if (openLocalPlaylistId != null) 'openLocalPlaylistId': openLocalPlaylistId,
    'phase': phase.name,
    'positionMs': position.isNegative ? 0 : position.inMilliseconds,
  };

  static StoredSessionPlayback? decode(String? raw) {
    if (raw == null || raw.isEmpty) {
      return null;
    }
    try {
      final map = jsonDecode(raw);
      if (map is! Map<String, dynamic>) {
        return null;
      }
      return fromJson(map);
    } catch (_) {
      return null;
    }
  }

  static StoredSessionPlayback? fromJson(Map<String, dynamic> json) {
    final kind = json['kind'];
    final currentPath = json['currentPath'];
    if (kind is! String || kind.isEmpty || currentPath is! String) {
      return null;
    }
    if (currentPath.isEmpty) {
      return null;
    }
    final phaseName = json['phase'];
    final phase = phaseName is String
        ? playbackPhaseFromName(phaseName)
        : PlaybackPhase.paused;
    final trackPaths = <String>[
      if (json['trackPaths'] is List)
        for (final item in json['trackPaths'] as List)
          if (item is String && item.isNotEmpty) item,
    ];
    return StoredSessionPlayback(
      kind: kind,
      playlistId: json['playlistId'] as String?,
      localPlaylistId: json['localPlaylistId'] as String?,
      libraryDir: json['libraryDir'] as String?,
      trackPaths: trackPaths,
      currentPath: currentPath,
      openLibraryPlaylistId: json['openLibraryPlaylistId'] as String?,
      openLocalPlaylistId: json['openLocalPlaylistId'] as String?,
      phase: phase,
      position: Duration(
        milliseconds:
            json['positionMs'] is int && (json['positionMs'] as int) > 0
            ? json['positionMs'] as int
            : 0,
      ),
    );
  }
}

PlaybackPhase playbackPhaseFromName(String? raw) {
  for (final phase in PlaybackPhase.values) {
    if (phase.name == raw) {
      return phase;
    }
  }
  return PlaybackPhase.paused;
}
