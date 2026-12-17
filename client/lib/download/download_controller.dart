import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path/path.dart' as p;

import '../api/library_client.dart';
import '../device/user_download_store.dart';
import '../domain/download.dart';
import '../domain/library_path.dart';

abstract class DownloadStorage {
  String? partialPath(String key);
  Future<String?> publish(String key, String partial);
  Future<void> remove(String key, String? localPath);
}

class UserDownloadStorage implements DownloadStorage {
  UserDownloadStorage(this.store);
  final UserDownloadStore store;
  @override
  String? partialPath(String key) => store.partialFilePath(key);
  @override
  Future<String?> publish(String key, String partial) =>
      store.finalizeDownload(key, partial);
  @override
  Future<void> remove(String key, String? localPath) =>
      store.removeDownload(key, localPath: localPath);
}

class DownloadState {
  const DownloadState({
    this.statuses = const {},
    this.titles = const {},
    this.order = const [],
    this.files = const {},
  });
  final Map<String, DownloadStatus> statuses;
  final Map<String, String> titles;
  final List<String> order;
  final Map<String, String> files;
}

class _Job {
  final client = HttpClient();
  bool paused = false;
  bool cancelled = false;
  bool publishing = false;
  final done = Completer<void>();
}

final downloadProvider = NotifierProvider<DownloadController, DownloadState>(
  DownloadController.new,
);

/// Scope-owned tasks: no BuildContext, Widget state, or playback engine access.
class DownloadController extends Notifier<DownloadState> {
  final _jobs = <String, _Job>{};
  final _removing = <String>{};
  final _publicationPending = <String>{};
  DownloadStorage? _storage;
  Uri? _base;

  @override
  DownloadState build() {
    ref.onDispose(() {
      for (final job in _jobs.values) {
        job.cancelled = true;
        job.client.close(force: true);
      }
    });
    return const DownloadState();
  }

  /// Stop accepting work before cancelling and draining every writer. Completed
  /// files remain on disk; partial tasks cannot publish into the next server.
  Future<void> disconnect() async {
    _base = null;
    final jobs = _jobs.values.toList();
    for (final job in jobs) {
      job.cancelled = true;
      job.client.close(force: true);
    }
    await Future.wait(jobs.map((job) => job.done.future));
    while (_removing.isNotEmpty) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    if (ref.mounted) state = const DownloadState();
  }

  void configure(
    Uri? base,
    DownloadStorage storage,
    Map<String, String> files,
  ) {
    if (_jobs.isNotEmpty || _removing.isNotEmpty) {
      throw StateError('Downloads are active');
    }
    _base = base;
    _storage = storage;
    _publicationPending.clear();
    state = DownloadState(
      order: List.unmodifiable(files.keys),
      statuses: Map.unmodifiable({
        for (final key in files.keys) key: const DownloadDone(),
      }),
      files: Map.unmodifiable(files),
    );
  }

  /// Merge a fresh disk scan without cancelling active tasks or dropping files
  /// when platform access is temporarily unavailable.
  void discover(Map<String, String> files) {
    for (final entry in files.entries) {
      if (_jobs.containsKey(entry.key) ||
          _removing.contains(entry.key) ||
          state.files.containsKey(entry.key)) {
        continue;
      }
      _status(
        entry.key,
        entry.key.split('/').last,
        const DownloadDone(),
        file: entry.value,
      );
    }
  }

  void _status(String key, String name, DownloadStatus status, {String? file}) {
    if (!ref.mounted) return;
    state = DownloadState(
      statuses: Map.unmodifiable({...state.statuses, key: status}),
      titles: Map.unmodifiable({...state.titles, key: name}),
      order: List.unmodifiable([
        ...state.order,
        if (!state.order.contains(key)) key,
      ]),
      files: Map.unmodifiable({...state.files, if (file != null) key: file}),
    );
  }

  void pause(String key) {
    final job = _jobs[key];
    if (job == null || job.cancelled || job.publishing) return;
    job.paused = true;
    // Interrupt even if the server has stopped sending chunks.
    job.client.close(force: true);
  }

