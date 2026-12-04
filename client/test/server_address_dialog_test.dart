import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:music_client/widgets/server_address_dialog.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  Future<void> open(WidgetTester tester, {bool restart = false}) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => showDialog<void>(
                context: context,
                builder: (_) => ServerAddressDialog(restartRequired: restart),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets('can defer configuration without saving any default', (
    tester,
  ) async {
    await open(tester);
    await tester.tap(find.text('稍后配置'));
    await tester.pumpAndSettle();
    expect(
      (await SharedPreferences.getInstance()).getString('server_url'),
      isNull,
    );
  });

  testWidgets('validates and persists the user address', (tester) async {
    await open(tester);
    await tester.enterText(
      find.byType(TextField),
      'https://user:password@host',
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.byType(ServerAddressDialog), findsOneWidget);
    expect(
      (await SharedPreferences.getInstance()).getString('server_url'),
      isNull,
    );
    await tester.enterText(
      find.byType(TextField),
      'https://music.example.com:9443',
    );
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.byType(ServerAddressDialog), findsNothing);
    expect(
      (await SharedPreferences.getInstance()).getString('server_url'),
      'https://music.example.com:9443',
    );
  });

  testWidgets('editing explains restart semantics', (tester) async {
    await open(tester, restart: true);
    expect(find.textContaining('保存后请完全退出'), findsOneWidget);
  });
}
