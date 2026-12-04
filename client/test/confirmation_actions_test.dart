import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_client/app.dart';
import 'package:music_client/catalog/catalog_controller.dart';
import 'package:music_client/domain/download.dart';
import 'package:music_client/domain/identity.dart';
import 'package:music_client/domain/local_playlist.dart';
import 'package:music_client/domain/queue.dart';
import 'package:music_client/domain/track.dart';
import 'package:music_client/download/download_controller.dart';
import 'package:music_client/engine/playback_engine.dart';
import 'package:music_client/session/now_playing.dart';
import 'package:music_client/session/playback_session.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Engine implements PlaybackEngine {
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
  int removals = 0;
  @override
  DownloadState build() => const DownloadState(
    statuses: {'song.mp3': DownloadDone()},
    titles: {'song.mp3': '测试下载'},
    order: ['song.mp3'],
  );
  @override
  Future<void> remove(String key) async {
    removals++;
    state = const DownloadState();
  }
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(paths, (_) => Completer<String?>().future);
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(paths, null);
    });
  });

  Future<ProviderContainer> mount(
    WidgetTester tester, {
    _Downloads? downloads,
  }) async {
    tester.view.physicalSize = const Size(360, 780);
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

  testWidgets('deleting a download only proceeds after confirmation', (
    tester,
  ) async {
    final downloads = _Downloads();
    await mount(tester, downloads: downloads);
    await tester.tap(find.text('我的'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('下载'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('删除'));
    await tester.pumpAndSettle();
    expect(downloads.removals, 0);
    expect(find.textContaining('服务器上的歌曲不受影响'), findsOneWidget);
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(downloads.removals, 0);
    await tester.tap(find.byTooltip('删除'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, '删除'));
    await tester.pumpAndSettle();
    expect(downloads.removals, 1);
    expect(find.text('暂无下载任务'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final shared in [false, true]) {
    testWidgets('local song removal confirms file deletion: shared=$shared', (
      tester,
    ) async {
      final container = await mount(tester);
      tester.view.physicalSize = const Size(1000, 780);
      await tester.pumpAndSettle();
      container
          .read(accountCatalogProvider.notifier)
          .initialize(
            AccountCatalogState(
              access: const CatalogAccess(deviceId: 'test'),
              local: LocalCatalog(
                tracks: const [
                  ImportedTrack(
                    id: 'song',
                    name: '本地歌曲.mp3',
                    fileName: 'song.mp3',
                  ),
                ],
                playlists: [
                  const LocalPlaylist(
                    id: 'one',
                    name: '本地列表',
                    trackIds: ['song'],
                  ),
                  if (shared)
                    const LocalPlaylist(
                      id: 'two',
                      name: '其他列表',
                      trackIds: ['song'],
                    ),
                ],
              ),
            ),
          );
      await tester.pumpAndSettle();
      await tester.tap(find.text('本地列表'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('从歌单移除'));
      await tester.pumpAndSettle();
      if (!shared) {
        expect(find.textContaining('不影响原始文件'), findsOneWidget);
        expect(
          container.read(accountCatalogProvider).local.tracks,
          hasLength(1),
        );
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(
          container.read(accountCatalogProvider).local.tracks,
          hasLength(1),
        );
        await tester.tap(find.byTooltip('从歌单移除'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, '移除'));
        await tester.pumpAndSettle();
      } else {
        expect(find.byType(AlertDialog), findsNothing);
      }
      final local = container.read(accountCatalogProvider).local;
      expect(local.findPlaylist('one')!.trackIds, isEmpty);
      expect(local.tracks, hasLength(shared ? 1 : 0));
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
