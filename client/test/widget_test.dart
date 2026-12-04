import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_client/app.dart';
import 'package:music_client/domain/queue.dart';
import 'package:music_client/domain/track.dart';
import 'package:music_client/engine/playback_engine.dart';
import 'package:music_client/library/library_browser_controller.dart';
import 'package:music_client/session/now_playing.dart';
import 'package:music_client/session/playback_session.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Engine implements PlaybackEngine {
  bool disposed = false;
  bool subscriptionCancelled = false;

  @override
  Stream<PlaybackSnapshot> get snapshots =>
      StreamController<PlaybackSnapshot>.broadcast(
        onCancel: () => subscriptionCancelled = true,
      ).stream;
  @override
  double get volume => 70;
  @override
  Future<void> dispose() async => disposed = true;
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
  bool started = false;
  bool disposed = false;

  @override
  Future<SessionPermission> start(
    void Function(SessionCommand command) onCommand,
  ) async {
    started = true;
    return SessionPermission.unavailable;
  }

  @override
  Future<void> sync(PlaybackSnapshot snapshot) async {}
  @override
  Future<void> dispose() async => disposed = true;
}

void main() {
  testWidgets('music app starts and releases playback resources on unmount', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    // Keep this shell test independent of native plugins, disk and the server.
    const paths = MethodChannel('plugins.flutter.io/path_provider');
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      paths,
      (_) => Completer<String?>().future,
    );
    addTearDown(() {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        paths,
        null,
      );
    });
    tester.view.physicalSize = const Size(390, 780);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    final engine = _Engine();
    final session = _Session();
    await tester.pumpWidget(MusicApp(engine: engine, session: session));
    await tester.pumpAndSettle();

    expect(find.byType(MusicHome), findsOneWidget);
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(find.text('媒体库'), findsOneWidget);
    expect(session.started, isTrue);
    expect(engine.disposed, isFalse);
    expect(tester.takeException(), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    // Native-style stream cancellation may finish on a later event-loop turn.
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    await tester.pump();
    expect(engine.subscriptionCancelled, isTrue);
    expect(session.disposed, isTrue);
    expect(engine.disposed, isTrue);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'startup still times out at 60 seconds and observes late errors',
    (tester) async {
      SharedPreferences.setMockInitialValues({});
      final pendingPath = Completer<String?>();
      const paths = MethodChannel('plugins.flutter.io/path_provider');
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        paths,
        (_) => pendingPath.future,
      );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          paths,
          null,
        );
      });
      tester.view.physicalSize = const Size(390, 780);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(MusicApp(engine: _Engine(), session: _Session()));
      await tester.pumpAndSettle();
      final container = ProviderScope.containerOf(
        tester.element(find.byType(MusicHome)),
      );
      await tester.pump(const Duration(seconds: 59));
      expect(container.read(libraryBrowserProvider).error, isNull);
      await tester.pump(const Duration(seconds: 1));
      expect(container.read(libraryBrowserProvider).error, contains('初始化超时'));
      expect(container.read(libraryBrowserProvider).loading, isFalse);

      // Future.any must continue observing the abandoned initialization future.
      pendingPath.completeError(StateError('late filesystem failure'));
      await tester.pump();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      expect(tester.takeException(), isNull);
    },
  );
}
