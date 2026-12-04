import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/domain/download.dart';
import 'package:music_client/domain/library_path.dart';
import 'package:music_client/download/download_controller.dart';

class _Storage implements DownloadStorage {
  _Storage(this.root);
  final Directory root;
  int publications = 0;
  Completer<void>? publicationGate;
  Completer<void>? publicationStarted;
  @override
  String partialPath(String key) => '${root.path}/$key.part';
  @override
  Future<String?> publish(String key, String partial) async {
    publications++;
    publicationStarted?.complete();
    await publicationGate?.future;
    final dest = '${root.path}/$key';
    await File(partial).rename(dest);
    return dest;
  }

  @override
  Future<void> remove(String key, String? localPath) async {
    for (final path in [partialPath(key), '${root.path}/$key']) {
      final file = File(path);
      if (await file.exists()) await file.delete();
    }
  }
}

void main() {
  late Directory root;
  late HttpServer server;
  late ProviderContainer container;
  late DownloadController controller;
  late _Storage storage;
  late int requests;
  late Future<void> Function(HttpRequest) respond;
  const path = LibraryPath('song.mp3');

  setUp(() async {
    root = await Directory.systemTemp.createTemp('music-download-test-');
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    requests = 0;
    respond = (request) async {
      request.response.add([1, 2, 3, 4]);
      await request.response.close();
    };
    server.listen((request) async {
      requests++;
      try {
        await respond(request);
      } catch (_) {}
    });
    container = ProviderContainer();
    controller = container.read(downloadProvider.notifier);
    storage = _Storage(root);
    controller.configure(
      Uri.parse('http://127.0.0.1:${server.port}'),
      storage,
      {},
    );
  });
  tearDown(() async {
    container.dispose();
    await server.close(force: true);
    await root.delete(recursive: true);
  });

  test(
    'downloads and publishes once, blocking duplicate starts before IO',
    () async {
      final first = controller.start(path, name: 'Song');
      await controller.start(path, name: 'Duplicate');
      await first;
      expect(requests, 1);
      expect(storage.publications, 1);
      final state = container.read(downloadProvider);
      expect(state.statuses[path.value], isA<DownloadDone>());
      expect(await File(state.files[path.value]!).readAsBytes(), [1, 2, 3, 4]);
      expect(state.order, ['song.mp3']);
      await controller.start(path, name: 'Again');
      expect(requests, 1);
    },
  );

  test(
    'server disconnect drains a publishing job and blocks new downloads',
    () async {
      storage.publicationGate = Completer<void>();
      storage.publicationStarted = Completer<void>();
      final download = controller.start(path, name: 'Old server');
      await storage.publicationStarted!.future;
      var disconnected = false;
      final disconnect = controller.disconnect().then(
        (_) => disconnected = true,
      );
      await Future<void>.delayed(Duration.zero);
      expect(disconnected, isFalse);
      await controller.start(const LibraryPath('other.mp3'), name: 'Blocked');
      expect(requests, 1);
      storage.publicationGate!.complete();
      await disconnect;
      await download;
      expect(container.read(downloadProvider).files, isEmpty);
      expect(container.read(downloadProvider).statuses, isEmpty);
      expect(await File('${root.path}/song.mp3').exists(), isTrue);
      storage.publicationGate = null;
      storage.publicationStarted = null;
      controller.configure(
        Uri.parse('http://127.0.0.1:${server.port}'),
        storage,
        {},
      );
      await controller.start(
        const LibraryPath('other.mp3'),
        name: 'New server',
      );
      expect(requests, 2);
    },
  );

  test('pause interrupts an idle response and resume sends Range', () async {
    final received = Completer<void>();
    final release = Completer<void>();
    String? range;
    respond = (request) async {
      if (requests == 1) {
        request.response.bufferOutput = false;
        request.response.contentLength = 4;
        request.response.add([1, 2]);
        await request.response.flush();
        await release.future;
        request.response.add([3, 4]);
        await request.response.close();
      } else {
        range = request.headers.value(HttpHeaders.rangeHeader);
        request.response.statusCode = 206;
        request.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes 2-3/4',
        );
        request.response.add([3, 4]);
        await request.response.close();
      }
    };
    final sub = container.listen(downloadProvider, (_, state) {
      final status = state.statuses[path.value];
      if (status is DownloadRunning &&
          status.received == 2 &&
          !received.isCompleted) {
        received.complete();
      }
    });
    final first = controller.start(path, name: 'Song');
    await received.future.timeout(const Duration(seconds: 5));
    controller.pause(path.value);
    await first.timeout(const Duration(seconds: 5));
    expect(
      container.read(downloadProvider).statuses[path.value],
      isA<DownloadPaused>(),
    );
    expect(await File(storage.partialPath(path.value)).readAsBytes(), [1, 2]);
    release.complete();
    await controller.start(path, name: 'Song');
    expect(range, 'bytes=2-');
    expect(
      await File(container.read(downloadProvider).files[path.value]!)
          .readAsBytes(),
      [1, 2, 3, 4],
    );
    sub.close();
  });

  test(
    'removal waits for publication and prevents a late file resurrection',
    () async {
      storage.publicationGate = Completer<void>();
      storage.publicationStarted = Completer<void>();
      final downloading = controller.start(path, name: 'Song');
      await storage.publicationStarted!.future;
      final removing = controller.remove(path.value);
      await controller.start(path, name: 'Blocked during removal');
      storage.publicationGate!.complete();
      await Future.wait([downloading, removing]);
      expect(requests, 1);
      expect(container.read(downloadProvider).statuses, isEmpty);
      expect(await File('${root.path}/song.mp3').exists(), isFalse);
      expect(await File(storage.partialPath(path.value)).exists(), isFalse);
    },
  );

  test('pause during final publication cannot overwrite completion', () async {
    storage.publicationGate = Completer<void>();
    storage.publicationStarted = Completer<void>();
    final task = controller.start(path, name: 'Song');
    await storage.publicationStarted!.future;
    controller.pause(path.value);
    storage.publicationGate!.complete();
    await task;
    expect(
      container.read(downloadProvider).statuses[path.value],
      isA<DownloadDone>(),
    );
  });

  test('HTTP error fails without publishing and retry recovers', () async {
    respond = (request) async {
      request.response.statusCode = 500;
      await request.response.close();
    };
    await controller.start(path, name: 'Song');
    expect(
      container.read(downloadProvider).statuses[path.value],
      isA<DownloadFailed>(),
    );
    expect(storage.publications, 0);
    respond = (request) async {
      request.response.add([9]);
      await request.response.close();
    };
    await controller.start(path, name: 'Song');
    expect(
      container.read(downloadProvider).statuses[path.value],
      isA<DownloadDone>(),
    );
  });

  test(
    'rejects an unsolicited partial response with the wrong range offset',
    () async {
      respond = (request) async {
        request.response.statusCode = 206;
        request.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes 2-3/4',
        );
        request.response.add([3, 4]);
        await request.response.close();
      };
      await controller.start(path, name: 'Song');
      expect(
        container.read(downloadProvider).statuses[path.value],
        isA<DownloadFailed>(),
      );
      expect(storage.publications, 0);
    },
  );

  test('tasks continue without page listeners', () async {
    final subscription = container.listen(downloadProvider, (_, __) {});
    final task = controller.start(path, name: 'Song');
    subscription.close();
    await task;
    expect(
      container.read(downloadProvider).statuses[path.value],
      isA<DownloadDone>(),
    );
  });

  test(
    'scope disposal stops tasks without publishing or unhandled errors',
    () async {
      final started = Completer<void>();
      final release = Completer<void>();
      respond = (request) async {
        started.complete();
        await release.future;
        request.response.add([1]);
        await request.response.close();
      };
      final task = controller.start(path, name: 'Song');
      await started.future;
      container.dispose();
      await task.timeout(const Duration(seconds: 5));
      release.complete();
      expect(storage.publications, 0);
    },
  );
}
