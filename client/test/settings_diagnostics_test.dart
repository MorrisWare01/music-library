import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_client/domain/sleep_timer.dart';
import 'package:music_client/widgets/settings_page.dart';

void main() {
  testWidgets('settings exposes diagnostics only on explicit export action', (
    tester,
  ) async {
    var exports = 0;
    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Scaffold(
            body: SettingsPage(
              sleep: SleepTimerState.off,
              traySupported: false,
              onLogout: () {},
              onCloseToTrayChanged: (_) {},
              onCancelSleep: () {},
              onArmSleep: (_) {},
              onCustomSleep: () {},
              onExportDiagnostics: () {
                exports++;
              },
            ),
          ),
        ),
      ),
    );
    await tester.pump();
    expect(exports, 0);
    await tester.ensureVisible(find.text('导出播放诊断'));
    await tester.tap(find.text('导出播放诊断'));
    expect(exports, 1);
    expect(tester.takeException(), isNull);
  });
}
