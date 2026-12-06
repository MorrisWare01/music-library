import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_client/app.dart';
import 'package:music_client/catalog/catalog_controller.dart';
import 'package:music_client/domain/identity.dart';
import 'package:music_client/domain/library_path.dart';
import 'package:music_client/domain/local_playlist.dart';
import 'package:music_client/domain/playlists.dart';
import 'package:music_client/domain/queue.dart';
import 'package:music_client/domain/track.dart';
import 'package:music_client/engine/playback_engine.dart';
import 'package:music_client/session/now_playing.dart';
import 'package:music_client/session/playback_session.dart';
import 'package:music_client/session/playback_state.dart';
import 'package:music_client/widgets/batch_track_selection.dart';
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

List<LibraryPath> _paths(int count) => [
  for (var i = 0; i < count; i++)
    LibraryPath('album/track_${i.toString().padLeft(3, '0')}.mp3'),
];

List<Track> _tracks(List<LibraryPath> paths) => [
  for (final path in paths)
    Track(
      name: path.segments.last,
      relativePath: path,
      source: RemoteSource(Uri.parse('https://example.test/${path.value}')),
    ),
];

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
    const tray = MethodChannel('tray_manager');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(tray, (_) async => null);
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(tray, null);
    });
  });

  Future<ProviderContainer> openApp(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1100, 700);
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
        .initialize(
          const AccountCatalogState(
            access: CatalogAccess(deviceId: 'test-device'),
          ),
        );
    await tester.pumpAndSettle();
    return container;
  }

  Finder _detailList() {
    final matches = find
        .descendant(
          of: find.byType(BatchTrackSelection),
          matching: find.byType(Scrollable),
        )
        .evaluate()
        .where((element) {
          final widget = element.widget as Scrollable;
          return widget.axisDirection == AxisDirection.down ||
              widget.axisDirection == AxisDirection.up;
        })
        .toList();
    expect(matches, hasLength(1));
    return find.byWidget(matches.single.widget);
  }

  Finder _trackInDetail(String name) => find.descendant(
    of: find.byType(BatchTrackSelection),
    matching: find.text(name),
  );

  bool _isVisible(WidgetTester tester, Finder row) {
    if (row.evaluate().isEmpty) return false;
    final list = _detailList();
    return tester.getRect(list).overlaps(tester.getRect(row));
  }

  Future<void> _scrollDetailTo(WidgetTester tester, double offset) async {
    final list = _detailList();
    final state = tester.state<ScrollableState>(list);
    state.position.jumpTo(
      offset.clamp(0.0, state.position.maxScrollExtent),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'opening playlist scrolls current playing track into view',
    (tester) async {
      final paths = _paths(40);
      final current = paths[28];
      final container = await openApp(tester);
      container
          .read(accountCatalogProvider.notifier)
          .update(
            playlists: PlaylistsState([
              Playlist(id: 'long', name: '长列表', tracks: paths),
            ]),
          );
      container
          .read(playbackStateProvider.notifier)
          .setQueue(
            QueueState(
              index: 28,
              phase: PlaybackPhase.paused,
              mode: PlaybackMode.sequence,
              items: _tracks(paths),
            ),
          );
      await tester.pumpAndSettle();

      await tester.tap(find.text('长列表'));
      await tester.pumpAndSettle();

      final currentName = current.segments.last;
      expect(
        _isVisible(tester, _trackInDetail(currentName)),
        isTrue,
        reason: 'current track should be visible after opening playlist',
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'reopening playlist locates current track instead of prior scroll offset',
    (tester) async {
      final paths = _paths(40);
      final current = paths[28];
      final container = await openApp(tester);
      container
          .read(accountCatalogProvider.notifier)
          .update(
            playlists: PlaylistsState([
              Playlist(id: 'long', name: '长列表', tracks: paths),
            ]),
          );
      container
          .read(playbackStateProvider.notifier)
          .setQueue(
            QueueState(
              index: 28,
              phase: PlaybackPhase.paused,
              mode: PlaybackMode.sequence,
              items: _tracks(paths),
            ),
          );
      await tester.pumpAndSettle();

      await tester.tap(find.text('长列表'));
      await tester.pumpAndSettle();

      final currentName = current.segments.last;
      // Park at a non-zero offset where the current track stays off-screen.
      await _scrollDetailTo(tester, 300);
      expect(_trackInDetail(currentName), findsNothing);
      final parkedOffset =
          tester.state<ScrollableState>(_detailList()).position.pixels;

      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('长列表'));
      await tester.pumpAndSettle();

      expect(
        _isVisible(tester, _trackInDetail(currentName)),
        isTrue,
        reason: 'reopen must reveal current track, not prior scroll offset',
      );
      final reopenedOffset =
          tester.state<ScrollableState>(_detailList()).position.pixels;
      expect(
        (reopenedOffset - parkedOffset).abs() > 1,
        isTrue,
        reason: 'must not restore the parked scroll offset ($parkedOffset)',
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'opening queue reveals current track instead of prior scroll offset',
    (tester) async {
      final paths = _paths(40);
      final current = paths[28];
      final container = await openApp(tester);
      container
          .read(playbackStateProvider.notifier)
          .setQueue(
            QueueState(
              index: 28,
              phase: PlaybackPhase.paused,
              mode: PlaybackMode.sequence,
              items: _tracks(paths),
            ),
          );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('播放列表'));
      await tester.pumpAndSettle();
      expect(find.text('正在播放 · 40 首'), findsOneWidget);

      final currentName = current.segments.last;
      expect(
        _isVisible(tester, _trackInDetail(currentName)),
        isTrue,
        reason: 'first queue open should reveal current track',
      );

      await _scrollDetailTo(tester, 0);
      expect(_trackInDetail(currentName), findsNothing);

      await tester.tap(find.byTooltip('返回'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('播放列表'));
      // Allow refresh + post-frame reveal attempts.
      await tester.pumpAndSettle();
      for (var i = 0; i < 16; i++) {
        await tester.pump();
      }

      expect(
        _isVisible(tester, _trackInDetail(currentName)),
        isTrue,
        reason: 'queue reopen should reveal current track',
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'opening queue does not paint the top row before revealing current',
    (tester) async {
      final paths = _paths(40);
      final current = paths[28];
      final container = await openApp(tester);
      container
          .read(playbackStateProvider.notifier)
          .setQueue(
            QueueState(
              index: 28,
              phase: PlaybackPhase.paused,
              mode: PlaybackMode.sequence,
              items: _tracks(paths),
            ),
          );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('播放列表'));
      // First frame after open: list may still be settling; it must not be
      // shown at the top while the current track is elsewhere.
      await tester.pump();

      final opacityFinder = find.descendant(
        of: find.byType(BatchTrackSelection),
        matching: find.byType(Opacity),
      );
      expect(opacityFinder, findsOneWidget);
      final firstOpacity = tester.widget<Opacity>(opacityFinder).opacity;
      final currentName = current.segments.last;
      if (firstOpacity > 0) {
        expect(
          _isVisible(tester, _trackInDetail(currentName)),
          isTrue,
          reason: 'if the list is painted, current must already be in view',
        );
        expect(_isVisible(tester, _trackInDetail('track_000.mp3')), isFalse);
      }

      await tester.pumpAndSettle();
      for (var i = 0; i < 16; i++) {
        await tester.pump();
      }
      expect(tester.widget<Opacity>(opacityFinder).opacity, 1);
      expect(_isVisible(tester, _trackInDetail(currentName)), isTrue);
      expect(_isVisible(tester, _trackInDetail('track_000.mp3')), isFalse);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'Windows queue reveals current track with measured row height',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
      });

      final paths = _paths(40);
      final current = paths[28];
      final container = await openApp(tester);
      container
          .read(playbackStateProvider.notifier)
          .setQueue(
            QueueState(
              index: 28,
              phase: PlaybackPhase.paused,
              mode: PlaybackMode.sequence,
              items: _tracks(paths),
            ),
          );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('播放列表'));
      await tester.pumpAndSettle();
      for (var i = 0; i < 16; i++) {
        await tester.pump();
      }

      final currentName = current.segments.last;
      expect(
        _isVisible(tester, _trackInDetail(currentName)),
        isTrue,
        reason:
            'Windows queue rows are shorter than 53px; '
            'current track must still enter the viewport',
      );
      final offset =
          tester.state<ScrollableState>(_detailList()).position.pixels;
      expect(
        offset < 28 * 53.0 - 1,
        isTrue,
        reason:
            'must not use the Android padded 53px stride on Windows '
            '(offset=$offset)',
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'opening playlist does not scroll when current track is not in the list',
    (tester) async {
      final paths = _paths(40);
      final other = [
        for (var i = 0; i < 40; i++)
          LibraryPath('other/song_${i.toString().padLeft(3, '0')}.mp3'),
      ];
      final container = await openApp(tester);
      container
          .read(accountCatalogProvider.notifier)
          .update(
            playlists: PlaylistsState([
              Playlist(id: 'long', name: '长列表', tracks: paths),
            ]),
          );
      container
          .read(playbackStateProvider.notifier)
          .setQueue(
            QueueState(
              index: 28,
              phase: PlaybackPhase.paused,
              mode: PlaybackMode.sequence,
              items: _tracks(other),
            ),
          );
      await tester.pumpAndSettle();

      await tester.tap(find.text('长列表'));
      await tester.pumpAndSettle();

      expect(_isVisible(tester, _trackInDetail('track_000.mp3')), isTrue);
      expect(_isVisible(tester, _trackInDetail('track_028.mp3')), isFalse);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets('opening an empty playlist does not scroll', (tester) async {
    final container = await openApp(tester);
    container
        .read(accountCatalogProvider.notifier)
        .update(
          playlists: PlaylistsState([
            const Playlist(id: 'empty', name: '空歌单', tracks: []),
          ]),
        );
    container
        .read(playbackStateProvider.notifier)
        .setQueue(
          QueueState(
            index: 0,
            phase: PlaybackPhase.paused,
            mode: PlaybackMode.sequence,
            items: _tracks(_paths(1)),
          ),
        );
    await tester.pumpAndSettle();

    await tester.tap(find.text('空歌单'));
    await tester.pumpAndSettle();

    expect(find.text('这个歌单是空的'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets(
    'opening playlist stays put when nothing is playing',
    (tester) async {
      final paths = _paths(40);
      final container = await openApp(tester);
      container
          .read(accountCatalogProvider.notifier)
          .update(
            playlists: PlaylistsState([
              Playlist(id: 'long', name: '长列表', tracks: paths),
            ]),
          );
      await tester.pumpAndSettle();

      await tester.tap(find.text('长列表'));
      await tester.pumpAndSettle();

      expect(_isVisible(tester, _trackInDetail('track_000.mp3')), isTrue);
      expect(_isVisible(tester, _trackInDetail('track_028.mp3')), isFalse);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'opening local playlist scrolls current playing track into view',
    (tester) async {
      final ids = [
        for (var i = 0; i < 40; i++) 't${i.toString().padLeft(3, '0')}',
      ];
      final tracks = [
        for (final id in ids)
          ImportedTrack(
            id: id,
            name: 'local_$id.mp3',
            fileName: '$id.mp3',
          ),
      ];
      final container = await openApp(tester);
      container
          .read(accountCatalogProvider.notifier)
          .update(
            local: LocalCatalog(
              tracks: tracks,
              playlists: [
                LocalPlaylist(
                  id: 'local-long',
                  name: '本地长列表',
                  trackIds: ids,
                ),
              ],
            ),
          );
      container
          .read(playbackStateProvider.notifier)
          .setQueue(
            QueueState(
              index: 28,
              phase: PlaybackPhase.paused,
              mode: PlaybackMode.sequence,
              items: [
                for (final track in tracks)
                  Track(
                    name: track.name,
                    relativePath: importedTrackPath(track.id)!,
                    source: RemoteSource(
                      Uri.parse('https://example.test/${track.id}'),
                    ),
                  ),
              ],
            ),
          );
      await tester.pumpAndSettle();

      await tester.tap(find.text('本地长列表'));
      await tester.pumpAndSettle();

      expect(
        _isVisible(tester, _trackInDetail('local_t028.mp3')),
        isTrue,
        reason: 'current local track should be visible after opening',
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'Windows library playlist reveals current track with shrinkWrap row height',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
      });

      final paths = _paths(40);
      final current = paths[28];
      final container = await openApp(tester);
      container
          .read(accountCatalogProvider.notifier)
          .update(
            playlists: PlaylistsState([
              Playlist(id: 'long', name: '长列表', tracks: paths),
            ]),
          );
      container
          .read(playbackStateProvider.notifier)
          .setQueue(
            QueueState(
              index: 28,
              phase: PlaybackPhase.paused,
              mode: PlaybackMode.sequence,
              items: _tracks(paths),
            ),
          );
      await tester.pumpAndSettle();

      await tester.tap(find.text('长列表'));
      await tester.pumpAndSettle();

      final currentName = current.segments.last;
      expect(
        _isVisible(tester, _trackInDetail(currentName)),
        isTrue,
        reason:
            'Windows shrinkWrap library rows are shorter than 53px; '
            'current track must still enter the viewport',
      );
      final offset =
          tester.state<ScrollableState>(_detailList()).position.pixels;
      expect(
        offset < 28 * 53.0 - 1,
        isTrue,
        reason:
            'must not use the Android padded 53px stride on Windows '
            '(offset=$offset)',
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      debugDefaultTargetPlatformOverride = null;
    },
  );

  testWidgets(
    'Windows local playlist reveals current track with shrinkWrap row height',
    (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.windows;
      addTearDown(() {
        debugDefaultTargetPlatformOverride = null;
      });

      final ids = [
        for (var i = 0; i < 40; i++) 't${i.toString().padLeft(3, '0')}',
      ];
      final tracks = [
        for (final id in ids)
          ImportedTrack(
            id: id,
            name: 'local_$id.mp3',
            fileName: '$id.mp3',
          ),
      ];
      final container = await openApp(tester);
      container
          .read(accountCatalogProvider.notifier)
          .update(
            local: LocalCatalog(
              tracks: tracks,
              playlists: [
                LocalPlaylist(
                  id: 'local-long',
                  name: '本地长列表',
                  trackIds: ids,
                ),
              ],
            ),
          );
      container
          .read(playbackStateProvider.notifier)
          .setQueue(
            QueueState(
              index: 28,
              phase: PlaybackPhase.paused,
              mode: PlaybackMode.sequence,
              items: [
                for (final track in tracks)
                  Track(
                    name: track.name,
                    relativePath: importedTrackPath(track.id)!,
                    source: RemoteSource(
                      Uri.parse('https://example.test/${track.id}'),
                    ),
                  ),
              ],
            ),
          );
      await tester.pumpAndSettle();

      await tester.tap(find.text('本地长列表'));
      await tester.pumpAndSettle();

      expect(
        _isVisible(tester, _trackInDetail('local_t028.mp3')),
        isTrue,
        reason:
            'Windows local rows differ from library rows; '
            'current track must still enter the viewport',
      );

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      debugDefaultTargetPlatformOverride = null;
    },
  );
}
