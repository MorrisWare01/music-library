import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/api/library_client.dart';
import 'package:music_client/domain/identity.dart';
import 'package:music_client/domain/library_path.dart';
import 'package:music_client/domain/likes.dart';
import 'package:music_client/domain/playlists.dart';

class _Adapter implements HttpClientAdapter {
  final requests = <RequestOptions>[];
  final bodies = <String>[];
  FutureOr<ResponseBody> Function(RequestOptions) respond = (_) =>
      ResponseBody.fromString('{}', 200);
  bool closed = false;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    bodies.add(
      requestStream == null
          ? ''
          : utf8.decode(await requestStream.expand((bytes) => bytes).toList()),
    );
    return respond(options);
  }

  @override
  void close({bool force = false}) => closed = true;
}

void main() {
  final base = Uri.parse('https://example.com:9443');
  const guest = CatalogAccess(deviceId: 'device-guest');
  const account = CatalogAccess(
    deviceId: 'device-account',
    account: AccountSession(token: 'secret', id: 'ada', username: 'Ada'),
  );
  const catalogJson = '{"likes":["夜 曲.mp3"],"playlists":[]}';
  const sessionJson =
      '{"token":"new-token","account":{"id":"ada","username":"Ada"}}';
  late _Adapter adapter;
  late Dio dio;
  late LibraryClient client;

  setUp(() {
    adapter = _Adapter();
    dio = Dio()..httpClientAdapter = adapter;
    client = LibraryClient(dio: dio);
  });
  tearDown(() => client.close());

  test('sets connect, send and receive timeouts', () {
    expect(dio.options.connectTimeout, const Duration(seconds: 20));
    expect(dio.options.sendTimeout, const Duration(seconds: 20));
    expect(dio.options.receiveTimeout, const Duration(seconds: 20));
  });

  test(
    'entries and search preserve encoded query values and parse JSON',
    () async {
      adapter.respond = (request) => ResponseBody.fromString(
        request.uri.path == '/v1/entries'
            ? '{"path":"夜 & 曲","entries":[]}'
            : '{"query":"夜 & + 曲","entries":[]}',
        200,
        headers: {
          Headers.contentTypeHeader: ['application/json'],
        },
      );
      final page = await client.fetchEntries(base, const LibraryPath('夜 & 曲'));
      final search = await client.fetchSearch(base, '夜 & + 曲');
      expect(page.path.value, '夜 & 曲');
      expect(search.query, '夜 & + 曲');
      expect(adapter.requests[0].uri.queryParameters['path'], '夜 & 曲');
      expect(adapter.requests[1].uri.queryParameters['q'], '夜 & + 曲');
      expect(adapter.requests.every((r) => r.uri.port == 9443), isTrue);
      expect(adapter.requests.every((r) => r.method == 'GET'), isTrue);
    },
  );

  test(
    'concurrent account and guest requests keep credentials isolated',
    () async {
      final pending = Completer<ResponseBody>();
      adapter.respond = (request) => request.headers['Authorization'] == null
          ? ResponseBody.fromString(catalogJson, 200)
          : pending.future;
      final signedIn = client.fetchCatalog(base, account);
      final guestState = await client.fetchCatalog(base, guest);
      pending.complete(ResponseBody.fromString(catalogJson, 200));
      await signedIn;
      expect(guestState.likes.paths.single.value, '夜 曲.mp3');
      final authenticated = adapter.requests.singleWhere(
        (r) => r.headers['Authorization'] != null,
      );
      final anonymous = adapter.requests.singleWhere(
        (r) => r.headers['Authorization'] == null,
      );
      expect(authenticated.headers['Authorization'], 'Bearer secret');
      expect(authenticated.headers['X-Device-Id'], 'device-account');
      expect(anonymous.headers['X-Device-Id'], 'device-guest');
      expect(dio.options.headers.containsKey('Authorization'), isFalse);
    },
  );

  test('save sends JSON and accepts an empty success body', () async {
    adapter.respond = (_) => ResponseBody.fromString('', 200);
    await client.saveCatalog(
      base,
      account,
      const LikesState([LibraryPath('夜 曲.mp3')]),
      PlaylistsState.empty,
    );
    final request = adapter.requests.single;
    expect(request.method, 'PUT');
    expect(request.uri.path, '/v1/state');
    expect(request.contentType, Headers.jsonContentType);
    expect(jsonDecode(adapter.bodies.single), {
      'likes': ['夜 曲.mp3'],
      'playlists': [],
    });
  });

  test(
    'login and registration send credentials with exact expected statuses',
    () async {
      adapter.respond = (r) => ResponseBody.fromString(
        sessionJson,
        r.uri.path == '/v1/accounts' ? 201 : 200,
      );
      expect((await client.openSession(base, 'Ada', 'p&密')).token, 'new-token');
      expect((await client.registerAccount(base, 'Ada', 'p&密')).id, 'ada');
      expect(adapter.requests.map((r) => r.uri.path), [
        '/v1/session',
        '/v1/accounts',
      ]);
      for (var i = 0; i < 2; i++) {
        expect(adapter.requests[i].method, 'POST');
        expect(adapter.requests[i].headers['Authorization'], isNull);
        expect(jsonDecode(adapter.bodies[i]), {
          'username': 'Ada',
          'password': 'p&密',
        });
      }
    },
  );

  test('logout accepts 204 without parsing a body', () async {
    adapter.respond = (_) => ResponseBody.fromString('', 204);
    await client.closeSession(base, account);
    expect(adapter.requests.single.method, 'DELETE');
    expect(adapter.requests.single.headers['Authorization'], 'Bearer secret');
  });

  for (final status in [401, 403, 404, 500, 302]) {
    test('HTTP $status is preserved even with a non-JSON body', () async {
      adapter.respond = (_) =>
          ResponseBody.fromString('<html>error</html>', status);
      await expectLater(
        client.fetchCatalog(base, account),
        throwsA(
          isA<LibraryException>().having((e) => e.status, 'status', status),
        ),
      );
      expect(adapter.requests.single.followRedirects, isFalse);
    });
  }

  test('unexpected success status is rejected', () async {
    adapter.respond = (_) => ResponseBody.fromString(sessionJson, 200);
    await expectLater(
      client.registerAccount(base, 'Ada', 'password'),
      throwsA(isA<LibraryException>().having((e) => e.status, 'status', 200)),
    );
  });

  test('invalid successful JSON remains a format error', () async {
    adapter.respond = (_) => ResponseBody.fromString('not JSON', 200);
    await expectLater(client.fetchSearch(base, 'tone'), throwsFormatException);
  });

  test('failed writes are not retried', () async {
    adapter.respond = (_) => ResponseBody.fromString('failure', 500);
    await expectLater(
      client.saveCatalog(base, guest, LikesState.empty, PlaylistsState.empty),
      throwsA(isA<LibraryException>()),
    );
    expect(adapter.requests, hasLength(1));
  });

  test(
    'network timeout remains distinct from HTTP failure and is not retried',
    () async {
      adapter.respond = (request) => throw DioException(
        requestOptions: request,
        type: DioExceptionType.receiveTimeout,
      );
      await expectLater(
        client.openSession(base, 'Ada', 'password'),
        throwsA(
          isA<DioException>().having(
            (e) => e.type,
            'type',
            DioExceptionType.receiveTimeout,
          ),
        ),
      );
      expect(adapter.requests, hasLength(1));
    },
  );

  test('close releases the adapter', () {
    client.close();
    expect(adapter.closed, isTrue);
  });
}
