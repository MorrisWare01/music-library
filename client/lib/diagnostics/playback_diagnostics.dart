import 'dart:async';
import 'dart:convert';
import 'dart:io';

import '../engine/playback_engine.dart';
import '../domain/track.dart';

/// A bounded, local-only event ring. Persist a snapshot in batches, never on
/// every position tick. Only explicitly whitelisted primitive fields survive;
/// raw decoder errors, URIs, headers, track names and paths are never recorded.
final class PlaybackDiagnostics {
  PlaybackDiagnostics({
    required this.directory,
    this.maxBytes = 128 * 1024,
    this.maxRecords = 256,
    this.flushDelay = const Duration(seconds: 2),
  });

  final String directory;
  final int maxBytes;
  final int maxRecords;
  final Duration flushDelay;
  final List<Map<String, Object>> _records = [];
  Timer? _timer;
  Future<void> _writes = Future.value();
  bool _closed = false;
  bool _writing = false;
  bool _dirty = false;
  String? _track;
  Object? _source;
  int _trackNumber = 0;
  String? _state;
  DateTime? _lastSample;
  DateTime? _bufferingSince;

  static const _events = {
    'playback',
    'buffer_start',
    'buffer_end',
    'player_error',
    'audio_device_changed',
    'prefetch_yield',
    'prefetch_resume',
    'fetch_start',
    'fetch_attempt',
    'fetch_headers',
    'fetch_end',
    'fetch_retry',
    'fetch_cancel',
    'cache_ready',
    'cache_failed',
    'cache_skipped',
  };
  static const _numbers = {
    'track',
    'position_ms',
    'duration_ms',
    'ahead_ms',
    'elapsed_ms',
    'bytes',
    'total_bytes',
    'bytes_per_second',
    'attempt',
    'status',
  };

  static Map<String, Object> _sanitize(String event, Map values, DateTime at) {
    final entry = <String, Object>{
      'at': at.toUtc().toIso8601String(),
      'event': event,
    };
    for (final key in _numbers) {
      final value = values[key];
      if (value is num && value.isFinite) entry[key] = value;
    }
    for (final key in ['buffering', 'success', 'cancelled']) {
      if (values[key] is bool) entry[key] = values[key] as bool;
    }
    if (const ['local', 'remote', 'none'].contains(values['source'])) {
      entry['source'] = values['source'] as String;
    }
    if (const [
      'idle',
      'loading',
      'playing',
      'paused',
    ].contains(values['phase'])) {
      entry['phase'] = values['phase'] as String;
    }
    return entry;
  }

  void record(String event, [Map<String, Object?> values = const {}]) {
    if (_closed || !_events.contains(event)) return;
    _records.add(_sanitize(event, values, DateTime.now()));
    while (_records.length > maxRecords ||
        (_records.isNotEmpty && utf8.encode(_encode()).length > maxBytes)) {
      _records.removeAt(0);
    }
    _dirty = true;
    _timer ??= Timer(flushDelay, () {
      _timer = null;
      unawaited(flush());
    });
  }

  void sample(PlaybackSnapshot snapshot) {
    final track = snapshot.track;
    final now = DateTime.now();
    final changed =
        _track != track?.relativePath.value || _source != track?.source;
    if (changed) {
      if (_bufferingSince != null) {
        record('buffer_end', {
          'track': _trackNumber,
          'elapsed_ms': now.difference(_bufferingSince!).inMilliseconds,
        });
        _bufferingSince = null;
      }
      _track = track?.relativePath.value;
      _source = track?.source;
      _trackNumber++;
    }
    final state = '${snapshot.phase.name}:${snapshot.buffering}';
    if (snapshot.buffering && _bufferingSince == null) {
      _bufferingSince = now;
      record('buffer_start', {
        'track': _trackNumber,
        'position_ms': snapshot.position.inMilliseconds,
      });
    } else if (!snapshot.buffering && _bufferingSince != null) {
      record('buffer_end', {
        'track': _trackNumber,
        'elapsed_ms': now.difference(_bufferingSince!).inMilliseconds,
      });
      _bufferingSince = null;
    }
    if (!changed &&
        state == _state &&
        _lastSample != null &&
        now.difference(_lastSample!) < const Duration(seconds: 10)) {
      return;
    }
    _state = state;
    _lastSample = now;
    record('playback', {
      'track': _trackNumber,
      'source': track == null
          ? 'none'
          : track.source is LocalSource
          ? 'local'
          : 'remote',
      'phase': snapshot.phase.name,
      'buffering': snapshot.buffering,
      'position_ms': snapshot.position.inMilliseconds,
      'duration_ms': snapshot.duration?.inMilliseconds,
      'ahead_ms': snapshot.bufferedUntil == null
          ? null
          : (snapshot.bufferedUntil! - snapshot.position).inMilliseconds,
    });
  }

  String _encode() => jsonEncode({'schema': 1, 'events': _records});

  /// Retains the previous run's bounded file for intermittent startup/restart
  /// failures. Previous files are sanitized again before export.
  Future<void> initialize() async {
    try {
      await Directory(directory).create(recursive: true);
      final previous = File('$directory/previous.json');
      if (await previous.exists() && await previous.length() > maxBytes) {
        await previous.delete();
      }
      final file = File('$directory/playback.json');
      if (await file.exists()) {
        if (await file.length() <= maxBytes) {
          await file.rename('$directory/previous.json');
        } else {
          await file.delete();
        }
      }
    } on FileSystemException {
      /* Diagnostics cannot prevent startup. */
    }
  }

  Future<void> flush() {
    _timer?.cancel();
    _timer = null;
    if (_writing || !_dirty) return _writes;
    _writing = true;
    _writes = _writes.then((_) async {
      try {
        // Coalesce updates arriving during slow disk IO instead of building an
        // unbounded queue of snapshots. At most one payload is in flight.
        while (_dirty) {
          _dirty = false;
          final payload = _encode();
          try {
            await Directory(directory).create(recursive: true);
            final temp = File('$directory/playback.tmp');
            await temp.writeAsString(payload, flush: true);
            await temp.rename('$directory/playback.json');
          } on FileSystemException {
            // Full/locked disk must not affect playback.
          }
        }
      } finally {
        _writing = false;
      }
    });
    return _writes;
  }

  Future<String> export() async {
    await flush();
    Object? previous;
    try {
      final file = File('$directory/previous.json');
      if (await file.exists() && await file.length() <= maxBytes) {
        final decoded = jsonDecode(await file.readAsString());
        if (decoded is Map && decoded['events'] is List) {
          previous = {
            'schema': 1,
            'events': [
              for (final entry in (decoded['events'] as List).take(maxRecords))
                if (entry is Map &&
                    _events.contains(entry['event']) &&
                    entry['at'] is String &&
                    DateTime.tryParse(entry['at']) != null)
                  _sanitize(
                    entry['event'] as String,
                    entry,
                    DateTime.parse(entry['at']),
                  ),
            ],
          };
        }
      }
    } on FileSystemException {
      // Current in-memory ring remains exportable.
    } on FormatException {
      // Ignore corrupt or manually replaced previous-run files.
    }
    return jsonEncode({
      'schema': 1,
      'current': jsonDecode(_encode()),
      if (previous != null) 'previous': previous,
    });
  }

  Future<void> close() async {
    _closed = true;
    await flush();
  }
}
