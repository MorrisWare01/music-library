import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_client/widgets/name_dialog.dart';

void main() {
  for (final action in ['确定', '取消', 'submit', 'barrier']) {
    testWidgets('name dialog safely closes via $action', (tester) async {
      String? result;
      var completed = false;
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => Scaffold(
              body: TextButton(
                onPressed: () async {
                  result = await showDialog<String>(
                    context: context,
                    builder: (_) => const NameDialog(title: '新建歌单'),
                  );
                  completed = true;
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'My playlist');
      if (action == 'submit') {
        await tester.testTextInput.receiveAction(TextInputAction.done);
      } else if (action == 'barrier') {
        await tester.tapAt(const Offset(10, 10));
      } else {
        await tester.tap(find.text(action));
      }
      await tester.pump();
      expect(completed, isTrue);
      expect(
        result,
        action == '取消' || action == 'barrier' ? isNull : 'My playlist',
      );
      // Exercise rebuilds while the popped route is still animating out.
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.takeException(), isNull);
      await tester.pumpAndSettle();
      expect(find.byType(NameDialog), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }
}
