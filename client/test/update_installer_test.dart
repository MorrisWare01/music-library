import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/update/update_asset.dart';
import 'package:music_client/update/update_installer.dart';
import 'package:music_client/update/update_service.dart';

class _Adapter implements HttpClientAdapter {
  _Adapter(this.bytes);
  final List<int> bytes;
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? stream,
    Future<void>? cancelFuture,
  ) async => ResponseBody.fromBytes(
    bytes,
    200,
    headers: {
      Headers.contentLengthHeader: ['${bytes.length}'],
    },
  );
  @override
  void close({bool force = false}) {}
}

void main() {
  late Directory directory;
  late UpdateInstaller installer;
  final bytes = List.generate(100, (i) => i);
  setUp(() async {
    directory = await Directory.systemTemp.createTemp('music-update-test');
    installer = UpdateInstaller(
      dio: Dio()..httpClientAdapter = _Adapter(bytes),
      directory: () async => directory,
    );
  });
  tearDown(() async {
    installer.close();
    await directory.delete(recursive: true);
  });

  UpdateAsset asset({int? size, String? digest}) => UpdateAsset(
    name: 'app-release.apk',
    url: Uri.parse(
      'https://github.com/a/b/releases/download/v1/app-release.apk',
    ),
    size: size ?? bytes.length,
    sha256: digest,
  );

  test('downloads and verifies bytes before committing package', () async {
    var received = 0;
    final file = await installer.download(
      asset(digest: sha256.convert(bytes).toString()),
      cancelToken: CancelToken(),
      onProgress: (count, total) => received = count,
    );
    expect(await file.readAsBytes(), bytes);
    expect(received, bytes.length);
    expect(File('${file.path}.part').existsSync(), isFalse);
  });

  test('rejects a truncated package and deletes partial file', () async {
    await expectLater(
      installer.download(
        asset(size: 101),
        cancelToken: CancelToken(),
        onProgress: (_, _) {},
      ),
      throwsA(isA<UpdateCheckException>()),
    );
    expect(
      await Directory('${directory.path}/updates').list().toList(),
      isEmpty,
    );
  });

  test('rejects an invalid digest and deletes partial file', () async {
    await expectLater(
      installer.download(
        asset(digest: '0' * 64),
        cancelToken: CancelToken(),
        onProgress: (_, _) {},
      ),
      throwsA(isA<UpdateCheckException>()),
    );
    expect(
      await Directory('${directory.path}/updates').list().toList(),
      isEmpty,
    );
  });

  test('cancellation does not leave an installable package', () async {
    final token = CancelToken()..cancel();
    await expectLater(
      installer.download(asset(), cancelToken: token, onProgress: (_, _) {}),
      throwsA(isA<DioException>()),
    );
    expect(
      await Directory('${directory.path}/updates').list().toList(),
      isEmpty,
    );
  });
}
