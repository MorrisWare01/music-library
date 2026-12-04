import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_client/widgets/batch_track_selection.dart';

Widget harness({
  List<String> ids = const ['a.mp3', 'b.mp3'],
  Future<void> Function(List<String>)? download,
  Future<void> Function(List<String>)? add,
  Future<bool> Function(List<String>)? remove,
  VoidCallback? play,
  Widget? header,
}) => MaterialApp(
  home: Scaffold(
    body: Column(
      children: [
        const Text('搜索栏'),
        Expanded(
          child: BatchTrackSelection(
            trackIds: ids,
            header: header,
            onDownload: download,
            onAddToPlaylist: add,
            onDelete: remove,
            child: ListView(
              children: [
                for (final id in ids)
                  BatchSelectableTrack(
                    id: id,
                    child: ListTile(
                      title: Text(id),
                      subtitle: const Text('歌手 · 专辑'),
                      onTap: play,
                    ),
                  ),
              ],
            ),
          ),
        ),
        const Text('迷你播放器'),
        const Text('底部导航'),
      ],
    ),
  ),
);

void main() {
  testWidgets(
    'selection stays inline, preserves chrome and prevents playback',
    (tester) async {
      var plays = 0;
      await tester.pumpWidget(harness(play: () => plays++));
      await tester.tap(find.text('批量'));
      await tester.pumpAndSettle();
      expect(find.byType(Scaffold), findsOneWidget);
      for (final text in ['搜索栏', '迷你播放器', '底部导航', '歌手 · 专辑']) {
        expect(find.text(text), findsWidgets);
      }
      expect(
        tester.getTopLeft(find.text('全选 | 已选中 0 首')).dy,
        greaterThan(tester.getBottomLeft(find.text('退出批量')).dy),
      );
      expect(
        tester.getTopLeft(find.text('a.mp3')).dy,
        greaterThan(tester.getBottomLeft(find.text('全选 | 已选中 0 首')).dy),
      );
      await tester.tap(find.byKey(const ValueKey('batch-track-a.mp3')));
      await tester.pump();
      expect(find.text('全选 | 已选中 1 首'), findsOneWidget);
      expect(find.byIcon(Icons.remove_circle_outline), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('batch-track-b.mp3')));
      await tester.pump();
      expect(find.text('全选 | 已选中 2 首'), findsOneWidget);
      expect(plays, 0);
      await tester.tap(find.byKey(const ValueKey('batch-select-all')));
      await tester.pump();
      expect(find.text('全选 | 已选中 0 首'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('batch-select-all')));
      await tester.pump();
      expect(find.text('全选 | 已选中 2 首'), findsOneWidget);
      await tester.tap(find.text('退出批量'));
      await tester.pump();
      await tester.tap(find.text('a.mp3'));
      expect(plays, 1);
      await tester.tap(find.text('批量'));
      await tester.pump();
      expect(find.text('全选 | 已选中 0 首'), findsOneWidget);
    },
  );

  testWidgets(
    'actions receive selected IDs in list order and lock while busy',
    (tester) async {
      final pending = Completer<void>();
      List<String>? downloaded;
      List<String>? added;
      await tester.pumpWidget(
        harness(
          download: (ids) {
            downloaded = ids;
            return pending.future;
          },
          add: (ids) async {
            added = ids;
          },
        ),
      );
      await tester.tap(find.text('批量'));
      await tester.pump();
      TextButton button(String label) =>
          tester.widget<TextButton>(find.widgetWithText(TextButton, label));
      expect(button('下载').onPressed, isNull);
      await tester.tap(find.byKey(const ValueKey('batch-track-b.mp3')));
      await tester.pump();
      await tester.tap(find.text('下载'));
      await tester.pump();
      expect(downloaded, ['b.mp3']);
      expect(button('下载').onPressed, isNull);
      expect(button('添加歌单').onPressed, isNull);
      expect(button('退出批量').onPressed, isNull);
      await tester.tap(find.byKey(const ValueKey('batch-track-a.mp3')));
      await tester.pump();
      expect(find.text('全选 | 已选中 1 首'), findsOneWidget);
      pending.complete();
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('batch-select-all')));
      await tester.pump();
      await tester.tap(find.text('添加歌单'));
      await tester.pumpAndSettle();
      expect(added, ['a.mp3', 'b.mp3']);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('delete can cancel, retry a failure, and exit after success', (
    tester,
  ) async {
    var calls = 0;
    List<String>? removed;
    await tester.pumpWidget(
      harness(
        remove: (ids) async {
          removed = ids;
          calls++;
          if (calls == 1) return false;
          if (calls == 2) throw StateError('failed');
          return true;
        },
      ),
    );
    await tester.tap(find.text('批量'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('batch-track-a.mp3')));
    await tester.pump();
    await tester.tap(find.text('移除'));
    await tester.pumpAndSettle();
    expect(removed, ['a.mp3']);
    expect(find.text('全选 | 已选中 1 首'), findsOneWidget);
    await tester.tap(find.text('移除'));
    await tester.pumpAndSettle();
    expect(find.text('部分操作未完成，请重试'), findsOneWidget);
    expect(find.text('全选 | 已选中 1 首'), findsOneWidget);
    await tester.tap(find.text('移除'));
    await tester.pumpAndSettle();
    expect(find.text('退出批量'), findsNothing);
    expect(find.text('批量'), findsOneWidget);
  });

  testWidgets(
    'source refresh prunes selection and deduplicates all selection',
    (tester) async {
      await tester.pumpWidget(harness(ids: ['a.mp3', 'a.mp3', 'b.mp3']));
      await tester.tap(find.text('批量'));
      await tester.pump();
      await tester.tap(find.byKey(const ValueKey('batch-select-all')));
      await tester.pump();
      expect(find.text('全选 | 已选中 2 首'), findsOneWidget);
      await tester.pumpWidget(harness(ids: ['b.mp3']));
      await tester.pump();
      expect(find.text('全选 | 已选中 1 首'), findsOneWidget);
      await tester.pumpWidget(harness(ids: []));
      await tester.pump();
      expect(find.text('全选 | 已选中 0 首'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'narrow toolbar pins header left and exit right while actions scroll',
    (tester) async {
      tester.view.physicalSize = const Size(360, 700);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        harness(
          header: Row(
            children: [
              Expanded(child: Text('原操作栏')),
              Icon(Icons.refresh),
            ],
          ),
          download: (_) async {},
          add: (_) async {},
          remove: (_) async => true,
        ),
      );
      expect(
        tester.getTopRight(find.widgetWithText(TextButton, '批量')).dx,
        closeTo(352, 1),
      );
      expect(
        tester.getTopLeft(find.text('批量')).dx,
        greaterThan(tester.getTopLeft(find.text('原操作栏')).dx),
      );
      await tester.tap(find.text('批量'));
      await tester.pump();
      expect(find.text('原操作栏'), findsOneWidget);
      expect(
        tester.getTopLeft(find.text('下载')).dx,
        lessThan(tester.getTopLeft(find.text('退出批量')).dx),
      );
      expect(find.text('退出批量').hitTestable(), findsOneWidget);
      await tester.drag(
        find.byType(SingleChildScrollView),
        const Offset(-600, 0),
      );
      await tester.pumpAndSettle();
      expect(find.text('移除').hitTestable(), findsOneWidget);
      expect(find.text('原操作栏').hitTestable(), findsOneWidget);
      expect(tester.getTopLeft(find.text('原操作栏')).dx, closeTo(16, 1));
      expect(
        tester.getTopRight(find.widgetWithText(TextButton, '退出批量')).dx,
        closeTo(352, 1),
      );
      await tester.drag(
        find.byType(SingleChildScrollView),
        const Offset(600, 0),
      );
      await tester.pumpAndSettle();
      expect(find.text('原操作栏').hitTestable(), findsOneWidget);
      expect(find.text('退出批量').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('header stays left, batch actions precede the rightmost exit', (
    tester,
  ) async {
    await tester.pumpWidget(
      harness(
        header: const Text('原操作栏'),
        download: (_) async {},
        add: (_) async {},
      ),
    );
    final width = tester.getSize(find.byType(Scaffold)).width;
    expect(
      tester.getTopRight(find.widgetWithText(TextButton, '批量')).dx,
      closeTo(width - 8, 1),
    );
    expect(tester.getTopLeft(find.text('原操作栏')).dx, closeTo(16, 1));
    await tester.tap(find.text('批量'));
    await tester.pump();
    expect(
      tester.getTopRight(find.widgetWithText(TextButton, '退出批量')).dx,
      closeTo(width - 8, 1),
    );
    expect(tester.getTopLeft(find.text('原操作栏')).dx, closeTo(16, 1));
    expect(
      tester.getTopLeft(find.text('退出批量')).dx,
      greaterThan(tester.getTopRight(find.text('添加歌单')).dx),
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('navigation away while action is pending is safe', (
    tester,
  ) async {
    final pending = Completer<void>();
    await tester.pumpWidget(harness(download: (_) => pending.future));
    await tester.tap(find.text('批量'));
    await tester.pump();
    await tester.tap(find.byKey(const ValueKey('batch-select-all')));
    await tester.pump();
    await tester.tap(find.text('下载'));
    await tester.pump();
    await tester.pumpWidget(const MaterialApp(home: Text('其他页面')));
    pending.complete();
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'select-all icon aligns with track icons and the label is passive',
    (tester) async {
      await tester.pumpWidget(harness());
      await tester.tap(find.text('批量'));
      await tester.pump();
      final toggle = find.byKey(const ValueKey('batch-select-all'));
      final headerIcon = find.descendant(
        of: toggle,
        matching: find.byType(Icon),
      );
      final trackIcon = find.descendant(
        of: find.byKey(const ValueKey('batch-track-a.mp3')),
        matching: find.byIcon(Icons.radio_button_unchecked),
      );
      expect(
        tester.getCenter(headerIcon).dx,
        closeTo(tester.getCenter(trackIcon).dx, 0.1),
      );
      final label = find.text('全选 | 已选中 0 首');
      expect(tester.getTopLeft(label).dx, closeTo(56, 0.1));
      expect(find.text('全选'), findsNothing);
      expect(
        find.ancestor(of: label, matching: find.byType(IconButton)),
        findsNothing,
      );
      await tester.tap(label);
      await tester.pump();
      expect(find.text('全选 | 已选中 0 首'), findsOneWidget);
      await tester.tap(toggle);
      await tester.pump();
      expect(find.text('全选 | 已选中 2 首'), findsOneWidget);
      expect(
        find.descendant(of: toggle, matching: find.byIcon(Icons.check_circle)),
        findsOneWidget,
      );
      await tester.tap(toggle);
      await tester.pump();
      expect(find.text('全选 | 已选中 0 首'), findsOneWidget);
    },
  );

  testWidgets('empty list disables batch entry', (tester) async {
    await tester.pumpWidget(harness(ids: []));
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, '批量'))
          .onPressed,
      isNull,
    );
  });
}
