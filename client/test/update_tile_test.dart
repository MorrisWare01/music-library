import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:music_client/update/update_service.dart';
import 'package:music_client/update/update_tile.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:pub_semver/pub_semver.dart';

class _Service extends UpdateService {
  final result = Completer<UpdateResult>();
  int calls = 0;

  @override
  Future<UpdateResult> check() {
    calls++;
    return result.future;
  }
}

void main() {
  setUp(() {
    PackageInfo.setMockInitialValues(
      appName: '音乐库',
      packageName: 'test',
      version: '0.1.0',
      buildNumber: '1',
      buildSignature: '',
    );
  });

  Future<void> mount(WidgetTester tester, _Service service) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: UpdateTile(createService: () => service)),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('displays installed version and prevents duplicate checks', (
    tester,
  ) async {
    final service = _Service();
    await mount(tester, service);
    expect(find.text('当前版本：0.1.0'), findsOneWidget);
    await tester.tap(find.text('检查更新'));
    await tester.pump();
    await tester.tap(find.text('检查更新'));
    expect(service.calls, 1);
    service.result.complete(const UpdateResult(currentVersion: '0.1.0'));
    await tester.pumpAndSettle();
    expect(find.text('当前已是最新版本（0.1.0）'), findsOneWidget);
  });

  testWidgets('shows release notes and supports dismissing the dialog', (
    tester,
  ) async {
    final service = _Service();
    await mount(tester, service);
    await tester.tap(find.text('检查更新'));
    service.result.complete(
      UpdateResult(
        currentVersion: '0.1.0',
        release: AppRelease(
          version: Version.parse('0.2.0'),
          notes: '修复播放',
          page: Uri.parse(
            'https://github.com/MorrisWare01/music-library/releases/tag/v0.2.0',
          ),
        ),
      ),
    );
    // The checking spinner stays active behind the modal until it closes.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('发现新版本 0.2.0'), findsOneWidget);
    expect(find.textContaining('修复播放'), findsOneWidget);
    await tester.tap(find.text('关闭'));
    await tester.pumpAndSettle();
    expect(find.text('发现新版本 0.2.0'), findsNothing);
  });

  testWidgets('reports errors and allows retry', (tester) async {
    final service = _Service();
    await mount(tester, service);
    await tester.tap(find.text('检查更新'));
    service.result.completeError(const UpdateCheckException('网络异常'));
    await tester.pumpAndSettle();
    expect(find.text('网络异常'), findsOneWidget);
    expect(tester.widget<ListTile>(find.byType(ListTile)).onTap, isNotNull);
  });

  testWidgets('ignores results after disposal', (tester) async {
    final service = _Service();
    await mount(tester, service);
    await tester.tap(find.text('检查更新'));
    await tester.pumpWidget(const SizedBox());
    service.result.complete(const UpdateResult(currentVersion: '0.1.0'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
