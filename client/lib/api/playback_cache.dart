import 'dart:async';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'audio_fetch.dart';
import 'library_client.dart';
import 'playback_cache_storage.dart';
import '../diagnostics/diagnostic_event.dart';
import '../domain/library_entry.dart';
import '../domain/library_path.dart';
import '../domain/playback_tuning.dart';

typedef PlaybackCacheReady = void Function(String libraryKey, String filePath);

/// One background writer at a time, yielding the connection to active playback
/// whenever it buffers. Repeated progress snapshots do not invalidate jobs.
final class PlaybackCacheCoordinator {
  PlaybackCacheCoordinator({
    required this.documentsDir,
    this.onReady,
    this.onEvicted,
    this.onDiagnostic,
    int maxSizeBytes = defaultPlaybackCacheBytes,
    this.resumeDelay = const Duration(seconds: 2),
    this.failureCooldown = const Duration(seconds: 30),
  }) : _maxSizeBytes = maxSizeBytes {
    _storage = PlaybackCacheStorage(
      documentsDir: documentsDir,
      maxSizeBytes: maxSizeBytes,
      onEvicted: (key, path) {
        _ready.remove(key);
        if (!_disposed) onEvicted?.call(key, path);
      },
    );
  }

  final String documentsDir;
  final PlaybackCacheReady? onReady;
  final PlaybackCacheReady? onEvicted;
  final DiagnosticEvent? onDiagnostic;
  final int _maxSizeBytes;
  late final PlaybackCacheStorage _storage;
  final Map<String, DateTime> _lastTouch = {};
  final Duration resumeDelay;
  final Duration failureCooldown;

  Uri? _base;
  List<LibraryPath> _targets = const [];
  final Set<String> _ready = {};
  final Map<String, DateTime> _retryAfter = {};
  AudioFetchHandle? _active;
  String? _activeKey;
  Timer? _resumeTimer;
  Timer? _retryTimer;
  bool _buffering = false;
  bool _paused = false;
  bool _running = false;
  bool _disposed = false;

  static Future<Map<String, String>> scanIndex(String documentsDir) async {
    final root = playbackCacheRoot(documentsDir);
    final dir = Directory(root);
    if (!await dir.exists()) return const {};
    final found = <String, String>{};
    await for (final entity in dir.list(recursive: true, followLinks: false)) {
      if (entity is! File) continue;
      final rel = p
          .relative(entity.path, from: root)
          .replaceAll(p.separator, '/');
      if (LibraryPath.tryParse(rel) != null && isAudioName(rel)) {
        found[rel] = entity.path;
      }
    }
    return found;
  }

  /// Retain any cached path handed to an engine queue for this session.
  bool retain(String key) => !_disposed && _storage.retain(key);

  /// Called on snapshots, but at most one disk recency update per minute/key.
  void touch(String key) {
    if (_disposed) return;
    final now = DateTime.now();
    final previous = _lastTouch[key];
    if (previous != null &&
        now.difference(previous) < const Duration(minutes: 1)) {
      return;
    }
    _lastTouch[key] = now;
    unawaited(_storage.touch(key));
  }

  void dispose() {
    _disposed = true;
    _storage.close();
    _resumeTimer?.cancel();
    _retryTimer?.cancel();
    _active?.cancelRequested = true;
    _targets = const [];
  }

  /// Yield for native buffering OR low remote headroom; the app supplies the
  /// hysteresis policy. Wait for stable headroom before resuming network IO.
  void setBuffering(bool buffering, {Duration? headroom}) {
    if (_disposed || _buffering == buffering) return;
    _buffering = buffering;
    onDiagnostic?.call(buffering ? 'prefetch_yield' : 'prefetch_resume', {
      'ahead_ms': headroom?.inMilliseconds,
    });
    _resumeTimer?.cancel();
    if (buffering) {
      _paused = true;
      _active?.cancelRequested = true;
    } else {
      _resumeTimer = Timer(resumeDelay, () {
        _paused = false;
        _pump();
      });
    }
  }

  void sync(Uri base, List<LibraryPath> remotePaths) {
    if (_disposed) return;
    final want = remotePaths.map((item) => item.value).toSet();
    if (_base != base) {
      _active?.cancelRequested = true;
      _ready.clear();
      _retryAfter.clear();
    }
    _base = base;
    _targets = _maxSizeBytes == 0
        ? const []
        : remotePaths.where((path) => want.remove(path.value)).toList();
    final keys = _targets.map((path) => path.value).toSet();
    _ready.removeWhere((key) => !keys.contains(key));
    _retryAfter.removeWhere((key, _) => !keys.contains(key));
    if (!keys.contains(_activeKey)) _active?.cancelRequested = true;
    _pump();
  }

  void _pump() {
    if (_running || _disposed || _paused || _base == null) return;
    _running = true;
    unawaited(_drain());
  }

  Future<void> _drain() async {
    try {
      while (!_disposed && !_paused) {
        _retryTimer?.cancel();
        LibraryPath? target;
        DateTime? earliestRetry;
        final now = DateTime.now();
        for (final path in _targets) {
          if (_ready.contains(path.value)) continue;
          final retry = _retryAfter[path.value];
          if (retry != null && retry.isAfter(now)) {
            if (earliestRetry == null || retry.isBefore(earliestRetry)) {
              earliestRetry = retry;
            }
            continue;
          }
          target = path;
          break;
        }
        if (target == null) {
          if (earliestRetry != null) {
            _retryTimer = Timer(earliestRetry.difference(now), _pump);
          }
          return;
        }
        final key = target.value;
        final dest = playbackCacheDestination(documentsDir, key);
        if (dest == null || !isAudioName(key)) {
          _ready.add(key);
          continue;
        }
        final base = _base!;
        final handle = AudioFetchHandle();
        _active = handle;
        _activeKey = key;
        var policySkipped = false;
        onDiagnostic?.call('fetch_start', const {});
        final ok = await fetchAudioToFile(
          uri: audioUri(base, target),
          destinationPath: dest,
          handle: handle,
          onDiagnostic: onDiagnostic,
          admit: (total) {
            if (total == null || total > _maxSizeBytes) {
              policySkipped = true;
              return Future.value(false);
            }
            return _storage.makeRoom(key, total);
          },
        );
        _active = null;
        _activeKey = null;
        if (_disposed) return;
        if (handle.cancelRequested ||
            base != _base ||
            !_targets.any((path) => path.value == key)) {
          continue;
        }
        if (ok) {
          onDiagnostic?.call('cache_ready', const {});
          _ready.add(key);
          _retryAfter.remove(key);
          onReady?.call(key, dest);
        } else if (policySkipped) {
          onDiagnostic?.call('cache_skipped', const {});
          // No header re-fetch every cooldown for an inherently ineligible file.
          _ready.add(key);
        } else {
          onDiagnostic?.call('cache_failed', const {});
          // Progress snapshots must not turn failures into a request storm.
          _retryAfter[key] = DateTime.now().add(failureCooldown);
        }
      }
    } finally {
      _running = false;
    }
  }
}
