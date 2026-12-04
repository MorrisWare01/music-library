import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_client/api/library_client.dart';
import 'package:music_client/app.dart';
import 'package:music_client/widgets/account_dialog.dart';
import 'package:music_client/catalog/catalog_controller.dart';
import 'package:music_client/domain/identity.dart';
import 'package:music_client/domain/library_entry.dart';
import 'package:music_client/domain/library_path.dart';
import 'package:music_client/domain/likes.dart';
import 'package:music_client/domain/playlists.dart';
import 'package:music_client/domain/queue.dart';
import 'package:music_client/domain/track.dart';
import 'package:music_client/engine/playback_engine.dart';
import 'package:music_client/library/library_browser_controller.dart';
import 'package:music_client/session/now_playing.dart';
import 'package:music_client/session/playback_session.dart';
import 'package:shared_preferences/shared_preferences.dart';

class Engine implements PlaybackEngine {
  int clears = 0;
  @override
  Stream<PlaybackSnapshot> get snapshots => const Stream.empty();
  @override
  double get volume => 70;
  @override
  Future<void> dispose() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> play() async {}
  @override
  Future<void> seek(Duration position) async {}
  @override
  Future<void> setPlaybackMode(PlaybackMode mode) async {}
  @override
  Future<void> setQueue(List<Track> tracks, int index) async {
    if (tracks.isEmpty) clears++;
  }

  @override
  Future<void> setVolume(double percent) async {}
  @override
  Future<void> skipBy(int delta) async {}
}

class Session implements PlaybackSession {
  @override
  Future<SessionPermission> start(
    void Function(SessionCommand) onCommand,
  ) async => SessionPermission.unavailable;
  @override
  Future<void> sync(PlaybackSnapshot snapshot) async {}
  @override
  Future<void> dispose() async {}
}

class Repository extends CatalogRepository {
  Repository() : super(client: LibraryClient());
  final requests = <({Uri base, CatalogAccess access})>[];
  @override
  Future<CatalogState> fetch(Uri base, CatalogAccess access) async {
    requests.add((base: base, access: access));
    return const CatalogState(LikesState.empty, PlaylistsState.empty);
  }
}

class Browser extends LibraryBrowserRepository {
  Browser() : super(client: LibraryClient());
  final requests = <Uri>[];
  bool fail = false;
  @override
  Future<LibraryPage> fetch(Uri base, LibraryPath path) async {
    requests.add(base);
    if (fail) throw const LibraryException(503);
    return LibraryPage(path: path, entries: const []);
  }
}

void main() {
  testWidgets(
    'confirmation reconnects in place and never sends the old token to the new server',
    (tester) async {
      final docs = (await tester.runAsync(
        () => Directory.systemTemp.createTemp('music-reconnect-'),
      ))!;
      final repo = Repository();
      final browser = Browser();
      final engine = Engine();
      SharedPreferences.setMockInitialValues({
        'server_url': 'http://old.example.com',
        'session_server_url': 'http://old.example.com',
        'device_id': 'device-0001',
        'session_token': 'old-token',
        'account_id': 'old-account',
        'account_name': 'Old account',
      });
      const trayChannel = MethodChannel('tray_manager');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(trayChannel, (_) async => null);
      const channel = MethodChannel('plugins.flutter.io/path_provider');
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (_) async => docs.path);
      addTearDown(() async {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(trayChannel, null);
        repo.client.close();
        browser.client.close();
        await docs.delete(recursive: true);
      });
      tester.view.physicalSize = const Size(1100, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            catalogRepositoryProvider.overrideWithValue(repo),
            libraryBrowserRepositoryProvider.overrideWithValue(browser),
          ],
          child: MusicApp(engine: engine, session: Session()),
        ),
      );
      Future<void> settleIO() async {
        for (var i = 0; i < 30; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)),
          );
          await tester.pump(const Duration(milliseconds: 20));
        }
      }

      await settleIO();
      expect(repo.requests.single.access.account?.token, 'old-token');
      expect(browser.requests.single.host, 'old.example.com');
      await tester.tap(find.text('设置').first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('服务器地址'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'http://new.example.com');
      await tester.tap(find.text('确认并重新连接'));
      await settleIO();
      expect(engine.clears, 1);
      expect(repo.requests.last.base.host, 'new.example.com');
      expect(repo.requests.last.access.account, isNull);
      expect(browser.requests.last.host, 'new.example.com');
      expect(find.text('已重新连接服务器'), findsOneWidget);
      expect(find.text('正在重新连接服务器…'), findsNothing);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('session_token'), isNull);
      expect(prefs.getString('server_url'), 'http://new.example.com');
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.person_outline));
      await tester.pumpAndSettle();
      expect(find.byType(AccountDialog), findsOneWidget);
      expect(
        tester.widget<NavigationRail>(find.byType(NavigationRail)).selectedIndex,
        3,
      );
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<NavigationRail>(find.byType(NavigationRail)).selectedIndex,
        3,
      );
      await tester.tap(find.byIcon(Icons.person_outline));
      await tester.pumpAndSettle();
      // Complete the dialog with the same result as a successful login.
      Navigator.of(tester.element(find.byType(AccountDialog))).pop(
        const AccountSession(token: 'new-token', id: 'new-account', username: 'Ada'),
      );
      await settleIO();
      expect(find.byType(AccountDialog), findsNothing);
      expect(repo.requests.last.access.account?.username, 'Ada');
      expect(
        tester.widget<NavigationRail>(find.byType(NavigationRail)).selectedIndex,
        isNull,
      );
      expect(find.text('我喜欢的 · 0 首'), findsOneWidget);
      await tester.tap(find.text('设置').first);
      await tester.pumpAndSettle();
      // A failed connection remains recoverable, including retrying the same URL.
      browser.fail = true;
      await tester.tap(find.text('服务器地址'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextField),
        'http://retry.example.com',
      );
      await tester.tap(find.text('确认并重新连接'));
      await settleIO();
      expect(find.text('正在重新连接服务器…'), findsNothing);
      expect(browser.requests.last.host, 'retry.example.com');
      final requestsBeforeRetry = browser.requests.length;
      browser.fail = false;
      await tester.tap(find.text('服务器地址'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('确认并重新连接'));
      await settleIO();
      expect(browser.requests.length, requestsBeforeRetry + 1);
      expect(find.text('正在重新连接服务器…'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await settleIO();
    },
  );
}
