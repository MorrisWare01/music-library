import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/domain/queue.dart';
import 'package:music_client/domain/track.dart';
import 'package:music_client/engine/playback_engine.dart';
import 'package:music_client/session/now_playing.dart';
import 'package:music_client/session/playback_coordinator.dart';
import 'package:music_client/session/playback_session.dart';

class _Engine implements PlaybackEngine {
  final stream = StreamController<PlaybackSnapshot>.broadcast(sync: true);
  int releases = 0;
  @override
  Stream<PlaybackSnapshot> get snapshots => stream.stream;
  @override
  Future<void> dispose() async {
    releases++;
  }

  @override
  double get volume => 70;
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
  int starts = 0;
  int releases = 0;
  final synced = <PlaybackSnapshot>[];
  void Function(SessionCommand)? command;
  Completer<SessionPermission>? startGate;
  Completer<void>? syncGate;
  bool failStart = false;
  bool failSync = false;
  bool failDispose = false;
  @override
  Future<SessionPermission> start(
    void Function(SessionCommand) onCommand,
  ) async {
    starts++;
    command = onCommand;
    if (failStart) throw StateError('start');
    return startGate == null
        ? SessionPermission.unavailable
        : startGate!.future;
  }

  @override
  Future<void> sync(PlaybackSnapshot snapshot) async {
    synced.add(snapshot);
    await syncGate?.future;
    if (failSync) throw StateError('sync');
  }

  @override
  Future<void> dispose() async {
    releases++;
    if (failDispose) throw StateError('release');
  }
}

PlaybackSnapshot snapshot(int seconds) => PlaybackSnapshot(
  phase: PlaybackPhase.playing,
  track: null,
  position: Duration(seconds: seconds),
);

void main() {
  late _Engine engine;
  late _Session session;
  late PlaybackCoordinator coordinator;
  late List<PlaybackSnapshot> seen;
  late List<SessionCommand> commands;
  late List<Object> errors;

  setUp(() {
    engine = _Engine();
    session = _Session();
    coordinator = PlaybackCoordinator(engine: engine, session: session);
    seen = [];
    commands = [];
    errors = [];
  });
  tearDown(() async {
    try {
      await coordinator.close();
    } catch (_) {}
    await engine.stream.close();
  });

  Future<SessionPermission> start() => coordinator.start(
    onSnapshot: seen.add,
    onCommand: commands.add,
    onError: (error, _) => errors.add(error),
  );
  Future<void> drain() => Future<void>.delayed(Duration.zero);

  test('start is idempotent and forwards snapshots and commands', () async {
    await start();
    await start();
    engine.stream.add(snapshot(1));
    session.command!(const SessionPlay());
    await drain();
    expect(session.starts, 1);
    expect(seen.single.position.inSeconds, 1);
    expect(session.synced.single.position.inSeconds, 1);
    expect(commands.single, isA<SessionPlay>());
  });

  test(
    'slow session sync is serialized and coalesces pending progress',
    () async {
      await start();
      session.syncGate = Completer<void>();
      engine.stream.add(snapshot(1));
      await drain();
      engine.stream.add(snapshot(2));
      engine.stream.add(snapshot(3));
      expect(seen, hasLength(3));
      expect(session.synced, hasLength(1));
      session.syncGate!.complete();
      await drain();
      expect(session.synced.map((s) => s.position.inSeconds), [1, 3]);
    },
  );

  test('sync errors are observed and later sync can recover', () async {
    await start();
    session.failSync = true;
    engine.stream.add(snapshot(1));
    await drain();
    expect(errors, hasLength(1));
    session.failSync = false;
    engine.stream.add(snapshot(2));
    await drain();
    expect(session.synced, hasLength(2));
  });

  test(
    'session start failure does not disable engine snapshot handling',
    () async {
      session.failStart = true;
      expect(await start(), SessionPermission.unavailable);
      expect(errors, hasLength(1));
      engine.stream.add(snapshot(1));
      await drain();
      expect(seen, hasLength(1));
    },
  );

  test('engine stream errors are observed', () async {
    await start();
    engine.stream.addError(StateError('stream'));
    expect(errors, hasLength(1));
  });

  test(
    'close detaches immediately and releases resources exactly once',
    () async {
      await start();
      final closing = coordinator.close();
      engine.stream.add(snapshot(1));
      session.command!(const SessionPlay());
      await closing;
      await coordinator.close();
      expect(seen, isEmpty);
      expect(commands, isEmpty);
      expect(session.releases, 1);
      expect(engine.releases, 1);
      expect(engine.stream.hasListener, isFalse);
    },
  );

  test(
    'close waits for in-flight sync before releasing native resources',
    () async {
      await start();
      session.syncGate = Completer<void>();
      engine.stream.add(snapshot(1));
      await drain();
      final closing = coordinator.close();
      await drain();
      expect(session.releases, 0);
      session.syncGate!.complete();
      await closing;
      expect(session.releases, 1);
      expect(engine.releases, 1);
    },
  );

  test(
    'close waits for late session startup without delivering commands',
    () async {
      session.startGate = Completer<SessionPermission>();
      final starting = start();
      final closing = coordinator.close();
      session.command!(const SessionPlay());
      session.startGate!.complete(SessionPermission.denied);
      await starting;
      await closing;
      expect(commands, isEmpty);
      expect(session.releases, 1);
    },
  );

  test('engine is released even when session disposal throws', () async {
    await start();
    session.failDispose = true;
    await expectLater(coordinator.close(), throwsStateError);
    expect(engine.releases, 1);
  });

  test('hot restart detaches without releasing native resources', () async {
    await start();
    await coordinator.close(preserveNativeResources: true);
    expect(engine.stream.hasListener, isFalse);
    expect(session.releases, 0);
    expect(engine.releases, 0);
    session.command!(const SessionPlay());
    expect(commands, isEmpty);
    expect(() => start(), throwsStateError);
  });
}
