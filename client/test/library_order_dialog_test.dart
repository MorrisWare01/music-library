import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:music_client/domain/library_entry.dart';
import 'package:music_client/domain/library_path.dart';
import 'package:music_client/widgets/library_order_dialog.dart';

void main() {
  const entries = [
    LibraryEntry(
      name: 'folder',
      path: LibraryPath('folder'),
      kind: EntryKind.dir,
    ),
    LibraryEntry(
      name: '2.mp3',
      path: LibraryPath('2.mp3'),
      kind: EntryKind.file,
    ),
    LibraryEntry(
      name: '10.mp3',
      path: LibraryPath('10.mp3'),
      kind: EntryKind.file,
    ),
  ];

  testWidgets(
    'drag cannot move folders below files; songs reorder within their group',
    (tester) async {
      List<String>? result;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  result = await showDialog<List<String>>(
                    context: context,
                    builder: (_) => const LibraryOrderDialog(entries: entries),
                  );
                },
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.drag(
        find.byIcon(Icons.drag_handle).first,
        const Offset(0, 125),
      );
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.text('folder')).dy,
        lessThan(tester.getTopLeft(find.text('2.mp3')).dy),
      );
      final list = tester.widget<ReorderableListView>(
        find.byType(ReorderableListView),
      );
      list.onReorderItem!(2, 0); // Cannot move a song above the directory.
      await tester.pumpAndSettle();
      await tester.tap(find.text('保存'));
      await tester.pumpAndSettle();
      expect(result, ['folder', '10.mp3', '2.mp3']);
      expect(entries.first.name, 'folder');
    },
  );

  testWidgets('token.wav can be dragged repeatedly with semantics enabled', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    final fixture = [
      const LibraryEntry(
        name: 'folder',
        path: LibraryPath('folder'),
        kind: EntryKind.dir,
      ),
      for (final name in ['a.wav', 'token.wav', 'z.wav'])
        LibraryEntry(name: name, path: LibraryPath(name), kind: EntryKind.file),
    ];
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(body: LibraryOrderDialog(entries: fixture)),
      ),
    );
    for (var i = 0; i < 10; i++) {
      final row = find.byKey(const ValueKey('token.wav'));
      final handle = find.descendant(
        of: row,
        matching: find.byIcon(Icons.drag_handle),
      );
      await tester.drag(handle, Offset(0, i.isEven ? 70 : -70));
      await tester.pumpAndSettle();
      expect(find.text('token.wav'), findsOneWidget);
      expect(tester.takeException(), isNull);
    }
    semantics.dispose();
  });

  testWidgets(
    'folder then song drag keeps floating proxies out of the semantics tree',
    (tester) async {
      final semantics = tester.ensureSemantics();
      final fixture = [
        for (final name in ['folder-a', 'folder-b', 'token.wav', 'z.wav'])
          LibraryEntry(
            name: name,
            path: LibraryPath(name),
            kind: name.startsWith('folder') ? EntryKind.dir : EntryKind.file,
          ),
      ];
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: LibraryOrderDialog(entries: fixture)),
        ),
      );
      for (final name in ['folder-a', 'token.wav']) {
        final handle = find.descendant(
          of: find.byKey(ValueKey(name)),
          matching: find.byIcon(Icons.drag_handle),
        );
        final gesture = await tester.startGesture(tester.getCenter(handle));
        await gesture.moveBy(const Offset(0, 65));
        await tester.pump();
        // The floating copy is a visual preview, not another accessible row.
        final preview = find.text(name);
        expect(
          find.ancestor(of: preview, matching: find.byType(ExcludeSemantics)),
          findsWidgets,
        );
        await gesture.up();
        await tester.pumpAndSettle();
        expect(find.text(name), findsOneWidget);
        expect(tester.takeException(), isNull);
      }
      semantics.dispose();
    },
  );

  testWidgets('cancel returns no changes', (tester) async {
    Object? result = 'pending';
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async {
                result = await showDialog<List<String>>(
                  context: context,
                  builder: (_) => const LibraryOrderDialog(entries: entries),
                );
              },
              child: const Text('open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('取消'));
    await tester.pumpAndSettle();
    expect(result, isNull);
  });
}
