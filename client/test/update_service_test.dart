import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/update/update_service.dart';

class _Adapter implements HttpClientAdapter {
  _Adapter(this.data, {this.status = 200});
  final Map<String, dynamic> data;
  final int status;
  int calls = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    calls++;
    expect(
      options.uri.toString(),
      'https://api.github.com/repos/MorrisWare01/music-library/releases/latest',
    );
    return ResponseBody.fromString(
      jsonEncode(data),
      status,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Map<String, dynamic> _release(String tag) => {
  'tag_name': tag,
  'draft': false,
  'prerelease': false,
  'body': '修复播放问题',
  'html_url': 'https://github.com/MorrisWare01/music-library/releases/tag/$tag',
};

void main() {
  UpdateService service(
    Map<String, dynamic> data, {
    String current = '0.1.0',
    int status = 200,
  }) {
    final dio = Dio()..httpClientAdapter = _Adapter(data, status: status);
    final result = UpdateService(dio: dio, currentVersion: () async => current);
    addTearDown(result.close);
    return result;
  }

  test('finds a newer stable release and preserves notes', () async {
    final result = await service(_release('v0.2.0')).check();
    expect(result.currentVersion, '0.1.0');
    expect(result.release?.version.toString(), '0.2.0');
    expect(result.release?.notes, '修复播放问题');
  });

  test(
    'loads release installer metadata and rejects foreign download paths',
    () async {
      final package = <String, dynamic>{
        'name': 'app-release.apk',
        'size': 1024,
        'browser_download_url': 'https://github.com/MorrisWare01/music-library/releases/download/v0.2.0/app-release.apk',
        'digest': 'sha256:${'a' * 64}',
      };
      final result = await service({
        ..._release('v0.2.0'),
        'assets': [package],
      }).check();
      expect(result.release!.assets.single.name, 'app-release.apk');
      expect(result.release!.assets.single.sha256, 'a' * 64);
      await expectLater(
        service({
          ..._release('v0.2.0'),
          'assets': [
            {
              ...package,
              'browser_download_url':
                  'https://github.com/other/repo/releases/download/v1/app.apk',
            },
          ],
        }).check(),
        throwsA(isA<UpdateCheckException>()),
      );
    },
  );

  test('compares numeric versions rather than strings', () async {
    final result = await service(_release('v0.10.0'), current: '0.9.0').check();
    expect(result.release, isNotNull);
  });

  test('same or older versions do not offer an update', () async {
    for (final tag in ['v0.1.0', 'v0.0.9', 'v0.1.0+100']) {
      expect((await service(_release(tag)).check()).release, isNull);
    }
  });

  test('stable release supersedes an installed prerelease', () async {
    expect(
      (await service(
        _release('v0.1.0'),
        current: '0.1.0-beta.1',
      ).check()).release,
      isNotNull,
    );
  });

  test(
    'rejects drafts, prereleases, invalid versions and unsafe URLs',
    () async {
      for (final data in [
        {..._release('v0.2.0'), 'draft': true},
        {..._release('v0.2.0'), 'prerelease': true},
        _release('v0.2.0-beta.1'),
        _release('invalid'),
        {..._release('v0.2.0'), 'html_url': 'http://github.com/download'},
        {..._release('v0.2.0'), 'html_url': 'https://evil.example/download'},
        {
          ..._release('v0.2.0'),
          'html_url': 'https://github.com/other/repo/releases/tag/v1',
        },
        <String, dynamic>{},
      ]) {
        await expectLater(
          service(data).check(),
          throwsA(isA<UpdateCheckException>()),
        );
      }
    },
  );

  test(
    'missing releases and rate limiting produce actionable errors',
    () async {
      for (final status in [404, 403, 429, 500]) {
        await expectLater(
          service({}, status: status).check(),
          throwsA(isA<UpdateCheckException>()),
        );
      }
    },
  );
}
