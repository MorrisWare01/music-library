import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/domain/library_path.dart';
import 'package:music_client/domain/queue.dart';
import 'package:music_client/domain/track.dart';
import 'package:music_client/engine/playback_engine.dart';
import 'package:music_client/session/now_playing.dart';
import 'package:music_client/session/playback_session.dart';
import 'package:music_client/session/system_playback_session.dart';

void main() {
  final track = Track(
    name: 'tone.wav',
    relativePath: const LibraryPath('demo/tone.wav'),
    source: RemoteSource(Uri.parse('http://127.0.0.1:18473/v1/audio/demo/tone.wav')),
  );

  PlaybackSnapshot shot({
    PlaybackPhase phase = PlaybackPhase.playing,
    Track? current,
    Duration position = Duration.zero,
    Duration? duration,
  }) {
    return PlaybackSnapshot(
      phase: phase,
      track: current,
      position: position,
      duration: duration,
    );
  }

  test('now playing follows the audible track', () {
    expect(nowPlayingFrom(shot(phase: PlaybackPhase.idle, current: track)), isNull);
    expect(nowPlayingFrom(shot()), isNull);

    final playing = nowPlayingFrom(shot(current: track, duration: const Duration(seconds: 12)));
    expect(playing?.title, 'tone.wav');
    expect(playing?.id, 'demo/tone.wav');
    expect(playing?.playing, isTrue);
    expect(playing?.keepAlive, isTrue);
    expect(playing?.duration, const Duration(seconds: 12));
    expect(playbackStatusLabel(playing!), '正在播放');

    final loading = nowPlayingFrom(shot(phase: PlaybackPhase.loading, current: track));
    expect(loading?.loading, isTrue);
    expect(loading?.playing, isFalse);
    expect(loading?.keepAlive, isTrue);
    expect(playbackStatusLabel(loading!), '正在缓冲');

    final paused = nowPlayingFrom(shot(phase: PlaybackPhase.paused, current: track, position: const Duration(seconds: -1)));
    expect(paused?.playing, isFalse);
    expect(paused?.keepAlive, isFalse);
    expect(paused?.position, Duration.zero);
    expect(playbackStatusLabel(paused!), '已暂停');
  });

  test('position ticks stay local and seeks are published', () {
    final started = DateTime(2026, 12, 2, 17);
    final playing = NowPlaying(
      id: 'demo/tone.wav',
      title: 'tone.wav',
      playing: true,
      loading: false,
      position: Duration.zero,
      duration: const Duration(seconds: 12),
    );
    expect(shouldPublish(null, null, null, started), isFalse);
    expect(shouldPublish(null, null, playing, started), isTrue);
    expect(
      shouldPublish(playing, started, playing, started.add(const Duration(milliseconds: 500))),
      isFalse,
    );
    final ticked = NowPlaying(
      id: playing.id,
      title: playing.title,
      playing: true,
      loading: false,
      position: const Duration(seconds: 2),
      duration: playing.duration,
    );
    expect(shouldPublish(playing, started, ticked, started.add(const Duration(seconds: 2))), isFalse);
    final sought = NowPlaying(
      id: playing.id,
      title: playing.title,
      playing: true,
      loading: false,
      position: const Duration(seconds: 8),
      duration: playing.duration,
    );
    expect(shouldPublish(playing, started, sought, started.add(const Duration(seconds: 2))), isTrue);
    final paused = NowPlaying(
      id: playing.id,
      title: playing.title,
      playing: false,
      loading: false,
      position: const Duration(seconds: 2),
      duration: playing.duration,
    );
    expect(shouldPublish(playing, started, paused, started), isTrue);
    expect(shouldPublish(paused, started, null, started), isTrue);
  });

  test('session commands reject unknown payloads', () {
    expect(sessionCommandFrom({'kind': 'next'}), isA<SessionNext>());
    expect(sessionCommandFrom({'kind': 'previous'}), isA<SessionPrevious>());
    expect(sessionCommandFrom({'kind': 'toggle'}), isA<SessionToggle>());
    final seek = sessionCommandFrom({'kind': 'seek', 'positionMs': 1500});
    expect(seek, isA<SessionSeek>());
    expect((seek as SessionSeek).position, const Duration(milliseconds: 1500));
    expect(sessionCommandFrom({'kind': 'seek'}), isNull);
    expect(sessionCommandFrom({'kind': 'seek', 'positionMs': -1}), isNull);
    expect(sessionCommandFrom({'kind': 'stop'}), isNull);
    expect(sessionCommandFrom('next'), isNull);
  });

  test('failed publish is retried on the next position tick', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('test.music/retry');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var attempts = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'requestPermission') return true;
      if (call.method == 'publish' && ++attempts == 1) {
        throw PlatformException(code: 'playback_service');
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final session = SystemPlaybackSession(channel: channel);
    await session.start((_) {});
    await session.sync(shot(current: track));
    await session.sync(shot(current: track, position: const Duration(milliseconds: 200)));
    expect(attempts, 2);
    await session.dispose();
  });

  test('track changes publish fresh metadata even at the same position', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('test.music/track-change');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final published = <Map>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'requestPermission') return true;
      if (call.method == 'publish') published.add(call.arguments as Map);
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final session = SystemPlaybackSession(channel: channel);
    await session.start((_) {});
    await session.sync(shot(current: track));
    final next = Track(
      name: 'next.wav',
      relativePath: const LibraryPath('demo/next.wav'),
      source: RemoteSource(Uri.parse('https://example.com/next.wav')),
    );
    await session.sync(shot(current: next));
    expect(published.map((item) => item['id']), ['demo/tone.wav', 'demo/next.wav']);
    expect(published.last['title'], 'next.wav');
    expect(published.last['playing'], isTrue);
    await session.dispose();
  });

  test('system session publishes once and forwards remote commands', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    const channel = MethodChannel('app.music/session');
    final calls = <MethodCall>[];
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      if (call.method == 'requestPermission') {
        return false;
      }
      return null;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final commands = <SessionCommand>[];
    final session = SystemPlaybackSession(channel: channel);
    expect(await session.start(commands.add), SessionPermission.denied);

    await session.sync(shot(current: track, position: const Duration(seconds: 1), duration: const Duration(seconds: 12)));
    await session.sync(shot(current: track, position: const Duration(milliseconds: 1200), duration: const Duration(seconds: 12)));
    await session.sync(shot(phase: PlaybackPhase.paused, current: track, position: const Duration(seconds: 4)));

    final codec = const StandardMethodCodec();
    await messenger.handlePlatformMessage(
      channel.name,
      codec.encodeMethodCall(const MethodCall('command', {'kind': 'next'})),
      (_) {},
    );

    expect(commands, [isA<SessionNext>()]);
    expect(calls.map((call) => call.method).toList(), ['requestPermission', 'publish', 'publish']);
    final published = calls[1].arguments as Map;
    expect(published['title'], 'tone.wav');
    expect(published['status'], '正在播放');
    expect(published['keepAlive'], isTrue);
    expect(published['positionMs'], 1000);
    expect(published['durationMs'], 12000);
    final paused = calls[2].arguments as Map;
    expect(paused['status'], '已暂停');
    expect(paused['keepAlive'], isFalse);

    await session.dispose();
    expect(calls.last.method, 'clear');
  });
}
