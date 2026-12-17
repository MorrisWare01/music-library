import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/device/harmony_download_store.dart';
import 'package:music_client/device/user_download_store.dart';
import 'package:music_client/domain/download.dart';
import 'package:music_client/domain/library_path.dart';
import 'package:music_client/download/download_controller.dart';
import 'package:path/path.dart' as p;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // The binding installs an HTTP-400 override for widget tests. These storage
  // integration tests intentionally use a real loopback HttpServer instead.
  final previousHttpOverrides = HttpOverrides.current;
  HttpOverrides.global = null;
  tearDownAll(() => HttpOverrides.global = previousHttpOverrides);
  late Directory root;
  late Directory publicRoot;
  late UserDownloadStore store;
  late HttpServer server;
  late ProviderContainer container;
  late DownloadController controller;
  late Future<void> Function(HttpRequest) respond;
  late int requests;
  late int publications;
  late bool failPublish;
  late bool failScan;
  late bool unreadableResult;
  const track = LibraryPath('专辑 #1/歌曲 100%.flac');

  UserDownloadStore reopen({String namespace = ''}) =>
      UserDownloadStore.harmonyForTesting(
        appDataDir: p.join(root.path, 'private'),
        legacyMusicRoot: p.join(root.path, 'legacy'),
        namespace: namespace,
      );

  Map<String, String> entry(String key, String path) => {
    'relativePath': key,
    'uri': Uri.file(path).toString(),
    'path': path,
    'location': '文件管理 → 下载 / com.morrisware.music/音乐库/$key',
  };

  setUp(() async {
    root = await Directory.systemTemp.createTemp('harmony-download-boundary-');
    publicRoot = await Directory(p.join(root.path, 'Download')).create();
    requests = publications = 0;
    failPublish = failScan = unreadableResult = false;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(HarmonyDownloadStore.channel, (call) async {
          if (call.method == 'scan') {
            if (failScan) throw PlatformException(code: 'scan_denied');
            return [
              await for (final file in publicRoot.list(recursive: true))
                if (file is File &&
                    !file.path.endsWith('.music-download-pending'))
                  entry(
                    p
                        .relative(file.path, from: publicRoot.path)
                        .split(p.separator)
                        .join('/'),
                    file.path,
                  ),
            ];
          }
          final args = call.arguments as Map<dynamic, dynamic>;
          final key = args['relativePath'] as String;
          final destination = File(
            p.joinAll([publicRoot.path, ...key.split('/')]),
          );
          if (call.method == 'publish') {
            publications++;
            if (failPublish) {
              throw PlatformException(code: 'public_save_denied');
            }
            if (unreadableResult) return entry(key, destination.path);
            await destination.parent.create(recursive: true);
            await File(args['tempPath'] as String).copy(destination.path);
            return entry(key, destination.path);
          }
          if (call.method == 'delete') {
            if (await destination.exists()) {
              await destination.delete();
            }
            return true;
          }
          throw MissingPluginException();
        });
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    respond = (request) async {
      request.response.contentLength = 4;
      request.response.add([1, 2, 3, 4]);
      await request.response.close();
    };
    server.listen((request) async {
      requests++;
      try {
        await respond(request);
      } catch (_) {}
    });
    store = reopen();
    container = ProviderContainer();
    controller = container.read(downloadProvider.notifier);
    controller.configure(
      Uri.parse('http://127.0.0.1:${server.port}'),
      UserDownloadStorage(store),
      await store.scanPlayablePaths(),
    );
  });

  tearDown(() async {
    await controller.disconnect();
    container.dispose();
    await server.close(force: true);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(HarmonyDownloadStore.channel, null);
    await root.delete(recursive: true);
  });

  test(
    'real storage publishes before Done and exposes public location',
    () async {
      await controller.start(track, name: '歌曲');
      final state = container.read(downloadProvider);
      expect(state.statuses[track.value], isA<DownloadDone>());
      expect(await File(state.files[track.value]!).readAsBytes(), [1, 2, 3, 4]);
      expect(state.files[track.value], startsWith(publicRoot.path));
      expect(await File(store.partialFilePath(track.value)!).exists(), isFalse);
      expect(
        await File(store.finishedFilePath(track.value)!).exists(),
        isFalse,
      );
      expect(
        store.saveLocation(track.value, state.files[track.value]),
        contains('下载 /'),
      );
      expect(
        store.isUserDownload(track.value, state.files[track.value]!),
        isTrue,
      );
    },
  );

  test('failed public save never claims success; retry reuses complete private staging', () async {
    failPublish = true;
    await controller.start(track, name: '歌曲');
    var state = container.read(downloadProvider);
    expect(state.statuses[track.value], isA<DownloadFailed>());
    expect(state.files, isEmpty);
    expect(store.userDownloadKeys, isEmpty);
    expect(await File(store.partialFilePath(track.value)!).readAsBytes(), [
      1,
      2,
      3,
      4,
    ]);
    expect(await File(store.finishedFilePath(track.value)!).exists(), isFalse);
    expect(store.downloadFailureMessage, contains('公共保存失败'));
    failPublish = false;
    await controller.start(track, name: '歌曲');
    state = container.read(downloadProvider);
    expect(state.statuses[track.value], isA<DownloadDone>());
    expect(requests, 1);
    expect(publications, 2);
  });

  test(
    'removing a failed publication preserves a pre-existing public file',
    () async {
      final existing = File(p.joinAll([publicRoot.path, ...track.segments]));
      await existing.parent.create(recursive: true);
      await existing.writeAsBytes([9, 8, 7]);
      failPublish = true;
      await controller.start(track, name: '歌曲');
      await controller.remove(track.value);
      expect(await existing.readAsBytes(), [9, 8, 7]);
      expect(await File(store.partialFilePath(track.value)!).exists(), isFalse);
    },
  );

  test('a successful channel reply with an unreadable public path is still failure', () async {
    unreadableResult = true;
    await controller.start(track, name: '歌曲');
    expect(
      container.read(downloadProvider).statuses[track.value],
      isA<DownloadFailed>(),
    );
    expect(container.read(downloadProvider).files, isEmpty);
    expect(store.userDownloadKeys, isEmpty);
  });

  test('restart discovers public and legacy audio, excludes partials, restores task locations', () async {
    await controller.start(track, name: '歌曲');
    final legacy = File(store.finishedFilePath('old.mp3')!);
    await legacy.parent.create(recursive: true);
    await legacy.writeAsBytes([8, 9]);
    await File('${legacy.path}.part').writeAsBytes([8]);
    await File(p.join(publicRoot.path, 'unfinished.mp3.music-download-pending'))
        .writeAsBytes([1]);
    final restarted = reopen();
    final paths = await restarted.scanPlayablePaths();
    expect(paths.keys, unorderedEquals([track.value, 'old.mp3']));
    expect(await File(paths[track.value]!).readAsBytes(), [1, 2, 3, 4]);
    expect(await File(paths['old.mp3']!).readAsBytes(), [8, 9]);
    expect(restarted.isUserDownload('old.mp3', legacy.path), isTrue);
    expect(restarted.saveLocation('old.mp3', legacy.path), contains('旧下载'));
    expect(
      restarted.saveLocation(track.value, paths[track.value]),
      contains('下载 /'),
    );
    controller.configure(null, UserDownloadStorage(restarted), paths);
    expect(container.read(downloadProvider).order, unorderedEquals(paths.keys));
    expect(await legacy.exists(), isTrue);
  });

  test(
    'public scan failure keeps legacy audio and surfaces a warning',
    () async {
      final legacy = File(store.finishedFilePath('old.mp3')!);
      await legacy.parent.create(recursive: true);
      await legacy.writeAsBytes([8, 9]);
      failScan = true;
      final paths = await store.scanPlayablePaths();
      expect(paths, {'old.mp3': legacy.path});
      expect(store.scanWarning, contains('无法扫描公共下载'));
    },
  );

  test('refresh scan preserves known public playback on permission failure and discovers new audio', () async {
    await controller.start(track, name: '歌曲');
    final path = container.read(downloadProvider).files[track.value]!;
    failScan = true;
    controller.discover(await store.scanPlayablePaths(preserveKnown: true));
    expect(store.scanWarning, contains('无法扫描公共下载'));
    expect(store.isUserDownload(track.value, path), isTrue);
    expect(store.userDownloadKeys, contains(track.value));
    expect(await File(path).readAsBytes(), [1, 2, 3, 4]);
    expect(container.read(downloadProvider).files[track.value], path);
    failScan = false;
    final added = File(p.join(publicRoot.path, 'new.mp3'));
    await added.writeAsBytes([5, 6]);
    controller.discover(await store.scanPlayablePaths(preserveKnown: true));
    expect(container.read(downloadProvider).files['new.mp3'], added.path);
    expect(
      container.read(downloadProvider).statuses['new.mp3'],
      isA<DownloadDone>(),
    );
    expect(container.read(downloadProvider).files[track.value], path);
    expect(requests, 1);
  });

  test('namespace separates public files, staging and restart scans', () async {
    final a = reopen(namespace: 'server-a');
    final b = reopen(namespace: 'server-b');
    expect(
      a.partialFilePath(track.value),
      isNot(b.partialFilePath(track.value)),
    );
    for (final target in [a, b]) {
      final partial = File(target.partialFilePath(track.value)!);
      await partial.parent.create(recursive: true);
      await partial.writeAsBytes([7]);
      await target.finalizeDownload(track.value, partial.path);
    }
    final pathsA = await a.scanPlayablePaths();
    final pathsB = await b.scanPlayablePaths();
    expect(pathsA.keys, [track.value]);
    expect(pathsB.keys, [track.value]);
    expect(pathsA[track.value], isNot(pathsB[track.value]));
    expect(await reopen().scanPlayablePaths(), isEmpty);
  });

  test(
    'pause resumes into real storage with Range before public publication',
    () async {
      final firstBytes = Completer<void>();
      final release = Completer<void>();
      String? range;
      respond = (request) async {
        if (requests == 1) {
          request.response.bufferOutput = false;
          request.response.contentLength = 4;
          request.response.add([1, 2]);
          await request.response.flush();
          await release.future;
        } else {
          range = request.headers.value(HttpHeaders.rangeHeader);
          request.response.statusCode = HttpStatus.partialContent;
          request.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes 2-3/4',
          );
          request.response.add([3, 4]);
        }
        await request.response.close();
      };
      final subscription = container.listen(downloadProvider, (_, state) {
        final status = state.statuses[track.value];
        if (status is DownloadRunning &&
            status.received == 2 &&
            !firstBytes.isCompleted) {
          firstBytes.complete();
        }
      });
      final first = controller.start(track, name: '歌曲');
      await firstBytes.future.timeout(const Duration(seconds: 10));
      controller.pause(track.value);
      await first;
      release.complete();
      expect(publications, 0);
      await controller.start(track, name: '歌曲');
      subscription.close();
      expect(range, 'bytes=2-');
      final state = container.read(downloadProvider);
      expect(state.statuses[track.value], isA<DownloadDone>());
      expect(await File(state.files[track.value]!).readAsBytes(), [1, 2, 3, 4]);
      expect(publications, 1);
    },
  );
}
