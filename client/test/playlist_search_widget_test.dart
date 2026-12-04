import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_client/app.dart';
import 'package:music_client/catalog/catalog_controller.dart';
import 'package:music_client/domain/library_path.dart';
import 'package:music_client/domain/identity.dart';
import 'package:music_client/domain/local_playlist.dart';
import 'package:music_client/domain/playlists.dart';
import 'package:music_client/engine/playback_engine.dart';
import 'package:music_client/session/now_playing.dart';
import 'package:music_client/session/playback_session.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Engine implements PlaybackEngine {
  @override
  Stream<PlaybackSnapshot> get snapshots => const Stream.empty();
  @override
  Future<void> dispose() async {}
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Session implements PlaybackSession {
  @override
  Future<SessionPermission> start(
    void Function(SessionCommand) onCommand,
  ) async => SessionPermission.unavailable;
  @override
  Future<void> sync(PlaybackSnapshot snapshot) async {}
  @override
  Future<void> dispose() async {}
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    const tray = MethodChannel('tray_manager');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(tray, (_) async => null);
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(tray, null),
    );
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(paths, (_) => Completer<String?>().future);
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(paths, null),
    );
  });

  Future<void> open(WidgetTester tester) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MusicApp(engine: _Engine(), session: _Session()));
    await tester.pumpAndSettle();
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MusicHome)),
    );
    container
        .read(accountCatalogProvider.notifier)
        .update(
          playlists: const PlaylistsState([
            Playlist(
              id: 'one',
              name: '通勤',
              tracks: [LibraryPath('intro.mp3'), LibraryPath('Night.mp3')],
            ),
            Playlist(
              id: 'two',
              name: 'Night Mix',
              tracks: [LibraryPath('other.mp3')],
            ),
          ]),
          local: const LocalCatalog(
            tracks: [
              ImportedTrack(
                id: 'song',
                name: 'Night 本地.mp3',
                fileName: 'song.mp3',
              ),
            ],
            playlists: [
              LocalPlaylist(id: 'one', name: '本地收藏', trackIds: ['song']),
            ],
          ),
        );
    await tester.pumpAndSettle();
    addTearDown(() async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });
  }

  testWidgets(
    'batch adds selected library tracks with one destination choice',
    (tester) async {
      await open(tester);
      await tester.tap(find.widgetWithText(ListTile, '通勤'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('批量'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('batch-select-all')));
      await tester.pump();
      await tester.ensureVisible(find.text('添加歌单'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('添加歌单'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('添加到歌单 · 2 首'), findsOneWidget);
      await tester.tap(find.text('Night Mix'));
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(MusicHome, skipOffstage: false)),
      );
      final tracks = container
          .read(accountCatalogProvider)
          .playlists
          .find('two')!
          .tracks;
      expect(tracks.map((path) => path.value), [
        'other.mp3',
        'intro.mp3',
        'Night.mp3',
      ]);
      expect(find.text('退出批量'), findsOneWidget);
      expect(find.text('全选 | 已选中 2 首'), findsOneWidget);
      // Adding the same selection again must not duplicate or toggle tracks.
      await tester.tap(find.text('添加歌单'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.tap(find.text('Night Mix'));
      await tester.pumpAndSettle();
      expect(
        container
            .read(accountCatalogProvider)
            .playlists
            .find('two')!
            .tracks
            .length,
        3,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('local batch targets local playlists and cannot download', (
    tester,
  ) async {
    await open(tester);
    final container = ProviderScope.containerOf(
      tester.element(find.byType(MusicHome)),
    );
    final previous = container.read(accountCatalogProvider);
    container
        .read(accountCatalogProvider.notifier)
        .initialize(
          AccountCatalogState(
            access: const CatalogAccess(deviceId: 'test'),
            playlists: previous.playlists,
            local: LocalCatalog(
              tracks: previous.local.tracks,
              playlists: [
                ...previous.local.playlists,
                const LocalPlaylist(id: 'target', name: '本地目标', trackIds: []),
              ],
            ),
          ),
        );
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, '本地收藏'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('批量'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('batch-select-all')));
    await tester.pump();
    // Unsupported actions are hidden, rather than showing a disabled download.
    expect(find.widgetWithText(TextButton, '下载'), findsNothing);
    await tester.ensureVisible(find.text('添加歌单'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('添加歌单'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.text('添加到本地歌单 · 1 首'), findsOneWidget);
    await tester.tap(find.text('本地目标'));
    await tester.pumpAndSettle();
    expect(
      container
          .read(accountCatalogProvider)
          .local
          .findPlaylist('target')!
          .trackIds,
      ['song'],
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('search separates playlist/song results and labels membership', (
    tester,
  ) async {
    await open(tester);
    expect(find.text('搜索歌单或歌单内歌曲'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'night');
    await tester.pumpAndSettle();
    expect(find.text('歌单 · 1'), findsOneWidget);
    expect(find.text('歌曲 · 2'), findsOneWidget);
    expect(find.text('Night Mix'), findsOneWidget);
    expect(find.text('Night.mp3'), findsOneWidget);
    expect(find.text('Night 本地.mp3'), findsOneWidget);
    expect(find.text('歌单 · 通勤'), findsOneWidget);
    expect(find.text('本地歌单 · 本地收藏'), findsOneWidget);
    expect(find.text('intro.mp3'), findsNothing);
    expect(find.byTooltip('打开所属歌单'), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('list and per-playlist detail searches are independent', (
    tester,
  ) async {
    await open(tester);
    await tester.enterText(find.byType(TextField), '通勤');
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, '通勤'));
    await tester.pumpAndSettle();
    expect(find.text('搜索当前歌单'), findsOneWidget);
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
    expect(find.text('intro.mp3'), findsOneWidget);
    expect(find.text('Night.mp3'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'intro');
    await tester.pumpAndSettle();
    expect(find.text('Night.mp3'), findsNothing);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      '通勤',
    );
    await tester.tap(find.byTooltip('清除'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, '本地收藏'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      isEmpty,
    );
    await tester.enterText(find.byType(TextField), 'missing');
    await tester.pumpAndSettle();
    expect(find.text('没有匹配的曲子'), findsOneWidget);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(ListTile, '通勤'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'intro',
    );
    await tester.tap(find.byTooltip('清除'));
    await tester.pumpAndSettle();
    expect(find.text('Night.mp3'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'song source opens an unfiltered detail and back preserves query',
    (tester) async {
      await open(tester);
      await tester.enterText(find.byType(TextField), 'night');
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('打开所属歌单').first);
      await tester.pumpAndSettle();
      expect(find.text('intro.mp3'), findsOneWidget);
      expect(find.text('Night.mp3'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        'night',
      );
      await tester.tap(find.byTooltip('打开所属歌单').last);
      await tester.pumpAndSettle();
      expect(find.text('本地收藏'), findsOneWidget);
      expect(find.text('Night 本地.mp3'), findsOneWidget);
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'no matches has a combined empty state and clearing restores list',
    (tester) async {
      await open(tester);
      await tester.enterText(find.byType(TextField), 'not found');
      await tester.pumpAndSettle();
      expect(find.text('没有匹配的歌单或歌曲'), findsOneWidget);
      await tester.tap(find.byTooltip('清除'));
      await tester.pumpAndSettle();
      expect(find.text('通勤'), findsOneWidget);
      expect(find.text('本地收藏'), findsOneWidget);
      expect(find.text('我喜欢的'), findsOneWidget);
      expect(find.text('已下载'), findsOneWidget);
    },
  );
}
