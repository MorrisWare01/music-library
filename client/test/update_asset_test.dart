import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/update/update_asset.dart';

UpdateAsset asset(String name) => UpdateAsset(
  name: name,
  url: Uri.parse('https://github.com/a/b/releases/download/v1/$name'),
  size: 10,
);

void main() {
  test('selects exact Android ABI before universal APK', () {
    final assets = [
      asset('app-release.apk'),
      asset('app-arm64-v8a-release.apk'),
      asset('app-armeabi-v7a-release.apk'),
      asset('app-x86_64-release.apk'),
    ];
    expect(
      selectUpdateAsset(assets, const UpdateTarget('android', 'arm64'))?.name,
      'app-arm64-v8a-release.apk',
    );
    expect(
      selectUpdateAsset(assets, const UpdateTarget('android', 'arm'))?.name,
      'app-armeabi-v7a-release.apk',
    );
    expect(
      selectUpdateAsset(assets, const UpdateTarget('android', 'x64'))?.name,
      'app-x86_64-release.apk',
    );
  });

  test('matches desktop platform, architecture and installer extension', () {
    final assets = [
      asset('music-windows-x64.exe'),
      asset('music-windows-arm64.exe'),
      asset('music-macos-universal.dmg'),
      asset('music-linux-x64.deb'),
      asset('music-windows-x64.zip'),
    ];
    expect(
      selectUpdateAsset(assets, const UpdateTarget('windows', 'x64'))?.name,
      'music-windows-x64.exe',
    );
    expect(
      selectUpdateAsset(assets, const UpdateTarget('macos', 'arm64'))?.name,
      'music-macos-universal.dmg',
    );
    expect(
      selectUpdateAsset(assets, const UpdateTarget('linux', 'x64'))?.name,
      'music-linux-x64.deb',
    );
    expect(
      selectUpdateAsset(assets, const UpdateTarget('linux', 'arm64')),
      isNull,
    );
  });

  test(
    'selects Windows CI installer without mistaking checksum or Android assets',
    () {
      final selected = selectUpdateAsset([
        asset('app-release.apk'),
        asset('music-windows-x64-0.2.1-setup.exe'),
        asset('music-windows-x64-0.2.1-setup.exe.sha256'),
      ], const UpdateTarget('windows', 'x64'));
      expect(selected?.name, 'music-windows-x64-0.2.1-setup.exe');
    },
  );

  test('selects macOS CI DMG for the current architecture', () {
    final assets = [
      asset('music-macos-arm64-0.2.1.dmg'),
      asset('music-macos-x64-0.2.1.dmg'),
      asset('music-macos-arm64-0.2.1.dmg.sha256'),
      asset('music-windows-x64-0.2.1-setup.exe'),
    ];
    expect(
      selectUpdateAsset(assets, const UpdateTarget('macos', 'arm64'))?.name,
      'music-macos-arm64-0.2.1.dmg',
    );
    expect(
      selectUpdateAsset(assets, const UpdateTarget('macos', 'x64'))?.name,
      'music-macos-x64-0.2.1.dmg',
    );
  });

  test('does not guess ambiguous or unknown architecture packages', () {
    expect(
      selectUpdateAsset([
        asset('first.apk'),
        asset('second.apk'),
      ], const UpdateTarget('android', 'arm64')),
      isNull,
    );
    expect(
      selectUpdateAsset([
        asset('music-windows.exe'),
      ], const UpdateTarget('windows', 'x64')),
      isNull,
    );
    expect(
      selectUpdateAsset([
        asset('app-release.apk'),
      ], const UpdateTarget('android', 'unknown')),
      isNull,
    );
  });

  test('validates names, URLs, sizes and digests', () {
    final json = <String, dynamic>{
      'name': 'app.apk',
      'size': 10,
      'browser_download_url':
          'https://github.com/a/b/releases/download/v1/app.apk',
      'digest': 'sha256:${'a' * 64}',
    };
    expect(UpdateAsset.fromJson(json).sha256, 'a' * 64);
    for (final bad in [
      {...json, 'name': '../app.apk'},
      {...json, 'size': 0},
      {...json, 'browser_download_url': 'https://evil.example/app.apk'},
      {...json, 'digest': 'sha256:bad'},
    ]) {
      expect(() => UpdateAsset.fromJson(bad), throwsFormatException);
    }
  });
}
