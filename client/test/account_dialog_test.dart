import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_client/api/library_client.dart';
import 'package:music_client/domain/identity.dart';
import 'package:music_client/widgets/account_dialog.dart';

void main() {
  final base = Uri.parse('https://example.com');
  const session = AccountSession(token: 'token', id: 'ada', username: 'Ada');
  late int calls;
  late bool registered;
  late List<String> credentials;
  late Completer<AccountSession> pending;
  AccountSession? returned;

  setUp(() {
    calls = 0;
    registered = false;
    credentials = [];
    returned = null;
  });

  Future<void> mount(WidgetTester tester) async {
    pending = Completer<AccountSession>();
    Future<AccountSession> authenticate(
      Uri uri,
      String user,
      String password,
      bool register,
    ) {
      expect(uri, base);
      calls++;
      registered = register;
      credentials = [user, password];
      return pending.future;
    }

    await tester.pumpWidget(
      ProviderScope(
        child: MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                child: const Text('打开账号'),
                onPressed: () async {
                  returned = await showDialog<AccountSession>(
                    context: context,
                    builder: (_) => AccountDialog(
                      base: base,
                      login: (uri, user, password) =>
                          authenticate(uri, user, password, false),
                      register: (uri, user, password) =>
                          authenticate(uri, user, password, true),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('打开账号'));
    await tester.pumpAndSettle();
  }

  Future<void> fill(
    WidgetTester tester, {
    String username = '  Ada  ',
    String password = 'password1',
  }) async {
    await tester.enterText(find.byType(TextField).at(0), username);
    await tester.enterText(find.byType(TextField).at(1), password);
  }

  testWidgets('validates credentials without sending requests', (tester) async {
    await mount(tester);
    await tester.tap(find.byType(FilledButton));
    await tester.pump();
    expect(find.text('用户名需要 2 到 32 个字符'), findsOneWidget);
    await fill(tester, password: 'short');
    await tester.tap(find.byType(FilledButton));
    await tester.pump();
    expect(find.text('密码至少 8 位'), findsOneWidget);
    expect(calls, 0);
  });

  testWidgets(
    'login trims username, blocks duplicates and returns the session',
    (tester) async {
      await mount(tester);
      await fill(tester);
      await tester.tap(find.byType(FilledButton));
      // A second tap can arrive before the disabled state has rebuilt.
      await tester.tap(find.byType(FilledButton));
      await tester.pump();
      expect(calls, 1);
      expect(registered, isFalse);
      expect(credentials, ['Ada', 'password1']);
      expect(
        tester.widget<TextField>(find.byType(TextField).first).enabled,
        isFalse,
      );
      pending.complete(session);
      await tester.pumpAndSettle();
      expect(returned, same(session));
      expect(find.byType(AccountDialog), findsNothing);
    },
  );

  testWidgets('registration uses its own action and displays conflicts', (
    tester,
  ) async {
    await mount(tester);
    await tester.tap(find.text('没有账号？注册'));
    await tester.pump();
    await fill(tester);
    await tester.tap(find.byType(FilledButton));
    await tester.pump();
    expect(registered, isTrue);
    pending.completeError(const LibraryException(409));
    await tester.pumpAndSettle();
    expect(find.text('账号已存在'), findsOneWidget);
    expect(
      tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
      isNotNull,
    );
    await tester.tap(find.text('已有账号？登录'));
    await tester.pump();
    expect(find.text('账号已存在'), findsNothing);
  });

  testWidgets('maps invalid login and allows retry', (tester) async {
    await mount(tester);
    await fill(tester);
    await tester.tap(find.byType(FilledButton));
    await tester.pump();
    pending.completeError(const LibraryException(401));
    await tester.pumpAndSettle();
    expect(find.text('账号或密码错误'), findsOneWidget);
    pending = Completer<AccountSession>();
    await tester.tap(find.byType(FilledButton));
    await tester.pump();
    expect(calls, 2);
    pending.complete(session);
    await tester.pumpAndSettle();
    expect(returned, same(session));
  });

  testWidgets('ignores errors after dialog disposal', (tester) async {
    await mount(tester);
    await fill(tester);
    await tester.tap(find.byType(FilledButton));
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
    pending.completeError(Exception('offline'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });
}
