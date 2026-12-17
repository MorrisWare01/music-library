import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_client/api/server_failure.dart';
import 'package:music_client/domain/local_playlist.dart';
import 'package:music_client/api/library_client.dart';
import 'package:music_client/app.dart';
import 'package:music_client/catalog/catalog_controller.dart';
import 'package:music_client/domain/library_path.dart';
import 'package:music_client/download/download_controller.dart';
import 'package:music_client/library/library_browser_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'server_reconnect_test.dart' show Engine, Session;

class _DirectHttp extends HttpOverrides {
  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      super.createHttpClient(context)..findProxy = (_) => 'DIRECT';
}

class _Server {
  _Server(this.server) {
    server.listen((request) async {
      requests.add(request.uri.path);
      final code = statuses[request.uri.path] ?? status;
      final body = request.uri.path == '/v1/state'
          ? {'likes': likes, 'playlists': []}
          : {'path': '', 'entries': entries};
      final waiting = gate;
      if (waiting != null) await waiting.future;
      request.response.statusCode = code;
      request.response.headers.contentType = ContentType.json;
      request.response.write(jsonEncode(body));
      await request.response.close();
    });
  }
  final HttpServer server;
  int status = 200;
  final Map<String, int> statuses = {};
  List<String> likes = [];
  List<Map<String, Object>> entries = [];
  final requests = <String>[];
  Completer<void>? gate;
  Uri get base => Uri.parse('http://127.0.0.1:${server.port}');
  static Future<_Server> start({int port = 0}) async =>
      _Server(await HttpServer.bind(InternetAddress.loopbackIPv4, port));
  Future<void> close() async {
    if (gate != null && !gate!.isCompleted) gate!.complete();
    await server.close(force: true);
  }
}

Future<void> _settleIO(WidgetTester tester) async {
  for (var i = 0; i < 25; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
}

Future<ProviderContainer> _mount(WidgetTester tester, Uri base) async {
  final docs = (await tester.runAsync(
    () => Directory.systemTemp.createTemp('music-mobile-refresh-'),
  ))!;
  SharedPreferences.setMockInitialValues({
    'server_url': base.toString(),
    'device_id': 'device-mobile-refresh',
  });
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const paths = MethodChannel('plugins.flutter.io/path_provider');
  const tray = MethodChannel('tray_manager');
  messenger.setMockMethodCallHandler(paths, (_) async => docs.path);
  messenger.setMockMethodCallHandler(tray, (_) async => null);
  addTearDown(() async {
    messenger.setMockMethodCallHandler(paths, null);
    messenger.setMockMethodCallHandler(tray, null);
    await docs.delete(recursive: true);
  });
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    ProviderScope(
      child: MusicApp(engine: Engine(), session: Session()),
    ),
  );
  await _settleIO(tester);
  final container = ProviderScope.containerOf(
    tester.element(find.byType(MusicHome)),
  );
  for (
    var i = 0;
    i < 400 &&
        (container.read(accountCatalogProvider).access == null ||
            container.read(libraryBrowserProvider).loading);
    i++
  ) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 10)),
    );
    await tester.pump(const Duration(milliseconds: 20));
  }
  expect(container.read(accountCatalogProvider).access, isNotNull);
  expect(container.read(libraryBrowserProvider).loading, isFalse);
  return container;
}

