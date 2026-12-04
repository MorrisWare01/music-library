import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_client/update/update_asset.dart';
import 'package:music_client/update/update_dialog.dart';
import 'package:music_client/update/update_installer.dart';
import 'package:music_client/update/update_service.dart';
import 'package:pub_semver/pub_semver.dart';

class _Installer extends UpdateInstaller {
  final downloaded = Completer<File>();
  CancelToken? token;
  void Function(int, int)? progress;
  int installs = 0;

  @override
  Future<File> download(
    UpdateAsset asset, {
    required CancelToken cancelToken,
    required void Function(int, int) onProgress,
  }) {
    token = cancelToken;
    progress = onProgress;
    return downloaded.future;
  }

  @override
  Future<bool> install(File file) async => ++installs > 1;
}

void main() {
  final asset = UpdateAsset(
    name: 'app-release.apk',
    size: 1024,
    url: Uri.parse(
      'https://github.com/a/b/releases/download/v1/app-release.apk',
    ),
  );

  Future<void> mount(
    WidgetTester tester,
    _Installer installer, {
    bool hasAsset = true,
  }) async {
    final result = UpdateResult(
      currentVersion: '0.1.0',
      release: AppRelease(
        version: Version.parse('0.2.0'),
        notes: '更新说明',
        page: Uri.parse('https://github.com/a/b/releases/tag/v1'),
        assets: hasAsset ? [asset] : [],
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: UpdateDialog(
            result: result,
            target: const UpdateTarget('android', 'arm64'),
            createInstaller: () => installer,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets(
    'downloads inside app then retries install after granting permission',
    (tester) async {
      final installer = _Installer();
      await mount(tester, installer);
      await tester.tap(find.text('下载更新'));
      await tester.pump();
      installer.progress!(512, 1024);
      await tester.pump();
      expect(find.textContaining('50%'), findsOneWidget);
      expect(find.text('取消下载'), findsOneWidget);
      expect(installer.installs, 0);
      installer.downloaded.complete(File('/tmp/update.apk'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('安装更新'));
      await tester.pumpAndSettle();
      expect(find.textContaining('请允许安装未知应用'), findsOneWidget);
      await tester.tap(find.text('安装更新'));
      await tester.pumpAndSettle();
      expect(installer.installs, 2);
      expect(find.textContaining('已打开系统安装程序'), findsOneWidget);
    },
  );

  testWidgets('supports cancellation and retry', (tester) async {
    final installer = _Installer();
    await mount(tester, installer);
    await tester.tap(find.text('下载更新'));
    await tester.pump();
    await tester.tap(find.text('取消下载'));
    expect(installer.token!.isCancelled, isTrue);
    installer.downloaded.completeError(installer.token!.cancelError!);
    await tester.pumpAndSettle();
    expect(find.text('下载已取消'), findsOneWidget);
    expect(find.text('下载更新'), findsOneWidget);
  });

  testWidgets('falls back only when no installer matches', (tester) async {
    await mount(tester, _Installer(), hasAsset: false);
    expect(find.text('下载更新'), findsNothing);
    expect(find.text('前往发布页'), findsOneWidget);
  });
}
