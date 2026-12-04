import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/api/playback_cache.dart';
import 'package:music_client/domain/library_path.dart';
import 'package:music_client/domain/prefetch_policy.dart';
import 'package:music_client/domain/queue.dart';
import 'package:music_client/domain/track.dart';
import 'package:music_client/engine/playback_engine.dart';

void main() {
  late Directory root;
  late HttpServer server;
  late PlaybackCacheCoordinator cache;
  late Uri base;
  late List<String> requests;
  late List<String> ready;
  late Future<void> Function(HttpRequest) respond;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('playback-cache-test-');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    base = Uri.parse('http://127.0.0.1:${server.port}');
    requests = [];
    ready = [];
    respond = (request) async {
      request.response.contentLength = 4;
      request.response.add([1, 2, 3, 4]);
      await request.response.close();
    };
    server.listen((request) async {
      requests.add(request.uri.path);
      try {
        await respond(request);
      } catch (_) {}
    });
    cache = PlaybackCacheCoordinator(
      documentsDir: root.path,
      resumeDelay: Duration.zero,
      onReady: (key, _) => ready.add(key),
    );
  });

  tearDown(() async {
    cache.dispose();
    await server.close(force: true);
    // dispose aborts immediately, but the writer still has asynchronous cleanup.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    await root.delete(recursive: true);
  });

  test(
    'serializes downloads and repeated sync keeps completion callbacks',
    () async {
      final gate = Completer<void>();
      respond = (request) async {
        if (request.uri.path.endsWith('a.flac')) await gate.future;
        request.response.contentLength = 4;
        request.response.add([1, 2, 3, 4]);
        await request.response.close();
      };
      const targets = [LibraryPath('a.flac'), LibraryPath('b.flac')];
      cache.sync(base, targets);
      await _waitUntil(() => requests.isNotEmpty);
      cache.sync(base, targets);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(requests, ['/v1/audio/a.flac']);
      gate.complete();
      await _waitUntil(() => ready.length == 2);
      expect(ready, ['a.flac', 'b.flac']);
      cache.sync(base, targets);
      expect(ready, ['a.flac', 'b.flac']);
    },
  );

  test(
    'buffering aborts an idle request; resumes only when buffering ends',
    () async {
      final sent = Completer<void>();
      respond = (request) async {
        if (requests.length == 1) {
          request.response.contentLength = 4;
          request.response.bufferOutput = false;
          request.response.add([1, 2]);
          await request.response.flush();
          sent.complete();
        } else {
          request.response.contentLength = 4;
          request.response.add([1, 2, 3, 4]);
          await request.response.close();
        }
      };
      cache.sync(base, const [LibraryPath('a.flac')]);
      await sent.future;
      cache.setBuffering(true);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(ready, isEmpty);
      expect(requests.length, 1);
      cache.setBuffering(false);
      await _waitUntil(() => ready.isNotEmpty);
      expect(requests.length, 2);
    },
  );

  test(
    'remote headroom gates real requests before native buffering starts',
    () async {
      final policy = PrefetchPolicy();
      final track = Track(
        name: 'current',
        relativePath: const LibraryPath('current.flac'),
        source: RemoteSource(Uri.parse('https://example.com/current.flac')),
      );
      void headroom(int seconds) => cache.setBuffering(
        policy.shouldYield(
          PlaybackSnapshot(
            phase: PlaybackPhase.playing,
            track: track,
            position: Duration.zero,
            bufferedUntil: Duration(seconds: seconds),
          ),
        ),
      );
      headroom(5);
      cache.sync(base, const [LibraryPath('a.flac')]);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(requests, isEmpty);
      headroom(20);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(requests, isEmpty);
      headroom(30);
      await _waitUntil(() => ready.isNotEmpty);
      expect(requests, ['/v1/audio/a.flac']);
    },
  );

  test('dispose prevents requests and late completion callbacks', () async {
    cache.setBuffering(true);
    cache.sync(base, const [LibraryPath('a.flac')]);
    cache.dispose();
    cache.setBuffering(false);
    cache.sync(base, const [LibraryPath('b.flac')]);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(requests, isEmpty);
    expect(ready, isEmpty);
  });

  test('failure cooldown prevents snapshot-driven request storms', () async {
    respond = (request) async {
      request.response.statusCode = 404;
      await request.response.close();
    };
    const targets = [LibraryPath('missing.flac')];
    cache.sync(base, targets);
    await _waitUntil(() => requests.isNotEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    for (var n = 0; n < 20; n++) {
      cache.sync(base, targets);
    }
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(requests.length, 1);
    expect(ready, isEmpty);
  });

  test(
    'replacing an idle task never overlaps writers or reports stale ready',
    () async {
      final started = Completer<void>();
      respond = (request) async {
        if (request.uri.path.endsWith('a.flac')) {
          request.response.contentLength = 4;
          request.response.bufferOutput = false;
          request.response.add([1, 2]);
          await request.response.flush();
          started.complete();
        } else {
          request.response.contentLength = 2;
          request.response.add([5, 6]);
          await request.response.close();
        }
      };
      cache.sync(base, const [LibraryPath('a.flac')]);
      await started.future;
      cache.sync(base, const [LibraryPath('b.flac')]);
      await _waitUntil(() => ready.isNotEmpty);
      expect(ready, ['b.flac']);
      expect(requests, ['/v1/audio/a.flac', '/v1/audio/b.flac']);
    },
  );

  test('quota evicts unused files and withdraws their index paths', () async {
    cache.dispose();
    final old = File(playbackCacheDestination(root.path, 'old.flac')!);
    await old.parent.create(recursive: true);
    await old.writeAsBytes([8, 8, 8, 8]);
    final evicted = <String>[];
    cache = PlaybackCacheCoordinator(
      documentsDir: root.path,
      maxSizeBytes: 4,
      resumeDelay: Duration.zero,
      onReady: (key, _) => ready.add(key),
      onEvicted: (key, _) => evicted.add(key),
    );
    cache.sync(base, const [LibraryPath('a.flac')]);
    await _waitUntil(() => ready.isNotEmpty);
    expect(evicted, ['old.flac']);
    expect(await old.exists(), isFalse);
    expect(
      await File(playbackCacheDestination(root.path, 'a.flac')!).length(),
      4,
    );
  });

  test('disabled disk cache starts no requests', () async {
    cache.dispose();
    cache = PlaybackCacheCoordinator(documentsDir: root.path, maxSizeBytes: 0);
    cache.sync(base, const [LibraryPath('a.flac')]);
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(requests, isEmpty);
  });

  test(
    'oversized responses do not publish or churn on progress snapshots',
    () async {
      cache.dispose();
      cache = PlaybackCacheCoordinator(
        documentsDir: root.path,
        maxSizeBytes: 2,
        onReady: (key, _) => ready.add(key),
      );
      const targets = [LibraryPath('a.flac')];
      cache.sync(base, targets);
      await _waitUntil(() => requests.isNotEmpty);
      await Future<void>.delayed(const Duration(milliseconds: 100));
      for (var n = 0; n < 20; n++) {
        cache.sync(base, targets);
      }
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(requests.length, 1);
      expect(ready, isEmpty);
      expect(
        await File(playbackCacheDestination(root.path, 'a.flac')!).exists(),
        isFalse,
      );
    },
  );

  test('unknown size responses are not automatically cached', () async {
    respond = (request) async {
      request.response.add([1, 2, 3, 4]);
      await request.response.close();
    };
    cache.sync(base, const [LibraryPath('a.flac')]);
    await _waitUntil(() => requests.isNotEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(ready, isEmpty);
    expect(
      await File(playbackCacheDestination(root.path, 'a.flac')!).exists(),
      isFalse,
    );
  });

  test('scan excludes unfinished downloads and metadata', () async {
    final dir = Directory(playbackCacheRoot(root.path));
    await dir.create(recursive: true);
    for (final name in [
      'song.flac',
      'other.flac.part',
      'other.flac.part.json',
    ]) {
      await File('${dir.path}/$name').writeAsBytes([1, 2]);
    }
    expect((await PlaybackCacheCoordinator.scanIndex(root.path)).keys, [
      'song.flac',
    ]);
  });
}

Future<void> _waitUntil(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 3));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) fail('condition did not become true');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}
