import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:media_kit/media_kit.dart' as mk;
import 'package:music_client/domain/library_path.dart';
import 'package:music_client/domain/queue.dart';
import 'package:music_client/domain/track.dart';
import 'package:music_client/engine/media_kit_engine.dart';
import 'package:music_client/engine/audio_focus.dart';
import 'package:music_client/engine/playback_engine.dart';
import 'package:music_client/session/system_playback_session.dart';

class _Streams implements mk.PlayerStream {
  final playingEvents = StreamController<bool>.broadcast();
  final bufferingEvents = StreamController<bool>.broadcast();
  final bufferEvents = StreamController<Duration>.broadcast();
  final errorEvents = StreamController<String>.broadcast();
  final audioDeviceEvents = StreamController<mk.AudioDevice>.broadcast();
  final positionEvents = StreamController<Duration>.broadcast();
  final durationEvents = StreamController<Duration>.broadcast();
  final completedEvents = StreamController<bool>.broadcast();

  @override
  Stream<bool> get playing => playingEvents.stream;
  @override
  Stream<bool> get buffering => bufferingEvents.stream;
  @override
  Stream<Duration> get buffer => bufferEvents.stream;
  @override
  Stream<String> get error => errorEvents.stream;
  @override
  Stream<mk.AudioDevice> get audioDevice => audioDeviceEvents.stream;
  @override
  Stream<Duration> get position => positionEvents.stream;
  @override
  Stream<Duration> get duration => durationEvents.stream;
  @override
  Stream<bool> get completed => completedEvents.stream;

  Future<void> close() async {
    await playingEvents.close();
    await bufferingEvents.close();
    await bufferEvents.close();
    await errorEvents.close();
    await audioDeviceEvents.close();
    await positionEvents.close();
    await durationEvents.close();
    await completedEvents.close();
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Player implements mk.Player {
  @override
  final _Streams stream = _Streams();
  Completer<void>? opening;
  double volume = 70;
  int plays = 0;
  int pauses = 0;
  final List<String> openedUris = [];

  @override
  Future<void> play() async {
    plays++;
    stream.playingEvents.add(true);
  }

  @override
  Future<void> pause() async {
    pauses++;
    stream.playingEvents.add(false);
  }

  @override
  Future<void> setVolume(double value) async {
    volume = value;
  }

  bool reportPlayingOnOpen = true;

  @override
  Future<void> open(mk.Playable playable, {bool play = true}) async {
    if (playable is mk.Playlist) openedUris.add(playable.medias.first.uri);
    // Simulate the stop/reset events emitted while mpv replaces its playlist.
    stream.playingEvents.add(false);
    stream.bufferingEvents.add(false);
    stream.positionEvents.add(Duration.zero);
    stream.durationEvents.add(Duration.zero);
    final pending = opening;
    if (pending != null) await pending.future;
    if (reportPlayingOnOpen) stream.playingEvents.add(play);
  }

  @override
  Future<void> stop() async => stream.playingEvents.add(false);
  @override
  Future<void> dispose() => stream.close();
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Focus extends AudioFocus {
  bool granted = true;
  int requests = 0;
  int abandons = 0;
  @override
  void start() {}
  @override
  Future<bool> request() async {
    requests++;
    return granted;
  }

  @override
  Future<void> abandon() async {
    abandons++;
  }

  void send(String event) => onEvent?.call(event);
}

Future<void> _flush() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final tracks = [
    for (final name in ['first.mp3', 'second.mp3'])
      Track(
        name: name,
        relativePath: LibraryPath(name),
        source: RemoteSource(Uri.parse('https://example.com/$name')),
      ),
  ];
  const channel = MethodChannel('test.music/engine-session');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late _Player player;
  late MediaKitEngine engine;
  late _Focus focus;
  late SystemPlaybackSession session;
  late List<PlaybackSnapshot> snapshots;
  late List<MethodCall> calls;
  late StreamSubscription<PlaybackSnapshot> subscription;
  late Future<void> syncs;

  setUp(() async {
    messenger.setMockMethodCallHandler(
      const MethodChannel('app.music/audio-focus'),
      (call) async => call.method == 'request' ? true : null,
    );
    player = _Player();
    focus = _Focus();
    engine = MediaKitEngine(player: player, audioFocus: focus);
    session = SystemPlaybackSession(channel: channel);
    snapshots = [];
    calls = [];
    syncs = Future<void>.value();
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return call.method == 'requestPermission' ? true : null;
    });
    await session.start((_) {});
    subscription = engine.snapshots.listen((snapshot) {
      snapshots.add(snapshot);
      syncs = syncs.then((_) => session.sync(snapshot));
    });
    await engine.setQueue(tracks, 0);
    await _flush();
    await syncs;
    snapshots.clear();
    calls.clear();
  });

