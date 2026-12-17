import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/api/library_client.dart';
import 'package:music_client/domain/library_entry.dart';
import 'package:music_client/domain/library_path.dart';
import 'package:music_client/library/library_browser_controller.dart';

class _Request {
  _Request(this.base, this.path);
  final Uri base;
  final LibraryPath path;
  final result = Completer<LibraryPage>();

  void succeed({String? returnedPath}) => result.complete(
    LibraryPage(
      path: LibraryPath(returnedPath ?? path.value),
      entries: const [],
    ),
  );
}

class _Repository extends LibraryBrowserRepository {
  _Repository() : super(client: LibraryClient()) {
    addTearDown(client.close);
  }
  final requests = <_Request>[];
  @override
  Future<LibraryPage> fetch(Uri base, LibraryPath path) {
    final request = _Request(base, path);
    requests.add(request);
    return request.result.future;
  }
}

void main() {
  final base = Uri.parse('https://example.com');
  late ProviderContainer container;
  late _Repository repository;
  late LibraryBrowserController controller;

  setUp(() {
    repository = _Repository();
    container = ProviderContainer(
      overrides: [
        libraryBrowserRepositoryProvider.overrideWithValue(repository),
      ],
    );
    container.listen(libraryBrowserProvider, (_, __) {});
    controller = container.read(libraryBrowserProvider.notifier);
    controller.configure(base);
  });
  tearDown(() => container.dispose());

  test('loads root and publishes an immutable page', () async {
    final result = controller.load();
    expect(container.read(libraryBrowserProvider).loading, isTrue);
    expect(repository.requests.single.base, base);
    expect(repository.requests.single.path.value, '');
    repository.requests.single.succeed();
    expect(await result, isTrue);
    final state = container.read(libraryBrowserProvider);
    expect(state.path.value, '');
    expect(state.page!.path.value, '');
    expect(state.loading, isFalse);
    expect(state.error, isNull);
    expect(() => state.page!.entries.clear(), throwsUnsupportedError);
  });

  test(
    'navigation clears the old page before requesting the new directory',
    () async {
      final root = controller.load();
      repository.requests.single.succeed();
      await root;
      final next = controller.load(path: const LibraryPath('夜 曲'));
      final loading = container.read(libraryBrowserProvider);
      expect(loading.path.value, '夜 曲');
      expect(loading.page, isNull);
      expect(loading.loading, isTrue);
      repository.requests.last.succeed();
      expect(await next, isTrue);
      expect(container.read(libraryBrowserProvider).page!.path.value, '夜 曲');
    },
  );

  test('late success cannot overwrite a newer directory', () async {
    final old = controller.load(path: const LibraryPath('old'));
    final next = controller.load(path: const LibraryPath('new'));
    repository.requests[1].succeed();
    expect(await next, isTrue);
    repository.requests[0].succeed();
    expect(await old, isFalse);
    expect(container.read(libraryBrowserProvider).page!.path.value, 'new');
  });

  test('late HTTP error cannot overwrite a newer successful page', () async {
    final old = controller.load(path: const LibraryPath('old'));
    final next = controller.load(path: const LibraryPath('new'));
    repository.requests[1].succeed();
    await next;
    repository.requests[0].result.completeError(const LibraryException(404));
    expect(await old, isFalse);
    final state = container.read(libraryBrowserProvider);
    expect(state.page!.path.value, 'new');
    expect(state.error, isNull);
  });

  test('late network error cannot stop a newer in-flight load', () async {
    final old = controller.load(path: const LibraryPath('old'));
    final next = controller.load(path: const LibraryPath('new'));
    repository.requests[0].result.completeError(Exception('offline'));
    expect(await old, isFalse);
    expect(container.read(libraryBrowserProvider).loading, isTrue);
    expect(container.read(libraryBrowserProvider).error, isNull);
    repository.requests[1].succeed();
    expect(await next, isTrue);
  });

  test(
    'refresh of the same directory also invalidates the earlier request',
    () async {
      final first = controller.load();
      final refresh = controller.load();
      repository.requests[0].succeed();
      expect(await first, isFalse);
      expect(container.read(libraryBrowserProvider).loading, isTrue);
      repository.requests[1].succeed();
      expect(await refresh, isTrue);
    },
  );

  test('up loads the parent, but does nothing at root', () async {
    expect(await controller.up(), isFalse);
    expect(repository.requests, isEmpty);
    controller.selectPath(const LibraryPath('album/disc'));
    final up = controller.up();
    expect(repository.requests.single.path.value, 'album');
    repository.requests.single.succeed();
    expect(await up, isTrue);
    expect(container.read(libraryBrowserProvider).path.value, 'album');
  });

  for (final status in [404, 403, 500]) {
    test(
      'HTTP $status clears the page and exposes the expected error',
      () async {
        final load = controller.load(path: const LibraryPath('album'));
        repository.requests.single.result.completeError(
          LibraryException(status),
        );
        expect(await load, isFalse);
        final state = container.read(libraryBrowserProvider);
        expect(state.path.value, 'album');
        expect(state.page, isNull);
        expect(state.loading, isFalse);
        expect(state.error, switch (status) {
          404 => '目录不存在，请返回上一级或重试',
          403 => '没有访问权限，请检查账号权限后重试',
          _ => '服务器暂时异常（500），请稍后重试',
        });
      },
    );
  }

  testWidgets('hung request times out and retry ignores late response', (
    tester,
  ) async {
    final load = controller.load();
    await tester.pump(const Duration(seconds: 31));
    expect(await load, isFalse);
    final failed = container.read(libraryBrowserProvider);
    expect(failed.loading, isFalse);
    expect(failed.error, contains('超时'));

    final retry = controller.load();
    repository.requests.last.succeed();
    expect(await retry, isTrue);
    repository.requests.first.succeed();
    await tester.pump();
    expect(container.read(libraryBrowserProvider).loading, isFalse);
    expect(container.read(libraryBrowserProvider).error, isNull);
    expect(container.read(libraryBrowserProvider).page, isNotNull);
  });

  test('retry succeeds after a network failure', () async {
    final load = controller.load();
    repository.requests.single.result.completeError(
      const SocketException('offline'),
    );
    expect(await load, isFalse);
    expect(
      container.read(libraryBrowserProvider).error,
      '无法连接服务器，请检查网络和服务器地址后重试',
    );
    final retry = controller.load();
    repository.requests.last.succeed();
    expect(await retry, isTrue);
    expect(container.read(libraryBrowserProvider).error, isNull);
  });

  test('rejects a response page for a different directory', () async {
    final load = controller.load(path: const LibraryPath('expected'));
    repository.requests.single.succeed(returnedPath: 'wrong');
    expect(await load, isFalse);
    expect(container.read(libraryBrowserProvider).page, isNull);
    expect(container.read(libraryBrowserProvider).path.value, 'expected');
  });

  test('restoring a directory invalidates the old page and request', () async {
    final old = controller.load();
    controller.selectPath(const LibraryPath('restored'));
    repository.requests.single.succeed();
    expect(await old, isFalse);
    final state = container.read(libraryBrowserProvider);
    expect(state.path.value, 'restored');
    expect(state.page, isNull);
    expect(state.loading, isFalse);
  });

  test(
    'changing server configuration invalidates the previous request',
    () async {
      final old = controller.load(path: const LibraryPath('album'));
      final other = Uri.parse('https://other.example.com');
      controller.configure(other);
      repository.requests.single.succeed();
      expect(await old, isFalse);
      expect(container.read(libraryBrowserProvider).base, other);
      expect(container.read(libraryBrowserProvider).path.value, '');
      expect(container.read(libraryBrowserProvider).page, isNull);
      final next = controller.load();
      expect(repository.requests.last.base, other);
      repository.requests.last.succeed();
      expect(await next, isTrue);
    },
  );

  test('startup errors invalidate in-flight requests', () async {
    final old = controller.load();
    controller.fail('初始化失败');
    repository.requests.single.succeed();
    expect(await old, isFalse);
    expect(container.read(libraryBrowserProvider).error, '初始化失败');
    expect(container.read(libraryBrowserProvider).loading, isFalse);
  });

  test(
    'invalid server configuration is retained without a network request',
    () async {
      controller.configure(null, error: '地址无效');
      expect(await controller.load(), isFalse);
      expect(repository.requests, isEmpty);
      expect(container.read(libraryBrowserProvider).error, '地址无效');
      expect(container.read(libraryBrowserProvider).loading, isFalse);
    },
  );

  for (final fails in [false, true]) {
    test('disposal ignores late ${fails ? 'error' : 'success'}', () async {
      final load = controller.load();
      container.dispose();
      if (fails) {
        repository.requests.single.result.completeError(Exception('offline'));
      } else {
        repository.requests.single.succeed();
      }
      expect(await load, isFalse);
    });
  }
}
