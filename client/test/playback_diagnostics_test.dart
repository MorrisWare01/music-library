import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/diagnostics/playback_diagnostics.dart';
import 'package:music_client/domain/library_path.dart';
import 'package:music_client/domain/queue.dart';
import 'package:music_client/domain/track.dart';
import 'package:music_client/engine/playback_engine.dart';

void main() {
  late Directory root;
  late PlaybackDiagnostics diagnostics;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('playback-diagnostics-test-');
    diagnostics = PlaybackDiagnostics(
      directory: root.path,
      maxRecords: 20,
      maxBytes: 2048,
      flushDelay: const Duration(hours: 1),
    );
    await diagnostics.initialize();
  });
  tearDown(() async {
    await diagnostics.close();
    await root.delete(recursive: true);
  });

  Future<List<dynamic>> events() async =>
      (jsonDecode(await diagnostics.export())['current']['events'] as List);

  test(
    'whitelist excludes raw errors, tokens, arbitrary strings and paths',
    () async {
      diagnostics.record('player_error', {
        'message': 'https://secret:password@server/song?token=SECRET',
        'token': 'SECRET',
        'path': 'C:/private/song.flac',
        'source': 'SECRET',
        'phase': 'SECRET',
        'bytes': 5,
        'bytes_per_second': double.nan,
      });
      diagnostics.record('SECRET', {'status': 200});
      final text = await diagnostics.export();
      expect(text, isNot(contains('SECRET')));
      expect(text, isNot(contains('private')));
      expect((await events()).single['bytes'], 5);
      expect((await events()).single.containsKey('bytes_per_second'), isFalse);
    },
  );

  test(
    'ring bounds bytes and number of records on disk and in memory',
    () async {
      for (var n = 0; n < 100; n++) {
        diagnostics.record('fetch_end', {'bytes': n, 'elapsed_ms': 100});
      }
      await diagnostics.flush();
      expect((await events()).length, lessThanOrEqualTo(20));
      expect((await events()).last['bytes'], 99);
      expect(
        await File('${root.path}/playback.json').length(),
        lessThanOrEqualTo(2048),
      );
    },
  );

  test(
    'position ticks are throttled, buffering transitions are retained',
    () async {
      final track = Track(
        name: 'PRIVATE',
        relativePath: const LibraryPath('PRIVATE'),
        source: RemoteSource(Uri.parse('https://PRIVATE/song')),
      );
      PlaybackSnapshot sample(bool buffering, int pos) => PlaybackSnapshot(
        phase: PlaybackPhase.playing,
        track: track,
        buffering: buffering,
        position: Duration(seconds: pos),
        bufferedUntil: Duration(seconds: pos + 5),
      );
      for (var n = 0; n < 100; n++) {
        diagnostics.sample(sample(false, n));
      }
      diagnostics.sample(sample(true, 100));
      diagnostics.sample(sample(true, 100));
      diagnostics.sample(sample(false, 101));
      final list = await events();
      expect(list.where((e) => e['event'] == 'playback').length, 3);
      expect(list.where((e) => e['event'] == 'buffer_start').length, 1);
      expect(list.where((e) => e['event'] == 'buffer_end').length, 1);
      expect(await diagnostics.export(), isNot(contains('PRIVATE')));
    },
  );

  test(
    'restart retains one previous run and current records separately',
    () async {
      diagnostics.record('player_error');
      await diagnostics.close();
      diagnostics = PlaybackDiagnostics(directory: root.path, maxBytes: 2048);
      await diagnostics.initialize();
      diagnostics.record('playback', {'source': 'local'});
      final exported = jsonDecode(await diagnostics.export());
      expect(exported['previous']['events'].single['event'], 'player_error');
      expect(exported['current']['events'].single['source'], 'local');
      expect(
        await File('${root.path}/previous.json').length(),
        lessThanOrEqualTo(2048),
      );
    },
  );

  test(
    'previous run is sanitized and malformed JSON does not break export',
    () async {
      final previous = File('${root.path}/previous.json');
      await previous.writeAsString(
        jsonEncode({
          'events': [
            {
              'at': DateTime.now().toUtc().toIso8601String(),
              'event': 'player_error',
              'message': 'SECRET',
              'source': 'SECRET',
              'token': 'SECRET',
              'bytes': 10,
            },
          ],
        }),
      );
      final text = await diagnostics.export();
      expect(text, isNot(contains('SECRET')));
      expect(jsonDecode(text)['previous']['events'].single['bytes'], 10);
      await previous.writeAsString('not JSON');
      expect(
        jsonDecode(await diagnostics.export()).containsKey('previous'),
        isFalse,
      );
    },
  );

  test('concurrent flushes persist the latest bounded snapshot', () async {
    diagnostics.record('fetch_end', {'bytes': 1});
    final first = diagnostics.flush();
    diagnostics.record('fetch_end', {'bytes': 2});
    final second = diagnostics.flush();
    await Future.wait([first, second]);
    final data = jsonDecode(
      await File('${root.path}/playback.json').readAsString(),
    );
    expect(data['events'].last['bytes'], 2);
  });

  test('unwritable storage cannot break export or playback', () async {
    await diagnostics.close();
    final file = File('${root.path}/not-a-directory');
    await file.writeAsString('locked');
    diagnostics = PlaybackDiagnostics(directory: file.path);
    await diagnostics.initialize();
    diagnostics.record('player_error');
    await diagnostics.flush();
    expect((await events()).single['event'], 'player_error');
  });

  test('close persists pending data and ignores late callbacks', () async {
    diagnostics.record('player_error');
    await diagnostics.close();
    diagnostics.record('audio_device_changed');
    expect((await events()).length, 1);
    expect(await File('${root.path}/playback.json').exists(), isTrue);
  });
}