Finder _scrollContent() => find
    .byWidgetPredicate(
      (widget) => widget is ListView || widget is CustomScrollView,
    )
    .last;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() {
    final previous = HttpOverrides.current;
    HttpOverrides.global = _DirectHttp();
    addTearDown(() => HttpOverrides.global = previous);
  });

  testWidgets(
    'real connection failure persists, retry recovers, later HTTP failure retains lists',
    (tester) async {
      var server = (await tester.runAsync(_Server.start))!;
      final base = server.base;
      await tester.runAsync(server.close);
      addTearDown(() => server.close());
      final container = await _mount(tester, base);
      const offline = '无法连接服务器，请检查网络和服务器地址后重试';
      expect(find.text(offline), findsOneWidget);
      expect(find.widgetWithText(TextButton, '重试'), findsOneWidget);
      await tester.pump(const Duration(seconds: 6));
      expect(find.text(offline), findsOneWidget);

      server = (await tester.runAsync(() => _Server.start(port: base.port)))!;
      server.likes = ['cached.mp3'];
      server.entries = [
        {
          'name': 'cached.mp3',
          'path': 'cached.mp3',
          'kind': 'file',
          'sizeBytes': 123,
        },
      ];
      server.gate = Completer<void>();
      await tester.tap(find.widgetWithText(TextButton, '重试'));
      await _settleIO(tester);
      expect(server.requests, containsAll(['/v1/state', '/v1/entries']));
      expect(find.text('正在重试…'), findsOneWidget);
      expect(
        tester
            .widget<TextButton>(find.widgetWithText(TextButton, '正在重试…'))
            .onPressed,
        isNull,
      );
      expect(find.text(offline), findsOneWidget);
      // Pull while the button retry is pending shares the same request Future.
      await tester.drag(_scrollContent(), const Offset(0, 320));
      await _settleIO(tester);
      expect(server.requests, hasLength(2));
      server.gate!.complete();
      server.gate = null;
      await _settleIO(tester);
      expect(find.text(offline), findsNothing);
      expect(find.text('正在重试…'), findsNothing);
      expect(
        container.read(accountCatalogProvider).likes.paths.single.value,
        'cached.mp3',
      );
      expect(
        container.read(libraryBrowserProvider).page!.entries.single.name,
        'cached.mp3',
      );
      container.read(downloadProvider.notifier).discover({
        'offline.mp3': '/local/offline.mp3',
      });
      await tester.pump();

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'local_playlists',
        jsonEncode(
          encodeLocalCatalog(
            const LocalCatalog(
              tracks: [],
              playlists: [
                LocalPlaylist(id: 'local-only', name: '本地收藏', trackIds: []),
              ],
            ),
          ),
        ),
      );
      server.status = 503;
      await tester.drag(_scrollContent(), const Offset(0, 320));
      await _settleIO(tester);
      expect(server.requests, hasLength(4));
      expect(find.text('服务器暂时异常（503），请稍后重试'), findsOneWidget);
      expect(
        container.read(accountCatalogProvider).likes.paths.single.value,
        'cached.mp3',
      );
      expect(
        container.read(libraryBrowserProvider).page!.entries.single.name,
        'cached.mp3',
      );
      expect(
        container.read(downloadProvider).files['offline.mp3'],
        '/local/offline.mp3',
      );
      expect(
        container.read(accountCatalogProvider).local.playlists.single.name,
        '本地收藏',
      );
      await tester.tap(find.text('我的'));
      await _settleIO(tester);
      expect(find.text('cached.mp3'), findsOneWidget);
      expect(find.text('服务器暂时异常（503），请稍后重试'), findsOneWidget);
      await tester.tap(find.text('媒体库'));
      await _settleIO(tester);
      expect(find.text('cached.mp3'), findsOneWidget);
      server.status = 403;
      await tester.tap(find.widgetWithText(TextButton, '重试'));
      await _settleIO(tester);
      expect(find.text('没有访问权限，请检查账号权限后重试'), findsOneWidget);
      server.status = 200;
      await tester.tap(find.widgetWithText(TextButton, '重试'));
      await _settleIO(tester);
      expect(find.widgetWithText(TextButton, '重试'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await _settleIO(tester);
    },
  );

  testWidgets(
    'short playlists and empty mine support real pull refresh through completion',
    (tester) async {
      final server = (await tester.runAsync(_Server.start))!;
      addTearDown(server.close);
      await _mount(tester, server.base);
      expect(server.requests, hasLength(2));
      await tester.drag(_scrollContent(), const Offset(0, 340));
      await _settleIO(tester);
      expect(server.requests, hasLength(4));
      await tester.tap(find.text('我的'));
      await _settleIO(tester);
      expect(find.text('还没有喜欢的曲子'), findsOneWidget);
      server.gate = Completer<void>();
      await tester.drag(_scrollContent(), const Offset(0, 340));
      await _settleIO(tester);
      expect(server.requests, hasLength(6));
      expect(find.byType(RefreshProgressIndicator), findsOneWidget);
      server.gate!.complete();
      server.gate = null;
      await _settleIO(tester);
      expect(find.byType(RefreshProgressIndicator), findsNothing);
      expect(server.requests.where((path) => path == '/v1/state').length, 3);
      expect(server.requests.where((path) => path == '/v1/entries').length, 3);
      server.statuses['/v1/state'] = 401;
      await tester.drag(_scrollContent(), const Offset(0, 340));
      await _settleIO(tester);
      expect(find.text('登录已过期或未获授权，请重新登录后重试'), findsOneWidget);
      server.statuses.clear();
      await tester.tap(find.widgetWithText(TextButton, '重试'));
      await _settleIO(tester);
      expect(find.widgetWithText(TextButton, '重试'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await _settleIO(tester);
    },
  );

  test(
    'real connection refusal is explained without raw network details',
    () async {
      final server = await _Server.start();
      final base = server.base;
      await server.close();
      final client = LibraryClient();
      addTearDown(client.close);
      try {
        await client.fetchEntries(base, const LibraryPath(''));
        fail('Closed loopback port must fail');
      } catch (error) {
        expect(serverFailureMessage(error), '无法连接服务器，请检查网络和服务器地址后重试');
      }
    },
  );

  test('timeout and authorization messages omit exception details', () {
    expect(
      serverFailureMessage(TimeoutException('secret-token stack')),
      contains('超时'),
    );
    expect(serverFailureMessage(const LibraryException(401)), contains('重新登录'));
    expect(
      serverFailureMessage(Exception('secret-token stack')),
      '服务器数据无法读取，请稍后重试',
    );
  });

  test(
    'server switch rejects late real HTTP success in directory and catalog',
    () async {
      final old = await _Server.start();
      final next = await _Server.start();
      final container = ProviderContainer();
      addTearDown(() async {
        container.dispose();
        await old.close();
        await next.close();
      });
      SharedPreferences.setMockInitialValues({'device_id': 'switch-test'});
      old.likes = ['old.mp3'];
      next.likes = ['new.mp3'];
      final browser = container.read(libraryBrowserProvider.notifier);
      final catalog = container.read(accountCatalogProvider.notifier);
      browser.configure(old.base);
      await catalog.loadInitial(old.base);
      old.gate = Completer<void>();
      final oldDirectory = browser.load();
      final oldCatalog = catalog.refresh(old.base);
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (old.requests.length < 3 && DateTime.now().isBefore(deadline)) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      expect(old.requests, hasLength(3));
      await catalog.disconnect();
      browser.configure(next.base);
      await catalog.loadInitial(next.base);
      await browser.load();
      old.gate!.complete();
      expect(await oldDirectory, isFalse);
      expect(await oldCatalog, isFalse);
      expect(
        container.read(accountCatalogProvider).likes.paths.single.value,
        'new.mp3',
      );
      expect(container.read(libraryBrowserProvider).base, next.base);
      expect(
        container.read(libraryBrowserProvider).path,
        const LibraryPath(''),
      );
      expect(container.read(libraryBrowserProvider).error, isNull);
    },
  );
}