  tearDown(() async {
    await subscription.cancel();
    await session.dispose();
    await engine.dispose();
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockMethodCallHandler(
      const MethodChannel('app.music/audio-focus'),
      null,
    );
  });

  test(
    'reports native buffer end and clears it when a new track opens',
    () async {
      player.stream.bufferEvents.add(const Duration(seconds: 45));
      await _flush();
      expect(snapshots.last.bufferedUntil, const Duration(seconds: 45));
      await engine.skipBy(1);
      await _flush();
      expect(snapshots.last.bufferedUntil, isNull);
    },
  );

  test('diagnostic callbacks redact native error and device details', () async {
    final events = <String>[];
    final values = <Map<String, Object?>>[];
    final native = _Player();
    final observed = MediaKitEngine(
      player: native,
      audioFocus: _Focus(),
      onDiagnostic: (event, value) {
        events.add(event);
        values.add(value);
      },
    );
    native.stream.errorEvents.add('https://user:SECRET@private/file');
    native.stream.audioDeviceEvents.add(
      const mk.AudioDevice('PRIVATE', 'PRIVATE'),
    );
    await _flush();
    expect(events, ['player_error', 'audio_device_changed']);
    expect(values, [isEmpty, isEmpty]);
    await observed.dispose();
    expect(native.stream.bufferEvents.hasListener, isFalse);
    expect(native.stream.errorEvents.hasListener, isFalse);
  });

  test('exposes buffering even while native playing remains true', () async {
    await engine.play();
    await _flush();
    player.stream.bufferingEvents.add(true);
    await _flush();
    expect(snapshots.last.phase, PlaybackPhase.playing);
    expect(snapshots.last.buffering, isTrue);
    player.stream.bufferingEvents.add(false);
    await _flush();
    expect(snapshots.last.buffering, isFalse);
    expect(player.pauses, 0);
  });

  test(
    'cached next track is used on auto advance without reopening current',
    () async {
      await engine.play();
      final opens = player.openedUris.length;
      await engine.cacheTrack('second.mp3', 'C:/cache/second.mp3');
      expect(player.openedUris.length, opens);
      player.stream.positionEvents.add(const Duration(seconds: 1));
      await _flush();
      player.stream.completedEvents.add(true);
      await _flush();
      expect(
        player.openedUris.last,
        mk.Media(Uri.file('C:/cache/second.mp3').toString()).uri,
      );
      expect(snapshots.last.track?.source, isA<LocalSource>());
    },
  );

  test(
    'cache completion racing with skip cannot reopen the active song',
    () async {
      await engine.play();
      final skipping = engine.skipBy(1);
      final caching = engine.cacheTrack('second.mp3', 'C:/cache/second.mp3');
      await Future.wait([skipping, caching]);
      await _flush();
      expect(player.openedUris.length, 2);
      expect(player.openedUris.last, 'https://example.com/second.mp3');
      expect(snapshots.last.track?.relativePath.value, 'second.mp3');
    },
  );

  test('focus denial prevents play and skip autoplay', () async {
    focus.granted = false;
    await engine.play();
    expect(player.plays, 0);
    await engine.skipBy(1);
    await _flush();
    expect(snapshots.last.phase, PlaybackPhase.paused);
  });

  test(
    'transient interruption resumes only previously playing audio',
    () async {
      focus.send('transientLoss');
      focus.send('gain');
      await _flush();
      expect(player.plays, 0);
      await engine.play();
      focus.send('transientLoss');
      focus.send('transientLoss');
      focus.send('gain');
      await _flush();
      expect(player.plays, 2);
    },
  );

  test('manual pause cancels pending automatic resume', () async {
    await engine.play();
    focus.send('transientLoss');
    await engine.pause();
    focus.send('gain');
    await _flush();
    expect(player.plays, 1);
  });

  for (final event in ['loss', 'noisy']) {
    test('$event pauses without automatic resume or auto advance', () async {
      await engine.play();
      focus.send(event);
      await _flush();
      player.stream.positionEvents.add(const Duration(seconds: 10));
      player.stream.completedEvents.add(true);
      focus.send('gain');
      await _flush();
      expect(player.plays, 1);
      expect(snapshots.last.track?.name, 'first.mp3');
      expect(player.pauses, 1);
      await engine.play();
      expect(player.plays, 2);
    });
  }

  test(
    'duck restores latest user volume without persisting attenuation',
    () async {
      await engine.play();
      focus.send('duck');
      await _flush();
      expect(player.volume, 14);
      await engine.setVolume(50);
      expect(engine.volume, 50);
      expect(player.volume, 10);
      focus.send('gain');
      await _flush();
      expect(player.volume, 50);
    },
  );

