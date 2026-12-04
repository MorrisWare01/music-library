import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:music_client/catalog/catalog_controller.dart';
import 'package:music_client/domain/identity.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_client/app.dart';
import 'package:music_client/domain/queue.dart';
import 'package:music_client/domain/track.dart';
import 'package:music_client/domain/library_path.dart';
import 'package:music_client/session/playback_state.dart';
import 'package:music_client/engine/playback_engine.dart';
import 'package:music_client/session/now_playing.dart';
import 'package:music_client/session/playback_session.dart';
import 'package:music_client/widgets/mobile_player.dart';
import 'package:music_client/widgets/playback_control_bar.dart';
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
    void Function(SessionCommand command) onCommand,
  ) async => SessionPermission.unavailable;
  @override
  Future<void> sync(PlaybackSnapshot snapshot) async {}
  @override
  Future<void> dispose() async {}
}

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
    // Hold startup before filesystem/network access: exercise only the shell.
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(paths, (_) => Completer<String?>().future);
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(paths, null);
    });
  });

  testWidgets('desktop account footer waits for initialization and keeps rail destinations mapped', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1100, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MusicApp(engine: _Engine(), session: _Session()));
    await tester.pumpAndSettle();

    expect(find.text('我的'), findsNothing);
    expect(tester.widget<NavigationRail>(find.byType(NavigationRail)).destinations, hasLength(4));
    final initialIndex = tester
        .widget<NavigationRail>(find.byType(NavigationRail))
        .selectedIndex;
    await tester.tap(find.byTooltip('我的'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<NavigationRail>(find.byType(NavigationRail)).selectedIndex,
      initialIndex,
    );
    expect(find.text('点击登录或注册'), findsNothing);

    await tester.tap(find.text('下载'));
    await tester.pumpAndSettle();
    expect(find.text('暂无下载任务'), findsOneWidget);
    expect(tester.widget<NavigationRail>(find.byType(NavigationRail)).selectedIndex, 2);
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    expect(find.text('当前账号'), findsOneWidget);
    expect(tester.widget<NavigationRail>(find.byType(NavigationRail)).selectedIndex, 3);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('queue heading is vertically centered with its back button', (tester) async {
    tester.view.physicalSize = const Size(1100, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MusicApp(engine: _Engine(), session: _Session()));
    await tester.pumpAndSettle();
    ProviderScope.containerOf(tester.element(find.byType(MusicHome)))
        .read(playbackStateProvider.notifier)
        .setQueue(QueueState(index: 0, phase: PlaybackPhase.paused, mode: PlaybackMode.sequence, items: [
          Track(
            name: '测试歌曲',
            relativePath: const LibraryPath('test.mp3'),
            source: const LocalSource('test.mp3'),
          ),
        ]));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('播放列表'));
    await tester.pumpAndSettle();
    final heading = tester.getRect(find.text('正在播放 · 1 首'));
    final back = tester.getRect(find.byTooltip('返回'));
    expect(heading.center.dy, closeTo(back.center.dy, 1));
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('mobile navigation groups downloads and settings under mine', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(360, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MusicApp(engine: _Engine(), session: _Session()));
    await tester.pumpAndSettle();
    expect(find.byType(NavigationRail), findsNothing);
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.byType(MobileMiniPlayer), findsOneWidget);
    expect(find.byType(PlaybackControlBar), findsNothing);
    await tester.tap(find.text('我的'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('下载'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('返回'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('游客'), findsOneWidget);
    await tester.tap(find.text('设置'));
    await tester.pumpAndSettle();
    expect(find.text('当前账号'), findsOneWidget);
    await tester.tap(find.byTooltip('返回'));
    await tester.pumpAndSettle();
    expect(find.text('游客'), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  for (final title in ['我喜欢的', '已下载']) {
    testWidgets('$title detail uses a single mobile title and back button', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(MusicApp(engine: _Engine(), session: _Session()));
      await tester.pumpAndSettle();
      await tester.tap(find.text(title));
      await tester.pumpAndSettle();
      expect(find.byTooltip('返回'), findsOneWidget);
      expect(find.text(title), findsOneWidget);
      expect(
        find.descendant(of: find.byType(AppBar), matching: find.text(title)),
        findsOneWidget,
      );
      expect(find.byType(TextField), findsOneWidget);
      expect(find.byType(MobileMiniPlayer), findsOneWidget);
      expect(find.byTooltip('删除歌单'), findsNothing);
      expect(tester.takeException(), isNull);

      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.byTooltip('返回'), findsNothing);
      expect(find.text('这个歌单是空的'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    });
  }

  for (final local in [false, true]) {
    testWidgets(
      '${local ? 'local' : 'library'} playlist detail moves actions to app bar',
      (tester) async {
        tester.view.physicalSize = const Size(320, 700);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          MusicApp(engine: _Engine(), session: _Session()),
        );
        await tester.pumpAndSettle();
        // Startup is held before path_provider; supply a resolved identity for
        // persistence rather than creating local data under an unknown scope.
        ProviderScope.containerOf(tester.element(find.byType(MusicHome)))
            .read(accountCatalogProvider.notifier)
            .initialize(
              const AccountCatalogState(
                access: CatalogAccess(deviceId: 'test-device'),
              ),
            );
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip(local ? '新建本地歌单' : '新建歌单'));
        await tester.pumpAndSettle();
        const name = '一个很长的歌单名称用于验证窄屏标题不会挤出操作按钮';
        await tester.enterText(find.byType(TextField).last, name);
        await tester.tap(find.text('确定'));
        await tester.pumpAndSettle();
        expect(find.byTooltip('返回'), findsOneWidget);
        expect(find.text(name), findsOneWidget);
        expect(
          find.descendant(
            of: find.byType(AppBar),
            matching: find.byTooltip('删除歌单'),
          ),
          findsOneWidget,
        );
        if (local) {
          expect(
            find.descendant(
              of: find.byType(AppBar),
              matching: find.byTooltip('导入本地歌曲'),
            ),
            findsOneWidget,
          );
        }
        expect(tester.takeException(), isNull);

        // Desktop retains its inline detail header; resizing back must not
        // duplicate that header under the mobile app bar.
        tester.view.physicalSize = const Size(1000, 780);
        await tester.pumpAndSettle();
        expect(find.byType(AppBar), findsNothing);
        expect(find.text(name), findsOneWidget);
        expect(find.byTooltip('返回'), findsOneWidget);
        tester.view.physicalSize = const Size(320, 700);
        await tester.pumpAndSettle();
        expect(find.byTooltip('返回'), findsOneWidget);
        expect(find.text(name), findsOneWidget);
        await tester.tap(find.byTooltip('返回'));
        await tester.pumpAndSettle();
        expect(find.byTooltip('返回'), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );
  }

  for (final local in [false, true]) {
    testWidgets(
      '${local ? 'local' : 'library'} playlist deletion requires confirmation',
      (tester) async {
        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          MusicApp(engine: _Engine(), session: _Session()),
        );
        await tester.pumpAndSettle();
        ProviderScope.containerOf(tester.element(find.byType(MusicHome)))
            .read(accountCatalogProvider.notifier)
            .initialize(
              const AccountCatalogState(
                access: CatalogAccess(deviceId: 'test-device'),
              ),
            );
        await tester.pumpAndSettle();
        await tester.tap(find.byTooltip(local ? '新建本地歌单' : '新建歌单'));
        await tester.pumpAndSettle();
        const name = '待删除的歌单';
        await tester.enterText(find.byType(TextField).last, name);
        await tester.tap(find.text('确定'));
        await tester.pumpAndSettle();

        await tester.tap(find.byTooltip('返回'));
        await tester.pumpAndSettle();
        expect(find.text(name), findsOneWidget);
        expect(find.byTooltip('删除歌单'), findsNothing);
        await tester.tap(find.text(name));
        await tester.pumpAndSettle();
        expect(find.byTooltip('删除歌单'), findsOneWidget);

        await tester.tap(find.byTooltip('删除歌单'));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        expect(find.text(local ? '删除本地歌单' : '删除歌单'), findsOneWidget);
        expect(find.textContaining('删除「$name」？'), findsOneWidget);
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.text(name), findsOneWidget);

        // Dismissing the dialog with Back must also preserve the playlist.
        await tester.tap(find.byTooltip('删除歌单'));
        await tester.pumpAndSettle();
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.text(name), findsOneWidget);

        await tester.tap(find.byTooltip('删除歌单'));
        await tester.pumpAndSettle();
        await tester.tap(find.widgetWithText(FilledButton, '删除'));
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(find.text(name), findsNothing);
        expect(find.byTooltip('返回'), findsNothing);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );
  }

  testWidgets('wide windows keep desktop shell, resizing switches layout', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(1000, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    await tester.pumpWidget(MusicApp(engine: _Engine(), session: _Session()));
    await tester.pumpAndSettle();
    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.byType(PlaybackControlBar), findsOneWidget);
    expect(find.byType(NavigationBar), findsNothing);
    tester.view.physicalSize = const Size(390, 780);
    await tester.pumpAndSettle();
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.byType(NavigationRail), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });
}
