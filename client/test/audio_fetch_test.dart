import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/api/audio_fetch.dart';

void main() {
  late Directory root;
  late HttpServer server;
  late Uri uri;
  late String destination;
  late Future<void> Function(HttpRequest) respond;
  late int requests;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('audio-fetch-test-');
    destination = '${root.path}/song.flac';
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    uri = Uri.parse('http://127.0.0.1:${server.port}/song.flac');
    requests = 0;
    respond = (request) async {
      request.response.contentLength = 4;
      request.response.add([1, 2, 3, 4]);
      await request.response.close();
    };
    server.listen((request) async {
      requests++;
      try {
        await respond(request);
      } catch (_) {}
    });
  });

  tearDown(() async {
    await server.close(force: true);
    await root.delete(recursive: true);
  });

  test('publishes a complete file and reuses it without a request', () async {
    expect(
      await fetchAudioToFile(uri: uri, destinationPath: destination),
      isTrue,
    );
    expect(await File(destination).readAsBytes(), [1, 2, 3, 4]);
    expect(
      await fetchAudioToFile(uri: uri, destinationPath: destination),
      isTrue,
    );
    expect(requests, 1);
  });

  test(
    'cancellation aborts an idle body and validated partial resumes',
    () async {
      final sent = Completer<void>();
      final release = Completer<void>();
      String? range;
      String? ifRange;
      respond = (request) async {
        request.response.headers.set(HttpHeaders.etagHeader, '"v1"');
        if (requests == 1) {
          request.response.contentLength = 4;
          request.response.bufferOutput = false;
          request.response.add([1, 2]);
          await request.response.flush();
          sent.complete();
          await release.future;
        } else {
          range = request.headers.value(HttpHeaders.rangeHeader);
          ifRange = request.headers.value(HttpHeaders.ifRangeHeader);
          request.response.statusCode = 206;
          request.response.headers.set(
            HttpHeaders.contentRangeHeader,
            'bytes 2-3/4',
          );
          request.response.contentLength = 2;
          request.response.add([3, 4]);
          await request.response.close();
        }
      };
      final handle = AudioFetchHandle();
      final first = fetchAudioToFile(
        uri: uri,
        destinationPath: destination,
        handle: handle,
      );
      await sent.future;
      // Wait for the actual file write, not merely the server's flush.
      await _waitUntil(
        () async =>
            await File('$destination.part').exists() &&
            await File('$destination.part').length() == 2,
      );
      handle.cancelRequested = true;
      expect(await first.timeout(const Duration(seconds: 2)), isFalse);
      expect(await File(destination).exists(), isFalse);
      release.complete();
      expect(
        await fetchAudioToFile(uri: uri, destinationPath: destination),
        isTrue,
      );
      expect(range, 'bytes=2-');
      expect(ifRange, '"v1"');
      expect(await File(destination).readAsBytes(), [1, 2, 3, 4]);
    },
  );

  test('retries transient HTTP errors with a bounded attempt count', () async {
    respond = (request) async {
      if (requests < 3) {
        request.response.statusCode = 503;
      } else {
        request.response.contentLength = 4;
        request.response.add([1, 2, 3, 4]);
      }
      await request.response.close();
    };
    expect(
      await fetchAudioToFile(
        uri: uri,
        destinationPath: destination,
        retryDelay: Duration.zero,
      ),
      isTrue,
    );
    expect(requests, 3);
  });

  test(
    'does not retry permanent errors or publish an incomplete body',
    () async {
      respond = (request) async {
        request.response.statusCode = 404;
        await request.response.close();
      };
      expect(
        await fetchAudioToFile(
          uri: uri,
          destinationPath: destination,
          retryDelay: Duration.zero,
        ),
        isFalse,
      );
      expect(requests, 1);
      expect(await File(destination).exists(), isFalse);
    },
  );

  Future<void> seedPartial({String? source}) async {
    await File('$destination.part').writeAsBytes([1, 2]);
    await File('$destination.part.json').writeAsString(
      jsonEncode({
        'uri': source ?? uri.toString(),
        'validator': '"v1"',
        'total': 4,
      }),
    );
  }

  test(
    'a server ignoring Range replaces rather than appends the partial',
    () async {
      await seedPartial();
      String? range;
      respond = (request) async {
        range = request.headers.value(HttpHeaders.rangeHeader);
        request.response.headers.set(HttpHeaders.etagHeader, '"v2"');
        request.response.contentLength = 3;
        request.response.add([7, 8, 9]);
        await request.response.close();
      };
      expect(
        await fetchAudioToFile(uri: uri, destinationPath: destination),
        isTrue,
      );
      expect(range, 'bytes=2-');
      expect(await File(destination).readAsBytes(), [7, 8, 9]);
      expect(await File('$destination.part.json').exists(), isFalse);
    },
  );

  test('invalid Content-Range is discarded and retried from zero', () async {
    await seedPartial();
    final ranges = <String?>[];
    respond = (request) async {
      ranges.add(request.headers.value(HttpHeaders.rangeHeader));
      if (requests == 1) {
        request.response.statusCode = 206;
        request.response.headers.set(
          HttpHeaders.contentRangeHeader,
          'bytes 1-3/4',
        );
        request.response.add([2, 3, 4]);
      } else {
        request.response.contentLength = 4;
        request.response.add([1, 2, 3, 4]);
      }
      await request.response.close();
    };
    expect(
      await fetchAudioToFile(
        uri: uri,
        destinationPath: destination,
        retryDelay: Duration.zero,
      ),
      isTrue,
    );
    expect(ranges, ['bytes=2-', null]);
    expect(await File(destination).readAsBytes(), [1, 2, 3, 4]);
  });

  test('partial from a different origin is never resumed', () async {
    await seedPartial(source: 'http://another-server/song.flac');
    String? range;
    respond = (request) async {
      range = request.headers.value(HttpHeaders.rangeHeader);
      request.response.add([7, 8]);
      await request.response.close();
    };
    expect(
      await fetchAudioToFile(uri: uri, destinationPath: destination),
      isTrue,
    );
    expect(range, isNull);
    expect(await File(destination).readAsBytes(), [7, 8]);
  });

  test('retry count is bounded for persistent errors', () async {
    respond = (request) async {
      request.response.statusCode = 503;
      await request.response.close();
    };
    expect(
      await fetchAudioToFile(
        uri: uri,
        destinationPath: destination,
        retryDelay: Duration.zero,
      ),
      isFalse,
    );
    expect(requests, 3);
    expect(await File(destination).exists(), isFalse);
  });

  test('truncated responses never publish a complete file', () async {
    respond = (request) async {
      final socket = await request.response.detachSocket(writeHeaders: false);
      socket.add(
        ascii.encode(
          'HTTP/1.1 200 OK\r\nContent-Length: 4\r\nConnection: close\r\n\r\n',
        ),
      );
      socket.add([1, 2]);
      await socket.flush();
      socket.destroy();
    };
    expect(
      await fetchAudioToFile(
        uri: uri,
        destinationPath: destination,
        retryDelay: Duration.zero,
      ),
      isFalse,
    );
    expect(requests, 3);
    expect(await File(destination).exists(), isFalse);
  });

  test('416 discards an obsolete partial and retries the full file', () async {
    await seedPartial();
    respond = (request) async {
      if (requests == 1) {
        request.response.statusCode = 416;
      } else {
        expect(request.headers.value(HttpHeaders.rangeHeader), isNull);
        request.response.add([7, 8, 9]);
      }
      await request.response.close();
    };
    expect(
      await fetchAudioToFile(
        uri: uri,
        destinationPath: destination,
        retryDelay: Duration.zero,
      ),
      isTrue,
    );
    expect(requests, 2);
    expect(await File(destination).readAsBytes(), [7, 8, 9]);
  });

  test('capacity refusal happens before writes and does not retry', () async {
    int? announced;
    expect(
      await fetchAudioToFile(
        uri: uri,
        destinationPath: destination,
        admit: (total) async {
          announced = total;
          return false;
        },
        retryDelay: Duration.zero,
      ),
      isFalse,
    );
    expect(announced, 4);
    expect(requests, 1);
    expect(await File(destination).exists(), isFalse);
    expect(await File('$destination.part').exists(), isFalse);
  });

  test('capacity admission sees the full size of a resumed response', () async {
    await seedPartial();
    int? admitted;
    respond = (request) async {
      request.response.statusCode = 206;
      request.response.contentLength = 2;
      request.response.headers.set(
        HttpHeaders.contentRangeHeader,
        'bytes 2-3/4',
      );
      request.response.add([3, 4]);
      await request.response.close();
    };
    expect(
      await fetchAudioToFile(
        uri: uri,
        destinationPath: destination,
        admit: (total) async {
          admitted = total;
          return true;
        },
      ),
      isTrue,
    );
    expect(admitted, 4);
    expect(await File(destination).readAsBytes(), [1, 2, 3, 4]);
  });

  test(
    'decoded response cannot write more bytes than its reservation',
    () async {
      final compressed = gzip.encode(List.filled(200, 1));
      respond = (request) async {
        request.response.headers.set(HttpHeaders.contentEncodingHeader, 'gzip');
        request.response.contentLength = compressed.length;
        request.response.add(compressed);
        await request.response.close();
      };
      expect(
        await fetchAudioToFile(
          uri: uri,
          destinationPath: destination,
          admit: (_) async => true,
        ),
        isFalse,
      );
      expect(requests, 1);
      expect(await File(destination).exists(), isFalse);
      expect(
        await File('$destination.part').length(),
        lessThanOrEqualTo(compressed.length),
      );
    },
  );

  test(
    'request diagnostics report timings and bytes without network identifiers',
    () async {
      final events = <String>[];
      final measurements = <Map<String, Object?>>[];
      expect(
        await fetchAudioToFile(
          uri: uri,
          destinationPath: destination,
          onDiagnostic: (event, values) {
            events.add(event);
            measurements.add(values);
          },
        ),
        isTrue,
      );
      expect(events, ['fetch_attempt', 'fetch_headers', 'fetch_end']);
      expect(measurements[1]['status'], 200);
      expect(measurements[2]['bytes'], 4);
      expect(measurements[2]['elapsed_ms'], isA<int>());
      expect(measurements[2]['bytes_per_second'], isA<int>());
      for (final values in measurements) {
        expect(
          values.values.every((value) => value is num || value is bool),
          isTrue,
        );
      }
    },
  );

  test('already cancelled handles never start a request', () async {
    final handle = AudioFetchHandle()..cancelRequested = true;
    expect(
      await fetchAudioToFile(
        uri: uri,
        destinationPath: destination,
        handle: handle,
      ),
      isFalse,
    );
    expect(requests, 0);
  });

  test('idle response times out and retries instead of hanging', () async {
    respond = (request) async {
      if (requests == 1) {
        request.response.contentLength = 4;
        request.response.bufferOutput = false;
        await request.response.flush();
      } else {
        request.response.contentLength = 4;
        request.response.add([1, 2, 3, 4]);
        await request.response.close();
      }
    };
    expect(
      await fetchAudioToFile(
        uri: uri,
        destinationPath: destination,
        requestTimeout: const Duration(milliseconds: 100),
        retryDelay: Duration.zero,
      ).timeout(const Duration(seconds: 3)),
      isTrue,
    );
    expect(requests, 2);
  });
}

Future<void> _waitUntil(Future<bool> Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 3));
  while (!await condition()) {
    if (DateTime.now().isAfter(deadline)) fail('condition did not become true');
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}
