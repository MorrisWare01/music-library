import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_client/widgets/batch_track_selection.dart';

void main() {
  testWidgets('batch opens a secondary page and supports multi-selection', (
    tester,
  ) async {
    var plays = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BatchTrackSelection(
            trackIds: const ['folder/a.mp3', 'folder/b.mp3'],
            trackNames: const {'folder/a.mp3': '歌曲 A'},
            child: ListTile(title: const Text('原列表'), onTap: () => plays++),
          ),
        ),
      ),
    );
    await tester.tap(find.text('批量'));
    await tester.pumpAndSettle();
    expect(find.text('原列表'), findsNothing);
    expect(find.text('批量操作'), findsOneWidget);
    expect(find.byIcon(Icons.radio_button_unchecked), findsNWidgets(2));

    await tester.tap(find.text('歌曲 A'));
    await tester.pump();
    expect(find.text('已选 1 / 2 首'), findsOneWidget);
    await tester.tap(find.text('b.mp3'));
    await tester.pump();
    expect(find.text('已选 2 / 2 首'), findsOneWidget);
    await tester.tap(find.text('取消全选'));
    await tester.pump();
    expect(find.text('已选 0 / 2 首'), findsOneWidget);
    await tester.tap(find.text('全选'));
    await tester.pump();
    expect(find.byIcon(Icons.check_circle), findsNWidgets(2));
    expect(plays, 0);

    await tester.tap(find.byTooltip('退出批量操作'));
    await tester.pumpAndSettle();
    expect(find.text('原列表'), findsOneWidget);
    await tester.tap(find.text('批量'));
    await tester.pumpAndSettle();
    expect(find.text('已选 0 / 2 首'), findsOneWidget);
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.text('原列表'));
    expect(plays, 1);
  });

  testWidgets('actions receive only selected tracks and lock while busy', (
    tester,
  ) async {
    final download = Completer<void>();
    List<String>? downloaded;
    List<String>? added;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BatchTrackSelection(
            trackIds: const ['a.mp3', 'b.mp3'],
            onDownload: (ids) {
              downloaded = ids;
              return download.future;
            },
            onAddToPlaylist: (ids) async {
              added = ids;
            },
            child: const Text('原列表'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('批量'));
    await tester.pumpAndSettle();
    FilledButton button(String label) =>
        tester.widget<FilledButton>(find.widgetWithText(FilledButton, label));
    expect(button('下载').onPressed, isNull);
    expect(button('添加歌单').onPressed, isNull);
    await tester.tap(find.text('b.mp3'));
    await tester.pump();
    await tester.tap(find.text('下载'));
    await tester.pump();
    expect(downloaded, ['b.mp3']);
    expect(button('下载').onPressed, isNull);
    expect(button('添加歌单').onPressed, isNull);
    await tester.tap(find.text('a.mp3'));
    await tester.pump();
    expect(find.text('已选 1 / 2 首'), findsOneWidget);
    download.complete();
    await tester.pumpAndSettle();
    await tester.tap(find.text('全选'));
    await tester.pump();
    await tester.tap(find.text('添加歌单'));
    await tester.pumpAndSettle();
    expect(added, ['a.mp3', 'b.mp3']);
    expect(tester.takeException(), isNull);
  });

  testWidgets('action failures allow retry and leaving while busy is safe', (
    tester,
  ) async {
    final pending = Completer<void>();
    var calls = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: BatchTrackSelection(
            trackIds: const ['a.mp3'],
            onDownload: (_) async {
              calls++;
              if (calls == 1) throw StateError('failed');
              await pending.future;
            },
            child: const Text('原列表'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('批量'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('全选'));
    await tester.pump();
    await tester.tap(find.text('下载'));
    await tester.pumpAndSettle();
    expect(find.text('批量操作失败，请重试'), findsOneWidget);
    await tester.tap(find.text('下载'));
    await tester.pump();
    expect(calls, 2);
    await tester.tap(find.byTooltip('退出批量操作'));
    await tester.pumpAndSettle();
    pending.complete();
    await tester.pumpAndSettle();
    expect(find.text('原列表'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('empty list disables batch entry', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: BatchTrackSelection(trackIds: [], child: Text('空列表')),
        ),
      ),
    );
    expect(
      tester.widget<TextButton>(find.byType(TextButton)).onPressed,
      isNull,
    );
  });
}
