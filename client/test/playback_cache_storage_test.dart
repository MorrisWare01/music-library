import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/api/playback_cache_storage.dart';
import 'package:music_client/domain/library_path.dart';

void main() {
  late Directory root;
  late PlaybackCacheStorage storage;
  late List<String> evicted;
  final old = DateTime.utc(2020);
  final recent = DateTime.utc(2021);

  Future<File> seed(String key, int bytes, DateTime modified) async {
    final file = File(playbackCacheDestination(root.path, key)!);
    await file.parent.create(recursive: true);
    await file.writeAsBytes(List.filled(bytes, 1));
    await file.setLastModified(modified);
    return file;
  }

  setUp(() async {
    root = await Directory.systemTemp.createTemp('cache-storage-test-');
    evicted = [];
    storage = PlaybackCacheStorage(
      documentsDir: root.path,
      maxSizeBytes: 12,
      onEvicted: (key, _) => evicted.add(key),
    );
  });
  tearDown(() async {
    storage.close();
    await root.delete(recursive: true);
  });

  test(
    'evicts oldest unused cache first to admit the complete incoming size',
    () async {
      final a = await seed('a.flac', 4, old);
      final b = await seed('b.flac', 4, recent);
      expect(await storage.makeRoom('next.flac', 6), isTrue);
      expect(await a.exists(), isFalse);
      expect(await b.exists(), isTrue);
      expect(evicted, ['a.flac']);
    },
  );

  test('retained files are never removed, including previous queues', () async {
    final a = await seed('a.flac', 4, old);
    final b = await seed('b.flac', 4, recent);
    expect(storage.retain('a.flac'), isTrue);
    expect(await storage.makeRoom('next.flac', 6), isTrue);
    expect(await a.exists(), isTrue);
    expect(await b.exists(), isFalse);
  });

  test(
    'full protected cache skips admission without deleting anything',
    () async {
      final a = await seed('a.flac', 8, old);
      storage.retain('a.flac');
      expect(await storage.makeRoom('next.flac', 6), isFalse);
      expect(await a.exists(), isTrue);
      expect(evicted, isEmpty);
    },
  );

  test('oversized and unknown responses cannot evict useful files', () async {
    final a = await seed('a.flac', 4, old);
    expect(await storage.makeRoom('huge.flac', 13), isFalse);
    expect(await storage.makeRoom('unknown.flac', null), isFalse);
    expect(await a.exists(), isTrue);
    expect(evicted, isEmpty);
  });

  test(
    'resume accounts for the final size, not partial plus final size',
    () async {
      final partial = await seed('next.flac.part', 4, recent);
      final oldFile = await seed('old.flac', 6, old);
      expect(await storage.makeRoom('next.flac', 6), isTrue);
      expect(await partial.exists(), isTrue);
      expect(await oldFile.exists(), isTrue);
      expect(evicted, isEmpty);
    },
  );

  test(
    'evicts stale partials with metadata but never user downloads',
    () async {
      final partial = await seed('stale.flac.part', 8, old);
      final meta = File('${partial.path}.json');
      await meta.writeAsString('{}');
      final userDownload = File('${root.path}/user-music/song.flac');
      await userDownload.parent.create(recursive: true);
      await userDownload.writeAsBytes(List.filled(20, 1));
      expect(await storage.makeRoom('next.flac', 8), isTrue);
      expect(await partial.exists(), isFalse);
      expect(await meta.exists(), isFalse);
      expect(await userDownload.exists(), isTrue);
    },
  );

  test('usage touch changes eviction order across storage instances', () async {
    final a = await seed('a.flac', 4, old);
    final b = await seed('b.flac', 4, recent);
    await storage.touch('a.flac');
    storage.close();
    storage = PlaybackCacheStorage(
      documentsDir: root.path,
      maxSizeBytes: 12,
      onEvicted: (key, _) => evicted.add(key),
    );
    expect(await storage.makeRoom('next.flac', 6), isTrue);
    expect(await a.exists(), isTrue);
    expect(await b.exists(), isFalse);
  });

  test(
    'eviction withdraws an index entry before async file deletion',
    () async {
      await seed('a.flac', 8, old);
      var retainedDuringEviction = true;
      storage.close();
      storage = PlaybackCacheStorage(
        documentsDir: root.path,
        maxSizeBytes: 12,
        onEvicted: (key, _) {
          retainedDuringEviction = storage.retain(key);
        },
      );
      expect(await storage.makeRoom('next.flac', 8), isTrue);
      expect(retainedDuringEviction, isFalse);
    },
  );

  test('retention acquired during an earlier eviction is honored', () async {
    await seed('a.flac', 4, old);
    final b = await seed('b.flac', 4, recent);
    storage.close();
    storage = PlaybackCacheStorage(
      documentsDir: root.path,
      maxSizeBytes: 12,
      onEvicted: (key, _) {
        evicted.add(key);
        if (key == 'a.flac') storage.retain('b.flac');
      },
    );
    expect(await storage.makeRoom('next.flac', 10), isFalse);
    expect(evicted, ['a.flac']);
    expect(await b.exists(), isTrue);
  });

  test('unsafe paths cannot initiate eviction', () async {
    final a = await seed('a.flac', 8, old);
    expect(await storage.makeRoom('../outside.flac', 8), isFalse);
    expect(await a.exists(), isTrue);
    expect(evicted, isEmpty);
  });

  test('closed storage rejects admission and touches', () async {
    final a = await seed('a.flac', 8, old);
    storage.close();
    expect(storage.retain('a.flac'), isFalse);
    expect(await storage.makeRoom('next.flac', 8), isFalse);
    await storage.touch('a.flac');
    expect(await a.lastModified(), old.toLocal());
  });
}