  Future<void> start(LibraryPath path, {required String name}) async {
    final base = _base;
    final storage = _storage;
    final key = path.value;
    if (base == null ||
        storage == null ||
        _jobs.containsKey(key) ||
        _removing.contains(key) ||
        state.files.containsKey(key)) {
      return;
    }
    final prior = state.statuses[key];
    final job = _Job();
    _jobs[key] = job; // Reserve before the first filesystem await.
    var received = 0;
    int? total = prior is DownloadPaused ? prior.total : null;
    IOSink? sink;
    File? partial;
    bool active() => ref.mounted && !job.cancelled;
    _status(key, name, DownloadRunning(0, total));
    try {
      final partialPath = storage.partialPath(key);
      if (partialPath == null) throw StateError('Invalid download path');
      partial = File(partialPath);
      await Directory(p.dirname(partialPath)).create(recursive: true);
      Future<void> publish() async {
        job.publishing = true;
        _publicationPending.add(key);
        final file = await storage.publish(key, partialPath);
        if (file == null || file.isEmpty) {
          throw StateError('Download publication failed');
        }
        _publicationPending.remove(key);
        if (active()) _status(key, name, const DownloadDone(), file: file);
      }

      if (_publicationPending.contains(key) && await partial.exists()) {
        await publish();
        return;
      }
      if (await partial.exists()) {
        if (prior is DownloadPaused) {
          received = await partial.length();
        } else {
          await partial.delete();
        }
      }
      if (!active() || job.paused) return;
      final request = await job.client
          .getUrl(audioUri(base, path))
          .timeout(const Duration(seconds: 20));
      if (received > 0) {
        request.headers.set(HttpHeaders.rangeHeader, 'bytes=$received-');
      }
      final response = await request.close().timeout(
        const Duration(seconds: 20),
      );
      if (response.statusCode == HttpStatus.partialContent) {
        final range = response.headers.value(HttpHeaders.contentRangeHeader);
        final match = range == null
            ? null
            : RegExp(r'^bytes (\d+)-(\d+)/(\d+|\*)$').firstMatch(range);
        if (match == null || int.parse(match[1]!) != received) {
          throw StateError('Invalid range response');
        }
        total = int.tryParse(match[3]!);
      } else if (response.statusCode == HttpStatus.ok) {
        received = 0; // A server ignoring Range must replace, never append.
        total = response.contentLength >= 0 ? response.contentLength : null;
      } else {
        throw LibraryException(response.statusCode);
      }
      sink = partial.openWrite(
        mode: received == 0 ? FileMode.write : FileMode.append,
      );
      await for (final chunk in response.timeout(const Duration(seconds: 20))) {
        if (!active() || job.paused) break;
        sink.add(chunk);
        received += chunk.length;
        _status(key, name, DownloadRunning(received, total));
      }
      await sink.flush();
      await sink.close();
      sink = null;
      if (!active() || job.paused) return;
      if (total != null && received != total) {
        throw StateError('Incomplete download');
      }
      await publish();
    } catch (_) {
      if (active() && !job.paused) {
        _status(key, name, const DownloadFailed());
      }
    } finally {
      try {
        await sink?.close();
      } catch (_) {}
      job.client.close(force: true);
      if (active() && job.paused) {
        _status(key, name, DownloadPaused(received, total));
      }
      if (ref.mounted &&
          !job.cancelled &&
          !job.paused &&
          !job.publishing &&
          state.statuses[key] is DownloadFailed) {
        try {
          if (await partial?.exists() ?? false) await partial!.delete();
        } catch (_) {}
      }
      if (identical(_jobs[key], job)) _jobs.remove(key);
      if (!job.done.isCompleted) job.done.complete();
    }
  }

  Future<void> remove(String key) async {
    final storage = _storage;
    if (storage == null || !_removing.add(key)) return;
    final localPath = state.files[key];
    try {
      final job = _jobs[key];
      if (job != null) {
        job.cancelled = true;
        job.client.close(force: true);
        // Wait for sink closure and any in-flight MediaStore publication.
        await job.done.future;
      }
      await storage.remove(key, localPath);
      _publicationPending.remove(key);
      if (!ref.mounted) return;
      state = DownloadState(
        statuses: Map.unmodifiable({...state.statuses}..remove(key)),
        titles: Map.unmodifiable({...state.titles}..remove(key)),
        order: List.unmodifiable(state.order.where((item) => item != key)),
        files: Map.unmodifiable({...state.files}..remove(key)),
      );
    } finally {
      _removing.remove(key);
    }
  }
}