  for (final delta in [1, -1]) {
    test('skip $delta retains the session throughout opening', () async {
      if (delta < 0) {
        await engine.skipBy(1);
        await _flush();
        await syncs;
        snapshots.clear();
        calls.clear();
      }
      final pending = player.opening = Completer<void>();
      final skip = engine.skipBy(delta);
      await _flush();
      await syncs;
      expect(snapshots, isNotEmpty);
      expect(snapshots.every((s) => s.phase == PlaybackPhase.loading), isTrue);
      expect(
        snapshots.last.track?.name,
        delta > 0 ? 'second.mp3' : 'first.mp3',
      );
      expect(calls.any((c) => c.method == 'clear'), isFalse);
      final published =
          calls.where((c) => c.method == 'publish').last.arguments as Map;
      expect(published['loading'], isTrue);
      expect(published['keepAlive'], isTrue);

      pending.complete();
      await skip;
      await _flush();
      await syncs;
      expect(snapshots.any((s) => s.phase == PlaybackPhase.idle), isFalse);
      expect(calls.any((c) => c.method == 'clear'), isFalse);
    });
  }

  test('auto advance does not clear the session', () async {
    player.stream.positionEvents.add(const Duration(seconds: 10));
    player.stream.completedEvents.add(true);
    await _flush();
    await syncs;
    expect(snapshots.last.track?.name, 'second.mp3');
    expect(snapshots.any((s) => s.phase == PlaybackPhase.loading), isTrue);
    expect(snapshots.any((s) => s.phase == PlaybackPhase.idle), isFalse);
    expect(calls.any((c) => c.method == 'clear'), isFalse);
  });

  test(
    'completion hand-off retains foreground status until playback starts',
    () async {
      await engine.play();
      player.stream.positionEvents.add(const Duration(seconds: 10));
      await _flush();
      await syncs;
      snapshots.clear();
      calls.clear();

      // mpv stops first; completed arrives in a later event-loop turn.
      player.stream.playingEvents.add(false);
      await _flush();
      await syncs;
      expect(snapshots.last.phase, PlaybackPhase.loading);

      // open() can finish before mpv reports that the new track is playing.
      player.reportPlayingOnOpen = false;
      player.stream.completedEvents.add(true);
      await _flush();
      await syncs;
      expect(snapshots.last.track?.name, 'second.mp3');
      expect(snapshots.every((s) => s.phase == PlaybackPhase.loading), isTrue);
      expect(calls.any((c) => c.method == 'clear'), isFalse);
      expect(
        calls
            .where((c) => c.method == 'publish')
            .every((c) => (c.arguments as Map)['keepAlive'] == true),
        isTrue,
      );

      player.stream.playingEvents.add(true);
      await _flush();
      expect(snapshots.last.phase, PlaybackPhase.playing);

      // At the end of a sequential queue, release foreground status normally.
      player.stream.positionEvents.add(const Duration(seconds: 10));
      player.stream.playingEvents.add(false);
      player.stream.completedEvents.add(true);
      await _flush();
      await syncs;
      expect(snapshots.last.phase, PlaybackPhase.paused);
      expect((calls.last.arguments as Map)['keepAlive'], isFalse);
    },
  );

  test('explicit pause still releases foreground status', () async {
    await engine.play();
    await _flush();
    await engine.pause();
    await _flush();
    await syncs;
    expect(snapshots.last.phase, PlaybackPhase.paused);
    expect((calls.last.arguments as Map)['keepAlive'], isFalse);
  });

  test('emptying the queue still clears the session', () async {
    await engine.setQueue([], 0);
    await _flush();
    await syncs;
    expect(snapshots.last.phase, PlaybackPhase.idle);
    expect(snapshots.last.track, isNull);
    expect(calls.last.method, 'clear');
  });

  test('failed open exits loading and clears the session', () async {
    final pending = player.opening = Completer<void>();
    final skip = engine.skipBy(1);
    final failed = expectLater(skip, throwsStateError);
    await _flush();
    expect(snapshots.last.phase, PlaybackPhase.loading);
    pending.completeError(StateError('open failed'));
    await failed;
    await _flush();
    await syncs;
    expect(snapshots.last.phase, PlaybackPhase.idle);
    expect(calls.last.method, 'clear');

    // A later successful open must recover normally.
    player.opening = null;
    await engine.skipBy(-1);
    await _flush();
    await syncs;
    expect(snapshots.last.phase, isNot(PlaybackPhase.loading));
    expect(snapshots.last.phase, isNot(PlaybackPhase.idle));
    expect(calls.last.method, 'publish');
  });
}
