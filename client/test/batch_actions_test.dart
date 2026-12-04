import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_client/app.dart';
import 'package:music_client/catalog/catalog_controller.dart';
import 'package:music_client/domain/download.dart';
import 'package:music_client/domain/identity.dart';
import 'package:music_client/domain/library_path.dart';
import 'package:music_client/domain/local_playlist.dart';
import 'package:music_client/domain/playlists.dart';
import 'package:music_client/domain/queue.dart';
import 'package:music_client/domain/track.dart';
import 'package:music_client/download/download_controller.dart';
import 'package:music_client/engine/playback_engine.dart';
import 'package:music_client/session/now_playing.dart';
import 'package:music_client/session/playback_session.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Engine implements PlaybackEngine {
  int plays = 0;
  @override
  Stream<PlaybackSnapshot> get snapshots => const Stream.empty();
  @override
  double get volume => 70;
  @override
  Future<void> dispose() async {}
  @override
  Future<void> pause() async {}
  @override
  Future<void> play() async {
    plays++;
  }

  @override
  Future<void> seek(Duration position) async {}
  @override
  Future<void> setPlaybackMode(PlaybackMode mode) async {}
  @override
  Future<void> setQueue(List<Track> tracks, int index) async {}
  @override
  Future<void> setVolume(double percent) async {}
  @override
  Future<void> skipBy(int delta) async {}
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

class _Downloads extends DownloadController {
  final removed = <String>[];
  bool failSecond = false;
  @override
  DownloadState build() => const DownloadState(
    statuses: {'a.mp3': DownloadDone(), 'b.mp3': DownloadDone()},
    order: ['a.mp3', 'b.mp3'],
  );
  @override
  Future<void> remove(String key) async {
    if (key == 'b.mp3' && failSecond) throw StateError('disk error');
    removed.add(key);
    state = DownloadState(
      statuses: {...state.statuses}..remove(key),
      order: state.order.where((id) => id != key).toList(),
    );
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(paths, (_) => Completer<String?>().future);
    addTearDown(
      () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(paths, null),
    );
  });

  Future<ProviderContainer> mount(
    WidgetTester tester, {
    _Downloads? downloads,
  }) async {
    tester.view.physicalSize = const Size(1100, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          if (downloads != null) downloadProvider.overrideWith(() => downloads),
        ],
        child: MusicApp(engine: _Engine(), session: _Session()),
      ),
    );
    await tester.pumpAndSettle();
    return ProviderScope.containerOf(tester.element(find.byType(MusicHome)));
  }

  Future<void> selectAll(WidgetTester tester) async {
    await tester.tap(find.text('批量'));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('batch-select-all')));
    await tester.pumpAndSettle();
    expect(find.text('全选 | 已选中 2 首'), findsOneWidget);
    expect(find.byType(NavigationRail), findsOneWidget);
  }

  testWidgets(
    'batch download deletion confirms once and removes selected tasks',
    (tester) async {
      final downloads = _Downloads();
      await mount(tester, downloads: downloads);
      await tester.tap(find.text('下载'));
      await tester.pumpAndSettle();
      await selectAll(tester);
      await tester.tap(find.text('删除下载'));
      await tester.pumpAndSettle();
      expect(downloads.removed, isEmpty);
      expect(find.textContaining('服务器上的歌曲不受影响'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(find.text('全选 | 已选中 2 首'), findsOneWidget);
      await tester.tap(find.text('删除下载'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, '删除'));
      await tester.pumpAndSettle();
      expect(downloads.removed, ['a.mp3', 'b.mp3']);
      expect(find.text('暂无下载任务'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets('partial download deletion keeps only failed tasks selected', (
    tester,
  ) async {
    final downloads = _Downloads()..failSecond = true;
    await mount(tester, downloads: downloads);
    await tester.tap(find.text('下载'));
    await tester.pumpAndSettle();
    await selectAll(tester);
    await tester.tap(find.text('删除下载'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pumpAndSettle();
    expect(downloads.removed, ['a.mp3']);
    expect(find.text('全选 | 已选中 1 首'), findsOneWidget);
    expect(find.text('成功 1 首，失败 1 首'), findsOneWidget);
    downloads.failSecond = false;
    await tester.tap(find.text('删除下载'));
    await tester.pumpAndSettle();
    expect(find.textContaining('删除 1 首'), findsOneWidget);
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pumpAndSettle();
    expect(downloads.removed, ['a.mp3', 'b.mp3']);
    expect(find.text('暂无下载任务'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
    'batch playlist removal keeps files and other playlists unchanged',
    (tester) async {
      final container = await mount(tester);
      final paths = [
        LibraryPath.tryParse('a.mp3')!,
        LibraryPath.tryParse('b.mp3')!,
      ];
      container
          .read(accountCatalogProvider.notifier)
          .initialize(
            AccountCatalogState(
              access: const CatalogAccess(deviceId: 'test'),
              playlists: PlaylistsState([
                Playlist(id: 'one', name: '目标歌单', tracks: paths),
                Playlist(id: 'two', name: '其他歌单', tracks: paths),
              ]),
            ),
          );
      await tester.pumpAndSettle();
      await tester.tap(find.text('目标歌单'));
      await tester.pumpAndSettle();
      await selectAll(tester);
      await tester.ensureVisible(find.text('从歌单移除'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('从歌单移除'));
      await tester.pumpAndSettle();
      expect(find.textContaining('不会删除媒体库或下载文件'), findsOneWidget);
      await tester.tap(find.widgetWithText(FilledButton, '移除'));
      await tester.pumpAndSettle();
      final playlists = container.read(accountCatalogProvider).playlists;
      expect(playlists.find('one')!.tracks, isEmpty);
      expect(playlists.find('two')!.tracks, paths);
      expect(find.text('退出批量'), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'batch local removal confirms once and retains shared imported copies',
    (tester) async {
      final container = await mount(tester);
      container
          .read(accountCatalogProvider.notifier)
          .initialize(
            const AccountCatalogState(
              access: CatalogAccess(deviceId: 'test'),
              local: LocalCatalog(
                tracks: [
                  ImportedTrack(id: 'a', name: '本地 A', fileName: 'a.mp3'),
                  ImportedTrack(id: 'b', name: '本地 B', fileName: 'b.mp3'),
                ],
                playlists: [
                  LocalPlaylist(id: 'one', name: '本地目标', trackIds: ['a', 'b']),
                  LocalPlaylist(id: 'two', name: '其他本地', trackIds: ['b']),
                ],
              ),
            ),
          );
      await tester.pumpAndSettle();
      await tester.tap(find.text('本地目标'));
      await tester.pumpAndSettle();
      await selectAll(tester);
      await tester.tap(find.text('移除'));
      await tester.pumpAndSettle();
      expect(find.textContaining('其中 1 首'), findsOneWidget);
      expect(container.read(accountCatalogProvider).local.tracks, hasLength(2));
      await tester.tap(find.widgetWithText(FilledButton, '移除'));
      await tester.pumpAndSettle();
      final local = container.read(accountCatalogProvider).local;
      expect(local.findPlaylist('one')!.trackIds, isEmpty);
      expect(local.findPlaylist('two')!.trackIds, ['b']);
      expect(local.tracks.map((track) => track.id), ['b']);
      expect(find.byType(AlertDialog), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
