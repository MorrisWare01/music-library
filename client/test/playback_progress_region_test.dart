import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_client/app.dart';
import 'package:music_client/domain/library_path.dart';
import 'package:music_client/domain/queue.dart';
import 'package:music_client/domain/track.dart';
import 'package:music_client/engine/playback_engine.dart';
import 'package:music_client/session/now_playing.dart';
import 'package:music_client/session/playback_session.dart';
import 'package:music_client/session/playback_state.dart';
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
    void Function(SessionCommand) onCommand,
  ) async => SessionPermission.unavailable;
  @override
  Future<void> sync(PlaybackSnapshot snapshot) async {}
  @override
  Future<void> dispose() async {}
}

void main() {
  const track = Track(
    name: 'Song',
    relativePath: LibraryPath('song.mp3'),
    source: LocalSource('/song.mp3'),
  );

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

  for (final mobile in [false, true]) {
    testWidgets(
      '${mobile ? 'mobile' : 'desktop'} progress updates preserve navigation and page widgets',
      (tester) async {
        tester.view.physicalSize = Size(mobile ? 390 : 1100, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          MusicApp(engine: _Engine(), session: _Session()),
        );
        await tester.pumpAndSettle();
        final container = ProviderScope.containerOf(
          tester.element(find.byType(MusicHome)),
        );
        final controller = container.read(playbackStateProvider.notifier);
        controller.setQueue(
          const QueueState(
            items: [track],
            index: 0,
            phase: PlaybackPhase.paused,
            mode: PlaybackMode.sequence,
          ),
        );
        await tester.pumpAndSettle();
        final navFinder = mobile
            ? find.byType(NavigationBar)
            : find.byType(NavigationRail);
        final nav = tester.widget(navFinder);
        final pageInput = tester.widget<TextField>(
          find.byType(TextField).first,
        );

        for (var seconds = 1; seconds <= 4; seconds++) {
          controller.applySnapshot(
            PlaybackSnapshot(
              phase: PlaybackPhase.paused,
              track: track,
              position: Duration(seconds: seconds),
              duration: const Duration(minutes: 3),
            ),
          );
          await tester.pump();
          expect(tester.widget(navFinder), same(nav));
          expect(
            tester.widget<TextField>(find.byType(TextField).first),
            same(pageInput),
          );
          if (mobile) {
            expect(
              tester
                  .widget<MobileMiniPlayer>(find.byType(MobileMiniPlayer))
                  .data
                  .position,
              Duration(seconds: seconds),
            );
          } else {
            expect(
              tester
                  .widget<PlaybackControlBar>(find.byType(PlaybackControlBar))
                  .position,
              Duration(seconds: seconds),
            );
          }
        }
        if (mobile) {
          tester
              .widget<MobileMiniPlayer>(find.byType(MobileMiniPlayer))
              .onOpen();
          await tester.pumpAndSettle();
          final navWithPlayerOpen = tester.widget(navFinder);
          controller.applySnapshot(
            const PlaybackSnapshot(
              phase: PlaybackPhase.paused,
              track: track,
              position: Duration(seconds: 30),
              duration: Duration(minutes: 4),
            ),
          );
          await tester.pump();
          expect(
            tester
                .widget<MobileNowPlaying>(find.byType(MobileNowPlaying))
                .data
                .position,
            const Duration(seconds: 30),
          );
          expect(
            tester
                .widget<MobileNowPlaying>(find.byType(MobileNowPlaying))
                .data
                .duration,
            const Duration(minutes: 4),
          );
          expect(tester.widget(navFinder), same(navWithPlayerOpen));
        }

        // Queue changes still propagate beyond the isolated progress surface.
        controller.dispatch(const SetPlaybackMode(PlaybackMode.repeatOne));
        await tester.pump();
        if (mobile) {
          expect(
            tester
                .widget<MobileMiniPlayer>(find.byType(MobileMiniPlayer))
                .data
                .mode,
            PlaybackMode.repeatOne,
          );
        } else {
          expect(
            tester
                .widget<PlaybackControlBar>(find.byType(PlaybackControlBar))
                .mode,
            PlaybackMode.repeatOne,
          );
        }
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
      },
    );
  }
}
